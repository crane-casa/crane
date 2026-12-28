//! What came of making an element's style again, for the next element that is as it was (GitHub #1983).
//!
//! A class on an ancestor goes and comes back - a theme, an open menu, a row that is chosen - and the elements that a rule
//! reaches through it have one of two styles, over and over. Each of them was matched by its path (match_sharing.zig), had its
//! style found among the matched properties' (matched_properties_cache.zig), had that compared with its last one for the
//! layout, for what inherits from it and for transitions, and all that again for its ::before. One look says it instead: an
//! element of this path, below a parent of this style, that had this style, has that one now, and nobody has anything to do
//! about it, or has.
//!
//! WHAT STANDS HERE is what hangs on nothing else (`Key`): the rules that an element's path says, those that are asked again
//! for each element by their answers, the parent's style and its own last one, each by its address, which is held. What a style
//! may hang on besides keeps the element out, where it is written and where it is looked for: a style attribute or a hint of
//! its own, an animation or a transition that runs or could begin, a place in the top layer or in a user agent's slot, rules
//! of another tree, a container, the root (engine.zig `hasOwnPlace`, `isPlainAbove`). Units of the viewport, the color scheme and the root's font
//! are the table's own inputs (`enter`): another of them empties it. Whether a cascade read anything else of its element
//! (`attr()`, `sibling-index()`, a random number) the cache of matched properties knows, so a style that did not come from
//! there is not written down.
//!
//! Debug builds make each such style in full as well, and fail on any difference (engine.zig `checkKnown`).
//!
//! The browsers match each element that a change reaches. Blink then finds the style by its matched properties
//! (core/css/resolver/matched_properties_cache.cc), Stylo a cousin's whole style (style/sharing/mod.rs); each compares the old
//! and the new one afterwards (ComputedStyle::ComputeDifference, ServoStyleStructs' CalcStyleDifference). Read for this; no
//! code taken.
const std = @import("std");
const css = @import("css");
const invariant = @import("invariant");
const runtime = @import("runtime");
const element_style = @import("element_style.zig");
const match_sharing = @import("match_sharing.zig");
const matched_properties_cache = @import("matched_properties_cache.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Inputs = matched_properties_cache.Inputs;

/// What the outcome is of.
pub const Key = struct {
    path: match_sharing.Path,
    /// The element itself, or its ::before, ::after or ::marker.
    part: Part = .itself,
    /// Which of its ::before, ::after and ::marker a rule could match when its last style was made: another one is another
    /// box to the layout.
    generated: element_style.Generated = .{},
    /// The answers of the path's rules that are asked again for each element, the first the lowest bit.
    answers: u64 = 0,
    /// The style that it inherits from, and the one that it had, and whether it was rendered then.
    parent: *const ComputedStyle,
    last: *const ComputedStyle,
    was_rendered: element_style.Rendered = .yes,

    pub const Part = enum(u8) {
        itself,
        before,
        after,
        marker,

        pub fn of(name: []const u8) ?Part {
            return if (std.meta.stringToEnum(Part, name)) |part| (if (part == .itself) null else part) else null;
        }
    };

    fn hash(self: *const Key) u64 {
        var h = (@as(u64, self.path) << 16 | @as(u64, @backingInt(self.part)) << 8 | @as(u8, @bitCast(self.generated))) *% 0x9e3779b97f4a7c15;
        for ([_]u64{ self.answers, @intFromPtr(self.parent), @intFromPtr(self.last) }) |word| {
            h ^= h >> 32;
            h = (h ^ word) *% 0xff51afd7ed558ccd;
        }
        return h ^ h >> 29;
    }

    fn eql(a: *const Key, b: *const Key) bool {
        return a.path == b.path and a.part == b.part and a.generated == b.generated and a.answers == b.answers and a.parent == b.parent and a.last == b.last and a.was_rendered == b.was_rendered;
    }
};

pub const Outcome = struct {
    style: *ComputedStyle,
    generated: element_style.Generated = .{},
    /// Whether it is rendered: a ::before without `content` is not.
    rendered: element_style.Rendered = .yes,
    /// Its cascade took a value from the parent that is not inherited by itself.
    parent_non_inherited: bool = false,
    /// The layout has nothing to read again, but where it stands may be another place.
    layout_same: bool = false,
    is_moved: bool = false,
    /// What inherits from it reads the same in both, and what is its own is the same too. Of a style whose own values no child
    /// takes (`Cached.child_explicit_inheritance`).
    same_below: bool = false,
    same_itself: bool = false,
    /// ... but a custom property is another one: that is the full way's to carry down.
    customs_moved: bool = false,

    /// Whether two say the same.
    pub fn eql(a: *const Outcome, b: *const Outcome) bool {
        return std.meta.eql(a.*, b.*);
    }
};

const Entry = struct {
    key: Key,
    outcome: Outcome,
};

/// The most outcomes there are (360 KB): a page that is changed back and forth has some dozens of kinds of elements that a rule reaches, and one
/// whose theme changes has each of its kinds in both.
pub const most = 4096;
/// The most on a page that is not known to have a use for more (`Table.keep`): where all styles are new at each change, an outcome is of none again,
/// and holds three of them.
const most_unasked = 256;
/// Where most are for nothing, one in so many is looked for: twice as many each time that it was for nothing again.
const least_wait = 8;
const most_wait = 64;
/// How many a table has places for at first.
const at_first = 64;
/// Each may stand in so many places beside one another.
const ways = 4;

/// A document's. It is found by its address (`Kept`), so it stays where it is.
pub const Table = struct {
    /// Null: no place is taken there.
    entries: []?Entry = &.{},
    /// Whose the entries' memory is, and the Browser that the document is of, while there is any.
    owner: ?struct { allocator: Allocator, scope: *runtime.BrowserScope } = null,
    before: ?*Table = null,
    after: ?*Table = null,
    used: usize = 0,
    /// How many elements were looked for lately, how many of them were found, and how many were passed over since (`tries`).
    asked: u8 = 0,
    found: u8 = 0,
    passed: u8 = 0,
    /// ... and after how many of those the next one is looked for.
    wait: u8 = least_wait,
    /// The place that the next one takes in a full row.
    next: u8 = 0,
    /// What all of them hang on.
    rules: u64 = 0,
    run: u32 = 0,
    inputs: Inputs = .{},
    /// They are of a document that is laid out: `layout_same` was asked.
    laid_out: bool = false,

    /// The document ends, or rests: nothing is known, and the memory goes.
    pub fn deinit(self: *Table) void {
        const owner = self.owner orelse return;
        self.clear();
        owner.allocator.free(self.entries);
        if (owner.scope.existingTable(.restyle_tables, Kept)) |kept| kept.remove(self);
        self.* = .{};
    }

    /// Every style that it holds goes.
    pub fn clear(self: *Table) void {
        if (self.used == 0) return;
        for (self.entries) |*place| if (place.*) |*entry| {
            letGo(entry);
            place.* = null;
        };
        self.used = 0;
    }

    /// What is asked from here on hangs on these: `rules` a build of the sheets with the values of their conditions, `run` the
    /// paths' numbers (match_sharing.Memo.run).
    pub fn enter(self: *Table, rules: u64, run: u32, inputs: Inputs, laid_out: bool) void {
        if (self.rules == rules and self.run == run and self.laid_out == laid_out and self.inputs.eql(inputs)) return;
        self.clear();
        self.rules = rules;
        self.run = run;
        self.inputs = inputs;
        self.laid_out = laid_out;
    }

    /// `find` for an element that `tries` said to look for.
    pub fn look(self: *Table, key: *const Key) ?*const Outcome {
        const outcome = self.find(key) orelse return null;
        // (The page may have come back to what it was: the next ones say whether it has.)
        if (!self.serves()) {
            self.asked = 16;
            self.found = 5;
            self.wait = least_wait;
        }
        self.found += 1;
        return outcome;
    }

    /// Whether to look for the next element that has another style: its path is some hundred instructions, those of what is above it as many again, and
    /// a style some thousands. Where fewer than one in three was found, few are looked for (`least_wait`).
    pub fn tries(self: *Table) bool {
        if (!self.serves()) {
            self.passed += 1;
            if (self.passed < self.wait) return false;
            self.passed = 0;
            self.wait = @min(2 * self.wait, most_wait);
        }
        if (self.asked == 64) {
            self.asked /= 2;
            self.found /= 2;
        }
        self.asked += 1;
        return true;
    }

    /// Whether an element that has another style is worth its path. (One that is made the full way is written down where it has one.)
    pub fn serves(self: *const Table) bool {
        return self.asked < 32 or self.found * 3 > self.asked;
    }

    pub fn find(self: *const Table, key: *const Key) ?*const Outcome {
        if (self.used == 0) return null;
        for (self.row(key)) |*place| if (place.*) |*entry| {
            if (entry.key.eql(key)) return &entry.outcome;
        };
        return null;
    }

    /// Writes down what came of it. No memory: it is not known. `room`: how many there may be, by what the document is known to ask for again
    /// (matched_properties_cache.zig `room`).
    pub fn keep(self: *Table, allocator: Allocator, scope: *runtime.BrowserScope, room: usize, key: *const Key, outcome: *const Outcome) void {
        const may_grow = self.entries.len < std.math.clamp(room, most_unasked, most);
        if (self.entries.len == 0 or self.used * 2 >= self.entries.len and may_grow) self.grow(allocator) catch return;
        if (self.owner == null) {
            const kept = scope.table(.restyle_tables, Kept) catch {
                allocator.free(self.entries);
                self.entries = &.{};
                return;
            };
            self.owner = .{ .allocator = allocator, .scope = scope };
            kept.add(self);
        }
        const places = self.row(key);
        var free: ?*?Entry = null;
        for (places) |*place| if (place.*) |*entry| {
            if (!entry.key.eql(key)) continue;
            letGo(entry);
            self.used -= 1;
            place.* = null;
            free = place;
            break;
        } else if (free == null) {
            free = place;
        };
        const place = free orelse full: {
            // (Where five stand in one row, it is time for more of them.)
            if (may_grow) if (self.grow(allocator)) |_| return self.keep(allocator, scope, room, key, outcome) else |_| {};
            self.next = (self.next + 1) % ways;
            const place = &places[self.next];
            letGo(&place.*.?);
            self.used -= 1;
            break :full place;
        };
        place.* = .{ .key = key.*, .outcome = outcome.* };
        hold(&place.*.?);
        self.used += 1;
    }

    fn row(self: *const Table, key: *const Key) []?Entry {
        const rows = self.entries.len / ways;
        const at = @as(usize, @truncate(key.hash())) & (rows - 1);
        return self.entries[at * ways ..][0..ways];
    }

    fn grow(self: *Table, allocator: Allocator) Allocator.Error!void {
        const old = self.entries;
        const fresh = try allocator.alloc(?Entry, if (old.len == 0) at_first else old.len * 2);
        @memset(fresh, null);
        self.entries = fresh;
        self.used = 0;
        for (old) |*place| if (place.*) |*entry| {
            // (Two that were in two rows may be in one now that is full: the later one stays out.)
            for (self.row(&entry.key)) |*to| {
                if (to.* != null) continue;
                to.* = entry.*;
                self.used += 1;
                break;
            } else letGo(entry);
        };
        if (old.len != 0) allocator.free(old);
    }

    fn hold(entry: *const Entry) void {
        entry.outcome.style.keep();
        @constCast(entry.key.parent).keep();
        @constCast(entry.key.last).keep();
    }

    fn letGo(entry: *const Entry) void {
        entry.outcome.style.letGo();
        @constCast(entry.key.parent).letGo();
        @constCast(entry.key.last).letGo();
    }
};

/// A Browser's tables (its scope's `.restyle_tables`): how an idle loop, and a system short of memory, find them. Each leaves with its document, before the
/// scope ends.
pub const Kept = struct {
    first: ?*Table = null,

    pub fn init(_: Allocator) Kept {
        return .{};
    }

    pub fn deinit(self: *Kept) void {
        invariant.assert(self.first == null, @src());
    }

    fn add(self: *Kept, table: *Table) void {
        table.after = self.first;
        if (self.first) |first| first.before = table;
        self.first = table;
    }

    fn remove(self: *Kept, table: *Table) void {
        if (table.before) |before| before.after = table.after else self.first = table.after;
        if (table.after) |after| after.before = table.before;
    }
};

/// The tables of `scope`'s Browser go: its loop has been idle, or the system is short of memory. On the window agent's thread, between tasks.
pub fn releaseAll(scope: *runtime.BrowserScope) void {
    const kept = scope.existingTable(.restyle_tables, Kept) orelse return;
    while (kept.first) |table| table.deinit();
}

const testing = std.testing;

test "an outcome is found again for the same key alone, and holds the styles that it is of" {
    const allocator = testing.allocator;
    var scope = runtime.BrowserScope.init(allocator);
    defer scope.deinit();
    var table: Table = .{};
    defer table.deinit();
    var styles: [4]*ComputedStyle = undefined;
    for (&styles) |*style| style.* = try ComputedStyle.initial(allocator);
    defer for (styles) |style| style.release();
    const key: Key = .{ .path = 7, .parent = styles[0], .last = styles[1] };
    try testing.expect(table.find(&key) == null);
    table.keep(allocator, &scope, most, &key, &.{ .style = styles[2], .same_below = true });
    try testing.expectEqual(styles[2], table.find(&key).?.style);
    var others: [6]Key = @splat(key);
    others[0].path = 8;
    others[1].part = .before;
    others[2].generated.after = true;
    others[3].answers = 1;
    others[4].parent = styles[3];
    others[5].last = styles[3];
    for (&others) |*other| try testing.expect(table.find(other) == null);
    // Another outcome takes its place.
    table.keep(allocator, &scope, most, &key, &.{ .style = styles[3] });
    try testing.expectEqual(styles[3], table.find(&key).?.style);
    try testing.expectEqual(1, table.used);
    // What it hangs on is another one: nothing is known.
    table.enter(1, 0, .{}, false);
    try testing.expect(table.find(&key) == null);
    // The page rests: nothing of it is left, and it may begin anew.
    table.keep(allocator, &scope, most, &key, &.{ .style = styles[2] });
    releaseAll(&scope);
    try testing.expectEqual(0, table.entries.len);
    try testing.expect(table.find(&key) == null);
    table.keep(allocator, &scope, most, &key, &.{ .style = styles[2] });
    try testing.expect(table.find(&key) != null);
}

test "a table has no more places than it may, and each that goes lets go of its styles" {
    const allocator = testing.allocator;
    var scope = runtime.BrowserScope.init(allocator);
    defer scope.deinit();
    var table: Table = .{};
    defer table.deinit();
    const style = try ComputedStyle.initial(allocator);
    defer style.release();
    for (0..4 * most) |i| {
        const key: Key = .{ .path = @intCast(i + 2), .parent = style, .last = style };
        table.keep(allocator, &scope, most, &key, &.{ .style = style });
        try testing.expect(table.find(&key) != null);
        try testing.expect(table.used <= table.entries.len and table.entries.len <= most);
    }
    try testing.expect(table.used > most / 2);
}

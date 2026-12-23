//! Per-rule reuse of selector matching inside one tree walk (lane sel667,
//! GitHub #667, [rulings sel667-23, -27]).
//!
//! Most elements of a page repeat an earlier element's match inputs: the
//! same name, class and attributes under the same ancestors. Their PATH is
//! interned here: an element's parent's path, its name record (namespace
//! included), and its attribute list - the same attributes in the same
//! order, their values the same but where no selector of the active sheets
//! names the attribute (or, for `id`, the value). Two elements of one path
//! answer every type, class, ID, attribute, :root, :link, :is(), :where()
//! and :not() the same way, on themselves and on their ancestors.
//!
//! The first element of a path leaves its entry; the second records, for
//! each candidate rule, whether it matched and whether its match read
//! anything but the path (`StateReads.beyond_path`: an allowlist - a sibling
//! combinator, a position, :has(), an element state, any pseudo-class not
//! named above). Later ones take the answers of the rules that read only
//! the path, and match the others again.
//!
//! What a match leaves behind - the state reads of the cached style, the
//! structure and :has() marks the invalidation reads - is written only by
//! reads that also set `beyond_path`. So a rule that leaves a mark is never
//! answered from here: it is matched again, and marks what it always did.
//! Debug builds match every such element in full too, and fail on another
//! rule, source, generated pseudo-element, state read or a mark the replay
//! did not leave (engine.zig `checkReplayed`).
//!
//! A walk whose elements repeat no path pays for the paths and takes
//! nothing. So the search is a trial: `trial_paths` new paths with less than
//! one repeat in `elements_per_repeat` elements end it for `first_pause`
//! elements, twice as many each time (`Memo.judge`). A page whose repeats
//! begin late - a table below a long navigation - loses at most the pause
//! they began in.
//!
//! Prior art, read for the design: Stylo's style sharing cache
//! (style/sharing/mod.rs `test_candidate`) shares a whole style between
//! elements its checks and its "revalidation selectors" - chosen by selector
//! shape - call alike. WebKit removed Style::SharingResolver in 2025
//! (99a41c6adea1: sharing whole styles rarely applied to current pages and
//! broke as features were added); Blink its SharedStyleFinder in 2017. Here
//! the match itself says what it read, and one rule that reads more costs
//! one match, not the sharing.
const std = @import("std");
const builtin = @import("builtin");
const css = @import("css");
const element_data = @import("../element_data.zig");
const attribute_names = @import("../attribute_names.zig");
const invariant = @import("invariant");
const sheet_mod = @import("sheet.zig");
const Allocator = std.mem.Allocator;
const Matched = css.cascade.Matched;
const Entry = element_data.Entry;
const NameId = attribute_names.NameId;
const ValueId = element_data.ValueId;

/// An interned path; `untracked` for an element no path stands for.
pub const Path = u32;
pub const unknown: Path = 0;
/// The document node's.
pub const document_path: Path = 1;
pub const untracked: Path = std.math.maxInt(Path);
const first_entry: Path = 2;

const id_name = attribute_names.comptimeLocalId("id");
const class_name = attribute_names.comptimeLocalId("class");

/// The elements a walk resolves before it starts interning: a read of a few
/// elements makes no table.
pub const start_after = 8;

/// A trial: the new paths that end it, the elements for each of which it
/// must have found one repeat to go on, and the elements the walk then does
/// without, after the first trial that did not pay. Of nine saved pages
/// (636 to 15,990 elements) the walk keeps every repeat of seven, 99% and
/// 83% of the other two, and looks at one element in five of a page whose
/// elements are all distinct.
const trial_paths = 128;
const elements_per_repeat = 16;
const first_pause = 128;

/// A rule to match again for every element of the path: the `at`th of the
/// path's matched declarations when it matches.
pub const Retest = struct {
    at: u32,
    /// Bucket coverage proved its subject compound (sheet.Cover).
    covered: bool,
    contents: *const sheet_mod.Contents,
    rule: *const sheet_mod.RuleData,
};

/// One rule for ::before, ::after or ::marker (engine.generatedIn).
pub const GeneratedStep = struct {
    rule: *const sheet_mod.RuleData,
    retest: bool,
};

const State = enum(u8) {
    /// Made for a descendant's path; no element of it was matched yet.
    unseen,
    /// One element was matched.
    seen,
    /// Its answers are recorded.
    recorded,
    /// Its elements have presentational hints, which stand between the rules
    /// of two origins: always matched in full. A style attribute stands after
    /// all of them, and an element adds its own (engine.replayMatched).
    refused,
};

/// What to do with an element of a path.
pub const Mode = enum { record, replay };

const PathEntry = struct {
    parent: Path,
    hash: u32,
    name: *const element_data.ElementName,
    entries: []const Entry,
    state: State = .unseen,
    /// The declarations the path's rules match with, in cascade input
    /// order, the retested rules' among them (`retests`).
    matched: Span = .{},
    retests: Span = .{},
    generated: Span = .{},
};

const Span = struct {
    start: u32 = 0,
    len: u32 = 0,

    fn of(self: Span, items: anytype) @TypeOf(items) {
        return items[self.start..][0..self.len];
    }
};

/// The attribute names and IDs the active sheets' selectors name, anywhere
/// in them, for one build of the sheets (`epoch`). The keys are the
/// selectors' own strings: read only while the epoch holds.
pub const Mentions = struct {
    allocator: Allocator,
    epoch: ?u64 = null,
    // tombstones: cleared whole at each new epoch, no single removal.
    attributes: std.StringHashMapUnmanaged(void) = .empty,
    // tombstones: cleared whole at each new epoch, no single removal.
    ids: std.StringHashMapUnmanaged(void) = .empty,
    /// The answers `namesAttribute` gave for the static names, by their ids.
    asked: StaticNames = .empty,
    named: StaticNames = .empty,

    const StaticNames = std.StaticBitSet(attribute_names.static_records.len);

    pub fn deinit(self: *Mentions) void {
        self.attributes.deinit(self.allocator);
        self.ids.deinit(self.allocator);
    }

    /// Emptied, for a new build of the sheets: `epoch` is set once every
    /// sheet was added.
    pub fn begin(self: *Mentions) void {
        self.epoch = null;
        self.attributes.clearRetainingCapacity();
        self.ids.clearRetainingCapacity();
        self.asked = .empty;
        self.named = .empty;
    }

    pub fn addContents(self: *Mentions, contents: *const sheet_mod.Contents) Allocator.Error!void {
        for (contents.naming.items) |index| _ = try sheet_mod.eachNamed(contents.rules.items[index].complex, self, take);
    }

    fn take(self: *Mentions, named: sheet_mod.Named) Allocator.Error!bool {
        switch (named) {
            .attribute => |lower_name| try self.attributes.put(self.allocator, lower_name, {}),
            .id => |id| try self.ids.put(self.allocator, id, {}),
        }
        return true;
    }

    fn namesAttribute(self: *const Mentions, local_name: []const u8) bool {
        var buffer: [64]u8 = undefined;
        if (local_name.len > buffer.len) return true;
        return self.attributes.contains(std.ascii.lowerString(&buffer, local_name));
    }

    fn namesStatic(self: *Mentions, id: NameId) bool {
        const index = @backingInt(id);
        if (!self.asked.isSet(index)) {
            self.asked.set(index);
            self.named.setValue(index, self.namesAttribute(attribute_names.staticRecord(id).local_name));
        }
        return self.named.isSet(index);
    }
};

/// One walk's paths and recorded answers: a TreeStyleReader's, emptied
/// whenever its prepared inputs move. It borrows - name records, attribute
/// lists, their names' ids, rules - what cannot change while those inputs
/// hold.
pub const Memo = struct {
    entries: std.ArrayList(PathEntry) = .empty,
    matched: std.ArrayList(Matched) = .empty,
    retests: std.ArrayList(Retest) = .empty,
    generated: std.ArrayList(GeneratedStep) = .empty,
    /// Open addressing, linear probing, at most half full: an entry's index
    /// plus one, or 0.
    table: []u32 = &.{},
    /// The elements the walk resolved under these inputs, and how many it
    /// resolves before it looks for paths (`looks`).
    resolved: u32 = 0,
    look_after: u32 = start_after,
    /// The elements the next trial that does not pay is followed by.
    pause: u32 = first_pause,
    trial: Trial = .{},
    /// Whether the sheets name a dynamic attribute name: the last answers,
    /// by the name's id (`dynamic_kept` of them, once there is a table).
    dynamic_names: []DynamicName = &.{},
    /// The path being recorded is one no element may take.
    refuse: bool = false,

    /// The most paths one walk keeps (a table of 8,192 slots), and the most
    /// declarations.
    const max_entries = 4096;
    const max_matched = 32768;
    /// The largest table `clear` keeps for the reader's next walk: a layout
    /// pass's reader lives as long as its document.
    const kept_table = 2048;
    const dynamic_kept = 16;

    const Trial = struct { paths: u32 = 0, elements: u32 = 0, repeats: u32 = 0 };
    const DynamicName = struct { id: ?NameId = null, named: bool = false };

    pub fn deinit(self: *Memo, allocator: Allocator) void {
        self.entries.deinit(allocator);
        self.matched.deinit(allocator);
        self.retests.deinit(allocator);
        self.generated.deinit(allocator);
        if (self.table.len != 0) allocator.free(self.table);
        if (self.dynamic_names.len != 0) allocator.free(self.dynamic_names);
        self.* = .{};
    }

    /// Everything known goes: the inputs moved. (The lengths set directly:
    /// no ReleaseSafe fill of the dropped items.)
    pub fn clear(self: *Memo, allocator: Allocator) void {
        self.resolved = 0;
        self.look_after = start_after;
        self.pause = first_pause;
        self.trial = .{};
        if (self.table.len == 0) return;
        if (self.table.len > kept_table) return self.deinit(allocator);
        @memset(self.dynamic_names, .{});
        self.entries.items.len = 0;
        self.matched.items.len = 0;
        self.retests.items.len = 0;
        self.generated.items.len = 0;
        @memset(self.table, 0);
    }

    /// One more element is resolved: whether the walk looks for its path.
    pub inline fn looks(self: *Memo) bool {
        self.resolved +|= 1;
        return self.resolved > self.look_after;
    }

    /// The walk resolves `count` elements before it looks for a path.
    pub fn lookAfter(self: *Memo, count: usize) void {
        self.look_after = @max(self.look_after, @as(u32, @intCast(@min(count, std.math.maxInt(u32)))));
    }

    /// What the element of `path` being matched does: records its answers,
    /// takes them, or neither.
    pub fn modeOf(self: *Memo, path: Path) ?Mode {
        self.trial.elements += 1;
        defer if (self.trial.paths >= trial_paths) self.judge();
        const entry = self.entryOf(path) orelse return null;
        switch (entry.state) {
            .unseen => {
                entry.state = .seen;
                return null;
            },
            .refused => return null,
            .seen, .recorded => self.trial.repeats += 1,
        }
        if (entry.state == .recorded) return .replay;
        return if (self.matched.items.len < max_matched) .record else null;
    }

    /// The trial's end: with too few repeats the walk stops looking for a
    /// while, longer each time, and starts another.
    noinline fn judge(self: *Memo) void {
        if (self.trial.repeats * elements_per_repeat < self.trial.elements) {
            self.look_after = self.resolved +| self.pause;
            self.pause *|= 2;
        }
        self.trial = .{};
    }

    /// The path of the element `view` under `parent`, made when new;
    /// `untracked` past the cap, and for an element whose class is an SVG
    /// animation's: its attributes do not say what matches it.
    pub fn pathOf(self: *Memo, allocator: Allocator, parent: Path, view: element_data.View, mentions: *Mentions, quirks: bool) Allocator.Error!Path {
        if (view.hasAnimatedClass()) return untracked;
        var entries = view.data.stored();
        const tables = view.tables();
        if (self.dynamic_names.len == 0) {
            self.dynamic_names = try allocator.alloc(DynamicName, dynamic_kept);
            @memset(self.dynamic_names, .{});
        }
        if (self.table.len == 0) try self.grow(allocator, 128);
        var h: u64 = (@as(u64, parent) << 32 | view.name.number) *% 0x9e3779b97f4a7c15;
        for (entries, 0..) |entry, index| {
            var kept: u32 = std.math.maxInt(u32);
            if (self.keptValue(mentions, tables, entry, quirks)) |value| {
                // A style attribute nobody has read has its value made for the
                // selector that names it, in the entries the paths keep: a list
                // of the element's own from here, if it was everybody's
                // (element_data.AttributeList.styled), which has no other entry.
                if (value == .unwritten) {
                    kept = @backingInt((try view.writtenAt(index)).value);
                    entries = view.data.stored();
                } else kept = @backingInt(value);
            }
            h ^= h >> 32;
            h = (h ^ (@as(u64, @backingInt(entry.name)) << 32 | kept)) *% 0xff51afd7ed558ccd;
        }
        const hash: u32 = @truncate(h >> 32);
        const mask = self.table.len - 1;
        var slot: usize = hash & mask;
        while (self.table[slot] != 0) : (slot = (slot + 1) & mask) {
            const index = self.table[slot] - 1;
            const known = &self.entries.items[index];
            // The hash finds a candidate; the whole key decides.
            if (known.hash == hash and known.parent == parent and known.name == view.name and
                self.sameAttributes(mentions, tables, known.entries, entries, quirks)) return first_entry + index;
        }
        if (self.entries.items.len >= max_entries) return untracked;
        try self.entries.append(allocator, .{ .parent = parent, .hash = hash, .name = view.name, .entries = entries });
        self.trial.paths += 1;
        self.table[slot] = @intCast(self.entries.items.len);
        const path: Path = first_entry + @as(u32, @intCast(self.entries.items.len - 1));
        if (self.entries.items.len * 2 > self.table.len) try self.grow(allocator, self.table.len * 4);
        return path;
    }

    /// Whether two elements' attribute lists are one path's: the same names
    /// in the same order, and the same values where a selector can tell
    /// them apart.
    fn sameAttributes(self: *Memo, mentions: *Mentions, tables: element_data.Tables, a: []const Entry, b: []const Entry, quirks: bool) bool {
        if (a.len != b.len) return false;
        if (a.ptr == b.ptr) return true;
        for (a, b) |x, y| {
            if (x.name != y.name) return false;
            if (x.value == y.value) continue;
            if (self.keptValue(mentions, tables, x, quirks) != null or self.keptValue(mentions, tables, y, quirks) != null) return false;
        }
        return true;
    }

    /// The value of `entry` where a selector can tell it from another - a
    /// class always, an ID one names, any other attribute one names - else
    /// null: only the attribute's presence is the path's.
    fn keptValue(self: *Memo, mentions: *Mentions, tables: element_data.Tables, entry: Entry, quirks: bool) ?ValueId {
        if (entry.name == class_name) return entry.value;
        if (if (entry.name.isStatic()) mentions.namesStatic(entry.name) else self.namesDynamic(mentions, tables, entry.name)) return entry.value;
        // In quirks mode an ID selector compares ASCII case-insensitively.
        if (entry.name == id_name and (quirks or mentions.ids.contains(tables.value(entry.value)))) return entry.value;
        return null;
    }

    fn namesDynamic(self: *Memo, mentions: *const Mentions, tables: element_data.Tables, id: NameId) bool {
        const last = &self.dynamic_names[@backingInt(id) % dynamic_kept];
        if (last.id == null or last.id.? != id) last.* = .{ .id = id, .named = mentions.namesAttribute(tables.name(id).local_name) };
        return last.named;
    }

    fn grow(self: *Memo, allocator: Allocator, len: usize) Allocator.Error!void {
        const table = try allocator.alloc(u32, len);
        @memset(table, 0);
        for (self.entries.items, 1..) |*entry, i| {
            var slot: usize = entry.hash & (len - 1);
            while (table[slot] != 0) slot = (slot + 1) & (len - 1);
            table[slot] = @intCast(i);
        }
        if (self.table.len != 0) allocator.free(self.table);
        self.table = table;
    }

    fn entryOf(self: *Memo, path: Path) ?*PathEntry {
        if (path < first_entry or path == untracked) return null;
        return &self.entries.items[path - first_entry];
    }

    pub const Recorded = struct {
        matched: []const Matched,
        retests: []const Retest,
        generated: []const GeneratedStep,
    };

    /// The answers recorded for `path` (`modeOf`: replay).
    pub fn recorded(self: *Memo, path: Path) Recorded {
        const entry = self.entryOf(path).?;
        invariant.assert(entry.state == .recorded, @src());
        return .{
            .matched = entry.matched.of(self.matched.items),
            .retests = entry.retests.of(self.retests.items),
            .generated = entry.generated.of(self.generated.items),
        };
    }

    pub fn beginRecording(self: *Memo, path: Path) void {
        self.refuse = false;
        const entry = self.entryOf(path).?;
        entry.matched = .{ .start = @intCast(self.matched.items.len) };
        entry.retests = .{ .start = @intCast(self.retests.items.len) };
        entry.generated = .{ .start = @intCast(self.generated.items.len) };
    }

    /// Note a candidate rule of the element of `path` being recorded: its
    /// declarations when its match held on the path alone, a rule to match
    /// again when it read more.
    pub fn note(self: *Memo, allocator: Allocator, path: Path, declared: Matched, retest: ?Retest) Allocator.Error!void {
        if (retest) |again| {
            var r = again;
            r.at = @intCast(self.matched.items.len - self.entryOf(path).?.matched.start);
            try self.retests.append(allocator, r);
        }
        try self.matched.append(allocator, declared);
    }

    /// The recorded element's answers stand for its path, unless something
    /// but its rules and its style attribute declared for it (`refuse`).
    pub fn endRecording(self: *Memo, path: Path, whole: bool) void {
        const entry = self.entryOf(path).?;
        if (!whole or self.refuse) {
            entry.state = .refused;
            self.matched.items.len = entry.matched.start;
            self.retests.items.len = entry.retests.start;
            self.generated.items.len = entry.generated.start;
            return;
        }
        entry.matched.len = @intCast(self.matched.items.len - entry.matched.start);
        // A block of the element's own passes to no other: its owner rewrites it
        // in place, and its address is another's once it goes.
        if (builtin.mode == .debug) for (entry.matched.of(self.matched.items)) |*declared| invariant.assert(!declared.source.per_element, @src());
        entry.retests.len = @intCast(self.retests.items.len - entry.retests.start);
        entry.generated.len = @intCast(self.generated.items.len - entry.generated.start);
        entry.state = .recorded;
    }
};

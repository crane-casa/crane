//! What the browser's process holds of a tab whose page has a process of its own, at
//! every moment (GitHub #691): its session history and its window. That process may end
//! without a word, and the tab is made again with both in its next one.
//!
//! All three browsers hold the session history outside of the page's process: Chrome in the
//! NavigationController, told at each commit and, of scrolling and forms, by UpdateState;
//! Firefox in the parent's SessionHistoryEntry; WebKit in the UI process's
//! WebBackForwardList, told by BackForwardUpdateItem. In Crane the history is the page's
//! process's still, which runs its algorithms, and the browser is told of each entry that has
//! changed when the turn that changed it is over (`Teller`), ahead of whatever the
//! page says later.
//!
//! The browser keeps the entries as they were said, bytes by their ids, and reads them when
//! the tab needs them (`Held`): a history that cannot be read then is none, and the
//! tab is loaded by its address.

const std = @import("std");
const Allocator = std.mem.Allocator;
/// (Public for the tests.)
pub const joint_history = @import("html").navigation.joint_history;
const navigate_steps = @import("html").navigation.navigate_steps;
const viewport = @import("browser").viewport;
const wire = @import("ipc").wire;
const sorting = @import("sorting");
const host_bridge = @import("host_bridge.zig");

const JointHistory = joint_history.JointHistory;
const Description = joint_history.Description;

/// How many bytes a page may have the browser hold for its history, `entry_cost` for each entry beside its own: more than any
/// history has, so what goes past them is none. A tab keeps `joint_history.max_steps` steps, and a page has as many entries in one as it has frames.
pub const max_bytes = 256 * 1024 * 1024;
/// About what the lists of `Held` take for one entry.
const entry_cost = 128;

/// How many bytes of what pages keep in the entries of a tab its page's process has the browser hold: their states, what their form controls had, the markup
/// of their srcdoc documents. That of the entries nearest to the one shown is told, and the others stay with the page: it goes on with all of it, and its
/// tab's next page, if it ends, has the nearest.
///
/// The specification has no limit for a state. In all three browsers the browser's process holds them too. WebKit gives a page 64 MB for all that it ever
/// adds, and a QuotaExceededError behind them (WebCore/page/History.cpp, `defaultTotalStateObjectPayloadLimit`), Firefox 16 MB for one state, and an error
/// for a longer one (nsDocShell.cpp, browser.history.maxStateObjectSize), and Chrome's pushState() (blink's history.cc) no limit. Of a hundred states of
/// 3 MB Chrome 160 and Firefox 162 take all, and Safari 27.3 the first 22 (asked December 28, 2026). So none is refused here, and no page makes the browser
/// hold more than this.
pub const most_kept = 64 * 1024 * 1024;

/// What has changed of a tab's session history since the last word of it.
pub const HistoryChange = struct {
    top: u64,
    current_step: u32,
    listed_step: u32,
    /// The number of the page's next entry, as of this word. It may have given more since (`Teller.next_id`).
    next_id: u64,
    /// All of its entries by their ids, in list order.
    order: []const u64,
    /// Those that are new or not as they were said before.
    entries: []const Entry,
    nested: []const Description.DescribedNested,

    /// A `joint_history.Described`, as bytes.
    pub const Entry = struct { id: u64, bytes: []const u8 };

    pub fn wireCheck(self: *const HistoryChange) bool {
        return self.entries.len <= self.order.len;
    }
};

/// In the page's process: what was said of one tab.
pub const Teller = struct {
    /// Of `JointHistory.entries.version`; null: nothing was said yet.
    version: ?u64 = null,
    /// The entries that the browser has, by their ids.
    said: std.AutoArrayHashMapUnmanaged(u64, Said) = .empty,
    /// The last word but for its entries and its `next_id`, as bytes. OWNED.
    rest: []const u8 = &.{},
    /// Of the last word. A frame that a script makes takes numbers for its entries, and none of them is told
    /// (`JointHistory.outlivesDocument`): nobody but the page has heard of those, and the tab's next page may give them again.
    next_id: u64 = 0,
    /// How often it was told.
    turn: u32 = 0,
    window: ?viewport.WindowBounds = null,
    /// `most_kept`, but in a test.
    most_kept: usize = most_kept,

    const Said = struct {
        /// The last turn that had it in the list.
        turn: u32,
        /// It was told otherwise than it is (`JointHistory.Line`).
        altered: bool,
        /// With what its page keeps in it (`nearest`).
        whole: bool,
    };

    pub fn deinit(self: *Teller, allocator: Allocator) void {
        self.said.deinit(allocator);
        allocator.free(self.rest);
        self.* = .{};
    }

    /// What `history` has that was not said; null where that is nothing: its version moves wherever something may have changed. It is
    /// taken for said. Its texts are the history's, or stand in `arena`.
    pub fn changeOf(self: *Teller, allocator: Allocator, arena: Allocator, history: *JointHistory) !?HistoryChange {
        const version = history.entries.version;
        if (self.version == version) return null;
        const lines = try history.describeLines(arena);
        const whole = try nearest(arena, &lines, self.most_kept);
        const order = try arena.alloc(u64, lines.items.len);
        var entries: std.ArrayListUnmanaged(HistoryChange.Entry) = .empty;
        // Nothing is said of any that is told now unless all of it is.
        errdefer self.version = null;
        try self.said.ensureUnusedCapacity(allocator, lines.items.len);
        const everything = self.version == null;
        self.turn +%= 1;
        for (lines.items, order, 0..) |*line, *id, i| {
            id.* = line.entry.id;
            const now: Said = .{ .turn = self.turn, .altered = line.altered, .whole = whole == null or whole.?[i] };
            const slot = self.said.getOrPutAssumeCapacity(line.entry.id);
            const as_it_was = slot.found_existing and !everything and !now.altered and !slot.value_ptr.altered and now.whole == slot.value_ptr.whole and line.entry.version <= self.version.?;
            slot.value_ptr.* = now;
            if (as_it_was) continue;
            const described = try line.described(arena);
            try entries.append(arena, .{ .id = line.entry.id, .bytes = try wire.encode(arena, joint_history.Described, if (now.whole) described else bare(described)) });
        }
        var at = self.said.count();
        while (self.said.count() > lines.items.len) {
            at -= 1;
            if (self.said.values()[at].turn != self.turn) self.said.swapRemoveAt(at);
        }
        const described = &lines.description;
        var change: HistoryChange = .{ .top = described.top, .current_step = described.current_step, .listed_step = described.listed_step, .next_id = 0, .order = order, .entries = &.{}, .nested = described.nested };
        const rest = try wire.encode(arena, HistoryChange, change);
        if (!std.mem.eql(u8, rest, self.rest)) {
            const kept = try allocator.dupe(u8, rest);
            allocator.free(self.rest);
            self.rest = kept;
        } else if (!everything and entries.items.len == 0 and (described.next_id == self.next_id or !lines.names_others)) {
            self.version = version;
            return null;
        }
        self.version = version;
        self.next_id = described.next_id;
        change.next_id = described.next_id;
        change.entries = entries.items;
        return change;
    }
};

/// How many bytes that is told of `entry` are what its page keeps in it, or what its frame has as an attribute.
fn keptIn(entry: *const joint_history.Entry) usize {
    var bytes = lengthOf(&entry.state) + lengthOf(&entry.api_state);
    if (entry.persisted_user_state) |its| bytes += its.len;
    if (entry.resource) |markup| if (navigate_steps.matchesAboutSrcdoc(entry.url)) {
        bytes += markup.len;
    };
    return bytes;
}

fn lengthOf(state: *const joint_history.SerializedState) usize {
    return switch (state.*) {
        .string, .bytes => |bytes| bytes.len,
        else => 0,
    };
}

/// `entry` without that: as it is where a page never gave it anything, and with its frame's attribute in the place of its markup.
fn bare(entry: joint_history.Described) joint_history.Described {
    var made = entry;
    made.state = .null;
    made.api_state = .undefined;
    made.persisted_user_state = null;
    if (entry.resource != null and navigate_steps.matchesAboutSrcdoc(entry.url)) {
        made.resource = null;
        made.markup_left_out = true;
    }
    return made;
}

/// Which entries of a history are told with what pages keep in them: the nearest to the step that it is at, as long as `most` bytes have room for theirs.
/// Null: all are. Of two that are as near, the one behind comes first.
fn nearest(arena: Allocator, lines: *const JointHistory.Lines, most: usize) Allocator.Error!?[]const bool {
    var bytes: usize = 0;
    for (lines.items) |*line| bytes += keptIn(line.entry);
    if (bytes <= most) return null;
    const current = lines.description.current_step;

    const Far = struct {
        /// How many steps away the page is that it is of, or a frame of which it is of; then how many it is itself.
        page: u32,
        own: u32,
        index: usize,

        fn isNearer(_: void, a: @This(), b: @This()) bool {
            return if (a.page != b.page) a.page < b.page else a.own < b.own;
        }
    };
    const far = try arena.alloc(Far, lines.items.len);
    // By its document state: the navigable that a page is in, and how far its nearest entry is.
    var pages: std.AutoHashMapUnmanaged(u64, struct { navigable: u64, distance: u32 }) = .empty;
    // An entry is shown until its navigable has the next.
    var next: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    var i = lines.items.len;
    while (i > 0) {
        i -= 1;
        const line = &lines.items[i];
        const navigable = line.entry.navigable;
        const last = line.until orelse if (next.get(navigable)) |step| step -| 1 else std.math.maxInt(u32);
        if (line.until == null) try next.put(arena, navigable, line.step);
        const own = if (line.step > current) line.step - current else current -| last;
        far[i] = .{ .page = own, .own = own, .index = i };
        const page = try pages.getOrPut(arena, line.entry.document_state);
        page.value_ptr.* = .{ .navigable = navigable, .distance = if (page.found_existing) @min(page.value_ptr.distance, own) else own };
    }
    var containers: std.AutoHashMapUnmanaged(u64, u64) = .empty;
    for (lines.description.nested) |frame| try containers.put(arena, frame.navigable, frame.document_state);
    for (lines.items, far) |*line, *of| {
        var page = pages.get(line.entry.document_state).?;
        for (0..containers.count()) |_| page = pages.get(containers.get(page.navigable) orelse break) orelse break;
        of.page = page.distance;
    }
    sorting.stable(Far, far, {}, Far.isNearer);

    const whole = try arena.alloc(bool, far.len);
    var room = most;
    for (far) |of| {
        const own = keptIn(lines.items[of.index].entry);
        whole[of.index] = own <= room;
        if (own <= room) room -= own;
    }
    return whole;
}

/// In the browser's process: what is held of one tab.
pub const Held = struct {
    /// The entries, in no order. OWNED, as all below, by the allocator that the functions are given.
    entries: std.AutoArrayHashMapUnmanaged(u64, Entry) = .empty,
    /// How often it was told.
    turn: u32 = 0,
    bytes: usize = 0,
    order: []u64 = &.{},
    nested: []u8 = &.{},
    top: u64 = 0,
    current_step: u32 = 0,
    listed_step: u32 = 0,
    next_id: u64 = 0,
    window: ?viewport.WindowBounds = null,

    const Entry = struct {
        /// A `joint_history.Described`, as it was said. OWNED.
        bytes: []u8,
        /// The last turn whose list had it.
        turn: u32,
    };

    pub fn deinit(self: *Held, allocator: Allocator) void {
        self.dropHistory(allocator);
        self.* = .{};
    }

    fn dropHistory(self: *Held, allocator: Allocator) void {
        for (self.entries.values()) |entry| allocator.free(entry.bytes);
        self.entries.deinit(allocator);
        allocator.free(self.order);
        allocator.free(self.nested);
        self.* = .{ .window = self.window };
    }

    /// What the page's process says takes the place of what was held. `error.Malformed`: it is no
    /// change of that - an entry that nobody has said, one twice - and its process is to end.
    pub fn take(self: *Held, allocator: Allocator, change: *const HistoryChange) wire.Error!void {
        const nested = try wire.encode(allocator, []const Description.DescribedNested, change.nested);
        errdefer allocator.free(nested);
        const order = try allocator.dupe(u64, change.order);
        errdefer allocator.free(order);
        // Those that are said: a few, as a rule. Nothing that is held is another before nothing fails any more.
        const Fresh = struct { bytes: []u8, listed: bool = false };
        var fresh: std.AutoArrayHashMapUnmanaged(u64, Fresh) = .empty;
        defer fresh.deinit(allocator);
        errdefer for (fresh.values()) |said| allocator.free(said.bytes);
        try fresh.ensureTotalCapacity(allocator, change.entries.len);
        for (change.entries) |said| {
            if (fresh.contains(said.id)) return error.Malformed;
            fresh.putAssumeCapacity(said.id, .{ .bytes = try allocator.dupe(u8, said.bytes) });
        }
        try self.entries.ensureUnusedCapacity(allocator, change.entries.len);
        self.turn +%= 1;
        var bytes: usize = 0;
        var found: usize = 0;
        for (change.order) |id| {
            const held = self.entries.getPtr(id);
            if (fresh.getPtr(id)) |said| {
                if (said.listed) return error.Malformed;
                said.listed = true;
                found += 1;
                bytes += entry_cost + said.bytes.len;
            } else {
                const before = held orelse return error.Malformed;
                if (before.turn == self.turn) return error.Malformed;
                bytes += entry_cost + before.bytes.len;
            }
            if (held) |before| before.turn = self.turn;
        }
        if (found != fresh.count()) return error.Malformed;
        if (bytes > max_bytes) return error.Malformed;

        for (fresh.keys(), fresh.values()) |id, said| {
            const slot = self.entries.getOrPutAssumeCapacity(id);
            if (slot.found_existing) allocator.free(slot.value_ptr.bytes);
            slot.value_ptr.* = .{ .bytes = said.bytes, .turn = self.turn };
        }
        fresh.clearRetainingCapacity();
        var at = self.entries.count();
        while (self.entries.count() > order.len) {
            at -= 1;
            if (self.entries.values()[at].turn == self.turn) continue;
            allocator.free(self.entries.values()[at].bytes);
            self.entries.swapRemoveAt(at);
        }
        allocator.free(self.order);
        allocator.free(self.nested);
        self.bytes = bytes;
        self.order = order;
        self.nested = nested;
        self.top = change.top;
        self.current_step = change.current_step;
        self.listed_step = change.listed_step;
        self.next_id = change.next_id;
    }

    /// The history, for the tab's next page; null where there is none that can be read.
    pub fn history(self: *const Held, allocator: Allocator) ?joint_history.Saved {
        if (self.order.len == 0) return null;
        var arena_state: std.heap.ArenaAllocator = .init(allocator);
        defer arena_state.deinit();
        return self.read(allocator, arena_state.allocator()) catch null;
    }

    fn read(self: *const Held, allocator: Allocator, arena: Allocator) !joint_history.Saved {
        const entries = try arena.alloc(joint_history.Described, self.order.len);
        for (self.order, entries) |id, *entry| {
            entry.* = try wire.decode(self.entries.get(id).?.bytes, arena, joint_history.Described);
            if (entry.id != id) return error.Malformed;
        }
        const nested = try wire.decode(self.nested, arena, []const Description.DescribedNested);
        return .of(allocator, &.{ .entries = entries, .nested = nested, .top = self.top, .current_step = self.current_step, .listed_step = self.listed_step, .next_id = self.next_id });
    }
};

/// A history as the browser lists it (Page.getNavigationHistory).
pub const Listed = struct { entries: []host_bridge.Browser.NavigationHistoryEntry, current: usize };

/// The entries of `saved` as the browser lists them, OWNED one by
/// one and as a list, and which is the current one: read from a history made of it, by
/// the page's own rules.
pub fn listed(allocator: Allocator, saved: *const joint_history.Saved) !Listed {
    var joint: JointHistory = .init(allocator);
    defer joint.deinit();
    try joint.addInitialEntry(saved.top, "about:blank", null, "null");
    try joint.restore(saved.top, saved, .kept);
    // A script may just have added more than a history keeps (`JointHistory.describeLines`).
    _ = joint.forgetSteps();
    var list: std.ArrayList(joint_history.NavigationEntry) = .empty;
    defer list.deinit(allocator);
    const current = try joint.navigationEntries(allocator, &list);
    const entries = try allocator.alloc(host_bridge.Browser.NavigationHistoryEntry, list.items.len);
    var made: usize = 0;
    errdefer {
        for (entries[0..made]) |entry| free(allocator, entry);
        allocator.free(entries);
    }
    for (list.items, entries) |entry, *out| {
        out.* = try copy(allocator, entry);
        made += 1;
    }
    return .{ .entries = entries, .current = current };
}

/// Whether the entry `id` of `saved`, as `listed` names it, is of another document than the one that is shown (Browser.isOfAnotherDocument). Not: there is no such entry, or
/// the page stays and goes to another place of itself.
pub fn isOfAnotherDocument(allocator: Allocator, saved: *const joint_history.Saved, id: u64) !bool {
    var joint: JointHistory = .init(allocator);
    defer joint.deinit();
    try joint.addInitialEntry(saved.top, "about:blank", null, "null");
    try joint.restore(saved.top, saved, .kept);
    const its = joint.entryAt(saved.top, joint.stepOfRecord(id) orelse return false) orelse return false;
    const shown = joint.activeEntry(saved.top) orelse return false;
    return its.document_state != shown.document_state;
}

fn copy(allocator: Allocator, entry: joint_history.NavigationEntry) Allocator.Error!joint_history.NavigationEntry {
    const url = try allocator.dupe(u8, entry.url);
    errdefer allocator.free(url);
    const title = try allocator.dupe(u8, entry.title);
    errdefer allocator.free(title);
    return .{ .id = entry.id, .url = url, .title = title, .transition = entry.transition, .user_typed_url = try allocator.dupe(u8, entry.user_typed_url) };
}

fn free(allocator: Allocator, entry: joint_history.NavigationEntry) void {
    allocator.free(entry.url);
    allocator.free(entry.title);
    allocator.free(entry.user_typed_url);
}

const testing = std.testing;

/// `history` is told of, and `held` is what the browser has then.
fn expectHeld(teller: *Teller, held: *Held, history: *JointHistory) !usize {
    return expectHeldBut(teller, held, history, null);
}

/// `expectHeld`, where the entries of the steps `kept` have what pages keep in them, and the others have not (null: all have).
fn expectHeldBut(teller: *Teller, held: *Held, history: *JointHistory, kept: ?[]const u32) !usize {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var said: usize = 0;
    if (try teller.changeOf(testing.allocator, arena, history)) |change| {
        said = change.entries.len;
        // As it crosses.
        const bytes = try wire.encode(arena, HistoryChange, change);
        try held.take(testing.allocator, &try wire.decode(bytes, arena, HistoryChange));
    }
    var has = held.history(testing.allocator).?;
    defer has.deinit(testing.allocator);
    var now = try history.describe(arena);
    if (kept) |steps| {
        const entries = try arena.dupe(joint_history.Described, now.entries);
        for (entries) |*entry| if (std.mem.indexOfScalar(u32, steps, entry.step) == null) {
            entry.state = .null;
            entry.api_state = .undefined;
            entry.persisted_user_state = null;
            if (entry.resource == null) continue;
            entry.resource = null;
            entry.markup_left_out = true;
        };
        now.entries = entries;
    }
    var saved: joint_history.Saved = try .of(testing.allocator, &now);
    defer saved.deinit(testing.allocator);
    try testing.expectEqualDeep(try saved.describe(arena), try has.describe(arena));
    return said;
}

/// A state of `length` bytes.
fn stateOf(length: usize) !joint_history.SerializedState {
    const text = try testing.allocator.alloc(u8, length);
    @memset(text, 's');
    return .{ .string = text };
}

test "the browser holds a tab's history as it is, told of the entries that changed and no others" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    var teller: Teller = .{};
    defer teller.deinit(testing.allocator);
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    try testing.expectEqual(null, held.history(testing.allocator));

    try history.addInitialEntry(1, "about:blank", null, "null");
    try testing.expectEqual(1, try expectHeld(&teller, &held, &history));
    for ([_][]const u8{ "http://a.test/1", "http://a.test/2", "http://a.test/3" }) |url| try history.commitDocument(1, url, null, "http://a.test", .push);
    try testing.expectEqual(3, try expectHeld(&teller, &held, &history));
    // Nothing has changed.
    try testing.expectEqual(0, try expectHeld(&teller, &held, &history));
    // One has.
    history.recordTitle("the third");
    try testing.expectEqual(1, try expectHeld(&teller, &held, &history));
    // The browser goes back: no entry is another one.
    history.setCurrentStep(1);
    try testing.expectEqual(0, try expectHeld(&teller, &held, &history));
    // What was ahead goes.
    try history.commitDocument(1, "http://a.test/4", null, "http://a.test", .push);
    try testing.expectEqual(1, try expectHeld(&teller, &held, &history));
    try testing.expectEqual(3, held.order.len);

    var saved = held.history(testing.allocator).?;
    defer saved.deinit(testing.allocator);
    const list = try listed(testing.allocator, &saved);
    defer {
        for (list.entries) |entry| free(testing.allocator, entry);
        testing.allocator.free(list.entries);
    }
    try testing.expectEqual(2, list.current);
    try testing.expectEqualStrings("http://a.test/4", list.entries[2].url);
}

/// Whether `history` has anything to tell. The browser hears it, and has what the page has.
fn tells(teller: *Teller, held: *Held, history: *JointHistory) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const change = (try teller.changeOf(testing.allocator, arena_state.allocator(), history)) orelse return false;
    try held.take(testing.allocator, &change);
    try testing.expectEqual(history.next_id, held.next_id);
    return true;
}

test "a frame that a script makes, loads and takes away is nothing to tell" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    var teller: Teller = .{};
    defer teller.deinit(testing.allocator);
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    try history.addInitialEntry(1, "http://a.test/", null, "http://a.test");
    try testing.expect(try tells(&teller, &held, &history));
    // Its entries go with its page, and the tab's next page never has it.
    for (2..5) |frame| {
        try history.addChildInitialEntry(frame, 1, "about:blank", null, "http://a.test", .{ .place = .by_script });
        try testing.expect(!try tells(&teller, &held, &history));
        try history.commitDocument(frame, "http://a.test/frame", null, "http://a.test", .replace);
        try testing.expect(!try tells(&teller, &held, &history));
        history.removeNavigable(frame);
        try testing.expect(!try tells(&teller, &held, &history));
    }
    // Nor is a step that is the one before again.
    history.setCurrentStep(0);
    try testing.expect(!try tells(&teller, &held, &history));

    // A step of its own is one that a client can name: no other entry has that number later.
    try history.addChildInitialEntry(5, 1, "about:blank", null, "http://a.test", .{ .place = .by_script });
    try testing.expect(!try tells(&teller, &held, &history));
    try history.commitDocument(5, "http://a.test/frame", null, "http://a.test", .push);
    try testing.expect(try tells(&teller, &held, &history));
    history.setCurrentStep(1);
    try testing.expect(!try tells(&teller, &held, &history));

    // One that is in the markup is told: the tab's next page takes it up again.
    try history.addChildInitialEntry(6, 1, "http://a.test/frame", null, "http://a.test", .{ .place = .{ .frame = 0 } });
    try testing.expect(try tells(&teller, &held, &history));
    try history.commitDocument(1, "http://a.test/2", null, "http://a.test", .push);
    try testing.expect(try tells(&teller, &held, &history));
}

test "a history of a hundred pages crosses, with the frames of each" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    var teller: Teller = .{};
    defer teller.deinit(testing.allocator);
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    try history.addInitialEntry(1, "http://a.test/", null, "http://a.test");
    var frames: [50]u64 = undefined;
    for (0..100) |page| {
        if (page > 0) try history.commitDocument(1, "http://a.test/page", null, "http://a.test", .push);
        for (&frames, 0..) |*frame, i| {
            frame.* = 2 + page * frames.len + i;
            try history.addChildInitialEntry(frame.*, 1, "http://a.test/frame", null, "http://a.test", .{ .place = .{ .frame = @intCast(i) } });
        }
        // They stay in the history as their page is left.
        _ = history.leaveWithDocument(&frames);
    }
    try testing.expectEqual(100 + 100 * frames.len, try expectHeld(&teller, &held, &history));
}

test "what pages keep in their entries is told of those nearest to the one shown, and no more than there is room for" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    var teller: Teller = .{ .most_kept = 700 };
    defer teller.deinit(testing.allocator);
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    try history.addInitialEntry(1, "http://a.test/", null, "http://a.test");
    for (0..9) |_| try history.commitSameDocument(1, "http://a.test/", try stateOf(200), .push, try stateOf(100));
    // Two of them have room.
    try testing.expectEqual(10, try expectHeldBut(&teller, &held, &history, &.{ 8, 9 }));
    // At another step they are others: two are told anew, and two without theirs. Of two as near the one behind comes first.
    history.setCurrentStep(4);
    try testing.expectEqual(4, try expectHeldBut(&teller, &held, &history, &.{ 3, 4 }));
    history.setCurrentStep(0);
    try testing.expectEqual(4, try expectHeldBut(&teller, &held, &history, &.{ 1, 2 }));

    // What the form controls had is the same.
    history.setCurrentStep(3);
    const bytes = try testing.allocator.alloc(u8, 450);
    @memset(bytes, 'f');
    try testing.expect(history.setPersistedUserState(history.currentEntry(1).?.id, bytes));
    history.setCurrentStep(9);
    _ = try expectHeldBut(&teller, &held, &history, &.{ 8, 9 });
    history.setCurrentStep(4);
    _ = try expectHeldBut(&teller, &held, &history, &.{ 4, 5 });

    // A page is shown as long as its frames go on: its entry is as near as theirs.
    try history.addChildInitialEntry(2, 1, "http://a.test/frame", null, "http://a.test", .{ .place = .{ .frame = 0 } });
    for (0..5) |_| try history.commitSameDocument(2, "http://a.test/frame", try stateOf(300), .push, null);
    _ = try expectHeldBut(&teller, &held, &history, &.{ 4, 9 });

    // One that there is no room for keeps nobody else out.
    try history.commitSameDocument(1, "http://a.test/", try stateOf(5000), .push, null);
    _ = try expectHeldBut(&teller, &held, &history, &.{ 4, 9 });
    // The markup of a frame's srcdoc document is the same: the frame has it as its attribute.
    try history.commitDocument(2, "about:srcdoc", null, "http://a.test", .push);
    const markup: [600]u8 = @splat('m');
    try history.setCurrentResource(2, &markup);
    _ = try expectHeldBut(&teller, &held, &history, &.{11});
    for (0..2) |_| try history.commitDocument(1, "http://a.test/next", null, "http://a.test", .push);
    _ = try expectHeldBut(&teller, &held, &history, &.{11});
    try history.commitSameDocument(1, "http://a.test/next", try stateOf(300), .push, null);
    _ = try expectHeldBut(&teller, &held, &history, &.{ 9, 14 });
    // With room for all of them all are told.
    teller.most_kept = 20_000;
    try history.commitSameDocument(1, "http://a.test/", try stateOf(1), .push, null);
    _ = try expectHeld(&teller, &held, &history);
}

test "a mail client that has shown ninety messages of 3 MB, each in a frame of a page of its own, is none that the browser ends" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    const message = try testing.allocator.alloc(u8, 3 * 1024 * 1024);
    defer testing.allocator.free(message);
    @memset(message, 'm');
    for (0..90) |i| {
        if (i == 0) try history.addInitialEntry(1, "http://a.test/", null, "http://a.test") else try history.commitDocument(1, "http://a.test/message", null, "http://a.test", .push);
        const frame: u64 = 2 + i;
        try history.addChildInitialEntry(frame, 1, "about:srcdoc", null, "http://a.test", .{ .place = .{ .frame = 0 } });
        try history.setCurrentResource(frame, message);
        _ = history.leaveWithDocument(&.{frame});
    }
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    {
        var teller: Teller = .{};
        defer teller.deinit(testing.allocator);
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const change = (try teller.changeOf(testing.allocator, arena_state.allocator(), &history)).?;
        try held.take(testing.allocator, &change);
    }
    // The last 21 have theirs: 63 MB.
    var saved = held.history(testing.allocator).?;
    defer saved.deinit(testing.allocator);
    var kept: usize = 0;
    var left_out: usize = 0;
    for (saved.entries) |*entry| if (entry.navigable != 1) {
        kept += @intFromBool(entry.resource != null);
        left_out += @intFromBool(entry.markup_left_out);
        try testing.expectEqual(entry.step >= 69, entry.resource != null);
    };
    try testing.expectEqual(21, kept);
    try testing.expectEqual(69, left_out);
}

test "what is no change of a history that is held is refused, and what was held stays" {
    var history: JointHistory = .init(testing.allocator);
    defer history.deinit();
    var teller: Teller = .{};
    defer teller.deinit(testing.allocator);
    var held: Held = .{};
    defer held.deinit(testing.allocator);
    try history.addInitialEntry(1, "http://a.test/1", null, "http://a.test");
    try history.commitDocument(1, "http://a.test/2", null, "http://a.test", .push);
    _ = try expectHeld(&teller, &held, &history);

    const none: HistoryChange = .{ .top = 1, .current_step = 0, .listed_step = 0, .next_id = 9, .order = &.{}, .entries = &.{}, .nested = &.{} };
    const first = held.order[0];
    for ([_]struct { []const u64, []const HistoryChange.Entry }{
        // One that nobody has said, one twice, one said twice, one that is not in the list.
        .{ &.{ first, 77 }, &.{} },
        .{ &.{ first, first }, &.{} },
        .{ &.{ first, 77 }, &.{ .{ .id = 77, .bytes = "a" }, .{ .id = 77, .bytes = "b" } } },
        .{ &.{first}, &.{.{ .id = 77, .bytes = "a" }} },
    }) |case| {
        var change = none;
        change.order = case[0];
        change.entries = case[1];
        try testing.expectError(error.Malformed, held.take(testing.allocator, &change));
        try testing.expectEqual(2, held.order.len);
    }
    // Bytes that are no entry are found out when the history is needed.
    var change = none;
    change.order = &.{ first, 77 };
    change.entries = &.{.{ .id = 77, .bytes = "no entry" }};
    try held.take(testing.allocator, &change);
    try testing.expectEqual(null, held.history(testing.allocator));
}

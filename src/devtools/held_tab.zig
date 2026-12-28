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
const joint_history = @import("html").navigation.joint_history;
const viewport = @import("browser").viewport;
const wire = @import("ipc").wire;
const host_bridge = @import("host_bridge.zig");

const JointHistory = joint_history.JointHistory;
const Description = joint_history.Description;

/// How many bytes a page may have the browser hold for its history, `entry_cost` for each entry beside its own: more than any
/// history has, so what goes past them is none. A tab keeps `joint_history.max_steps` steps, and a page has as many entries in one as it has frames.
pub const max_bytes = 256 * 1024 * 1024;
/// About what the lists of `Held` take for one entry.
const entry_cost = 128;

/// How many bytes of what pages keep in the entries of a tab - their states, what their form controls had - its page's process has the browser hold.
/// That of the entries nearest to the one shown is told, and the others stay with the page: it goes on with all of it, and its tab's next page, if it
/// ends, has the nearest.
///
/// The specification has no limit for a state. In all three browsers the browser's process holds them too: WebKit gives a page 64 MB for all that it ever
/// adds, and a QuotaExceededError behind them (WebCore/page/History.cpp, `defaultTotalStateObjectPayloadLimit`), Firefox 16 MB for one, and an error for a
/// longer one (nsDocShell.cpp, browser.history.maxStateObjectSize), and Chrome's pushState() (blink's history.cc) none. A page that works in the one is
/// not refused here, and none makes the browser hold more than this (all three read December 28, 2026).
pub const most_kept = 64 * 1024 * 1024;

/// What has changed of a tab's session history since the last word of it.
pub const HistoryChange = struct {
    top: u64,
    current_step: u32,
    listed_step: u32,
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
    /// What was said of each entry, by its id: a hash of its bytes.
    said: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty,
    window: ?viewport.WindowBounds = null,
    /// `most_kept`, but in a test.
    most_kept: usize = most_kept,

    pub fn deinit(self: *Teller, allocator: Allocator) void {
        self.said.deinit(allocator);
        self.* = .{};
    }

    /// What `history` has that was not said; null where that is nothing. It is taken for said.
    /// Its texts are the history's, or stand in `arena`.
    pub fn changeOf(self: *Teller, allocator: Allocator, arena: Allocator, history: *JointHistory) !?HistoryChange {
        const version = history.entries.version;
        if (self.version == version) return null;
        const described = try history.describe(arena);
        const order = try arena.alloc(u64, described.entries.len);
        var entries: std.ArrayListUnmanaged(HistoryChange.Entry) = .empty;
        var said: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;
        errdefer said.deinit(allocator);
        try said.ensureTotalCapacity(allocator, described.entries.len);
        for (described.entries, order) |entry, *id| {
            id.* = entry.id;
            const bytes = try wire.encode(arena, joint_history.Described, entry);
            const hash = std.hash.Wyhash.hash(0, bytes);
            if (self.said.get(entry.id) != hash) try entries.append(arena, .{ .id = entry.id, .bytes = bytes });
            said.putAssumeCapacity(entry.id, hash);
        }
        self.said.deinit(allocator);
        self.said = said;
        self.version = version;
        return .{ .top = described.top, .current_step = described.current_step, .listed_step = described.listed_step, .next_id = described.next_id, .order = order, .entries = entries.items, .nested = described.nested };
    }
};

/// In the browser's process: what is held of one tab.
pub const Held = struct {
    /// The entries, in no order. OWNED, as all below, by the allocator that the functions are given.
    entries: std.AutoArrayHashMapUnmanaged(u64, []u8) = .empty,
    bytes: usize = 0,
    order: []u64 = &.{},
    nested: []u8 = &.{},
    top: u64 = 0,
    current_step: u32 = 0,
    listed_step: u32 = 0,
    next_id: u64 = 0,
    window: ?viewport.WindowBounds = null,

    pub fn deinit(self: *Held, allocator: Allocator) void {
        self.dropHistory(allocator);
        self.* = .{};
    }

    fn dropHistory(self: *Held, allocator: Allocator) void {
        for (self.entries.values()) |bytes| allocator.free(bytes);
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
        var entries: std.AutoArrayHashMapUnmanaged(u64, []u8) = .empty;
        // Those that were held and are, are moved when nothing fails any more.
        var bytes: usize = 0;
        errdefer {
            for (entries.values()) |said| allocator.free(said);
            entries.deinit(allocator);
        }
        try entries.ensureTotalCapacity(allocator, change.order.len);
        for (change.entries) |said| {
            if (entries.contains(said.id)) return error.Malformed;
            if (entries.count() == change.order.len) return error.Malformed;
            entries.putAssumeCapacity(said.id, try allocator.dupe(u8, said.bytes));
        }
        var seen: std.AutoArrayHashMapUnmanaged(u64, void) = .empty;
        defer seen.deinit(allocator);
        try seen.ensureTotalCapacity(allocator, change.order.len);
        for (change.order) |id| {
            if (seen.getOrPutAssumeCapacity(id).found_existing) return error.Malformed;
            const said: []const u8 = entries.get(id) orelse if (self.entries.get(id)) |before| before else return error.Malformed;
            bytes += entry_cost + said.len;
        }
        for (change.entries) |said| if (!seen.contains(said.id)) return error.Malformed;
        if (bytes > max_bytes) return error.Malformed;

        for (change.order) |id| if (!entries.contains(id)) entries.putAssumeCapacity(id, self.entries.fetchSwapRemove(id).?.value);
        for (self.entries.values()) |gone| allocator.free(gone);
        self.entries.deinit(allocator);
        allocator.free(self.order);
        allocator.free(self.nested);
        self.* = .{
            .entries = entries,
            .bytes = bytes,
            .order = order,
            .nested = nested,
            .top = change.top,
            .current_step = change.current_step,
            .listed_step = change.listed_step,
            .next_id = change.next_id,
            .window = self.window,
        };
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
            entry.* = try wire.decode(self.entries.get(id).?, arena, joint_history.Described);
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
    // With room for all of them all are told.
    teller.most_kept = 20_000;
    try history.commitSameDocument(1, "http://a.test/", try stateOf(1), .push, null);
    _ = try expectHeld(&teller, &held, &history);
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

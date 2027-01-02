//! runtime.BrowserScope's slotted supplements (GitHub #598): a supplement
//! read on every style and geometry read - the Browser's platform state -
//! declares a `scope_slot`, and `existing` finds it with one acquire load,
//! with no lock and no search of the supplement list. It is still a
//! supplement: made on first use, ended with the scope in the order it was
//! made, and the same one for every thread.

const std = @import("std");
const runtime = @import("runtime");
const BrowserScope = runtime.BrowserScope;
const testing = std.testing;

/// Records the order supplements end in (each test resets it).
var ended: [8]u8 = undefined;
var ended_count: usize = 0;

fn Supplement(comptime tag: u8, comptime slot: ?BrowserScope.Slot) type {
    return struct {
        const Self = @This();
        pub const scope_slot = if (slot) |s| s else {};
        allocator: std.mem.Allocator,
        owned: []u8,

        pub fn init(allocator: std.mem.Allocator) Self {
            return .{ .allocator = allocator, .owned = allocator.alloc(u8, 16) catch &.{} };
        }

        pub fn deinit(self: *Self) void {
            ended[ended_count] = tag;
            ended_count += 1;
            self.allocator.free(self.owned);
        }
    };
}

const Slotted = Supplement('s', .platform_state);
const Plain = Supplement('p', null);
const Later = Supplement('l', null);

test "bst598: a slotted supplement is found with no lock and no search of the supplement list - the fast path engaged" {
    ended_count = 0;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    _ = try scope.of(Plain);
    const made = try scope.of(Slotted);
    _ = try scope.of(Later);
    // Every lookup that takes the scope's lock and searches its list counts
    // (BrowserScope.locked_lookups): a slotted read takes neither.
    const before = scope.locked_lookups;
    var i: usize = 0;
    while (i < 1000) : (i += 1) try testing.expectEqual(made, scope.existing(Slotted).?);
    try testing.expectEqual(made, try scope.of(Slotted));
    try testing.expectEqual(before, scope.locked_lookups);
    // A plain supplement's read still does.
    _ = scope.existing(Plain);
    try testing.expectEqual(before + 1, scope.locked_lookups);
}

test "a supplement that nobody made is not searched for, and is found from when it is made" {
    ended_count = 0;
    var scope = BrowserScope.init(testing.allocator);
    defer scope.deinit();
    _ = try scope.of(Slotted);
    // Most of what a document's end and a rendering opportunity ask for was never made.
    const before = scope.locked_lookups;
    for (0..1000) |_| try testing.expectEqual(null, scope.existing(Plain));
    try testing.expectEqual(before, scope.locked_lookups);
    const made = try scope.of(Plain);
    try testing.expectEqual(made, scope.existing(Plain).?);
    try testing.expectEqual(null, scope.existing(Later));
}

test "bst598: a slotted supplement is null before it is made, made once, and ends in the order it was made" {
    ended_count = 0;
    var scope = BrowserScope.init(testing.allocator);
    try testing.expect(scope.existing(Slotted) == null);
    _ = try scope.of(Plain);
    const made = try scope.of(Slotted);
    try testing.expectEqual(made, try scope.of(Slotted));
    _ = try scope.of(Later);
    try testing.expectEqual(made, scope.existing(Slotted).?);
    scope.deinit();
    // The last made first, the slotted one in its place.
    try testing.expectEqualStrings("lsp", ended[0..ended_count]);
}

const Asker = struct {
    scope: *BrowserScope,
    got: ?*Slotted = null,

    fn run(self: *Asker) void {
        var i: usize = 0;
        while (i < 1000) : (i += 1) {
            self.got = self.scope.of(Slotted) catch null;
            if (self.scope.existing(Slotted)) |s| std.debug.assert(s == self.got.?);
        }
    }
};

test "bst598: two threads making a slotted supplement at once get one" {
    ended_count = 0;
    var scope = BrowserScope.init(testing.allocator);
    var first: Asker = .{ .scope = &scope };
    var second: Asker = .{ .scope = &scope };
    const t1 = try std.Thread.spawn(.{}, Asker.run, .{&first});
    const t2 = try std.Thread.spawn(.{}, Asker.run, .{&second});
    t1.join();
    t2.join();
    try testing.expectEqual(first.got.?, second.got.?);
    scope.deinit();
    try testing.expectEqual(@as(usize, 1), ended_count);
}

/// What a slotted supplement's end sees of its own slot: none, as an
/// unslotted one sees no supplement once the scope's end began.
const Ending = struct {
    pub const scope_slot: BrowserScope.Slot = .platform_state;
    scope: ?*BrowserScope = null,
    saw_itself: bool = false,

    pub fn init(allocator: std.mem.Allocator) Ending {
        _ = allocator;
        return .{};
    }

    pub fn deinit(self: *Ending) void {
        const scope = self.scope orelse return;
        self.saw_itself = scope.existing(Ending) != null;
        seen_at_end = self.saw_itself;
    }
};
var seen_at_end: ?bool = null;

test "bst598: once the scope's end begins, a slotted supplement is no longer found" {
    seen_at_end = null;
    var scope = BrowserScope.init(testing.allocator);
    const e = try scope.of(Ending);
    e.scope = &scope;
    scope.deinit();
    try testing.expectEqual(@as(?bool, false), seen_at_end);
}

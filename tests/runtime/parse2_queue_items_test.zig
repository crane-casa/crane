//! The deferred teardown queue keeps its finished items (lane parse2, GitHub
//! #735): one 96-byte item is queued for every tree that dies, so a script
//! that replaces a text or a list in a loop allocated and freed one, and the
//! heap's quarantine held it, for every write. An item is the queue's own -
//! no script and no other object has a pointer to it - so it needs neither.
//!
//! - K1: a finished item serves the next dead tree, and holds no pointer to
//!   the last one while it waits;
//! - K2: the queue keeps at most a slice of them (`DeferredTeardown.
//!   slice_budget`), and gives the rest back;
//! - K3: the host short of memory (`drainAll`) gets them back, and so does the
//!   allocator at the queue's end;
//! - K4: an item withdrawn, dropped with its owner or drained with it is kept
//!   as one a slice finished is, and its counts are as they were.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;
const Item = DeferredTeardown.Item;
const SlabAllocator = runtime.SlabAllocator;

const delegates = .{};
const vtable = runtime.VTable{ .name = "KeptItemsTest", .deinit = null, .methods_ptr = &delegates };

/// The testing allocator, counting the items that come from it and go back.
const Counting = struct {
    made: usize = 0,
    freed: usize = 0,
    last: ?*Item = null,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        const block = testing.allocator.rawAlloc(len, alignment, return_address) orelse return null;
        if (len == @sizeOf(Item)) {
            self.made += 1;
            self.last = @ptrCast(@alignCast(block));
        }
        return block;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Counting = @ptrCast(@alignCast(context));
        if (memory.len == @sizeOf(Item)) self.freed += 1;
        testing.allocator.rawFree(memory, alignment, return_address);
    }
};

/// A tree of one node: one run frees it.
fn runOne(_: *Item, _: usize) DeferredTeardown.Progress {
    return .{ .freed = 1, .done = true };
}

const one_node: DeferredTeardown.Steps = .{ .run = runOne };

/// A queue over a counting allocator, and an Instance every item names.
const Fixture = struct {
    scope: runtime.BrowserScope,
    counting: Counting = .{},
    queue: DeferredTeardown = undefined,
    root: *runtime.Instance = undefined,

    fn init(self: *Fixture) !void {
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator) };
        self.root = try self.scope.slab.alloc(&vtable);
        self.queue = DeferredTeardown.init(self.counting.allocator());
    }

    fn deinit(self: *Fixture) void {
        self.scope.slab.free(self.root);
        self.scope.deinit();
    }

    fn die(self: *Fixture, owner: ?*const anyopaque) !void {
        try testing.expect(self.queue.push(.{
            .instance = self.root,
            .generation = SlabAllocator.generationOf(self.root),
            .owner = owner,
            .steps = &one_node,
            .data = self,
            .weight = 1,
        }));
    }
};

test "K1: a finished item serves the next dead tree, and holds no pointer to the last one while it waits" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    defer f.queue.deinit();
    try f.die(&f);
    const item = f.counting.last.?;
    try testing.expectEqual(f.root, item.instance);
    try testing.expectEqual(@as(usize, 1), f.queue.runSlice(100));
    // Kept, not freed; and nothing of the dead tree is left in it.
    try testing.expectEqual(@as(usize, 0), f.counting.freed);
    for (std.mem.bytesAsSlice(usize, std.mem.asBytes(item))) |word| try testing.expectEqual(@as(usize, 0), word);
    for (0..1000) |_| {
        try f.die(&f);
        try testing.expectEqual(f.root, item.instance);
        try testing.expectEqual(@as(usize, 1), f.queue.len());
        try testing.expectEqual(@as(usize, 1), f.queue.runSlice(100));
    }
    try testing.expectEqual(@as(usize, 1), f.counting.made);
    try testing.expectEqual(@as(usize, 0), f.counting.freed);
    try testing.expectEqual(@as(usize, 0), f.queue.pendingNodes());
}

test "K2: a queue keeps at most a slice of finished items" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    defer f.queue.deinit();
    const most = DeferredTeardown.slice_budget;
    for (0..most + 40) |_| try f.die(null);
    try testing.expectEqual(most + 40, f.queue.runSlice(2 * most));
    try testing.expect(f.queue.isEmpty());
    try testing.expectEqual(most + 40, f.counting.made);
    try testing.expectEqual(@as(usize, 40), f.counting.freed);
    // The next slice's worth of dead trees takes them all, and no more.
    for (0..most) |_| try f.die(null);
    try testing.expectEqual(most + 40, f.counting.made);
    try f.die(null);
    try testing.expectEqual(most + 41, f.counting.made);
    try testing.expectEqual(most + 1, f.queue.runSlice(2 * most));
}

test "K3: the host short of memory gets the kept items back, and the queue's end leaks none" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for (0..10) |_| try f.die(null);
    try testing.expectEqual(@as(usize, 4), f.queue.runSlice(4));
    try testing.expectEqual(@as(usize, 0), f.counting.freed);
    f.queue.drainAll();
    try testing.expect(f.queue.isEmpty());
    try testing.expectEqual(@as(usize, 10), f.counting.freed);
    // At its end with items kept (the testing allocator counts leaks too).
    for (0..3) |_| try f.die(null);
    _ = f.queue.runSlice(3);
    f.queue.close();
    f.queue.deinit();
    try testing.expectEqual(@as(usize, 13), f.counting.made);
    try testing.expectEqual(@as(usize, 13), f.counting.freed);
}

test "K4: an item withdrawn, dropped or drained with its owner is kept as a finished one is" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    defer f.queue.deinit();
    const owner: *const anyopaque = &f.counting;
    try f.die(owner);
    try testing.expect(f.queue.withdraw(f.root, SlabAllocator.generationOf(f.root), &one_node));
    try f.die(owner);
    f.queue.dropOwner(owner);
    try f.die(owner);
    f.queue.drainOwner(owner);
    try testing.expect(f.queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), f.queue.pendingNodes());
    try testing.expectEqual(@as(usize, 1), f.counting.made);
    try testing.expectEqual(@as(usize, 0), f.counting.freed);
}

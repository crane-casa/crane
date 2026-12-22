//! Small dead trees go at the next safe point (lane parse2, GitHub #774's
//! batch, [ruling parse2-50]). A script that replaces a list again and again
//! dropped 2 MiB of trees before the queue freed one inside the task
//! (runtime.gc.DeferredTeardown.dying_floor), so every new list was built in
//! memory the processor's cache had let go of. Now 64 KiB of them wait at most:
//! WebKit frees such a tree inside the removal that drops its last reference
//! (ContainerNode::removeDetachedChildren).
//!
//! - S1: past 64 KiB of small dead trees a binding's return to script frees
//!   them, the newest first; the push that queued them frees nothing;
//! - S2: at most 4,096 nodes a return, as many as a small tree can have; the
//!   next one goes on;
//! - S2b: a node that takes its whole destruction chain counts as ten: the bound
//!   is the work;
//! - S3: a tree of over 512 KiB waits, whatever waits beside it;
//! - S4: at 64 KiB or less nothing is freed;
//! - S5: inside a callback the trees made inside it go, and no older one;
//! - S6: inside a DOM algorithm nothing is freed;
//! - S7: a tree that leaves the queue any other way is not counted any more;
//! - S8: a script that puts one list where another was again and again, a return
//!   each time, never has a second one waiting. (A slice of 512 nodes a return let
//!   lists of 900 pile up to 100,000 nodes, 20 MB, and each new one was built in
//!   the memory used longest ago.)
//!
//! A counter stands in for a tree, as in deferred_teardown_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;
const ExternalMemory = runtime.gc.ExternalMemory;
const SlabAllocator = runtime.SlabAllocator;
const Instance = runtime.Instance;

const KiB: usize = 1024;

const delegates = .{};
const vtable = runtime.VTable{ .name = "SmallTreesTest", .deinit = null, .methods_ptr = &delegates };

/// A node of these trees, as the DOM memory counts one.
const node_bytes: usize = 256;

const Tree = struct {
    memory: *ExternalMemory,
    log: *std.ArrayListUnmanaged(usize),
    id: usize,
    nodes: usize,
    freed: usize = 0,
    /// What a node's free costs, in a plain node's.
    cost: usize = 1,
};

fn runTree(item: *DeferredTeardown.Item, budget: usize) DeferredTeardown.Progress {
    const tree: *Tree = @ptrCast(@alignCast(item.data.?));
    const n = @min(budget, tree.nodes - tree.freed);
    for (0..n) |_| tree.memory.sub(node_bytes);
    tree.freed += n;
    const done = tree.freed == tree.nodes;
    if (done) tree.log.append(testing.allocator, tree.id) catch {};
    var progress: DeferredTeardown.Progress = .{ .freed = n, .done = done };
    if (@hasField(DeferredTeardown.Progress, "work")) progress.work = n * tree.cost;
    return progress;
}

const steps: DeferredTeardown.Steps = .{ .run = runTree };

/// A queue, the DOM memory its trees are counted in, and the trees.
const Fixture = struct {
    scope: runtime.BrowserScope,
    queue: DeferredTeardown,
    memory: ExternalMemory = .{},
    trees: [64]Tree = undefined,
    roots: [64]*Instance = undefined,
    count: usize = 0,
    /// The trees freed whole, by their number, in the order they went.
    log: std.ArrayListUnmanaged(usize) = .empty,

    fn init(self: *Fixture) void {
        self.* = .{ .scope = runtime.BrowserScope.init(testing.allocator), .queue = DeferredTeardown.init(testing.allocator) };
        // A page's own DOM, far from what the byte bound looks at.
        self.memory.add(1024 * KiB);
    }

    fn deinit(self: *Fixture) void {
        self.queue.drainAll();
        self.queue.deinit();
        for (self.roots[0..self.count]) |instance| self.scope.slab.free(instance);
        self.log.deinit(testing.allocator);
        self.scope.deinit();
    }

    /// A tree of `nodes` nodes dies: queued, its bytes summed. Its number.
    fn die(self: *Fixture, nodes: usize, owner: ?*const anyopaque) !usize {
        const id = self.count;
        self.memory.add(nodes * node_bytes);
        self.trees[id] = .{ .memory = &self.memory, .log = &self.log, .id = id, .nodes = nodes };
        self.roots[id] = try self.scope.slab.alloc(&vtable);
        self.count += 1;
        try testing.expect(self.queue.push(.{
            .instance = self.roots[id],
            .generation = SlabAllocator.generationOf(self.roots[id]),
            .owner = owner,
            .steps = &steps,
            .data = &self.trees[id],
            .weight = nodes,
            .dying = .{ .memory = &self.memory, .bytes = nodes * node_bytes },
            .min_generation = SlabAllocator.generationOf(self.roots[id]),
        }));
        return id;
    }

    /// A binding called from script returns to it.
    fn bindingReturn(self: *Fixture) void {
        self.queue.enterAlgorithm();
        self.queue.leaveAlgorithmToScript();
    }
};

test "S1: past 64 KiB of small dead trees a binding's return frees them, the newest first, and the push none" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    // 25 KiB each: the third takes them past 64 KiB.
    for (0..3) |_| {
        try testing.expectEqual(@as(usize, 0), f.log.items.len);
        _ = try f.die(100, null);
    }
    try testing.expectEqual(@as(usize, 3), f.queue.len());
    f.bindingReturn();
    try testing.expectEqualSlices(usize, &.{ 2, 1, 0 }, f.log.items);
    try testing.expect(f.queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), f.queue.pendingNodes());
    try testing.expectEqual(@as(usize, 0), f.memory.dying);
    // And again: the loop goes on.
    for (0..3) |_| _ = try f.die(100, null);
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 6), f.log.items.len);
}

/// The most a return spends on small trees, and what the last node it frees may add.
const most: usize = 4096;
const step: usize = 32;

test "S2: a return frees 4,096 nodes at most, and the next one goes on" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    // 75 KiB each, 4,800 nodes.
    for (0..16) |_| _ = try f.die(300, null);
    f.bindingReturn();
    const freed = 4800 - f.queue.pendingNodes();
    try testing.expect(freed >= most and freed < most + step);
    // The newest first, each whole but the last one it came to.
    try testing.expectEqual(freed / 300, f.log.items.len);
    for (f.log.items, 0..) |id, i| try testing.expectEqual(15 - i, id);
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 16), f.log.items.len);
    try testing.expect(f.queue.isEmpty());
    try testing.expectEqual(@as(usize, 0), f.memory.dying);
}

test "S2b: nodes that take their whole destruction chain count as ten each" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    for (0..4) |_| f.trees[try f.die(300, null)].cost = 10;
    f.bindingReturn();
    const freed = 1200 - f.queue.pendingNodes();
    try testing.expect(freed * 10 >= most and freed * 10 < most + 10 * step);
    f.bindingReturn();
    f.bindingReturn();
    try testing.expect(f.queue.isEmpty());
}

test "S3: a tree of over 512 KiB waits as before, and the small ones around it go" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    const old = try f.die(512 * KiB / node_bytes + 1, null);
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 0), f.trees[old].freed);
    for (0..3) |_| _ = try f.die(100, null);
    const new = try f.die(512 * KiB / node_bytes + 1, null);
    f.bindingReturn();
    try testing.expectEqualSlices(usize, &.{ 3, 2, 1 }, f.log.items);
    try testing.expectEqual(@as(usize, 0), f.trees[old].freed);
    try testing.expectEqual(@as(usize, 0), f.trees[new].freed);
    // A tree of 512 KiB is a small one, and goes whole.
    const small = try f.die(512 * KiB / node_bytes, null);
    f.bindingReturn();
    try testing.expectEqual(512 * KiB / node_bytes, f.trees[small].freed);
    try testing.expectEqual(small, f.log.items[f.log.items.len - 1]);
}

test "S4: at 64 KiB or less nothing is freed" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    for (0..4) |_| _ = try f.die(64, null);
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 4), f.queue.len());
    for (f.trees[0..4]) |tree| try testing.expectEqual(@as(usize, 0), tree.freed);
}

test "S5: inside a callback the small trees made inside it go at a binding's return, and no older one" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    // Dropped before the callback began, at depth one: their time comes at zero.
    f.queue.enterAlgorithm();
    for (0..3) |_| _ = try f.die(100, null);
    const outer = f.queue.enterCallback(.{ .slab = &f.scope.slab, .generation = f.scope.slab.generationNow() });
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 0), f.log.items.len);
    for (0..3) |_| _ = try f.die(100, null);
    f.bindingReturn();
    try testing.expectEqualSlices(usize, &.{ 5, 4, 3 }, f.log.items);
    try testing.expectEqual(@as(usize, 3), f.queue.len());
    // The callback is over, and the binding that called it: the rest go.
    f.queue.leaveCallback(outer);
    f.queue.leaveAlgorithmToScript();
    try testing.expectEqualSlices(usize, &.{ 5, 4, 3, 2, 1, 0 }, f.log.items);
}

test "S6: a binding that returns into another DOM algorithm frees nothing" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    f.queue.enterAlgorithm();
    for (0..5) |_| _ = try f.die(100, null);
    f.bindingReturn();
    try testing.expectEqual(@as(usize, 5), f.queue.len());
    f.queue.leaveAlgorithmToScript();
    try testing.expect(f.queue.isEmpty());
}

test "S7: a tree withdrawn, dropped with its owner, drained with it or freed by the loop leaves none counted" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    const owner: *const anyopaque = &f;
    // Four ways out while a script's binding is on the stack; each time what is
    // left is 50 KiB, and nothing goes at the return.
    for (0..4) |way| {
        f.queue.enterAlgorithm();
        for (0..2) |_| _ = try f.die(100, null);
        const third = try f.die(100, if (way == 0) null else owner);
        switch (way) {
            0 => try testing.expect(f.queue.withdraw(f.roots[third], SlabAllocator.generationOf(f.roots[third]), &steps)),
            1 => f.queue.dropOwner(owner),
            2 => f.queue.drainOwner(owner),
            else => {
                // The loop's slice frees the oldest first: the first of these.
                try testing.expectEqual(@as(usize, 100), f.queue.runSlice(100));
            },
        }
        f.queue.leaveAlgorithmToScript();
        try testing.expectEqual(@as(usize, 2), f.queue.len());
        f.bindingReturn();
        try testing.expectEqual(@as(usize, 2), f.queue.len());
        f.queue.drainAll();
    }
}

test "S8: a list of 900 nodes put where another was, a return each time, never leaves a second one waiting" {
    var f: Fixture = undefined;
    f.init();
    defer f.deinit();
    for (0..f.trees.len) |_| {
        _ = try f.die(900, null);
        f.bindingReturn();
        try testing.expect(f.queue.pendingNodes() < 900);
    }
}

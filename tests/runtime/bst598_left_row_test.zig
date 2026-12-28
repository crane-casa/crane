//! runtime.gc.DeferredTeardown: the row of the pages that were left (GitHub #2121). What stands in it counts for none of the queue's bounds, goes by
//! itself, in step with what the agent's pages make where somebody waits, and ends with its realm and its agent as everything else does.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const DeferredTeardown = runtime.gc.DeferredTeardown;

/// A tree of `nodes` nodes, which its steps free as many at a time as they are asked for.
const Tree = struct {
    nodes: usize,
    freed: usize = 0,
    instance: runtime.Instance = undefined,

    fn run(item: *DeferredTeardown.Item, budget: usize) DeferredTeardown.Progress {
        const self: *Tree = @ptrCast(@alignCast(item.data.?));
        const n = @min(budget, self.nodes - self.freed);
        self.freed += n;
        return .{ .freed = n, .done = self.freed == self.nodes };
    }

    const own: DeferredTeardown.Steps = .{ .run = run };
    const left: DeferredTeardown.Steps = .{ .run = run, .at_return = false, .left = true };

    fn queue(self: *Tree, q: *DeferredTeardown, steps: *const DeferredTeardown.Steps, owner: ?*const anyopaque, beside: ?*const runtime.SlabAllocator) !void {
        try testing.expect(q.push(.{ .instance = &self.instance, .generation = 1, .owner = owner, .steps = steps, .data = self, .weight = self.nodes, .beside = beside }));
    }
};

test "bst598: a page that was left moves none of the queue's bounds, and a binding's exit frees nothing of it for them" {
    var q = DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    var page: Tree = .{ .nodes = 3 * DeferredTeardown.high_water };
    try page.queue(&q, &Tree.left, null, null);
    try testing.expect(!q.isEmpty() and !q.ownWaits() and q.leftWaits());
    try testing.expectEqual(@as(usize, 1), q.len());
    try testing.expectEqual(@as(usize, 0), q.pendingNodes());
    try testing.expect(!q.owed.any());
    q.enterAlgorithm();
    q.leaveAlgorithmToScript();
    // The slices of what the pages drop themselves are theirs.
    var own: Tree = .{ .nodes = 100 };
    try own.queue(&q, &Tree.own, null, null);
    try testing.expectEqual(@as(usize, 100), q.runSlice(DeferredTeardown.slice_budget));
    try testing.expectEqual(own.nodes, own.freed);
    try testing.expectEqual(@as(usize, 0), page.freed);
    // Its own take as many as they are asked for, and end it.
    try testing.expectEqual(@as(usize, 300), q.runLeft(300));
    try testing.expectEqual(@as(usize, 300), page.freed);
    while (q.runLeft(DeferredTeardown.high_water) != 0) {}
    try testing.expectEqual(page.nodes, page.freed);
    try testing.expect(q.isEmpty());
    try testing.expectEqual(@as(usize, 0), q.pendingNodes());
}

test "bst598: the pages that were left go in the order that they were left in, two nodes for each object that is made" {
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var q = DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    var first: Tree = .{ .nodes = 10_000 };
    var second: Tree = .{ .nodes = 10_000 };
    // What was made before the first of them waits says nothing.
    _ = scope.slab.takeGenerations(5000);
    try first.queue(&q, &Tree.left, null, &scope.slab);
    try second.queue(&q, &Tree.left, null, &scope.slab);
    try testing.expectEqual(@as(usize, 0), q.leftDue(.a_return));
    try testing.expectEqual(DeferredTeardown.left_least, q.leftDue(.a_turn));
    _ = scope.slab.takeGenerations(1000);
    try testing.expectEqual(@as(usize, 2000), q.leftDue(.a_turn));
    // It is due once.
    try testing.expectEqual(DeferredTeardown.left_least, q.leftDue(.a_turn));

    // A script that goes on making objects has it done where the engine is told how much there is.
    _ = scope.slab.takeGenerations(3000);
    q.enterAlgorithm();
    q.oweReport();
    q.leaveAlgorithmToScript();
    try testing.expectEqual(@as(usize, 6000), first.freed);
    try testing.expectEqual(@as(usize, 0), second.freed);
    _ = scope.slab.takeGenerations(3000);
    // In a callback too: no frame below it has a node of a page that was left.
    q.enterAlgorithm();
    const outer = q.enterCallback(.{ .slab = &scope.slab, .generation = scope.slab.generationNow() });
    q.enterAlgorithm();
    q.oweReport();
    q.leaveAlgorithmToScript();
    try testing.expectEqual(first.nodes, first.freed);
    try testing.expectEqual(@as(usize, 2000), second.freed);
    q.leaveCallback(outer);
    q.leaveAlgorithmToScript();
    q.drainAll();
    try testing.expectEqual(second.nodes, second.freed);
    try testing.expect(q.isEmpty());
}

test "bst598: what a page left goes with its realm, with its agent, and not at all where its objects go with their pools" {
    var q = DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    var realms = [_]u8{ 1, 2 };
    var trees: [6]Tree = @splat(.{ .nodes = 1000 });
    for (&trees, 0..) |*tree, i| try tree.queue(&q, if (i % 3 == 0) &Tree.own else &Tree.left, &realms[i / 3], null);
    try testing.expectEqual(@as(usize, 6), q.len());
    q.drainOwner(&realms[0]);
    for (&trees, 0..) |*tree, i| try testing.expectEqual(if (i < 3) tree.nodes else 0, tree.freed);
    try testing.expect(q.withdraw(&trees[4].instance, 1, &Tree.own));
    try testing.expectEqual(@as(usize, 2), q.len());
    q.dropOwner(&realms[1]);
    try testing.expect(q.isEmpty());
    for (trees[3..]) |*tree| try testing.expectEqual(@as(usize, 0), tree.freed);
}

test "bst598: who asks for what the pages left has all of it, and nothing of what waits beside it" {
    var q = DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    var trees: [3]Tree = @splat(.{ .nodes = 10 * DeferredTeardown.slice_budget });
    for (&trees, 0..) |*tree, i| try tree.queue(&q, if (i == 1) &Tree.own else &Tree.left, null, null);
    q.drainLeft();
    try testing.expect(!q.leftWaits() and q.ownWaits());
    for (&trees, 0..) |*tree, i| try testing.expectEqual(if (i == 1) 0 else tree.nodes, tree.freed);
    q.drainAll();
}

test "bst598: nodes that the engine is not told of yet take a page that was left along with them, and cost nothing where none waits" {
    const ExternalMemory = runtime.gc.ExternalMemory;
    const step = ExternalMemory.report_step;
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    var q = DeferredTeardown.init(testing.allocator);
    defer q.deinit();
    var memory: ExternalMemory = .{};
    memory.claim(&q);
    defer memory.release();
    const Report = struct {
        fn run(data: ?*anyopaque) void {
            const figure: *ExternalMemory = @ptrCast(@alignCast(data.?));
            figure.markReported(figure.told());
        }
    };
    q.report_steps = .{ .run = Report.run, .data = &memory };
    // A script makes nodes one by one, `count` of 128 bytes, and each is a call.
    const Script = struct {
        fn makes(queue: *DeferredTeardown, figure: *ExternalMemory, of: *runtime.BrowserScope, count: u64) void {
            for (0..count) |_| {
                queue.enterAlgorithm();
                _ = of.slab.takeGenerations(1);
                figure.addMade(128);
                queue.leaveAlgorithmToScript();
            }
        }
    };
    Script.makes(&q, &memory, &scope, 4 * step / 128);
    try testing.expect(!q.owed.any());
    try testing.expectEqual(ExternalMemory.untold_most, memory.looks_at);

    var page: Tree = .{ .nodes = 100_000 };
    try testing.expect(q.push(.{ .instance = &page.instance, .generation = 1, .owner = null, .steps = &Tree.left, .data = &page, .dying = .{ .memory = &memory, .bytes = 0 }, .beside = &scope.slab }));
    // It is never more than two report steps behind two for each that was made, whatever a collection makes of the count of those that wait to be told.
    var made: usize = 0;
    for (0..40) |round| {
        if (round % 7 == 6) memory.collected();
        Script.makes(&q, &memory, &scope, step / 128 / 4);
        made += step / 128 / 4;
        errdefer std.debug.print("\n{d} made and {d} freed after round {d}\n", .{ made, page.freed, round });
        try testing.expect(page.freed <= 2 * made and page.freed + 2 * (2 * step / 128 + 2) >= 2 * made);
    }
    try testing.expect(page.freed > made);
    q.drainLeft();
    Script.makes(&q, &memory, &scope, 2 * step / 128);
    try testing.expectEqual(ExternalMemory.untold_most, memory.looks_at);
}

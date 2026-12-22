//! The DOM memory figure (runtime.gc.ExternalMemory) when a tree decided dead is
//! freed outside its item (lane parse2, GitHub #776).
//!
//! A queued tree's bytes wait in `dying` for its item's slices. A free that does
//! not come from there - a parser's or a sanitizer's own tree torn down by its
//! maker, a realm's end - takes them out of `live`, and the item, which finds its
//! tree gone, puts its share back: once out, once back. When `live` had less than
//! was freed, the free stopped at zero and the item still put all of it back: bytes
//! of freed nodes that the engine was told are alive, for the Browser's life.
//!
//! What holds whatever frees a tree: `held` is what was counted less what was freed.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const ExternalMemory = runtime.gc.ExternalMemory;

const node = 160;

test "parse2: a queued tree freed outside its item leaves the counter once, though the figure had nothing left" {
    var memory: ExternalMemory = .{};
    memory.add(10 * node);
    const share = memory.decideDead(10 * node);
    try testing.expectEqual(@as(usize, 0), memory.live);

    // Its maker frees it, node by node: no item pays.
    for (0..10) |i| {
        memory.sub(node);
        try testing.expectEqual((9 - i) * node, memory.held());
    }

    // Its item finds the tree gone and gives back what it still names.
    memory.rescue(share);
    try testing.expectEqual(@as(usize, 0), memory.held());
    try testing.expectEqual(@as(usize, 0), memory.live);
}

test "parse2: a tree freed outside its item takes nothing from another that waits" {
    var memory: ExternalMemory = .{};
    memory.add(30 * node);
    const first = memory.decideDead(10 * node);
    const second = memory.decideDead(18 * node);
    try testing.expectEqual(2 * node, memory.live);

    // The first is freed by its maker: two nodes' worth is in the figure, the rest is not.
    for (0..10) |_| memory.sub(node);
    try testing.expectEqual(20 * node, memory.held());
    memory.rescue(first);
    try testing.expectEqual(20 * node, memory.held());

    // The second goes through its item, in two slices.
    var left = second;
    for ([_]usize{ 11, 7 }) |slice| {
        const outer = memory.beginTeardown(left);
        for (0..slice) |_| memory.sub(node);
        left = memory.endTeardown(outer);
    }
    memory.rescue(left);
    try testing.expectEqual(2 * node, memory.held());
    try testing.expectEqual(2 * node, memory.live);
}

/// What a tree of the model below went through.
const Tree = struct {
    nodes: usize,
    /// Its item's share while one waits.
    share: usize = 0,
    queued: bool = false,
};

test "parse2: the counter is what was counted less what was freed, in 200,000 random steps" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    var memory: ExternalMemory = .{};
    var trees: [24]Tree = undefined;
    var n: usize = 0;
    var counted: usize = 0;
    for (0..200_000) |_| {
        switch (random.uintLessThan(u8, 8)) {
            // A tree is made; more nodes go into one.
            0, 1 => if (n < trees.len) {
                trees[n] = .{ .nodes = random.intRangeAtMost(usize, 1, 40) };
                memory.add(trees[n].nodes * node);
                counted += trees[n].nodes * node;
                n += 1;
            },
            // It is decided dead, with a sum that may be less or more than it holds.
            2 => if (n != 0) {
                const tree = &trees[random.uintLessThan(usize, n)];
                if (!tree.queued) {
                    tree.share = memory.decideDead(random.intRangeAtMost(usize, tree.nodes / 2, tree.nodes + 3) * node);
                    tree.queued = true;
                }
            },
            // Its item's slice.
            3, 4 => if (n != 0) {
                const i = random.uintLessThan(usize, n);
                const tree = &trees[i];
                if (tree.queued) {
                    const budget = random.intRangeAtMost(usize, 1, tree.nodes);
                    const outer = memory.beginTeardown(tree.share);
                    for (0..budget) |_| memory.sub(node);
                    tree.share = memory.endTeardown(outer);
                    tree.nodes -= budget;
                    counted -= budget * node;
                    if (tree.nodes == 0) {
                        memory.rescue(tree.share);
                        n -= 1;
                        trees[i] = trees[n];
                    }
                }
            },
            // Its maker frees it, whether an item waits or not.
            5 => if (n != 0) {
                const i = random.uintLessThan(usize, n);
                const tree = trees[i];
                for (0..tree.nodes) |_| memory.sub(node);
                counted -= tree.nodes * node;
                memory.rescue(tree.share);
                n -= 1;
                trees[i] = trees[n];
            },
            // It is held again.
            6 => if (n != 0) {
                const tree = &trees[random.uintLessThan(usize, n)];
                memory.rescue(tree.share);
                tree.* = .{ .nodes = tree.nodes };
            },
            // A collection predicts, and its releases end.
            else => if (random.boolean()) {
                _ = memory.predictDead(random.uintLessThan(usize, 60) * node, 1);
            } else {
                _ = memory.settlePredictions();
            },
        }
        try testing.expectEqual(counted, memory.held());
    }
    _ = memory.settlePredictions();
    while (n != 0) {
        n -= 1;
        for (0..trees[n].nodes) |_| memory.sub(node);
        memory.rescue(trees[n].share);
    }
    try testing.expectEqual(@as(usize, 0), memory.held());
}

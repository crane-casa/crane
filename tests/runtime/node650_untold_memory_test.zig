//! What the engine is told of the nodes script makes one by one (GitHub #837; runtime.gc.ExternalMemory.addMade).
//!
//! V8 lets its heap grow by 8 MB and its young generation past what a full collection left, and counts none of its own young
//! objects toward that. It was told of each element script made as it was made: 65,000 dropped divs, what one young
//! collection frees, were 9.4 MB, and reached the limit before that collection came. V8 then began to mark, made the young
//! collection a full one, and set the same limit again: from its first full collection on, a page that makes and drops
//! elements had no young ones. What this file pins of the figure alone, with no engine:
//! - what script makes one by one waits, untold, for the next collection, and what is left of it is told then;
//! - more than `untold_most` never waits;
//! - everything else is told as before, beside it;
//! - what is told is never more than is alive, nor less than it by more than `untold_most`, whatever is freed in between;
//! - what a collection found and has to wait for a callback's end is told as dead, once, however often it is weighed (GitHub #1075).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const ExternalMemory = runtime.gc.ExternalMemory;
const step = ExternalMemory.report_step;
const mega = 1024 * 1024;

test "gh837: what script makes one by one is told with the next collection's survivors" {
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    for (0..10_000) |_| memory.addMade(144);
    try testing.expectEqual(@as(usize, 1_440_000), memory.live);
    try testing.expectEqual(@as(usize, 0), memory.told());
    try testing.expect(!memory.due);
    // A collection found 9,000 of them dead; the rest is kept.
    memory.sub(9_000 * 144);
    memory.collected();
    try testing.expectEqual(@as(usize, 144_000), memory.told());
    try testing.expect(memory.due);
    memory.markReported(memory.told());
    // The next ones wait for the one after.
    for (0..10_000) |_| memory.addMade(144);
    try testing.expectEqual(@as(usize, 144_000), memory.told());
    try testing.expect(!memory.due);
}

test "gh837: more of them than waits is told at once" {
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    var made: usize = 0;
    while (made < ExternalMemory.untold_most) : (made += 4096) memory.addMade(4096);
    try testing.expectEqual(@as(usize, 0), memory.told());
    try testing.expect(!memory.due);
    while (made < ExternalMemory.untold_most + 2 * step) : (made += 4096) memory.addMade(4096);
    try testing.expectEqual(@as(usize, 2 * step), memory.told());
    try testing.expect(memory.due);
}

test "gh837: a node counted like any other waits from its first wrapper on" {
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    // A text, a comment, a copy: made by the steps, which know nothing of who asks, and wrapped at once.
    for (0..10_000) |_| {
        memory.add(144);
        memory.youngFromHere(144);
    }
    try testing.expectEqual(@as(usize, 1_440_000), memory.live);
    try testing.expectEqual(@as(usize, 0), memory.told());
    try testing.expect(!memory.due);
    memory.collected();
    try testing.expectEqual(@as(usize, 1_440_000), memory.told());
    memory.markReported(memory.told());
    // One the engine was told of long ago is taken back until the next collection has looked at its wrapper.
    memory.youngFromHere(4 * step);
    try testing.expectEqual(@as(usize, 1_440_000 - 4 * step), memory.told());
    try testing.expect(memory.due);
    memory.markReported(memory.told());
    memory.collected();
    try testing.expectEqual(@as(usize, 1_440_000), memory.told());
    // Never more than lives.
    memory.youngFromHere(2 * mega);
    try testing.expectEqual(@as(usize, 0), memory.told());
}

test "gh837: all other memory is told as it comes and goes, whatever waits" {
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    memory.addMade(8 * mega);
    memory.add(5 * mega);
    try testing.expect(memory.due);
    try testing.expectEqual(@as(usize, 5 * mega), memory.told());
    memory.markReported(memory.told());
    memory.sub(4 * mega);
    try testing.expect(memory.due);
    try testing.expectEqual(@as(usize, 1 * mega), memory.told());
}

test "gh837: what is told is never below nothing, never more than is alive, and never less by more than may wait" {
    var prng: std.Random.DefaultPrng = .init(837);
    const random = prng.random();
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    for (0..200_000) |_| {
        const bytes = random.intRangeAtMost(usize, 1, 64 * 1024);
        switch (random.intRangeAtMost(u8, 0, 99)) {
            0...29 => memory.addMade(bytes),
            30...44 => memory.youngFromHere(@min(bytes, memory.live)),
            45...59 => memory.add(bytes),
            60...96 => memory.sub(@min(bytes, memory.live)),
            // A tree is decided dead, and freed later.
            97, 98 => {
                const dying = memory.decideDead(@min(bytes, memory.live));
                const outer = memory.beginTeardown(dying);
                memory.sub(dying);
                _ = memory.endTeardown(outer);
            },
            else => {
                memory.collected();
                try testing.expectEqual(memory.live, memory.told());
            },
        }
        try testing.expect(memory.told() <= memory.live);
        try testing.expect(memory.live - memory.told() <= ExternalMemory.untold_most);
        // The report is owed exactly while what was told last is a step from what is to be told.
        if (memory.told() > memory.high or memory.told() < memory.low) try testing.expect(memory.due);
        if (memory.due) memory.markReported(memory.told());
    }
}

test "gh1075: what waits for a callback's end is dead to the engine, once, and a look that says less takes nothing back" {
    var memory: ExternalMemory = .{};
    memory.claim(null);
    defer memory.release();
    const node = 144;
    memory.add(100_000);
    // A callback made 10,000 nodes. A collection in it finds 8,000 of those dead, which go at once, and the 2,000 that the callback before
    // it left, which wait.
    for (0..12_000) |_| memory.addMade(node);
    memory.freeDead(8_000 * node);
    memory.waits(2_000 * node);
    memory.collected();
    try testing.expectEqual(@as(usize, 100_000 + 2_000 * node), memory.told());
    try testing.expectEqual(@as(usize, 2_000 * node), memory.predicted);
    // The next one finds 1,000 more of its own. They are paid for with what was predicted, and those that wait are weighed again.
    memory.freeDead(1_000 * node);
    memory.waits(2_000 * node);
    memory.collected();
    try testing.expectEqual(@as(usize, 100_000 + 1_000 * node), memory.told());
    try testing.expectEqual(memory.told() + 2_000 * node, memory.held());
    // A full collection found trees dead that several wrappers hold, of which a look at some of the wrappers says nothing.
    _ = memory.predictDead(50_000, 10);
    memory.waits(2_000 * node);
    memory.collected();
    try testing.expectEqual(@as(usize, 50_000 + 1_000 * node), memory.told());
    try testing.expectEqual(@as(usize, 50_000 + 2_000 * node), memory.predicted);
    // The callback is over, and all of them go.
    memory.freeDead(2_000 * node);
    try testing.expectEqual(@as(usize, 50_000), memory.decideDead(50_000));
    const outer = memory.beginTeardown(50_000);
    memory.sub(50_000);
    try testing.expectEqual(@as(usize, 0), memory.endTeardown(outer));
    try testing.expectEqual(@as(usize, 0), memory.settlePredictions());
    try testing.expectEqual(@as(usize, 50_000 + 1_000 * node), memory.told());
    try testing.expectEqual(@as(usize, 0), memory.dying);
    memory.sub(memory.live);
}

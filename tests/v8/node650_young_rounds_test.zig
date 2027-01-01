//! V8's young collections between two tasks of an agent (v8_wrapper.cpp "YOUNG COLLECTIONS BETWEEN TASKS"; GitHub #1382).
//!
//! V8 posts a task that collects its young generation, and the embedder says when it runs. The adapter keeps it, and runs it when what the
//! agent's objects hold outside of V8's heap has grown by enough (young_rounds.zig), or when the event loop is about to wait and the young
//! generation is as full as V8's own rule has it. What pages see of it is in tests/html/node650_young_rounds_test.zig.
//!
//! WHOEVER MOVES V8 and finds the first test red: the adapter knows the task by the file that posts it, which V8 names with it. V8 has given
//! the task another file, or none, and it goes to the platform's queue as every task does, which is early in each round: a page would
//! collect after each of its tasks. Find what names it now (src/heap/minor-gc-job.cc, MinorGCJob::TryScheduleTask).
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const clock = @import("clock");
const v8 = @import("v8");
const ffi = v8.ffi;
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// V8's young collections of the page's agent so far. Read alone: engine.diagnosticCounters asks V8 for its heap's figures too, for which it
/// gives back the area that script allocates in, and the event loop has nothing to ask about then until script makes something more
/// (v8_wrapper.cpp youngGenerationIsFull).
fn collections(page: *const Page) u64 {
    return ffi.v8_Debug_MinorGCCount(isolateOf(page));
}

/// Garbage of V8's own, `bytes` of it and a little more: arrays of small integers, four bytes each.
fn garbage(page: *Page, bytes: usize) !void {
    var source: [160]u8 = undefined;
    const of_one = 1024 * 4 + 64;
    try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < {d}; i++) globalThis.last = new Array(1024).fill(i); last = null; 'ok'", .{bytes / of_one + 1}));
}

/// A young collection has just run: the allocation that found no room.
fn collected(page: *Page) !void {
    const before = collections(page);
    const step = ffi.v8_Isolate_YoungSemispace(isolateOf(page)) / 64;
    for (0..200) |_| {
        try garbage(page, step);
        if (collections(page) != before) return;
    }
    return error.NoCollection;
}

/// The event loop's turns until the engine has nothing to do at once: what it answers when the loop asks how long it may wait, and its
/// tasks when that is not at all.
fn loopWaits(page: *Page) !void {
    // counted wait: a round is a turn of the loop, and an engine that has more to do after 64 of them is the failure.
    for (0..64) |_| {
        while (engine.runEngineTasks(page.agent)) {}
        const delay = engine.nextEngineTaskDelay(page.agent) orelse return;
        if (delay != 0) return;
    }
    return error.TheEngineNeverRests;
}

test "node650: V8 posts its young collection by the name that the adapter knows, once after each collection" {
    var page = try Page.make();
    defer page.end();
    for (0..3) |_| {
        try collected(&page);
        // With the first object after it.
        try garbage(&page, 1);
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        // Nothing of it is on the platform's queue: the engine's tasks run, and it is there still.
        const before = collections(&page);
        while (engine.runEngineTasks(page.agent)) {}
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        try testing.expectEqual(before, collections(&page));
    }
}

test "node650: a young collection has its turn when the event loop is about to wait and the young generation is 80 percent full" {
    var page = try Page.make();
    defer page.end();
    try loopWaits(&page);
    // What the page is made of lives in the young generation until its second collection.
    try collected(&page);
    for (0..3) |_| {
        try collected(&page);
        const capacity = ffi.v8_Isolate_YoungSemispace(isolateOf(&page));
        const before = collections(&page);
        try garbage(&page, capacity / 100 * 50);
        try loopWaits(&page);
        try testing.expectEqual(before, collections(&page));
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        try garbage(&page, capacity / 100 * 36);
        // (The allocation did not find it full: this is about the turn.)
        try testing.expectEqual(before, collections(&page));
        try loopWaits(&page);
        try testing.expectEqual(before + 1, collections(&page));
        try testing.expect(!ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
    }
}

test "node650: a young collection has its turn between two tasks of a loop that never waits, when the young generation is 80 percent full" {
    var page = try Page.make();
    defer page.end();
    try loopWaits(&page);
    try collected(&page);
    for (0..3) |_| {
        try collected(&page);
        const capacity = ffi.v8_Isolate_YoungSemispace(isolateOf(&page));
        const before = collections(&page);
        try garbage(&page, capacity / 100 * 50);
        while (engine.runEngineTasks(page.agent)) {}
        try testing.expectEqual(before, collections(&page));
        try garbage(&page, capacity / 100 * 36);
        try testing.expectEqual(before, collections(&page));
        while (engine.runEngineTasks(page.agent)) {}
        try testing.expectEqual(before + 1, collections(&page));
    }
}

test "node650: a loop that waits at each of its turns asks V8 how full its young generation is once for so much that script made" {
    var page = try Page.make();
    defer page.end();
    try loopWaits(&page);
    try collected(&page);
    try garbage(&page, 1);
    const isolate = isolateOf(&page);
    const before = ffi.v8_Debug_YoungGenerationAsked(isolate);
    for (0..100) |_| _ = engine.nextEngineTaskDelay(page.agent);
    try testing.expectEqual(before + 1, ffi.v8_Debug_YoungGenerationAsked(isolate));
    // A turn's worth of timers makes some hundred bytes.
    for (0..100) |_| {
        try ok(page.realm, "[1, 2, 3].map((n) => ({ n })); 'ok'");
        _ = engine.nextEngineTaskDelay(page.agent);
    }
    const few = ffi.v8_Debug_YoungGenerationAsked(isolate) - before;
    errdefer std.debug.print("asked {d} times in 100 turns that made little\n", .{few});
    try testing.expect(few <= 8);
    try garbage(&page, 128 * 1024);
    _ = engine.nextEngineTaskDelay(page.agent);
    try testing.expectEqual(before + few + 1, ffi.v8_Debug_YoungGenerationAsked(isolate));
}

test "node650: a young collection runs between two tasks once the agent's objects hold so much more, and not before" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    const most = v8.young_rounds.most_grown;
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    for (0..3) |_| {
        try collected(&page);
        try garbage(&page, 1);
        const before = collections(&page);
        try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, most / 2, most));
        try testing.expectEqual(before, collections(&page));
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(before + 1, collections(&page));
    }
}

/// A collection as an agent's pace is told of it, and what it found dead, which has gone.
const Collection = struct {
    /// By how much they had grown since the last one, in units of `unit`, and how much of that tasks before the one under way had made; what
    /// it found dead of the nodes and of the others.
    grown: usize,
    before_task: usize,
    nodes_died: usize = 0,
    others_died: usize = 0,
    full: bool = false,
    ours: bool = false,

    const unit = v8.young_rounds.least_told / 40;

    fn happens(self: Collection, pace: *v8.young_rounds.Pace) void {
        const before = pace.collection;
        pace.before_task = self.before_task * unit;
        pace.begins(before +% 1, self.full, 1000 * unit, 500 * unit, self.grown * unit);
        pace.over((500 - self.others_died) * unit);
        if (self.ours) std.debug.assert(pace.asked(before));
        pace.judge((1000 - self.nodes_died) * unit);
    }
};

test "node650: a young collection that was asked for and found little dead has the next wait, for longer each time, and one that was worth it ends that" {
    // (Across the end of what counts them, too.)
    var pace: v8.young_rounds.Pace = .{ .collection = std.math.maxInt(u32) - 9 };
    const most = v8.young_rounds.most_grown;
    // V8's own meanwhile have next to nothing to look at.
    const little: Collection = .{ .grown = 39, .before_task = 39 };
    try testing.expect(pace.mayAsk());
    try testing.expectEqual(most, pace.due());
    const in_vain: Collection = .{ .grown = 80, .before_task = 80, .nodes_died = 20, .others_died = 10, .ours = true };
    for ([_]u32{ 1, 3, 7, 7 }) |waits| {
        in_vain.happens(&pace);
        for (0..waits) |_| {
            try testing.expect(!pace.mayAsk());
            little.happens(&pace);
        }
        try testing.expect(pace.mayAsk());
        // It is to say whether they are worth it again, for which a few are enough.
        try testing.expectEqual(v8.young_rounds.least_told, pace.due());
    }
    const worth_it: Collection = .{ .grown = 80, .before_task = 80, .nodes_died = 20, .others_died = 20, .ours = true };
    worth_it.happens(&pace);
    try testing.expect(pace.mayAsk());
    try testing.expectEqual(most, pace.due());
    // The first of a row again.
    in_vain.happens(&pace);
    try testing.expect(!pace.mayAsk());
    little.happens(&pace);
    try testing.expect(pace.mayAsk());
    // One of V8's own says that they are worth it, in the middle of the waiting.
    in_vain.happens(&pace);
    try testing.expect(!pace.mayAsk());
    (Collection{ .grown = 80, .before_task = 0, .nodes_died = 40 }).happens(&pace);
    try testing.expect(pace.mayAsk());
    try testing.expectEqual(most, pace.due());
}

test "node650: what V8's own collection finds alive says that the page keeps its objects only as far as earlier tasks had made them" {
    const most = v8.young_rounds.most_grown;
    // Whether the next is waited for after one of V8's own, and whether it is asked for sooner then.
    const cases = [_]struct { Collection, bool }{
        .{ .{ .grown = 200, .before_task = 200, .nodes_died = 99 }, true },
        .{ .{ .grown = 200, .before_task = 200, .nodes_died = 100 }, false },
        // The task has 150 in hand, and may drop them at its end: of the 50 at most 24 are dead, or 25.
        .{ .{ .grown = 200, .before_task = 50, .nodes_died = 14, .others_died = 10 }, true },
        .{ .{ .grown = 200, .before_task = 50, .nodes_died = 15, .others_died = 10 }, false },
        // It has made all of them, or nearly.
        .{ .{ .grown = 200, .before_task = 0 }, false },
        .{ .{ .grown = 200, .before_task = 39 }, false },
        // A full one that found nothing dead found none of these, and what it did find may have been old.
        .{ .{ .grown = 200, .before_task = 200, .full = true }, true },
        .{ .{ .grown = 200, .before_task = 200, .nodes_died = 180, .full = true }, false },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const one, const waits = case;
        var pace: v8.young_rounds.Pace = .{};
        one.happens(&pace);
        try testing.expectEqual(!waits, pace.mayAsk());
        try testing.expectEqual(@as(usize, if (waits) v8.young_rounds.least_told else most), pace.due());
        // As long as V8's own say so, whatever the number.
        for (0..9) |_| {
            one.happens(&pace);
            try testing.expectEqual(!waits, pace.mayAsk());
        }
        // One with little before it says nothing, and ends the waiting.
        (Collection{ .grown = 30, .before_task = 30 }).happens(&pace);
        try testing.expect(pace.mayAsk());
    }
    // A full one with much dead says nothing of the young ones: the waiting for one of the agent's own goes on.
    var pace: v8.young_rounds.Pace = .{};
    const in_vain: Collection = .{ .grown = 80, .before_task = 80, .ours = true };
    in_vain.happens(&pace);
    (Collection{ .grown = 30, .before_task = 30 }).happens(&pace);
    in_vain.happens(&pace);
    (Collection{ .grown = 200, .before_task = 200, .nodes_died = 180, .full = true }).happens(&pace);
    try testing.expect(!pace.mayAsk());
}

test "node650: a collection with next to nothing before it says nothing, and takes nothing from what the one before it found" {
    const unit = Collection.unit;
    // V8 has two full ones in a row when memory is short, and may have a full one behind a young one in the same task. What each finds
    // dead, and whether the page is said to keep what it makes: of 200, that is to be more than half alive.
    for ([_]struct { full: [2]bool, died: [2]usize, waits: bool }{
        .{ .full = .{ true, true }, .died = .{ 0, 0 }, .waits = true },
        .{ .full = .{ false, true }, .died = .{ 40, 0 }, .waits = true },
        .{ .full = .{ false, false }, .died = .{ 40, 50 }, .waits = true },
        .{ .full = .{ false, false }, .died = .{ 40, 60 }, .waits = false },
        .{ .full = .{ true, false }, .died = .{ 100, 0 }, .waits = false },
    }, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var pace: v8.young_rounds.Pace = .{ .before_task = 200 * unit };
        pace.begins(1, case.full[0], 1000 * unit, 500 * unit, 200 * unit);
        pace.over((500 - case.died[0]) * unit);
        pace.begins(2, case.full[1], 1000 * unit, (500 - case.died[0]) * unit, unit);
        pace.over((500 - case.died[0] - case.died[1]) * unit);
        try testing.expectEqual(@as(u32, 2), pace.collection);
        pace.judge(1000 * unit);
        try testing.expectEqual(!case.waits, pace.mayAsk());
        try testing.expect(pace.last == null);
    }
    // What a full one finds dead may be old, whichever of the two it was: a page that is thought to keep what it makes is so still.
    for ([_][2]bool{ .{ false, true }, .{ true, false } }) |full_ones| {
        var pace: v8.young_rounds.Pace = .{ .collection = 1, .waits = .for_ours, .until = 9, .in_vain = 2, .before_task = 200 * unit };
        pace.begins(2, full_ones[0], 1000 * unit, 500 * unit, 200 * unit);
        pace.over(350 * unit);
        pace.begins(3, full_ones[1], 1000 * unit, 350 * unit, unit);
        pace.over(350 * unit);
        pace.judge(1000 * unit);
        try testing.expect(!pace.mayAsk());
    }
}

/// Script makes events until the agent's objects hold `bytes` more than after the last collection: hundreds of bytes each, and next to
/// nothing on V8's heap, which has no collection of its own for them.
fn eventsOf(page: *Page, bytes: usize, comptime kept: bool) !void {
    const before = collections(page);
    // counted wait: a round is 500 events.
    for (0..400) |_| {
        if (ffi.v8_Isolate_YoungInstanceBytes(isolateOf(page)) >= bytes) return;
        try ok(page.realm, "for (let i = 0; i < 500; i++) " ++ (if (kept) "kept[at++] = new Event('x');" else "new Event('x');") ++ " 'ok'");
        if (collections(page) != before) return error.V8HadOneOfItsOwn;
    }
    return error.TheyNeverHoldSoMuch;
}

/// A full collection of V8's own, and what it found dead has gone.
fn full(page: *Page) void {
    ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

/// Whether a turn of the event loop asks for a young collection: script makes nothing in it, and V8 has none of its own there.
fn asks(page: *Page) bool {
    const before = collections(page);
    _ = engine.runEngineTasks(page.agent);
    return collections(page) != before;
}

test "node650: a page that keeps what it makes is asked about it no more while V8's own collections find it alive, and has its young collections back when one of them finds much dead" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    const most = v8.young_rounds.most_grown;
    try ok(page.realm, "globalThis.kept = new Array(400000).fill(null); globalThis.at = 0; 'ok'");
    try collected(&page);
    // counted wait: a round is one more collection of V8's own, in a task after those that made what it finds alive.
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try eventsOf(&page, most / 4, true);
        try testing.expect(!asks(&page));
        // The last two are full ones, which would have found them dead if any had been.
        if (round < 4) ffi.v8_test_Isolate_MinorGC(isolate, 1) else full(&page);
        try eventsOf(&page, most, true);
        try testing.expect(!asks(&page));
    }
    // One with next to nothing to look at says nothing, and the waiting is over. The next that is asked for is to say whether they are
    // worth it again, for which a few are enough.
    full(&page);
    try testing.expect(!asks(&page));
    full(&page);
    try testing.expect(!asks(&page));
    try eventsOf(&page, most / 4, true);
    try testing.expect(asks(&page));
    // The page begins to drop what it makes, and V8's next one finds that.
    try eventsOf(&page, most / 4, false);
    ffi.v8_test_Isolate_MinorGC(isolate, 1);
    for (0..3) |round| {
        errdefer std.debug.print("dropping, round {d}\n", .{round});
        try testing.expect(!asks(&page));
        try eventsOf(&page, most, false);
        try testing.expect(asks(&page));
    }
}

test "node650: each collection is told with what it found of the objects that are no nodes, and which one it was" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    const pace = &v8.isolate_templates.getTemplateStorage(isolate).?.young_pace;
    try ok(page.realm, "globalThis.kept = []; 'ok'");
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    // Three of four are dropped. (One or two may be held still by the script that made them.)
    while (ffi.v8_Isolate_YoungInstanceBytes(isolate) < v8.young_rounds.least_told) {
        try ok(page.realm, "for (let i = 0; i < 1500; i++) { new Event('x'); if (i % 3 === 0) kept.push(new Event('y')); } 'ok'");
    }
    const before = ffi.v8_Isolate_CollectionSerial(isolate);
    const grown = ffi.v8_Isolate_YoungInstanceBytes(isolate);
    try testing.expectEqual(before, pace.collection);
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 1));
    try testing.expectEqual(before + 1, pace.collection);
    const last = pace.last orelse return error.NotTold;
    try testing.expect(!last.full);
    try testing.expectEqual(grown, last.grown);
    try testing.expect(last.others_died <= grown / 4 * 3 and last.others_died >= grown / 10 * 7);
    // The next has too little before it to say anything, and is known all the same. So is a full one.
    const died = last.others_died;
    try ok(page.realm, "'ok'");
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 0));
    try testing.expectEqual(before + 2, pace.collection);
    try testing.expectEqual(grown, pace.last.?.grown);
    try testing.expect(pace.last.?.others_died >= died);
    ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
    try testing.expectEqual(ffi.v8_Isolate_CollectionSerial(isolate), pace.collection);
    try testing.expect(pace.collection > before + 2);
    try testing.expect(pace.last.?.full);
    // One that had enough stands in its place.
    pace.judge(0);
    try testing.expect(pace.last == null);
}

test "node650: objects that are no nodes count as nodes do" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    const before = collections(&page);
    // (An event holds hundreds of bytes, and it is a fraction of the young generation.)
    try ok(page.realm, "for (let i = 0; i < 2000; i++) new Event('x'); 'ok'");
    try testing.expectEqual(before, collections(&page));
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, 0, v8.young_rounds.most_grown));
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 200_000));
    try testing.expectEqual(before + 1, collections(&page));
}

test "node650: an agent rests from the first time that its loop has nothing to do on, until its objects are others, and is looked at once" {
    const rounds = v8.young_rounds;
    const least = rounds.least_at_rest;
    var pace: rounds.Pace = .{};
    var now: u64 = 7;
    // For a little nobody comes back.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = least - 1 }, 0, false, now));
    try testing.expect(!pace.hasRested(.{ .grown = least - 1 }, now + rounds.rest_ns));
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, 0, false, now));
    // The loop turns on the way, and asks again.
    try testing.expectEqual(@as(?u64, rounds.rest_ns - 3), pace.untilRest(.{ .grown = least }, 0, false, now + 3));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + rounds.rest_ns - 1));
    // A task made more: from there.
    now += 50;
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least + 100 }, 0, false, now));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + rounds.rest_ns));
    try testing.expectEqual(@as(?u64, 0), pace.untilRest(.{ .grown = least + 100 }, 0, false, now + rounds.rest_ns + 5));
    try testing.expect(pace.hasRested(.{ .grown = least + 100 }, now + rounds.rest_ns + 5));
    pace.looked();
    // It lives, and is not asked about again, however long that takes.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = least + 100 }, 0, false, now + 9 * rounds.rest_ns));
    try testing.expect(!pace.hasRested(.{ .grown = least + 100 }, now + 9 * rounds.rest_ns));
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least + 200 }, 0, false, now + 9 * rounds.rest_ns));
    // A page that does the same in each of its tasks has grown by as much behind the next one's collection, and has not rested.
    pace = .{};
    for (1..64) |i| {
        const at = now + i * rounds.rest_ns;
        const same: rounds.Pace.Objects = .{ .grown = least, .collection = @intCast(i) };
        try testing.expect(!pace.hasRested(same, at));
        try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(same, 0, false, at));
    }
    // A timer that makes nothing ends no rest: every 50 ms the loop works, and has nothing to do again.
    pace = .{};
    const tick = rounds.rest_ns / 2;
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, 0, false, now));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + tick));
    try testing.expectEqual(@as(?u64, tick), pace.untilRest(.{ .grown = least }, 0, false, now + tick));
    try testing.expect(pace.hasRested(.{ .grown = least }, now + 2 * tick));
    // One that makes a little each time comes before the agent has rested, and nobody else has the loop come back.
    pace = .{};
    var grown: usize = least;
    for (0..64) |i| {
        const at = now + i * tick;
        try testing.expect(!pace.hasRested(.{ .grown = grown }, at));
        try testing.expect(pace.untilRest(.{ .grown = grown }, 0, false, at).? > tick);
        grown += 100;
    }
    // Where V8's own find little dead the agent's objects are looked at all the same, for V8 looked in the middle of a task.
    pace = .{};
    (Collection{ .grown = 80, .before_task = 80 }).happens(&pace);
    try testing.expect(!pace.mayAsk());
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, 0, false, now));
    // Where those that it asked for do, none comes at rest.
    (Collection{ .grown = 80, .before_task = 80, .ours = true }).happens(&pace);
    try testing.expect(!pace.mayAsk());
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = most_of_all }, 0, false, now));
    // But all of its garbage is looked at when they have dropped much since the last full one, and it has rested for longer.
    const much = rounds.much_dropped;
    const long = rounds.long_rest_ns;
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = most_of_all }, much - 1, false, now));
    try testing.expectEqual(@as(?u64, long), pace.untilRest(.{ .grown = most_of_all }, much, false, now));
    try testing.expect(!pace.hasRested(.{ .grown = most_of_all }, now + long - 1));
    try testing.expect(pace.hasRested(.{ .grown = most_of_all }, now + long) and pace.rest.what == .all);
    // Its young objects first, where they are worth it, and then the rest: from there.
    pace = .{};
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, much, false, now));
    try testing.expect(pace.hasRested(.{ .grown = least }, now + rounds.rest_ns) and pace.rest.what == .young);
    pace.looked();
    now += rounds.rest_ns;
    try testing.expectEqual(@as(?u64, long), pace.untilRest(.{ .grown = 0 }, much, false, now));
    try testing.expectEqual(@as(?u64, 1), pace.untilRest(.{ .grown = 0 }, much, false, now + long - 1));
    try testing.expect(pace.hasRested(.{ .grown = 0 }, now + long) and pace.rest.what == .all);
    pace.looked();
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = 0 }, much, false, now + 9 * long));
    // V8 has had it.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = 0 }, 0, false, now + 9 * long));
}

test "node650: the lists of an agent's collections are looked at when it has rested, once its young objects were, and before all that it has" {
    const rounds = v8.young_rounds;
    const least = rounds.least_at_rest;
    const much = rounds.much_dropped;
    var pace: rounds.Pace = .{};
    var now: u64 = 1_000_000_000;
    // Nothing to collect: the lists, after as long as young objects would wait.
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{}, 0, true, now));
    try testing.expect(pace.hasRested(.{}, now + rounds.rest_ns) and pace.rest.what == .lists);
    pace.looked();
    // Once, whatever came of it.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{}, 0, true, now + 9 * rounds.rest_ns));
    // Young objects go first; a page that waits for all of it to be looked at, which is a second, has given its lists back by then.
    pace = .{};
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, much, true, now));
    try testing.expect(pace.rest.what == .young);
    now += rounds.rest_ns;
    pace.looked();
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .collection = 1 }, much, true, now));
    try testing.expect(pace.hasRested(.{ .collection = 1 }, now + rounds.rest_ns) and pace.rest.what == .lists);
    now += rounds.rest_ns;
    pace.looked();
    try testing.expectEqual(@as(?u64, rounds.long_rest_ns), pace.untilRest(.{ .collection = 1 }, much, false, now));
    try testing.expect(pace.hasRested(.{ .collection = 1 }, now + rounds.long_rest_ns) and pace.rest.what == .all);
    now += rounds.long_rest_ns;
    pace.looked();
    // What that collection wrote, in turn; and then nothing brings the loop back.
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .collection = 2 }, 0, true, now));
    try testing.expect(pace.rest.what == .lists);
    pace.looked();
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .collection = 2 }, 0, false, now + 9 * rounds.rest_ns));
}

const most_of_all = v8.young_rounds.most_grown - 1;

/// The event loop waits, as `delay` says or for V8 to wake it, which it asks after every few milliseconds: a loop that turned and turned
/// meanwhile took a processor for as long.
fn sleepsFor(delay: ?u64) void {
    clock.sleep(@min(delay orelse std.math.maxInt(u64), 5 * std.time.ns_per_ms));
}

/// The event loop turns, and waits for as long as the engine says, until the engine has had a young collection. False: it says that it has
/// nothing to come back for, and the loop sleeps, or nothing but what V8 does by itself after some seconds.
fn collectsAtRest(page: *Page) !bool {
    const before = collections(page);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the collection of an agent that rests")) {
        _ = engine.runEngineTasks(page.agent);
        if (collections(page) != before) return true;
        const delay = engine.nextEngineTaskDelay(page.agent) orelse return false;
        // (V8 has a task of its own for when some seconds have gone by, its memory reducer's. None of the agent's rests is as long.)
        if (delay > v8.young_rounds.long_rest_ns) return false;
        sleepsFor(delay);
    }
    return error.NoCollection;
}

test "node650: what an agent's objects hold is collected when its loop has had nothing to do for a while, though it is less than brings one between two tasks" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    for (0..3) |_| {
        try collected(&page);
        try loopWaits(&page);
        // (An event holds hundreds of bytes.)
        try ok(page.realm, "for (let i = 0; i < 4000; i++) new Event('x'); 'ok'");
        const before = collections(&page);
        try testing.expect(try collectsAtRest(&page));
        try testing.expectEqual(before + 1, collections(&page));
        // Once: the loop is not woken again for the same.
        try testing.expect(!try collectsAtRest(&page));
        // Nor for a little.
        try ok(page.realm, "new Event('x'); 'ok'");
        try testing.expect(!try collectsAtRest(&page));
    }
}

fn fullCollections(page: *const Page) u64 {
    var count: u64 = 0;
    var longest: u64 = 0;
    var most: u64 = 0;
    ffi.v8_Debug_FullGCPauses(isolateOf(page), &count, &longest, &most);
    return count;
}

/// Those of them that V8 had because some seconds had gone by (v8_wrapper.cpp isMemoryReducer): on a host that is slow enough they come in
/// the middle of anything, and what the young ones dropped counts anew from there.
fn fullsByTheClock(page: *const Page) u64 {
    return ffi.v8_Debug_FullGCsByTheClock(isolateOf(page));
}

test "node650: an agent whose young collections have dropped much has a full one when it has rested for longer" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    // counted wait: a round is one more when V8 had a full collection by the clock in the last.
    for (0..8) |_| {
        try loopWaits(&page);
        const by_the_clock = fullsByTheClock(&page);
        const before = fullCollections(&page);
        // Two hundred thousand events, which young collections find dead.
        for (0..10) |_| {
            try ok(page.realm, "for (let i = 0; i < 20000; i++) new Event('x'); 'ok'");
            while (engine.runEngineTasks(page.agent)) {}
        }
        if (fullsByTheClock(&page) != by_the_clock) continue;
        try testing.expectEqual(before, fullCollections(&page));
        try testing.expect(ffi.v8_Isolate_DroppedSinceFull(isolateOf(&page)) >= v8.young_rounds.much_dropped);
        const waiting: give_up.Deadline = .default();
        while (fullCollections(&page) == before) {
            while (engine.runEngineTasks(page.agent)) {}
            if (fullCollections(&page) != before) break;
            // (While V8 marks on other threads it has nothing for this one, which it wakes when it is done.)
            const delay = engine.nextEngineTaskDelay(page.agent);
            if (delay == null and !ffi.v8_test_Isolate_CppHeapIsMarking(isolateOf(&page))) return error.TheLoopSleepsForGood;
            if (!waiting.on("the full collection of an agent that rests")) return error.NoFullCollection;
            sleepsFor(delay);
        }
        if (fullsByTheClock(&page) != by_the_clock) continue;
        // It is not asked for again: from here they count anew. (V8's own memory reducer may come for more, some seconds later.)
        return testing.expect(ffi.v8_Isolate_DroppedSinceFull(isolateOf(&page)) < v8.young_rounds.much_dropped);
    }
    return error.TheClockCollectsEachTime;
}

/// What `collectNow()` answered, called by script.
var answered: ?bool = null;

fn collectNow(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    answered = ffi.v8_Isolate_RunYoungCollection(info.getIsolate(), 1, 1);
}

test "node650: with script on the stack no young collection runs, in a loop that turns inside a task" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    {
        const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx orelse return error.NoContext));
        ffi.v8_Isolate_Enter(isolate);
        defer ffi.v8_Isolate_Exit(isolate);
        const scope = ffi.v8_HandleScope_New(isolate) orelse return error.NoScope;
        defer ffi.v8_HandleScope_Dispose(scope);
        const function = ffi.v8_Function_NewWithData(context, collectNow, null, 0) orelse return error.NoFunction;
        defer ffi.v8_Value_Dispose(function);
        const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
        defer ffi.v8_Object_Dispose(global);
        const key = ffi.v8_String_NewFromUtf8(isolate, "collectNow", "collectNow".len) orelse return error.NoString;
        defer ffi.v8_String_Dispose(key);
        try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), function));
    }
    try collected(&page);
    try garbage(&page, 1);
    const before = collections(&page);
    try ok(page.realm, "collectNow(); 'ok'");
    try testing.expectEqual(@as(?bool, false), answered);
    try testing.expectEqual(before, collections(&page));
    // It waits still, for the turn that comes.
    try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolate));
}

test "node650: a young collection that is due while V8 marks for a full one does nothing, and the next one comes" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    const most = v8.young_rounds.most_grown;
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    for (0..3) |round| {
        try collected(&page);
        try garbage(&page, 1);
        // Nodes with wrappers, which the marking and what comes after it must both know.
        try ok(page.realm, "globalThis.kept = Array.from({ length: 200 }, (_, i) => { const e = document.createElement('p'); e.id = 'k' + i; return e; }); 'ok'");
        try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolate));
        const before = collections(&page);
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(before, collections(&page));
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost while it marked'");
        // The marking ends, and the page's nodes are what they were.
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost after it'");
        errdefer std.debug.print("round {d}\n", .{round});
        try garbage(&page, 1);
        const after = collections(&page);
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(after + 1, collections(&page));
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost in the young one'");
    }
}

test "node650: the task that waits goes with the agent's others, and none is kept after them" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    try collected(&page);
    try garbage(&page, 1);
    try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolate));
    ffi.v8_Isolate_CloseForegroundTasks(isolate);
    try testing.expect(!ffi.v8_Debug_KeepsYoungCollection(isolate));
    // The page goes on as far as its end does: V8 collects, posts, and is not asked.
    try collected(&page);
    try garbage(&page, 1);
    try testing.expect(!ffi.v8_Debug_KeepsYoungCollection(isolate));
    try testing.expectEqual(@as(?u64, null), engine.nextEngineTaskDelay(page.agent));
}

test "node650: an agent ends with the task still waiting" {
    for (0..3) |_| {
        var page = try Page.make();
        errdefer page.end();
        try collected(&page);
        try garbage(&page, 1);
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        page.end();
    }
}

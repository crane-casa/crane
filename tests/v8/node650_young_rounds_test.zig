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
        try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, most / 2, most, null));
        try testing.expectEqual(before, collections(&page));
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most, null));
        try testing.expectEqual(before + 1, collections(&page));
    }
}

test "node650: a young collection that found little dead has the next wait, for longer each time, and one that was worth it ends that" {
    var pace: v8.young_rounds.Pace = .{};
    // (Across the end of what counts them, too.)
    var collection: u32 = std.math.maxInt(u32) - 9;
    const most = v8.young_rounds.most_grown;
    try testing.expect(pace.mayAsk(collection, 100));
    try testing.expectEqual(most, pace.due());
    for ([_]u32{ 1, 3, 7, 7 }) |waits| {
        // 80 more since the last, of which it finds 20 of the nodes' dead and 10 of the others'.
        pace.ask(.{ .collection = collection, .nodes = 100, .grown = 80, .others_died = 10 });
        for (0..waits) |more| try testing.expect(!pace.mayAsk(collection +% @as(u32, @intCast(more)), 80));
        try testing.expect(pace.mayAsk(collection +% waits, 80));
        // It is to say whether they are worth it again, for which a few are enough.
        try testing.expectEqual(most / 4, pace.due());
        collection +%= waits + 1;
    }
    pace.ask(.{ .collection = collection, .nodes = 100, .grown = 80, .others_died = 20 });
    try testing.expect(pace.mayAsk(collection, 80));
    try testing.expectEqual(most, pace.due());
    // The first of a row again.
    collection +%= 1;
    pace.ask(.{ .collection = collection, .nodes = 100, .grown = 80, .others_died = 0 });
    try testing.expect(!pace.mayAsk(collection, 100));
    try testing.expect(pace.mayAsk(collection +% 1, 100));
    // What another has come after says nothing.
    collection +%= 2;
    pace.ask(.{ .collection = collection, .nodes = 100, .grown = 80, .others_died = 0 });
    try testing.expect(pace.mayAsk(collection +% 1, 100));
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

test "node650: a young collection says what it found of the objects that are no nodes, and which one it was" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    try ok(page.realm, "globalThis.kept = []; for (let i = 0; i < 1500; i++) { new Event('x'); if (i % 3 === 0) kept.push(new Event('y')); } 'ok'");
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    const before = ffi.v8_Isolate_CollectionSerial(isolate);
    var others: ffi.YoungCollection = undefined;
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 1, &others));
    try testing.expectEqual(before + 1, others.collection);
    // Three of four were dropped. (One or two may be held still by the script that made them.)
    try testing.expect(others.grown >= 2000 * @sizeOf(usize));
    try testing.expect(others.died <= others.grown / 4 * 3 and others.died >= others.grown / 10 * 7);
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
    try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, 0, v8.young_rounds.most_grown, null));
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 200_000, null));
    try testing.expectEqual(before + 1, collections(&page));
}

test "node650: an agent rests from the first time that its loop has nothing to do on, until its objects are others, and is looked at once" {
    const rounds = v8.young_rounds;
    const least = rounds.least_at_rest;
    var pace: rounds.Pace = .{};
    var now: u64 = 7;
    // For a little nobody comes back.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = least - 1 }, 0, now));
    try testing.expect(!pace.hasRested(.{ .grown = least - 1 }, now + rounds.rest_ns));
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, 0, now));
    // The loop turns on the way, and asks again.
    try testing.expectEqual(@as(?u64, rounds.rest_ns - 3), pace.untilRest(.{ .grown = least }, 0, now + 3));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + rounds.rest_ns - 1));
    // A task made more: from there.
    now += 50;
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least + 100 }, 0, now));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + rounds.rest_ns));
    try testing.expectEqual(@as(?u64, 0), pace.untilRest(.{ .grown = least + 100 }, 0, now + rounds.rest_ns + 5));
    try testing.expect(pace.hasRested(.{ .grown = least + 100 }, now + rounds.rest_ns + 5));
    pace.looked();
    // It lives, and is not asked about again, however long that takes.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = least + 100 }, 0, now + 9 * rounds.rest_ns));
    try testing.expect(!pace.hasRested(.{ .grown = least + 100 }, now + 9 * rounds.rest_ns));
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least + 200 }, 0, now + 9 * rounds.rest_ns));
    // A page that does the same in each of its tasks has grown by as much behind the next one's collection, and has not rested.
    pace = .{};
    for (1..64) |i| {
        const at = now + i * rounds.rest_ns;
        const same: rounds.Pace.Objects = .{ .grown = least, .collection = @intCast(i) };
        try testing.expect(!pace.hasRested(same, at));
        try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(same, 0, at));
    }
    // A timer that makes nothing ends no rest: every 50 ms the loop works, and has nothing to do again.
    pace = .{};
    const tick = rounds.rest_ns / 2;
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, 0, now));
    try testing.expect(!pace.hasRested(.{ .grown = least }, now + tick));
    try testing.expectEqual(@as(?u64, tick), pace.untilRest(.{ .grown = least }, 0, now + tick));
    try testing.expect(pace.hasRested(.{ .grown = least }, now + 2 * tick));
    // One that makes a little each time comes before the agent has rested, and nobody else has the loop come back.
    pace = .{};
    var grown: usize = least;
    for (0..64) |i| {
        const at = now + i * tick;
        try testing.expect(!pace.hasRested(.{ .grown = grown }, at));
        try testing.expect(pace.untilRest(.{ .grown = grown }, 0, at).? > tick);
        grown += 100;
    }
    // Where young collections find little dead, none comes at rest.
    pace.ask(.{ .collection = 1, .nodes = 100, .grown = 80, .others_died = 0 });
    try testing.expect(!pace.mayAsk(1, 100));
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = most_of_all }, 0, now));
    // But all of its garbage is looked at when they have dropped much since the last full one, and it has rested for longer.
    const much = rounds.much_dropped;
    const long = rounds.long_rest_ns;
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = most_of_all }, much - 1, now));
    try testing.expectEqual(@as(?u64, long), pace.untilRest(.{ .grown = most_of_all }, much, now));
    try testing.expect(!pace.hasRested(.{ .grown = most_of_all }, now + long - 1));
    try testing.expect(pace.hasRested(.{ .grown = most_of_all }, now + long) and pace.rest.what == .all);
    // Its young objects first, where they are worth it, and then the rest: from there.
    pace = .{};
    try testing.expectEqual(@as(?u64, rounds.rest_ns), pace.untilRest(.{ .grown = least }, much, now));
    try testing.expect(pace.hasRested(.{ .grown = least }, now + rounds.rest_ns) and pace.rest.what == .young);
    pace.looked();
    now += rounds.rest_ns;
    try testing.expectEqual(@as(?u64, long), pace.untilRest(.{ .grown = 0 }, much, now));
    try testing.expectEqual(@as(?u64, 1), pace.untilRest(.{ .grown = 0 }, much, now + long - 1));
    try testing.expect(pace.hasRested(.{ .grown = 0 }, now + long) and pace.rest.what == .all);
    pace.looked();
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = 0 }, much, now + 9 * long));
    // V8 has had it.
    try testing.expectEqual(@as(?u64, null), pace.untilRest(.{ .grown = 0 }, 0, now + 9 * long));
}

const most_of_all = v8.young_rounds.most_grown - 1;

/// The event loop turns, and waits for as long as the engine says, until the engine has had a young collection. False: it says that it has
/// nothing to come back for, and the loop sleeps.
fn collectsAtRest(page: *Page) !bool {
    const before = collections(page);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the collection of an agent that rests")) {
        _ = engine.runEngineTasks(page.agent);
        if (collections(page) != before) return true;
        if (engine.nextEngineTaskDelay(page.agent) == null) return false;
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

test "node650: an agent whose young collections have dropped much has a full one when it has rested for longer" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    try loopWaits(&page);
    const before = fullCollections(&page);
    // Two hundred thousand events, which young collections find dead.
    for (0..10) |_| {
        try ok(page.realm, "for (let i = 0; i < 20000; i++) new Event('x'); 'ok'");
        while (engine.runEngineTasks(page.agent)) {}
    }
    try testing.expectEqual(before, fullCollections(&page));
    try testing.expect(ffi.v8_Isolate_DroppedSinceFull(isolateOf(&page)) >= v8.young_rounds.much_dropped);
    const waiting: give_up.Deadline = .default();
    while (fullCollections(&page) == before) {
        while (engine.runEngineTasks(page.agent)) {}
        if (fullCollections(&page) != before) break;
        // (While V8 marks on other threads it has nothing for this one, which it wakes when it is done.)
        if (engine.nextEngineTaskDelay(page.agent) == null and !ffi.v8_test_Isolate_CppHeapIsMarking(isolateOf(&page))) return error.TheLoopSleepsForGood;
        if (!waiting.on("the full collection of an agent that rests")) return error.NoFullCollection;
    }
    // It is not asked for again: from here they count anew. (V8's own memory reducer may come for more, some seconds later.)
    try testing.expect(ffi.v8_Isolate_DroppedSinceFull(isolateOf(&page)) < v8.young_rounds.much_dropped);
}

/// What `collectNow()` answered, called by script.
var answered: ?bool = null;

fn collectNow(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    answered = ffi.v8_Isolate_RunYoungCollection(info.getIsolate(), 1, 1, null);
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
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most, null));
        try testing.expectEqual(before, collections(&page));
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost while it marked'");
        // The marking ends, and the page's nodes are what they were.
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost after it'");
        errdefer std.debug.print("round {d}\n", .{round});
        try garbage(&page, 1);
        const after = collections(&page);
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most, null));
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

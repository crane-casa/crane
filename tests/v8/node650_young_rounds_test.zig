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
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

fn counter(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, name)) return c.value;
    return error.CounterMissing;
}

/// Garbage of V8's own, `bytes` of it and a little more: arrays of small integers, four bytes each.
fn garbage(page: *Page, bytes: usize) !void {
    var source: [160]u8 = undefined;
    const of_one = 1024 * 4 + 64;
    try ok(page.realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < {d}; i++) globalThis.last = new Array(1024).fill(i); last = null; 'ok'", .{bytes / of_one + 1}));
}

/// A young collection has just run: the allocation that found no room.
fn collected(page: *Page) !void {
    const before = try counter("minor_gc_count");
    const step = ffi.v8_Isolate_YoungSemispace(isolateOf(page)) / 64;
    for (0..200) |_| {
        try garbage(page, step);
        if (try counter("minor_gc_count") != before) return;
    }
    return error.NoCollection;
}

/// The event loop's turns until the engine has nothing to do at once: what it answers when the loop asks how long it may wait, and its
/// tasks when that is not at all.
fn loopWaits(page: *Page) !void {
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
        const before = try counter("minor_gc_count");
        while (engine.runEngineTasks(page.agent)) {}
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        try testing.expectEqual(before, try counter("minor_gc_count"));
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
        const before = try counter("minor_gc_count");
        try garbage(&page, capacity / 100 * 50);
        try loopWaits(&page);
        try testing.expectEqual(before, try counter("minor_gc_count"));
        try testing.expect(ffi.v8_Debug_KeepsYoungCollection(isolateOf(&page)));
        try garbage(&page, capacity / 100 * 36);
        // (The allocation did not find it full: this is about the turn.)
        try testing.expectEqual(before, try counter("minor_gc_count"));
        try loopWaits(&page);
        try testing.expectEqual(before + 1, try counter("minor_gc_count"));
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
        const before = try counter("minor_gc_count");
        try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, most / 2, most));
        try testing.expectEqual(before, try counter("minor_gc_count"));
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(before + 1, try counter("minor_gc_count"));
    }
}

test "node650: objects that are no nodes count as nodes do" {
    var page = try Page.make();
    defer page.end();
    const isolate = isolateOf(&page);
    try ok(page.realm, "for (let i = 0; i < 100; i++) new Event('x'); 'ok'");
    try collected(&page);
    const before = try counter("minor_gc_count");
    // (An event holds hundreds of bytes, and it is a fraction of the young generation.)
    try ok(page.realm, "for (let i = 0; i < 2000; i++) new Event('x'); 'ok'");
    try testing.expectEqual(before, try counter("minor_gc_count"));
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    try testing.expect(!ffi.v8_Isolate_RunYoungCollection(isolate, 0, v8.young_rounds.most_grown));
    try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, 0, 200_000));
    try testing.expectEqual(before + 1, try counter("minor_gc_count"));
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
    const before = try counter("minor_gc_count");
    try ok(page.realm, "collectNow(); 'ok'");
    try testing.expectEqual(@as(?bool, false), answered);
    try testing.expectEqual(before, try counter("minor_gc_count"));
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
        const before = try counter("minor_gc_count");
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(before, try counter("minor_gc_count"));
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost while it marked'");
        // The marking ends, and the page's nodes are what they were.
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        try ok(page.realm, "kept.every((e, i) => e.id === 'k' + i) ? 'ok' : 'lost after it'");
        errdefer std.debug.print("round {d}\n", .{round});
        try garbage(&page, 1);
        const after = try counter("minor_gc_count");
        try testing.expect(ffi.v8_Isolate_RunYoungCollection(isolate, most, most));
        try testing.expectEqual(after + 1, try counter("minor_gc_count"));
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

//! Script that is asked to end does end, where V8 lets it (GitHub #1613; HTML
//! 8.1.4.5, "abort a running script").
//!
//! V8's optimizing compiler has a check for interrupts in each loop, and
//! leaves it out of a loop that it knows to make fewer than 5,000 turns
//! (src/compiler/turboshaft/loop-unrolling-reducer.h
//! LoopStackCheckElisionReducer). In V8 16.0.141.32 three kinds of loop lose it
//! that never end by themselves:
//! - V8 marks the short loop and drops the next check that it meets, whichever
//!   loop that is of. A loop that V8 makes itself has none: `new Array(100)`
//!   fills the new array with holes in one, and WebAssembly's `array.new` is
//!   one too. So the loop around it loses its check, and now and then the one
//!   after it (in V8 16.2, whose optimizing compiler has another front end,
//!   that one always does, and so does one inside a short loop);
//! - it counts a loop whose counter wraps around as one of few turns;
//! - it drops every check of a loop in a function of more than a million
//!   operations.
//! Nothing ends such a loop: not `worker.terminate()`, not a tab that closes,
//! and not an agent's memory limit (#1612, tests/v8/oom418_memory_limit_test.zig).
//!
//! The code of V8's other compilers and its interpreter look for interrupts
//! when their function's budget is used up. Two budgets are so large that a
//! loop runs on for seconds or minutes: that of a function which is being
//! compiled, and that of a function of more than 60 KB of bytecode.
//!
//! Crane links V8 as it is published, so these loops are V8's to repair, and
//! what ends one is the end of its process, once each page has its own (#691).
//! The loops of this file are their neighbours that do end, so that an update
//! of V8 does not add to them.
//!
//! Each loop here allocates, and has an end of its own, far off, so that a loop
//! that cannot be stopped fails its test and does not hang it. The end is asked
//! for from inside a collection, at a count of collections (one comes after each
//! megabyte or so), when the loop has long run in the code of the optimizing
//! compiler, and has to come within a few more.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}

fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// Asks for the end of the agent's script at its `at`th collection from now on.
const Ender = struct {
    agent: *engine.Agent,
    at: u32,
    collections: u32 = 0,

    fn afterCollection(_: *ffi.Isolate, _: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
        const self: *Ender = @ptrCast(@alignCast(data.?));
        self.collections += 1;
        if (self.collections == self.at) return engine.abortRunningScript(self.agent);
        // The optimizing compiler works on a thread of its own, which may have to wait for a processor: the loop stands for a moment now and then.
        if (self.collections < self.at and self.collections % 50 == 0) @import("clock").sleep(5 * std.time.ns_per_ms);
    }
};

/// How many collections a script may still make once it is asked to end. Optimized code looks at each turn of a loop. The code of V8's other
/// compilers and its interpreter look when a budget is used up, some thousand turns later. Each loop here comes to its own end after many
/// hundreds more.
const at_most_after = 100;

/// The collection at which most loops are asked to end: V8's optimizing compiler has them by then. (A loop that it takes the check out of,
/// around `new Array(100)`, could not be ended any more at the 64th, each of 24 times.)
const late = 300;

/// `script` runs until it is asked to end, at its `at`th collection: it must not go on, nor come to its value. `prepare` and then `warm_up`, ten
/// times, run before it.
fn expectEnds(at: u32, prepare: []const u8, warm_up: []const u8, script: []const u8) !void {
    test_process.start();
    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const hooks: engine.HostHooks = .{};
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = testing.allocator });
    defer engine.destroyAgent(agent);
    const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://loops.test", .browser_scope = &scope, .create_global_object = createGlobal });
    defer engine.destroyWindowRealm(realm, .global_detached);
    if (prepare.len != 0) (try engine.evaluateClassicScript(realm, .{ .utf8 = prepare }, "prepare.js", null, .{ .report = report })).release();
    // The optimizing compiler works on a thread of its own, and what it makes is taken over at a function's next call: so in rounds, with a pause
    // after each. (Were it slower than all of them, the test would ask less, and pass all the same.)
    if (warm_up.len != 0) for (0..10) |_| {
        (try engine.evaluateClassicScript(realm, .{ .utf8 = warm_up }, "warm.js", null, .{ .report = report })).release();
        @import("clock").sleep(10 * std.time.ns_per_ms);
    };

    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    var ender: Ender = .{ .agent = agent, .at = at };
    ffi.v8_Isolate_AddCollectionEpilogue(isolate, Ender.afterCollection, &ender);
    defer ffi.v8_Isolate_RemoveCollectionEpilogue(isolate, Ender.afterCollection, &ender);
    const ended = if (engine.evaluateClassicScript(realm, .{ .utf8 = script }, "loop.js", null, .{ .report = report })) |value| ended: {
        value.release();
        break :ended false;
    } else |_| true;
    if (ender.collections < at) return error.TheLoopIsTooShort;
    if (!ended or ender.collections > at + at_most_after) {
        std.debug.print("{s}\n  asked to end at collection {d}, it went on to number {d} and {s}\n", .{ script, at, ender.collections, if (ended) "ended there" else "came to its own end" });
        return error.ScriptRanOnAfterItsEndWasAskedFor;
    }
    // It is over, and the agent runs script again.
    engine.resumeScripts(agent);
    const sum = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = "1 + 1" }, "after.js", null, testing.allocator, .{ .report = report });
    defer testing.allocator.free(sum);
    try testing.expectEqualStrings("2", sum);
}

test "a loop around an array that V8 fills with holes itself, in more than its 5,000 turns, ends when it is asked to" {
    // (This one makes forty turns to a collection, where the others make thousands.)
    try expectEnds(1500, "", "", "(function () { let i = 0; for (; i < 1e6; i++) new Array(6000).fill(0); return i; })()");
}

/// `function`, `(n) => ...`, called often with ten turns, then once with `turns`. A function that is called once is compiled from inside its
/// running loop, and V8 sees nothing then of what stands before that loop, or around it. What it allocates it keeps in `kept`, which optimized
/// code writes to itself. A store to a property of the global object is a call, and a call hears that the script is to end.
fn expectWarmFunctionEnds(comptime function: []const u8, comptime turns: []const u8) !void {
    try expectEnds(late, "let kept; const warm = " ++ function ++ ";", "for (let k = 0; k < 20000; k++) warm(10);", "warm(" ++ turns ++ ")");
}

test "a loop without end inside a loop of a few turns ends when it is asked to" {
    // Of a loop of fewer than 80 operations V8 puts several turns into one, and a check stayed in one of those. This one is larger. (V8 16.0
    // ends it as it is, 16.2.85 does not.)
    const twelve = "i, k, i, k, i, k, i, k, i, k, i, k, ";
    try expectWarmFunctionEnds("(n) => { for (let k = 0; k < 10; k++) { for (let i = 0; i < n; i++) kept = [" ++ twelve ++ twelve ++ twelve ++ twelve ++ "]; } return 0; }", "1e8");
}

test "a loop around a loop that the script has written itself ends when it is asked to" {
    try expectEnds(late, "", "", "(function () { let i = 0, sum = 0; for (; i < 4e7; i++) { const a = new Array(8).fill(i); for (let k = 0; k < 8; k++) sum += a[k]; } return sum; })()");
}

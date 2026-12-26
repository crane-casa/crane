//! Script that is asked to end does end, whatever V8 makes of its loops
//! (GitHub #1613; HTML 8.1.4.5, "abort a running script").
//!
//! V8's optimizing compiler has a check for interrupts in each loop, and
//! leaves it out of a loop that it knows to make fewer than 5,000 turns
//! (src/compiler/turboshaft/loop-unrolling-reducer.h
//! LoopStackCheckElisionReducer). In V8 16.0.141.32 three kinds of loop lost it
//! that never end by themselves:
//! - V8 marked the short loop and dropped the next check that it met, whichever
//!   loop that was of. A loop that V8 makes itself has none: `new Array(100)`
//!   fills the new array with holes in one. So the loop around it lost its
//!   check. In V8 16.2, whose optimizing compiler has another front end, one
//!   after it did too, and one inside a short loop;
//! - it counted a loop whose counter wraps around as one of few turns;
//! - it dropped every check of a loop in a function of more than a million
//!   operations (not tested here).
//! Nothing could end such a loop any more: not `worker.terminate()`, not a tab
//! that closes, and not an agent's memory limit (#1612,
//! tests/v8/oom418_memory_limit_test.zig).
//!
//! The code of V8's other compilers and its interpreter look for interrupts
//! when their function's budget is used up. Two budgets were so large that a
//! loop ran on for seconds or minutes: that of a function which is being
//! compiled, and that of a function of more than 60 KB of bytecode.
//!
//! Crane's archives of V8 have the repairs (scripts/v8-patches).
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
        if (self.collections == self.at) engine.abortRunningScript(self.agent);
    }
};

/// How many collections a script may still make once it is asked to end. Optimized code looks at each turn of a loop. The code of V8's other
/// compilers and its interpreter look when a budget is used up, some thousand turns later. Each loop here comes to its own end after many
/// hundreds more.
const at_most_after = 100;

/// The collection at which most loops are asked to end: V8's optimizing compiler has them by then.
const late = 1500;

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

test "a loop around an array that V8 fills with holes itself ends when it is asked to" {
    try expectEnds(late, "", "", "(function () { let i = 0; for (; i < 4e7; i++) new Array(100).fill(0); return i; })()");
}

test "a loop around such an array ends when it is asked to, on both sides of V8's 5,000 turns" {
    try expectEnds(late, "", "", "(function () { let i = 0; for (; i < 4e6; i++) new Array(1000).fill(0); return i; })()");
    try expectEnds(late, "", "", "(function () { let i = 0; for (; i < 1e6; i++) new Array(4000).fill(0); return i; })()");
    try expectEnds(late, "", "", "(function () { let i = 0; for (; i < 1e6; i++) new Array(6000).fill(0); return i; })()");
}

/// `function`, `(n) => ...`, called often with ten turns, then once with `turns`. A function that is called once is compiled from inside its
/// running loop, and V8 sees nothing then of what stands before that loop, or around it. What it allocates it keeps in `kept`, which optimized
/// code writes to itself. A store to a property of the global object is a call, and a call hears that the script is to end.
fn expectWarmFunctionEnds(comptime function: []const u8, comptime turns: []const u8) !void {
    try expectEnds(late, "let kept; const warm = " ++ function ++ ";", "for (let k = 0; k < 20000; k++) warm(10);", "warm(" ++ turns ++ ")");
}

test "a loop that comes after an array that V8 fills with holes itself ends when it is asked to" {
    // (V8 16.0 ends it most of the time as it is, 16.2.85 does not.)
    try expectWarmFunctionEnds("(n) => { const first = new Array(100).fill(0); let i = 0; for (; i < n; i++) kept = [i, first]; return i; }", "1e9");
}

test "a loop without end inside a loop of a few turns ends when it is asked to" {
    // Of a loop of fewer than 80 operations V8 puts several turns into one, and a check stayed in one of those. This one is larger. (V8 16.0
    // ends it as it is, 16.2.85 does not.)
    const twelve = "i, k, i, k, i, k, i, k, i, k, i, k, ";
    try expectWarmFunctionEnds("(n) => { for (let k = 0; k < 10; k++) { for (let i = 0; i < n; i++) kept = [" ++ twelve ++ twelve ++ twelve ++ twelve ++ "]; } return 0; }", "1e8");
}

test "a loop whose counter wraps around, and never comes to its end, ends when it is asked to" {
    // 0, 2^30, -2^31, -2^30, 0 again, and always less than 2^31 - 1: V8 took it for one turn. (`turns` is its end here.)
    try expectWarmFunctionEnds("(n) => { let turns = 0; for (let i = 0; i < 0x7fffffff; i = (i + 0x40000000) | 0) { kept = [i, turns]; if (++turns > n) break; } return turns; }", "1e9");
}

/// A function `run(n, other)` of so many statements before its loop, which makes `n` turns.
fn functionOfSize(statements: usize) ![]u8 {
    var source: std.ArrayList(u8) = .empty;
    errdefer source.deinit(testing.allocator);
    try source.appendSlice(testing.allocator, "function run(n, other) { ");
    for (0..statements) |_| try source.appendSlice(testing.allocator, "if (other) other(n, 1); ");
    try source.appendSlice(testing.allocator, "let i = 0; for (; i < n; i++) new Array(100).fill(0); return i; }");
    return source.toOwnedSlice(testing.allocator);
}

test "a loop in a function that is too large to be optimized ends when it is asked to" {
    // A function of more than 60 KB of bytecode had a budget of 2^30 bytes: a second of this loop, and nine of one with arrays of 1,000.
    const large = try functionOfSize(8000);
    defer testing.allocator.free(large);
    try expectEnds(100, large, "", "run(3e7)");
}

test "a loop around a loop that the script has written itself ends when it is asked to" {
    try expectEnds(late, "", "", "(function () { let i = 0, sum = 0; for (; i < 4e7; i++) { const a = new Array(8).fill(i); for (let k = 0; k < 8; k++) sum += a[k]; } return sum; })()");
}

test "a loop of WebAssembly after an array that V8 fills itself, and around another, ends when it is asked to" {
    // (type $a (array (mut i32))) (global $kept (mut (ref null $a)) (ref.null $a))
    // (func (export "run") (param $n i32) (result i32) (local $i i32)
    //   (global.set $kept (array.new $a (i32.const 1) (i32.const 10)))
    //   (loop (global.set $kept (array.new $a (i32.const 1) (i32.const 10)))
    //         (br_if 0 (i32.lt_u (local.tee $i (i32.add (local.get $i) (i32.const 1))) (local.get $n))))
    //   (local.get $i))
    // Called often first: V8 optimizes such a function for its next call, never in the middle of one.
    try expectEnds(late,
        \\globalThis.run = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array([
        \\  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
        \\  0x01, 0x09, 0x02, 0x5e, 0x7f, 0x01, 0x60, 0x01, 0x7f, 0x01, 0x7f,
        \\  0x03, 0x02, 0x01, 0x01,
        \\  0x06, 0x07, 0x01, 0x63, 0x00, 0x01, 0xd0, 0x00, 0x0b,
        \\  0x07, 0x07, 0x01, 0x03, 0x72, 0x75, 0x6e, 0x00, 0x00,
        \\  0x0a, 0x29, 0x01, 0x27, 0x01, 0x01, 0x7f, 0x41, 0x01, 0x41, 0x0a, 0xfb, 0x06, 0x00, 0x24, 0x00,
        \\  0x03, 0x40, 0x41, 0x01, 0x41, 0x0a, 0xfb, 0x06, 0x00, 0x24, 0x00,
        \\  0x20, 0x01, 0x41, 0x01, 0x6a, 0x22, 0x01, 0x20, 0x00, 0x49, 0x0d, 0x00, 0x0b, 0x20, 0x01, 0x0b,
        \\]))).exports.run;
    , "for (let i = 0; i < 2000; i++) run(200);", "run(1e9)");
}

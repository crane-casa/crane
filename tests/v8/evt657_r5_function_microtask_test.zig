//! engine.queueFunctionMicrotask (lane evt657 round 5, GitHub #657, #665): a
//! script function queueMicrotask() queues for its own realm is kept in the
//! record of V8's microtask itself. Which functions are, and that the record
//! lets go of its function at every end it can have - run, the realm's end, a
//! checkpoint an abort ended - each seen by a WeakRef, since the function's
//! handle is in no box a leak checker counts. (A record released with a
//! function still in it fails an assertion, protocol_agents.releaseQueued.)
//! What a page sees: tests/html/evt657_r5_microtask_test.zig.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

fn queued(page: *fixture.Page) !u64 {
    if (comptime builtin.mode != .debug) return 0;
    return (try page.record()).read_path_counts.function_microtasks;
}

fn expectQueued(page: *fixture.Page, before: u64, more: u64) !void {
    if (comptime builtin.mode != .debug) return;
    try testing.expectEqual(before + more, try queued(page));
}

/// `globalThis[name]` of `realm`, a function, queued by the realm's window's
/// queueMicrotask() called from native code: no checkpoint follows.
fn queueFromNative(realm: runtime.Context, name: []const u8) !void {
    const record = realm.getRealm() orelse return error.NoRealm;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
    // The binding's own hold, as a call from script has it: the callee may
    // take it over, and the box is the caller's to free.
    const held = try fixture.global(realm, name);
    defer ffi.v8_Global_Dispose(held);
    try interfaces.WindowOrWorkerGlobalScope.call_queueMicrotask(window, .{ .function = runtime.JSValue.fromHandle(@ptrCast(held)) });
}

/// `globalThis[name]` of `from` as `globalThis.<name>` of `to`.
fn share(from: runtime.Context, to: runtime.Context, name: []const u8) !void {
    const held = try fixture.global(from, name);
    defer ffi.v8_Global_Dispose(held);
    try fixture.setGlobal(to, name, held);
}

fn collect(page: *fixture.Page) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
}

test "evt657 r5: a script function of the calling realm is queued in the microtask's own record, any other the general way, in one queue" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.log = []; 'ok'");
    const before = try queued(&page);
    try fixture.ok(page.realm,
        \\queueMicrotask(() => log.push('arrow'));
        \\queueMicrotask(function () { log.push('function'); });
        \\queueMicrotask(async () => { log.push('async'); });
        \\queueMicrotask({ method() { log.push('method'); } }.method);
        \\queueMicrotask(eval("() => log.push('eval')"));
        \\queueMicrotask(new Function("log.push('Function')"));
        \\'ok'
    );
    try expectQueued(&page, before, 6);
    try fixture.expect(page.realm, "log.splice(0).join(' ')", "arrow function async method eval Function");
    // A bound function, a built-in's, a callable proxy; and another realm's.
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.log = []; globalThis.other = () => log.push('its own'); 'ok'");
    try share(frame, page.realm, "other");
    try share(page.realm, frame, "log");
    try fixture.ok(page.realm,
        \\queueMicrotask(((text) => log.push(text)).bind(null, 'bound'));
        \\queueMicrotask(Array.prototype.push.bind(log, 'built-in'));
        \\queueMicrotask(new Proxy(() => log.push('proxy'), {}));
        \\queueMicrotask(other);
        \\queueMicrotask(() => log.push('arrow'));
        \\'ok'
    );
    try expectQueued(&page, before, 7);
    try fixture.expect(page.realm, "log.splice(0).join(' ')", "bound built-in proxy its own arrow");
    // More than the agent keeps records for, each queueing another.
    try fixture.ok(page.realm, "for (let i = 0; i < 200; i++) queueMicrotask(() => { log.push(i); queueMicrotask(() => log.push(-i)); }); 'ok'");
    try expectQueued(&page, before, 407);
    try fixture.expect(page.realm, "log.length === 400 && log.every((n, i) => n === (i < 200 ? i : 200 - i)) && log.splice(0).length", "400");
}

test "evt657 r5: in a page with isolated worlds a function is queued the general way" {
    var page = try fixture.Page.make();
    defer page.end();
    _ = try page.world(7);
    const before = try queued(&page);
    try fixture.ok(page.realm, "globalThis.ran = 0; queueMicrotask(() => { ran++; }); 'ok'");
    try expectQueued(&page, before, 0);
    try fixture.expect(page.realm, "ran", "1");
}

test "evt657 r5: a queued function that ran, or whose realm ended first, is kept by nothing" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.ran = 0; globalThis.f = () => { ran++; }; globalThis.weak = new WeakRef(f); 'ok'");
    const before = try queued(&page);
    try queueFromNative(page.realm, "f");
    try expectQueued(&page, before, 1);
    // The microtask alone holds it now, over a collection.
    try fixture.dropGlobal(page.realm, "f");
    collect(&page);
    // This script's own checkpoint runs it.
    try fixture.expect(page.realm, "ran + ' ' + (weak.deref() !== undefined)", "0 true");
    try fixture.expect(page.realm, "ran", "1");
    collect(&page);
    try fixture.expect(page.realm, "weak.deref()", "undefined");

    // A child realm that ends with one queued: it does not run.
    const child = try page.childRealm();
    try fixture.ok(child, "globalThis.g = () => { throw new Error('ran'); }; 'ok'");
    try share(child, page.realm, "g");
    try fixture.ok(page.realm, "globalThis.weak = new WeakRef(g); delete globalThis.g; 'ok'");
    try queueFromNative(child, "g");
    try expectQueued(&page, before, 2);
    try fixture.dropGlobal(child, "g");
    engine.destroyWindowRealm(child, .global_detached);
    collect(&page);
    try fixture.expect(page.realm, "weak.deref()", "undefined");
}

/// `abortAgent()`: engine.abortRunningScript on the agent, as a script
/// deadline does.
fn abortSteps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    engine.abortRunningScript(@ptrCast(@alignCast(data.?)));
    return .undefined;
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "evt657 r5: a function an aborted checkpoint discarded does not run and is let go, and the next ones run" {
    var page = try fixture.Page.make();
    defer page.end();
    var abort_function: runtime.BuiltinFunction = .{ .steps = abortSteps, .data = page.agent };
    try engine.defineBuiltinFunction(page.realm, "abortAgent", 0, &abort_function);
    try fixture.ok(page.realm, "globalThis.ran = 0; globalThis.weak = []; 'ok'");
    if (engine.evaluateClassicScript(page.realm, .{ .utf8 =
        \\queueMicrotask(() => { abortAgent(); for (;;) {} });
        \\for (let i = 0; i < 3; i++) { let f = () => { ran++; }; weak.push(new WeakRef(f)); queueMicrotask(f); f = null; }
    }, "", null, .{ .report = ignore })) |value| value.release() else |_| {}
    engine.resumeScripts(page.agent);
    try fixture.expect(page.realm, "ran", "0");
    collect(&page);
    try fixture.expect(page.realm, "weak.map((w) => w.deref()).join('|') + weak.length", "||3");
    try fixture.ok(page.realm, "queueMicrotask(() => { ran = 'again'; }); 'ok'");
    try fixture.expect(page.realm, "ran", "again");
}

//! Lane evt657 round 3 (GitHub #657, #665), on a real page with frames: what
//! the listener call's realm hint and Long Animation Frames flag must keep
//! ([ruling evt657-9] conditions (2) and (3), [ruling evt657-10]).
//!
//! DOM inner invoke step 2.12 records timing info for the event listener
//! when the listener's global is a Window; the call then records timing info
//! for the user callback, which in the same realm is nested in it and does
//! nothing (Long Animation Frames, create script entry point step 7). The
//! call leaves the second out only when the realm inner invoke found is the
//! one the call runs in (engine.CallbackInterface.timing_recorded): a long
//! listener is one script either way - one event-listener script with its
//! invoker and source location, and no user-callback script - in the one
//! call into the engine, in the generic call (a Browser with an isolated
//! world takes it), and for a bound function of a frame's function on the
//! page's target, whose function realm is the frame's.
//!
//! And steps 2.6-2.8 are asked before every listener: a listener that
//! removes its target's frame, or adopts its target into a document that is
//! not fully active, stops the listeners after it, though inner invoke finds
//! the target's window once per node document.
//!
//! A listener is long on the Browser's virtual clock: `busy(ms)` moves it
//! through a built-in the test defines (`advanceClock`), as real time moves
//! under a long script, and no real time passes.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

const isolated_worlds = browser_mod.isolated_worlds;

const is_testing = std.mem.eql(u8, platform.name, "testing");

const page_url = "http://evt657-r3.test/page.html";

const busy_script =
    \\<script>globalThis.done = false; globalThis.busy = (ms) => advanceClock(ms);</script>
;

/// `advanceClock(ms)`: the testing platform's advanceClock for the Browser
/// whose platform state is `data`, called from inside a listener.
fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const browser_platform: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    if (args.len == 0) return runtime.EngineError.TypeError;
    const ms = switch (args[0]) {
        .number => |n| n,
        else => return runtime.EngineError.TypeError,
    };
    if (!(ms > 0) or ms > 1_000) return runtime.EngineError.TypeError;
    platform.adapter.advanceClock(browser_platform, @intFromFloat(ms * std.time.ns_per_ms));
    return .undefined;
}

/// `body` in a Browser on the virtual clock, with `busy` ready. `advance`
/// outlives the realm it is defined on: the caller's Browser ends first.
fn openTimed(advance: *runtime.BuiltinFunction, body: []const u8) !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
    errdefer browser.deinit();
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    advance.* = .{ .steps = advanceSteps, .data = state.browser orelse return error.NoPlatformState };
    try loadPage(browser, body);
    const realm = browser.getRealm() orelse return error.NoRealm;
    try engine.defineBuiltinFunction(realm, "advanceClock", 1, advance);
    return browser;
}

fn truthy(browser: *browser_mod.Browser, source: []const u8) !bool {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.toBoolean(realm, held.borrow());
}

fn expectString(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn platformObject(browser: *browser_mod.Browser, source: []const u8) !*runtime.Instance {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

fn loadPage(browser: *browser_mod.Browser, body: []const u8) !void {
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html>", busy_script, body });
    defer testing.allocator.free(source);
    try context.loadHTML(source, .{ .base_url = page_url });
    try loop_settle.settle(browser);
}

fn run(browser: *browser_mod.Browser, source: []const u8) !void {
    _ = try browser.evaluateScript(source);
    while (!try truthy(browser, "done")) try loop_settle.settle(browser);
}

/// The scripts of `invoker_type` in the frames completed since `before`.
fn scriptsSince(document: *runtime.Instance, before: usize, invoker_type: dom.frame_timing.InvokerType, out: []dom.frame_timing.ScriptTimingInfo) usize {
    const frames = dom.frame_timing.completedFrames(document);
    var n: usize = 0;
    for (frames[@min(before, frames.len)..]) |frame| {
        for (frame.scripts) |script| {
            if (script.invoker_type != invoker_type) continue;
            if (n < out.len) out[n] = script;
            n += 1;
        }
    }
    return n;
}

/// A long message listener `listener_source` names, run from its task: one
/// event-listener script, attributed to MessagePort, and no user-callback
/// script.
fn expectOneListenerScript(browser: *browser_mod.Browser, document: *runtime.Instance, listener_source: []const u8) !dom.frame_timing.ScriptTimingInfo {
    _ = try browser.evaluateScript("done = false;");
    const before = dom.frame_timing.completedFrames(document).len;
    const source = try std.mem.concat(testing.allocator, u8, &.{
        "{ const channel = new MessageChannel(); channel.port2.addEventListener('message', ",
        listener_source,
        "); channel.port2.start(); channel.port1.postMessage('go'); }",
    });
    defer testing.allocator.free(source);
    try run(browser, source);
    var listeners: [4]dom.frame_timing.ScriptTimingInfo = undefined;
    var callbacks: [4]dom.frame_timing.ScriptTimingInfo = undefined;
    try testing.expectEqual(@as(usize, 1), scriptsSince(document, before, .event_listener, &listeners));
    try testing.expectEqual(@as(usize, 0), scriptsSince(document, before, .user_callback, &callbacks));
    try testing.expectEqualStrings("message", listeners[0].attribution.event_type);
    try testing.expectEqualStrings("MessagePort", listeners[0].attribution.invoker_name);
    return listeners[0];
}

const listener_page = "<script>function only_listener() { busy(60); done = true; }</script>";

test "evt657 r3: a long listener is one event-listener script with its source location, and no user-callback script (the one call)" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, listener_page);
    defer browser.deinit();
    const document = try platformObject(browser, "document");
    const script = try expectOneListenerScript(browser, document, "only_listener");
    try testing.expectEqualStrings("only_listener", script.attribution.source_function_name);
    try testing.expectEqualStrings(page_url, script.attribution.source_url);
    try testing.expectEqual(@as(i64, 1), script.attribution.source_line);
    try testing.expect(script.attribution.source_column > 1);
}

test "evt657 r3: a long listener is one event-listener script with its source location, and no user-callback script (the generic call: an isolated world)" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, listener_page);
    defer browser.deinit();
    const main_realm = (browser.current_context orelse return error.NoPage).realm orelse return error.NoRealm;
    _ = try isolated_worlds.createIsolatedWorld(main_realm, 1, "__evt657_r3_world__", false);
    try loop_settle.settle(browser);
    const document = try platformObject(browser, "document");
    const script = try expectOneListenerScript(browser, document, "only_listener");
    try testing.expectEqualStrings("only_listener", script.attribution.source_function_name);
    try testing.expectEqualStrings(page_url, script.attribution.source_url);
    try testing.expectEqual(@as(i64, 1), script.attribution.source_line);
}

test "evt657 r3: a bound function of a frame's function on the page's target is one event-listener script, bound in either realm" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, "<iframe id=f srcdoc=\"<script>function frame_listener(e) { parent.seen.push(window.event === e); parent.busy(60); parent.done = true; }</script>\"></iframe>");
    defer browser.deinit();
    try expectString(browser, "globalThis.seen = []; globalThis.fw = document.getElementById('f').contentWindow; typeof fw.frame_listener", "function");
    const document = try platformObject(browser, "document");
    _ = try expectOneListenerScript(browser, document, "fw.frame_listener.bind(null)");
    _ = try expectOneListenerScript(browser, document, "Function.prototype.bind.call(fw.frame_listener, null)");
    _ = try expectOneListenerScript(browser, document, "fw.frame_listener");
    // The listener's global - its function realm's, the frame's - has the
    // event as its current event, all three times.
    try expectString(browser, "seen.join(' ')", "true true true");
}

test "evt657 r3: a listener that removes its target's frame stops the listeners after it" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try loadPage(browser, "<iframe id=f srcdoc='<p>one'></iframe>");
    try expectString(browser,
        \\const iframe = document.getElementById('f');
        \\const fdoc = iframe.contentDocument;
        \\const seen = [];
        \\fdoc.body.addEventListener('x', () => { seen.push('L1'); iframe.remove(); });
        \\fdoc.body.addEventListener('x', () => seen.push('L2'));
        \\fdoc.body.dispatchEvent(new Event('x'));
        \\seen.join(' ')
    , "L1");
}

test "evt657 r3: a listener that adopts its target into a document that is not fully active stops the listeners after it" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try loadPage(browser, "<iframe id=g srcdoc='<p>two'></iframe>");
    try expectString(browser,
        \\const iframe = document.getElementById('g');
        \\const gdoc = iframe.contentDocument;
        \\iframe.remove();
        \\const moved = document.body.appendChild(document.createElement('p'));
        \\const seen = [];
        \\moved.addEventListener('x', () => { seen.push('a'); gdoc.adoptNode(moved); });
        \\moved.addEventListener('x', () => seen.push('b'));
        \\moved.dispatchEvent(new Event('x'));
        \\[seen.join(' '), moved.ownerDocument === gdoc].join(':')
    , "a:true");
}

test "evt657 r3: a removed frame's function, a listener on the page's target, is refused - plain or bound" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try loadPage(browser, "<iframe id=h srcdoc=\"<script>function frame_listener() { parent.ran.push('frame'); }</script>\"></iframe>");
    try expectString(browser,
        \\globalThis.ran = [];
        \\const iframe = document.getElementById('h');
        \\const fw = iframe.contentWindow;
        \\const target = document.body.appendChild(document.createElement('p'));
        \\target.addEventListener('x', fw.frame_listener);
        \\target.addEventListener('y', fw.frame_listener.bind(null));
        \\target.addEventListener('x', () => ran.push('page'));
        \\target.dispatchEvent(new Event('x'));
        \\iframe.remove();
        \\target.dispatchEvent(new Event('x'));
        \\target.dispatchEvent(new Event('y'));
        \\ran.join(' ')
    , "frame page page");
}

// ---------------------------------------------------------------------------
// Round 5: a function queueMicrotask() queued. Its call records timing info
// for a user callback as every callback's does (WebIDL "invoke a callback
// function"); inside a script that is still open - a listener's, a timer
// handler's, whose checkpoint runs the microtask - that records nothing
// (create script entry point step 7), however the call into the engine is
// made.
// ---------------------------------------------------------------------------

/// The one script of the frames completed while `source` ran, of
/// `invoker_type`, and no script of any other type.
fn expectOnlyScript(browser: *browser_mod.Browser, document: *runtime.Instance, source: []const u8, invoker_type: dom.frame_timing.InvokerType) !dom.frame_timing.ScriptTimingInfo {
    _ = try browser.evaluateScript("done = false;");
    const before = dom.frame_timing.completedFrames(document).len;
    try run(browser, source);
    var found: [4]dom.frame_timing.ScriptTimingInfo = undefined;
    for (std.enums.values(dom.frame_timing.InvokerType)) |kind| {
        const n = scriptsSince(document, before, kind, &found);
        if (kind != invoker_type) try testing.expectEqual(@as(usize, 0), n);
    }
    try testing.expectEqual(@as(usize, 1), scriptsSince(document, before, invoker_type, &found));
    return found[0];
}

/// A quick listener that queues a long function: the listener's one script
/// spans the checkpoint that ran it.
const listener_queues =
    \\const channel = new MessageChannel();
    \\channel.port2.addEventListener('message', function quick() { queueMicrotask(function queued() { busy(60); done = true; }); });
    \\channel.port2.start();
    \\channel.port1.postMessage('go');
;

/// The same function, queued by a promise job that a timer handler left.
const promise_job_queues =
    \\setTimeout(function quick() { Promise.resolve().then(function job() { queueMicrotask(function queued() { busy(60); done = true; }); }); }, 0);
;

fn expectQueuedInsideOpenScripts(browser: *browser_mod.Browser) !void {
    const document = try platformObject(browser, "document");
    const listener = try expectOnlyScript(browser, document, "{" ++ listener_queues ++ "}", .event_listener);
    try testing.expectEqualStrings("quick", listener.attribution.source_function_name);
    try testing.expectEqual(@as(i64, 60 * std.time.ns_per_ms), listener.end_ns - listener.start_ns);
    const timer = try expectOnlyScript(browser, document, promise_job_queues, .user_callback);
    try testing.expectEqualStrings("TimerHandler:setTimeout", timer.attribution.invoker_name);
    try testing.expectEqualStrings("quick", timer.attribution.source_function_name);
    try testing.expectEqual(@as(i64, 60 * std.time.ns_per_ms), timer.end_ns - timer.start_ns);
}

test "evt657 r5: a long queued function inside an open script is that script's time and no script of its own" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, "");
    defer browser.deinit();
    try expectQueuedInsideOpenScripts(browser);
}

test "evt657 r5: a long queued function inside an open script is no script of its own by the generic call either (an isolated world)" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, "");
    defer browser.deinit();
    const main_realm = (browser.current_context orelse return error.NoPage).realm orelse return error.NoRealm;
    _ = try isolated_worlds.createIsolatedWorld(main_realm, 1, "__evt657_r5_world__", false);
    try loop_settle.settle(browser);
    try expectQueuedInsideOpenScripts(browser);
}

test "evt657 r5: a frame's function queued by the page's listener, or by the frame's own queueMicrotask, is the listener's time" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, "<iframe id=f srcdoc=\"<script>function frame_queued() { parent.busy(60); parent.done = true; }</script>\"></iframe>");
    defer browser.deinit();
    try expectString(browser, "globalThis.fw = document.getElementById('f').contentWindow; typeof fw.frame_queued", "function");
    const document = try platformObject(browser, "document");
    inline for (.{ "queueMicrotask(fw.frame_queued)", "fw.queueMicrotask(fw.frame_queued)" }) |queue| {
        const script = try expectOnlyScript(browser, document,
            \\{ const channel = new MessageChannel();
            \\  channel.port2.addEventListener('message', function quick() {
        ++ queue ++
            \\; });
            \\  channel.port2.start();
            \\  channel.port1.postMessage('go'); }
        , .event_listener);
        try testing.expectEqualStrings("quick", script.attribution.source_function_name);
        try testing.expectEqual(@as(i64, 60 * std.time.ns_per_ms), script.end_ns - script.start_ns);
    }
}

test "evt657 r5: a long queued function with no script open is a user-callback script of its own" {
    if (comptime !is_testing) return error.SkipZigTest;
    var advance: runtime.BuiltinFunction = undefined;
    const browser = try openTimed(&advance, "");
    defer browser.deinit();
    const document = try platformObject(browser, "document");
    // The host's own evaluation opens no script: nothing is open when its
    // checkpoint runs the function.
    const script = try expectOnlyScript(browser, document, "queueMicrotask(function queued() { busy(60); done = true; });", .user_callback);
    try testing.expectEqualStrings("VoidFunction", script.attribution.invoker_name);
    try testing.expectEqualStrings("queued", script.attribution.source_function_name);
    try testing.expectEqual(@as(i64, 60 * std.time.ns_per_ms), script.end_ns - script.start_ns);
}

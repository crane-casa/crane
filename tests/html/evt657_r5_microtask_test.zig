//! queueMicrotask() on a real page (lane evt657 round 5, GitHub #657, #665):
//! what a queued function keeps, whichever way the engine queues it - a
//! plain script function of the calling realm by the engine's own record
//! (engine.queueFunctionMicrotask), a bound function, a callable proxy or
//! another realm's function by the general one.
//!
//! - One queue: functions of every kind, promise jobs and a mutation
//!   observer's delivery run first in, first out.
//! - An exception is reported with the place it was thrown at, whatever the
//!   value - V8's own queue for functions loses it (Runtime_
//!   ReportMessageFromMicrotask makes the message after the function's
//!   frames are gone), which is why that queue is not used ([ruling
//!   evt657-31]).
//! - The realm rules: a function of a document that is gone does not run; a
//!   page the back/forward cache keeps runs what it queued as it was left.
//! - The incumbent settings object, seen as a message's source.
//!
//! Long Animation Frames: evt657_r3_loaf_test.zig. A debugger's pause:
//! tests/devtools/evt657_r5_paused_microtask_test.zig. A checkpoint that an
//! abort ends: tests/v8/microtask_dropped_end_test.zig and
//! mtq1_window_agent_queues_test.zig.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

const page_url = "http://evt657-r5.test/page.html";

fn open(body: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><body><script>globalThis.log = [];</script>", body });
    defer testing.allocator.free(source);
    try page.loadHTML(source, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

fn expectString(browser: *Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "evt657 r5: functions of every kind, promise jobs and a mutation observer's delivery are one queue" {
    const browser = try open(
        \\<script>
        \\const node = document.createElement('p');
        \\new MutationObserver(() => log.push('4 observer')).observe(node, { attributes: true });
        \\queueMicrotask(() => log.push('1 function'));
        \\Promise.resolve().then(() => log.push('2 job'));
        \\queueMicrotask(((text) => log.push(text)).bind(null, '3 bound'));
        \\node.id = 'a';
        \\queueMicrotask(() => {
        \\  log.push('5 function');
        \\  queueMicrotask(() => log.push('8 nested function'));
        \\  Promise.resolve().then(() => log.push('9 nested job'));
        \\});
        \\Promise.resolve().then(() => log.push('6 job'));
        \\queueMicrotask(new Proxy(() => log.push('7 proxy'), {}));
        \\log.push('0 script');
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.join('; ')", "0 script; 1 function; 2 job; 3 bound; 4 observer; 5 function; 6 job; 7 proxy; 8 nested function; 9 nested job");
}

test "evt657 r5: what a queued function throws is reported where it was thrown, whatever it is, and the next one runs" {
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => { log.push([e.message, e.filename === location.href, e.lineno - first, e.colno > 0, typeof e.error].join(' ')); e.preventDefault(); });
        \\const first = (() => { try { throw new Error(); } catch (e) { return +/:(\d+):\d+\)?$/m.exec(e.stack)[1]; } })();
        \\queueMicrotask(() => {
        \\  throw 42; });
        \\queueMicrotask(() => {
        \\  throw { toString() { return 'an object'; } }; });
        \\queueMicrotask(() => {
        \\  throw new TypeError('an Error'); });
        \\queueMicrotask((() => {
        \\  throw 'bound'; }).bind(null));
        \\queueMicrotask(() => log.push('ran'));
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.join('; ')", "42 true 2 true number; an object true 4 true object; TypeError: an Error true 6 true object; bound true 8 true string; ran");
}

test "evt657 r5: a function whose frame is removed or navigated before its microtask does not run" {
    const browser = try open(
        \\<iframe id=a srcdoc="<script>function g() { parent.log.push('a'); }</script>"></iframe>
        \\<iframe id=b srcdoc="<script>function g() { parent.log.push('b'); }</script>"></iframe>
        \\<iframe id=c srcdoc="<script>function g() { parent.log.push('c'); }</script>"></iframe>
        \\<iframe id=d srcdoc="<script>function g() { parent.log.push('d'); }</script>"></iframe>
    );
    defer browser.deinit();
    try expectString(browser,
        \\const a = document.getElementById('a'), b = document.getElementById('b'), d = document.getElementById('d');
        \\// The frame's own queueMicrotask, its document gone at the checkpoint.
        \\a.contentWindow.queueMicrotask(a.contentWindow.g);
        \\a.contentWindow.queueMicrotask(a.contentWindow.g.bind(null));
        \\a.remove();
        \\// The page's, of the frame's function.
        \\queueMicrotask(b.contentWindow.g);
        \\b.remove();
        \\// A frame that stays.
        \\const c = document.getElementById('c').contentWindow;
        \\c.queueMicrotask(c.g);
        \\queueMicrotask(c.g);
        \\// An earlier microtask removes the frame: the function after it is
        \\// of a document that is gone.
        \\queueMicrotask(() => { log.push('removes d'); d.remove(); });
        \\d.contentWindow.queueMicrotask(d.contentWindow.g);
        \\'queued'
    , "queued");
    try loop_settle.settle(browser);
    try expectString(browser, "log.join('; ')", "c; c; removes d");
    // The window of a navigated frame: its document is gone for good.
    try expectString(browser,
        \\log.length = 0;
        \\globalThis.old = { queue: null, g: null };
        \\const frame = document.getElementById('c');
        \\old.queue = frame.contentWindow.queueMicrotask.bind(frame.contentWindow);
        \\old.g = frame.contentWindow.g;
        \\frame.srcdoc = '<p>next';
        \\'left'
    , "left");
    try loop_settle.settle(browser);
    try expectString(browser, "document.getElementById('c').contentDocument.body.textContent", "next");
    try expectString(browser, "try { old.queue(old.g); } catch (e) { log.push(e.name); } 'queued'", "queued");
    try loop_settle.settle(browser);
    try expectString(browser, "log.join('; ')", "");
}

test "evt657 r5: a queued function is its own incumbent, and a built-in one has the page that queued it" {
    const browser = try open(
        \\<iframe id=f srcdoc="<script>onmessage = (e) => { parent.log.push(e.data + ' ' + (e.source === parent)); };</script>"></iframe>
    );
    defer browser.deinit();
    try expectString(browser,
        \\const frame = document.getElementById('f').contentWindow;
        \\queueMicrotask(() => frame.postMessage('function', '*'));
        \\queueMicrotask(frame.postMessage.bind(frame, 'built-in', '*'));
        \\'queued'
    , "queued");
    try loop_settle.settle(browser);
    try expectString(browser, "log.join('; ')", "function true; built-in true");
}

test "evt657 r5: queueMicrotask is given a function or throws, and passes it nothing" {
    const browser = try open(
        \\<script>
        \\for (const value of [undefined, null, 1, 'f', {}, { handleEvent() {} }]) {
        \\  try { queueMicrotask(value); log.push('queued'); } catch (e) { log.push(e.name); }
        \\}
        \\queueMicrotask(function () { 'use strict'; log.push(arguments.length + ' ' + this); });
        \\queueMicrotask(function () { log.push(this === globalThis); });
        \\queueMicrotask(async function () { log.push('async'); throw new Error('a rejection'); });
        \\addEventListener('unhandledrejection', (e) => { log.push('rejected: ' + e.reason.message); e.preventDefault(); });
        \\</script>
    );
    defer browser.deinit();
    try expectString(browser, "log.join('; ')", "TypeError; TypeError; TypeError; TypeError; TypeError; TypeError; 0 undefined; true; async; rejected: a rejection");
}

// ---- A page the back/forward cache keeps ----

const routes = [_]http.Route{
    .{ .path = "/kept.html", .content_type = "text/html", .body = "<!doctype html><title>kept</title><script>" ++
        "var log = [];" ++
        "addEventListener('pageshow', (e) => log.push('pageshow ' + e.persisted));" ++
        "addEventListener('pagehide', (e) => { log.push('pagehide ' + e.persisted); queueMicrotask(() => { log.push('microtask'); queueMicrotask(() => log.push('nested')); }); });" ++
        "</script>" },
    .{ .path = "/next.html", .content_type = "text/html", .body = "<!doctype html><title>next</title>" },
};

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn evaluateIn(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
}

/// The Browser's one top-level browsing context besides the page's.
fn popupOf(browser: *Browser) ?*html.BrowsingContext {
    const realm = browser.getRealm() orelse return null;
    const navigables = dom.browser_state.navigablesOf(realm) orelse return null;
    const record = realm.getRealm() orelse return null;
    const own = dom.browser_state.browsingContextOf(@ptrCast(@alignCast(record.global_object orelse return null)));
    for (navigables.contexts()) |bc| {
        if (bc.parent != null or bc.orphaned or bc.is_closed) continue;
        if (own != null and bc == own.?) continue;
        return bc;
    }
    return null;
}

fn realmOf(bc: *html.BrowsingContext) ?runtime.Context {
    const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse return null));
    return window.ctx;
}

/// Turn the loop until the popup shows `path`: its realm.
fn popupAt(browser: *Browser, comptime path: []const u8) !runtime.Context {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(path)) {
        if (popupOf(browser)) |bc| if (realmOf(bc)) |realm| {
            const there = try evaluateIn(realm, "document.readyState === 'complete' && location.pathname === '" ++ path ++ "'");
            defer testing.allocator.free(there);
            if (std.mem.eql(u8, there, "true")) return realm;
        };
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

test "evt657 r5: a page the back/forward cache keeps runs what it queued as it was left, once, before it is kept" {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buf: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&proxy_buf);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><p>host", .{ .base_url = page_url });
    const opened = try browser.evaluateScript("window.open('http://evt657-r5.test/kept.html', '_blank', 'noopener')");
    opened.release();

    const kept = try popupAt(browser, "/kept.html");
    testing.allocator.free(try evaluateIn(kept, "location.href = '/next.html'"));
    const next = try popupAt(browser, "/next.html");
    try loop_settle.settle(browser);
    const left = try evaluateIn(kept, "log.join('; ')");
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("pageshow false; pagehide true; microtask; nested", left);

    testing.allocator.free(try evaluateIn(next, "history.back()"));
    const again = try popupAt(browser, "/kept.html");
    try testing.expectEqual(kept, again);
    try loop_settle.settle(browser);
    const shown = try evaluateIn(again, "log.join('; ')");
    defer testing.allocator.free(shown);
    try testing.expectEqualStrings("pageshow false; pagehide true; microtask; nested; pageshow true", shown);
}

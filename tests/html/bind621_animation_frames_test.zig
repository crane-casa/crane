//! Lane bind621 (GitHub #925): a cancelled animation frame callback leaves its document's map at once.
//!
//! `cancelAnimationFrame(id); id = requestAnimationFrame(f)` is what a page writes to move its work to the next frame. The callback was marked
//! and stayed in the list until that frame, with the function it holds, and every cancel looked through the list from its start: 16,000 of
//! them cost 748 million instructions, where Chrome 160 takes 5,700 for each whatever came before.
//!
//! - the function of a cancelled callback can go before any frame;
//! - the map has what waits, and a cancel costs the same however many do;
//! - what a page sees of the order, of a callback that cancels another of its frame, and of the handles is HTML's (8.12), in a frame's
//!   document of its own and in a page that the back/forward cache keeps;
//! - the handle is WebIDL's `unsigned long`: a string of a number names a callback too.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
const instruction_count = @import("instruction_count");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");
const browser_mod = @import("browser");
const Fixture = @import("bind621_page.zig").Fixture;

const Frames = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(std.meta.Child(@FieldType(browser_mod.Browser, "event_loop"))), "frame_clocks").Slice));

/// How many animation frame callbacks the page's tab has waiting.
fn waiting(fixture: *Fixture) !usize {
    const loop = fixture.browser.event_loop orelse return error.NoEventLoop;
    var count: usize = 0;
    // hasdecl: the frame clock (src/browser/rendering.zig Frames) says itself how many wait once each document has a map of its own
    for (loop.frame_clocks.items) |frames| count += if (comptime @hasDecl(Frames, "waitingCallbacks")) frames.waitingCallbacks() else frames.pending.items.len;
    return count;
}

test "a cancelled animation frame callback lets its function go before any frame" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.waits = new WeakRef(() => 1); globalThis.goes = new WeakRef(() => 2); globalThis.id = requestAnimationFrame(goes.deref()); requestAnimationFrame(waits.deref()); 'ok'");
    try fixture.collect();
    try fixture.expectOk("waits.deref() && goes.deref() ? 'ok' : 'one that waits went'");
    try fixture.expectOk("cancelAnimationFrame(id); 'ok'");
    try fixture.collect();
    try fixture.expectOk("!waits.deref() ? 'the one that waits went' : goes.deref() ? 'the cancelled one is held' : 'ok'");
}

test "a page that moves its work to the next frame, over and over, has one callback waiting" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.ran = 0; let id = 0; for (let i = 0; i < 2000; i++) { cancelAnimationFrame(id); id = requestAnimationFrame(() => { ran++; }); } id === 2000 ? 'ok' : 'handle ' + id");
    try testing.expectEqual(1, try waiting(&fixture));
    try loop_settle.settle(fixture.browser);
    try testing.expectEqual(0, try waiting(&fixture));
    try fixture.expectOk("ran === 1 ? 'ok' : 'ran ' + ran");
}

/// What one of `count` cancels costs, each of a callback that waits with those behind it.
fn costOfCancel(fixture: *Fixture, comptime count: comptime_int, comptime order: []const u8) !u64 {
    try fixture.expectOk(std.fmt.comptimePrint("globalThis.ids = Array.from({{ length: {d} }}, () => requestAnimationFrame(f)){s}; 'ok'", .{ count, order }));
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    const before = counter.read();
    try fixture.expectOk("for (const id of ids) cancelAnimationFrame(id); 'ok'");
    return (counter.read() - before) / count;
}

test "a cancel costs the same however many callbacks wait, in whatever order they go" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The first cancels compile, and learn what they are asked.
    try fixture.expectOk("globalThis.f = () => {}; for (let i = 0; i < 2000; i++) cancelAnimationFrame(requestAnimationFrame(f)); 'ok'");
    inline for (.{ "", ".reverse()", ".sort((a, b) => a * 7919 % 4096 - b * 7919 % 4096)" }) |order| {
        const few = try costOfCancel(&fixture, 256, order);
        const many = try costOfCancel(&fixture, 16_384, order);
        errdefer std.debug.print("in the order \"{s}\": {d} instructions a cancel with 256 waiting, {d} with 16,384\n", .{ order, few, many });
        try testing.expect(many < 2 * few);
        try testing.expectEqual(0, try waiting(&fixture));
    }
}

test "the callbacks of a frame run in the order they were asked for, and one that another cancels does not" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.log = []; const say = (what) => () => { log.push(what); };
        \\const a = requestAnimationFrame(() => {
        \\  log.push('a'); cancelAnimationFrame(a); cancelAnimationFrame(c);
        \\  // For the next frame, but for the one that is cancelled again.
        \\  requestAnimationFrame(say('next')); cancelAnimationFrame(requestAnimationFrame(say('never')));
        \\});
        \\const b = requestAnimationFrame(say('b')), c = requestAnimationFrame(say('c')), d = requestAnimationFrame(say('d'));
        \\const e = requestAnimationFrame(() => { log.push('e'); cancelAnimationFrame(b); }), f = requestAnimationFrame(say('f'));
        \\for (const none of [d, d, 0, -1, 99, NaN, undefined, null, {}, 'x']) cancelAnimationFrame(none);
        \\[a, b, c, d, e, f].join() === '1,2,3,4,5,6' ? 'ok' : [a, b, c, d, e, f].join()
    );
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("log.join() === 'a,b,e,f,next' ? 'ok' : log.join()");
    // As many as fill the map many times over, two of three of them cancelled before the frame and one more in it.
    try fixture.expectOk(
        \\globalThis.ran = []; const ids = Array.from({ length: 5000 }, (_, i) => requestAnimationFrame(() => { ran.push(i); if (i % 6 === 0) cancelAnimationFrame(ids[i + 3]); }));
        \\ids.forEach((id, i) => { if (i % 3 !== 0) cancelAnimationFrame(id); }); 'ok'
    );
    try testing.expectEqual(1667, try waiting(&fixture));
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("const want = Array.from({ length: 834 }, (_, i) => 6 * i); ran.join() === want.join() ? 'ok' : ran.length + ' ran: ' + ran.slice(0, 9)");
}

test "the handle of cancelAnimationFrame is an unsigned long" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.log = []; const ask = (what) => requestAnimationFrame(() => { log.push(what); });
        \\cancelAnimationFrame(String(ask('a string'))); cancelAnimationFrame({ valueOf: () => id }, globalThis.id = ask('an object'));
        \\cancelAnimationFrame(ask('modulo 2 to the 32nd') + 2 ** 32); cancelAnimationFrame(ask('a part') + 0.75); cancelAnimationFrame(ask('kept') + 0.5 - 1); 'ok'
    );
    try fixture.expectOk("throwsIn(TypeError, () => cancelAnimationFrame()) || throwsIn(TypeError, () => cancelAnimationFrame(Symbol())) || throwsIn(TypeError, () => cancelAnimationFrame(1n)) || throwsIn(RangeError, () => cancelAnimationFrame({ valueOf() { throw new RangeError(); } })) || 'ok'");
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("log.join() === 'kept' ? 'ok' : log.join()");
}

test "a frame's document has a map and handles of its own, which end with it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.log = []; const say = (what) => () => { log.push(what); };
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe')); globalThis.w = frame.contentWindow; globalThis.ask = w.requestAnimationFrame;
        \\globalThis.other = document.body.appendChild(document.createElement('iframe'));
        \\const of_page = requestAnimationFrame(() => { log.push('page'); w.requestAnimationFrame(say('asked in the frame')); other.contentWindow.requestAnimationFrame(say('gone')); });
        \\const of_frame = w.requestAnimationFrame(() => { log.push('frame'); other.remove(); requestAnimationFrame(say('page, next')); });
        \\const second = w.requestAnimationFrame(say('cancelled')); w.cancelAnimationFrame(second);
        \\// The page has no callback 2, and the frame's 1 is not the page's.
        \\cancelAnimationFrame(2); other.contentWindow.cancelAnimationFrame(1);
        \\[of_page, of_frame, second].join() === '1,1,2' ? 'ok' : [of_page, of_frame, second].join()
    );
    try loop_settle.settle(fixture.browser);
    try fixture.expectOk("log.join() === 'page,frame,asked in the frame,page, next' ? 'ok' : log.join()");
    // A Window that nothing shows any more counts on, and runs nothing.
    try fixture.expectOk("log = []; w.requestAnimationFrame(() => { log.push('never'); }); frame.remove(); const next = [ask.call(w, () => {}), ask.call(w, () => {})]; w.cancelAnimationFrame(next[0]); next[1] === next[0] + 1 ? 'ok' : next.join()");
    try loop_settle.settle(fixture.browser);
    try testing.expectEqual(0, try waiting(&fixture));
    try fixture.expectOk("log.length === 0 ? 'ok' : log.join()");
}

const routes = [_]http.Route{
    .{ .path = "/a.html", .content_type = "text/html", .body =
    \\<!doctype html><title>a</title><script>
    \\var log = [], ids = [];
    \\requestAnimationFrame(() => { log.push('shown'); });
    \\addEventListener('pagehide', () => {
    \\  ids = [1, 2, 3].map((n) => requestAnimationFrame(() => { log.push('kept ' + n); }));
    \\});
    \\addEventListener('pageshow', (e) => { if (e.persisted) { cancelAnimationFrame(ids[1]); log.push('persisted'); requestAnimationFrame(() => { log.push('after'); }); } });
    \\</script>
    },
    .{ .path = "/b.html", .content_type = "text/html", .body = "<!doctype html><title>b</title><script>for (let i = 0; i < 100; i++) cancelAnimationFrame(requestAnimationFrame(() => {})); requestAnimationFrame(() => { globalThis.ran = true; });</script>" },
};

/// Turn the loop until the tab `context` shows the page `path`, loaded, and has nothing left to do.
fn show(browser: *browser_mod.Browser, context: *html.BrowsingContext, comptime path: []const u8) !runtime.Context {
    for (0..500) |_| {
        if (context.getActiveWindow()) |window| {
            const realm = @as(*runtime.Instance, @ptrCast(@alignCast(window))).ctx;
            const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = "document.readyState + location.pathname" }, "", null, testing.allocator, .{ .report = @import("bind621_page.zig").ignoreReport });
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "complete" ++ path)) {
                try loop_settle.settle(browser);
                return realm;
            }
        }
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

test "the callbacks of a page that the back/forward cache keeps wait for it, and can be cancelled when it is shown again" {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const id = try browser.createTab(.{});
    const context = for (browser.tabs.items) |tab| {
        const one = tab.browsing_context orelse continue;
        if (one.id == id) break one;
    } else return error.NoTab;
    try browser.navigateTraversable(id, "http://bind621.test/a.html");
    const realm = try show(browser, context, "/a.html");
    try browser.navigateTraversable(id, "http://bind621.test/b.html");
    try Fixture.expectOkIn(try show(browser, context, "/b.html"), "ran ? 'ok' : 'no frame'");
    try Fixture.expectOkIn(realm, "log.join() === 'shown' && ids.join() === '2,3,4' ? 'ok' : log.join() + ' ' + ids.join()");
    try testing.expect(try browser.traverseHistoryByDelta(id, -1));
    try testing.expectEqual(realm, try show(browser, context, "/a.html"));
    try Fixture.expectOkIn(realm, "log.join() === 'shown,persisted,kept 1,kept 3,after' ? 'ok' : log.join()");
}

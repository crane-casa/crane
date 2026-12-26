//! A media query list with a `change` listener is kept while its global lives, whether or not the page holds it (GitHub #1368): `matchMedia(q).
//! addEventListener('change', f)`, which is how most pages write it, heard nothing after the first garbage collection.
//!
//! CSSOM View 4.2 reports a change to "each MediaQueryList object target that has doc as its document", and what a collection does is not to be seen by a page.
//! Blink keeps a list by MediaQueryList::HasPendingActivity, WebKit by MediaQueryList::virtualHasPendingActivity and Gecko by
//! MediaQueryList::EventListenerAdded; each lets go of it with the last listener, and with its document or global.
//!
//! The rules of the keep are those of a PermissionStatus (ls1_permission_status_keep_test.zig): it is taken once and let go once, and never by the list's own
//! teardown. An unmatched release logs an error, which fails a unit test.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

fn openPage() !*browser_mod.Browser {
    // No back/forward cache: a page that is left is destroyed.
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .back_forward_cache_size = 0, .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://127.0.0.1:65533/kept" });
    _ = try browser.runEventLoopBlocking(20);
    return browser;
}

/// The live lists of `browser`, read from its slab.
fn liveLists(browser: *browser_mod.Browser) usize {
    var count: usize = 0;
    var live_slots = browser.scope.slab.iterateLive();
    while (live_slots.next()) |instance| {
        if (std.mem.eql(u8, instance.vtable.name, "MediaQueryList")) count += 1;
    }
    return count;
}

/// Collect, and let the tasks that a collection queues run, a few times over.
fn collect(browser: *browser_mod.Browser) !void {
    for (0..4) |_| {
        const page = browser.current_context orelse return error.NoPage;
        try page.runScript("TestUtils.gc(); TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn run(browser: *browser_mod.Browser, script: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(script);
}

fn expectAnswer(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (true) {
        _ = try browser.runEventLoopBlocking(20);
        const answer = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, expected)) return;
        if (!waiting.on(source)) return testing.expectEqualStrings(expected, answer);
    }
}

fn eachWayHears() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser,
        \\globalThis.heard = [];
        \\const frame = document.createElement('iframe'); frame.style.cssText = 'width: 300px; height: 100px; border: 0'; document.body.append(frame);
        \\globalThis.frame = frame; const q = '(min-width: 250px)', w = frame.contentWindow;
        \\w.matchMedia(q).addEventListener('change', (e) => heard.push('listener ' + e.matches));
        \\w.matchMedia(q).onchange = (e) => heard.push('handler ' + e.matches);
        \\w.matchMedia(q).addListener((e) => heard.push('addListener ' + e.matches));
        \\w.matchMedia(q).addEventListener('change', { handleEvent(e) { heard.push('once ' + e.matches); } }, { once: true });
        \\for (let i = 0; i < 20; i++) w.matchMedia(q);
    );
    try collect(browser);
    try testing.expectEqual(@as(usize, 4), liveLists(browser));
    try run(browser, "frame.style.width = '200px';");
    try expectAnswer(browser, "heard.join(', ')", "listener false, handler false, addListener false, once false");
    // The one whose only listener was for once goes now.
    try collect(browser);
    try testing.expectEqual(@as(usize, 3), liveLists(browser));
    try run(browser, "heard.length = 0; frame.style.width = '400px';");
    try expectAnswer(browser, "heard.join(', ')", "listener true, handler true, addListener true");
}

test "a list that nobody holds tells its listener, however that was given, with collections in between; one without a listener is collected" {
    try helpers.onFreshThread(eachWayHears);
}

fn lastListenerGoes() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser,
        \\{ const q = '(min-width: 1px)', f = () => {};
        \\  const a = matchMedia(q); a.addEventListener('change', f); a.addEventListener('change', f, true); a.removeEventListener('change', f); a.removeEventListener('change', f, true); a.removeEventListener('change', f);
        \\  const b = matchMedia(q); b.onchange = f; b.onchange = null;
        \\  const c = matchMedia(q); c.addListener(f); c.removeListener(f);
        \\  const d = matchMedia(q), stop = new AbortController(); d.addEventListener('change', f, { signal: stop.signal }); stop.abort();
        \\  const e = matchMedia(q); e.addEventListener('other', f);
        \\}
    );
    try collect(browser);
    try testing.expectEqual(@as(usize, 0), liveLists(browser));
}

test "a list is collected once its last change listener is gone, whichever way that went" {
    try helpers.onFreshThread(lastListenerGoes);
}

fn removedFrame() !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser,
        \\{ const frame = document.createElement('iframe'); document.body.append(frame); globalThis.frame = frame;
        \\  for (let i = 0; i < 3; i++) frame.contentWindow.matchMedia('(min-width: 1px)').addEventListener('change', () => {}); }
    );
    try collect(browser);
    try testing.expectEqual(@as(usize, 3), liveLists(browser));
    try run(browser, "frame.remove(); globalThis.frame = null;");
    _ = try browser.runEventLoopBlocking(20);
    try collect(browser);
    try testing.expectEqual(@as(usize, 0), liveLists(browser));
}

test "the lists of a frame that is removed go with it" {
    try helpers.onFreshThread(removedFrame);
}

fn leftPage(in_place: bool) !void {
    const browser = try openPage();
    defer browser.deinit();
    try run(browser, "globalThis.lists = [1, 2, 3].map(() => { const list = matchMedia('(min-width: 1px)'); list.addEventListener('change', () => {}); return list; });");
    try testing.expectEqual(@as(usize, 3), liveLists(browser));
    if (in_place) {
        try browser.navigateInPlace("about:blank");
        _ = try browser.runEventLoopBlocking(50);
    } else {
        try browser.navigate("about:blank", .window);
        const next = browser.current_context orelse return error.NoPage;
        try next.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        _ = try browser.runEventLoopBlocking(20);
    }
    try collect(browser);
    try testing.expectEqual(@as(usize, 0), liveLists(browser));
}

fn replacedPage() !void {
    try leftPage(false);
}

fn navigatedPage() !void {
    try leftPage(true);
}

test "the lists of a page that the Browser replaces go with it" {
    try helpers.onFreshThread(replacedPage);
}

test "the lists of a page that is left by a navigation go with it" {
    try helpers.onFreshThread(navigatedPage);
}

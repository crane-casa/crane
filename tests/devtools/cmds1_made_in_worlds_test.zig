//! What the browser itself makes for script around its objects - an array, a stream's `{ value, done }`, the size function of a queuing
//! strategy, the Window of `window[0]` - in a client's isolated world (Page.createIsolatedWorld; GitHub #1647). It was null there, or an error:
//! such a value was made in the page's world, and one that crosses to another is a wrapper of a platform object or a structured clone.
//! Playwright unregisters a site's service workers from a world of its own before it writes the storage of a context: setStorageState()
//! failed on every site that had one.
//!
//! Chrome 160, Firefox 162 and WebKit 27.2 answer alike in both worlds (wpt-results/lanes/cmds1/evidence/names/isolated-world-all.txt).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><p id=p>text</p><iframe id=frame srcdoc='<p id=inner>x'></iframe>", "" },
    .{ "/service.js", "", "" },
};

/// `expression` says `answer` in the page and in the client's world `world`.
fn inBoth(page: Tab, world: i64, answer: []const u8, expression: []const u8) !void {
    for ([_]?i64{ null, world }) |context| {
        errdefer std.debug.print("{s}: {s}\n", .{ if (context == null) "in the page" else "in the client's world", expression });
        try testing.expectEqualStrings(answer, try page.saysIn(context, expression));
    }
}

fn loaded(fx: *events.Fixture) !struct { Tab, i64 } {
    const page: Tab = .first(fx);
    try page.go("/page");
    return .{ page, cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = page.target, .worldName = "client" }), "executionContextId").?.integer };
}

test "the arrays that a page's service workers and caches answer with are a client's world's own, with that world's objects" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page, const world = try loaded(&fx);
    try page.expect("true", "navigator.serviceWorker.register('/service.js').then(() => navigator.serviceWorker.ready).then(it => it instanceof ServiceWorkerRegistration)");
    try page.expect("undefined", "caches.open('c').then(it => it.put('/kept', new Response('kept')))");
    try inBoth(page, world, "true true 1 true /", "navigator.serviceWorker.getRegistrations().then(l => [l instanceof Array, Object.isFrozen(l), l.length, l[0] instanceof ServiceWorkerRegistration, new URL(l[0].scope).pathname].join(' '))");
    try inBoth(page, world, "true 1 true /kept", "caches.open('c').then(it => it.keys()).then(l => [l instanceof Array, l.length, l[0] instanceof Request, new URL(l[0].url).pathname].join(' '))");
    try inBoth(page, world, "true 1 true kept", "caches.open('c').then(it => it.matchAll()).then(async l => [l instanceof Array, l.length, l[0] instanceof Response, await l[0].text()].join(' '))");
    // What Playwright does before it writes the storage of a site.
    try testing.expectEqualStrings("true", try page.saysIn(world, "navigator.serviceWorker.getRegistrations().then(l => Promise.all(l.map(it => it.unregister())))"));
    try inBoth(page, world, "0", "navigator.serviceWorker.getRegistrations().then(l => l.length)");
}

test "a stream's branches and what is read of it are a client's world's own, and a chunk is what that world has put in" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page, const world = try loaded(&fx);
    try inBoth(page, world, "true 2 true true", "(() => { const l = new ReadableStream().tee(); return [l instanceof Array, l.length, l[0] instanceof ReadableStream, l[1] instanceof ReadableStream].join(' ') })()");
    try inBoth(page, world, "a a", "Promise.all(new ReadableStream({ start(c) { c.enqueue('a') } }).tee().map(it => it.getReader().read())).then(l => l.map(r => r.value).join(' '))");
    for ([_][]const u8{ "() => 5", "document.body", "{ a: [document.body] }", "{ a: 1 }", "[1, 2]" }) |chunk| {
        const expression = try page.format("(async () => {{ const chunk = {s}, r = await new ReadableStream({{ start(c) {{ c.enqueue(chunk) }} }}).getReader().read(); return [Object.getPrototypeOf(r) === Object.prototype, Object.keys(r), r.value === chunk, r.done].join(' ') }})()", .{chunk});
        try inBoth(page, world, "true done,value true false", expression);
    }
    try inBoth(page, world, "true done,value true", "(async () => { const r = await new ReadableStream({ start(c) { c.close() } }).getReader().read(); return [Object.getPrototypeOf(r) === Object.prototype, Object.keys(r), r.value === undefined && r.done].join(' ') })()");
    // One that waits for its chunk.
    try inBoth(page, world, "true false", "(async () => { let into; const s = new ReadableStream({ start(c) { into = c } }), chunk = () => 5, r = s.getReader().read(); await 0; into.enqueue(chunk); const { value, done } = await r; return [value === chunk, done].join(' ') })()");
}

test "the size of a queuing strategy is a client's world's own function, the same at each read" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page, const world = try loaded(&fx);
    for ([_][2][]const u8{ .{ "CountQueuingStrategy", "1" }, .{ "ByteLengthQueuingStrategy", "7" } }) |strategy| {
        const expression = try page.format("(() => {{ const one = new {s}({{ highWaterMark: 1 }}), two = new {s}({{ highWaterMark: 2 }}); return [one.size instanceof Function, one.size === two.size, one.size(new Uint8Array(7)), new ReadableStream({{}}, one) instanceof ReadableStream].join(' ') }})()", .{ strategy[0], strategy[0] });
        try inBoth(page, world, try page.format("true true {s} true", .{strategy[1]}), expression);
    }
}

test "window[0] is the frame's Window in a client's world" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page, const world = try loaded(&fx);
    try inBoth(page, world, "true true true inner true undefined", "[window[0] === frames[0], window[0] === document.getElementById('frame').contentWindow, window[0].parent === window, window[0].document.querySelector('p').id, Object.getOwnPropertyDescriptor(window, '0').configurable, String(window[1])].join(' ')");
}

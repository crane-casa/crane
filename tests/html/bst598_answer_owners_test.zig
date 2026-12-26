//! A block goes back to the allocator that it is from (GitHub #1811, #1821). What a service worker answers is made with its Profile's allocator, and used by a
//! page's Browser, which has its own. They are two heaps (runtime/heap), and each ends the process when it is given a block that is not its own.
//!
//! Guarded: a page that keeps, copies, reads, streams, lets go of, loads and shows what a service worker answers - its own, of another origin, moved on, without
//! a body, from a cache - in a Browser that is of a Profile. A wrong owner is a panic here ("a free of a block another Browser's heap issued"), with the place.
const std = @import("std");
const browser_mod = @import("browser");
const give_up = @import("give_up");
const hc1 = @import("hc1_http_server.zig");

const testing = std.testing;

const page =
    \\<!doctype html><body><script>
    \\const said = [], bytes = async (answer) => (await answer.arrayBuffer()).byteLength;
    \\const loaded = (name, fields) => new Promise((done) => { const e = Object.assign(document.createElement(name), fields); e.onload = () => done('load'); e.onerror = () => done('error'); document.body.append(e); });
    \\const ways = {
    \\  keep: async (cache, answer) => { await cache.put('/kept', answer); return (await cache.match('/kept')).type; },
    \\  'keep a copy': async (cache, answer) => { await cache.put('/kept', answer.clone()); return (await cache.match('/kept')).type; },
    \\  'keep both': async (cache, answer) => { await Promise.all([cache.put('/kept', answer.clone()), cache.put('/kept?', answer)]); return (await cache.keys()).length; },
    \\  read: async (cache, answer) => bytes(answer),
    \\  'read both': async (cache, answer) => { const copy = answer.clone(); return await bytes(copy) + '+' + await bytes(answer); },
    \\  'read a copy\'s stream': async (cache, answer) => { let n = 0; for await (const chunk of answer.clone().body ?? []) n += chunk.length; return n; },
    \\  'let a copy go': async (cache, answer) => { await answer.clone().body?.cancel(); return bytes(answer); },
    \\  'read a copy\'s copy': async (cache, answer) => (await answer.clone().clone().blob()).size,
    \\};
    \\(async () => {
    \\  await navigator.serviceWorker.register('/sw.js');
    \\  if (!navigator.serviceWorker.controller) await new Promise((done) => { navigator.serviceWorker.oncontrollerchange = done; });
    \\  const cache = await caches.open('page');
    \\  for (const address of ['/some', '/moved', '/made', '/none', '/found', 'http://other.test/some']) {
    \\    const options = address[0] === '/' ? {} : { mode: 'no-cors' }, line = [];
    \\    for (const way in ways) line.push(await ways[way](cache, await fetch(address, options)).catch((e) => way + ' ' + e));
    \\    const x = new XMLHttpRequest(); x.open('GET', address); x.send(); await new Promise((done) => { x.onloadend = done; }); line.push('XHR ' + x.status + ' ' + x.responseText.length);
    \\    if (address[0] === '/') { const y = new XMLHttpRequest(); y.open('GET', address, false); y.send(); line.push(y.status + ' ' + y.responseText.length); }
    \\    line.push(await cache.add(address).then(() => 'added', (e) => e.name));
    \\    line.push(await loaded('script', { src: address }), await loaded('link', { rel: 'stylesheet', href: address }));
    \\    if (address[0] === '/' && address !== '/none') line.push(await loaded('iframe', { src: address }));
    \\    for (const key of await cache.keys()) await cache.delete(key);
    \\    said.push(address + ': ' + line.join(', '));
    \\  }
    \\  said.push('moved by the network: ' + await loaded('iframe', { src: '/far' }) + ' ' + document.body.lastChild.contentWindow.location.pathname);
    \\  globalThis.told = said.join('\n');
    \\})().catch((e) => { globalThis.told = said.join('\n') + '\nthrew ' + e; });
    \\</script></body>
;

const worker =
    \\oninstall = () => skipWaiting(); onactivate = (event) => event.waitUntil(clients.claim());
    \\onfetch = (event) => {
    \\  const path = new URL(event.request.url).pathname;
    \\  if (path === '/moved') event.respondWith(Response.redirect('/some'));
    \\  else if (path === '/made') event.respondWith(new Response('/* made */', { headers: { 'Content-Type': 'text/css' } }));
    \\  else if (path === '/found') event.respondWith((async () => { const cache = await caches.open('worker'); await cache.add('/some'); return cache.match('/some'); })());
    \\  else event.respondWith(fetch(event.request));
    \\};
;

const routes = [_]hc1.Route{
    .{ .path = "/page.html", .body = page, .content_type = "text/html" },
    .{ .path = "/sw.js", .body = worker, .content_type = "text/javascript" },
    .{ .path = "/some", .body = "/* some */" },
    .{ .path = "/none", .status = "204 No Content" },
    .{ .path = "/far", .status = "302 Found", .headers = "Location: /some\r\n" },
};

test "bst598 answer owners: every block of a service worker's answer goes back to the allocator that it is from" {
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const profile = try browser_mod.Profile.create(testing.allocator, .{});
    defer profile.release();
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .profile = profile, .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    // The two are two.
    try testing.expect(profile.scope.heap != null and browser.scope.heap != null and profile.scope.heap != browser.scope.heap);
    try browser.navigate("http://localhost/page.html", .window);
    const waiting = give_up.Deadline.default();
    while (true) {
        const told = if (browser.current_context) |context| try context.evaluateScriptToString("globalThis.told || ''", testing.allocator) else try testing.allocator.dupe(u8, "");
        defer testing.allocator.free(told);
        // Keep it, a copy of it, both; read it, both, a copy's stream, it with a copy let go, a copy's copy; ask by XMLHttpRequest, and once more in the call; add
        // it to a cache; load it as a script and as a sheet, and show it in a frame.
        if (told.len != 0 or waiting.expired()) return testing.expectEqualStrings(
            \\/some: basic, basic, 2, 10, 10+10, 10, 10, 10, XHR 200 10, 200 10, added, load, error, load
            \\/moved: basic, basic, 2, 10, 10+10, 10, 10, 10, XHR 200 10, 200 10, added, load, error, load
            \\/made: basic, basic, 2, 10, 10+10, 10, 10, 10, XHR 200 10, 200 10, added, load, load, load
            \\/none: basic, basic, 2, 0, 0+0, 0, 0, 0, XHR 204 0, 204 0, added, load, error
            \\/found: basic, basic, 2, 10, 10+10, 10, 10, 10, XHR 200 10, 200 10, added, load, error, load
            \\http://other.test/some: opaque, opaque, 2, 0, 0+0, 0, 0, 0, XHR 0 0, TypeError, load, error
            \\moved by the network: load /some
        , told);
        _ = try browser.runEventLoopBlocking(20);
    }
}

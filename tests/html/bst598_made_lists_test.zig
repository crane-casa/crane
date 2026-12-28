//! A list of new objects that the browser makes for a page has each of them whole, wherever a collection comes as it is made (GitHub #1663): nothing of the
//! page's names one before the list has it, and the next one's making may collect. So it is with the one that an event is about to have.
//!
//! The page asks for each list again and again, with a collection at the first place where the adapter asks V8 for memory, at the second, and so on
//! (TestUtils.collectAt), until the list is there before the place has come.
const std = @import("std");
const give_up = @import("give_up");
const hc1 = @import("hc1_http_server.zig");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://lists.test/page.html";

const script =
    \\const lists = {
    \\  'Cache.keys()': async (cache) => (await cache.keys()).map((r) => `${r instanceof Request} ${r.method} ${new URL(r.url).pathname} ${r.headers.get('a')} ${r.signal.aborted}`),
    \\  'Cache.matchAll()': async (cache) => (await cache.matchAll()).map((r) => `${r instanceof Response} ${r.status} ${r.headers.get('b')} ${r.bodyUsed}`),
    \\  'CacheStorage.keys()': async () => await caches.keys(),
    \\};
    \\const run = async () => {
    \\  const cache = await caches.open('a'), wrong = []; await caches.open('b');
    \\  for (const n of [1, 2, 3, 4]) await cache.put(new Request('/' + n, { headers: { a: n } }), new Response('body', { headers: { b: n } }));
    \\  for (const [name, ask] of Object.entries(lists)) {
    \\    const right = (await ask(cache)).join();
    \\    for (let place = 1, left = 0; left === 0; place++) {
    \\      const asked = ask(cache); TestUtils.collectAt(place, false); const got = (await asked).join(); left = TestUtils.collectAt(0, false);
    \\      if (got !== right) { wrong.push(`${name}, a collection at ${place}: ${got}`); break; }
    \\    }
    \\    wrong.push(`${name}: ${right}`);
    \\  }
    \\  return wrong.join('\n');
    \\};
    \\globalThis.told = ''; run().then((t) => { told = t; }, (e) => { told = 'threw ' + e; });
;

test "bst598 made lists: what keys() and matchAll() give is whole, wherever a collection comes" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(script);
    const waiting: give_up.Deadline = .default();
    while (true) {
        const told = try page.evaluateScriptToString("told", testing.allocator);
        defer testing.allocator.free(told);
        if (told.len > 0 or !waiting.on("the lists")) return testing.expectEqualStrings(
            \\Cache.keys(): true GET /1 1 false,true GET /2 2 false,true GET /3 3 false,true GET /4 4 false
            \\Cache.matchAll(): true 200 1 false,true 200 2 false,true 200 3 false,true 200 4 false
            \\CacheStorage.keys(): a,b
        , told);
        _ = try browser.runEventLoopBlocking(20);
    }
}

/// It says what clients.matchAll() gives and who sent each message, with a collection at each place of the one and of the other.
const worker =
    \\const path = (client) => `${client instanceof WindowClient} ${new URL(client.url).pathname} ${client.frameType}`, wrong = [];
    \\const ask = async () => (await clients.matchAll({ includeUncontrolled: true })).map(path).sort().join();
    \\const list = async () => {
    \\  const right = await ask();
    \\  for (let place = 1, left = 0; left === 0; place++) {
    \\    const asked = ask(); TestUtils.collectAt(place, false); const got = await asked; left = TestUtils.collectAt(0, false);
    \\    if (got !== right) return `a collection at ${place}: ${got}`;
    \\  }
    \\  return right;
    \\};
    \\let place = 0;
    \\oninstall = () => skipWaiting(); onactivate = (event) => event.waitUntil(clients.claim());
    \\onmessage = (event) => {
    \\  const left = TestUtils.collectAt(0, false);
    \\  if (event.data.of === 'list') return event.waitUntil(list().then((answer) => event.source.postMessage(answer)));
    \\  event.source.postMessage({ from: path(event.source), data: event.data.of.join(), over: left > 0 }); TestUtils.collectAt(++place, false);
    \\};
;

const clients_page =
    \\<!doctype html><title>clients</title><iframe src="/one.html"></iframe><iframe src="/two.html"></iframe><script>
    \\onload = async () => {
    \\  navigator.serviceWorker.register('/worker.js'); const heard = new Promise((done) => { navigator.serviceWorker.oncontrollerchange = done; }); await heard;
    \\  const say = (of) => new Promise((done) => { navigator.serviceWorker.onmessage = (event) => done(event.data); navigator.serviceWorker.controller.postMessage({ of }); });
    \\  const said = [await say('list')];
    \\  for (;;) { const answer = await say(['a', 'b', 'c']), line = `${answer.from} ${answer.data}`; if (said.at(-1) !== line) said.push(line); if (answer.over || said.length > 2) break; }
    \\  globalThis.told = said.join('\n');
    \\};
    \\</script>
;

const routes = [_]hc1.Route{
    .{ .path = "/page.html", .body = clients_page, .content_type = "text/html" },
    .{ .path = "/one.html", .body = "<!doctype html><title>one</title>", .content_type = "text/html" },
    .{ .path = "/two.html", .body = "<!doctype html><title>two</title>", .content_type = "text/html" },
    .{ .path = "/worker.js", .body = worker, .content_type = "text/javascript" },
};

test "bst598 made lists: a service worker's clients and the source of its messages are whole, wherever a collection comes" {
    const server = try hc1.Server.start(testing.allocator, &routes);
    defer server.stop();
    var buffer: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&buffer);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate("http://localhost/page.html", .window);
    const waiting: give_up.Deadline = .default();
    while (true) {
        const told = if (browser.current_context) |context| try context.evaluateScriptToString("globalThis.told || ''", testing.allocator) else try testing.allocator.dupe(u8, "");
        defer testing.allocator.free(told);
        if (told.len > 0 or !waiting.on("the clients")) return testing.expectEqualStrings(
            \\true /one.html nested,true /page.html top-level,true /two.html nested
            \\true /page.html top-level a,b,c
        , told);
        _ = try browser.runEventLoopBlocking(20);
    }
}

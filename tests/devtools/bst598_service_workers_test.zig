//! The service workers of a site whose pages have a process each (GitHub #691): one registration for all of them, whose worker runs in a process of its own; who of
//! the three ends, ends alone.
//!
//! The pages' and the workers' processes are the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const ends = @import("bst598_page_ends.zig");
const events = @import("page_events.zig");
const Page = ends.Page;

const script = "Content-Type: text/javascript\r\n";

/// It says what it knows of itself as it is installed, in a cache that every page of the site reads.
const worker =
    \\importScripts('/more.js');
    \\const first = registration.scope + ' ' + serviceWorker.state;
    \\oninstall = (e) => e.waitUntil(caches.open('said').then((cache) => cache.put('/said', new Response([first, more, registration.installing.state].join(' ')))).then(() => skipWaiting()));
    \\onactivate = (e) => e.waitUntil(clients.claim());
;
const site = [_]events.Page{
    .{ "/worker.js", worker, script },
    .{ "/more.js", "globalThis.more = 'more';", script },
};

/// The registration, once its worker is activated: what a page waits for.
const activated = "(async (r) => { const w = r.active ?? r.waiting ?? r.installing; while (w.state !== 'activated') await new Promise((done) => w.addEventListener('statechange', done, { once: true })); return r; })";

const known = "navigator.serviceWorker.getRegistration().then((r) => r ? [new URL(r.scope).pathname, r.active?.state, new URL(r.active.scriptURL).pathname].join(' ') : 'none')";

/// The process of the site's workers; null: there is none.
fn home(two: *ends.Two) !?i64 {
    return two.find(.workers);
}

fn untilHomeIsNot(two: *ends.Two, process: i64) !void {
    const waiting: give_up.Deadline = .default();
    while (try home(two) == process) try waiting.check("the end of the workers' process");
}

test "a service worker that one page registers is every page's of the site, and runs in a process of its own" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    const one = &two.mine;
    const other = &two.other;
    try testing.expectEqualStrings("0", try other.evaluate("globalThis.changes = []; navigator.serviceWorker.oncontrollerchange = () => changes.push(new URL(navigator.serviceWorker.controller.scriptURL).pathname); navigator.serviceWorker.getRegistrations().then((all) => String(all.length))"));
    try testing.expectEqualStrings("/ activated /worker.js", try one.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => " ++ known ++ ")"));

    // The other page's process has it from the browser, and was told that it is its client.
    try testing.expectEqualStrings("/ activated /worker.js", try other.evaluate(known));
    try testing.expectEqualStrings("/worker.js", try other.evaluate("new Promise((done) => { const look = () => changes.length ? done(changes.join()) : setTimeout(look, 1); look(); })"));
    try testing.expectEqualStrings("true", try other.evaluate("navigator.serviceWorker.ready.then((r) => String(r.active === navigator.serviceWorker.controller))"));
    // The worker had its registration, its own object and what it imported.
    const said = try two.format("{s}/ parsed more installing", .{two.origin});
    try testing.expectEqualStrings(said, try other.evaluate("caches.match('/said').then((r) => r.text())"));

    const process = (try home(&two)).?;
    try testing.expect(process != try two.processOf(one.target));
    try testing.expect(process != try two.processOf(other.target));

    // It is one registration: what one page does with it the other sees.
    try testing.expectEqualStrings("true", try other.evaluate("navigator.serviceWorker.getRegistration().then((r) => r.unregister()).then(String)"));
    try testing.expectEqualStrings("none", try one.evaluate(known));
}

/// It answers a message by the port that came with it, says what it hears to every page of the site, and tells of its clients.
const speaker =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\let heard = 0;
    \\onmessage = (e) => e.waitUntil((async () => {
    \\  heard++;
    \\  const all = await clients.matchAll({ includeUncontrolled: true });
    \\  const from = await clients.get(e.source.id);
    \\  e.ports[0]?.postMessage([e.data, heard, e.source.type, new URL(e.source.url).pathname, from.id === e.source.id, all.map((c) => new URL(c.url).pathname).sort()].join(' '));
    \\  if (e.data === 'all') for (const client of all) client.postMessage(new Uint8Array([1, 2, 3]).buffer);
    \\})());
;

test "messages go from a page to its service worker and back, with their ports, and the worker knows the pages of every process" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/speaker.js", speaker, script }});
    defer two.stop();
    const one = &two.mine;
    const other = &two.other;
    const say = "globalThis.say = (what) => new Promise((done) => { const channel = new MessageChannel(); channel.port1.onmessage = (e) => done(e.data); navigator.serviceWorker.ready.then((r) => r.active.postMessage(what, [channel.port2])); }); globalThis.got = []; navigator.serviceWorker.onmessage = (e) => got.push(e.data.byteLength + ' ' + (e.source === navigator.serviceWorker.controller)); ";
    _ = try other.evaluate(say ++ "navigator.serviceWorker.getRegistrations().then(() => 'known')");
    _ = try one.evaluate(say ++ "navigator.serviceWorker.register('/speaker.js').then(" ++ activated ++ ").then(() => 'activated')");
    try testing.expectEqualStrings("hello 1 window /plain true /counting,/plain", try one.evaluate("say('hello')"));
    try testing.expectEqualStrings("all 2 window /counting true /counting,/plain", try other.evaluate("say('all')"));
    for ([_]*Page{ one, other }) |page| try testing.expectEqualStrings("3 true", try page.evaluate("new Promise((done) => { const look = () => got.length ? done(got.join()) : setTimeout(look, 1); look(); })"));

    // Its process goes: the next message has a worker in a new one, which has heard nothing yet.
    const process = (try home(&two)).?;
    platform.killPageProcess(process);
    try untilHomeIsNot(&two, process);
    try testing.expectEqualStrings("again 1 window /plain true /counting,/plain", try one.evaluate("say('again')"));
    try testing.expect((try home(&two)).? != process);

    // And a page: it is a client no more.
    const from = one.rec.log.items.len;
    platform.killPageProcess(try two.processOf(one.target));
    _ = try one.untilEnded(from);
    try testing.expectEqualStrings("alone 2 window /counting true /counting", try other.evaluate("say('alone')"));
}

/// Asked for it, it moves the one frame that there is, and says how that went.
const mover =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onmessage = (e) => e.waitUntil((async () => {
    \\  const path = (client) => new URL(client.url).pathname;
    \\  const find = async () => (await clients.matchAll()).find((client) => client.frameType === 'nested');
    \\  const frame = await find();
    \\  const said = [path(frame), frame.visibilityState, path(await frame.navigate('/next')), path(await find()), (await find()).id !== frame.id];
    \\  // The one that has gone, and one that it may not have the focus of.
    \\  for (const refused of [() => frame.navigate('/plain'), async () => (await find()).focus()]) said.push(await refused().then(String, (error) => error.name));
    \\  // What brings no document: a navigation that comes to nothing, and one within the document that is there.
    \\  const next = await find();
    \\  said.push(await next.navigate('view-source://example.com').then(String, (error) => error.name), (await next.navigate('/next#within')).id === next.id);
    \\  e.ports[0].postMessage(said.join(' '));
    \\})());
;

test "a service worker moves a frame of a page in another process, at the word of a page in a third" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/mover.js", mover, script }});
    defer two.stop();
    _ = try two.other.evaluate("navigator.serviceWorker.register('/mover.js').then(" ++ activated ++ ").then(() => 'activated')");
    _ = try two.mine.evaluate("new Promise((done) => { globalThis.frame = document.createElement('iframe'); frame.src = '/plain?framed'; frame.onload = () => done('there'); document.body.append(frame); })");
    try testing.expectEqualStrings("/plain visible /next /next true TypeError InvalidAccessError TypeError true", try two.other.evaluate("new Promise((done) => { const channel = new MessageChannel(); channel.port1.onmessage = (e) => done(e.data); navigator.serviceWorker.ready.then((r) => r.active.postMessage('', [channel.port2])); })"));
    try testing.expectEqualStrings("next", try two.mine.evaluate("frame.contentDocument.title"));
}

/// It answers what its pages fetch: from what it has, from the network, with what the request brought, or with nothing.
const answers =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onfetch = (e) => {
    \\  const path = new URL(e.request.url).pathname;
    \\  if (path === '/made') e.respondWith(new Response('made for ' + new URL(e.request.referrer).pathname, { status: 201, statusText: 'Made', headers: { 'X-By': 'worker' } }));
    \\  if (path === '/echo') e.respondWith(e.request.text().then((text) => new Response(e.request.method + ' ' + text.length + ' ' + text.slice(-3))));
    \\  if (path === '/long') e.respondWith(new Response(new ReadableStream({ start(c) { this.left = 64; }, pull(c) { c.enqueue(new Uint8Array(100000).fill(65)); if (--this.left === 0) c.close(); } })));
    \\  if (path === '/passed') e.respondWith(fetch('/next'));
    \\  if (path === '/none') e.respondWith(Response.error());
    \\  if (path === '/frame') e.respondWith(clients.matchAll().then((all) => new Response('<title>' + e.request.mode + ' ' + all.length + '</title>', { headers: { 'Content-Type': 'text/html' } })));
    \\};
;

test "a service worker answers what the pages of every process fetch" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/answers.js", answers, script }});
    defer two.stop();
    _ = try two.other.evaluate("navigator.serviceWorker.getRegistrations().then(() => 'known')");
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/answers.js').then(" ++ activated ++ ").then(() => 'activated')");
    for ([_]*Page{ &two.other, &two.mine }, [_][]const u8{ "/counting", "/plain" }) |page, path| {
        try testing.expectEqualStrings(try two.format("201 Made worker basic made for {s}", .{path}), try page.evaluate("fetch('/made').then(async (r) => [r.status, r.statusText, r.headers.get('X-By'), r.type, await r.text()].join(' '))"));
        try testing.expectEqualStrings("POST 5 llo", try page.evaluate("fetch('/echo', { method: 'POST', body: 'hello' }).then((r) => r.text())"));
        // Longer than a message, and than what may be under way.
        try testing.expectEqualStrings("PUT 5000003 end", try page.evaluate("fetch('/echo', { method: 'PUT', body: 'x'.repeat(5000000) + 'end' }).then((r) => r.text())"));
        try testing.expectEqualStrings("6400000 true", try page.evaluate("fetch('/long').then((r) => r.text()).then((t) => t.length + ' ' + /^A*$/.test(t))"));
        try testing.expectEqualStrings("next", try page.evaluate("fetch('/passed').then((r) => r.text()).then((t) => new DOMParser().parseFromString(t, 'text/html').title)"));
        // Not answered: the network's.
        try testing.expectEqualStrings("next", try page.evaluate("fetch('/next').then((r) => r.text()).then((t) => new DOMParser().parseFromString(t, 'text/html').title)"));
        try testing.expectEqualStrings("TypeError", try page.evaluate("fetch('/none').then(() => 'answered', (e) => e.name)"));
        try testing.expectEqualStrings("A", try page.evaluate("(async () => { const reader = (await fetch('/long')).body.getReader(); const first = await reader.read(); await reader.cancel(); return String.fromCharCode(first.value[0]); })()"));
    }
    // A frame's navigation: its document is a client from its beginning, and so is the empty one before it, which is the third here.
    try testing.expectEqualStrings("navigate 3 /answers.js", try two.mine.evaluate("new Promise((done) => { const frame = document.createElement('iframe'); frame.src = '/frame'; frame.onload = () => done(frame.contentDocument.title + ' ' + new URL(frame.contentWindow.navigator.serviceWorker.controller.scriptURL).pathname); document.body.append(frame); })"));

    // The worker's process goes with an answer under way: the fetch fails, and the next one is answered.
    const process = (try home(&two)).?;
    try testing.expectEqualStrings("reading", try two.mine.evaluate("fetch('/long').then((r) => { globalThis.reader = r.body.getReader(); return reader.read(); }).then(() => 'reading')"));
    platform.killPageProcess(process);
    try testing.expectEqualStrings("TypeError", try two.mine.evaluate("(async () => { try { while (!(await reader.read()).done); return 'whole'; } catch (e) { return e.name; } })()"));
    try testing.expectEqualStrings("made for /plain", try two.mine.evaluate("fetch('/made').then((r) => r.text())"));
}

/// Its rules answer for it: it has no listener for fetch events.
const routed =
    \\oninstall = (e) => {
    \\  skipWaiting();
    \\  e.waitUntil((async () => {
    \\    const cache = await caches.open('v1');
    \\    await cache.put('/long', new Response('c'.repeat(5000000) + 'end', { status: 203 }));
    \\    await cache.put('/page', new Response('<title>cached</title>', { headers: { 'Content-Type': 'text/html' } }));
    \\    await cache.put('/next', new Response('cached'));
    \\    const said = [];
    \\    for (const rules of [
    \\      [{ condition: { urlPattern: new URLPattern({ pathname: '/NEXT' }, { ignoreCase: true }), requestMethod: 'post' }, source: 'network' }],
    \\      { condition: { or: [{ urlPattern: '/long' }, { not: { not: { urlPattern: { pathname: '/:which(page)' } } } }] }, source: 'cache' },
    \\      { condition: { or: [{ urlPattern: '/long' }, { not: { not: { urlPattern: '/pag:e' } } }, { requestMode: 'cors', urlPattern: '/next' }] }, source: { cacheName: 'v1' } },
    \\      { condition: { urlPattern: '/plain' }, source: 'fetch-event' },
    \\      { condition: {}, source: 'network' },
    \\    ]) said.push(await e.addRoutes(rules).then(String, (error) => error.name));
    \\    await cache.put('/said', new Response(said.join()));
    \\  })());
    \\};
    \\onactivate = (e) => e.waitUntil(clients.claim());
;

test "a service worker's routes answer the pages of every process, from the browser's cache or the network" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/routed.js", routed, script }});
    defer two.stop();
    _ = try two.other.evaluate("navigator.serviceWorker.getRegistrations().then(() => 'known')");
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/routed.js').then(" ++ activated ++ ").then(() => 'activated')");
    // A script's own regular expression, a fetch event that nothing listens for, and no condition at all.
    try testing.expectEqualStrings("undefined,TypeError,undefined,TypeError,TypeError", try two.other.evaluate("caches.match('/said').then((r) => r.text())"));
    const process = (try home(&two)).?;
    platform.killPageProcess(process);
    try untilHomeIsNot(&two, process);
    for ([_]*Page{ &two.other, &two.mine }) |page| {
        try testing.expectEqualStrings("203 5000003 end", try page.evaluate("fetch('/long').then(async (r) => { const text = await r.text(); return [r.status, text.length, text.slice(-3)].join(' '); })"));
        try testing.expectEqualStrings("c", try page.evaluate("(async () => { const reader = (await fetch('/long')).body.getReader(); const first = await reader.read(); await reader.cancel(); return String.fromCharCode(first.value[0]); })()"));
        try testing.expectEqualStrings("cached", try page.evaluate("fetch('/next').then((r) => r.text())"));
        // The network's, with a body that the browser has not read; and what no rule names.
        try testing.expectEqualStrings("next", try page.evaluate("fetch('/next', { method: 'POST', body: 'x'.repeat(5000000) }).then((r) => r.text()).then((t) => new DOMParser().parseFromString(t, 'text/html').title)"));
        try testing.expectEqualStrings("plain", try page.evaluate("fetch('/plain').then((r) => r.text()).then((t) => new DOMParser().parseFromString(t, 'text/html').title)"));
        try testing.expectEqualStrings("cached /routed.js", try page.evaluate("new Promise((done) => { const frame = document.createElement('iframe'); frame.src = '/page'; frame.onload = () => done(frame.contentDocument.title + ' ' + new URL(frame.contentWindow.navigator.serviceWorker.controller.scriptURL).pathname); document.body.append(frame); })"));
    }
    // No worker ran for any of it.
    try testing.expectEqual(null, try home(&two));
}

/// It answers a navigation with what its preload was asked with, and tells its pages of the cookies that it hears of.
const events_worker =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onfetch = (e) => {
    \\  if (e.request.mode === 'navigate') e.respondWith(e.preloadResponse.then(async (r) => new Response('<title>' + (r ? /navigation-preload: *(.*)/i.exec(await r.text())[1] : 'none') + '</title>', { headers: { 'Content-Type': 'text/html' } })));
    \\};
    \\oncookiechange = (e) => e.waitUntil(clients.matchAll().then((all) => {
    \\  const what = [e.type, ...e.changed.map((c) => '+' + c.name + '=' + c.value), ...e.deleted.map((c) => '-' + c.name)].join(' ');
    \\  for (const client of all) client.postMessage(what);
    \\}));
;

test "a registration's navigation preload and its cookie subscriptions are one for the pages of every process" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{ .{ "/events.js", events_worker, script }, .{ "/asked", events.echo, "" } });
    defer two.stop();
    const one = &two.mine;
    const other = &two.other;
    _ = try one.evaluate("navigator.serviceWorker.register('/events.js').then(" ++ activated ++ ").then(() => 'activated')");
    const heard = "globalThis.heard = new Promise((done) => { navigator.serviceWorker.onmessage = (e) => done(e.data); }), 'listening'";
    const frame = "new Promise((done) => { const frame = document.createElement('iframe'); frame.src = '/asked'; frame.onload = () => { done(frame.contentDocument.title); frame.remove(); }; document.body.append(frame); })";
    try testing.expectEqualStrings("none", try one.evaluate(frame));
    try testing.expectEqualStrings("undefined", try one.evaluate("navigator.serviceWorker.ready.then((r) => r.navigationPreload.enable().then(() => r.navigationPreload.setHeaderValue('mine'))).then(String)"));
    try testing.expectEqualStrings("{\"enabled\":true,\"headerValue\":\"mine\"}", try other.evaluate("navigator.serviceWorker.ready.then((r) => r.navigationPreload.getState()).then(JSON.stringify)"));
    for ([_]*Page{ one, other }) |page| try testing.expectEqualStrings("mine", try page.evaluate(frame));

    try testing.expectEqualStrings("undefined", try one.evaluate("navigator.serviceWorker.ready.then((r) => r.cookies.subscribe([{ name: 'seen', url: '/' }])).then(String)"));
    try testing.expectEqualStrings("seen", try other.evaluate("navigator.serviceWorker.ready.then((r) => r.cookies.getSubscriptions()).then((all) => all.map((s) => s.name).join())"));
    // Once with the worker as it runs, and once with one that is started for it in a new process.
    for ([_][]const u8{ "cookieStore.set('unseen', '1').then(() => cookieStore.set('seen', '1')).then(String)", "cookieStore.delete('seen').then(String)" }, [_][]const u8{ "cookiechange +seen=1", "cookiechange -seen" }) |change, expected| {
        for ([_]*Page{ one, other }) |page| try testing.expectEqualStrings("listening", try page.evaluate(heard));
        try testing.expectEqualStrings("undefined", try other.evaluate(change));
        for ([_]*Page{ one, other }) |page| try testing.expectEqualStrings(expected, try page.evaluate("globalThis.heard"));
        const process = (try home(&two)) orelse continue;
        platform.killPageProcess(process);
        try untilHomeIsNot(&two, process);
    }
}

/// `page`'s session on the worker that its site gets, whose script has not run yet: it waits for the client.
fn heldWorker(page: *Page, from: usize) ![]const u8 {
    const event = page.rec.at(try page.rec.awaitEvent("Target.attachedToTarget", page.session, from, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
    try testing.expect(cdp.at(event, "params.waitingForDebugger").?.bool);
    return cdp.stringAt(event, "params.sessionId").?;
}

test "the clients of a site's pages have its service worker before its script runs, in whichever process that is, and one of them ends it" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    const one = &two.mine;
    const other = &two.other;
    const auto_attach = "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{\"type\":\"service_worker\"}]}";
    for ([_]*Page{ one, other }) |page| _ = try page.call("Target.setAutoAttach", auto_attach);
    const from = [_]usize{ one.rec.log.items.len, other.rec.log.items.len };
    const registered = try one.send("Runtime.evaluate", "{\"expression\":\"navigator.serviceWorker.register('/worker.js').then(() => 'registered')\",\"awaitPromise\":true}");
    const sessions = [_][]const u8{ try heldWorker(one, from[0]), try heldWorker(other, from[1]) };
    // It goes on when both have said so. (Its script says `more` before anything else.)
    for ([_]*Page{ one, other }, sessions) |page, session| {
        const seen = try page.rec.result(try page.rec.send("Runtime.evaluate", "{\"expression\":\"typeof more\"}", session));
        try testing.expectEqualStrings("undefined", cdp.stringAt(seen, "result.value").?);
        try testing.expectEqual(null, one.rec.responseIndex(registered));
        _ = try page.rec.result(try page.rec.send("Runtime.runIfWaitingForDebugger", "{}", session));
    }
    try testing.expectEqualStrings("registered", cdp.stringAt(try one.rec.result(registered), "result.value").?);
    try testing.expectEqualStrings("/ activated /worker.js", try other.evaluate("navigator.serviceWorker.getRegistration().then(" ++ activated ++ ").then(() => " ++ known ++ ")"));

    // A page that comes to the site later has it as it runs; one that leaves has it no more.
    var third = try two.connect();
    defer third.close();
    try third.open("/plain");
    _ = try third.call("Target.setAutoAttach", auto_attach);
    const later = third.rec.at(try third.rec.awaitEvent("Target.attachedToTarget", third.session, 0, &.{.{ .path = "params.targetInfo.type", .equals = "service_worker" }}));
    try testing.expect(!cdp.at(later, "params.waitingForDebugger").?.bool);
    _ = try third.call("Page.navigate", "{\"url\":\"about:blank\"}");
    _ = try third.rec.awaitEvent("Target.detachedFromTarget", third.session, 0, &.{.{ .path = "params.sessionId", .equals = cdp.stringAt(later, "params.sessionId").? }});

    // A client closes it: each hears so once, and the next event starts another, which is held as this one was.
    const target = cdp.stringAt(later, "params.targetInfo.targetId").?;
    const closed = [_]usize{ one.rec.log.items.len, other.rec.log.items.len };
    _ = try other.rec.result(try other.rec.send("Target.closeTarget", try two.format("{{\"targetId\":\"{s}\"}}", .{target}), ""));
    for ([_]*Page{ one, other }, closed, sessions) |page, after, session| {
        _ = try page.rec.awaitEvent("Target.targetDestroyed", "", after, &.{.{ .path = "params.targetId", .equals = target }});
        try testing.expectEqual(1, page.rec.countEvents("Target.detachedFromTarget", page.session, after, &.{.{ .path = "params.sessionId", .equals = session }}));
    }
    try testing.expectEqualStrings("/ activated /worker.js", try one.evaluate(known));
    _ = try one.evaluate("navigator.serviceWorker.getRegistration().then((r) => { r.active.postMessage(1); return 'said'; })");
    for ([_]*Page{ one, other }, closed) |page, after| _ = try page.rec.result(try page.rec.send("Runtime.runIfWaitingForDebugger", "{}", try heldWorker(page, after)));
}

/// It answers what is asked of it, and keeps what it is told where the pages can read it.
const asked_and_told =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onfetch = (e) => { if (new URL(e.request.url).search === '?asked') e.respondWith(new Response('the worker')); };
    \\onmessage = (e) => e.waitUntil(caches.open('told').then((cache) => cache.put('/told', new Response(e.data))));
;

test "what comes for a service worker behind a client's word that ends it is the next one's, though its process has not heard that word" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/service.js", asked_and_told, script }});
    defer two.stop();
    const one = &two.mine;
    _ = try one.evaluate("navigator.serviceWorker.register('/service.js').then(" ++ activated ++ ").then(() => 'activated')");
    const target = for ((try one.rec.result(try one.rec.send("Target.getTargets", "{}", ""))).object.get("targetInfos").?.array.items) |info| {
        if (std.mem.eql(u8, cdp.stringAt(info, "type").?, "service_worker")) break try two.format("{{\"targetId\":\"{s}\"}}", .{cdp.stringAt(info, "targetId").?});
    } else return error.NoTargetOfTheWorker;

    // The workers' process stands still from here on, so what is said to it waits in its channel.
    const process = (try home(&two)).?;
    try std.posix.kill(@intCast(process), .STOP);
    errdefer std.posix.kill(@intCast(process), .CONT) catch {};
    _ = try one.rec.result(try one.rec.send("Target.closeTarget", target, ""));
    _ = try one.evaluate("globalThis.answer = fetch('/plain?asked').then((r) => r.text(), (error) => error.name); navigator.serviceWorker.controller.postMessage('a word'); 'asked'");
    // Whoever hands both to the worker has come to them once it has done this, which was asked for later.
    try testing.expectEqualStrings("registered", try two.other.evaluate("navigator.serviceWorker.register('/service.js').then(() => 'registered')"));
    try std.posix.kill(@intCast(process), .CONT);
    try testing.expectEqualStrings("the worker", try one.evaluate("answer"));
    try testing.expectEqualStrings("a word", try one.evaluate("new Promise((done) => { const look = () => caches.match('/told').then((r) => r ? r.text().then(done) : setTimeout(look, 1)); look(); })"));
}

/// A shared worker that says what it is to its service worker: which page has asked for it, its clients of that kind, and its controller, which it has
/// had from the beginning.
const shared =
    \\let changes = 0;
    \\navigator.serviceWorker.oncontrollerchange = () => changes++;
    \\onconnect = async (e) => e.ports[0].postMessage([globalThis.by, await (await fetch(new URL('/told', location.origin))).text(), navigator.serviceWorker.controller?.state, changes].join(' '));
;
const shares =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onfetch = (e) => {
    \\  const path = new URL(e.request.url).pathname;
    \\  if (path === '/told') e.respondWith(clients.matchAll({ type: 'sharedworker' }).then((all) => new Response(all.map((client) => client.id === e.clientId).join())));
    \\  if (path === '/shared.js') e.respondWith((async () => {
    \\    const by = await clients.get(e.clientId);
    \\    return new Response('globalThis.by = ' + JSON.stringify(new URL(by.url).pathname) + ';' + await (await fetch(e.request)).text(), { headers: { 'Content-Type': 'text/javascript' } });
    \\  })());
    \\};
;

test "a shared worker is a client of its site's service worker, whichever processes the two and its page run in" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{ .{ "/shares.js", shares, script }, .{ "/shared.js", shared, script } });
    defer two.stop();
    _ = try two.other.evaluate("navigator.serviceWorker.register('/shares.js').then(" ++ activated ++ ").then(() => 'activated')");
    const connect = "new Promise((done) => { globalThis.shared = new SharedWorker(url); shared.port.onmessage = (e) => done(e.data); shared.onerror = () => done('failed'); })";
    try testing.expectEqualStrings("/plain true activated 0", try two.mine.evaluate("const url = '/shared.js'; " ++ connect));
    // The script of a blob comes by no service worker: the shared worker has its page's.
    const blob = try two.format("const url = URL.createObjectURL(new Blob([{f}])); {s}", .{ std.json.fmt(shared, .{}), connect });
    try testing.expectEqualStrings(" false,true activated 0", try two.other.evaluate(blob));
}

test "a page that registered a service worker goes, and the site has it still" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => 'activated')");
    const process = (try home(&two)).?;
    const from = two.mine.rec.log.items.len;
    platform.killPageProcess(try two.processOf(two.mine.target));
    _ = try two.mine.untilEnded(from);
    try testing.expectEqualStrings("/ activated /worker.js", try two.other.evaluate(known));
    try testing.expectEqual(process, (try home(&two)).?);
    try two.mine.comesBack("/plain");
    try testing.expectEqualStrings("/ activated /worker.js", try two.mine.evaluate(known));
}

test "the process of a site's service workers is killed: the pages, the browser and the registrations stay, and the next worker is in a new one" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&site);
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/worker.js').then(" ++ activated ++ ").then(() => 'activated')");
    const process = (try home(&two)).?;
    platform.killPageProcess(process);
    try untilHomeIsNot(&two, process);
    try two.othersGoOn(&.{});
    for ([_]*Page{ &two.mine, &two.other }) |page| try testing.expectEqualStrings("/ activated /worker.js", try page.evaluate(known));
    try testing.expectEqualStrings("/deeper/ activated /worker.js", try two.mine.evaluate("navigator.serviceWorker.register('/worker.js', { scope: '/deeper/' }).then(" ++ activated ++ ").then((r) => [new URL(r.scope).pathname, r.active.state, new URL(r.active.scriptURL).pathname].join(' '))"));
    try testing.expect((try home(&two)).? != process);
}

test "a service worker whose process ends before it is installed fails to be registered" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{ .{ "/never.js", "oninstall = (e) => e.waitUntil(fetch('/began').then(() => new Promise(() => {})));", script }, .{ "/began", "", "" } });
    defer two.stop();
    _ = try two.mine.evaluate("navigator.serviceWorker.register('/never.js').then((r) => { globalThis.installing = r.installing; }), 'asked'");
    if (!two.site.awaitAsked("/began")) return error.ItWasNeverInstalled;
    platform.killPageProcess((try home(&two)).?);
    try testing.expectEqualStrings("redundant", try two.mine.evaluate("new Promise((done) => { const look = () => installing.state === 'redundant' ? done(installing.state) : installing.addEventListener('statechange', look, { once: true }); look(); })"));
    try testing.expectEqualStrings("none", try two.other.evaluate(known));
}

/// How far beside the grid of an eighth of a millisecond, on which a process's own estimate of the Unix epoch lies, the one is that it measures its times from.
const beside_the_grid = "performance.timeOrigin * 8 % 1";

test "the pages and the workers of all processes measure their times from one moment, their browser's" {
    if (!ends.supported) return error.SkipZigTest;
    const says = "onmessage = (e) => e.ports[0].postMessage(" ++ beside_the_grid ++ "); globalThis.oninstall = () => skipWaiting(); globalThis.onconnect = (e) => e.ports[0].postMessage(" ++ beside_the_grid ++ ");";
    var two: ends.Two = .{ .unix_epoch = @intCast(@import("hr_time").time_origin.estimatedMonotonicTimeOfUnixEpoch() - 62_500) };
    try two.startWith(&.{.{ "/says.js", says, script }});
    defer two.stop();
    for ([_]*Page{ &two.mine, &two.other }) |page| try testing.expectEqualStrings("0.5", try page.evaluate("String(" ++ beside_the_grid ++ ")"));
    // A worker of a page, in its process; a shared one and a service worker, in one of their own.
    try testing.expectEqualStrings("0.5", try two.mine.evaluate("new Promise((done) => { const worker = new Worker('/says.js'), channel = new MessageChannel(); channel.port1.onmessage = (e) => done(String(e.data)); worker.postMessage('', [channel.port2]); })"));
    try testing.expectEqualStrings("0.5", try two.mine.evaluate("new Promise((done) => { new SharedWorker('/says.js').port.onmessage = (e) => done(String(e.data)); })"));
    try testing.expectEqualStrings("0.5", try two.mine.evaluate("navigator.serviceWorker.register('/says.js').then(" ++ activated ++ ").then((r) => new Promise((done) => { const channel = new MessageChannel(); channel.port1.onmessage = (e) => done(String(e.data)); r.active.postMessage('', [channel.port2]); }))"));
}

/// It says what became of what it imports.
const imports =
    \\let how; try { importScripts('/refused/more.js'); how = 'imported'; } catch (error) { how = error.name; }
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\onmessage = (e) => e.ports[0].postMessage(how);
;

test "what a client keeps one page away from no service worker of the browser context is fetched from, nor imports, until the client lets go" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{ .{ "/imports.js", imports, script }, .{ "/refused/more.js", "", script }, .{ "/refused/worker.js", "oninstall = () => skipWaiting();", script } });
    defer two.stop();
    const one, const other = .{ &two.mine, &two.other };
    // As Puppeteer's `blocklist` says it. The rules of a page's process are its own clients'; these requests are the browser's and a third process's.
    _ = try one.call("Network.emulateNetworkConditionsByRule", "{\"matchedNetworkConditions\":[{\"urlPattern\":\"*://*:*/refused/*\",\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}]}");
    const refused = "navigator.serviceWorker.register('/refused/worker.js').then(() => 'registered', (error) => error.name)";
    for ([_]*Page{ one, other }) |page| try testing.expectEqualStrings("TypeError", try page.evaluate(refused));
    const imported = "navigator.serviceWorker.register('/imports.js').then(" ++ activated ++ ").then((r) => new Promise((done) => { const channel = new MessageChannel(); channel.port1.onmessage = (e) => done(e.data); r.active.postMessage('', [channel.port2]); }))";
    try testing.expectEqualStrings("NetworkError", try other.evaluate(imported));
    try testing.expectEqual(null, std.mem.indexOf(u8, try two.site.takeAsked(two.arena_state.allocator()), "/refused/"));
    // Its session's end is that of its rules, as `Network.disable` is.
    _ = try one.call("Network.disable", "{}");
    try testing.expectEqualStrings("registered", try other.evaluate(refused));
}

/// It answers nothing that is asked to wait, and says that it was asked.
const waits =
    \\oninstall = () => skipWaiting();
    \\onactivate = (e) => e.waitUntil(clients.claim());
    \\const said = new BroadcastChannel('said');
    \\onfetch = (e) => { if (new URL(e.request.url).search === '?waits') { e.respondWith(new Promise(() => {})); said.postMessage(e.request.method); } };
;

test "what a page asked for as the process of its service worker is killed is the network's, a page that loads too, and is the worker's again" {
    if (!ends.supported) return error.SkipZigTest;
    var two: ends.Two = .{};
    try two.startWith(&.{.{ "/waits.js", waits, script }});
    defer two.stop();
    const one = &two.mine;
    _ = try one.evaluate("navigator.serviceWorker.register('/waits.js').then(" ++ activated ++ ").then(() => 'activated')");
    const hears = "globalThis.heard = new Promise((done) => { const said = new BroadcastChannel('said'); said.onmessage = (e) => { said.close(); done(e.data); }; }); ";
    const title = ".then((r) => r.text()).then((text) => /<title>(.*?)</.exec(text)[1], (error) => error.name)";
    for ([_][3][]const u8{
        .{ "answer = fetch('/plain?waits')" ++ title, "GET", "plain" },
        // (Whether the worker sent it by itself, nobody can say.)
        .{ "answer = fetch('/plain?waits', { method: 'POST' })" ++ title, "POST", "TypeError" },
        .{ "answer = new Promise((done) => { const frame = document.createElement('iframe'); frame.src = '/next?waits'; frame.onload = () => done(frame.contentDocument.title + ' ' + new URL(frame.contentWindow.navigator.serviceWorker.controller.scriptURL).pathname); document.body.append(frame); })", "GET", "next /waits.js" },
    }) |case| {
        const asks, const method, const answer = case;
        errdefer std.debug.print("{s}\n", .{asks});
        _ = try one.evaluate(try two.format("{s}globalThis.{s}; 'asked'", .{ hears, asks }));
        try testing.expectEqualStrings(method, try one.evaluate("heard"));
        const process = (try home(&two)).?;
        platform.killPageProcess(process);
        try testing.expectEqualStrings(answer, try one.evaluate("answer"));
        try untilHomeIsNot(&two, process);
    }
}

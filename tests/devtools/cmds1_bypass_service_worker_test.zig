//! Network.setBypassServiceWorker (GitHub #1001): Playwright's
//! `newContext({ serviceWorkers: 'block' })` and Puppeteer's
//! `page.setBypassServiceWorker(true)`, which both send `{"bypass":true}` on the page's
//! session, whose Network domain is enabled
//! (packages/playwright-core/src/server/chromium/crNetworkManager.ts,
//! packages/puppeteer-core/src/cdp/NetworkManager.ts), so that the client sees and answers
//! the page's requests itself.
//!
//! What the pages say is what Chrome for Testing 160.0.8195.19 said when it was asked the
//! same (wpt-results/lanes/cmds1/evidence/service-worker/).

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const bypass = "Network.setBypassServiceWorker";

const served = "<!doctype html><title>network</title><script>said = 'network'</script>";
const pages = [_]events.Page{
    .{ "/start", served, "" },
    .{ "/page", served, "" },
    .{ "/frame", served, "" },
    .{ "/asked", "network", "" },
    .{ "/worker.js", "onmessage = () => fetch('/asked').then(r => r.text()).then(text => postMessage(text))", "" },
    // It answers for pages, frames and `/asked`.
    .{ "/service.js", "oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onfetch = e => { const path = new URL(e.request.url).pathname; if (path == '/asked') e.respondWith(new Response('worker')); if (path == '/page' || path == '/frame') e.respondWith(new Response('<!doctype html><title>worker</title><script>said = \"worker\"</script>', { headers: { 'Content-Type': 'text/html' } })) }", "" },
};

/// Who answers the page and what it asks for - itself, fetch, XMLHttpRequest, a new frame
/// and a new worker's fetch - and whether the page and the frame have a controller.
const who =
    \\(async () => {
    \\  const frame = document.createElement('iframe'), loaded = new Promise(there => frame.onload = there);
    \\  frame.src = '/frame?' + Math.random(); document.body.append(frame); await loaded;
    \\  const worker = new Worker('/worker.js?' + Math.random()), answer = new Promise(there => worker.onmessage = e => there(e.data)); worker.postMessage(0);
    \\  const xhr = await new Promise(there => { const x = new XMLHttpRequest; x.onload = () => there(x.responseText); x.open('GET', '/asked'); x.send() });
    \\  return [said, await fetch('/asked').then(r => r.text()), xhr, frame.contentWindow.said, await answer, !!navigator.serviceWorker.controller, !!frame.contentWindow.navigator.serviceWorker.controller].join(' ');
    \\})()
;
const register = "navigator.serviceWorker.register('/service.js').then(() => new Promise(there => navigator.serviceWorker.controller ? there('controlled') : navigator.serviceWorker.oncontrollerchange = () => there('controlled')))";
const worker = "worker worker worker worker worker true true";
const network = "network network network network network false false";

test "the requests of a tab go past its service worker while a client says so" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    _ = try page.ok("Network.enable", .{});
    try page.go("/start");
    try page.expect("controlled", register);
    try page.go("/page");
    try page.expect(worker, who);
    const other = try page.beside("/page");
    _ = try page.ok(bypass, .{ .bypass = true });
    // The page that is there keeps its controller, which hears of none of its requests.
    try page.expect("worker network network network network true false", who);
    try page.go("/page");
    try page.expect(network, who);
    try other.expect(worker, who);
    // A service worker can be registered all the same, and runs. It claims the page, whose
    // requests go past it nevertheless.
    try page.expect("activated", "navigator.serviceWorker.getRegistration().then(it => it.unregister()).then(() => navigator.serviceWorker.register('/service.js')).then(() => navigator.serviceWorker.ready).then(it => new Promise(there => { const look = () => it.active.state == 'activated' ? there('activated') : it.active.onstatechange = look; look() }))");
    try page.expect("network network network network network true false", who);
    try page.go("/page");
    try page.expect(network, who);
    _ = try page.ok(bypass, .{ .bypass = false });
    // The page has no controller for good; what it opens now has one.
    try page.expect("network network network worker worker false true", who);
    try page.go("/page");
    try page.expect(worker, who);
}

test "the bypass is in force while the session has it and its Network domain is enabled" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const asked = "said + ' ' + await fetch('/asked').then(r => r.text())";
    try page.go("/start");
    try page.expect("controlled", register);
    _ = try page.ok(bypass, .{ .bypass = true });
    try page.go("/page");
    try page.expect("worker worker", asked);
    _ = try page.ok("Network.enable", .{});
    try page.expect("worker network", asked);
    _ = try page.ok("Network.disable", .{});
    try page.expect("worker worker", asked);
    _ = try page.ok("Network.enable", .{});
    try page.go("/page?2");
    try page.expect("network network", asked);
    // Another session's no is no answer for this one, and its yes ends with it.
    const second = try page.another();
    _ = try second.ok("Network.enable", .{});
    _ = try second.ok(bypass, .{ .bypass = false });
    try page.go("/page?3");
    try page.expect("network network", asked);
    _ = try second.ok(bypass, .{ .bypass = true });
    _ = try page.ok(bypass, .{ .bypass = false });
    try page.go("/page?4");
    try page.expect("network network", asked);
    try second.detach();
    try page.go("/page?5");
    try page.expect("worker worker", asked);
    try page.refused(bypass, .{}, -32602, "Invalid parameters");
    try Tab.browser(&fx).refused(bypass, .{ .bypass = true }, -32601, "'Network.setBypassServiceWorker' wasn't found");
}

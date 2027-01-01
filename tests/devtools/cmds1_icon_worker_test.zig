//! The icon of a page is asked for as the page was when it loaded (GitHub #2375): a service worker that the page registered and that claimed it before the icon's turn heard of an icon that it did not
//! know, in 1 of 60 loads on a busy machine. Chrome 160.0.8195.19 asks for the icon sooner, and no worker heard of it in 59; Firefox and Safari were not asked.

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";
/// The event loop is not idle until the worker has the page: the turn of `/favicon.ico`, which comes at the first idle point, is after that.
const busy = "const { port1, port2 } = new MessageChannel(); port1.onmessage = () => { if (!navigator.serviceWorker.controller) port2.postMessage(0); }; port2.postMessage(0);";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>" ++ busy ++ "onload = () => navigator.serviceWorker.register('/worker.js');" ++
        "const heard = () => new Promise((done) => { navigator.serviceWorker.onmessage = ({ data }) => done(data); navigator.serviceWorker.controller.postMessage(0); });</script>", "" },
    .{ "/worker.js", "const heard = []; onactivate = (e) => e.waitUntil(clients.claim()); onmessage = (e) => e.source.postMessage(heard.join(' '));" ++
        "onfetch = (e) => { const path = new URL(e.request.url).pathname; if (path == '/who') e.respondWith(new Response('worker')); else heard.push(path); };", js },
    .{ "/data", "data", "" },
    .{ "/long", "<!doctype html><title>long</title><script>const heard = () => new Promise((done) => { navigator.serviceWorker.onmessage = ({ data }) => done(data); navigator.serviceWorker.controller.postMessage(0); });" ++
        "onload = () => { navigator.serviceWorker.register('/worker.js'); const asked = new XMLHttpRequest(); do { asked.open('GET', '/who', false); asked.send(); } while (asked.responseText != 'worker'); };</script>", "" },
    .{ "/who", "server", "" },
    .{ "/icon.png", "", "Content-Type: image/png\r\n" },
};

test "a service worker that came after a page's load hears of no icon of that load, and of what comes later" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        _ = try page.ok("Network.enable", .{});
        const from = fx.rec.log.items.len;
        try page.go("/page");
        _ = try page.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.request.url", .equals = try page.format("{s}/favicon.ico", .{fx.origin}) }});
        try page.expect("data", "navigator.serviceWorker.ready.then(() => fetch('/data')).then((r) => r.text())");
        try page.expect("/data", "heard()");
        // An icon that a script names then is the page's as it is now.
        const later = fx.rec.log.items.len;
        try page.run("document.head.insertAdjacentHTML('beforeend', '<link rel=icon href=/icon.png>')");
        _ = try page.hears("Network.requestWillBeSent", later, &.{.{ .path = "params.request.url", .equals = try page.format("{s}/icon.png", .{fx.origin}) }});
        try page.expect("data", "fetch('/data').then((r) => r.text())");
        try page.expect("/data /icon.png /data", "heard()");
    }
}

test "nor does one that has the page while its load event is still being heard" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        _ = try page.ok("Network.enable", .{});
        const from = fx.rec.log.items.len;
        // The listener ends when the worker has answered it: the worker has the page then, and the load is not over.
        try page.go("/long");
        _ = try page.hears("Network.requestWillBeSent", from, &.{.{ .path = "params.request.url", .equals = try page.format("{s}/favicon.ico", .{fx.origin}) }});
        try page.expect("data", "fetch('/data').then((r) => r.text())");
        try page.expect("/data", "heard()");
    }
}

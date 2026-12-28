//! A service worker's script whose server takes its time (GitHub #2120): it is asked for by a registration, and again by the
//! check that each navigation brings (Service Workers, "Soft Update"). No other service worker waits for it, and no other script.
//!
//! Chrome 160, Firefox 162 and Safari 27.3 answer in each of these within milliseconds.

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const service = "oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim()); onfetch = e => { if (e.request.url.endsWith('/asked')) e.respondWith(new Response('worker')) }";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/asked", "network", "" },
    .{ "/service.js", service, "" },
    .{ "/slow/service.js", service, "" },
    .{ "/other/service.js", service, "" },
};

const register = "navigator.serviceWorker.register('/service.js').then(() => new Promise(there => navigator.serviceWorker.controller ? there('controlled') : navigator.serviceWorker.oncontrollerchange = () => there('controlled')))";
const asked = "fetch('/asked').then(r => r.text())";

/// `/page` with a service worker that answers for it.
fn controlled(fx: *events.Fixture) !Tab {
    const page: Tab = .first(fx);
    try page.go("/page");
    try page.expect("controlled", register);
    try page.expect("worker", asked);
    return page;
}

test "a page's service worker answers it while the script of another one is on its way" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try controlled(&fx);
    fx.site.hold("/slow/service.js");
    try page.run("navigator.serviceWorker.register('/slow/service.js', { scope: '/slow/' })");
    if (!fx.site.awaitHeld()) return error.NotAskedFor;
    _ = try page.answerAt(try page.begin(asked));
    try page.expect("worker", asked);
    // The page that comes is a navigation that the worker hears of as well.
    try page.go("/page?again");
    try page.expect("worker", asked);
    fx.site.letGo();
    try page.expect("/slow/", "navigator.serviceWorker.getRegistration('/slow/').then(async it => { while (!it.active) await new Promise(there => setTimeout(there, 1)); return new URL(it.scope).pathname })");
}

test "the scripts of two service workers are on their way at once" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    fx.site.hold("/slow/service.js");
    try page.run("both = ['/slow/', '/other/'].map(scope => navigator.serviceWorker.register(scope + 'service.js', { scope }))");
    if (!fx.site.awaitHeld()) return error.NotAskedFor;
    // The second is registered while the first is still to come.
    _ = try page.answerAt(try page.begin("both[1].then(it => it.scope)"));
    try page.expect("/other/", "both[1].then(it => new URL(it.scope).pathname)");
    fx.site.letGo();
    try page.expect("/slow/", "both[0].then(it => new URL(it.scope).pathname)");
}

test "a page's service worker answers it while its own script is looked at again" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try controlled(&fx);
    fx.site.hold("/service.js");
    try page.go("/page?again");
    // (A second after the navigation.)
    if (!fx.site.awaitHeld()) return error.NotAskedFor;
    _ = try page.answerAt(try page.begin(asked));
    try page.expect("worker", asked);
    fx.site.letGo();
}

test "a browser that ends while a service worker's script is on its way keeps nothing of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    // (Whoever has allocated something and not freed it by now fails the test.)
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    fx.site.hold("/slow/service.js");
    try page.run("navigator.serviceWorker.register('/slow/service.js', { scope: '/slow/' })");
    if (!fx.site.awaitHeld()) return error.NotAskedFor;
}

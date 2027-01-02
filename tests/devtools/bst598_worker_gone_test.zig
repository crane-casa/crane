//! A service worker that ends before it has answered a fetch leaves its page the network's answer, as if there were none (Service Workers, "Create
//! Fetch Event and Dispatch": the task is discarded, step 17, and what comes of it is null, step 21); one that had said that it would answer leaves
//! a network error (step 22). But a page that loads as its worker ends is no error page for that: it is the network's (GitHub #691). What comes
//! for a worker that has been told to end, and has not yet, is not its any more: the next one has it (GitHub #2024).
//!
//! What the three browsers do, and why Crane departs from the standard there, is at service_worker/manager.zig `answerOfNobody`.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title>
        \\<script>
        \\  let heard, answer, frame, there;
        \\  // What the worker says as it has the next event.
        \\  const hears = () => heard = new Promise(done => { const said = new BroadcastChannel('said'); said.onmessage = e => { said.close(); done(e.data) } });
        \\  const ask = (url, options) => { hears(); answer = fetch(url, options).then(a => a.text(), e => e.name) };
        \\  const ready = navigator.serviceWorker.register('/service.js').then(() => new Promise(done => navigator.serviceWorker.controller ? done() : navigator.serviceWorker.oncontrollerchange = done));
        \\</script>
        ,
        "",
    },
    .{ "/data", "data", "" },
    .{ "/frame", "<!doctype html><title>frame</title>", "" },
    .{
        "/service.js",
        \\oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim());
        \\const said = new BroadcastChannel('said');
        \\onfetch = e => {
        \\  const how = new URL(e.request.url).search;
        \\  if (how == '?answers') return e.respondWith(new Response('the worker'));
        \\  if (how == '?waits') e.respondWith(new Promise(() => {}));
        \\  if (how) said.postMessage(how);
        \\  if (how == '?spins') for (;;) (() => 0)();
        \\};
        ,
        "Content-Type: text/javascript\r\n",
    },
};

/// The site's service worker ends, as its client asks.
fn endWorker(fx: *events.Fixture) !void {
    const listed = try Tab.browser(fx).ok("Target.getTargets", .{});
    for (cdp.at(listed, "targetInfos").?.array.items) |info| {
        if (!std.mem.eql(u8, cdp.stringAt(info, "type").?, "service_worker")) continue;
        _ = try Tab.browser(fx).ok("Target.closeTarget", .{ .targetId = cdp.stringAt(info, "targetId").? });
        return;
    }
    return error.NoServiceWorker;
}

test "a fetch whose service worker ends before it has said that it answers is the network's, and one that it has said so of fails" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.expect("undefined", "ready.then(() => {})");
    for ([_]struct { how: []const u8, method: []const u8, answer: []const u8 }{
        .{ .how = "?spins", .method = "GET", .answer = "data" },
        // (Nobody has sent it by then.)
        .{ .how = "?spins", .method = "POST", .answer = "data" },
        .{ .how = "?waits", .method = "GET", .answer = "TypeError" },
        .{ .how = "?waits", .method = "POST", .answer = "TypeError" },
    }) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case.method, case.how });
        try page.run(try page.format("ask('/data{s}', {{ method: '{s}' }})", .{ case.how, case.method }));
        try page.expect(case.how, "heard");
        try endWorker(&fx);
        try page.expect(case.answer, "answer");
    }
}

test "a fetch that comes as a client's word ends its service worker waits for the end, and is the next one's" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.expect("undefined", "ready.then(() => {})");
    // (Its thread takes a moment to end. What comes behind that starts another one, as ever.)
    for (0..10) |_| {
        try endWorker(&fx);
        try page.expect("the worker", "fetch('/data?answers').then(a => a.text(), e => e.name)");
    }
}

test "a page that loads as its service worker ends is the network's, and is the worker's as before" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.expect("undefined", "ready.then(() => {})");
    try page.run("hears(); frame = document.body.appendChild(document.createElement('iframe')); there = new Promise(done => frame.onload = done); frame.src = '/frame?waits'");
    try page.expect("?waits", "heard");
    try endWorker(&fx);
    try page.expect("frame /service.js", "there.then(() => `${frame.contentDocument.title} ${new URL(frame.contentWindow.navigator.serviceWorker.controller.scriptURL).pathname}`)");
}

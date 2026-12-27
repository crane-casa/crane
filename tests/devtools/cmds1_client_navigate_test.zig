//! A service worker's `client.navigate()` to where there is no document - an address of another program, a 204, a download - rejects
//! with a TypeError, and the page stays (GitHub #1970; Service Workers 4.2.11). It waited for the page's next client, and there is
//! none: its promise never settled. What the three browsers do is at service_worker/realm.zig `navigationOver`.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><iframe id=f></iframe>
        \\<script>
        \\  const load = url => new Promise(there => { f.onload = there; f.src = url });
        \\  const ask = url => new Promise(there => { navigator.serviceWorker.onmessage = e => there(String(e.data)); navigator.serviceWorker.controller.postMessage(url) });
        \\  const ready = navigator.serviceWorker.register('/service.js').then(() => new Promise(there => navigator.serviceWorker.controller ? there() : navigator.serviceWorker.oncontrollerchange = there));
        \\</script>
        ,
        "",
    },
    .{ "/frame", "<!doctype html><title>frame</title><script>navigation.onnavigate = e => { if (e.destination.url.endsWith('?within')) e.intercept() }</script>", "" },
    .{ "/none", events.nothing, "" },
    .{ "/file", "text", "Content-Disposition: attachment\r\n" },
    .{ "/slow", "", "" },
    .{ "/stopped", "", "" },
    .{ "/removed", "", "" },
    .{
        "/service.js",
        \\oninstall = () => skipWaiting(); onactivate = e => e.waitUntil(clients.claim());
        \\onmessage = e => e.waitUntil((async () => {
        \\  const client = (await clients.matchAll()).find(c => new URL(c.url).pathname == '/frame');
        \\  let said;
        \\  try { const next = await client.navigate(e.data); said = next && new URL(next.url).pathname + new URL(next.url).search } catch (error) { said = error.name }
        \\  e.source.postMessage(said);
        \\})());
        ,
        "",
    },
};

test "a client's navigate() to where there is no document rejects, and the page stays" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    _ = try page.ok("Browser.setDownloadBehavior", .{ .behavior = "deny" });
    try page.go("/page");
    try page.expect("/frame", "ready.then(() => load('/frame')).then(() => f.contentWindow.location.pathname)");
    for ([_][]const u8{ "mailto:a@b.c", "view-source://example.com", "/none", "/file" }) |url| {
        errdefer std.debug.print("{s}\n", .{url});
        try page.expect("TypeError /frame", try page.format("ask('{s}').then(said => `${{said}} ${{f.contentWindow.location.pathname}}`)", .{url}));
    }
    // One that ends an older navigation of the frame is not told of that one's end.
    fx.site.hold("/slow");
    try page.run("f.src = '/slow'");
    try testing.expect(fx.site.awaitAsked("/slow"));
    try page.expect("/frame?2", "ask('/frame?2')");
    try page.expect("/frame?2", "f.contentWindow.location.pathname + f.contentWindow.location.search");
    // One that the page stops, or that ends with its frame, rejects.
    for ([_][2][]const u8{ .{ "/stopped", "f.contentWindow.stop()" }, .{ "/removed", "f.remove()" } }) |case| {
        const path, const end = case;
        errdefer std.debug.print("{s}\n", .{end});
        fx.site.hold(path);
        try page.run(try page.format("answer = ask('{s}')", .{path}));
        try testing.expect(fx.site.awaitAsked(path));
        try page.run(end);
        try page.expect("TypeError", "answer");
    }
    fx.site.letGo();
}

test "a client's navigate() within its document resolves with the client that is there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    try page.expect("/frame", "ready.then(() => load('/frame')).then(() => f.contentWindow.location.pathname)");
    // (A client's url is that which its document was made with.)
    try page.expect("/frame #there", "ask('/frame#there').then(said => `${said} ${f.contentWindow.location.hash}`)");
    try page.expect("/frame ?within", "ask('/frame?within').then(said => `${said} ${f.contentWindow.location.search}`)");
}

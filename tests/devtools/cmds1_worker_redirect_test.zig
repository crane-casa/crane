//! A service worker answers with a redirect that it makes itself, whose `Location` is no whole address (GitHub #1748): it is
//! one below the address that was asked for, as in Chrome 160, Firefox 162 and WebKit 27.2 (wpt-results/lanes/cmds1/evidence/
//! names/swredirect-all.txt). Each of these was a network error, since a response that a script makes has no URL of its own.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const worker =
    \\oninstall = () => skipWaiting();
    \\onactivate = e => e.waitUntil(clients.claim());
    \\const redirect = (status, location) => new Response(null, { status, headers: location === undefined ? {} : { location } });
    \\const answers = {
    \\  '/dir/rooted': () => redirect(302, '/there'),
    \\  '/dir/beside': () => redirect(307, 'there?beside'),
    \\  '/dir/chain': () => redirect(301, '/chain'),
    \\  '/chain': () => redirect(308, 'there'),
    \\  '/whole': () => redirect(302, location.origin + '/there'),
    \\  '/nowhere': () => redirect(302),
    \\  '/broken': () => redirect(302, 'http://['),
    \\};
    \\onfetch = e => { const answer = answers[new URL(e.request.url).pathname]; if (answer) e.respondWith(answer()) };
;

const pages = [_]events.Page{
    .{
        "/page",
        \\<!doctype html><title>page</title><script>
        \\ready = (async () => {
        \\  await navigator.serviceWorker.register('/worker.js');
        \\  if (!navigator.serviceWorker.controller) await new Promise(done => navigator.serviceWorker.oncontrollerchange = done);
        \\})();
        \\fetched = async (url, init) => { try { const r = await fetch(url, init); return [r.type, r.status, r.redirected, r.url.replace(origin, ''), (await r.text()).length > 0].join(' ') } catch (thrown) { return thrown.name } };
        \\pictured = url => new Promise(said => { const img = new Image(); img.onload = () => said('width ' + img.width); img.onerror = () => said('error'); img.src = url });
        \\</script>
        ,
        "",
    },
    .{ "/worker.js", worker, "" },
    .{ "/there", "<svg xmlns='http://www.w3.org/2000/svg' width='7' height='7'/>", "Content-Type: image/svg+xml\r\n" },
    .{ "/dir/there", "<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'/>", "Content-Type: image/svg+xml\r\n" },
};

test "a service worker's redirect to a relative address goes to the one below the address that was asked for" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.says("ready");
    for ([_][3][]const u8{
        .{ "/whole", "basic 200 true /there true", "width 7" },
        .{ "/dir/rooted", "basic 200 true /there true", "width 7" },
        .{ "/dir/beside", "basic 200 true /dir/there?beside true", "width 9" },
        // Two of them, one after the other: the second is below the first one's own address.
        .{ "/dir/chain", "basic 200 true /there true", "width 7" },
        // One that names no address is the answer, and one that is no address is a failure.
        .{ "/nowhere", "basic 302 false /nowhere false", "error" },
        .{ "/broken", "TypeError", "error" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try page.expect(case[1], try page.format("fetched('{s}')", .{case[0]}));
        try page.expect(case[2], try page.format("pictured('{s}')", .{case[0]}));
    }
    // The page that asked for it is told of the redirect as of any other.
    try page.expect("opaqueredirect 0 false /dir/rooted false", "fetched('/dir/rooted', { redirect: 'manual' })");
    try page.expect("TypeError", "fetched('/dir/rooted', { redirect: 'error' })");
}

test "a page whose service worker redirects it to a relative address is shown there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.says("ready");
    for ([_][2][]const u8{ .{ "/dir/rooted#part", "/there#part" }, .{ "/dir/beside", "/dir/there?beside" }, .{ "/dir/chain", "/there" } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        try page.go(case[0]);
        try testing.expectEqualStrings(try page.format("{s}{s}", .{ fx.origin, case[1] }), try page.says("location.href"));
    }
}

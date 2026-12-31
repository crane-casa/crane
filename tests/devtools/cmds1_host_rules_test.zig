//! Which addresses hosts are connected to, by the operator's rules (GitHub #1564): Chrome's --host-resolver-rules, which Playwright's and
//! Puppeteer's users pass in `args`, so that a test's server plays a site with a name of its own.
//!
//! Chrome 160.0.8195.19 was asked with these rules and gives each of these answers (wpt-results/lanes/cmds1/t65-client/evidence/hosts.mjs).
//! Firefox and Safari have no such switch.

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "Access-Control-Allow-Origin: *\r\n" },
    .{ "/said", events.echo, "Access-Control-Allow-Origin: *\r\n" },
    .{ "/socket", events.socket, "" },
    .{ "/away", "", "Location: http://second.test/said\r\nAccess-Control-Allow-Origin: *\r\n" },
};

/// The `Host` header that `url` was asked with, as a page's fetch() hears of it, or "TypeError".
const asked = "const asked = (url) => fetch(url).then((r) => r.text()).then((head) => /^host: *(.*)/im.exec(head)[1].trim(), (e) => e.name);" ++
    "const heard = (url) => new Promise((done) => { const s = new WebSocket(url); s.onmessage = (e) => done(/^host: *(.*)/im.exec(e.data)[1].trim()); s.onerror = () => done('error'); });";

test "a host is connected to the address that the rules have for it, and stays the page's own name" {
    for (events.forms) |in_processes| {
        // It plays the sites of which the rules name a port.
        const other = try events.Site.start(std.testing.allocator, &pages);
        defer other.stop();
        var room: [256]u8 = undefined;
        const rules = try std.fmt.bufPrint(&room, "MAP named.test 127.0.0.1, MAP second.test 127.0.0.1:{d}, MAP *host 127.0.0.1:{d}, MAP gone.test ~NOTFOUND, EXCLUDE localhost", .{ other.listener.port(), other.listener.port() });
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{ .host_resolver_rules = rules }, &pages);
        defer fx.stop();
        const page = Tab.first(&fx);
        const port = fx.site.listener.port();
        try page.go(try page.format("http://named.test:{d}/page", .{port}));
        try page.expect(try page.format("http://named.test:{d}", .{port}), "location.origin");
        try page.run(asked);
        // Without a port the rule leaves the URL's.
        try page.expect(try page.format("named.test:{d}", .{port}), "asked('/said')");
        try page.expect(try page.format("named.test:{d}", .{port}), "heard('/socket')");
        // With one the connection goes to that, and the page sees nothing of it.
        try page.expect("second.test", "asked('http://second.test/said')");
        try page.expect("second.test", "heard('ws://second.test/socket')");
        // A name that the rules say is not found, for a request and a socket.
        try page.expect("TypeError", "asked('http://gone.test/said')");
        try page.expect("error", "heard('ws://gone.test/socket')");
        // What a redirect names goes by the rules as well.
        try page.expect("second.test", "asked('http://second.test/away')");
        // A host that is left out goes where it always goes.
        const before = other.connections.load(.acquire);
        try page.expect(try page.format("localhost:{d}", .{port}), try page.format("asked('http://localhost:{d}/said')", .{port}));
        try std.testing.expectEqual(before, other.connections.load(.acquire));
        try page.go("http://second.test/page");
        try page.expect("http://second.test", "location.origin");
    }
}

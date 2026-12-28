//! What a client is told of a request that the public web may not make of this machine (Local Network Access 3.1.1; GitHub #1168, #2057): that
//! it was that, whether anybody listens there or not, and whoever listens there has no connection of it.
//!
//! The page comes through a proxy, so that it is the public web's (tests/html/parse2_local_network_test.zig, which has what the page is told).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const RefusingPort = @import("loopback_listener").RefusingPort;

const markup =
    \\<!doctype html><title>shop</title><body><script>
    \\const element = (name, url) => new Promise(done => { const e = document.createElement(name); e.onload = () => done('load'); e.onerror = () => done('error'); e.src = url; document.body.append(e); });
    \\const socket = url => new Promise(done => { const s = new WebSocket(url.replace('http', 'ws')); s.onclose = e => done('close ' + e.code); });
    \\</script>
;

const Scene = struct {
    /// This machine's, which the page may not reach, and the one that plays the web.
    machine: *events.Site = undefined,
    web: *events.Site = undefined,
    nobody: RefusingPort = undefined,
    fx: events.Fixture = .{},
    tab: Tab = undefined,
    routes: [3]events.Page = undefined,
    texts: std.heap.ArenaAllocator = .init(testing.allocator),

    fn start(self: *Scene) !void {
        const allocator = self.texts.allocator();
        errdefer self.texts.deinit();
        self.machine = try events.Site.start(testing.allocator, &.{ .{ "/a", "a", "Access-Control-Allow-Origin: *\r\n" }, .{ "/s", events.socket, "" } });
        errdefer self.machine.stop();
        self.nobody = try .hold();
        errdefer self.nobody.release();
        self.routes = .{
            .{ "http://shop.localhost/p", markup, "" },
            .{ "http://shop.localhost/favicon.ico", events.nothing, "" },
            .{ "http://shop.localhost/moved", "", try std.fmt.allocPrint(allocator, "Location: http://127.0.0.1:{d}/a\r\nAccess-Control-Allow-Origin: *\r\n", .{self.machine.listener.port()}) },
        };
        self.web = try events.Site.start(testing.allocator, &self.routes);
        errdefer self.web.stop();
        const proxy = try std.fmt.allocPrint(allocator, "http://127.0.0.1:{d}", .{self.web.listener.port()});
        try self.fx.start(.{ .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "127.0.0.1" } } }, &.{});
        errdefer self.fx.stop();
        self.tab = .first(&self.fx);
        for ([_][]const u8{ "Network.enable", "Log.enable" }) |method| _ = try self.tab.ok(method, .{});
        try self.tab.go("http://shop.localhost/p");
    }

    fn stop(self: *Scene) void {
        self.fx.stop();
        self.web.stop();
        self.nobody.release();
        self.machine.stop();
        self.texts.deinit();
    }

    /// `script`, with the address of `port` in it for BASE, comes to `answer`, and the client is told `lines` of it.
    fn expect(self: *Scene, port: u16, script: []const u8, answer: []const u8, lines: []const u8) !void {
        errdefer std.debug.print("after {s}\n", .{script});
        const arena = self.fx.arena_state.allocator();
        const base = try self.tab.format("http://127.0.0.1:{d}", .{port});
        const from = self.fx.rec.log.items.len;
        try self.tab.expect(answer, try std.mem.replaceOwned(u8, arena, script, "BASE", base));
        var out: std.ArrayList(u8) = .empty;
        for (from..self.fx.rec.log.items.len) |i| {
            const event = self.fx.rec.at(i);
            const method = cdp.stringAt(event, "method") orelse continue;
            if (std.mem.eql(u8, method, "Network.loadingFailed")) {
                try out.print(arena, "{s} failed '{s}'", .{ cdp.stringAt(event, "params.type").?, cdp.stringAt(event, "params.errorText").? });
                if (cdp.stringAt(event, "params.blockedReason")) |reason| try out.print(arena, " {s}", .{reason});
                if (cdp.stringAt(event, "params.corsErrorStatus.corsError")) |why| try out.print(arena, " {s}", .{why});
            } else if (std.mem.eql(u8, method, "Network.webSocketFrameError")) {
                try out.print(arena, "socket '{s}'", .{cdp.stringAt(event, "params.errorMessage").?});
            } else if (std.mem.eql(u8, method, "Log.entryAdded")) {
                try out.print(arena, "{s}: {s}", .{ cdp.stringAt(event, "params.entry.source").?, cdp.stringAt(event, "params.entry.text").? });
            } else continue;
            try out.append(arena, '\n');
        }
        try testing.expectEqualStrings(lines, try std.mem.replaceOwned(u8, arena, out.items, base, "BASE"));
    }
};

const failed = "net::ERR_BLOCKED_BY_LOCAL_NETWORK_ACCESS_CHECKS";
const logged = "network: Failed to load resource: " ++ failed ++ "\n";

test "a client is told that a request was one of the public web's for this machine, whether anybody is there or not" {
    var scene: Scene = .{};
    try scene.start();
    defer scene.stop();
    for ([_]u16{ scene.machine.listener.port(), scene.nobody.port() }) |port| {
        try scene.expect(port, "fetch('BASE/a').catch(e => e.name)", "TypeError", "Fetch failed '" ++ failed ++ "'\n" ++ logged);
        try scene.expect(port, "element('img', 'BASE/a')", "error", "Image failed '" ++ failed ++ "'\n" ++ logged);
        try scene.expect(port, "element('iframe', 'BASE/a')", "load", "Document failed '" ++ failed ++ "'\n");
        try scene.expect(port, "socket('BASE/s')", "close 1006", "socket 'Error in connection establishment: net::ERR_FAILED'\n");
    }
    // The web's server sends the request on to this machine's.
    try scene.expect(0, "fetch('/moved').catch(e => e.name)", "TypeError", "Fetch failed '" ++ failed ++ "'\n" ++ logged);
    try testing.expectEqualStrings("", scene.machine.asked.items);
    try testing.expectEqual(@as(u32, 0), scene.machine.connections.load(.acquire));
}

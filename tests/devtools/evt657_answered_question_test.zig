//! What a client is told of a request whose site or proxy asks for a password that the client gives (GitHub #1371): the request once and
//! its answer once, the page's own. Crane told of the 401 or the 407 as well, by `responseReceivedExtraInfo`, from which Puppeteer takes
//! the status and the headers of a response, so `page.goto()` after `page.authenticate()` gave a page of status 401 whose text was there.
//!
//! Chrome for Testing 160.0.8195.19 sends the lists that stand here (wpt-results/lanes/evt657/clients/auth-extra.txt). The answer of a
//! proxy to CONNECT is tests/devtools/evt657_proxy_tunnel_test.zig's.
const std = @import("std");
const testing = std.testing;
const io = testing.io;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const platform = @import("platform");

/// The page in the browser's process, and in one of its own (GitHub #691).
const forms: []const bool = if (platform.capabilities.page_processes == .unsupported) &.{false} else &.{ false, true };

/// A site at 127.0.0.1, and a proxy for every other: each asks once for a password, whatever that is.
const Asker = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    fn start(self: *Asker) !void {
        self.listener = try LoopbackListener.open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Asker) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn run(self: *Asker) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            serve(stream) catch {};
        }
    }

    fn serve(stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        const by_proxy = std.mem.startsWith(u8, head, "GET http://");
        const given = std.ascii.findIgnoreCase(head, if (by_proxy) "\r\nProxy-Authorization:" else "\r\nAuthorization:") != null;
        const status = if (given) "200 OK" else if (by_proxy) "407 Who?" else "401 Who?";
        const ask = if (given) "" else if (by_proxy) "Proxy-Authenticate: Basic realm=\"r\"\r\n" else "WWW-Authenticate: Basic realm=\"r\"\r\n";
        const body = if (given) "<!doctype html><title>in</title><link rel=icon href=data:,>" else "<!doctype html><title>out</title><link rel=icon href=data:,>";
        try writer.interface.print("HTTP/1.1 {s}\r\nContent-Type: text/html\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ status, ask, body.len, body });
        try writer.interface.flush();
    }
};

const told_methods = [_][]const u8{ "Network.requestWillBeSent", "Network.requestWillBeSentExtraInfo", "Fetch.authRequired", "Network.responseReceivedExtraInfo", "Network.responseReceived" };

/// What the session has heard of the page's request since `from`: each event's name, with its status. (The page asks for its icon too.)
fn heard(tab: Tab, from: usize, buffer: []u8) ![]const u8 {
    var out: std.Io.Writer = .fixed(buffer);
    var request: []const u8 = "";
    for (from..tab.fx.rec.log.items.len) |i| {
        const event = tab.fx.rec.at(i);
        const method = cdp.stringAt(event, "method") orelse continue;
        if (std.mem.startsWith(u8, method, "Network.")) {
            const id = cdp.stringAt(event, "params.requestId") orelse continue;
            if (request.len == 0) request = id;
            if (!std.mem.eql(u8, request, id)) continue;
        }
        for (told_methods) |told| if (std.mem.eql(u8, method, told)) {
            const status = cdp.at(event, "params.statusCode") orelse cdp.at(event, "params.response.status");
            try out.print("{s}{s}", .{ if (out.end == 0) "" else " ", method[std.mem.indexOfScalar(u8, method, '.').? + 1 ..] });
            if (status) |code| try out.print(" {d}", .{code.integer});
        };
    }
    return out.buffered();
}

/// Navigates to `url` and answers its one question with `answer`.
fn navigate(tab: Tab, url: []const u8, answer: []const u8) !usize {
    const from = tab.fx.rec.log.items.len;
    _ = try tab.fx.rec.send("Page.navigate", try tab.format("{f}", .{std.json.fmt(.{ .url = url }, .{})}), tab.session);
    const paused = tab.fx.rec.at(try tab.hears("Fetch.requestPaused", from, &.{}));
    _ = try tab.ok("Fetch.continueRequest", .{ .requestId = cdp.stringAt(paused, "params.requestId").? });
    const asked = tab.fx.rec.at(try tab.hears("Fetch.authRequired", from, &.{}));
    _ = try tab.ok("Fetch.continueWithAuth", .{ .requestId = cdp.stringAt(asked, "params.requestId").?, .authChallengeResponse = .{ .response = answer, .username = "u", .password = "p" } });
    _ = try tab.hears("Page.loadEventFired", from, &.{});
    return from;
}

test "evt657 answered question: a client that gives a password is told of one request and of the page's answer, a site's question or a proxy's" {
    var asker: Asker = undefined;
    try asker.start();
    defer asker.stop();
    var address: [64]u8 = undefined;
    const own = try std.fmt.bufPrint(&address, "http://127.0.0.1:{d}", .{asker.listener.port()});
    for ([_]bool{ false, true }) |by_proxy| for (forms) |own_processes| {
        errdefer std.debug.print("by a proxy: {}, in a process of its own: {}\n", .{ by_proxy, own_processes });
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(if (by_proxy) .{ .proxy = .{ .manual = .{ .http = own, .no_proxy = "" } } } else .{}, &.{});
        defer fx.stop();
        const tab: Tab = .first(&fx);
        inline for (.{ "Network.enable", "Page.enable" }) |method| _ = try tab.ok(method, .{});
        _ = try tab.ok("Fetch.enable", .{ .handleAuthRequests = true });
        var buffer: [512]u8 = undefined;
        const url = if (by_proxy) "http://site.test/" else try tab.format("{s}/", .{own});
        const from = try navigate(tab, url, "ProvideCredentials");
        try tab.expect("in", "document.title");
        try testing.expectEqualStrings("requestWillBeSent requestWillBeSentExtraInfo authRequired responseReceivedExtraInfo 200 responseReceived 200", try heard(tab, from, &buffer));
    };
}

test "evt657 answered question: a question that the client answers with none is told as the response that it is" {
    var asker: Asker = undefined;
    try asker.start();
    defer asker.stop();
    for (forms) |own_processes| {
        errdefer std.debug.print("in a process of its own: {}\n", .{own_processes});
        var fx: events.Fixture = .{ .own_processes = own_processes };
        try fx.start(.{}, &.{});
        defer fx.stop();
        const tab: Tab = .first(&fx);
        inline for (.{ "Network.enable", "Page.enable" }) |method| _ = try tab.ok(method, .{});
        _ = try tab.ok("Fetch.enable", .{ .handleAuthRequests = true });
        var buffer: [512]u8 = undefined;
        const from = try navigate(tab, try tab.format("http://127.0.0.1:{d}/", .{asker.listener.port()}), "CancelAuth");
        try tab.expect("out", "document.title");
        try testing.expectEqualStrings("requestWillBeSent requestWillBeSentExtraInfo authRequired responseReceivedExtraInfo 401 responseReceived 401", try heard(tab, from, &buffer));
    }
}

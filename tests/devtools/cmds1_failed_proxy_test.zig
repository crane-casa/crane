//! What a client is told where the proxy is at fault and not the site (GitHub #1738): Page.navigate and Network.loadingFailed name the proxy, for one that is there and does not connect to the site, and for one that is
//! not reached itself. And of a list of proxies the next one is asked behind a SOCKS proxy that failed, as behind an HTTP one.
//!
//! Chrome 160.0.8195.19, asked with 18 proxies: net::ERR_SOCKS_CONNECTION_FAILED for each code that SOCKS5 has, for a proxy that wants a password, for one that closes, and for one that is no SOCKS proxy;
//! net::ERR_PROXY_CONNECTION_FAILED for one that is down and for one whose name has no address, SOCKS or HTTP. Firefox 162: NS_ERROR_CONNECTION_REFUSED for a SOCKS proxy that is refused by the site,
//! NS_ERROR_PROXY_CONNECTION_REFUSED for one that is down.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const Fixture = fixture.Fixture;

/// A proxy that answers every connection with `answers`, a read before each: a SOCKS5 proxy that fails, or an HTTP one that has the page itself.
const Proxy = struct {
    listener: LoopbackListener,
    answers: []const []const u8,
    thread: std.Thread,

    fn start(self: *Proxy, answers: []const []const u8) !void {
        self.* = .{ .listener = try .open(.{}), .answers = answers, .thread = undefined };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, loop, .{self});
    }

    fn stop(self: *Proxy) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn loop(self: *Proxy) void {
        while (self.listener.accept()) |stream| {
            self.serve(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn serve(self: *Proxy, stream: std.Io.net.Stream) !void {
        var room: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &room);
        var writer = stream.writer(testing.io, &.{});
        for (self.answers) |answer| {
            try reader.interface.fillMore();
            reader.interface.toss(reader.interface.buffered().len);
            try writer.interface.writeAll(answer);
            try writer.interface.flush();
        }
        // Until the client has gone: what was written may be on its way.
        while (true) {
            reader.interface.fillMore() catch return;
            reader.interface.toss(reader.interface.buffered().len);
        }
    }
};

/// No password is wanted, and the site refused the connection.
const refuses: []const []const u8 = &.{ "\x05\x00", "\x05\x05\x00\x01\x00\x00\x00\x00\x00\x00" };
const wants_a_password: []const []const u8 = &.{"\x05\xFF"};
const has_the_page: []const []const u8 = &.{"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 38\r\nConnection: close\r\n\r\n<!doctype html><title>by proxy</title>"};

/// Go to `url` in a new context that goes by `proxies`: the error that Page.navigate and, of the document, Network.loadingFailed tell, "" for none; and the page's title.
fn expectNavigate(fx: *Fixture, proxies: []const u8, url: []const u8, expected: []const u8, title: []const u8) !void {
    errdefer std.debug.print("{s} by {s}\n", .{ url, proxies });
    var params: [320]u8 = undefined;
    const context = try fx.call("Target.createBrowserContext", try std.fmt.bufPrint(&params, "{{\"proxyServer\":\"{s}\"}}", .{proxies}), "");
    defer context.deinit();
    const target = try fx.call("Target.createTarget", try std.fmt.bufPrint(&params, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{cdp.stringAt(context.value, "result.browserContextId") orelse return error.NoContext}), "");
    defer target.deinit();
    const attached = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(target.value, "result.targetId") orelse return error.NoTarget}), "");
    defer attached.deinit();
    const session = cdp.stringAt(attached.value, "result.sessionId") orelse return error.NoSession;
    try fx.ok("Page.enable", "{}", session);
    try fx.ok("Network.enable", "{}", session);
    const answer = try fx.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{url}), session);
    defer answer.deinit();
    try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.errorText") orelse "");
    if (expected.len != 0) {
        const failed = try fx.awaitEvent("Network.loadingFailed", session, null);
        defer failed.deinit();
        try testing.expectEqualStrings(expected, cdp.stringAt(failed.value, "params.errorText") orelse "");
    }
    const loaded = try fx.awaitEvent("Page.loadEventFired", session, null);
    loaded.deinit();
    if (title.len != 0) {
        const said = try fx.call("Runtime.evaluate", "{\"expression\":\"document.title\"}", session);
        defer said.deinit();
        try testing.expectEqualStrings(title, cdp.stringAt(said.value, "result.result.value") orelse "");
    }
    // And again, where a name that has no address is known to have none: the same is told (GitHub #2403).
    const again = try fx.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{url}), session);
    defer again.deinit();
    try testing.expectEqualStrings(expected, cdp.stringAt(again.value, "result.errorText") orelse "");
}

const sites = [_][]const u8{ "http://site.test/", "https://site.test/" };

test "a SOCKS proxy that does not connect to the site is what failed" {
    var gpa: fixture.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    for ([_][]const []const u8{ refuses, wants_a_password }) |answers| {
        var proxy: Proxy = undefined;
        try proxy.start(answers);
        defer proxy.stop();
        var name: [64]u8 = undefined;
        for (sites) |site| try expectNavigate(&fx, try std.fmt.bufPrint(&name, "socks5://127.0.0.1:{d}", .{proxy.listener.port()}), site, "net::ERR_SOCKS_CONNECTION_FAILED", "");
    }
}

test "a proxy that is not reached is what failed: it is down, or its name has no address" {
    var gpa: fixture.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // (Nobody listens at port 1.)
    for ([_][]const u8{ "socks5://127.0.0.1:1", "http://127.0.0.1:1", "socks5://proxy.invalid:1080", "http://proxy.invalid:3128" }) |proxy| {
        for (sites) |site| try expectNavigate(&fx, proxy, site, "net::ERR_PROXY_CONNECTION_FAILED", "");
    }
}

test "a site that is not reached without a proxy is itself what failed" {
    var gpa: fixture.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    // (Port 4: nobody listens there either, and it is none of the ports that a page may not go to, as 1 is.)
    try expectNavigate(&fx, "direct://", "http://127.0.0.1:4/", "net::ERR_CONNECTION_REFUSED", "");
    try expectNavigate(&fx, "direct://", "http://site.invalid/", "net::ERR_NAME_NOT_RESOLVED", "");
}

test "behind a SOCKS proxy that failed the next proxy of the list is asked" {
    var gpa: fixture.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    var socks: Proxy = undefined;
    try socks.start(refuses);
    defer socks.stop();
    var next: Proxy = undefined;
    try next.start(has_the_page);
    defer next.stop();
    var list: [128]u8 = undefined;
    try expectNavigate(&fx, try std.fmt.bufPrint(&list, "http=socks5://127.0.0.1:{d},127.0.0.1:{d}", .{ socks.listener.port(), next.listener.port() }), "http://site.test/", "", "by proxy");
}

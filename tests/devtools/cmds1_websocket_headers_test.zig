//! What a client sets for a page's requests is in the opening handshake of its WebSockets too (GitHub #1706): Playwright's
//! `extraHTTPHeaders`, `userAgent` and `locale`, Puppeteer's setExtraHTTPHeaders() and setUserAgent(), which send
//! Network.setExtraHTTPHeaders and Emulation.setUserAgentOverride. A handshake had none of them: a server that asks for a token on its
//! socket refused it, and heard of another user agent than from the page.
//!
//! What Chrome for Testing 160.0.8195.19 sends for each of these is in wpt-results/lanes/cmds1/evidence/websocket/chrome160.txt; Firefox
//! 162 and WebKit 27.2 send all of it for a page's socket (evidence/names/websocket-head-all.txt). Of the headers that a page's script
//! may not set, each of the three has its own (evidence/websocket/forbidden-all.txt); here a socket has what a fetch() has.

const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/said", events.echo, "" },
    // A worker opens the socket itself, or has a worker of its own do it.
    .{ "/worker.js", "onmessage = e => { const [address, nested] = e.data; if (nested) { const w = new Worker('/worker.js'); w.onmessage = m => postMessage(m.data); w.postMessage([address]) } else new WebSocket(address).onmessage = m => postMessage(m.data) }", "Content-Type: text/javascript\r\n" },
    .{ "/shared.js", "onconnect = e => { const port = e.ports[0]; port.onmessage = m => new WebSocket(m.data).onmessage = said => port.postMessage(said.data) }", "Content-Type: text/javascript\r\n" },
};

/// A WebSocket server that says to each client the head that it has sent, and closes.
const Peer = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    fn start(self: *Peer) !void {
        self.listener = try .open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Peer) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn run(self: *Peer) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            serve(stream) catch {};
        }
    }

    fn serve(stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [4096]u8 = undefined;
        var writer = stream.writer(io, &output);
        const end = "\r\n\r\n";
        while (std.mem.indexOf(u8, reader.interface.buffered(), end) == null) try reader.interface.fillMore();
        const head = try reader.interface.take(std.mem.indexOf(u8, reader.interface.buffered(), end).? + end.len);
        // RFC 6455 4.2.2, step 5.4.
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(events.header(head, "Sec-WebSocket-Key") orelse return);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        try writer.interface.print("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{std.base64.standard.Encoder.encode(&encoded, &digest)});
        // One text frame, 5.2.
        try writer.interface.writeAll(&.{ 0x81, 126 });
        try writer.interface.writeInt(u16, @intCast(head.len), .big);
        try writer.interface.writeAll(head);
        try writer.interface.flush();
    }
};

/// Who opens the socket, as an expression that comes to the head that the server hears.
const Opener = enum {
    page,
    frame,
    worker,
    nested,
    shared,

    fn expression(self: Opener) []const u8 {
        return switch (self) {
            .page => "new Promise(r => new WebSocket('{s}').onmessage = e => r(e.data))",
            .frame => "new Promise(r => {{ const f = document.createElement('iframe'); f.onload = () => new f.contentWindow.WebSocket('{s}').onmessage = e => r(e.data); document.body.append(f) }})",
            .worker => "new Promise(r => {{ const w = new Worker('/worker.js'); w.onmessage = e => r(e.data); w.postMessage(['{s}']) }})",
            .nested => "new Promise(r => {{ const w = new Worker('/worker.js'); w.onmessage = e => r(e.data); w.postMessage(['{s}', true]) }})",
            .shared => "new Promise(r => {{ const w = new SharedWorker('/shared.js'); w.port.onmessage = e => r(e.data); w.port.postMessage('{s}') }})",
        };
    }
};

const Scene = struct {
    fx: events.Fixture = .{},
    peer: Peer = undefined,
    page: Tab = undefined,

    fn start(self: *Scene) !void {
        try self.peer.start();
        errdefer self.peer.stop();
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.page = .first(&self.fx);
        _ = try self.page.ok("Network.enable", .{});
        try self.page.go("/page");
    }

    fn stop(self: *Scene) void {
        self.fx.stop();
        self.peer.stop();
    }

    /// The head of the handshake that `opener` makes.
    fn heard(self: *Scene, opener: Opener) ![]const u8 {
        const address = try self.page.format("ws://127.0.0.1:{d}/", .{self.peer.listener.port()});
        return switch (opener) {
            inline else => |which| self.page.says(try self.page.format(comptime which.expression(), .{address})),
        };
    }

    fn expect(self: *Scene, opener: Opener, expected: []const Row) !void {
        try expectIn(@tagName(opener), try self.heard(opener), expected);
    }
};

const Row = struct { []const u8, ?[]const u8 };

/// The request `head`, `whose`, has each header of `expected` once; null: none of that name.
fn expectIn(whose: []const u8, head: []const u8, expected: []const Row) !void {
    errdefer std.debug.print("{s}\n", .{whose});
    for (expected) |row| try events.expectHeader(head, row[0], row[1]);
}

const headers = "Network.setExtraHTTPHeaders";
const user_agent = "Emulation.setUserAgentOverride";

test "a WebSocket of a page, of its frame and of its workers opens with the headers, the user agent and the languages that a client gave the page" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        scene.fx.own_processes = in_own_process;
        try scene.start();
        defer scene.stop();
        const own = events.header(try scene.heard(.page), "User-Agent").?;
        _ = try scene.page.ok(headers, .{ .headers = .{ .@"X-Test" = "yes", .Authorization = "Bearer t0ken" } });
        _ = try scene.page.ok(user_agent, .{ .userAgent = "Agent/1", .acceptLanguage = "pt-BR,pt" });
        for ([_]Opener{ .page, .frame, .worker, .nested }) |opener| try scene.expect(opener, &.{
            .{ "X-Test", "yes" },
            .{ "Authorization", "Bearer t0ken" },
            .{ "User-Agent", "Agent/1" },
            .{ "Accept-Language", "pt-BR,pt;q=0.9" },
            .{ "Upgrade", "websocket" },
        });
        // It belongs to no page.
        try scene.expect(.shared, &.{ .{ "X-Test", null }, .{ "Authorization", null }, .{ "User-Agent", own }, .{ "Accept-Language", "en-US,en;q=0.9" } });

        // What is taken back is gone from the next socket.
        _ = try scene.page.ok(headers, .{ .headers = struct {}{} });
        _ = try scene.page.ok(user_agent, .{ .userAgent = "" });
        try scene.expect(.page, &.{ .{ "X-Test", null }, .{ "Authorization", null }, .{ "User-Agent", own }, .{ "Accept-Language", "en-US,en;q=0.9" } });
    }
}

test "a client's headers are in a WebSocket's handshake as they are in a fetch() of the page's, the server's address, the origin and the cookies too" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        scene.fx.own_processes = in_own_process;
        try scene.start();
        defer scene.stop();
        _ = try scene.page.says("document.cookie = 'jar=1'");
        try scene.expect(.page, &.{ .{ "Cookie", "jar=1" }, .{ "Origin", scene.fx.origin }, .{ "Referer", null } });
        _ = try scene.page.ok(headers, .{
            .headers = .{
                .@"User-Agent" = "Extra/1",
                .@"accept-language" = "xx",
                .@"Cache-Control" = "max-age=0",
                .Accept = "text/x",
                .Host = "other.test",
                .Origin = "http://other.test",
                .Cookie = "mine=2",
                .Referer = "http://other.test/page",
                .@"Sec-Test" = "a",
                .@"Proxy-Test" = "b",
                .@"Sec-Fetch-Mode" = "navigate",
                .@"Sec-Fetch-Dest" = "document",
                .@"Proxy-Authorization" = "Basic x",
            },
        });
        const given = [_]Row{
            .{ "User-Agent", "Extra/1" },
            .{ "Accept-Language", "xx" },
            .{ "Cache-Control", "max-age=0" },
            .{ "Accept", "text/x" },
            .{ "Host", "other.test" },
            .{ "Origin", "http://other.test" },
            // In the place of the jar's, not beside them.
            .{ "Cookie", "mine=2" },
            .{ "Referer", "http://other.test/page" },
            .{ "Sec-Test", "a" },
            .{ "Proxy-Test", "b" },
            // What the browser says of each request, and what is for a proxy alone (RFC 9110 11.7.2).
            .{ "Sec-Fetch-Dest", "empty" },
            .{ "Proxy-Authorization", null },
        };
        try expectIn("a fetch()", try scene.page.says("fetch('/said').then(answer => answer.text())"), &(given ++ [_]Row{.{ "Sec-Fetch-Mode", "cors" }}));
        for ([_]Opener{ .page, .worker }) |opener| try scene.expect(opener, &(given ++ [_]Row{.{ "Sec-Fetch-Mode", "websocket" }}));
    }
}

test "what a WebSocket's handshake is made of is not a client's to say, and the page's console names what was left out" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        scene.fx.own_processes = in_own_process;
        try scene.start();
        defer scene.stop();
        _ = try scene.page.ok("Log.enable", .{});
        _ = try scene.page.ok(headers, .{ .headers = .{ .@"X-Test" = "yes" } });
        const before = scene.fx.rec.log.items.len;
        try scene.expect(.page, &.{.{ "X-Test", "yes" }});
        _ = try scene.page.ok(headers, .{
            .headers = .{
                .@"X-Test" = "yes",
                .connection = "close",
                .Upgrade = "h2c",
                .@"Content-Length" = "3",
                .@"Transfer-Encoding" = "chunked",
                // The server answers with the key that it has heard, and the browser asks for its own.
                .@"Sec-WebSocket-Key" = "AAAAAAAAAAAAAAAAAAAAAA==",
                .@"Sec-WebSocket-Version" = "8",
                .@"Sec-WebSocket-Protocol" = "chat",
            },
        });
        for (0..2) |_| try scene.expect(.page, &.{
            .{ "X-Test", "yes" },
            .{ "Connection", "Upgrade" },
            .{ "Upgrade", "websocket" },
            .{ "Content-Length", null },
            .{ "Transfer-Encoding", null },
            .{ "Sec-WebSocket-Version", "13" },
            .{ "Sec-WebSocket-Protocol", null },
        });
        // Once for each socket that lost some, and not a word of the first one, which lost none.
        var from = before;
        for (0..2) |_| {
            from = try scene.page.hears("Log.entryAdded", from, &.{}) + 1;
            const entry = cdp.at(scene.fx.rec.at(from - 1), "params.entry").?;
            try testing.expectEqualStrings("warning", cdp.stringAt(entry, "level").?);
            try testing.expectEqualStrings(try scene.page.format("WebSocket connection to 'ws://127.0.0.1:{d}/': a handshake has its own connection, Upgrade, Content-Length, Transfer-Encoding, Sec-WebSocket-Key, Sec-WebSocket-Version, Sec-WebSocket-Protocol. The client's were left out.", .{scene.peer.listener.port()}), cdp.stringAt(entry, "text").?);
        }
        try testing.expectEqual(2, scene.fx.rec.countEvents("Log.entryAdded", scene.page.session, before, &.{}));
    }
}

test "a client is told of its own headers in the handshake as they were sent" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var scene: Scene = .{};
        scene.fx.own_processes = in_own_process;
        try scene.start();
        defer scene.stop();
        _ = try scene.page.ok(headers, .{ .headers = .{ .@"X-Test" = "yes" } });
        const from = scene.fx.rec.log.items.len;
        _ = try scene.heard(.page);
        const told = scene.fx.rec.at(try scene.page.hears("Network.webSocketWillSendHandshakeRequest", from, &.{}));
        try testing.expectEqualStrings("yes", cdp.at(told, "params.request.headers.X-Test").?.string);
    }
}

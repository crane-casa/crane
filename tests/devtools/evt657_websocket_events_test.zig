//! What a DevTools client hears of a WebSocket (GitHub #1300): the Network domain's seven webSocket events, on the page's session
//! for a page's and on the worker's for a worker's. Playwright's `page.on('websocket')` and its HAR, Puppeteer's CDP sessions and
//! the Network panel are made of them, and Crane told none.
//!
//! What Chrome 160.0.8195.19 tells in these scenes is in wpt-results/lanes/evt657/clients/websocket-events-chrome.txt: each message
//! once and whole, in the order in which the page sends and hears them; no ping, no pong and no Close frame; an error's words; and
//! the end, whichever side made it.

const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const loopback = @import("loopback_listener");
const LoopbackListener = loopback.LoopbackListener;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

/// A WebSocket server for one connection after another. It says `hello`, and answers what it is told: `frag` with a message in two
/// frames and a ping between them, `bin` with a binary one, `bye` with a Close frame, `cut` with nothing more at all, `bad` with
/// a text that is no UTF-8, and anything else with the same. `/refused` it answers 403.
const Peer = struct {
    listener: LoopbackListener,
    thread: std.Thread,

    fn start(self: *Peer) !void {
        self.listener = try LoopbackListener.open(.{});
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    /// The Browser has gone, and its sockets with it.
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
        var output: [512]u8 = undefined;
        var writer = stream.writer(io, &output);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = try reader.interface.take(std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n").? + 4);
        if (std.mem.startsWith(u8, head, "GET /refused ")) {
            try writer.interface.writeAll("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return writer.interface.flush();
        }
        const key = field(head, "Sec-WebSocket-Key") orelse return;
        // RFC 6455 4.2.2, step 5.4.
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(key);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        const accept = std.base64.standard.Encoder.encode(&encoded, &digest);
        try writer.interface.print("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nX-Of-Server: one\r\n{s}Sec-WebSocket-Accept: {s}\r\n\r\n", .{ if (field(head, "Sec-WebSocket-Protocol") != null) "Sec-WebSocket-Protocol: a\r\n" else "", accept });
        try say(&writer.interface, 0x81, "hello");
        while (true) {
            var first: [6]u8 = undefined;
            try reader.interface.readSliceAll(&first);
            var room: [125]u8 = undefined;
            const said = room[0 .. first[1] & 0x7f];
            try reader.interface.readSliceAll(said);
            for (said, 0..) |*byte, i| byte.* ^= first[2 + i % 4];
            if (first[0] & 0xf == 8) return say(&writer.interface, 0x88, said);
            if (std.mem.eql(u8, said, "bye")) return say(&writer.interface, 0x88, "\x0f\xa0done");
            if (std.mem.eql(u8, said, "cut")) return;
            if (std.mem.eql(u8, said, "bad")) {
                try say(&writer.interface, 0x81, "\xff\xfe");
            } else if (std.mem.eql(u8, said, "frag")) {
                try say(&writer.interface, 0x01, "one ");
                try say(&writer.interface, 0x89, "ping");
                try say(&writer.interface, 0x80, "two");
            } else if (std.mem.eql(u8, said, "bin")) {
                try say(&writer.interface, 0x82, "\x00\x01\xfe\xff");
            } else if (first[0] & 0xf == 1 or first[0] & 0xf == 2) try say(&writer.interface, first[0], said);
        }
    }

    fn say(writer: *std.Io.Writer, first: u8, payload: []const u8) !void {
        try writer.writeAll(&.{ first, @intCast(payload.len) });
        try writer.writeAll(payload);
        try writer.flush();
    }

    fn field(head: []const u8, name: []const u8) ?[]const u8 {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(line[0..colon], name)) return std.mem.trim(u8, line[colon + 1 ..], " ");
        }
        return null;
    }
};

const Scene = struct {
    name: []const u8,
    path: []const u8 = "/s",
    /// What the client says, one after each message that it hears; then it closes, 3001 `over`.
    says: []const u8 = "",
    protocols: []const u8 = "",
    /// How the close event says it ended.
    closes: []const u8,
    /// Between the two events that say it was made and that its handshake was answered, and its end.
    talk: []const u8 = "",
    answered: bool = true,
};

const scenes = [_]Scene{
    .{
        .name = "a talk",
        .says = "'ab', 'BIN', 'frag', 'bin'",
        .protocols = "'a', 'b'",
        .closes = "3001,over,true",
        .talk = "received 1 hello\nsent 1 ab\nreceived 1 ab\nsent 2 AQII\nreceived 2 AQII\nsent 1 frag\nreceived 1 one two\nsent 1 bin\nreceived 2 AAH+/w==\n",
    },
    .{ .name = "the server closes", .says = "'bye'", .closes = "4000,done,true", .talk = "received 1 hello\nsent 1 bye\n" },
    .{ .name = "the connection is cut", .says = "'cut'", .closes = "1006,,false", .talk = "received 1 hello\nsent 1 cut\n" },
    .{ .name = "a bad text", .says = "'bad'", .closes = "1006,,false", .talk = "received 1 hello\nsent 1 bad\nerror Could not decode a text frame as UTF-8.\n" },
    .{ .name = "a refused handshake", .path = "/refused", .closes = "1006,,false", .talk = "error Error during WebSocket handshake: Unexpected response code: 403\n", .answered = false },
};

const talk =
    \\(port, path, says, protocols) => new Promise((done) => {
    \\  const s = new WebSocket(`ws://127.0.0.1:${port}${path}`, protocols); s.binaryType = 'arraybuffer';
    \\  s.onmessage = () => { const m = says.shift(); if (m === undefined) s.close(3001, 'over'); else s.send(m === 'BIN' ? new Uint8Array([1, 2, 8]) : m); };
    \\  s.onclose = (e) => done([e.code, e.reason, e.wasClean].join());
    \\})
;

/// Runs `source` on `session`, a promise of a text, and compares that.
fn expectOn(fx: *Fixture, session: []const u8, source: []const u8, expected: []const u8) !void {
    const params = try std.fmt.allocPrint(fx.allocator, "{f}", .{std.json.fmt(.{ .expression = source, .awaitPromise = true, .returnByValue = true }, .{})});
    defer fx.allocator.free(params);
    const answer = try fx.call("Runtime.evaluate", params, session);
    defer answer.deinit();
    try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse return error.NoAnswer);
}

/// What `session` heard of WebSockets up to the next end of one, a line for each event, all of one socket. `head`: the handshake's
/// events, OWNED by the caller.
const Heard = struct {
    allocator: std.mem.Allocator,
    lines: std.ArrayList(u8) = .empty,
    id: [64]u8 = undefined,
    id_len: usize = 0,
    asked: ?std.json.Parsed(std.json.Value) = null,
    answered: ?std.json.Parsed(std.json.Value) = null,

    fn deinit(self: *Heard) void {
        self.lines.deinit(self.allocator);
        if (self.asked) |event| event.deinit();
        if (self.answered) |event| event.deinit();
    }

    fn untilClosed(self: *Heard, fx: *Fixture, session: []const u8) !void {
        while (true) {
            const event = try fx.awaitFirstOf(&.{
                "Network.webSocketCreated",       "Network.webSocketWillSendHandshakeRequest", "Network.webSocketHandshakeResponseReceived", "Network.webSocketFrameSent",
                "Network.webSocketFrameReceived", "Network.webSocketFrameError",               "Network.webSocketClosed",
            }, session, null);
            var keep = false;
            defer if (!keep) event.deinit();
            const what = cdp.stringAt(event.value, "method").?["Network.webSocket".len..];
            const id = cdp.stringAt(event.value, "params.requestId") orelse return error.NoRequestId;
            if (self.id_len == 0) {
                @memcpy(self.id[0..id.len], id);
                self.id_len = id.len;
            }
            try testing.expectEqualStrings(self.id[0..self.id_len], id);
            if (std.mem.eql(u8, what, "Created")) {
                try self.line("created {s} by {s}\n", .{ cdp.stringAt(event.value, "params.url").?, cdp.stringAt(event.value, "params.initiator.type").? });
            } else if (std.mem.eql(u8, what, "WillSendHandshakeRequest")) {
                try testing.expect(cdp.at(event.value, "params.wallTime") != null);
                try self.line("asked\n", .{});
                self.asked = event;
                keep = true;
            } else if (std.mem.eql(u8, what, "HandshakeResponseReceived")) {
                try self.line("answered {d} {s}\n", .{ cdp.at(event.value, "params.response.status").?.integer, cdp.stringAt(event.value, "params.response.statusText").? });
                self.answered = event;
                keep = true;
            } else if (std.mem.eql(u8, what, "FrameSent") or std.mem.eql(u8, what, "FrameReceived")) {
                const sent = what.len == "FrameSent".len;
                // The client masks what it sends, and the server nothing (RFC 6455 5.1).
                try testing.expectEqual(sent, cdp.at(event.value, "params.response.mask").?.bool);
                try self.line("{s} {f} {s}\n", .{ if (sent) "sent" else "received", std.json.fmt(cdp.at(event.value, "params.response.opcode").?, .{}), cdp.stringAt(event.value, "params.response.payloadData").? });
            } else if (std.mem.eql(u8, what, "FrameError")) {
                try self.line("error {s}\n", .{cdp.stringAt(event.value, "params.errorMessage").?});
            } else {
                try self.line("closed", .{});
                return;
            }
        }
    }

    fn line(self: *Heard, comptime format: []const u8, args: anytype) !void {
        try self.lines.print(self.allocator, format, args);
    }
};

fn expectScene(fx: *Fixture, session: []const u8, port: u16, scene: Scene) !void {
    errdefer std.debug.print("{s}\n", .{scene.name});
    const source = try std.fmt.allocPrint(fx.allocator, "({s})({d}, '{s}', [{s}], [{s}])", .{ talk, port, scene.path, scene.says, scene.protocols });
    defer fx.allocator.free(source);
    try expectOn(fx, session, source, scene.closes);
    var heard: Heard = .{ .allocator = fx.allocator };
    defer heard.deinit();
    try heard.untilClosed(fx, session);
    const expected = try std.fmt.allocPrint(fx.allocator, "created ws://127.0.0.1:{d}{s} by script\nasked\n{s}{s}closed", .{ port, scene.path, if (scene.answered) "answered 101 Switching Protocols\n" else "", scene.talk });
    defer fx.allocator.free(expected);
    try testing.expectEqualStrings(expected, heard.lines.items);

    var buffer: [64]u8 = undefined;
    const host = try std.fmt.bufPrint(&buffer, "127.0.0.1:{d}", .{port});
    const asked = cdp.at(heard.asked.?.value, "params.request.headers").?;
    try testing.expectEqualStrings(host, cdp.stringAt(asked, "Host").?);
    try testing.expectEqualStrings("websocket", cdp.stringAt(asked, "Upgrade").?);
    try testing.expectEqualStrings("13", cdp.stringAt(asked, "Sec-WebSocket-Version").?);
    try testing.expectEqual(@as(usize, 24), cdp.stringAt(asked, "Sec-WebSocket-Key").?.len);
    try testing.expect(cdp.stringAt(asked, "User-Agent").?.len != 0);
    try testing.expect(std.mem.startsWith(u8, cdp.stringAt(asked, "Origin").?, "http://127.0.0.1:"));
    if (scene.protocols.len != 0) try testing.expectEqualStrings("a, b", cdp.stringAt(asked, "Sec-WebSocket-Protocol").?);
    if (!scene.answered) return;
    const response = cdp.at(heard.answered.?.value, "params.response").?;
    try testing.expectEqualStrings("one", cdp.stringAt(response, "headers.X-Of-Server").?);
    if (scene.protocols.len != 0) try testing.expectEqualStrings("a", cdp.stringAt(response, "headers.Sec-WebSocket-Protocol").?);
    try testing.expectEqualStrings(cdp.stringAt(asked, "Sec-WebSocket-Key").?, cdp.stringAt(response, "requestHeaders.Sec-WebSocket-Key").?);
    // The two heads as they were on the wire.
    const text = cdp.stringAt(response, "headersText").?;
    try testing.expect(std.mem.startsWith(u8, text, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n") and std.mem.endsWith(u8, text, "\r\n\r\n"));
    const request = cdp.stringAt(response, "requestHeadersText").?;
    try testing.expect(std.mem.startsWith(u8, request, "GET /s HTTP/1.1\r\nHost: ") and std.mem.endsWith(u8, request, "\r\n\r\n"));
}

test "a page's session hears of each WebSocket: that it is made, its handshake, each message that goes and comes, what fails, its end" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var peer: Peer = undefined;
    try peer.start();
    defer peer.stop();
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    for (scenes) |scene| try expectScene(&fx, fx.page_session, peer.listener.port(), scene);
}

test "a worker's session hears of the worker's WebSockets, and the page's does not" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var peer: Peer = undefined;
    try peer.start();
    defer peer.stop();
    var fx = try Fixture.open(gpa.allocator(), .{ .page_auto_attach = false });
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    fx.allocator.free(try fx.evaluate("window.w = new Worker('/dw.js'); 0"));
    const attached = try fx.awaitEvent("Target.attachedToTarget", fx.page_session, "worker");
    defer attached.deinit();
    var buffer: [64]u8 = undefined;
    const session = fixture.sessionOf(attached.value, &buffer);
    try fx.ok("Network.enable", "{}", session);
    for (scenes) |scene| try expectScene(&fx, session, peer.listener.port(), scene);
    for (fx.client.?.queued.items) |text| try testing.expect(!std.mem.startsWith(u8, text, "{\"method\":\"Network.webSocket"));
}

test "a WebSocket that cannot connect says why" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    try fx.ok("Network.enable", "{}", fx.page_session);
    const refusing = try loopback.RefusingPort.hold();
    defer refusing.release();
    for ([_]struct { port: u16, says: []const u8 }{
        .{ .port = 9, .says = "net::ERR_UNSAFE_PORT" },
        .{ .port = refusing.port(), .says = "net::ERR_CONNECTION_REFUSED" },
    }) |case| {
        const source = try std.fmt.allocPrint(fx.allocator, "({s})({d}, '/', [], [])", .{ talk, case.port });
        defer fx.allocator.free(source);
        try expectOn(&fx, fx.page_session, source, "1006,,false");
        var heard: Heard = .{ .allocator = fx.allocator };
        defer heard.deinit();
        try heard.untilClosed(&fx, fx.page_session);
        const expected = try std.fmt.allocPrint(fx.allocator, "created ws://127.0.0.1:{d}/ by script\nerror Error in connection establishment: {s}\nclosed", .{ case.port, case.says });
        defer fx.allocator.free(expected);
        try testing.expectEqualStrings(expected, heard.lines.items);
    }
}

test "a client that comes later hears of the WebSockets that are open from then on" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var peer: Peer = undefined;
    try peer.start();
    defer peer.stop();
    var fx = try Fixture.open(gpa.allocator(), .{});
    defer fx.close();
    const source = try std.fmt.allocPrint(fx.allocator, "new Promise((done) => {{ window.s = new WebSocket('ws://127.0.0.1:{d}/s'); s.onmessage = (e) => done(e.data); }})", .{peer.listener.port()});
    defer fx.allocator.free(source);
    try expectOn(&fx, fx.page_session, source, "hello");
    try fx.ok("Network.enable", "{}", fx.page_session);
    try expectOn(&fx, fx.page_session, "new Promise((done) => { s.onmessage = (e) => { s.close(); s.onclose = () => done(e.data); }; s.send('late'); })", "late");
    var heard: Heard = .{ .allocator = fx.allocator };
    defer heard.deinit();
    try heard.untilClosed(&fx, fx.page_session);
    try testing.expectEqualStrings("sent 1 late\nreceived 1 late\nclosed", heard.lines.items);
}

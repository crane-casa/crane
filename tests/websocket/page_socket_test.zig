//! A WebSocket of a page's process: its connection is the browser's, which speaks the protocol with the server, and what crosses is frames (src/fetch/network/sockets.zig;
//! GitHub #691). The page's connection (src/websocket/connection.zig) is the one that it is in one process.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const give_up = @import("give_up");
const ipc = @import("ipc");
const network = @import("fetch").network;
const websocket = @import("websocket");
const messages = network.messages;
const rig_file = @import("page_network_rig");
const Rig = rig_file.Rig;
const Connection = websocket.WebSocketConnection;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// A server for one connection after the other: answers the handshake once it may, gives every data frame back as it came, and a Close with its own code. It reads no frame while
/// `is_deaf`, and sends `greeting` first. One that `leaves` says goodbye behind that, and waits for no answer.
const Peer = struct {
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    may_answer: std.atomic.Value(bool) = .init(true),
    refuses: bool = false,
    is_deaf: std.atomic.Value(bool) = .init(false),
    /// So many text frames of `greeting_len` bytes, as soon as it is open.
    greetings: usize = 0,
    greeting_len: usize = 0,
    leaves: bool = false,
    handshakes: std.atomic.Value(u32) = .init(0),
    ended: std.atomic.Value(u32) = .init(0),
    head: [2048]u8 = undefined,
    head_len: std.atomic.Value(usize) = .init(0),
    /// The last text frame, and the code of the last Close: to be read once `ended` says that a connection is over.
    last_text: [32]u8 = undefined,
    last_text_len: usize = 0,
    last_code: u16 = 0,

    fn start(self: *Peer) !void {
        self.listener = try LoopbackListener.open(.{});
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Peer) void {
        self.is_deaf.store(false, .release);
        self.may_answer.store(true, .release);
        self.listener.stop();
        if (self.thread) |thread| thread.join();
        self.listener.close();
    }

    fn url(self: *Peer, buffer: []u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "ws://127.0.0.1:{d}/room", .{self.listener.port()});
    }

    fn serve(self: *Peer) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(io);
            self.answer(stream) catch {};
            _ = self.ended.fetchAdd(1, .release);
        }
    }

    fn pause(self: *Peer, flag: *std.atomic.Value(bool), wanted: bool) void {
        _ = self;
        const deadline: give_up.Deadline = .default();
        while (flag.load(.acquire) != wanted and deadline.on("the test to go on")) std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
    }

    fn answer(self: *Peer, stream: std.Io.net.Stream) !void {
        var input: [64 * 1024]u8 = undefined;
        var reader = stream.reader(io, &input);
        const in = &reader.interface;
        while (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n") == null) try in.fillMore();
        const head = try in.take(std.mem.indexOf(u8, in.buffered(), "\r\n\r\n").? + 4);
        @memcpy(self.head[0..head.len], head);
        self.head_len.store(head.len, .release);
        _ = self.handshakes.fetchAdd(1, .release);
        self.pause(&self.may_answer, true);
        var output: [16 * 1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        const out = &writer.interface;
        if (self.refuses) {
            try out.writeAll("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nX-Why: no\r\n\r\n");
            return out.flush();
        }
        const said = self.head[0..head.len];
        const key_at = std.mem.indexOf(u8, said, "Sec-WebSocket-Key: ").? + "Sec-WebSocket-Key: ".len;
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(said[key_at..][0..24]);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        try out.print("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSet-Cookie: seen=1; HttpOnly\r\nSec-WebSocket-Accept: {s}\r\nSec-WebSocket-Protocol: chat\r\n\r\n", .{std.base64.standard.Encoder.encode(&encoded, &digest)});
        for (0..self.greetings) |_| {
            try writeHead(out, 1, self.greeting_len);
            try out.splatByteAll('g', self.greeting_len);
        }
        if (self.leaves) {
            try writeHead(out, 8, 6);
            try out.writeAll("\x0f\xa0done");
            return out.flush();
        }
        try out.flush();
        while (true) {
            self.pause(&self.is_deaf, false);
            const first = try in.takeByte();
            const second = try in.takeByte();
            const length: usize = switch (second & 0x7F) {
                126 => try in.takeInt(u16, .big),
                127 => @intCast(try in.takeInt(u64, .big)),
                else => |short| short,
            };
            const mask = (try in.take(4))[0..4].*;
            const payload = try testing.allocator.alloc(u8, length);
            defer testing.allocator.free(payload);
            try in.readSliceAll(payload);
            for (payload, 0..) |*byte, i| byte.* ^= mask[i % 4];
            if (first & 0xF == 1 and length <= self.last_text.len) {
                @memcpy(self.last_text[0..length], payload);
                self.last_text_len = length;
            }
            if (first & 0xF == 8 and length >= 2) self.last_code = std.mem.readInt(u16, payload[0..2], .big);
            try writeHead(out, @intCast(first & 0xF), length);
            try out.writeAll(payload);
            try out.flush();
            if (first & 0xF == 8) return;
        }
    }

    fn writeHead(out: *std.Io.Writer, opcode: u8, length: usize) !void {
        try out.writeByte(0x80 | opcode);
        if (length < 126) return out.writeByte(@intCast(length));
        if (length <= std.math.maxInt(u16)) {
            try out.writeByte(126);
            return out.writeInt(u16, @intCast(length), .big);
        }
        try out.writeByte(127);
        try out.writeInt(u64, length, .big);
    }
};

/// The page's turns, until `reached`.
fn until(what: []const u8, context: anytype, comptime reached: fn (@TypeOf(context)) anyerror!bool) !void {
    const deadline: give_up.Deadline = .default();
    while (!try reached(context)) {
        if (!deadline.on(what)) return error.TimedOut;
        std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
    }
}

fn isOpen(connection: *Connection) !bool {
    return connection.pollConnect();
}

/// A page's connection to `peer`, open.
fn opened(rig: *Rig, peer: *Peer) !*Connection {
    var buffer: [64]u8 = undefined;
    const connection = try Connection.init(testing.allocator, try peer.url(&buffer));
    errdefer connection.deinit();
    try connection.startConnect(.{ .network = &rig.page, .cookie_jar = &rig.no_jar, .origin = "http://127.0.0.1", .protocols = &.{"chat"} });
    try until("the connection", connection, isOpen);
    return connection;
}

const Received = struct {
    connection: *Connection,
    scratch: [4096]u8 = undefined,
    message: ?Connection.ReceivedMessage = null,

    fn next(self: *Received) !Connection.ReceivedMessage {
        self.message = null;
        try until("a message", self, came);
        return self.message.?;
    }

    fn came(self: *Received) !bool {
        self.connection.flush();
        self.message = try self.connection.receive(&self.scratch);
        return self.message != null;
    }
};

fn isClosed(connection: *Connection) !bool {
    connection.flush();
    var scratch: [4096]u8 = undefined;
    _ = try connection.receive(&scratch);
    return connection.closed;
}

fn noneOpen(relay: *network.NetworkRelay) !bool {
    return relay.socketsOpen() == 0;
}

test "messages of every length go to the server and come back whole, in their order, and the close is a clean one" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{ .user_agent = "Test/1" });
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    try testing.expectEqualStrings("chat", connection.protocol.?);
    const head = peer.head[0..peer.head_len.load(.acquire)];
    for ([_][]const u8{ "GET /room HTTP/1.1\r\n", "Origin: http://127.0.0.1\r\n", "Sec-WebSocket-Protocol: chat\r\n" }) |line| try testing.expect(std.mem.indexOf(u8, head, line) != null);

    const lengths = [_]usize{ 0, 1, 125, 126, 65_535, 65_536, 256 * 1024, 256 * 1024 + 1, 3_000_000, 5 };
    const text = try testing.allocator.alloc(u8, 3_000_000);
    defer testing.allocator.free(text);
    for (text, 0..) |*byte, i| byte.* = 'a' + @as(u8, @intCast((i / 7 + i) % 26));
    for (lengths, 0..) |length, i| try connection.send(if (i % 2 == 0) .text else .binary, text[0..length]);
    var received: Received = .{ .connection = connection };
    for (lengths, 0..) |length, i| {
        const message = try received.next();
        try testing.expectEqual(i % 2 == 0, message.is_text);
        try testing.expectEqualSlices(u8, text[0..length], message.data);
    }
    try testing.expectEqual(0, connection.bufferedAmount());
    try connection.close(3001, "done");
    try until("the close", connection, isClosed);
    try testing.expect(connection.close_was_clean);
    try testing.expectEqual(3001, connection.close_code.?);
    // The handshake's cookie is the browser's, and goes with the next one.
    try testing.expectEqual(1, rig.jar.count());
    const next = try opened(&rig, &peer);
    defer next.deinit();
    try testing.expect(std.mem.indexOf(u8, peer.head[0..peer.head_len.load(.acquire)], "\r\nCookie: seen=1\r\n") != null);
}

test "a server that says goodbye and goes at once has closed cleanly, though the page comes to it later" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined, .leaves = true };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    // The end has reached the page's process before its script has read anything.
    try until("the end of the connection", connection.backend.?.line.?.far, struct {
        fn is(socket: *network.FarSocket) !bool {
            std.Io.Threaded.mutexLockUncancelable(&socket.mutex);
            defer std.Io.Threaded.mutexUnlock(&socket.mutex);
            return socket.over != null;
        }
    }.is);
    try until("the close", connection, isClosed);
    try testing.expect(connection.close_was_clean);
    try testing.expectEqual(4000, connection.close_code.?);
    try testing.expectEqualStrings("done", connection.close_reason.?);
}

test "a page that lets its socket go, and a page's process that goes, end the server's connection" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const first = try opened(&rig, &peer);
    first.deinit();
    const ended = struct {
        fn one(p: *Peer) !bool {
            return p.ended.load(.acquire) >= 1;
        }
        fn two(p: *Peer) !bool {
            return p.ended.load(.acquire) >= 2;
        }
    };
    try until("the first connection's end", &peer, ended.one);
    try until("the relay to forget it", rig.relay, noneOpen);
    const second = try opened(&rig, &peer);
    defer second.deinit();
    rig.endPage();
    try until("the second connection's end", &peer, ended.two);
    try testing.expectEqual(0, rig.relay.socketsOpen());
    // What still runs in the page's process, if it did, sees the connection lost.
    try until("the loss", second, isClosed);
    try testing.expect(!second.close_was_clean);
}

/// Holds the browser's network thread in its turn until the test lets it go on: what a page's process says meanwhile it finds together.
const Hold = struct {
    stands: std.atomic.Value(bool) = .init(false),
    goes_on: std.atomic.Value(bool) = .init(false),

    fn begin(self: *Hold, thread: *network.scheduler.NetworkThread) !void {
        try thread.attendTo(.{ .context = self, .turn = turn, .gone = gone });
        try until("the network thread to stand", self, isThere);
    }

    fn isThere(self: *Hold) !bool {
        return self.stands.load(.acquire);
    }

    fn turn(context: *anyopaque, _: u64, _: *network.scheduler.NetworkThread.Waits) ?u64 {
        const self: *Hold = @ptrCast(@alignCast(context));
        self.stands.store(true, .release);
        const deadline: give_up.Deadline = .default();
        while (!self.goes_on.load(.acquire) and deadline.on("the test to let the network go on")) std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
        return null;
    }

    fn gone(_: *anyopaque) void {}
};

test "what a page says last over its socket is sent, though it lets the socket go before the network has come to it, and so does a page's process that goes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const network_thread = rig.browser.networkThread().?;
    const Ended = struct {
        peer: *Peer,
        wanted: u32,

        fn reached(self: @This()) !bool {
            return self.peer.ended.load(.acquire) >= self.wanted;
        }
    };
    {
        const connection = try opened(&rig, &peer);
        var hold: Hold = .{};
        try hold.begin(network_thread);
        {
            // As the end of its document does ("make disappear"): the Close frame says that it goes.
            defer connection.deinit();
            try connection.sendText("the last word");
            try connection.close(1001, null);
        }
        try until("the relay to forget it", rig.relay, noneOpen);
        hold.goes_on.store(true, .release);
        try until("the first connection's end", Ended{ .peer = &peer, .wanted = 1 }, Ended.reached);
        try testing.expectEqualStrings("the last word", peer.last_text[0..peer.last_text_len]);
        try testing.expectEqual(1001, peer.last_code);
    }
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    var hold: Hold = .{};
    try hold.begin(network_thread);
    try connection.sendText("before it went");
    // (Whatever has been said is read before the end is.)
    rig.endPage();
    hold.goes_on.store(true, .release);
    try until("the second connection's end", Ended{ .peer = &peer, .wanted = 2 }, Ended.reached);
    try testing.expectEqualStrings("before it went", peer.last_text[0..peer.last_text_len]);
}

test "a refused handshake says why, and its text is the one that was on the wire" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined, .refuses = true };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var buffer: [64]u8 = undefined;
    const transport = try websocket.transport.WebSocketTransport.initWithOptions(testing.allocator, try peer.url(&buffer), .{ .network = &rig.page, .keeps_text = true });
    defer transport.deinit();
    try transport.startConnect();
    const Shaken = struct {
        fn over(t: *websocket.transport.WebSocketTransport) !bool {
            return t.pollConnect() catch |err| {
                try testing.expectEqual(error.HandshakeFailed, err);
                return true;
            };
        }
    };
    try until("the refusal", transport, Shaken.over);
    try testing.expectEqual(403, transport.failure.status);
    const text = transport.handshakeText();
    try testing.expectEqualStrings(peer.head[0..peer.head_len.load(.acquire)], text.request.slice());
    try testing.expect(std.mem.startsWith(u8, text.response.slice(), "HTTP/1.1 403 Forbidden\r\n"));
}

test "a server that does not read holds the page back, and neither process has more of its messages than the bound" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined, .is_deaf = .init(true) };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    // Far more than the system's buffers and both bounds take.
    const message = try testing.allocator.alloc(u8, 64 * 1024);
    defer testing.allocator.free(message);
    @memset(message, 'm');
    const count = 512;
    for (0..count) |_| try connection.send(.binary, message);
    const Still = struct {
        connection: *Connection,
        last: u64 = 0,
        same: u32 = 0,
        fn f(self: *@This()) !bool {
            self.connection.flush();
            const now = self.connection.bufferedAmount();
            self.same = if (now == self.last) self.same + 1 else 0;
            self.last = now;
            return self.same == 50;
        }
    };
    var still: Still = .{ .connection = connection };
    try until("the page to be held back", &still, Still.f);
    try testing.expect(still.last > count * message.len / 2);
    peer.is_deaf.store(false, .release);
    var received: Received = .{ .connection = connection };
    for (0..count) |_| try testing.expectEqual(message.len, (try received.next()).data.len);
    try testing.expectEqual(0, connection.bufferedAmount());
}

test "messages that reach the browser's process together wake the page's once" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const count = 200;
    var peer: Peer = .{ .listener = undefined, .greetings = count, .greeting_len = 10 };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    var received: Received = .{ .connection = connection };
    for (0..count) |_| {
        const message = try received.next();
        try testing.expectEqualStrings("gggggggggg", message.data);
    }
    try testing.expect(rig.browser_end.sent.load(.acquire) >= count);
    // (The server writes them at once: they arrive in a few pieces.)
    try testing.expect(rig.browser_end.writes.load(.acquire) <= count / 8);
}

test "messages that a page does not read wait at the server, and all of them arrive once it does" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const count = 4000;
    var peer: Peer = .{ .listener = undefined, .greetings = count, .greeting_len = 5000 };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    std.Io.sleep(io, .fromMilliseconds(30), .awake) catch {};
    // (All of it is 20 MB.)
    try testing.expect(rig.page_end.heard.load(.acquire) * 5000 < 4 * 1024 * 1024);
    var received: Received = .{ .connection = connection };
    for (0..count) |_| {
        const message = try received.next();
        try testing.expect(message.is_text);
        try testing.expectEqual(5000, message.data.len);
    }
}

test "of two sockets to one host the second is made once the first is open (RFC 6455 4.1)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined, .may_answer = .init(false) };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    var buffer: [64]u8 = undefined;
    const url = try peer.url(&buffer);
    const first = try Connection.init(testing.allocator, url);
    defer first.deinit();
    const second = try Connection.init(testing.allocator, url);
    defer second.deinit();
    for ([_]*Connection{ first, second }) |connection| try connection.startConnect(.{ .network = &rig.page, .protocols = &.{"chat"} });
    try until("the first handshake", &peer, struct {
        fn f(p: *Peer) !bool {
            return p.handshakes.load(.acquire) == 1;
        }
    }.f);
    for (0..20) |_| {
        try testing.expect(!try first.pollConnect());
        try testing.expect(!try second.pollConnect());
        std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
    }
    try testing.expectEqual(1, peer.handshakes.load(.acquire));
    peer.may_answer.store(true, .release);
    try until("the first to open", first, isOpen);
    // (This server has one connection at a time.)
    try first.close(null, null);
    try until("the first's close", first, isClosed);
    try until("the second to open", second, isOpen);
    try testing.expectEqual(2, peer.handshakes.load(.acquire));
}

test "a socket that says nothing wakes nobody" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var peer: Peer = .{ .listener = undefined };
    try peer.start();
    defer peer.stop();
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    const connection = try opened(&rig, &peer);
    defer connection.deinit();
    const thread = rig.browser.networkThread().?;
    // The turns that belong to the handshake's end first.
    var turns = thread.turns.load(.acquire);
    const deadline: give_up.Deadline = .default();
    while (true) {
        try deadline.check("the network thread to sleep");
        std.Io.sleep(io, .fromMilliseconds(50), .awake) catch {};
        const now = thread.turns.load(.acquire);
        if (now == turns) break;
        turns = now;
    }
    // And it is woken when there is something.
    try connection.send(.text, "hello");
    var received: Received = .{ .connection = connection };
    try testing.expectEqualStrings("hello", (try received.next()).data);
    try testing.expect(thread.turns.load(.acquire) > turns);
}

fn channelIsOver(channel: *ipc.Channel) !bool {
    return channel.isOver();
}

test "what no page's process says of a socket ends it, and a socket that may not be opened is over at once" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const good: messages.Socket.Open = .{ .id = 1, .url = "ws://127.0.0.1:1/", .headers = &.{}, .user_agent = "", .reach = .{ .local = true, .loopback = true, .named = .none }, .gate = null, .cookies = null, .keeps_text = false };
    const big = try testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer testing.allocator.free(big);
    @memset(big, 0);
    const Ask = messages.Socket.Ask;
    const cut = [_][]const Ask{
        &.{ .{ .open = good }, .{ .open = good } },
        &.{.{ .release = 1 }},
        &.{.{ .taken = .{ .id = 1, .bytes = 0 } }},
        &.{ .{ .open = good }, .{ .taken = .{ .id = 1, .bytes = 1 } } },
        &.{ .{ .open = good }, .{ .frame = .{ .id = 1, .kind = .binary, .bytes = big, .is_last = true } } },
        &.{ .{ .open = good }, .{ .frame = .{ .id = 1, .kind = .binary, .bytes = "a", .is_last = false } }, .{ .frame = .{ .id = 1, .kind = .text, .bytes = "b", .is_last = true } } },
    };
    var peer: Peer = .{ .listener = undefined, .may_answer = .init(false) };
    try peer.start();
    defer peer.stop();
    var buffer: [64]u8 = undefined;
    const url = try peer.url(&buffer);
    for (cut) |said| {
        var rig: Rig = undefined;
        try rig.init(.{});
        defer rig.deinit();
        for (said) |one| {
            var its = one;
            // (To a server that keeps its answer, so that the socket is there.)
            if (its == .open) its.open.url = url;
            _ = rig.page_end.tell(.network, messages.FromPage, .{ .socket = its });
        }
        try until("the channel's end", rig.browser_end, channelIsOver);
        try testing.expectEqual(ipc.End.malformed, rig.browser_end.ended.load(.acquire));
    }
    var rig: Rig = undefined;
    try rig.init(.{});
    defer rig.deinit();
    for ([_]messages.Request.Header{ .{ .name = "Host", .value = "b.test" }, .{ .name = "a", .value = "b\r\nc: d" }, .{ .name = "a b", .value = "" } }) |header| {
        var bad = good;
        bad.url = url;
        bad.headers = &.{header};
        const socket = try network.FarSocket.open(rig.channel, bad);
        defer socket.release();
        try until("the refusal", socket, struct {
            fn f(s: *network.FarSocket) !bool {
                return if (s.pollHandshake()) |answer| answer != null else |_| true;
            }
        }.f);
    }
    try testing.expectEqual(0, rig.relay.socketsOpen());
}

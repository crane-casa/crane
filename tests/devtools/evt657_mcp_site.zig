//! A site that tells its page things, for the tests of what an agent is told over MCP (GitHub #1494).
//!
//! - `/`: a page with `socket()` and `stream()`, which open the two below, and `<p id=out>`.
//! - `/data` is answered with "data", `/gone` with the end of the connection, `/other` is another page.
//! - `/stream` is an event stream, and says `event: price` with "42" once `/price` was asked for. It stays open.
//! - `/held` is answered once `release` was called.
//! - `/socket` is a WebSocket that answers with what it is told.

const std = @import("std");
const io = std.testing.io;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

pub const Site = struct {
    allocator: std.mem.Allocator,
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    lock: std.Io.Mutex = .init,
    /// The connections that are open. A page that is there still keeps its own (`stop`).
    open: std.ArrayList(std.Io.net.Stream) = .empty,
    active: std.atomic.Value(u32) = .init(0),
    priced: std.atomic.Value(bool) = .init(false),
    released: std.atomic.Value(bool) = .init(false),

    const page =
        \\<!doctype html><title>t</title><p id=out>here</p>
        \\<script>
        \\  const opened = (it) => new Promise((done) => it.onopen = () => done('open'));
        \\  function socket() { window.s = new WebSocket(`ws://${location.host}/socket`); return opened(s); }
        \\  function stream() { window.e = new EventSource('/stream'); return opened(e); }
        \\</script>
    ;

    pub fn start(allocator: std.mem.Allocator) !*Site {
        const self = try allocator.create(Site);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    /// Its pages may be open: their sockets end here.
    pub fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        self.lock.lockUncancelable(io);
        for (self.open.items) |stream| stream.shutdown(io, .both) catch {};
        self.lock.unlock(io);
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.open.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `/held` has its answer.
    pub fn release(self: *Site) void {
        self.released.store(true, .release);
    }

    pub fn port(self: *const Site) u16 {
        return self.listener.port();
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            // Before the next one is taken, so that `stop` finds each.
            self.lock.lockUncancelable(io);
            self.open.append(self.allocator, stream) catch @panic("out of memory");
            self.lock.unlock(io);
            const thread = std.Thread.spawn(.{}, one, .{ self, stream }) catch @panic("no thread for a connection");
            thread.detach();
        }
    }

    fn one(self: *Site, stream: std.Io.net.Stream) void {
        self.talk(stream) catch {};
        self.lock.lockUncancelable(io);
        for (self.open.items, 0..) |other, i| if (other.socket.handle == stream.socket.handle) {
            _ = self.open.swapRemove(i);
            break;
        };
        stream.close(io);
        // The last thing: the site is gone once `stop` finds none.
        self.lock.unlock(io);
        _ = self.active.fetchSub(1, .acq_rel);
    }

    fn talk(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(io, &output);
        const in = &reader.interface;
        const out = &writer.interface;
        while (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n") == null) try in.fillMore();
        const head = try in.take(std.mem.indexOf(u8, in.buffered(), "\r\n\r\n").? + 4);
        const path = head[4 .. std.mem.indexOfScalarPos(u8, head, 4, ' ') orelse return];
        if (std.mem.eql(u8, path, "/gone")) return;
        if (std.mem.eql(u8, path, "/socket")) return echo(in, out, head);
        if (std.mem.eql(u8, path, "/stream")) {
            try out.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: begun\n\n");
            try out.flush();
            try self.until(&self.priced);
            try out.writeAll("event: price\ndata: 42\n\n");
            try out.flush();
            // Open until the client has gone.
            _ = in.fillMore() catch {};
            return;
        }
        if (std.mem.eql(u8, path, "/price")) self.priced.store(true, .release);
        if (std.mem.eql(u8, path, "/held")) try self.until(&self.released);
        const body: []const u8 = if (std.mem.eql(u8, path, "/")) page else if (std.mem.eql(u8, path, "/other")) "<!doctype html><title>other</title>" else "data";
        try out.print("HTTP/1.1 {s}\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (std.mem.eql(u8, path, "/favicon.ico")) "404 Not Found" else "200 OK", body.len, body });
        try out.flush();
    }

    fn until(self: *Site, said: *const std.atomic.Value(bool)) error{Stopping}!void {
        while (!said.load(.acquire)) {
            if (self.listener.isStopping()) return error.Stopping;
            std.Io.sleep(io, .fromMilliseconds(2), .awake) catch {};
        }
    }

    /// RFC 6455: the handshake, then each message as it came, until the Close frame.
    fn echo(in: *std.Io.Reader, out: *std.Io.Writer, head: []const u8) !void {
        const name = "Sec-WebSocket-Key: ";
        const at = std.ascii.findIgnoreCase(head, name) orelse return;
        const key = head[at + name.len ..][0..24];
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(key);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        try out.print("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{std.base64.standard.Encoder.encode(&encoded, &digest)});
        try out.flush();
        while (true) {
            var first: [6]u8 = undefined;
            try in.readSliceAll(&first);
            var room: [125]u8 = undefined;
            const said = room[0 .. first[1] & 0x7f];
            try in.readSliceAll(said);
            for (said, 0..) |*byte, i| byte.* ^= first[2 + i % 4];
            try out.writeAll(&.{ first[0], @intCast(said.len) });
            try out.writeAll(said);
            try out.flush();
            if (first[0] & 0xf == 8) return;
        }
    }
};

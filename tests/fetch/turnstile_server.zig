//! A loopback HTTP/1.1 server that lets one answer through at a time and keeps the order in which the requests reached it (GitHub #2073). Each connection has a thread and
//! is kept, so that a client has as many requests here at once as it makes connections.

const std = @import("std");
const clock = @import("clock");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

pub const TurnstileServer = struct {
    listener: LoopbackListener,
    accept_thread: ?std.Thread = null,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the numbers of the requests (`/<number>`), as they came.
    arrivals: std.ArrayList(u32) = .empty,
    arrived: std.atomic.Value(u32) = .init(0),
    /// So many of the first arrivals are answered.
    through: std.atomic.Value(u32) = .init(0),
    live: std.atomic.Value(u32) = .init(0),

    pub fn start(self: *TurnstileServer) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.accept_thread = try std.Thread.spawn(.{}, acceptLoop, .{self});
    }

    /// After the client closed its connections (its network context's end).
    pub fn stop(self: *TurnstileServer) void {
        self.through.store(std.math.maxInt(u32), .release);
        self.listener.stop();
        if (self.accept_thread) |thread| thread.join();
        self.listener.close();
        const waiting: give_up.Deadline = .default();
        while (self.live.load(.acquire) != 0 and waiting.on("the connections to end")) clock.sleep(std.time.ns_per_ms);
        self.arrivals.deinit(std.testing.allocator);
    }

    pub fn url(self: *TurnstileServer, buffer: []u8, number: u32) ![]const u8 {
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}/{d}", .{ self.listener.port(), number });
    }

    /// One more is answered.
    pub fn letOneThrough(self: *TurnstileServer) void {
        _ = self.through.fetchAdd(1, .acq_rel);
    }

    /// Until so many have come; nothing is pumped.
    pub fn awaitArrivals(self: *TurnstileServer, count: u32) error{GaveUp}!void {
        const deadline = give_up.Deadline.default();
        while (self.arrived.load(.acquire) < count) {
            try deadline.check("a request to reach the server");
            clock.sleep(std.time.ns_per_ms / 10);
        }
    }

    fn acceptLoop(self: *TurnstileServer) void {
        while (self.listener.accept()) |stream| {
            _ = self.live.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch {
                _ = self.live.fetchSub(1, .acq_rel);
                stream.close(std.testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn serve(self: *TurnstileServer, stream: std.Io.net.Stream) void {
        const io = std.testing.io;
        defer _ = self.live.fetchSub(1, .acq_rel);
        defer stream.close(io);
        var in_buf: [4096]u8 = undefined;
        var reader = stream.reader(io, &in_buf);
        var out_buf: [0]u8 = .{};
        var writer = stream.writer(io, &out_buf);
        while (true) {
            const end = while (true) {
                if (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n")) |at| break at + 4;
                reader.interface.fillMore() catch return;
            };
            const head = reader.interface.buffered()[0..end];
            const from = "GET /".len;
            const number = std.fmt.parseInt(u32, head[from .. from + std.mem.indexOfScalar(u8, head[from..], ' ').?], 10) catch return;
            reader.interface.toss(end);
            const place = place: {
                std.Io.Threaded.mutexLockUncancelable(&self.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.mutex);
                self.arrivals.append(std.testing.allocator, number) catch return;
                break :place self.arrived.fetchAdd(1, .acq_rel);
            };
            while (self.through.load(.acquire) <= place) clock.sleep(std.time.ns_per_ms / 10);
            writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nContent-Length: 2\r\n\r\nok") catch return;
            writer.interface.flush() catch return;
        }
    }
};

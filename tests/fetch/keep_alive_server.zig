//! A loopback HTTP/1.1 server that keeps its connections, and says how many
//! there are: for tests of what a Browser keeps (kept_connections_test.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const clock = @import("clock");

pub const KeepAliveServer = struct {
    allocator: Allocator,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    serving: std.atomic.Value(u32) = .init(0),
    /// How many requests are answered together: each waits for the others of
    /// its group, so that every one is on a connection of its own.
    group: u32,
    /// Connections that were made.
    accepted: std.atomic.Value(u32) = .init(0),
    /// Those of them that the client has not ended.
    open: std.atomic.Value(u32) = .init(0),
    /// Requests that came whole.
    asked: std.atomic.Value(u32) = .init(0),
    /// A request for `held_path` waits for this.
    released: std.atomic.Value(bool) = .init(false),
    /// The last request's head, for a client that has one request at a time.
    /// Each connection has a thread, and each of them writes it, behind `last_lock`.
    last: [1024]u8 = undefined,
    last_len: std.atomic.Value(usize) = .init(0),
    last_lock: std.atomic.Value(bool) = .init(false),

    pub const held_path = "/held";

    pub fn start(allocator: Allocator, group: u32) !*KeepAliveServer {
        return startOn(allocator, group, .{});
    }

    pub fn startOn(allocator: Allocator, group: u32, where: LoopbackListener.Options) !*KeepAliveServer {
        const self = try allocator.create(KeepAliveServer);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .group = group, .listener = try LoopbackListener.open(where) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, acceptLoop, .{self});
        return self;
    }

    /// The Browser has closed its connections before this.
    pub fn stop(self: *KeepAliveServer) void {
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.serving.load(.acquire) != 0) std.Thread.yield() catch {};
        self.allocator.destroy(self);
    }

    pub fn url(self: *const KeepAliveServer, buffer: []u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "http://127.0.0.1:{d}{s}", .{ self.listener.port(), path });
    }

    fn acceptLoop(self: *KeepAliveServer) void {
        while (self.listener.accept()) |stream| {
            _ = self.serving.fetchAdd(1, .acq_rel);
            _ = self.open.fetchAdd(1, .acq_rel);
            _ = self.accepted.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch {
                self.ended(stream);
                continue;
            };
            thread.detach();
        }
    }

    fn ended(self: *KeepAliveServer, stream: std.Io.net.Stream) void {
        stream.close(std.testing.io);
        _ = self.open.fetchSub(1, .acq_rel);
        _ = self.serving.fetchSub(1, .acq_rel);
    }

    /// The requests of one connection, until the client ends it.
    fn serve(self: *KeepAliveServer, stream: std.Io.net.Stream) void {
        defer self.ended(stream);
        var in_buffer: [4096]u8 = undefined;
        var reader = stream.reader(std.testing.io, &in_buffer);
        var out_buffer: [256]u8 = undefined;
        var writer = stream.writer(std.testing.io, &out_buffer);
        while (true) {
            const head_end = while (true) {
                if (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n")) |at| break at;
                reader.interface.fillMore() catch return;
            };
            const head = reader.interface.buffered()[0..head_end];
            const held = std.mem.startsWith(u8, head, "GET " ++ held_path ++ " ");
            {
                while (self.last_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
                defer self.last_lock.store(false, .release);
                const kept = @min(head.len, self.last.len);
                @memcpy(self.last[0..kept], head[0..kept]);
                self.last_len.store(kept, .release);
            }
            reader.interface.toss(head_end + "\r\n\r\n".len);
            const number = self.asked.fetchAdd(1, .acq_rel);
            const whole = (number / self.group + 1) * self.group;
            while (if (held) !self.released.load(.acquire) else self.asked.load(.acquire) < whole) {
                if (self.listener.isStopping()) return;
                clock.sleep(std.time.ns_per_ms);
            }
            writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok") catch return;
            writer.interface.flush() catch return;
        }
    }
};

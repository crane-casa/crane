//! A server on the loopback for the tests of a page's process's network: it answers one request a
//! connection, by what the test's own function says, counts them, and shows the last one's head.

const std = @import("std");
const testing = std.testing;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

pub const Server = struct {
    listener: LoopbackListener,
    answerTo: *const fn (asked: *const Asked) Answer,
    thread: ?std.Thread = null,
    requests: std.atomic.Value(u32) = .init(0),
    /// The last request's head: read once its answer is there.
    head: [4096]u8 = undefined,
    head_len: usize = 0,

    pub const Answer = struct {
        status: []const u8 = "200 OK",
        /// Whole lines, each with its end.
        fields: []const u8 = "",
        body: []const u8 = "",
        /// The body is that, so many times.
        times: usize = 1,
    };

    pub const Asked = struct {
        head: []const u8,

        /// Whether it is for `path`, whatever its method.
        pub fn of(self: *const Asked, path: []const u8) bool {
            const its = self.target();
            return std.mem.eql(u8, its, path);
        }

        pub fn target(self: *const Asked) []const u8 {
            const from = std.mem.indexOfScalar(u8, self.head, ' ').? + 1;
            return self.head[from..][0..std.mem.indexOfScalar(u8, self.head[from..], ' ').?];
        }

        /// Whether `line` is one of its fields.
        pub fn has(self: *const Asked, line: []const u8) bool {
            var lines = std.mem.splitSequence(u8, self.head, "\r\n");
            while (lines.next()) |its| if (std.mem.eql(u8, its, line)) return true;
            return false;
        }
    };

    pub fn start(self: *Server, answerTo: *const fn (asked: *const Asked) Answer) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .answerTo = answerTo };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    pub fn stop(self: *Server) void {
        self.listener.stop();
        if (self.thread) |thread| thread.join();
        self.listener.close();
    }

    /// `userinfo`: with its "@", or nothing.
    pub fn url(self: *Server, buffer: []u8, userinfo: []const u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "http://{s}127.0.0.1:{d}{s}", .{ userinfo, self.listener.port(), path });
    }

    pub fn count(self: *Server) u32 {
        return self.requests.load(.acquire);
    }

    /// Whether `line` was one of the last request's fields.
    pub fn saw(self: *Server, line: []const u8) bool {
        return (Asked{ .head = self.head[0..self.head_len] }).has(line);
    }

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(self: *Server, stream: std.Io.net.Stream) !void {
        var in_buf: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &in_buf);
        const in = &reader.interface;
        const end = while (true) {
            if (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n")) |at| break at + 4;
            try in.fillMore();
        };
        @memcpy(self.head[0..end], in.buffered()[0..end]);
        self.head_len = end;
        const says = self.answerTo(&.{ .head = self.head[0..end] });
        _ = self.requests.fetchAdd(1, .release);
        var out_buf: [8192]u8 = undefined;
        var writer = stream.writer(testing.io, &out_buf);
        const out = &writer.interface;
        try out.print("HTTP/1.1 {s}\r\n", .{says.status});
        if (!std.mem.startsWith(u8, says.status, "304")) try out.print("Content-Length: {d}\r\n", .{says.body.len * says.times});
        try out.print("Connection: close\r\n{s}\r\n", .{says.fields});
        for (0..says.times) |_| try out.writeAll(says.body);
        try out.flush();
    }
};

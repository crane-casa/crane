//! A loopback HTTP/1.1 server that does with each request what its path says, as late as it says (random_requests_test.zig): `/<how>/<microseconds>/<bytes>`. A thread for each
//! connection, which is kept unless it is closed on purpose.

const std = @import("std");
const clock = @import("clock");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

pub const How = enum {
    /// Answered whole.
    whole,
    /// The same, and it may be stored.
    stored,
    /// In chunks, with pauses.
    chunks,
    /// To the same server, whole.
    redirect,
    /// The connection ends before anything of an answer.
    dropped,
    /// The same in the middle of the body.
    cut,
    /// Answered once the server is told to let go (`RandomServer.letGo`).
    held,
};

pub const RandomServer = struct {
    listener: LoopbackListener,
    accept_thread: ?std.Thread = null,
    lets_go: std.atomic.Value(bool) = .init(false),
    /// Requests that it has and has not answered.
    holding: std.atomic.Value(u32) = .init(0),
    live: std.atomic.Value(u32) = .init(0),

    pub fn start(self: *RandomServer) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.accept_thread = try .spawn(.{}, acceptLoop, .{self});
    }

    pub fn letGo(self: *RandomServer) void {
        self.lets_go.store(true, .release);
    }

    /// After the client closed its connections.
    pub fn stop(self: *RandomServer) void {
        self.letGo();
        self.listener.stop();
        if (self.accept_thread) |thread| thread.join();
        self.listener.close();
        const waiting: give_up.Deadline = .default();
        while (self.live.load(.acquire) != 0 and waiting.on("the connections to end")) clock.sleep(std.time.ns_per_ms);
    }

    fn acceptLoop(self: *RandomServer) void {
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

    fn serve(self: *RandomServer, stream: std.Io.net.Stream) void {
        defer _ = self.live.fetchSub(1, .acq_rel);
        defer stream.close(std.testing.io);
        self.answerAll(stream) catch {};
    }

    fn answerAll(self: *RandomServer, stream: std.Io.net.Stream) !void {
        var in_buf: [8192]u8 = undefined;
        var reader = stream.reader(std.testing.io, &in_buf);
        var out_buf: [0]u8 = .{};
        var writer = stream.writer(std.testing.io, &out_buf);
        const in = &reader.interface;
        const out = &writer.interface;
        while (true) {
            while (std.mem.indexOf(u8, in.buffered(), "\r\n\r\n") == null) try in.fillMore();
            const end = std.mem.indexOf(u8, in.buffered(), "\r\n\r\n").? + 4;
            var line = std.mem.splitScalar(u8, in.buffered()[0..end], ' ');
            _ = line.next();
            var parts = std.mem.splitScalar(u8, line.next().?[1..], '/');
            const how = std.meta.stringToEnum(How, parts.next().?).?;
            const late = try std.fmt.parseInt(u32, parts.next().?, 10);
            const bytes = try std.fmt.parseInt(usize, parts.next().?, 10);
            // A request's body is read, and nothing done with it.
            const body = if (std.ascii.findIgnoreCase(in.buffered()[0..end], "\r\ncontent-length: ")) |at| length: {
                const digits = in.buffered()[at + "\r\ncontent-length: ".len ..];
                break :length try std.fmt.parseInt(usize, digits[0..std.mem.indexOf(u8, digits, "\r\n").?], 10);
            } else 0;
            in.toss(end);
            try in.discardAll(body);
            _ = self.holding.fetchAdd(1, .acq_rel);
            defer _ = self.holding.fetchSub(1, .acq_rel);
            clock.sleep(@as(u64, late) * std.time.ns_per_us);
            switch (how) {
                .held => while (!self.lets_go.load(.acquire)) clock.sleep(std.time.ns_per_ms),
                .dropped => return,
                else => {},
            }
            var head: [256]u8 = undefined;
            const type_of_it = "Content-Type: application/octet-stream\r\n";
            const same = "Cache-Control: no-store\r\n" ++ type_of_it;
            switch (how) {
                .redirect => {
                    try out.writeAll(try std.fmt.bufPrint(&head, "HTTP/1.1 302 Found\r\nLocation: /whole/{d}/{d}\r\nContent-Length: 0\r\n\r\n", .{ late, bytes }));
                    continue;
                },
                .stored => {
                    try out.writeAll(try std.fmt.bufPrint(&head, "HTTP/1.1 200 OK\r\nCache-Control: max-age=600\r\nContent-Length: {d}\r\n" ++ type_of_it ++ "\r\n", .{bytes}));
                    try out.splatByteAll('s', bytes);
                },
                .chunks => {
                    try out.writeAll("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n" ++ same ++ "\r\n");
                    var left = bytes;
                    while (left != 0) {
                        const size = @min(left, 7001);
                        try out.writeAll(try std.fmt.bufPrint(&head, "{x}\r\n", .{size}));
                        try out.splatByteAll('c', size);
                        try out.writeAll("\r\n");
                        left -= size;
                        if (left != 0 and late % 3 == 0) clock.sleep(100 * std.time.ns_per_us);
                    }
                    try out.writeAll("0\r\n\r\n");
                },
                else => {
                    try out.writeAll(try std.fmt.bufPrint(&head, "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n" ++ same ++ "\r\n", .{bytes}));
                    if (how == .cut) return try out.splatByteAll('w', bytes / 2);
                    try out.splatByteAll('w', bytes);
                },
            }
        }
    }
};

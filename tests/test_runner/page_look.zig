//! A test looks into a page that has a process of its own (GitHub #691): one of the test's functions runs there, on the thread of
//! that page's Browser, as `BrowserHost.call` has it run where the page is in the test's own process.
//!
//! A page's process of a test is the test's program, started again, so a function is as far from any other there as it is here,
//! wherever the system put the program. What it is given crosses as bytes and comes back so: plain data, with no pointer in it.
//!
//! The two speak over a socket by name, which the page's process is told with its arguments: the test listens (`Looker`), and each
//! process that has become a page's says its number and waits to be asked (`attend`).

const std = @import("std");
const testing = std.testing;
const net = std.Io.net;

/// The argument of a page's process that says who may look into it.
pub const argument = "--looked-into-by=";

fn here() callconv(.c) void {}

/// As long as a test waits for anything (tests/support/give_up.zig, `default_ms`).
const longest_ms = 60_000;

const Ask = extern struct { distance: i64, length: u64 };

// ------------------------------------------------------------------
// The page's end
// ------------------------------------------------------------------

/// `host` runs the page: on a thread of its own, for as long as the process is there, what the test asks is done. `Browser` is
/// what the function gets.
pub fn attend(comptime Browser: type, host: anytype, by: []const u8) void {
    const Thread = struct {
        fn main(its: @TypeOf(host), path: []const u8) void {
            serve(Browser, its, path) catch |err| std.debug.print("nobody can look into this page any more: {t}\n", .{err});
        }
    };
    const thread = std.Thread.spawn(.{}, Thread.main, .{ host, by }) catch |err| return std.debug.print("nobody can look into this page: {t}\n", .{err});
    thread.detach();
}

fn serve(comptime Browser: type, host: anytype, path: []const u8) !void {
    var threaded: std.Io.Threaded = .init(std.heap.c_allocator, .{});
    const io = threaded.io();
    const address: net.UnixAddress = try .init(path);
    const stream = try address.connect(io);
    const number: i64 = std.c.getpid();
    try writeAll(io, stream, std.mem.asBytes(&number));
    while (true) {
        var ask: Ask = undefined;
        // (The test is over.)
        readAll(io, stream, std.mem.asBytes(&ask)) catch return;
        const bytes = try std.heap.c_allocator.alignedAlloc(u8, .@"16", ask.length);
        defer std.heap.c_allocator.free(bytes);
        try readAll(io, stream, bytes);
        const function: *const fn (?*anyopaque, *Browser) void = @ptrFromInt(@as(usize, @intCast(@as(i64, @intCast(@intFromPtr(&here))) + ask.distance)));
        try host.call(@ptrCast(bytes.ptr), function);
        try writeAll(io, stream, bytes);
    }
}

// ------------------------------------------------------------------
// The test's end
// ------------------------------------------------------------------

pub const Looker = struct {
    allocator: std.mem.Allocator,
    server: net.Server,
    /// `argument` and the socket's name. OWNED.
    told: []u8,
    /// The pages' processes that have said who they are.
    pages: std.AutoArrayHashMapUnmanaged(i64, net.Stream) = .empty,

    pub fn start(allocator: std.mem.Allocator) !*Looker {
        const self = try allocator.create(Looker);
        errdefer allocator.destroy(self);
        var random: [8]u8 = undefined;
        testing.io.random(&random);
        // (Such a name is short: 108 bytes, and 104 on macOS.)
        const told = try std.fmt.allocPrint(allocator, "{s}/tmp/crane-look-{x}", .{ argument, random });
        errdefer allocator.free(told);
        const address: net.UnixAddress = try .init(told[argument.len..]);
        self.* = .{ .allocator = allocator, .server = try address.listen(testing.io, .{}), .told = told };
        return self;
    }

    pub fn stop(self: *Looker) void {
        for (self.pages.values()) |*stream| stream.close(testing.io);
        self.pages.deinit(self.allocator);
        self.server.deinit(testing.io);
        std.Io.Dir.deleteFileAbsolute(testing.io, self.told[argument.len..]) catch {};
        self.allocator.free(self.told);
        self.allocator.destroy(self);
    }

    /// `function` runs on `context` in the page's process `number`, on its Browser's thread, and what it left there is in
    /// `context`: a pointer to plain data.
    pub fn look(self: *Looker, number: i64, context: anytype, function: *const anyopaque) !void {
        const stream = self.pages.get(number) orelse come: while (true) {
            var ready: [1]std.posix.pollfd = .{.{ .fd = self.server.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if (try std.posix.poll(&ready, longest_ms) == 0) {
                std.debug.print("the page's process {d} lets nobody look into it: {d} others do\n", .{ number, self.pages.count() });
                return error.NobodyCame;
            }
            const stream = try self.server.accept(testing.io);
            errdefer stream.close(testing.io);
            var its: i64 = undefined;
            try readAll(testing.io, stream, std.mem.asBytes(&its));
            try self.pages.put(self.allocator, its, stream);
            if (its == number) break :come stream;
        };
        const bytes = std.mem.asBytes(context);
        const ask: Ask = .{ .distance = @as(i64, @intCast(@intFromPtr(function))) - @as(i64, @intCast(@intFromPtr(&here))), .length = bytes.len };
        try writeAll(testing.io, stream, std.mem.asBytes(&ask));
        try writeAll(testing.io, stream, bytes);
        try readAll(testing.io, stream, bytes);
    }
};

fn writeAll(io: std.Io, stream: net.Stream, bytes: []const u8) !void {
    var writer = stream.writer(io, &.{});
    writer.interface.writeAll(bytes) catch return writer.err orelse error.WriteFailed;
}

fn readAll(io: std.Io, stream: net.Stream, bytes: []u8) !void {
    var at: usize = 0;
    while (at < bytes.len) {
        var into = [_][]u8{bytes[at..]};
        const got = try stream.read(io, &into);
        if (got == 0) return error.EndOfStream;
        at += got;
    }
}

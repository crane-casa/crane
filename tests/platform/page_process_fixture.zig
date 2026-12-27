//! The program that tests/platform/page_process_test.zig starts as a page's
//! process (platform protocol 6.13): it takes the channel as a page's process does, and
//! does with it what its first argument says.

const std = @import("std");
const platform = @import("platform");
const c = std.c;

extern "c" fn pause() c_int;

pub fn main(init: std.process.Init) !u8 {
    const channel: c.fd_t = @intCast((try platform.inheritedPageChannel()).handle);
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const what: []const u8 = if (args.len > 1) args[1] else "";
    if (std.mem.eql(u8, what, "echo")) {
        // What comes goes back, until the other end closes.
        var buffer: [64 * 1024]u8 = undefined;
        while (true) {
            const got = c.read(channel, &buffer, buffer.len);
            if (got <= 0) return 7;
            var at: usize = 0;
            while (at < got) {
                const put = c.write(channel, buffer[at..].ptr, @as(usize, @intCast(got)) - at);
                if (put <= 0) return 8;
                at += @intCast(put);
            }
        }
    }
    if (std.mem.eql(u8, what, "abort")) c.abort();
    if (std.mem.eql(u8, what, "open")) {
        // Which descriptors are open, a byte for each.
        var open: [64]u8 = undefined;
        for (&open, 0..) |*byte, fd| byte.* = if (c.fcntl(@intCast(fd), c.F.GETFD, @as(c_int, 0)) >= 0) '1' else '0';
        _ = c.write(channel, &open, open.len);
        return 0;
    }
    if (std.mem.eql(u8, what, "sleep")) {
        _ = c.write(channel, "up", 2);
        // It reads nothing and ends by nothing of its own.
        while (true) _ = pause();
    }
    return 3;
}

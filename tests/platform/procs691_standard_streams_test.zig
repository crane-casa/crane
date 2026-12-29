//! A program may be started with one of its three standard streams closed: `crane 2>&-`, or by a supervisor that wants none of them. The next file
//! that it opens gets that number, and what is written to the stream goes into it: Crane's log into the pipe by which it hears of signals, which
//! ended it, or into its profile's lock file. The platform's first step puts `/dev/null` in the place of a stream that is missing
//! (platform.initializeBeforeThreadCreation).
//!
//! The test takes streams away from its own process and puts them back (tests/AGENTS.md: a test leaves the process as it found it); nothing is
//! printed meanwhile, for nobody would see it.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");

/// What the three numbers are once the platform has taken its first step without some of them.
const Seen = struct {
    is_open: [3]bool,
    /// A read finds the end, and a write takes what it is given.
    is_null: [3]bool,
    /// The number of the next file that is opened.
    next: c_int,

    fn without(missing: []const c_int) !Seen {
        var saved: [3]c_int = @splat(-1);
        defer for (saved, 0..) |copy, stream| if (copy != -1) {
            _ = std.c.dup2(copy, @intCast(stream));
            _ = std.c.close(copy);
        };
        for (missing) |stream| {
            const copy = std.c.fcntl(stream, std.c.F.DUPFD_CLOEXEC, @as(c_int, 10));
            if (copy == -1) return error.NoCopy;
            saved[@intCast(stream)] = copy;
            _ = std.c.close(stream);
        }
        platform.initializeBeforeThreadCreation();
        var seen: Seen = undefined;
        for (&seen.is_open, &seen.is_null, 0..) |*is_open, *is_null, stream| {
            const fd: c_int = @intCast(stream);
            is_open.* = std.c.fcntl(fd, std.c.F.GETFD) != -1;
            var byte: [1]u8 = undefined;
            is_null.* = std.mem.indexOfScalar(c_int, missing, fd) != null and std.c.read(fd, &byte, 1) == 0 and std.c.write(fd, "x", 1) == 1;
        }
        seen.next = std.c.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (seen.next != -1) _ = std.c.close(seen.next);
        return seen;
    }
};

test "a standard stream that the program was started without is /dev/null from its first step on, and no file of its own has that number" {
    for ([_][]const c_int{ &.{2}, &.{0}, &.{ 0, 2 }, &.{ 1, 2 }, &.{ 0, 1, 2 } }) |missing| {
        const seen = try Seen.without(missing);
        errdefer std.debug.print("without {any}: {any}\n", .{ missing, seen });
        try testing.expectEqual([3]bool{ true, true, true }, seen.is_open);
        for (missing) |stream| try testing.expect(seen.is_null[@intCast(stream)]);
        try testing.expect(seen.next > 2);
    }
}

test "the streams that a program was started with stay what they are" {
    const seen = try Seen.without(&.{});
    try testing.expectEqual([3]bool{ true, true, true }, seen.is_open);
    try testing.expect(seen.next > 2);
}

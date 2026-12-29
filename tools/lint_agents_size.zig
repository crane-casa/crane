//! `zig build lint-agents-size`: AGENTS.md is short (GitHub #2178).
//!
//! Every agent that works here has the whole file in front of it, from its first call to its
//! last one: what stands in it is paid for again and again, and a long one is read less well.
//! It has the rules that hold for all work, in at most `limit` bytes. What holds for a
//! directory stands in that directory's AGENTS.md, and what holds for a kind of work in
//! docs/agents/, each with a line in the index at the end.

const std = @import("std");
const Io = std.Io;

const path = "AGENTS.md";
const limit = 8192;

/// What is wrong with the size, or null.
fn problem(buf: []u8, size: u64) ?[]const u8 {
    if (size <= limit) return null;
    return std.fmt.bufPrint(buf, "lint-agents-size: {s} has {d} bytes, {d} more than it may. A rule of one directory belongs in that directory's AGENTS.md, one of a kind of work in docs/agents/; the reason for a rule is a lesson.", .{ path, size, size - limit }) catch unreachable;
}

pub fn main(init: std.process.Init) !u8 {
    var stdout_buf: [512]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &stdout_buf);
    defer stdout.interface.flush() catch {};
    const size = (try Io.Dir.cwd().statFile(init.io, path, .{})).size;
    var buf: [512]u8 = undefined;
    if (problem(&buf, size)) |why| {
        try stdout.interface.print("{s}\n", .{why});
        return 1;
    }
    try stdout.interface.print("lint-agents-size: {s} has {d} of {d} bytes.\n", .{ path, size, limit });
    return 0;
}

test "the limit itself is allowed, and what is over it is said" {
    var buf: [512]u8 = undefined;
    try std.testing.expectEqual(null, problem(&buf, limit));
    try std.testing.expect(std.mem.startsWith(u8, problem(&buf, limit + 8).?, "lint-agents-size: AGENTS.md has 8200 bytes, 8 more than it may."));
    // The longest answer has room.
    try std.testing.expect(problem(&buf, std.math.maxInt(u64)) != null);
}

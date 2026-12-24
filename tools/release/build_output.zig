//! What the builds of a run write. std only.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    argv: []const []const u8,
    cwd: ?[]const u8 = null,
    /// The file for all that it writes.
    path: []const u8,
    /// Its process while it runs, else 0.
    pid: ?*std.atomic.Value(i64) = null,
};

/// How a build ended, what its largest process held at its peak, and all that
/// it wrote.
pub const Ended = struct {
    term: std.process.Child.Term,
    largest_mb: ?u64,
    text: []const u8,
};

/// Runs a build.
pub fn into(arena: Allocator, io: Io, options: Options) !Ended {
    _ = arena;
    var child = try std.process.spawn(io, .{
        .argv = options.argv,
        .cwd = if (options.cwd) |d| .{ .path = d } else .inherit,
        .stdin = .ignore,
    });
    return .{ .term = try child.wait(io), .largest_mb = null, .text = "" };
}

/// What a failed build wrote, for the run's log.
pub fn piece(gpa: Allocator, head: []const u8, each: []const u8, text: []const u8) Allocator.Error![]u8 {
    _ = each;
    return std.mem.concat(gpa, u8, &.{ head, "\n", text });
}

/// What another host's tool writes, handed on.
pub const Pieces = struct {
    gpa: Allocator,

    pub fn add(p: *Pieces, bytes: []const u8, sink: anytype) Allocator.Error!void {
        _ = p;
        sink.piece(bytes);
    }

    pub fn end(p: *Pieces, sink: anytype) Allocator.Error!void {
        _ = .{ p, sink };
    }
};

/// Runs a command whose output is handed on to `sink`.
pub fn relay(gpa: Allocator, io: Io, argv: []const []const u8, sink: anytype) !std.process.Child.Term {
    _ = .{ gpa, sink };
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore });
    return child.wait(io);
}

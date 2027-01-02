//! How a crane that a hunt has started is watched: whether it ended and why, and what memory it has (tools/number_hunt.zig, tools/answer_hunt.zig).
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const End = union(enum) {
    /// Every task of its share was done.
    done,
    /// What ended the crane: the line that says it, or the signal.
    ended: []const u8,
    hangs,
    /// It took more than the hunt lets it have.
    memory,

    pub fn copy(self: End, arena: Allocator) Allocator.Error!End {
        return if (self == .ended) .{ .ended = try arena.dupe(u8, self.ended) } else self;
    }

    pub fn write(self: End, w: *Io.Writer) Io.Writer.Error!void {
        switch (self) {
            .done => try w.writeAll("goes on"),
            .ended => |cause| try w.print("ended: {s}", .{cause}),
            .hangs => try w.writeAll("hangs"),
            .memory => try w.writeAll("too much memory"),
        }
    }
};

/// What `child` ended with, a signal as a shell has it (128 and more); null while it runs.
pub fn exitOf(child: *std.process.Child) ?u32 {
    var status: c_int = undefined;
    if (std.c.waitpid(child.id.?, &status, std.posix.W.NOHANG) == 0) return null;
    const bits: u32 = @bitCast(status);
    return if (std.posix.W.IFEXITED(bits)) std.posix.W.EXITSTATUS(bits) else 128 + @as(u32, @backingInt(std.posix.W.TERMSIG(bits)));
}

/// How many MB of memory process `id` has; 0 where no `/proc` says it.
pub fn memoryOf(io: Io, id: std.posix.pid_t) u64 {
    var name: [64]u8 = undefined;
    var text: [256]u8 = undefined;
    const statm = Io.Dir.cwd().readFile(io, std.fmt.bufPrint(&name, "/proc/{d}/statm", .{id}) catch return 0, &text) catch return 0;
    var words = std.mem.tokenizeScalar(u8, statm, ' ');
    _ = words.next();
    const pages = std.fmt.parseInt(u64, words.next() orelse return 0, 10) catch return 0;
    return pages * std.heap.pageSize() >> 20;
}

/// The line of `log` that says why the crane ended.
pub fn causeOf(log: []const u8) ?[]const u8 {
    for ([_][]const u8{ "panic: ", "Fatal error", "Check failed", "AddressSanitizer", "SIGSEGV", "SIGBUS", "SIGILL" }) |mark| {
        const at = std.mem.indexOf(u8, log, mark) orelse continue;
        const end = std.mem.indexOfScalarPos(u8, log, at, '\n') orelse log.len;
        return std.mem.trimEnd(u8, log[at..end], " \r");
    }
    return null;
}

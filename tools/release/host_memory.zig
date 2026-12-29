//! What a host has left for one more build, and what the builds under way hold
//! of theirs. The schedule asks before a build starts (tools/release/
//! phases.zig). In MB, all of it. std only.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Linux, /proc/meminfo: what a new program can have, by the kernel's own
/// reckoning: what lies unused, and the file cache that it would give up.
pub fn inMeminfo(text: []const u8) ?u64 {
    return (numberAfter(text, "MemAvailable:") orelse return null) >> 10;
}

/// macOS, `vm_stat`: the free and the inactive pages, which is what the pool's
/// ledger takes for free there (~/crane-ledger.sh, `mem_now`).
pub fn inVmStat(text: []const u8) ?u64 {
    const page = numberAfter(text, "page size of") orelse return null;
    const free = numberAfter(text, "Pages free:") orelse return null;
    const inactive = numberAfter(text, "Pages inactive:") orelse return null;
    return (free + inactive) * page >> 20;
}

/// The number that follows `name` in `text`.
fn numberAfter(text: []const u8, name: []const u8) ?u64 {
    const at = std.mem.indexOf(u8, text, name) orelse return null;
    var words = std.mem.tokenizeAny(u8, text[at + name.len ..], " \t.\n");
    return std.fmt.parseUnsigned(u64, words.next() orelse return null, 10) catch null;
}

/// What each process of `roots` holds with all that it started, in `out`:
/// nothing for one that is not there, nor for 0, which stands for none (and is
/// the parent of the host's first). `processes` has a line `<pid> <parent's
/// pid> <resident KB>` for each process of the host.
pub fn held(gpa: Allocator, processes: []const u8, roots: []const i64, out: []u64) Allocator.Error!void {
    const Process = struct { pid: i64, resident_kb: u64 };
    var list: std.ArrayList(Process) = .empty;
    defer list.deinit(gpa);
    var parents: std.AutoHashMapUnmanaged(i64, i64) = .empty;
    defer parents.deinit(gpa);
    var lines = std.mem.splitScalar(u8, processes, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const pid = std.fmt.parseInt(i64, fields.next() orelse continue, 10) catch continue;
        const parent = std.fmt.parseInt(i64, fields.next() orelse continue, 10) catch continue;
        const resident_kb = std.fmt.parseUnsigned(u64, fields.next() orelse continue, 10) catch continue;
        try list.append(gpa, .{ .pid = pid, .resident_kb = resident_kb });
        try parents.put(gpa, pid, parent);
    }
    @memset(out, 0);
    for (list.items) |process| {
        // From the process up to the first of its forebears that is asked for.
        // The list is taken while processes come and go, so it may name one
        // twice in a circle: no line of forebears is longer than the list.
        var pid = process.pid;
        up: for (0..list.items.len) |_| {
            if (pid == 0) break;
            for (roots, out) |root, *o| if (root == pid) {
                o.* += process.resident_kb;
                break :up;
            };
            pid = parents.get(pid) orelse break;
        }
    }
    for (out) |*o| o.* >>= 10;
}

/// What each process of `roots` holds now, with all that it started, in `out`
/// (0: none is asked about).
pub fn heldNow(gpa: Allocator, io: Io, roots: []const i64, out: []u64) !void {
    const processes = try answerOf(gpa, io, &.{ "ps", "-A", "-o", "pid=,ppid=,rss=" });
    defer gpa.free(processes);
    try held(gpa, processes, roots, out);
}

/// This host's memory now: what is free, and in `out` what `heldNow` says.
pub fn now(gpa: Allocator, io: Io, roots: []const i64, out: []u64) !u64 {
    try heldNow(gpa, io, roots, out);
    switch (builtin.os.tag) {
        .linux => {
            // Plain reads: a file under /proc says that it is empty, and a
            // reader that believes it reads nothing.
            var file = try Io.Dir.cwd().openFile(io, "/proc/meminfo", .{});
            defer file.close(io);
            var buffer: [16 << 10]u8 = undefined;
            const n = try file.readPositionalAll(io, &buffer, 0);
            return inMeminfo(buffer[0..n]) orelse error.NoAnswer;
        },
        .macos => {
            const pages = try answerOf(gpa, io, &.{"vm_stat"});
            defer gpa.free(pages);
            return inVmStat(pages) orelse error.NoAnswer;
        },
        else => return error.NoAnswer,
    }
}

/// What a program of the system prints.
fn answerOf(gpa: Allocator, io: Io, argv: []const []const u8) ![]const u8 {
    const result = try std.process.run(gpa, io, .{ .argv = argv });
    errdefer gpa.free(result.stdout);
    gpa.free(result.stderr);
    if (!result.term.success()) return error.NoAnswer;
    return result.stdout;
}

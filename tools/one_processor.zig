//! Starts a process of one thread that holds gigabytes, LLVM over a release as a whole, so that
//! it begins with one processor (GitHub #2039).
//!
//! On Linux the memory allocator of Zig's published compiler has a room for each processor that
//! the process may run on, so that its threads do not wait for each other (std/heap/SmpAllocator.zig
//! of Zig 0.17.1). A thread that finds nothing in its room goes to the next one, looks there once,
//! and asks the system for more when that one has nothing either. One thread alone goes round all
//! rooms that way, and what it gave back lies in those that it left. LLVM's first optimization of a
//! release held 9.5 GB with ten processors and 8.6 with one, the second 8.6 and 8.0, and each wrote
//! the same file.
//!
//! The allocator asks how many there are once, for its first memory. So the process begins with
//! one, and gets the others back when it holds more than it does before it works. Then the system
//! can move it to another as any process.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const linux = std.os.linux;
const testing = std.testing;

const has_rooms = builtin.os.tag == .linux;
const Processors = if (has_rooms) linux.cpu_set_t else void;

/// More than LLVM has for itself before it reads a program.
const works_with = 64 << 20;

pub const Started = struct {
    child: std.process.Child,
    /// Waits until the child works.
    watch: ?std.Thread = null,

    /// To be asked when all that the child writes has been read. Until it is waited for, its
    /// number is no other process's.
    pub fn wait(self: *Started, io: Io) std.process.Child.WaitError!std.process.Child.Term {
        if (self.watch) |watch| watch.join();
        self.watch = null;
        return self.child.wait(io);
    }
};

pub fn spawn(io: Io, options: std.process.SpawnOptions) std.process.SpawnError!Started {
    if (has_rooms) if (runOnOne()) |all| {
        // The child has what this thread has when it starts it.
        defer linux.sched_setaffinity(0, &all) catch {};
        const child = try std.process.spawn(io, options);
        const watch = std.Thread.spawn(.{}, giveBack, .{ io, child.id.?, all }) catch null;
        if (watch == null) give(io, child.id.?, &all);
        return .{ .child = child, .watch = watch };
    };
    return .{ .child = try std.process.spawn(io, options) };
}

/// Has this thread run on the processor alone that it is on. Those that it had; null when that is
/// one, or when the system does not let it.
fn runOnOne() ?Processors {
    const all = std.posix.sched_getaffinity(0) catch return null;
    if (linux.CPU_COUNT(all) < 2) return null;
    var on: usize = 0;
    if (linux.errno(linux.getcpu(&on, null)) != .SUCCESS) return null;
    var one: Processors = @splat(0);
    if (on / @bitSizeOf(usize) >= one.len) return null;
    one[on / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(on % @bitSizeOf(usize));
    linux.sched_setaffinity(0, &one) catch return null;
    return all;
}

/// Lets the process run on `all` as soon as it works, and ends when it has ended.
fn giveBack(io: Io, pid: linux.pid_t, all: Processors) void {
    while (heldBy(io, pid)) |bytes| {
        if (bytes >= works_with) return give(io, pid, &all);
        io.sleep(.fromMilliseconds(10), .awake) catch return;
    }
}

/// A thread has the processors of the one that began it. So the first thread gets `all`, and then
/// those that it began before.
fn give(io: Io, pid: linux.pid_t, all: *const Processors) void {
    linux.sched_setaffinity(pid, all) catch {};
    var path: [32]u8 = undefined;
    var threads = Io.Dir.cwd().openDir(io, std.fmt.bufPrint(&path, "/proc/{d}/task", .{pid}) catch unreachable, .{ .iterate = true }) catch return;
    defer threads.close(io);
    var each = threads.iterate();
    while (each.next(io) catch null) |thread| {
        linux.sched_setaffinity(std.fmt.parseInt(linux.pid_t, thread.name, 10) catch continue, all) catch {};
    }
}

/// The memory of its own that a process holds. Null when it has ended.
fn heldBy(io: Io, pid: linux.pid_t) ?u64 {
    var path: [32]u8 = undefined;
    var text: [256]u8 = undefined;
    const file = std.fmt.bufPrint(&path, "/proc/{d}/statm", .{pid}) catch unreachable;
    return heldIn(Io.Dir.cwd().readFile(io, file, &text) catch return null);
}

/// The same in the system's words: the pages that it has, those of them in memory, and those of
/// these that are a file's. A process that has ended has none.
fn heldIn(text: []const u8) ?u64 {
    var words = std.mem.tokenizeAny(u8, text, " \n");
    _ = words.next() orelse return null;
    const resident = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    const of_files = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
    if (resident == 0) return null;
    return (resident -| of_files) * std.heap.pageSize();
}

test "what a process holds of its own, in the system's words" {
    try testing.expectEqual(@as(?u64, 300 * std.heap.pageSize()), heldIn("9000 500 200 40 0 700 0\n"));
    try testing.expectEqual(@as(?u64, null), heldIn("0 0 0 0 0 0 0\n"));
    try testing.expectEqual(@as(?u64, null), heldIn(""));
}

test "who starts such a process keeps its own processors" {
    if (!has_rooms) return error.SkipZigTest;
    const before = try std.posix.sched_getaffinity(0);
    var started = try spawn(testing.io, .{ .argv = &.{"true"} });
    try testing.expectEqualSlices(usize, &before, &try std.posix.sched_getaffinity(0));
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try started.wait(testing.io));
}

test "a thread that the process began before it works has all processors too" {
    if (!has_rooms) return error.SkipZigTest;
    const io = testing.io;
    const Thread = struct {
        number: linux.pid_t = 0,
        began: Io.Event = .unset,
        ends: Io.Event = .unset,

        fn run(self: *@This()) void {
            _ = runOnOne();
            self.number = linux.gettid();
            self.began.set(testing.io);
            self.ends.waitUncancelable(testing.io);
        }
    };
    const all = try std.posix.sched_getaffinity(0);
    var other: Thread = .{};
    const thread = try std.Thread.spawn(.{}, Thread.run, .{&other});
    defer thread.join();
    defer other.ends.set(io);
    other.began.waitUncancelable(io);
    try testing.expectEqual(1, linux.CPU_COUNT(try std.posix.sched_getaffinity(other.number)));
    give(io, linux.getpid(), &all);
    try testing.expectEqualSlices(usize, &all, &try std.posix.sched_getaffinity(other.number));
}

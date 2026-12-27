//! A program with the two faults that the thread checker finds, for `check-llvm-parts`:
//! a variable that two threads touch with nothing between them, and two locks that they
//! take in either order. Made whole and in parts, it must have the same reports, stacks
//! and all: reports.zig compares them, and asks that the two sides of each fault stand in
//! two parts. Each side has a file of its own, and nothing here depends on time.

const std = @import("std");
const other = @import("races_other.zig");

var counter: u64 = 0;
/// Orders nothing, and so hides nothing from the checker.
var done: std.atomic.Value(u32) = .init(0);
var locks: other.Locks = .{};

noinline fn writes(value: *u64) void {
    value.* += 1;
}

noinline fn takesFirst(l: *other.Locks) void {
    _ = std.c.pthread_mutex_lock(&l.first);
    _ = std.c.pthread_mutex_lock(&l.second);
    _ = std.c.pthread_mutex_unlock(&l.second);
    _ = std.c.pthread_mutex_unlock(&l.first);
}

fn onThread() void {
    writes(&counter);
    takesFirst(&locks);
    done.store(1, .monotonic);
}

pub fn main() !void {
    const thread = try std.Thread.spawn(.{}, onThread, .{});
    while (done.load(.monotonic) == 0) std.Thread.yield() catch {};
    // Between the two sides, as the compiler comes to them.
    std.mem.doNotOptimizeAway(other.long(1));
    std.mem.doNotOptimizeAway(other.reads(&counter));
    if (!other.takesSecond(&locks)) return error.NotUnlocked;
    thread.join();
}

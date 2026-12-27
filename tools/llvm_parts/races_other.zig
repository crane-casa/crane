//! The other side of each fault in races.zig.

const std = @import("std");

pub const Locks = struct {
    first: std.c.pthread_mutex_t = .{},
    second: std.c.pthread_mutex_t = .{},
};

pub noinline fn reads(value: *const u64) u64 {
    return value.*;
}

/// A quarter of the program and more, so that what the compiler comes to before it and
/// after it is in two parts.
pub noinline fn long(value: u64) u64 {
    @setEvalBranchQuota(100_000);
    var sum = value;
    inline for (0..30_000) |i| sum = (sum ^ i) *% 3;
    return sum;
}

pub noinline fn takesSecond(l: *Locks) bool {
    _ = std.c.pthread_mutex_lock(&l.second);
    _ = std.c.pthread_mutex_lock(&l.first);
    _ = std.c.pthread_mutex_unlock(&l.first);
    return std.c.pthread_mutex_unlock(&l.second) == .SUCCESS;
}

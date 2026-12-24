//! What a host has left for one more build, and what the builds under way
//! hold of theirs. std only.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Linux, /proc/meminfo: what a new program can have, in MB.
pub fn inMeminfo(text: []const u8) ?u64 {
    _ = text;
    return null;
}

/// macOS, `vm_stat`: the free and the inactive pages, in MB.
pub fn inVmStat(text: []const u8) ?u64 {
    _ = text;
    return null;
}

/// What each process of `roots` holds with all that it started, in MB, in
/// `processes`, a line `<pid> <parent's pid> <resident KB>` for each.
pub fn held(gpa: Allocator, processes: []const u8, roots: []const i64, out: []u64) Allocator.Error!void {
    _ = .{ gpa, processes, roots };
    @memset(out, 0);
}

/// This host's memory now, in MB: what is free, and what `roots` hold.
pub fn now(gpa: Allocator, io: std.Io, roots: []const i64, out: []u64) !u64 {
    _ = .{ gpa, io, roots };
    @memset(out, 0);
    return 0;
}

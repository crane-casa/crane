//! What the recording program (counted_profile.zig) links beside Crane: from
//! its first moment a process's counters live in a file. The training pages'
//! processes end the way a browser's do - some exit, some are killed - and
//! each of them leaves what it counted.
//!
//! CRANE_COUNTERS names the directory; without it nothing is kept. The file is
//! `<process>-<n>.counters`, and the counters stand in it where they stand in
//! memory, counted from the start of their `Program.page`: the recorder finds
//! them by the program's own headers.
//!
//! LLVM's runtime for instrumented programs is not in the toolchain. It would
//! write the same counters when a program exits, and not when one is killed.

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;

/// The page that a counter's place in the file is counted from
/// (counted_profile.zig `Program.page`, whose test holds the two together).
const file_page = 64 * 1024;

/// The first counter, and the end of the last: names that the linker makes for
/// a section of this name.
const bounds = switch (builtin.object_format) {
    .elf => struct {
        extern var __start___llvm_prf_cnts: u8;
        extern var __stop___llvm_prf_cnts: u8;
        fn first() usize {
            return @intFromPtr(&__start___llvm_prf_cnts);
        }
        fn end() usize {
            return @intFromPtr(&__stop___llvm_prf_cnts);
        }
    },
    .macho => struct {
        fn first() usize {
            return @intFromPtr(@extern(*u8, .{ .name = "\x01section$start$__DATA$__llvm_prf_cnts" }));
        }
        fn end() usize {
            return @intFromPtr(@extern(*u8, .{ .name = "\x01section$end$__DATA$__llvm_prf_cnts" }));
        }
    },
    else => @compileError("no recording program for this object format"),
};

/// The code that LLVM instruments names this, so that a linker takes the
/// runtime that defines it.
export var __llvm_profile_runtime: c_int = 0;

/// Run by the loader before anything of the program's.
export const crane_keep_counters: *const fn () callconv(.c) void linksection(switch (builtin.object_format) {
    .macho => "__DATA,__mod_init_func",
    else => ".init_array",
}) = &keepCounters;

fn keepCounters() callconv(.c) void {
    const directory = c.getenv("CRANE_COUNTERS") orelse return;
    const page = std.heap.pageSize();
    const from = std.mem.alignBackward(usize, bounds.first(), page);
    const to = std.mem.alignForward(usize, bounds.end(), page);
    const offset = from % file_page;
    var path: [1024]u8 = undefined;
    var n: u32 = 0;
    const file = while (n < 100) : (n += 1) {
        const name = std.fmt.bufPrintSentinel(&path, "{s}/{d}-{d}.counters", .{ directory, c.getpid(), n }, 0) catch return;
        const fd = c.open(name, .{ .ACCMODE = .RDWR, .CREAT = true, .EXCL = true, .CLOEXEC = true }, @as(c.mode_t, 0o600));
        if (fd >= 0) break fd;
    } else return;
    defer _ = c.close(file);
    // What stands in those pages now - the program's first values, of anything
    // that shares a page with the counters - goes into the file first; then
    // the file stands in their place.
    var at = from;
    while (at < to) {
        const wrote = c.pwrite(file, @ptrFromInt(at), to - at, @intCast(offset + (at - from)));
        if (wrote <= 0) return;
        at += @intCast(wrote);
    }
    _ = c.mmap(@ptrFromInt(from), to - from, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED, .FIXED = true }, file, @intCast(offset));
}

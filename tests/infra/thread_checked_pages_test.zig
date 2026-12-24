//! A thread-checked test program on Linux grows no allocation of pages with
//! `mremap()` (tests/test_runner/runner.zig, `refuseMremap`; GitHub #1039).
//!
//! ThreadSanitizer intercepts `mmap()` and `munmap()`, and forgets what it
//! knew of the addresses that they give and take. It has no interceptor for
//! `mremap()`: of a buffer that moved it still knows the old address's last
//! writer, and takes the next buffer that is moved there, by another thread,
//! for a race with it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

test "an allocation of pages is grown by the kernel, and under the thread checks by new pages and a copy, which they see" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const pages = std.heap.page_allocator;
    const few = 4 * std.heap.pageSize();
    const memory = try pages.alloc(u8, few);
    const many = 64 * few;
    const grown = pages.rawRemap(memory, .of(u8), many, @returnAddress());
    if (grown) |moved| pages.free(moved[0..many]) else pages.free(memory);
    try testing.expectEqual(builtin.sanitize_thread, grown == null);
}

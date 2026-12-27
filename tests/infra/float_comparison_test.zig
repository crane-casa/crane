//! A comparison of two floats whose answer is asked twice (GitHub #1861).
//!
//! The compiler has a back end of its own for x86-64, and takes it for a Debug program.
//! It leaves the answer of `a == b` in the processor's flags until the branch. When the
//! answer is wanted once more afterwards it is stored first, by an `and` that sets the
//! flags anew, and the branch then goes by those. With debug information an answer that
//! has a name is stored where it is made, and the branch reads that.
//!
//! So LLVM makes the code of a Debug program without debug information (build.zig,
//! `makeWithLlvm`). The first test fails in one that the other back end made.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

noinline fn second(of: anytype) @TypeOf(of[0]) {
    return of[1];
}

/// 138 divided by `all`, when that is `a`.
noinline fn whenEqual(comptime T: type, a: T, all: T, other: *const [2]T) T {
    const is_all = a == all;
    const count = if (is_all) all else second(other);
    return if (is_all) 138 / count else 0;
}

/// The same, asked the other way round.
noinline fn unlessOther(comptime T: type, a: T, all: T, other: *const [2]T) T {
    const is_other = a != all;
    const count = if (is_other) second(other) else all;
    return if (is_other) 0 else 138 / count;
}

test "the answer of a comparison of two floats is the same when it is asked again" {
    const nan = std.math.nan(f64);
    inline for (.{ f32, f64 }) |T| {
        for ([_][3]T{ .{ 1, 1, 138 }, .{ 1, 2, 0 }, .{ nan, nan, 0 } }) |case| {
            try testing.expectEqual(case[2], whenEqual(T, case[0], case[1], &.{ 0, 3 }));
            try testing.expectEqual(case[2], unlessOther(T, case[0], case[1], &.{ 0, 3 }));
        }
    }
}

test "LLVM makes the code of a program without debug information" {
    if (!builtin.strip_debug_info) return error.SkipZigTest;
    try testing.expectEqual(std.builtin.CompilerBackend.stage2_llvm, builtin.zig_backend);
}

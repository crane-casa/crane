//! counted_program.zig's functions as a library that a C program links (counted_embedder.c,
//! counted_profile_test.zig), as libcrane is one: LLVM optimizes it once, and there is no link of Crane's that
//! would optimize it again. By the program's profile some of it runs, and the rest stands apart from that.

const std = @import("std");
const program = @import("counted_program.zig");

/// What runs, over the program's numbers.
export fn counted_sum() u64 {
    const numbers = numbersOf();
    var len: usize = numbers.len;
    std.mem.doNotOptimizeAway(&len);
    var sum: u64 = program.walk(&numbers);
    for (0..2000) |round| sum +%= program.sumOf(&numbers, len, round);
    return sum;
}

/// What no run asked for, which calls some that did.
export fn counted_unasked(len: usize) u64 {
    const numbers = numbersOf();
    if (len > numbers.len) return program.unasked(len);
    return program.mix(&numbers, len) ^ program.sumOf(&numbers, len, 1);
}

/// How often this thread has asked. A variable of a thread's own, which one part has and others name.
export fn counted_asked() u32 {
    times += 1;
    return times;
}

threadlocal var times: u32 = 0;

fn numbersOf() [1000]u32 {
    var numbers: [1000]u32 = undefined;
    for (&numbers, 0..) |*number, i| number.* = @intCast(i);
    return numbers;
}

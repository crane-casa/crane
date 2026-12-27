//! A program with one generic function, made for five types: tools/code_families.zig's test.

const std = @import("std");

fn Maker(comptime T: type) type {
    return struct {
        noinline fn make(value: T) T {
            return value +% 1;
        }
    };
}

pub fn main() void {
    inline for (.{ u8, u16, u32, u64, u128 }) |T| std.mem.doNotOptimizeAway(Maker(T).make(1));
}

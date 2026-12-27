//! A program for `check-llvm-parts`: compiled as ever, through LLVM in one process of
//! its own, and in parts. It has what a splitter can get wrong: private state that
//! several functions write, calls through a table, a jump table of block addresses,
//! thread-local state, error names, an exported second name, two names that a linker can
//! take for one, modules with their own flags, one that the build makes, and a check of
//! this file that says where it stands.

const std = @import("std");
const helper = @import("helper");
const made = @import("made");

const Fault = error{ One, Two, Three };
threadlocal var of_thread: u32 = 5;
var state: u64 = 1;
const table = [_]*const fn (u64) u64{ first, second, third };

noinline fn first(x: u64) u64 {
    state +%= x;
    return state *% 3;
}

noinline fn second(x: u64) u64 {
    of_thread += 1;
    return first(x) ^ of_thread;
}

noinline fn third(x: u64) u64 {
    return switch (x % 5) {
        0 => first(1),
        1 => second(2),
        2 => first(3),
        3 => helper.count(4),
        else => x,
    };
}

/// A labelled switch: LLVM jumps to the address of a block.
noinline fn steps(n: u32) u32 {
    var sum: u32 = 0;
    next: switch (n % 4) {
        0 => {
            sum += 1;
            if (sum > 20) return sum;
            continue :next 1;
        },
        1 => {
            sum += 2;
            continue :next 2;
        },
        2 => {
            sum += 3;
            continue :next 3;
        },
        else => {
            sum += 5;
            continue :next 0;
        },
    }
}

noinline fn fails(x: u32) Fault!u32 {
    return switch (x) {
        0 => error.One,
        1 => error.Two,
        2 => error.Three,
        else => x,
    };
}

/// Two names that are one up to `@@`, where a linker of ELF files has a version begin.
const named = struct {
    noinline fn @"an object with an @@iterator"(x: u32) u32 {
        return x *% 2;
    }
    noinline fn @"an object with an @@iterator.check"(x: u32) u32 {
        return x *% 3;
    }
};

fn exported(x: u32) callconv(.c) u32 {
    return x + 1;
}
comptime {
    @export(&exported, .{ .name = "llvm_parts_first_name" });
    @export(&exported, .{ .name = "llvm_parts_second_name" });
}
extern fn llvm_parts_second_name(x: u32) u32;

fn onThread(sum: *u64) void {
    sum.* +%= second(9) + of_thread;
}

fn write(w: *std.Io.Writer) !void {
    var sum: u64 = 0;
    for (table, 0..) |f, i| sum +%= f(i * 7);
    for (0..4) |i| if (fails(@intCast(i))) |v| {
        sum += v;
    } else |err| try w.print("{t} ", .{err});
    const thread = try std.Thread.spawn(.{}, onThread, .{&sum});
    thread.join();
    const doubled = named.@"an object with an @@iterator"(of_thread);
    const tripled = named.@"an object with an @@iterator.check"(of_thread);
    try w.print("{d} {d} {d} {d} {d} {d} {d} {s} {s} {s}\n", .{ sum, steps(3), llvm_parts_second_name(1), of_thread, helper.count(0), doubled, tripled, @typeName(Fault), made.word, @src().module });
}

/// What an object of this file has in it: the program's own work, without its start.
export fn llvm_parts_write(buffer: [*]u8, len: usize) usize {
    var w: std.Io.Writer = .fixed(buffer[0..len]);
    write(&w) catch return 0;
    return w.end;
}

pub fn main(init: std.process.Init) !void {
    var buffer: [200]u8 = undefined;
    try std.Io.File.stdout().writeStreamingAll(init.io, buffer[0..llvm_parts_write(&buffer, buffer.len)]);
}

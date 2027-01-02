//! The program that a counted profile's whole way is tried on
//! (counted_profile_test.zig): recorded, optimized with what was counted, and
//! built once more after an edit (the option `edited`).
//!
//!   counted_program record <directory>   runs itself, its counters kept there
//!   counted_program                      sums 2,000 times over 1,000 numbers, and prints the sum
//!   counted_program refuse               the same, with a length that a check in that loop refuses
//!   counted_program library              what its library makes of the numbers (counted_library.c), and the last of them
//!   counted_program never                what no run asks for that a profile is made of
//!   counted_program mix                  a length that a check in a copied function refuses (`mix`)

const std = @import("std");
const process = @import("process");
const edited = @import("options").edited;

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len == 3 and std.mem.eql(u8, args[1], "record")) {
        var environ = try init.environ_map.clone(init.gpa);
        defer environ.deinit();
        try environ.put("CRANE_COUNTERS", args[2]);
        var child = try std.process.spawn(init.io, .{ .argv = &.{args[0]}, .environ_map = &environ });
        return switch (try child.wait(init.io)) {
            .exited => |code| code,
            else => 1,
        };
    }
    var numbers: [1000]u32 = undefined;
    for (&numbers, 0..) |*number, i| number.* = @intCast(i);
    var line: [32]u8 = undefined;
    // A length that the optimizer cannot know.
    var len: usize = numbers.len;
    std.mem.doNotOptimizeAway(&len);
    // A division that the compiler brings a function for (compiler_rt's __udivti3).
    var wide: u128 = numbers.len;
    std.mem.doNotOptimizeAway(&wide);
    if (wide / len != 1) return 2;
    if (args.len == 2 and std.mem.eql(u8, args[1], "library")) {
        try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&line, "{d} {d}\n", .{ counted_library(&numbers, @intCast(len)), step(len, &numbers[len - 1], 1) }));
        return 0;
    }
    if (args.len == 2 and std.mem.eql(u8, args[1], "never")) {
        const mixed = mix(&numbers, len) ^ mix(numbers[1..], len - 1);
        return unasked(len) + counted_library_unasked(@intCast(len)) + @intFromBool(mixed == 0);
    }
    if (args.len > 1) len += 1;
    if (args.len == 2 and std.mem.eql(u8, args[1], "mix")) return @intFromBool(mix(&numbers, len) == 0);
    if (walk(&numbers) == 1) return 4; // It is not.
    if (!process.start.begin()) return 5;
    steps.install(.{ .weigh = &weigh, .least = 3, .name = "weights" });
    process.start.finish(false);
    for (numbers) |number| std.mem.doNotOptimizeAway(weighed(number));
    var sum: u64 = 0;
    for (0..2000) |round| sum +%= sumOf(&numbers, len, round);
    for (0..50) |round| std.mem.doNotOptimizeAway(twins[(round + len) & 1](&numbers));
    try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&line, "{d}\n", .{sum}));
    return 0;
}

extern fn counted_library(numbers: [*]const u32, len: u32) u64;
extern fn counted_library_unasked(len: u32) u8;

comptime {
    @export(&step, .{ .name = "counted_step", .visibility = .hidden });
}

/// As src/base/invariant.zig has it where the build has LLVM copy such functions.
const hot: std.builtin.CallingConvention = .auto;

/// Three calls of it, which no run reaches that is counted: an optimizer that is left to
/// judge copies something as long as this into none of them.
pub fn mix(numbers: []const u32, len: usize) callconv(hot) u64 {
    var mixed: u64 = 0xcbf29ce484222325;
    for (0..len) |i| {
        const number = numbers[i]; // the check that `mix` fails
        inline for (0..32) |k| mixed = std.math.rotl(u64, (mixed ^ number) *% (0x100000001b3 + 2 * k), 7 + k);
    }
    return mixed;
}

/// What no run asks for.
pub noinline fn unasked(len: usize) u8 {
    std.debug.print("{d} numbers\n", .{len});
    return 3;
}

/// What the library calls by its name, and the program too. The first argument
/// is for nobody: an optimizer that took the function for the program's own
/// would leave it out, and the library would hand over the others in the wrong
/// places.
noinline fn step(_: u64, number: *const u32, times: u64) callconv(.c) u64 {
    return number.* * times;
}

pub noinline fn sumOf(numbers: []const u32, len: usize, round: usize) u64 {
    var sum: u64 = 0;
    for (0..len) |i| {
        // Twice in a round, and in a thousand numbers.
        if (numbers[i] % 500 == 499) sum += seldom(round);
        sum += numbers[i];
        if (edited and i % 7 == 3) sum ^= round;
    }
    return sum;
}

/// A table of functions that is installed at the start, as Crane's are (src/process/hook.zig): two of them
/// nothing gives, side by side.
const Steps = struct { before: ?*const fn (u32) u32 = null, after: ?*const fn (u32) u32 = null, weigh: *const fn (u32) u32, least: usize, name: []const u8 };
var steps: process.Known(Steps) = .init(null);

fn weigh(number: u32) u32 {
    return number / 7 + 1;
}

noinline fn weighed(number: u32) usize {
    const known = steps.get() orelse return 0;
    const first = if (known.before) |before| before(number) else number;
    return @max(known.least, known.weigh(first));
}

/// Two functions of one code, each called half of the times. That they have addresses keeps them two
/// in the program's parts, and LLVM could make them one all the same (tools/llvm_parts/program_in_parts.zig).
const twins = [_]*const fn ([]const u32) u64{ &oneTwin, &otherTwin };

noinline fn oneTwin(numbers: []const u32) u64 {
    var sum: u64 = 7;
    for (numbers) |number| sum = (sum ^ number) *% 0x100000001b3;
    return sum;
}

noinline fn otherTwin(numbers: []const u32) u64 {
    var sum: u64 = 7;
    for (numbers) |number| sum = (sum ^ number) *% 0x100000001b3;
    return sum;
}

/// It has a table of the addresses of its blocks, which stands in the part of the program's
/// machine code that it stands in (tools/llvm_parts/cut.zig).
pub noinline fn walk(numbers: []const u32) u64 {
    var sum: u64 = 0;
    var at: usize = 0;
    step: switch (@as(u3, @truncate(numbers[0]))) {
        0 => {
            sum +%= 1;
            at += 1;
            if (at < numbers.len) continue :step @truncate(numbers[at]);
        },
        1 => {
            sum *%= 3;
            at += 2;
            if (at < numbers.len) continue :step @truncate(numbers[at]);
        },
        2 => {
            sum ^= numbers[at];
            at += 1;
            if (at < numbers.len) continue :step @truncate(numbers[at] >> 1);
        },
        3 => {
            sum = std.math.rotl(u64, sum, 5);
            at += 3;
            if (at < numbers.len) continue :step @truncate(numbers[at] >> 2);
        },
        4 => {
            sum -%= numbers[at];
            at += 1;
            if (at < numbers.len) continue :step @truncate(numbers[at] +% 1);
        },
        5, 6, 7 => |state| {
            sum +%= @as(u64, state) << 7;
            at += 1;
            if (at < numbers.len) continue :step @truncate(numbers[at] ^ state);
        },
    }
    return sum;
}

noinline fn seldom(round: usize) u64 {
    return if (round % 2 == 0) round else 0;
}

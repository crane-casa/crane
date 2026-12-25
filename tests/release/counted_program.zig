//! The program that a counted profile's whole way is tried on
//! (counted_profile_test.zig): recorded, optimized with what was counted, and
//! built once more after an edit (the option `edited`).
//!
//!   counted_program record <directory>   runs itself, its counters kept there
//!   counted_program                      sums 2,000 times over 1,000 numbers, and prints the sum
//!   counted_program refuse               the same, with a length that a check in that loop refuses

const std = @import("std");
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
    // A length that the optimizer cannot know.
    var len: usize = if (args.len > 1) numbers.len + 1 else numbers.len;
    std.mem.doNotOptimizeAway(&len);
    var sum: u64 = 0;
    for (0..2000) |round| sum +%= sumOf(&numbers, len, round);
    var line: [32]u8 = undefined;
    try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&line, "{d}\n", .{sum}));
    return 0;
}

noinline fn sumOf(numbers: []const u32, len: usize, round: usize) u64 {
    var sum: u64 = 0;
    for (0..len) |i| {
        // Twice in a round, and in a thousand numbers.
        if (numbers[i] % 500 == 499) sum += seldom(round);
        sum += numbers[i];
        if (edited and i % 7 == 3) sum ^= round;
    }
    return sum;
}

noinline fn seldom(round: usize) u64 {
    return if (round % 2 == 0) round else 0;
}

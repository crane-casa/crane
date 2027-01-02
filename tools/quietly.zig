//! quietly: runs a program, and says what it said only if it fails.
//!
//!   quietly <program> [argument]...
//!
//! A step of the build whose program writes to the build's own output holds that for as long as it runs, and every
//! other such step waits: the forty lints of `zig build lints`, each of which reads the tree by itself on one
//! processor, ran one after another, two minutes of each proof of a change (GitHub #2035), and so did the build's
//! fourteen checks of itself under `test` (GitHub #2627). build.zig puts this in front of each (`checksSideBySide`).
//! Its own output is an error's text and nothing else, which the build reads and shows by itself, so they run beside
//! one another, and what a check found stands together.

const std = @import("std");
const process = std.process;

/// What is left to say of a program that came to its end, and the code to end with.
const Said = struct { before: []const u8 = "", after: []const u8 = "", last: ?process.Child.Term = null, code: u8 = 0 };

fn of(result: process.RunResult) Said {
    switch (result.term) {
        .exited => |code| return if (code == 0) .{} else .{ .before = result.stdout, .after = result.stderr, .code = code },
        // It ended by no word of its own.
        else => return .{ .before = result.stdout, .after = result.stderr, .last = result.term, .code = 1 },
    }
}

pub fn main(init: process.Init) !void {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    if (argv.len < 2) return error.NoProgram;
    const said = of(try process.run(arena, init.io, .{ .argv = argv[1..] }));
    var buffer: [4096]u8 = undefined;
    var err = std.Io.File.stderr().writerStreaming(init.io, &buffer);
    for ([_][]const u8{ said.before, said.after }) |text| try err.interface.writeAll(text);
    if (said.last) |term| try err.interface.print("quietly: {s} ended by {t}\n", .{ argv[1], term });
    try err.interface.flush();
    process.exit(said.code);
}

const testing = std.testing;

test "what a program said is said again where it failed, and its code is kept" {
    const good = of(.{ .term = .{ .exited = 0 }, .stdout = @constCast("lint: nothing\n"), .stderr = @constCast("a word\n") });
    try testing.expectEqualStrings("", good.before);
    try testing.expectEqualStrings("", good.after);
    try testing.expectEqual(0, good.code);
    const bad = of(.{ .term = .{ .exited = 3 }, .stdout = @constCast("a.zig:1: error: no\n"), .stderr = @constCast("trace\n") });
    try testing.expectEqualStrings("a.zig:1: error: no\n", bad.before);
    try testing.expectEqualStrings("trace\n", bad.after);
    try testing.expectEqual(3, bad.code);
    try testing.expectEqual(null, bad.last);
}

test "a program that a signal ends is never one that passed" {
    const ended = of(.{ .term = .{ .signal = .KILL }, .stdout = @constCast("so far\n"), .stderr = @constCast("") });
    try testing.expectEqualStrings("so far\n", ended.before);
    try testing.expect(ended.last != null);
    try testing.expectEqual(1, ended.code);
}

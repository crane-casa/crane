//! The C++ library of a program and the C++ ABI library under it: exceptions,
//! type information, `dynamic_cast`, the guards of a function's statics.
//!
//! V8's archive for a Mac has the first and not the second, which V8 takes from
//! the system there since 16.0. A release of Crane loads no C++ library of the
//! system's, so Crane's build compiles one
//! (src/runtime/engines/v8/build/cxx_abi.zig). Crane's own C++ throws nothing,
//! and V8 is compiled without exceptions, so no other test would see that the
//! two do not fit. On Linux both come from Chromium, and the same holds.
//!
//! The program is cxx_runtime_program.cpp, a part of the header checks'
//! programs (header_checks_test.zig), compiled as each build compiles the
//! adapter's C++.

const builtin = @import("builtin");
const std = @import("std");
const programs = @import("header_check_programs");

const testing = std.testing;

fn run(program: []const u8, what: []const u8) !std.process.RunResult {
    return std.process.run(testing.allocator, testing.io, .{ .argv = &.{ program, what } });
}

fn expectNothingWrong(program: []const u8) !void {
    const result = try run(program, "cxx");
    defer testing.allocator.free(result.stdout);
    defer testing.allocator.free(result.stderr);
    errdefer std.debug.print("\n{s}: term {any}; it says:\n{s}{s}\n", .{ program, result.term, result.stdout, result.stderr[0..@min(result.stderr.len, 600)] });
    try testing.expectEqualStrings("0 wrong\n", result.stdout);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, result.term);
}

test "the program as it ships throws, catches and casts across its C++ library and the ABI library under it" {
    try expectNothingWrong(programs.production);
}

test "so does the library as it ships" {
    try expectNothingWrong(programs.library);
}

test "so does the bug-finding build" {
    try expectNothingWrong(programs.bug_finding);
}

test "an exception that nobody catches ends the process, and Crane's own ABI library says its type and its text" {
    const result = try run(programs.production, "uncaught");
    defer testing.allocator.free(result.stdout);
    defer testing.allocator.free(result.stderr);
    errdefer std.debug.print("\nterm {any}; stderr:\n{s}\n", .{ result.term, result.stderr[0..@min(result.stderr.len, 600)] });
    // (The program catches the signal and exits with this code: no crash report.)
    try testing.expectEqual(std.process.Child.Term{ .exited = 77 }, result.term);
    // Chromium's library, which a Linux program has, is compiled to say nothing.
    if (builtin.os.tag != .macos) return;
    try testing.expect(std.mem.indexOf(u8, result.stderr, "OwnError") != null);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "mine") != null);
}

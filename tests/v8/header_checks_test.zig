//! Which code the C sanitizer checks in each of Crane's builds (GitHub
//! #748). The shipped build - the release crane, the production WPT runner,
//! the library (libcrane.a) - leaves the checks out of V8's OWN header code
//! and of nothing else (the user, 2026-12-21, and 2026-12-22 for the library;
//! src/runtime/engines/v8/build/unchecked_headers.txt);
//! the bug-finding build has every check, V8's headers included.
//!
//! header_checks_program.cpp is compiled once for each build, by the function
//! that compiles v8_wrapper.cpp and with that build's flags, mode and
//! sanitizer (engine_build.zig `addSanitizerTestPrograms`). It loads four
//! bytes from an odd address: in Crane's own code, or inside a function that a
//! V8 header defines.

const std = @import("std");
const programs = @import("header_check_programs");

const testing = std.testing;

/// header_checks_program.cpp's `kRan` and `kStopped`.
const ran = 0;
const stopped = 77;

/// What one run of `program` in `code` does: its exit code, and whether the
/// sanitizer's runtime named the check on stderr.
const Outcome = struct { exit: u8, named: bool };

fn run(program: []const u8, code: []const u8) !Outcome {
    const result = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ program, code } });
    defer testing.allocator.free(result.stdout);
    defer testing.allocator.free(result.stderr);
    errdefer std.debug.print("\n{s} {s}: term {any}; stderr:\n{s}\n", .{ program, code, result.term, result.stderr[0..@min(result.stderr.len, 600)] });
    try testing.expect(result.term == .exited);
    return .{ .exit = result.term.exited, .named = std.mem.indexOf(u8, result.stderr, "misaligned address") != null };
}

test "the shipped build stops at undefined behaviour in Crane's own C++" {
    try testing.expectEqual(Outcome{ .exit = stopped, .named = false }, try run(programs.production, "own"));
}

test "the shipped build leaves the check out of a V8 header's code" {
    try testing.expectEqual(Outcome{ .exit = ran, .named = false }, try run(programs.production, "header"));
}

test "the library as it ships stops at undefined behaviour in Crane's own C++, and leaves the check out of a V8 header's code" {
    try testing.expectEqual(Outcome{ .exit = stopped, .named = false }, try run(programs.library, "own"));
    try testing.expectEqual(Outcome{ .exit = ran, .named = false }, try run(programs.library, "header"));
}

test "the bug-finding build names undefined behaviour in Crane's own C++" {
    try testing.expectEqual(Outcome{ .exit = stopped, .named = true }, try run(programs.bug_finding, "own"));
}

test "the bug-finding build names undefined behaviour in a V8 header's code" {
    try testing.expectEqual(Outcome{ .exit = stopped, .named = true }, try run(programs.bug_finding, "header"));
}

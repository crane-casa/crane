//! Tests that ask the runner whether pages have a process each, and tests that
//! do not (GitHub #2662). tools/test_launcher/child.zig's tests run this
//! executable and read which are noted as having asked. Index order is
//! declaration order, and one process runs them all.

const std = @import("std");
const runner = @import("root");
const testing = std.testing;

test "never asks" {}

test "asks" {
    _ = runner.pagesHaveProcesses();
}

test "says which, and leaves the setting to no program that it starts" {
    try testing.expect(testing.environ.getPosix("CRANE_TEST_PAGE_PROCESSES") == null);
    try testing.expect(std.c.getenv("CRANE_TEST_PAGE_PROCESSES") == null);
    const said = std.c.getenv("FIXTURE_IS_IN_PROCESSES") != null;
    try testing.expectEqual(said, runner.pagesHaveProcesses());
}

test "fails, and never asks" {
    return error.Expected;
}

test "is skipped, and never asks" {
    return error.SkipZigTest;
}

// What `-Dpage-processes-all` is there to find: it has the setting from somewhere else.
test "does otherwise in the second run, and never asks" {
    try testing.expect(std.c.getenv("FIXTURE_IS_IN_PROCESSES") == null);
}

// Whoever asks on a thread may be an earlier test that left the thread behind: each of this process's is noted then.
test "asks on a thread" {
    const thread = try std.Thread.spawn(.{}, struct {
        fn run() void {
            _ = runner.pagesHaveProcesses();
        }
    }.run, .{});
    thread.join();
}

test "never asks, the last" {}

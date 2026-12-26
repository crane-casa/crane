//! The held-loop variant's fixture (GitHub #1447): what the Crane test runner
//! tells a test build of the run's hold (tests/test_runner/runner.zig
//! `held_loop_ms`), which src/browser/Browser.zig reads. Run by
//! tools/test_launcher/child.zig's tests with and without the variant.
//! Not part of any suite: build.zig compiles it for the launcher's tests.

const std = @import("std");

test "each call is held for 500 ms at most" {
    try std.testing.expectEqual(@as(u64, 500), @import("root").held_loop_ms);
}

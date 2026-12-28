//! The ways in which a browser has its pages, for the tests of what is the same in each (GitHub #691).

const platform = @import("platform");

pub const Way = enum {
    /// On threads of the browser's own process.
    threads,
    /// In processes of their own: the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).
    processes,
};

/// The way of the fixtures that can have both: with `-Dspec=devtools -Dpage-processes`, in processes. A test that asks its own
/// Browser something is skipped there (`inside`).
pub const of_fixtures: Way = if (@import("page_ways_options").processes and platform.capabilities.page_processes != .unsupported) .processes else .threads;

/// The Browser that the pages are in, for a test that looks into it.
pub fn inside(comptime Host: type, host: ?*Host) error{SkipZigTest}!*Host {
    return host orelse error.SkipZigTest;
}

pub const ways: []const Way = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

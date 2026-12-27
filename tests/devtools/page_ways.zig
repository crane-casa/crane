//! The ways in which a browser has its pages, for the tests of what is the same in each (GitHub #691).

const platform = @import("platform");

pub const Way = enum {
    /// On threads of the browser's own process.
    threads,
    /// In processes of their own: the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).
    processes,
};

pub const ways: []const Way = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

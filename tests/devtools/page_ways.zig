//! The ways in which a browser has its pages, for the tests of what is the same in each (GitHub #691).

const std = @import("std");
const platform = @import("platform");

pub const Way = enum {
    /// On threads of the browser's own process.
    threads,
    /// In processes of their own: the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).
    processes,
};

/// The way of the fixtures that can have both, where their test names none: in processes with -Dpage-processes (tests/AGENTS.md
/// "The variants"). A test that asks its own Browser something is skipped there (`inside`).
pub fn ofFixtures() Way {
    return if (@import("root").pages_have_processes and platform.capabilities.page_processes != .unsupported) .processes else .threads;
}

/// The Browser that the pages are in, for a test that looks into it.
pub fn inside(comptime Host: type, host: ?*Host) error{SkipZigTest}!*Host {
    return host orelse error.SkipZigTest;
}

/// What a server is given for its pages to have a process each (`page_processes` of its options): `given` where they do, and null
/// where `each` is false. In a Crane that is built with one process for every page there is nothing to give (GitHub #2149). Where the
/// platform copies processes each is a copy of one that waits, as every tab of `crane` but its first is there: that one is started
/// here, and is the server's.
pub fn program(each: bool, given: @import("devtools").remote_renderer.Program) @FieldType(@import("devtools").ServerOptions, "page_processes") {
    if (comptime platform.capabilities.page_processes == .unsupported) return null;
    if (!each) return null;
    var its = given;
    if (comptime platform.capabilities.page_process_copies != .unsupported) its.started = its.startCopied() catch |err| std.debug.panic("there is no process to copy: {t}", .{err});
    return its;
}

/// As `program`, and each process is started, wherever it is.
pub fn startedProgram(given: @import("devtools").remote_renderer.Program) @FieldType(@import("devtools").ServerOptions, "page_processes") {
    if (comptime platform.capabilities.page_processes == .unsupported) return null;
    return given;
}

pub const ways: []const Way = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

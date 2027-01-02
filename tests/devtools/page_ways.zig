//! The ways in which a browser has its pages, for the tests of what is the same in each (GitHub #691).

const std = @import("std");
const platform = @import("platform");
const devtools = @import("devtools");

pub const Way = enum {
    /// On threads of the browser's own process.
    threads,
    /// In processes of their own: the test program itself, started again (tests/test_runner/runner.zig `bePageProcess`).
    processes,
};

/// The way of the fixtures that can have both, where their test names none: in processes with -Dpage-processes (tests/AGENTS.md
/// "The variants"). A test that asks its own Browser something is skipped there (`inside`).
pub fn ofFixtures() Way {
    return if (platform.capabilities.page_processes != .unsupported and @import("root").pagesHaveProcesses()) .processes else .threads;
}

/// The Browser that the pages are in, for a test that looks into it.
pub fn inside(comptime Host: type, host: ?*Host) error{SkipZigTest}!*Host {
    return host orelse error.SkipZigTest;
}

/// What a server is given for its pages to have a process each (`page_processes` of its options): `given` where they do, and null
/// where `each` is false. In a Crane that is built with one process for every page there is nothing to give (GitHub #2149). Where the
/// platform copies processes each is a copy of one that waits, as every tab of `crane` is there: that one is started here, and is the
/// server's.
pub fn program(each: bool, given: devtools.remote_renderer.Program) @FieldType(devtools.ServerOptions, "page_processes") {
    if (comptime platform.capabilities.page_processes == .unsupported) return null;
    if (!each) return null;
    var its = given;
    if (comptime platform.capabilities.page_process_copies != .unsupported) its.started = its.startCopied() catch |err| std.debug.panic("there is no process to copy: {t}", .{err});
    return its;
}

/// As `program`, and each process is started, wherever it is.
pub fn startedProgram(given: devtools.remote_renderer.Program) @FieldType(devtools.ServerOptions, "page_processes") {
    if (comptime platform.capabilities.page_processes == .unsupported) return null;
    return given;
}

/// As `startedProgram`, and `between` stands before the first page's process.
pub fn startedBehind(between: devtools.remote_renderer.Program.Between, given: devtools.remote_renderer.Program) @FieldType(devtools.ServerOptions, "page_processes") {
    if (comptime platform.capabilities.page_processes == .unsupported) return null;
    var its = given;
    its.started = between.stand(between.context, its.startProcess() catch |err| std.debug.panic("no process for the first page: {t}", .{err}));
    return its;
}

/// How long a page has whose client takes its tab elsewhere while a script of it runs (the server's options; GitHub #2559): as long as a test waits itself, however
/// busy the machine is (#2461), but where the test is about that. Such a one says what its page has once the script runs (`setLimits`): a page that has come to rest
/// would be left as well on a machine that gives it no time.
pub const Limits = struct {
    leave_ms: i64 = @import("give_up").default_ms,
    busy_ms: i64 = @import("give_up").default_ms,
    unseen_ms: i64 = @import("give_up").default_ms,

    /// One with an end of its own that a test may wait for.
    pub const short: Limits = .{ .leave_ms = 1, .busy_ms = 1, .unseen_ms = 1 };

    pub fn put(self: Limits, options: *devtools.ServerOptions) void {
        inline for (.{ "leave_ms", "busy_ms", "unseen_ms" }) |name| if (@hasField(devtools.ServerOptions, name)) {
            @field(options, name) = @field(self, name);
        };
    }
};

/// `options`, whose pages have the patience of a test.
pub fn patient(options: devtools.ServerOptions) devtools.ServerOptions {
    var its = options;
    (Limits{}).put(&its);
    return its;
}

/// The pages of `server` have `limits` from here on.
pub fn setLimits(server: *devtools.Server, limits: Limits) void {
    const Task = struct {
        limits: Limits,
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            self.limits.put(&its.options);
            self.is_over.set(std.testing.io);
        }
    };
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .limits = limits, .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
}

pub const ways: []const Way = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

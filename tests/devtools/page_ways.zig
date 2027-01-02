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
    /// The server's own end waits for no script of a Browser that is the test's.
    stop_wait_ms: u32 = 1,

    /// One with an end of its own that a test may wait for.
    pub const short: Limits = .{ .leave_ms = 1, .busy_ms = 1, .unseen_ms = 1 };

    pub fn put(self: Limits, options: *devtools.ServerOptions) void {
        inline for (.{ "leave_ms", "busy_ms", "unseen_ms", "stop_wait_ms" }) |name| if (@hasField(devtools.ServerOptions, name)) {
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

/// The time is over that the pages of `server` have for what they do now: for their end (`Options.close_wait_ms`), or for the script that is in a navigation's way.
/// Who waits for a page that never comes back says so once it has heard that its script has begun: half a second of a loop is five billion instructions, and on a
/// machine that gives the page no time it may be over before the loop has begun. `hasTime` ends it.
pub fn timeIsOver(server: *devtools.Server) void {
    give(server, .short, 1, true);
}

/// What a page does for its end, and a script in a navigation's way, have as long as a test waits itself, from here on.
pub fn hasTime(server: *devtools.Server) void {
    give(server, .{}, @import("give_up").floor_ms, false);
}

/// As `timeIsOver`, for a page that does not stop when it is asked to, and so is ended by the system: it is asked once more, and not for as long as an abort may
/// take (BrowserHost.abort_takes_ms). Who waits for its end says so again and again, for each step of that has a time of its own. Every other page than `target`'s
/// has as long as a test waits: where the server looks after all of them (`Server.stopHungScripts`) one that is given no processor would be taken for one that
/// hangs.
pub fn nothingStopsIt(server: *devtools.Server, target: []const u8) void {
    const Task = struct {
        target: []const u8,
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            for (its.page_watches.items) |*watch| {
                if (!(isOf(its, watch, self.target) orelse true)) {
                    watch.deadline_ms = in_no_test;
                    continue;
                }
                watch.deadline_ms = is_past;
                watch.left = @min(watch.left, 1);
            }
            self.is_over.set(std.testing.io);
        }
    };
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .target = target, .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
}

/// Of the pages that `Server.stopHungScripts` looks after the script of `target` has had its time, and it is asked to stop. From then on that page has as long as
/// a test waits for coming out of it, and each other one has that from the beginning.
pub fn scriptIsOver(server: *devtools.Server, target: []const u8) !void {
    const waiting: @import("give_up").Deadline = .default();
    while (!wasAsked(server, target)) {
        try waiting.check("a page's script to be asked to stop");
        std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}

/// None of the pages that `Server.stopHungScripts` looks after hangs, and each has as long as a test waits for saying so.
pub fn nobodyHangs(server: *devtools.Server) void {
    _ = wasAsked(server, "");
}

/// Whether the script of `target` was asked to stop, or it runs none any more; if not, it is next.
fn wasAsked(server: *devtools.Server, target: []const u8) bool {
    const Task = struct {
        target: []const u8,
        was_asked: *bool,
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            for (its.page_watches.items) |*watch| {
                if ((isOf(its, watch, self.target) orelse false) and !watch.asked) {
                    watch.deadline_ms = is_past;
                    self.was_asked.* = false;
                } else watch.deadline_ms = in_no_test;
            }
            self.is_over.set(std.testing.io);
        }
    };
    var was_asked = true;
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .target = target, .was_asked = &was_asked, .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
    return was_asked;
}

/// Moments of the server's clock, which counts from the start of the system: one that is over, and one that comes after more than thirty years.
const is_past: i64 = 0;
const in_no_test: i64 = 1 << 40;

/// Whether `watch` is of `target`'s page. Null: its tab has closed.
fn isOf(server: *devtools.Server, watch: anytype, target: []const u8) ?bool {
    const its = server.pageTargetOf(watch.context, watch.tab) orelse return null;
    return std.mem.eql(u8, its.id.slice(), target);
}

/// The processes of `server`'s pages have no longer than a tenth of a second for their own end when the server asks for it: for a page that has none.
pub fn leaveSoon(server: *devtools.Server) void {
    const Task = struct {
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            for (its.renderers.items) |remote| if (@hasField(@TypeOf(remote.*), "leave_ms")) {
                @field(remote, "leave_ms") = 100;
            };
            self.is_over.set(std.testing.io);
        }
    };
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
}

/// What keeps the page of `target` from being closed now has had its time: the listener that is asked whether the page may go, or a script in its way. The word
/// that the server says then, said once (`Server.abortEnd`). What comes behind it has as long as a test waits, whatever the machine does meanwhile.
pub fn thatIsOver(server: *devtools.Server, target: []const u8) void {
    const Task = struct {
        target: []const u8,
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            for (its.page_watches.items) |*watch| if (watch.kind != .navigation and (isOf(its, watch, self.target) orelse false)) {
                const side = watch.context.side;
                if (side.remote) |remote| {
                    remote.tell(.{ .abort_end = .{ .tab = watch.tab, .page_has_ms = 0, .since_ns = watch.since_ns } }) catch {};
                } else devtools.host_bridge.abortTabEnd(side.host, watch.tab, 0, watch.since_ns);
            };
            self.is_over.set(std.testing.io);
        }
    };
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .target = target, .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
}

fn give(server: *devtools.Server, limits: Limits, close_wait_ms: i64, is_over_now: bool) void {
    const Task = struct {
        limits: Limits,
        close_wait_ms: i64,
        is_over_now: bool,
        is_over: *std.Io.Event,

        pub fn run(self: *const @This(), its: *devtools.Server) void {
            self.limits.put(&its.options);
            its.options.close_wait_ms = self.close_wait_ms;
            // And who waits for a page already waits no longer.
            if (self.is_over_now) for (its.page_watches.items) |*watch| {
                watch.deadline_ms = is_past;
            };
            self.is_over.set(std.testing.io);
        }
    };
    var is_over: std.Io.Event = .unset;
    if (server.postTask(Task, .{ .limits = limits, .close_wait_ms = close_wait_ms, .is_over_now = is_over_now, .is_over = &is_over })) is_over.waitUncancelable(std.testing.io);
}

pub const ways: []const Way = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

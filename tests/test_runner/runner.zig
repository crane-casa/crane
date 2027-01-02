//! The Crane test runner: every test executable `zig build test` builds runs
//! its tests through it (build.zig, `useCraneTestRunner`).
//!
//! It is Zig's own runner (lib/zig/compiler/test_runner.zig of the pinned
//! 0.17 toolchain: the server mode the build runner and tools/test_launcher
//! speak, and the terminal mode for a bare run), with one addition around
//! each test: the process-state check of the approved test plan
//! (tmp/plans/test-architecture-recommendation.md section 3,
//! tmp/plans/test-launcher-design.md sections 2 and 3). Before the test it
//! takes a digest of the process's state (state.zig); after it, it takes
//! another and compares them. A field that changed is logged naming the
//! field - with `std.log.err` where the suite's checks fail tests, so the
//! test that changed it fails by name (Chromium's base::TestSuite checks
//! after every test, Gecko's leaked-window checks blamed on their test);
//! with `std.log.warn` where the suite is report-only.
//!
//! The protocol is unchanged: no message carries the digest. stderr and
//! `log_err_count` do, and the launcher keeps the text of every test that
//! did not pass.
//!
//! Poison on free (poisoning.zig, lane poison2): every test's
//! std.testing.allocator is made with SafeAllocator's
//! `check_write_after_free`, which writes 0x55 over what a test frees, and a
//! test's own DebugAllocator is `poisoning.DebugAllocator`, reached through
//! this file (`@import("root").poisoning`). `CRANE_POISON_FREES=0` turns both
//! off for a run (`poison_frees`).
//!
//! The many-Browsers variant (CRANE_TEST_MANY_BROWSERS=1, which
//! tools/test_launcher's --many-browsers sets; build.zig -Dmany-browsers):
//! from the first test on, a second, busy Browser works on another thread of
//! the process (neighbour.zig, busy_browser.zig). The runner holds it between
//! two of its iterations while it takes each digest, so the check compares
//! the process as it would without it, and fails the test during which the
//! busy Browser failed (`std.log.err`, naming it). Its log lines reach
//! `log` too, so an error it logs fails the test it ran beside.
//!
//! The held-loop variant (CRANE_TEST_HELD_LOOP=<ms>, which the launcher's
//! --held-loop sets; build.zig -Dheld-loop): each call that turns a Browser's
//! event loop loses its own time before its first turn, as on a machine that
//! has none to spare. The runner keeps the number (`held_loop_ms`), and the
//! Browser of a test build asks for it (GitHub #1447).
//!
//! The page-processes variant (CRANE_TEST_PAGE_PROCESSES=1; build.zig
//! -Dpage-processes): the remote end's tests have a process for each page
//! (`pagesHaveProcesses`, which tests/devtools/page_ways.zig asks for; GitHub
//! #691).
//!
//! Not a test file: build.zig copies this directory beside the suite's
//! generated `suite.zig` and points the executable's `test_runner` here.

const builtin = @import("builtin");
const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const panic = std.debug.panic;
const state = @import("state.zig");
const neighbour_mod = @import("neighbour.zig");
const busy_browser = @import("busy_browser.zig");
const engine_checks = @import("engine_checks.zig");
const suite = @import("suite.zig");
const unwind_table = @import("unwind_table.zig");

/// Poison on free, for every allocator a test checks memory with: a test
/// file reaches it as `@import("root").poisoning` - its `DebugAllocator` is
/// the one a test makes for itself (a Browser per thread in a race test).
pub const poisoning = @import("poisoning.zig");

/// How a test looks into a page that has a process of its own (GitHub #691).
pub const page_look = @import("page_look.zig");

/// What the process logged at warn and above, by scope: a test file reaches
/// it as `@import("root").logs`. A test that asserts a path logs no warning
/// reads its scope's count before and after the steps it checks
/// (`warnings(.scope)`). Every thread of the process counts - a Browser's
/// own thread included - except the many-Browsers variant's busy Browser,
/// whose logs belong to no test. A count only rises (GitHub #612: an
/// observer callback a host abort ended logged a warning, which nothing
/// could read).
pub const logs = struct {
    /// A scope's count: one container per scope, made at compile time.
    fn Scope(comptime scope: @EnumLiteral()) type {
        return struct {
            const name = @tagName(scope);
            // process-wide: a count of log lines, raised by every thread
            // that logs in `scope`, read by the tests; never reset.
            var warnings: std.atomic.Value(usize) = .init(0);
        };
    }

    /// How many lines `scope` has logged at warn or above so far.
    pub fn warnings(comptime scope: @EnumLiteral()) usize {
        return Scope(scope).warnings.load(.monotonic);
    }

    fn count(comptime message_level: std.log.Level, comptime scope: @EnumLiteral()) void {
        if (@backingInt(message_level) > @backingInt(std.log.Level.warn)) return;
        _ = Scope(scope).warnings.fetchAdd(1, .monotonic);
    }
};

// process-wide: decided once, in `main`, from CRANE_POISON_FREES, before the
// first test and the first thread, and only read after - by each test's
// std.testing.allocator (`initTestAllocator`) and by every
// `poisoning.DebugAllocator` (`poisoning.processPoisons`), the busy Browser's
// on its own thread included.
/// Whether this process poisons what its tests free (`poisoning.enabled`).
pub var poison_frees: bool = poisoning.by_default;

/// No thread-local signal stack, as every production root (tools/crane.zig,
/// src/webdriver/main.zig, tests/wpt_runner/main.zig, src/lib_exports.zig,
/// tools/gc_bench.zig): Zig std's default (`signal_stack_size`, 1 << 18) is
/// a 256 KB thread-local array, so a test executable carried a ~257 KB
/// static TLS block where production's is under 1 KB
/// (tools/thread_local_size_budget.txt). On Linux glibc puts a thread's
/// static TLS inside its stack, so a thread made with a small stack fails to
/// start: V8's CPU profiler makes its ProfilerEventsProcessor thread with a
/// 64 KB stack, and console.profile with the Profiler domain on was a fatal
/// "Check failed: processor_->StartSynchronously()" in every test executable
/// on Linux, never in production (lane tpf, server1, 2026-11-22). Test
/// executables share production's thread-local layout: build.zig holds them
/// to the same budget.
pub const std_options: std.Options = .{
    .logFn = log,
    .log_level = compiled_log_level,
    .signal_stack_size = null,
};

/// -Dtest-log-level (build.zig, useCraneTestRunner), or null. Public for
/// tests/infra/test_log_level_test.zig, which pins the defaults below.
pub const test_log_level_option: ?std.log.Level = suite.log_level_option;

/// The level below which every `std.log` call is compiled out: .info unless
/// -Dtest-log-level says otherwise. A Debug build's default, .debug, analyses
/// and emits every `log.debug` site - hundreds, many in the generic binding
/// code - in every test executable, for output the runner never prints (lane
/// compiletime1).
const compiled_log_level: std.log.Level = test_log_level_option orelse .info;

/// The level the runner prints at while a test runs (`testing.log_level`,
/// which a test may lower): .warn, or -Dtest-log-level's level, so a local
/// diagnosis built with -Dtest-log-level=debug prints its debug logs.
const printed_log_level: std.log.Level = test_log_level_option orelse .warn;

/// Atomic: the many-Browsers variant's busy Browser logs from its own thread.
var log_err_count: std.atomic.Value(usize) = .init(0);
var fba: std.heap.FixedBufferAllocator = .init(&fba_buffer);
var fba_buffer: [8192]u8 = undefined;
var stdin_buffer: [4096]u8 = undefined;
var stdout_buffer: [4096]u8 = undefined;
var stdin_reader: Io.File.Reader = undefined;
var stdout_writer: Io.File.Writer = undefined;
const runner_threaded_io: Io = Io.Threaded.global_single_threaded.io();

/// The many-Browsers variant's busy Browser, when the environment asks for
/// it (`configureNeighbour`); started before the first test runs.
var neighbour: neighbour_mod.Neighbour = .init(runner_threaded_io, .{ .iterate = busy_browser.iterate });
var neighbour_wanted = false;

/// The held-loop variant: how long, in milliseconds, a call that turns a
/// Browser's event loop is held at most, before its first turn. 0: no call is.
/// src/browser/Browser.zig reads it in a test build (`RunProbe`).
pub var held_loop_ms: u64 = 0;

comptime {
    // Zig's backends that need the simple runner (std's `need_simple`) are
    // not Crane's: every Crane test executable is built by LLVM.
    switch (builtin.zig_backend) {
        .stage2_aarch64, .stage2_loongarch, .stage2_powerpc, .stage2_riscv64 => @compileError("the Crane test runner needs the LLVM backend"),
        else => {},
    }
    if (builtin.fuzz) @compileError("fuzzing runs under Zig's own test runner; build without the Crane test runner");
    if (builtin.sanitize_thread and builtin.os.tag == .linux) @export(&refuseMremap, .{ .name = "mremap" });
}

/// libc's `mremap()` in a thread-checked test program on Linux: it always
/// says that there is no room (GitHub #1039). ThreadSanitizer intercepts
/// `mmap()` and `munmap()`, and forgets what it knew of the addresses that
/// they give and take; it has no interceptor for `mremap()`. Of an allocation
/// that moved it still knows who last wrote to the old address, and takes the
/// next allocation that is moved there, by another thread, for a race with
/// that writer. Refused, the allocators grow the other way they have (new
/// pages, a copy, the old pages given back), which it sees whole.
/// A suppression would hide every race with an allocator in its stack.
/// Pinned by tests/infra/thread_checked_pages_test.zig.
fn refuseMremap(old_address: ?*anyopaque, old_len: usize, new_len: usize, flags: c_int) callconv(.c) ?*anyopaque {
    _ = .{ old_address, old_len, new_len, flags };
    std.c._errno().* = @backingInt(std.c.E.NOMEM);
    return std.c.MAP_FAILED;
}

pub fn main(init: std.process.Init.Minimal) void {
    // The process's own Io.Threaded, first, for the process's life - as
    // std.start makes one before `main` for every production root
    // (start.zig callMain). Its init installs std's no-op SIGPIPE and SIGIO
    // handlers, so each test's own std.testing.io_instance finds them and
    // puts them back at the test's end: neither disposition changes again in
    // this process. Without it every test's end put SIG_DFL back - both
    // flipped at each test's start and end, and between tests a SIGPIPE
    // killed the process. On macOS a disposition written while that signal
    // is being delivered to another thread is a crash there (xnu
    // kern_sig.c setsigvec writes the action before it clears pending
    // instances, and postsig_locked reads it again: SIG_DFL kills, SIG_IGN
    // jumps to 0x1; GH #228). Chrome sets SIGPIPE once at start and nothing
    // changes it after (content/app/content_main.cc SetupSignalHandlers).
    // Never deinited: its deinit would put SIG_DFL back while the engine's
    // threads still run, and the process's end needs nothing back. It
    // starts no thread (workers start with the first concurrent task, and
    // nothing gives it one), so `startEngineOnce`'s count is unchanged.
    var process_threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
    _ = &process_threaded;
    reportTraps();
    // The engine's part of the process start is `startEngineOnce`: before
    // the first test and before any thread exists, never here - a process
    // the launcher only asks for its tests' names runs no test and starts no
    // engine. How many threads the process has now is what it must still
    // have then.
    if (suite.engine != null) threads_at_main = threadCount();
    const args = init.args.toSlice(fba.allocator()) catch |err| panic("unable to parse command line args: {t}", .{err});

    if (args.len >= 2 and std.mem.eql(u8, args[1], "--type=page")) {
        for (args[2..]) |arg| {
            if (std.mem.eql(u8, arg, "--ends-on-purpose")) endAsTheSystemSays();
            if (std.mem.eql(u8, arg, "--has-another-thread")) has_another_thread = true;
            // (The arguments live as long as the process.)
            if (std.mem.startsWith(u8, arg, page_look.argument)) looked_into_by = arg[page_look.argument.len..];
        }
        bePageProcess(init.environ);
    }

    for (args[1..]) |arg| if (std.mem.eql(u8, arg, "--remote-debugging-pipe")) beBrowser(init.environ, args[1..]);

    var listen = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--listen=-")) {
            listen = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            testing.random_seed = std.fmt.parseUnsigned(u32, arg["--seed=".len..], 0) catch
                @panic("unable to parse --seed command line argument");
        } else if (std.mem.startsWith(u8, arg, "--cache-dir")) {
            // Only fuzzing reads it.
        } else {
            panic("unrecognized command line argument: {s}", .{arg});
        }
    }

    poison_frees = poisoning.enabled(init.environ.getPosix(poisoning.env_var));
    state.configure(init.environ);
    configureNeighbour(init.environ);
    configureHeldLoop(init.environ);
    page_processes.main_thread = std.Thread.getCurrentId();
    page_processes.are_there = takeOut(init.environ, "CRANE_TEST_PAGE_PROCESSES");

    if (listen) {
        letTheLauncherLook();
        return mainServer(init) catch |err| panic("internal test runner failure: {t}", .{err});
    } else {
        return mainTerminal(init);
    }
}

/// The launcher asks a debugger for this process's stacks when a test reaches its limit (tools/test_launcher/standing.zig). Linux with Yama
/// lets only a process look that started this one, and the debugger is the launcher's other child.
fn letTheLauncherLook() void {
    if (builtin.os.tag != .linux) return;
    // (Without Yama: an error, and nothing is needed.)
    _ = std.os.linux.prctl(@backingInt(std.os.linux.PR.SET_PTRACER), std.os.linux.PR.SET_PTRACER_ANY, 0, 0, 0);
}

/// The page-processes variant (the file comment says what it is), and who asked for it.
const PageProcesses = struct {
    are_there: bool = false,
    main_thread: std.Thread.Id = 0,
    /// Since the last test began: on the test's own thread, and on another.
    was_asked: std.atomic.Value(bool) = .init(false),
    was_asked_elsewhere: std.atomic.Value(bool) = .init(false),
};
var page_processes: PageProcesses = .{};

/// Whether the tests' pages have a process each in this run. Nothing else says it: the runner takes the setting out of its environment, so a program that a
/// test starts has none of it either. So whoever does not ask does the same in both runs of a suite, and the launcher hears who asked, and has the others run
/// once (tools/test_launcher/asked.zig; GitHub #2662).
pub fn pagesHaveProcesses() bool {
    const elsewhere = std.Thread.getCurrentId() != page_processes.main_thread;
    (if (elsewhere) &page_processes.was_asked_elsewhere else &page_processes.was_asked).store(true, .release);
    return page_processes.are_there;
}

/// Takes `name` out of the environment of this process, for whoever reads it from here on: std's own readers have the list already, as the C library has, so
/// its entry becomes one more of another's. No other thread runs yet. Returns whether it was there.
fn takeOut(environ: std.process.Environ, comptime name: [:0]const u8) bool {
    if (environ.getPosix(name) == null) return false;
    if (comptime builtin.os.tag == .windows) return true;
    const entries: []?[*:0]const u8 = @constCast(environ.block.slice);
    for (entries, 0..) |*entry, i| if (std.mem.startsWith(u8, std.mem.span(entry.*.?), name ++ "=")) {
        entry.* = if (entries.len == 1) "CRANE_TEST=1" else entries[if (i == 0) 1 else 0];
    };
    return true;
}

/// Tells the launcher which tests may have asked: the one at `index`, and each that this process has run (`runs`) where a thread asked, which an
/// earlier one may have left behind.
fn sayWhoAsked(server: *std.zig.Server, index: u32, runs: []const u32) !void {
    const own = page_processes.was_asked.swap(false, .acq_rel);
    if (page_processes.was_asked_elsewhere.swap(false, .acq_rel)) {
        for (runs, 0..) |count, i| if (count != 0) try server.serveU32Message(asked_tag, @intCast(i));
    } else if (own) try server.serveU32Message(asked_tag, index);
}

/// No message of Zig's own: tools/test_launcher/child.zig reads it, and the build runner, which starts no test program itself, never sees it.
pub const asked_tag: std.zig.Server.Message.Tag = @fromBackingInt(0x6b736163);

/// In a page's process: the name of the socket where the test waits that may look into it (page_look.zig).
var looked_into_by: ?[]const u8 = null;

/// In a page's process: it has a thread more than a page's has, for as long as it is there, so one that waits to be copied gives no copy.
var has_another_thread = false;

fn standForGood() void {
    while (true) _ = pause();
}

extern "c" fn pause() c_int;

/// A test's browser started this very program as a page's process (GitHub #691,
/// devtools.renderer_process): it runs no test, and ends with the browser.
fn bePageProcess(environ: std.process.Environ) noreturn {
    // (Nor does a program with no engine: src/webdriver's own tests have devtools among their roots. Nor one that is built with every page in
    // the one process, GitHub #2149.)
    const built_in = comptime suite.links_engine and if (suite.platform) |platform| platform.capabilities.page_processes != .unsupported else false;
    if (built_in) inline for (suite.roots) |root| if (comptime std.mem.eql(u8, root[0], "src/devtools/")) {
        // hasdecl: the devtools module of a build without CDP has none of it.
        if (comptime @hasDecl(root[1], "renderer_process")) {
            startEngineOnce(environ);
            if (has_another_thread) (std.Thread.spawn(.{}, standForGood, .{}) catch |err| panic("a page's process could not start another thread: {t}", .{err})).detach();
            const bridge = root[1].host_bridge;
            const Look = struct {
                fn started(host: *bridge.BrowserHost, _: ?root[1].renderer_process.LogSink) void {
                    page_look.attend(bridge.Browser, host, looked_into_by.?);
                }
            };
            const hooks: root[1].renderer_process.Hooks = if (looked_into_by != null) .{ .started = Look.started } else .{};
            root[1].renderer_process.main(std.heap.c_allocator, hooks) catch |err| panic("a page's process could not start: {t}", .{err});
        }
    };
    panic("this suite has no page's process", .{});
}

/// A test started this very program as the browser of a WebDriver session (GitHub #2610, src/webdriver/child.zig), with `crane`'s words: it runs no test,
/// and is, of `crane`, a Browser and a DevTools server on the pipe and on a port.
fn beBrowser(environ: std.process.Environ, words: []const [:0]const u8) noreturn {
    const built_in = comptime suite.links_engine and if (suite.platform) |platform| platform.capabilities.page_processes != .unsupported else false;
    if (built_in) inline for (suite.roots) |root| if (comptime std.mem.eql(u8, root[0], "src/devtools/")) {
        // hasdecl: as in `bePageProcess`.
        if (comptime @hasDecl(root[1], "renderer_process")) {
            startEngineOnce(environ);
            const is = struct {
                fn said(all: []const [:0]const u8, word: []const u8) bool {
                    for (all) |one| if (std.mem.eql(u8, one, word)) return true;
                    return false;
                }
            }.said;
            const bridge = root[1].host_bridge;
            const config: bridge.BrowserConfig = .{ .snapshot_path = "", .enable_automation = is(words, "--enable-automation"), .accept_insecure_certs = is(words, "--accept-insecure-certs"), .enable_test_utils = is(words, "--enable-test-utils") };
            const host = bridge.BrowserHost.start(std.heap.c_allocator, config) catch |err| panic("a test's browser could not start: {t}", .{err});
            const server = root[1].Server.start(std.heap.c_allocator, .{ .port = 0, .pipe = .{}, .default_host = host, .context_config = config }) catch |err| panic("the DevTools server of a test's browser could not start: {t}", .{err});
            var buffer: [160]u8 = undefined;
            std.debug.print("DevTools listening on {s}\n", .{server.browserUrl(&buffer)});
            server.waitUntilClosed();
            server.stop();
            host.stop();
            std.process.exit(0);
        }
    };
    panic("this suite has no browser to be", .{});
}

/// In a page's process that a test ends by a fault or a signal, to see what the browser says of it:
/// nobody prints a trace, and the end is that signal's.
fn endAsTheSystemSays() void {
    if (comptime !std.debug.have_segfault_handling_support or builtin.os.tag == .windows) return;
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 };
    for ([_]std.posix.SIG{ .SEGV, .ILL, .BUS, .FPE, .TRAP }) |signal| std.posix.sigaction(signal, &action, null);
}

/// SIGTRAP reported as std reports the other faults. A check of the engine's own
/// that fails ends the process so, and says nothing (GitHub #51: V8 is compiled
/// as Chrome's is); arm64's `@trap()` does too. std's start leaves the signal to
/// the system, and the launcher would know its name alone.
fn reportTraps() void {
    if (comptime !std.debug.have_segfault_handling_support or builtin.os.tag == .windows) return;
    const action: std.posix.Sigaction = .{
        .handler = .{ .sigaction = atTrap },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.SIGINFO | std.posix.SA.RESETHAND | std.posix.SA.ONSTACK,
    };
    std.posix.sigaction(.TRAP, &action, null);
}

fn atTrap(_: std.posix.SIG, _: *const std.posix.siginfo_t, context: ?*anyopaque) callconv(.c) noreturn {
    const cpu: ?std.debug.cpu_context.Native = std.debug.cpu_context.fromPosixSignalContext(context);
    const pc: ?usize = if (cpu) |*c| c.getPc() else null;
    if (suite.failed_checks) |list| if (pc) |at| {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        if (engine_checks.ownCheck(arena.allocator(), runner_threaded_io, at, list)) |found| {
            if (found) |here| std.debug.print("a check of the engine's failed: {s}: {s}\n    in {s}{s}{s}\n", .{ here.check.place, here.check.statement, here.function, if (here.check.through.len > 0) ", inlined into " else "", here.check.through });
        } else |err| std.debug.print("the engine's checks cannot be read ({s}): {t}\n", .{ list, err });
    };
    std.debug.defaultHandleSegfault(pc, "Trace/breakpoint trap", if (cpu) |*c| c else null);
}

/// Whether `startEngineOnce` has run.
var engine_start_done = false;

/// The process start's platform and engine steps, done once, before the
/// process's first test and before any thread exists - a test's, the busy
/// Browser's, V8's
/// own workers: the engine's per-process state that only threads created
/// after it inherit (engine protocol initializeBeforeThreadCreation; V8's
/// thread isolation key on x86-64 Linux), as every Crane host's main does
/// first. A suite's tests start V8 on whichever thread comes first, and
/// every thread then has access. So a test may assume it, as it may assume
/// anything the process start makes; nothing the runner does before its
/// first test starts a thread (its own Io is single-threaded, and the
/// terminal mode's progress thread starts after this).
///
/// Before the first test, not first in `main`: the launcher's listing run -
/// the process it asks only for its tests' names (tools/test_launcher
/// child.zig, `queryMetadata`) - runs no test, so it starts no engine. That
/// process has the launcher's own environment, none of a test child's: in a
/// -Dsanitize-thread build a V8 started there printed the sanitizer's
/// reports of V8's own worker threads, unsuppressed, into every log (four
/// per listing run; lane build3, 2026-11-13).
///
/// CRANE_TEST_ENGINE_EARLY=0 skips it, as a host that never calls it does:
/// build.zig runs tests-v8's platform start tests that way too
/// (`addEngineLateRun`), so the fallback - V8 without thread isolation,
/// started on a later thread beside others - stays tested.
fn startEngineOnce(environ: std.process.Environ) void {
    if (engine_start_done) return;
    engine_start_done = true;
    loadModuleListOnce();
    // The platform's part first, as every host's main does it beside its
    // signal stack: what a thread takes when it first runs - glibc's one
    // shared malloc arena - before the engine's step starts its workers
    // (platform.initializeBeforeThreadCreation; lane retain1). In every
    // suite that imports the platform, engine or not, early or late.
    if (suite.platform) |platform| platform.initializeBeforeThreadCreation();
    const engine = suite.engine orelse return;
    if (!engineEarly(environ)) return;
    // "Before any thread exists" is checked, not assumed: the process has
    // the threads it had when main began (its main thread; whatever else a
    // runtime under it keeps is counted on both sides). A thread started by
    // anything the runner does before its first test would miss the
    // engine's per-process state - V8 would then have to run without thread
    // isolation, or fault - so it fails here, in every test process of every
    // suite that links the engine, by name.
    if (threads_at_main) |at_main| {
        if (threadCount()) |now| {
            if (now != at_main) panic("the test runner started a thread before the engine's process start: {d} thread(s) when main began, {d} before the first test. engine.initializeBeforeThreadCreation must run before any thread exists: start nothing before `startEngineOnce` (tests/test_runner/runner.zig)", .{ at_main, now });
        }
    }
    engine.initializeBeforeThreadCreation();
}

/// The process's module list, as std.debug keeps it for unwinding and
/// symbolizing (`std.debug.SelfInfo`), loaded once while the process still
/// has only the threads it had when main began - before the engine's process
/// start, V8's workers and any test's thread.
///
/// Zig loads that list the first time a stack is captured (on x86-64 Linux
/// every capture unwinds through DWARF: `SelfInfo.unwindFrame` ->
/// `findModule`), through `dl_iterate_phdr`, and its callback is
/// instrumented Zig under -Dsanitize-thread: it appends to a list, and the
/// append's memcpy enters the sanitizer, which wants a mutex of its own.
/// glibc runs that callback holding its loader lock. A V8 worker thread that
/// "races" as the workers start (V8's absl::Mutex is invisible to the
/// sanitizer) builds a report - suppressed, but symbolized first - holding
/// the sanitizer's locks, and its symbolizer refreshes the module list
/// through `dl_iterate_phdr` too: two threads, the two locks in opposite
/// orders, and the test process sleeps until the launcher's timeout. About
/// 1 engine test process in 900 hung that way under the sanitizer (lane
/// build3, 2026-11-13: docs/lessons/testing-a-suppressed-sanitizer-report-
/// still-symbolizes-and-can-deadlock-on-the-loader-lock.md; lane flk4,
/// 2026-11-22: tests-v8's "a navigation that leaves much behind ..." timed
/// out at 1,200 s once and passed alone twice).
///
/// Loaded here, the list is never loaded by a test's capture beside a
/// worker's report: `findModule` rebuilds it only for an address outside
/// every module it knows (code a library loaded later), which a test thread's
/// frames - Zig's and libc's - are not. The list is std.debug's own (its
/// debug-info allocator, an arena of the page allocator), not a test
/// allocator's, so no state check sees it. Done in every build: it costs one
/// walk of the loaded modules per test process, and keeps one process start.
///
/// With it goes the table that std.debug finds the program's functions in, which
/// it would make itself at the first capture, at a hundred times the cost
/// (unwind_table.zig).
fn loadModuleListOnce() void {
    if (std.debug.SelfInfo == void) return;
    const self_info = std.debug.getSelfDebugInfo() catch return;
    _ = self_info.getModuleName(std.Options.debug_io, @returnAddress()) catch {};
    unwind_table.give(self_info, @returnAddress());
}

/// How many threads this process has when `main` begins (`threadCount`).
var threads_at_main: ?usize = null;

/// How many threads this process has now: the entries of /proc/self/task.
/// Null where the system has no such listing (macOS) or it cannot be read -
/// the check that uses it is then not made there; the pool's Linux host
/// makes it in every gate.
fn threadCount() ?usize {
    if (builtin.os.tag != .linux) return null;
    var tasks = Io.Dir.cwd().openDir(runner_threaded_io, "/proc/self/task", .{ .iterate = true }) catch return null;
    defer tasks.close(runner_threaded_io);
    var count: usize = 0;
    var entries = tasks.iterate();
    while (entries.next(runner_threaded_io) catch return null) |_| count += 1;
    return count;
}

/// Whether the process start makes the engine's per-process state before any
/// thread (engine.initializeBeforeThreadCreation): unless the environment
/// says CRANE_TEST_ENGINE_EARLY=0.
fn engineEarly(environ: std.process.Environ) bool {
    const value = environ.getPosix("CRANE_TEST_ENGINE_EARLY") orelse return true;
    return !std.mem.eql(u8, value, "0");
}

/// The many-Browsers variant, from the environment the launcher gives its
/// children (tools/test_launcher child.zig, `many_browsers_variable`).
fn configureNeighbour(environ: std.process.Environ) void {
    const value = environ.getPosix("CRANE_TEST_MANY_BROWSERS") orelse return;
    if (value.len == 0 or std.mem.eql(u8, value, "0")) return;
    if (suite.browser == null) {
        // A suite with no Browser to run (no V8, or built without
        // -Dmany-browsers, which adds the browser module): said once per
        // process, and the tests run as usual.
        std.debug.print("test runner ({s}): CRANE_TEST_MANY_BROWSERS is set, but this executable has no Browser (build it with -Dmany-browsers; a suite that links no V8 cannot run one) - the tests run without the busy Browser\n", .{suite.name});
        return;
    }
    neighbour_wanted = true;
}

/// The held-loop variant, from the environment the launcher gives its children
/// (tools/test_launcher child.zig, `held_loop_variable`).
fn configureHeldLoop(environ: std.process.Environ) void {
    const value = environ.getPosix("CRANE_TEST_HELD_LOOP") orelse return;
    held_loop_ms = std.fmt.parseUnsigned(u32, value, 10) catch
        panic("CRANE_TEST_HELD_LOOP={s}: expected a number of milliseconds", .{value});
}

/// Starts the busy Browser before the first test, not at process start: the
/// launcher's process that only lists the tests never runs one.
fn startNeighbourOnce() void {
    if (!neighbour_wanted or neighbour.running()) return;
    neighbour.start() catch |err| panic("the many-Browsers variant could not start its busy Browser's thread: {t}", .{err});
    // A test's hook override is a statement about the whole process: from its
    // first override to its last restore the busy Browser waits between two
    // iterations, so it neither races the slot's write nor runs on the
    // test's fake (src/dom/hook.zig; Chromium's ScopedFeatureList holds its
    // process-wide override for its scope).
    if (suite.dom) |dom| {
        _ = dom.process_start.observeOverridesForTest(.{
            .ctx = &neighbour,
            .first_made = &neighbour_mod.Neighbour.holdFor,
            .last_restored = &neighbour_mod.Neighbour.releaseFor,
        });
    }
}

/// Ends the busy Browser before the process exits: an exit with the thread
/// mid-iteration would tear the engine down under it.
fn stopNeighbour() void {
    neighbour.stop();
}

/// After a test: whether the busy Browser failed while it ran (called while
/// held). A failure fails the test it ran beside - as a race under
/// ThreadSanitizer is blamed on the running test - naming the busy Browser,
/// so the report says which side failed.
fn checkNeighbour(test_name: []const u8) void {
    if (!neighbour.running()) return;
    const got = neighbour.take();
    const failure = got.failure orelse return;
    std.log.scoped(.many_browsers).err("the busy Browser on another thread failed during {s}: iteration {d}: {t}: {s}{s}", .{
        test_name,
        failure.iteration,
        failure.err,
        failure.message(),
        if (got.more_failures != 0) " (and later iterations failed too)" else "",
    });
}

/// One test, with the state check around it. The digest before is taken
/// after the test's allocator and Io are made and the one after before they
/// end, so neither sees the other's allocations; the digests themselves
/// allocate nothing from the test's allocator. Each digest is taken with
/// the busy Browser held between two of its iterations, when it has
/// nothing alive.
fn runOne(test_fn: std.lang.TestFn, index: u32) anyerror!void {
    startNeighbourOnce();
    neighbour.hold();
    state.before();
    // What failed before this test started (between tests) is not its.
    if (neighbour.running()) _ = neighbour.take();
    neighbour.release();
    const result = test_fn.func();
    neighbour.hold();
    state.after(index, test_fn.name);
    checkNeighbour(test_fn.name);
    neighbour.release();
    return result;
}

/// A test's std.testing.allocator, made before each test and checked for
/// leaks after it: Zig's own runner's SafeAllocator, canary and all, with
/// `check_write_after_free` - its free writes 0x55 over every allocation in
/// a bucket and its bucket release checks nothing wrote after - unless
/// CRANE_POISON_FREES=0 (`poison_frees`). Larger allocations are unmapped
/// when freed either way.
fn initTestAllocator() void {
    testing.allocator_instance = .init(std.heap.page_allocator, .{
        .canary = 0xc3a701ba,
        .check_write_after_free = poison_frees,
    });
}

fn mainServer(init: std.process.Init.Minimal) !void {
    stdin_reader = .initStreaming(.stdin(), runner_threaded_io, &stdin_buffer);
    stdout_writer = .initStreaming(.stdout(), runner_threaded_io, &stdout_buffer);
    var server: std.zig.Server = .{
        .in = &stdin_reader.interface,
        .out = &stdout_writer.interface,
    };
    try server.serveStringMessage(.zig_version, builtin.zig_version_string);

    // A test that this process runs again draws something else from its seed (the launcher's verify mode,
    // the only one that repeats a test in one process). The first time it has the seed that it was given.
    const first_seed = testing.random_seed;
    const runs = try std.heap.page_allocator.alloc(u32, builtin.test_functions.len);
    @memset(runs, 0);
    var last: u32 = 0;

    while (true) {
        const hdr = try server.receiveMessage();
        switch (hdr.tag) {
            .exit => {
                try sayWhoAsked(&server, last, runs);
                stopNeighbour();
                return std.process.exit(0);
            },
            .query_test_metadata => {
                // This allocator keeps stacks too.
                loadModuleListOnce();
                var sa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
                defer if (sa.deinit() != 0) @panic("internal test runner memory leak");
                const gpa = sa.allocator();

                var string_bytes: std.ArrayList(u8) = .empty;
                defer string_bytes.deinit(gpa);
                try string_bytes.append(gpa, 0); // Reserve 0 for null.

                const test_fns = builtin.test_functions;
                const names = try gpa.alloc(u32, test_fns.len);
                defer gpa.free(names);
                const expected_panic_msgs = try gpa.alloc(u32, test_fns.len);
                defer gpa.free(expected_panic_msgs);

                for (test_fns, names, expected_panic_msgs) |test_fn, *name, *expected_panic_msg| {
                    name.* = @intCast(string_bytes.items.len);
                    try string_bytes.ensureUnusedCapacity(gpa, test_fn.name.len + 1);
                    string_bytes.appendSliceAssumeCapacity(test_fn.name);
                    string_bytes.appendAssumeCapacity(0);
                    expected_panic_msg.* = 0;
                }

                try server.serveTestMetadata(.{
                    .names = names,
                    .expected_panic_msgs = expected_panic_msgs,
                    .string_bytes = string_bytes.items,
                });
            },

            .run_test => {
                // The first test of the process: the engine's process start,
                // before anything of the test exists.
                startEngineOnce(init.environ);
                testing.environ = init.environ;
                initTestAllocator();
                testing.io_instance = .init(testing.allocator, .{
                    .argv0 = .init(init.args),
                    .environ = init.environ,
                });
                log_err_count.store(0, .monotonic);
                const index = try server.receiveBody_u32();
                const test_fn = builtin.test_functions[index];
                testing.random_seed = first_seed +% runs[index];
                // (What a thread of an earlier test's asked behind its end.)
                try sayWhoAsked(&server, last, runs);
                last = index;
                runs[index] += 1;

                // let the build server know we're starting the test now
                try server.serveStringMessage(.test_started, &.{});

                const TestResults = std.zig.Server.Message.TestResults;
                const status: TestResults.Status = if (runOne(test_fn, index)) |v| s: {
                    v;
                    break :s .pass;
                } else |err| switch (err) {
                    error.SkipZigTest => .skip,
                    else => s: {
                        // The error's name, then its trace: the launcher
                        // shows what a test printed before its result, and
                        // the trace names no error when it began on a
                        // thread the test made and crossed back as a value -
                        // the test's own trace then starts at that return
                        // (lane flakes9: a tests-browser failure on a Linux
                        // gate printed one frame and no error, queue 188).
                        std.debug.print("the test failed: error.{t}\n", .{err});
                        if (@errorReturnTrace()) |trace| {
                            std.debug.dumpErrorReturnTrace(trace);
                        }
                        break :s .fail;
                    },
                };
                testing.io_instance.deinit();
                const leak_count = testing.allocator_instance.deinit();
                try sayWhoAsked(&server, index, runs);
                try server.serveTestResults(.{
                    .index = index,
                    .flags = .{
                        .status = status,
                        .fuzz = false,
                        .log_err_count = std.math.lossyCast(
                            @FieldType(TestResults.Flags, "log_err_count"),
                            log_err_count.load(.monotonic),
                        ),
                        .leak_count = std.math.lossyCast(
                            @FieldType(TestResults.Flags, "leak_count"),
                            leak_count,
                        ),
                    },
                });
            },

            else => {
                std.debug.print("unsupported message: {x}\n", .{@backingInt(hdr.tag)});
                std.process.exit(1);
            },
        }
    }
}

fn mainTerminal(init: std.process.Init.Minimal) void {
    // Every test runs in this process: the engine's process start, before
    // the progress display starts its thread.
    startEngineOnce(init.environ);
    const test_fn_list = builtin.test_functions;
    var ok_count: usize = 0;
    var skip_count: usize = 0;
    var fail_count: usize = 0;
    const root_node = std.Progress.start(runner_threaded_io, .{
        .root_name = "Test",
        .estimated_total_items = test_fn_list.len,
    });
    const have_tty = Io.File.stderr().isTty(runner_threaded_io) catch unreachable;

    var leaks: usize = 0;
    for (test_fn_list, 0..) |test_fn, i| {
        initTestAllocator();
        testing.io_instance = .init(testing.allocator, .{
            .argv0 = .init(init.args),
            .environ = init.environ,
        });
        defer {
            testing.io_instance.deinit();
            if (testing.allocator_instance.deinit() != 0) leaks += 1;
        }
        testing.log_level = printed_log_level;
        testing.environ = init.environ;

        const test_node = root_node.start(test_fn.name, 0);
        if (!have_tty) {
            std.debug.print("{d}/{d} {s}...", .{ i + 1, test_fn_list.len, test_fn.name });
        }
        if (runOne(test_fn, @intCast(i))) |_| {
            ok_count += 1;
            test_node.end();
            if (!have_tty) std.debug.print("OK\n", .{});
        } else |err| switch (err) {
            error.SkipZigTest => {
                skip_count += 1;
                if (have_tty) {
                    std.debug.print("{d}/{d} {s}...SKIP\n", .{ i + 1, test_fn_list.len, test_fn.name });
                } else {
                    std.debug.print("SKIP\n", .{});
                }
                test_node.end();
            },
            else => {
                fail_count += 1;
                if (have_tty) {
                    std.debug.print("{d}/{d} {s}...FAIL ({t})\n", .{
                        i + 1, test_fn_list.len, test_fn.name, err,
                    });
                } else {
                    std.debug.print("FAIL ({t})\n", .{err});
                }
                if (@errorReturnTrace()) |trace| {
                    std.debug.dumpErrorReturnTrace(trace);
                }
                test_node.end();
            },
        }
    }
    root_node.end();
    stopNeighbour();
    if (ok_count == test_fn_list.len) {
        std.debug.print("All {d} tests passed.\n", .{ok_count});
    } else {
        std.debug.print("{d} passed; {d} skipped; {d} failed.\n", .{ ok_count, skip_count, fail_count });
    }
    const errors_logged = log_err_count.load(.monotonic);
    if (errors_logged != 0) {
        std.debug.print("{d} errors were logged.\n", .{errors_logged});
    }
    if (leaks != 0) {
        std.debug.print("{d} tests leaked memory.\n", .{leaks});
    }
    if (leaks != 0 or errors_logged != 0 or fail_count != 0) {
        std.process.exit(1);
    }
}

pub fn log(
    comptime message_level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    if (@backingInt(message_level) <= @backingInt(std.log.Level.err)) {
        _ = log_err_count.fetchAdd(1, .monotonic);
    }
    // The busy Browser's thread prints at warn and above, marked, and never
    // reads `testing.log_level`, which a test may set while it runs.
    if (neighbour.isOwnThread()) {
        if (@backingInt(message_level) <= @backingInt(std.log.Level.warn)) std.debug.print(
            "[busy Browser] [" ++ @tagName(scope) ++ "] (" ++ @tagName(message_level) ++ "): " ++ format ++ "\n",
            args,
        );
        return;
    }
    logs.count(message_level, scope);
    if (@backingInt(message_level) <= @backingInt(testing.log_level)) {
        std.debug.print(
            "[" ++ @tagName(scope) ++ "] (" ++ @tagName(message_level) ++ "): " ++ format ++ "\n",
            args,
        );
    }
}

/// `std.testing.fuzz` reaches the runner through `@import("root").fuzz`.
/// Outside a fuzzing build - the only builds this runner serves - Zig's own
/// runner runs the corpus and the empty input once each; so does this.
pub fn fuzz(
    context: anytype,
    comptime testOne: fn (context: @TypeOf(context), *std.testing.Smith) anyerror!void,
    options: testing.FuzzInputOptions,
) anyerror!void {
    for (options.corpus) |input| {
        var smith: testing.Smith = .{ .in = input };
        try testOne(context, &smith);
    }
    var smith: testing.Smith = .{ .in = "" };
    try testOne(context, &smith);
}

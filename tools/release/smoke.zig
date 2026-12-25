//! The release smoke: the binary that ships, started as a user starts it -
//! `crane` with CDP and MCP on ephemeral ports and a small page - must
//! print `ran 42` from the page's console.log within `ready_timeout_s`, then
//! stop on Ctrl-C (SIGINT) with exit status 0 within `stop_timeout_s` (the
//! user, 2026-11-26: "the crane bin I should be able to close to ctrl-c").
//! The page prints it once a collection has taken what it dropped (`page`).
//! The merge's release smoke (AGENTS.md "Before every commit") dumps a page
//! with the release crane; this one starts it as a user does, its
//! listeners and its log, and stops it. And it must start from
//! the snapshot built into it (GitHub #211): the binary runs from where the
//! build put it, beside no snapshot file, and a program that says it started
//! without one fails, however its page ran.
//!
//! Then a client asks something of a page (`evaluates`): an evaluation, as
//! every `page.evaluate()` of Puppeteer and Playwright sends it.
//!
//! By hand: `zig run -lc tools/release/smoke.zig -- <crane>`, which says what
//! did not pass and ends with 1.
//!
//! `prefix` runs it under an emulator (qemu-aarch64 -L <libc>); an x86_64
//! macOS binary runs under Rosetta with no prefix (the kernel hands it on).
//! Its output goes to `log_path`, which is read back for the line and kept
//! for the report.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Thirty frames that are made and removed, and garbage until a collection has
/// taken the window of one: then the line. A program that is linked wrong can
/// run a page and stop at the first collection that ends an object of the
/// browser's (December 24, 2026: a macOS release whose thread-local variables
/// were four bytes off their places, tools/thread_local_size.zig `Misplaced`;
/// every gate had passed it). A fifth of a second.
pub const page = "data:text/html,<body><script>(async()=>{" ++
    "let taken=false;const told=new FinalizationRegistry(()=>{taken=true});" ++
    "for(let i=0;i<30;i++){const f=document.createElement('iframe');document.body.append(f);told.register(f.contentWindow);f.remove()}" ++
    "while(!taken){globalThis.kept=Array.from({length:60},()=>new Array(20000).fill({}));await new Promise((f)=>setTimeout(f))}" ++
    "console.log(\"ran\",6*7)})()</script>";
pub const ready_timeout_s = 60;
pub const stop_timeout_s = 20;

/// The program as an MCP server on its own stdin and stdout, its page opened
/// and one function run in it. The program sends the engine
/// `Runtime.callFunctionOn` for that, with a list of arguments, which the
/// engine first turns into its own form (JSON into CBOR). A list and a null go
/// another way there than the rest: on December 25, 2026 a macOS release wrote
/// the low byte of an address for each (GitHub #1394). The optimizer had
/// changed how Crane's copy of a function of the C++ library takes its
/// argument, and the link gave the engine that copy. Every page ran, and every
/// evaluation of every client failed.
pub const evaluation = [_][]const u8{
    \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}
    ,
    \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    ,
    \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"new_page","arguments":{"url":"data:text/html,<p>6<p>7"}}}
    ,
    \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"evaluate_script","arguments":{"function":"() => [...document.querySelectorAll('p')].reduce((product, p) => product * p.textContent, 1)"}}}
    ,
};

/// The answers of `evaluation`: the last one's, or null while it has not come.
pub fn evaluationAnswer(output: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "{") and std.mem.indexOf(u8, line, "\"id\":3") != null) return line;
    }
    return null;
}

/// Whether that answer is the product.
pub fn evaluatedRight(answer: []const u8) bool {
    return std.mem.indexOf(u8, answer, "```json\\n42\\n```") != null;
}

pub const Result = struct {
    /// "ran 42" appeared.
    ran: bool,
    /// What a client asked of a page was answered right (`evaluates`).
    evaluated: bool,
    /// The exit status after SIGINT; null when it had to be killed.
    exit_status: ?u8,
    /// The program started from its snapshot: its output never said it
    /// started without one (`startedWithoutSnapshot`).
    snapshot: bool,
    /// The banner's first line (`crane <version> (<sha>)`), when printed.
    banner: []const u8,

    pub fn passed(r: Result) bool {
        return r.ran and r.evaluated and r.snapshot and r.exit_status != null and r.exit_status.? == 0;
    }
};

/// What a process says when it starts without a snapshot (browser
/// process.zig `startOwn`: "starting without a snapshot: <why>"), as every
/// program before GitHub #211 said it when it found no snapshot file beside
/// itself.
pub const without_snapshot = "starting without a snapshot";

/// Whether the smoke's output says the program started without a snapshot.
pub fn startedWithoutSnapshot(output: []const u8) bool {
    return std.mem.indexOf(u8, output, without_snapshot) != null;
}

/// Whether the smoke's output shows the page ran.
pub fn sawRan(output: []const u8) bool {
    return std.mem.indexOf(u8, output, "ran 42") != null;
}

/// The banner line `<name> <version> (<sha>)` in `output` - `crane`, or a
/// nightly's `crane-nightly` (tools/crane_channel.zig) - or "".
pub fn bannerOf(output: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (!std.mem.endsWith(u8, line, ")")) continue;
        for ([_][]const u8{ "crane ", "crane-nightly " }) |name| {
            if (std.mem.startsWith(u8, line, name)) return line;
        }
    }
    return "";
}

/// What is wrong with the trace of a crash below a page's script.
pub const TraceProblem = enum {
    no_crash,
    no_trace,
    repeats,
    not_from_crane,
    not_through_the_engine,
    not_to_main,

    pub fn text(problem: TraceProblem) []const u8 {
        return switch (problem) {
            .no_crash => "the program did not crash as it was asked to",
            .no_trace => "the crash has no trace",
            .repeats => "the trace says one frame again and again: the walk stands still in a function that the program's unwind table describes wrongly",
            .not_from_crane => "the trace does not begin in Crane's function that panicked",
            .not_through_the_engine => "the trace goes into the engine and does not come out below it, where Crane ran the script (src/html/script_execution.zig)",
            .not_to_main => "the trace comes out of the engine and never reaches main",
        };
    }
};

/// What is wrong with the trace in `output`, or null for a whole one: it says
/// no frame over and over, and goes from the function that panicked
/// (tools/crane.zig `crashInConsole`) to where Crane ran the script and down
/// to `main`, in this order. All of the engine lies between the first two.
/// Its own functions are not looked for: they have no debug information, and
/// a stripped program on Linux gives them no name (GitHub #1103). Crane's
/// have theirs from what the build leaves beside the program.
pub fn traceProblem(output: []const u8) ?TraceProblem {
    const crashed = std.mem.indexOf(u8, output, "Crane crashed unexpectedly!") orelse return .no_crash;
    const heading = "Stack trace:\n";
    const rest = output[(std.mem.indexOfPos(u8, output, crashed, heading) orelse return .no_trace) + heading.len ..];
    const trace = rest[0 .. std.mem.indexOf(u8, rest, "Module offsets:\n") orelse rest.len];
    // How the crash handler writes a frame that comes three times or more
    // (tools/crash_handler.zig `writeStack`).
    if (std.mem.indexOf(u8, trace, "(the frame above ") != null) return .repeats;
    var at: usize = 0;
    for ([_]struct { []const u8, TraceProblem }{
        .{ " in crashInConsole (", .not_from_crane },
        .{ "/src/html/script_execution.zig:", .not_through_the_engine },
    }) |step| at = std.mem.indexOfPos(u8, trace, at, step[0]) orelse return step[1];
    return if (reachesMain(trace[at..])) null else .not_to_main;
}

/// Whether a trace comes down to `main` in `below`, which is all of it from
/// where Crane ran the script. A trace names the innermost function of each
/// frame, and in a program with a counted profile (GitHub #790) that of
/// `main`'s frame is not `main`: what it calls for `--smoke-crash=script`,
/// down to `spinEventLoopUntil`, is inlined into it. So Zig's start.zig, which
/// calls `main`, is the end as well, but only with that function right above
/// it: then no frame of Crane's is missing between the two.
fn reachesMain(below: []const u8) bool {
    var above: []const u8 = "";
    var lines = std.mem.splitScalar(u8, below, '\n');
    while (lines.next()) |line| {
        // A frame, and not the source that may stand under it.
        if (std.mem.indexOf(u8, line, ": 0x") == null) continue;
        if (std.mem.indexOf(u8, line, "/std/start.zig:") != null) return std.mem.indexOf(u8, above, " in spinEventLoopUntil (") != null;
        if (std.mem.indexOf(u8, line, " in main (") != null) return true;
        above = line;
    }
    return false;
}

/// A crash that the smoke asked for: the exit status (null: it had to be
/// killed), and what is wrong with its trace.
pub const ScriptCrash = struct { status: ?u8, problem: ?TraceProblem };

/// How long a program may take to crash.
pub const crash_timeout_s = 120;

/// How `crashInScript` starts the program.
pub const ScriptCrashOptions = struct {
    environ: *const std.process.Environ.Map,
    prefix: []const []const u8 = &.{},
    binary: []const u8,
    home: []const u8,
    log_path: []const u8,
    timeout_s: u32 = crash_timeout_s,
};

/// Start the program with `--smoke-crash=script`, which panics below a page's
/// script (GitHub #1102), wait for its end and read its trace. `home` is made
/// for it: the crash log goes there, and this host's own stays as it is. The
/// crash is reported to nobody, whatever the builder's settings say.
pub fn crashInScript(gpa: Allocator, io: Io, options: ScriptCrashOptions) !ScriptCrash {
    try Io.Dir.cwd().createDirPath(io, options.home);
    var environ = try options.environ.clone(gpa);
    defer environ.deinit();
    try environ.put("HOME", options.home);
    for ([_][]const u8{ "XDG_STATE_HOME", "XDG_CONFIG_HOME" }) |name| _ = environ.swapRemove(name);
    try environ.put("CRANE_CRASH_REPORTS", "0");
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, options.prefix);
    try argv.appendSlice(gpa, &.{ options.binary, "--smoke-crash=script" });

    var log = try Io.Dir.cwd().createFile(io, options.log_path, .{ .truncate = true, .read = true });
    defer log.close(io);
    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .environ_map = &environ,
        .stdin = .ignore,
        .stdout = .{ .file = log },
        .stderr = .{ .file = log },
    });
    const pid = child.id.?;
    var status = exitedAlready(pid);
    var waited_ms: u64 = 0;
    while (status == null and waited_ms < @as(u64, options.timeout_s) * 1000) : (waited_ms += 100) {
        try io.sleep(.fromMilliseconds(100), .awake);
        status = exitedAlready(pid);
    }
    if (status == null) {
        std.posix.kill(pid, .KILL) catch {};
        _ = child.wait(io) catch {};
    } else child.id = null;
    const text = try readLog(gpa, io, options.log_path);
    defer gpa.free(text);
    return .{ .status = status, .problem = traceProblem(text) };
}

pub fn run(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !Result {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, prefix);
    try argv.appendSlice(gpa, &.{ binary, "--remote-debugging-port=0", "--mcp-port=0", page });

    var log = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true, .read = true });
    defer log.close(io);
    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .stdin = .ignore,
        .stdout = .{ .file = log },
        .stderr = .{ .file = log },
    });
    const pid = child.id.?;

    var ran = false;
    var waited_ms: u64 = 0;
    while (waited_ms < ready_timeout_s * 1000) : (waited_ms += 250) {
        try io.sleep(.fromMilliseconds(250), .awake);
        const text = try readLog(gpa, io, log_path);
        defer gpa.free(text);
        if (sawRan(text)) {
            ran = true;
            break;
        }
        if (exitedAlready(pid)) |_| break;
    }
    // Ctrl-C, as a terminal sends it.
    std.posix.kill(pid, .INT) catch {};
    var status: ?u8 = null;
    waited_ms = 0;
    while (waited_ms < stop_timeout_s * 1000) : (waited_ms += 100) {
        if (exitedAlready(pid)) |s| {
            status = s;
            break;
        }
        try io.sleep(.fromMilliseconds(100), .awake);
    }
    if (status == null) {
        std.posix.kill(pid, .KILL) catch {};
        _ = child.wait(io) catch {};
    } else child.id = null;
    const text = try readLog(gpa, io, log_path);
    defer gpa.free(text);
    const evaluation_log = try std.fmt.allocPrint(gpa, "{s}.evaluation", .{log_path});
    defer gpa.free(evaluation_log);
    return .{
        .ran = ran or sawRan(text),
        .evaluated = try evaluates(gpa, io, prefix, binary, evaluation_log),
        .exit_status = status,
        .snapshot = !startedWithoutSnapshot(text),
        .banner = try gpa.dupe(u8, bannerOf(text)),
    };
}

/// Whether the program answers `evaluation` right, and then ends with its
/// input. Its answers are left as `log_path`.
pub fn evaluates(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !bool {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, prefix);
    try argv.appendSlice(gpa, &.{ binary, "--mcp", "--isolated", "--no-startup-window", "--no-page-id-routing" });
    var log = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true, .read = true });
    defer log.close(io);
    var child = try std.process.spawn(io, .{ .argv = argv.items, .stdin = .pipe, .stdout = .{ .file = log }, .stderr = .{ .file = log } });
    const pid = child.id.?;
    {
        var writer = child.stdin.?.writer(io, &.{});
        // A program that has ended takes nothing more, and its log says why.
        for (evaluation) |line| {
            writer.interface.writeAll(line) catch break;
            writer.interface.writeAll("\n") catch break;
        }
    }
    var right = false;
    var status: ?u8 = null;
    var waited_ms: u64 = 0;
    while (waited_ms < ready_timeout_s * 1000) : (waited_ms += 100) {
        try io.sleep(.fromMilliseconds(100), .awake);
        const text = try readLog(gpa, io, log_path);
        defer gpa.free(text);
        if (evaluationAnswer(text)) |answer| {
            right = evaluatedRight(answer);
            break;
        }
        status = exitedAlready(pid);
        if (status != null) break;
    }
    child.stdin.?.close(io);
    child.stdin = null;
    waited_ms = 0;
    while (status == null and waited_ms < stop_timeout_s * 1000) : (waited_ms += 100) {
        try io.sleep(.fromMilliseconds(100), .awake);
        status = exitedAlready(pid);
    }
    if (status == null) {
        std.posix.kill(pid, .KILL) catch {};
        _ = child.wait(io) catch {};
    } else child.id = null;
    return right and status != null and status.? == 0;
}

/// The smoke by hand: `zig run -lc tools/release/smoke.zig -- <crane>`. Its two
/// logs stay where it says.
pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.debug.print("usage: smoke <crane>\n", .{});
        return 2;
    }
    const log_path = try std.fmt.allocPrint(arena, "{s}.smoke", .{std.fs.path.basename(args[1])});
    const result = try run(arena, init.io, &.{}, args[1], log_path);
    std.debug.print("{s}: the page {s}; an evaluation with arguments {s}; it started {s} snapshot; its exit status after SIGINT: {?d} (logs: {s}, {s}.evaluation)\n", .{
        result.banner,
        if (result.ran) "ran" else "did NOT run",
        if (result.evaluated) "is answered right" else "is NOT ANSWERED RIGHT",
        if (result.snapshot) "from its" else "WITHOUT its",
        result.exit_status,
        log_path,
        log_path,
    });
    return if (result.passed()) 0 else 1;
}

/// What `--smoke-crash=hot-check` must do in every program that ships
/// (GitHub #790): a safety check fails in a function that pages run all the
/// time, and ends the process.
pub const Crash = struct {
    /// The exit status, 128 + n for signal n; null when it had to be killed.
    exit_status: ?u8,
    /// Its output names the check that failed.
    said: bool,

    pub fn passed(crash: Crash) bool {
        return crash.said and crash.exit_status != null and crash.exit_status.? != 0;
    }
};

/// The check that fails there: a slice of the list's four bytes that is
/// longer than they are.
pub const failed_check = "panic: index out of bounds";

/// Runs the deliberate crash. Its log is left as `log_path`. It is reported to
/// nobody, whatever the settings of who builds the release say.
pub fn runHotCheck(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !Crash {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, &.{ "/usr/bin/env", "CRANE_CRASH_REPORTS=0" });
    try argv.appendSlice(gpa, prefix);
    try argv.appendSlice(gpa, &.{ binary, "--smoke-crash=hot-check" });
    var log = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true, .read = true });
    defer log.close(io);
    var child = try std.process.spawn(io, .{ .argv = argv.items, .stdin = .ignore, .stdout = .{ .file = log }, .stderr = .{ .file = log } });
    const pid = child.id.?;
    var status: ?u8 = null;
    var waited_ms: u64 = 0;
    while (waited_ms < ready_timeout_s * 1000) : (waited_ms += 100) {
        if (exitedAlready(pid)) |s| {
            status = s;
            break;
        }
        try io.sleep(.fromMilliseconds(100), .awake);
    }
    if (status == null) {
        std.posix.kill(pid, .KILL) catch {};
        _ = child.wait(io) catch {};
    } else child.id = null;
    const text = try readLog(gpa, io, log_path);
    defer gpa.free(text);
    return .{ .exit_status = status, .said = std.mem.indexOf(u8, text, failed_check) != null };
}

fn readLog(gpa: Allocator, io: Io, path: []const u8) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 20));
}

/// The exit status of `pid` if it has ended (128 + n for signal n), reaping
/// it; null while it runs.
fn exitedAlready(pid: std.posix.pid_t) ?u8 {
    var status: c_int = 0;
    const r = std.c.waitpid(pid, &status, std.c.W.NOHANG);
    if (r != pid) return null;
    const s: u32 = @bitCast(status);
    if (std.c.W.IFEXITED(s)) return std.c.W.EXITSTATUS(s);
    if (std.c.W.IFSIGNALED(s)) return 128 +| @as(u8, @truncate(@backingInt(std.c.W.TERMSIG(s))));
    return 255;
}

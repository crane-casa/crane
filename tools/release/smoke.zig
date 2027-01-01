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
//! without one fails, however its page ran. And it loads what every machine of
//! its system has, and nothing else (linkage.zig): no page shows a library that
//! the build machine happens to have.
//!
//! While it runs, a client of its DevTools port has a function with arguments
//! run in a page, as every `page.evaluate()` of Puppeteer and Playwright does
//! (`Client`), and so has an MCP client of a second start (`evaluatesOverMcp`).
//!
//! A third start gives every page a process of its own (`--process-per-tab`, GitHub
//! #691). The program's file is deleted then, as an update does to a browser that runs, and
//! the pages' processes are killed, all of them, as the system's memory killer does it: the
//! browser and its client's connection go on, and a page is loaded again (`runProcesses`). A
//! program that is built with one process for every page has to refuse that instead, and to
//! say why (`runOneProcess`, GitHub #2149).
//!
//! And it draws: a fourth start takes a picture of a page, and a fifth prints one on
//! two sheets (`runDrawn`, GitHub #2553). What reads fonts and what writes pictures and
//! PDFs is in the program, and no other part of this looks at it.
//!
//! `zig build crane-smoke` does all of it with the release crane that the build
//! makes, and says what did not pass. By hand, on any program:
//! `zig run -lc --dep cdp_ws -Mroot=tools/release/smoke.zig -Mcdp_ws=tools/perf_bench/cdp.zig -- <crane>`.
//!
//! `prefix` runs it under an emulator (qemu-aarch64 -L <libc>); an x86_64
//! macOS binary runs under Rosetta with no prefix (the kernel hands it on).
//! Its output goes to `log_path`, which is read back for the line and kept
//! for the report.

const std = @import("std");
const cdp_ws = @import("cdp_ws");
const linkage = @import("release_linkage");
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

/// What a client sends for `page.evaluate((a, b, c) => ..., 6, 7, null)`, where
/// `{s}` is the id of an object of the page: a list, with a null in it. The
/// engine first turns a message into its own form (JSON into CBOR), and these
/// two go another way there than all else. On December 25, 2026 a macOS release
/// wrote the low byte of an address for each (GitHub #1394): the optimizer had
/// changed how Crane's copy of a function of the C++ library takes its
/// argument, and the link gave the engine that copy. Every page ran, and every
/// evaluation of every client failed.
const call_params =
    \\{{"objectId":{f},"functionDeclaration":"(a, b, c) => c === null ? a * b : -1","arguments":[{{"value":6}},{{"value":7}},{{"value":null}}],"returnByValue":true}}
;

/// The port in the line that a program prints once its DevTools server
/// listens, as Chrome does: `DevTools listening on ws://127.0.0.1:<port>/...`.
pub fn devtoolsPort(output: []const u8) ?u16 {
    const before = "DevTools listening on ws://127.0.0.1:";
    const at = (std.mem.indexOf(u8, output, before) orelse return null) + before.len;
    const end = std.mem.indexOfScalarPos(u8, output, at, '/') orelse return null;
    return std.fmt.parseInt(u16, output[at..end], 10) catch null;
}

/// A client of the program's DevTools port, on a thread of its own: a program
/// that never answers is ended by the smoke, and the client with it.
const Client = struct {
    gpa: Allocator,
    io: Io,
    port: u16,
    right: bool = false,
    /// The browser whose pages' processes it kills then, all of them; null: it kills none.
    kills_pages_of: ?std.posix.pid_t = null,
    /// That one's program, which it deletes first.
    program: []const u8 = "",
    pages_killed: usize = 0,
    /// The page was loaded again after that and answered right, and so did a new one.
    came_back: bool = false,
    /// Why it got no answer; and the command that was refused, if one was.
    failure: ?[]const u8 = null,
    refusal: cdp_ws.Session.Refusal = .{},
    over: std.atomic.Value(bool) = .init(false),

    fn run(client: *Client) void {
        client.ask() catch |err| {
            client.failure = @errorName(err);
        };
        client.over.store(true, .release);
    }

    fn ask(client: *Client) !void {
        var arena_state: std.heap.ArenaAllocator = .init(client.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const ws = try arena.create(cdp_ws.WebSocket);
        try ws.connect(client.io, client.port, try cdp_ws.browserPath(arena, client.io, client.port));
        defer ws.close();
        var session: cdp_ws.Session = .{ .ws = ws, .gpa = arena };
        defer client.refusal = session.refusal;
        const page_session = try newPage(arena, &session);
        client.right = try evaluatesRight(arena, &session, page_session);
        if (!client.right) client.failure = "another answer";
        const browser = client.kills_pages_of orelse return;
        try Io.Dir.cwd().deleteFile(client.io, client.program);
        client.pages_killed = try killChildren(arena, client.io, browser);
        // Its process has gone, and the tab waits to be loaded again.
        _ = try session.call("Page.navigate", "{\"url\":\"data:text/html,<p>again\"}", page_session);
        client.came_back = try evaluatesRight(arena, &session, page_session) and try evaluatesRight(arena, &session, try newPage(arena, &session));
    }

    /// A new page, and the id of a session with it.
    fn newPage(arena: Allocator, session: *cdp_ws.Session) ![]const u8 {
        const target = try cdp_ws.resultString(arena, try session.call("Target.createTarget", "{\"url\":\"about:blank\"}", null), "targetId");
        const attach = try std.fmt.allocPrint(arena, "{{\"targetId\":{f},\"flatten\":true}}", .{std.json.fmt(target, .{})});
        return cdp_ws.resultString(arena, try session.call("Target.attachToTarget", attach, null), "sessionId");
    }

    fn evaluatesRight(arena: Allocator, session: *cdp_ws.Session, page_session: []const u8) !bool {
        const global = try session.call("Runtime.evaluate", "{\"expression\":\"globalThis\"}", page_session);
        const object = objectId(try std.json.parseFromSliceLeaky(std.json.Value, arena, global, .{})) orelse return error.NoObject;
        const answer = try session.call("Runtime.callFunctionOn", try std.fmt.allocPrint(arena, call_params, .{std.json.fmt(object, .{})}), page_session);
        return std.mem.indexOf(u8, answer, "\"value\":42") != null;
    }
};

/// Every process that `parent` has started: SIGKILL, which is what the system's memory
/// killer sends. How many there were.
fn killChildren(arena: Allocator, io: Io, parent: std.posix.pid_t) !usize {
    const pids = try childrenOf(arena, io, parent);
    for (pids) |pid| std.posix.kill(pid, .KILL) catch {};
    return pids.len;
}

fn childrenOf(arena: Allocator, io: Io, parent: std.posix.pid_t) ![]const std.posix.pid_t {
    const listed = try std.process.run(arena, io, .{ .argv = &.{ "pgrep", "-P", try std.fmt.allocPrint(arena, "{d}", .{parent}) } });
    var pids: std.ArrayList(std.posix.pid_t) = .empty;
    var lines = std.mem.tokenizeScalar(u8, listed.stdout, '\n');
    while (lines.next()) |line| try pids.append(arena, try std.fmt.parseInt(std.posix.pid_t, line, 10));
    return pids.items;
}

fn objectId(answer: std.json.Value) ?[]const u8 {
    var at = answer;
    for ([_][]const u8{ "result", "result", "objectId" }) |name| {
        if (at != .object) return null;
        at = at.object.get(name) orelse return null;
    }
    return if (at == .string) at.string else null;
}

/// The program as an MCP server on its own stdin and stdout, its page opened
/// and one function run in it, with a list of arguments as well.
pub const mcp_messages = [_][]const u8{
    \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}
    ,
    \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    ,
    \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"new_page","arguments":{"url":"data:text/html,<p>6<p>7"}}}
    ,
    \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"evaluate_script","arguments":{"function":"() => [...document.querySelectorAll('p')].reduce((product, p) => product * p.textContent, 1)"}}}
    ,
};

/// The answer to the last of them, or null while it has not come.
pub fn mcpAnswer(output: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "{") and std.mem.indexOf(u8, line, "\"id\":3") != null) return line;
    }
    return null;
}

/// Whether that answer is the product.
pub fn mcpAnsweredRight(answer: []const u8) bool {
    return std.mem.indexOf(u8, answer, "```json\\n42\\n```") != null;
}

pub const Result = struct {
    /// "ran 42" appeared.
    ran: bool,
    /// An evaluation with arguments was answered right, by the DevTools port
    /// and by the MCP server (GitHub #1394).
    evaluated_by_devtools: bool,
    evaluated_by_mcp: bool,
    /// It took a picture of a page, and printed one (`runDrawn`).
    pictured: bool,
    printed: bool,
    /// The exit status after SIGINT; null when it had to be killed.
    exit_status: ?u8,
    /// The program started from its snapshot: its output never said it
    /// started without one (`startedWithoutSnapshot`).
    snapshot: bool,
    /// The banner's first line (`crane <version> (<sha>)`), when printed.
    banner: []const u8,
    /// What `foreignLibraries` says of the program: empty for one that passes.
    foreign_libraries: []const u8 = "",

    /// Frees what `run` made of it.
    pub fn deinit(r: Result, gpa: Allocator) void {
        gpa.free(r.banner);
        gpa.free(r.foreign_libraries);
    }

    pub fn passed(r: Result) bool {
        return r.ran and r.evaluated_by_devtools and r.evaluated_by_mcp and r.pictured and r.printed and r.snapshot and r.exit_status != null and r.exit_status.? == 0 and r.foreign_libraries.len == 0;
    }
};

/// What `program`, a whole ELF or Mach-O file, loads that is not the system's, a line for each library; empty for one that brings all else along.
pub fn foreignLibraries(gpa: Allocator, program: []const u8) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var said: Io.Writer.Allocating = .init(gpa);
    defer said.deinit();
    // (The oldest glibc and macOS that it may ask for are a target's, which the release tool and `check-release-linkage` know.)
    if (linkage.read(arena.allocator(), program)) |found| {
        _ = try linkage.check(found, .{}, &said.writer);
    } else |err| try said.writer.print("linkage: not a program that can be read ({t})\n", .{err});
    return said.toOwnedSlice();
}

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
/// Its own functions are not looked for: another version of it may call them
/// something else. Crane's have their names, files and lines from what the
/// build leaves beside the program.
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

/// The program served a page and a client, and stopped on Ctrl-C.
const Served = struct {
    ran: bool,
    client: Client,
    exit_status: ?u8,
    /// OWNED: what it printed.
    text: []u8,
};

fn serve(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, own_flags: []const []const u8, log_path: []const u8) !Served {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, prefix);
    try argv.appendSlice(gpa, &.{ binary, "--remote-debugging-port=0", "--mcp-port=0" });
    try argv.appendSlice(gpa, own_flags);
    try argv.append(gpa, page);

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
    var status: ?u8 = null;
    var port: ?u16 = null;
    var waited_ms: u64 = 0;
    while (waited_ms < ready_timeout_s * 1000) : (waited_ms += 250) {
        try io.sleep(.fromMilliseconds(250), .awake);
        const text = try readLog(gpa, io, log_path);
        defer gpa.free(text);
        if (sawRan(text)) {
            ran = true;
            port = devtoolsPort(text);
            break;
        }
        status = exitedAlready(pid);
        if (status != null) break;
    }
    var client: Client = .{ .gpa = gpa, .io = io, .port = port orelse 0, .kills_pages_of = if (own_flags.len == 0) null else pid, .program = binary };
    const asking: ?std.Thread = if (port != null) try .spawn(.{}, Client.run, .{&client}) else null;
    waited_ms = 0;
    while (asking != null and !client.over.load(.acquire) and waited_ms < ready_timeout_s * 1000) : (waited_ms += 50) try io.sleep(.fromMilliseconds(50), .awake);
    // Ctrl-C, as a terminal sends it; nothing to a program that has ended.
    if (status == null) std.posix.kill(pid, .INT) catch {};
    waited_ms = 0;
    while (status == null and waited_ms < stop_timeout_s * 1000) : (waited_ms += 100) {
        status = exitedAlready(pid);
        if (status == null) try io.sleep(.fromMilliseconds(100), .awake);
    }
    if (status == null) {
        std.posix.kill(pid, .KILL) catch {};
        _ = child.wait(io) catch {};
    } else child.id = null;
    // The program has ended, and its connection with it.
    if (asking) |thread| thread.join();
    const text = try readLog(gpa, io, log_path);
    return .{ .ran = ran or sawRan(text), .client = client, .exit_status = status, .text = text };
}

pub fn run(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !Result {
    const served = try serve(gpa, io, prefix, binary, &.{}, log_path);
    defer gpa.free(served.text);
    const mcp_log = try std.fmt.allocPrint(gpa, "{s}.mcp", .{log_path});
    defer gpa.free(mcp_log);
    const program = try Io.Dir.cwd().readFileAlloc(io, binary, gpa, .limited(4 << 30));
    defer gpa.free(program);
    const drawn_log = try std.fmt.allocPrint(gpa, "{s}.drawn", .{log_path});
    defer gpa.free(drawn_log);
    const drawn = try runDrawn(gpa, io, prefix, binary, drawn_log);
    return .{
        .pictured = drawn.pictured,
        .printed = drawn.printed,
        .foreign_libraries = try foreignLibraries(gpa, program),
        .ran = served.ran,
        .evaluated_by_devtools = served.client.right,
        .evaluated_by_mcp = try evaluatesOverMcp(gpa, io, prefix, binary, mcp_log),
        .exit_status = served.exit_status,
        .snapshot = !startedWithoutSnapshot(served.text),
        .banner = try gpa.dupe(u8, bannerOf(served.text)),
    };
}

/// What the program made of two pages (GitHub #2553).
pub const Drawn = struct { pictured: bool, printed: bool };

/// Red on its left half, white on the other.
const picture_size: [2]u32 = .{ 200, 100 };
const pictured_page = "data:text/html,<body style='margin:0;background:white'><div style='width:100px;height:100px;background:rgb(200,30,40)'></div>";
/// A word on each of two sheets.
const printed_page = "data:text/html,<p>One<p style='break-before:page'>Two";

/// Has the program take a picture of a page and print another. It ends by itself after each. Its log is left as `log_path`; the two files are not.
pub fn runDrawn(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !Drawn {
    const window = std.fmt.comptimePrint("--window-size={d},{d}", .{ picture_size[0], picture_size[1] });
    const png = try made(gpa, io, prefix, binary, "--screenshot=", ".png", &.{ window, pictured_page }, log_path);
    defer if (png) |file| gpa.free(file);
    const pdf = try made(gpa, io, prefix, binary, "--print-to-pdf=", ".pdf", &.{printed_page}, log_path);
    defer if (pdf) |file| gpa.free(file);
    return .{
        .pictured = if (png) |file| isRightPicture(gpa, file) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => false,
        } else false,
        .printed = if (pdf) |file| isRightPrint(file) else false,
    };
}

/// The file that the program writes for `switch_`, OWNED; null where it wrote none or did not end well.
fn made(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, switch_: []const u8, ending: []const u8, rest: []const []const u8, log_path: []const u8) !?[]u8 {
    const path = try std.mem.concat(gpa, u8, &.{ log_path, ending });
    defer gpa.free(path);
    defer Io.Dir.cwd().deleteFile(io, path) catch {};
    const asks = try std.mem.concat(gpa, u8, &.{ switch_, path });
    defer gpa.free(asks);
    const argv = try std.mem.concat(gpa, []const u8, &.{ &.{ binary, asks }, rest });
    defer gpa.free(argv);
    const ended = try runToItsEnd(gpa, io, prefix, argv, log_path);
    defer gpa.free(ended.text);
    if (ended.status == null or ended.status.? != 0) return null;
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

fn isRightPicture(gpa: Allocator, file: []const u8) !bool {
    const left = try colourAt(gpa, file, 50, 50);
    const right = try colourAt(gpa, file, 150, 50);
    return std.mem.eql(u32, &left.size, &picture_size) and std.mem.eql(u8, &left.colour, &.{ 200, 30, 40 }) and std.mem.eql(u8, &right.colour, &.{ 255, 255, 255 });
}

/// The size of a PNG, and the colour of one of its pixels. It is read here and not by Crane's own reader: what both had wrong would not be seen.
/// Of the kinds that there are it knows the two that Crane writes: eight bits for each of three colours, with alpha or without, no row before its turn.
pub fn colourAt(gpa: Allocator, file: []const u8, x: usize, y: usize) !struct { size: [2]u32, colour: [3]u8 } {
    const start = "\x89PNG\r\n\x1a\n";
    if (!std.mem.startsWith(u8, file, start)) return error.NoPng;
    var size: ?[2]u32 = null;
    var channels: usize = 0;
    var packed_rows: std.ArrayList(u8) = .empty;
    defer packed_rows.deinit(gpa);
    var at: usize = start.len;
    while (true) {
        if (file.len - at < 12) return error.CutOff;
        const len = std.mem.readInt(u32, file[at..][0..4], .big);
        if (len > file.len - at - 12) return error.CutOff;
        const kind = file[at + 4 ..][0..4];
        const data = file[at + 8 ..][0..len];
        at += 12 + len;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len != 13 or data[8] != 8 or data[12] != 0) return error.OtherKind;
            channels = switch (data[9]) {
                2 => 3,
                6 => 4,
                else => return error.OtherKind,
            };
            size = .{ std.mem.readInt(u32, data[0..4], .big), std.mem.readInt(u32, data[4..8], .big) };
        } else if (std.mem.eql(u8, kind, "IDAT")) try packed_rows.appendSlice(gpa, data) else if (std.mem.eql(u8, kind, "IEND")) break;
    }
    const found = size orelse return error.NoSize;
    if (x >= found[0] or y >= found[1]) return error.NoSuchPlace;
    const wide = std.math.mul(usize, found[0], channels) catch return error.OtherKind;
    const row = try gpa.alloc(u8, wide);
    defer gpa.free(row);
    const above = try gpa.alloc(u8, wide);
    defer gpa.free(above);
    @memset(above, 0);
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var in: Io.Reader = .fixed(packed_rows.items);
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
    for (0..y + 1) |_| {
        const filter = inflate.reader.takeByte() catch return error.CutOff;
        inflate.reader.readSliceAll(row) catch return error.CutOff;
        // PNG 9.2: what was taken off each byte, by the one on its left, the one above and the one on the left of that.
        for (row, 0..) |*byte, i| {
            const a: i32 = if (i >= channels) row[i - channels] else 0;
            const b: i32 = above[i];
            const c: i32 = if (i >= channels) above[i - channels] else 0;
            const guess: i32 = switch (filter) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @divTrunc(a + b, 2),
                4 => paeth: {
                    const p = a + b - c;
                    const from = [3]u32{ @abs(p - a), @abs(p - b), @abs(p - c) };
                    break :paeth if (from[0] <= from[1] and from[0] <= from[2]) a else if (from[1] <= from[2]) b else c;
                },
                else => return error.OtherKind,
            };
            byte.* +%= @intCast(guess);
        }
        @memcpy(above, row);
    }
    return .{ .size = found, .colour = above[x * channels ..][0..3].* };
}

/// A whole PDF of two sheets with the letters that are on them.
pub fn isRightPrint(file: []const u8) bool {
    return std.mem.startsWith(u8, file, "%PDF-") and std.mem.endsWith(u8, std.mem.trimEnd(u8, file, "\r\n"), "%%EOF") and sheetsOf(file) == 2 and std.mem.indexOf(u8, file, "/FontFile") != null;
}

/// How many sheets a PDF has, by the objects that say that they are one. Crane writes those as they are.
pub fn sheetsOf(file: []const u8) usize {
    var n: usize = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, file, at, "/Type")) |i| {
        at = i + "/Type".len;
        const rest = std.mem.trimStart(u8, file[at..], " ");
        if (!std.mem.startsWith(u8, rest, "/Page")) continue;
        const next = if (rest.len > "/Page".len) rest["/Page".len] else ' ';
        n += @intFromBool(!std.ascii.isAlphanumeric(next));
    }
    return n;
}

/// The program with a process for each page (GitHub #691).
pub const Processes = struct {
    ran: bool,
    evaluated: bool,
    /// How many processes there were to kill: a page's each, and one that waits for the next.
    killed: usize,
    /// The browser and the client's connection went on, and pages came again.
    came_back: bool,
    exit_status: ?u8,
    snapshot: bool,
    /// Why the client got no further, and by which refused command.
    failure: ?[]const u8,
    refusal: cdp_ws.Session.Refusal = .{},

    pub fn passed(p: Processes) bool {
        return p.ran and p.evaluated and p.killed >= 2 and p.came_back and p.snapshot and p.exit_status != null and p.exit_status.? == 0;
    }
};

pub fn runProcesses(gpa: Allocator, io: Io, binary: []const u8, log_path: []const u8) !Processes {
    const copy = try std.fmt.allocPrint(gpa, "{s}.crane", .{log_path});
    defer gpa.free(copy);
    try Io.Dir.cwd().copyFile(binary, Io.Dir.cwd(), copy, io, .{});
    defer Io.Dir.cwd().deleteFile(io, copy) catch {};
    const served = try serve(gpa, io, &.{}, copy, &.{"--process-per-tab"}, log_path);
    defer gpa.free(served.text);
    const client = served.client;
    return .{ .ran = served.ran, .evaluated = client.right, .killed = client.pages_killed, .came_back = client.came_back, .exit_status = served.exit_status, .snapshot = !startedWithoutSnapshot(served.text), .failure = client.failure, .refusal = client.refusal };
}

/// What a program does with Chrome's switch for a process a page that is built to have every page in its one process
/// (-Dplatform-without=page_processes; GitHub #2149): it says so, and does not start.
pub const OneProcess = struct {
    exit_status: ?u8,
    said: bool,

    pub fn passed(p: OneProcess) bool {
        return p.said and p.exit_status != null and p.exit_status.? != 0;
    }
};

/// tools/browser_cli.zig `one_process`.
pub const refusal_of_processes = "--process-per-tab: not supported (this Crane is built to have every page in its one process)";

pub fn runOneProcess(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !OneProcess {
    const ended = try runToItsEnd(gpa, io, prefix, &.{ binary, "--process-per-tab", "--no-startup-window" }, log_path);
    defer gpa.free(ended.text);
    return .{ .exit_status = ended.status, .said = std.mem.indexOf(u8, ended.text, refusal_of_processes) != null };
}

pub fn wordsOfOneProcess(gpa: Allocator, p: OneProcess) ![]u8 {
    return std.fmt.allocPrint(gpa, "every page in the one process: --process-per-tab is {s}, exit status {?d}", .{ if (p.said) "refused" else "NOT REFUSED", p.exit_status });
}

pub fn wordsOfProcesses(gpa: Allocator, p: Processes) ![]u8 {
    return std.fmt.allocPrint(gpa, "with a process for each page: {s}, an evaluation {s}, {d} processes killed, {s}{s}{s}{s}{s}; exit status after SIGINT: {?d}", .{
        if (p.ran) "ran 42" else "NO ran 42",
        if (p.evaluated) "answered right" else "NOT ANSWERED RIGHT",
        p.killed,
        if (p.came_back) "the pages came back" else "the pages DID NOT COME BACK",
        if (p.failure == null) "" else ": ",
        p.failure orelse "",
        if (p.refusal.len == 0) "" else ": ",
        p.refusal.text(),
        p.exit_status,
    });
}

/// Whether the program answers `mcp_messages` right, and then ends with its
/// input. Its answers are left as `log_path`.
fn evaluatesOverMcp(gpa: Allocator, io: Io, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !bool {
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
        for (mcp_messages) |line| {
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
        if (mcpAnswer(text)) |answer| {
            right = mcpAnsweredRight(answer);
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

/// What a smoke found, in a line.
pub fn words(gpa: Allocator, r: Result) ![]u8 {
    return std.fmt.allocPrint(gpa, "{s}, {s}; an evaluation with arguments over the DevTools port {s}, over MCP {s}; {s}, {s}; exit status after SIGINT: {?d}{s}{s}", .{
        if (r.ran) "ran 42" else "NO ran 42",
        if (r.snapshot) "from its built-in snapshot" else "WITHOUT its snapshot",
        if (r.evaluated_by_devtools) "answered right" else "NOT ANSWERED RIGHT",
        if (r.evaluated_by_mcp) "answered right" else "NOT ANSWERED RIGHT",
        if (r.pictured) "a picture of a page" else "NO RIGHT PICTURE of a page",
        if (r.printed) "one printed on two sheets" else "NONE PRINTED RIGHT",
        r.exit_status,
        if (r.foreign_libraries.len == 0) "" else "; ",
        std.mem.trimEnd(u8, r.foreign_libraries, "\n"),
    });
}

/// `crane_smoke <crane> [--one-process]`: the smoke of one program, which has a process
/// for each page if it is asked to, or, with `--one-process`, is built to have none. It
/// ends with 1, and shows what the program printed, when anything did not pass.
pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const has_one = args.len == 3 and std.mem.eql(u8, args[2], "--one-process");
    if (args.len != 2 and !has_one) {
        std.debug.print("usage: crane_smoke <crane> [--one-process]\n", .{});
        return 2;
    }
    const dir = try std.fmt.allocPrint(arena, "{s}/crane-smoke-{d}", .{ init.environ_map.get("TMPDIR") orelse "/tmp", std.c.getpid() });
    try Io.Dir.cwd().createDirPath(io, dir);
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};
    const log_path = try std.fmt.allocPrint(arena, "{s}/log", .{dir});
    const result = try run(arena, io, &.{}, args[1], log_path);
    const processes_log = try std.fmt.allocPrint(arena, "{s}.processes", .{log_path});
    const passes, const said = if (has_one) one: {
        const one = try runOneProcess(arena, io, &.{}, args[1], processes_log);
        break :one .{ one.passed(), try wordsOfOneProcess(arena, one) };
    } else each: {
        const processes = try runProcesses(arena, io, args[1], processes_log);
        break :each .{ processes.passed(), try wordsOfProcesses(arena, processes) };
    };
    const passed = result.passed() and passes;
    if (!passed) for ([_][]const u8{ "", ".mcp", ".drawn", ".processes" }) |which| {
        const text = try readLog(arena, io, try std.fmt.allocPrint(arena, "{s}{s}", .{ log_path, which }));
        std.debug.print("{s}\n", .{text[text.len -| 4000..]});
    };
    std.debug.print("crane-smoke: {s}: {s}: {s}; {s}\n", .{ if (passed) "PASS" else "FAIL", result.banner, try words(arena, result), said });
    return if (passed) 0 else 1;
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
    const ended = try runToItsEnd(gpa, io, prefix, &.{ binary, "--smoke-crash=hot-check" }, log_path);
    defer gpa.free(ended.text);
    return .{ .exit_status = ended.status, .said = std.mem.indexOf(u8, ended.text, failed_check) != null };
}

/// `argv` behind `prefix`, which ends by itself. Null: it had to be killed. `text`: what it printed, OWNED.
fn runToItsEnd(gpa: Allocator, io: Io, prefix: []const []const u8, rest: []const []const u8, log_path: []const u8) !struct { status: ?u8, text: []u8 } {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, &.{ "/usr/bin/env", "CRANE_CRASH_REPORTS=0" });
    try argv.appendSlice(gpa, prefix);
    try argv.appendSlice(gpa, rest);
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
    return .{ .status = status, .text = try readLog(gpa, io, log_path) };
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

//! perf_bench: Crane's benchmark suite runner and its /performance/ report
//! (docs/performance.md).
//!
//!   perf_bench run --suite=<suite.json> --root=<tests/perf> --out=<dir>
//!                  --round=<n> --runs=<n> --pin=<file> [--pin=<file> ...]
//!                  [--profiles=<dir>] [--stop-file=<f>] [--only=<text>]
//!                  [--iterations=<n>] [--warmup=<n>] [--warmup-ms=<n>] [--settle-ms=<n>] [--port=<n>]
//!                  [--collected | --pressure] [--max-timeouts=<n>] [--same-commit]
//!                  [--shared] [--order=rotate|balanced] [--sample-ms=50]
//!                  [--skip=<engine>:<page> ...] [--at-once=<n> [--instructions]]
//!                  [--series=<dir> [--max-launches=<n> --least-runs=<n>]]
//!       every engine pinned on every page of the suite, <runs> times, in
//!       alternating order; the journal is <out>/journal.jsonl. --collected
//!       (a memory-only pass of a lane's cost pair, never a round): each
//!       timed workload's footprint is read once more after a full
//!       collection the page asks for. --pressure (the pressure pass,
//!       [ruling mempress1-3]): a collected pass whose Crane builds serve
//!       CDP (`--remote-debugging-port`) and get the critical memory-pressure
//!       notice over CDP after each collection; only its collected figure is
//!       read. The run stops when <n> launches of
//!       one engine in a row (default 3; 0: never) ended in a timeout or a
//!       crash. Exit 0: every launch made; 3: a STOP file ended it; 4: the
//!       guard did (its STOPPED line says which engine and why).
//!       --same-commit (and `check`'s): a Crane base of the tip's own commit,
//!       a base-vs-base pair (engines.zig checkPinSet). --shared (and
//!       `check`'s): several `crane` pins, a shared window's tips, each its
//!       own binary. --order=balanced: each run's order a Williams design
//!       (runner.Order), as a shared window runs; rotate (the default) as
//!       every other run. --at-once=<n>: a --collected or --pressure pass of
//!       Crane builds takes n pages side by side (GitHub #752), and so does a
//!       default pass whose instruction counts alone are read (--instructions,
//!       GitHub #756); the journal is the one a single worker writes.
//!       --series (a round of the daily series, GitHub #1162): the rounds so
//!       far, each below <dir>; a browser is not launched on a page whose
//!       figures stand there (standing.zig), and the plan is in
//!       <out>/plan.txt. A round of more than --max-launches launches makes
//!       fewer than --runs runs, --least-runs (default 1) at least
//!   perf_bench count --suite=<suite.json> --root=<tests/perf> --out=<dir>
//!                  [--runs=3] [--at-once=4] [--only=<text>] [--most=20]
//!                  [--same-commit] <base console dir> <tip console dir>
//!       the instructions a change adds or takes away, row by row, between
//!       two consoles of a lane's own - two quick builds
//!       (`-Dquick-release`, GitHub #805) or two release consoles, never
//!       one of each (count.zig). Each dir holds crane, crane.modes and a
//!       BUILD_INFO that names commit=. Pages run side by side and the host
//!       need not be quiet: instructions alone are read. Every row is in
//!       <out>/count.tsv; the rows that moved, at most --most at each end,
//!       are printed. It judges nothing, and no gate reads it
//!   perf_bench cost [--default=<dir>] [--memory=<dir>] [--pressure=<dir>] [--bar=<ratio>]
//!                  [--second=<dir>] [--judge=instructions|confirm|all]
//!                  [--fences=<tests/perf/fences.tsv>] [--load=<n> | --regime=quiet|loaded]
//!                  [--suite-bar=1.015]
//!       a lane's cost pair (crane against crane_base) read against the 3%
//!       bar: time, CPU and instructions from the default pass's journals,
//!       memory judged on the memory pass alone (the default pass's memory
//!       is printed for information); a steady or peak figure above the bar
//!       is cleared by common levels within the bar or by the collected figure
//!       - the pressure pass's where one is given (AGENTS.md's rule; cost.zig;
//!       docs/performance.md, "A lane's cost pair"). With --memory and no
//!       --default, memory alone is judged. Exit 1 when a row is over the bar
//!       and not cleared
//!   perf_bench daily-check --journals=<round dir> [--fences=<file>]
//!                  [--fingerprint=<file> --previous-fingerprint=<file>] [--out=<file>]
//!                  [--base-engine=crane_control|crane_base] [--series=<dir>]
//!       the daily Linux round's checks (daily_check.zig, GitHub #692):
//!       today (crane) against the last round's console (crane_control) - the
//!       speed tripwire per row at the quiet bars, the trimmed cycles and wall
//!       geomeans at 1.01, each waiting subsystem's wall geomean at 1.03 - the
//!       host's fingerprint against the last round's, and the anchor
//!       (crane_base) for the long view; with --series, the rounds so far,
//!       how each browser's figures moved where nothing they rest on had
//!       (standing.zig). Exit 1 on an alert
//!   perf_bench fences update --store=<tests/perf/fences.tsv> [--skip-taken] <window out>...
//!   perf_bench fences seed --store=<file> --replay=<tripwire-replay.tsv.gz>
//!       the speed tripwire's per-row history (fences.zig, GitHub #692):
//!       each Linux window's real-pair rows whose work did not change give
//!       |cycles - 1| and |wall - 1| to their row, in the regime its default
//!       pass's load gives; a window the store has is refused (or, with
//!       --skip-taken, skipped); the same inputs write the same bytes. seed
//!       makes the store from the replay fixture's windows
//!   perf_bench window --tip=<console dir> --tip-commit=<sha>
//!                  (--base=<console dir> --base-commit=<sha> | --alone)
//!                  --out=<dir> [--out-exists=refuse|move-aside]
//!                  [--tree-head=<file> [--tree-differs=<reason>]]
//!                  [--steps=D,M,C (or with P)] [--runs=7] [--memory-runs=9] [--round=10]
//!                  [--memory-at-once=1] [--instructions-at-once=1]
//!                  [--suite=...] [--root=...] [--only=<text>] [--stop-file=<f> ...]
//!                  [--load-max=3] [--quiet-wait-s=3600] [--max-timeouts=3]
//!                  [--check-timeout-s=60] [--any-host] [--same-commit | --same-console] [--dry-run]
//!       a lane's cost window, whole: the consoles and the mirror checked,
//!       perf_bench check, the default pass, the memory pass, the pressure
//!       pass where the verdict needs one (on demand, or every page with
//!       --steps naming P) and the cost verdict, each pass's records counted
//!       first (window.zig). Exit 0
//!       within the bar, 1 over it, 2 an input check, 3 STOP, 4 a pass
//!       incomplete (no verdict), 5 the host never went quiet
//!   perf_bench window --group=<file> --group-out=<dir> [--dry-run]
//!   perf_bench window --group-plan=<file>
//!       a SHARED cost window ([ruling tools3-1], window.zig): one base and
//!       the tips of several lanes waiting with that base, in one run per
//!       pass in the balanced order; each member's --out gets exactly a pair
//!       window's files (WINDOW, window.log, cost-tip-vs-base.txt, its
//!       journals) and its EXIT. The group file: one `<owner> TAB <mirror>
//!       TAB <its own perf_bench window command>` line per member, the head
//!       first. --group-plan prints `join <owner>` or `no <owner>: <reason>`
//!   perf_bench check --suite=... --root=... --pin=<file> ...
//!                  [--check-timeout-s=<n>] [--stop-file=<f>]
//!       the run's input checks alone (window scripts run them first): the
//!       suite against its pages, each pin readable, each binary there and
//!       matching its SHA-256; then each pinned engine launched once on
//!       workloads/overhead.html, which must give a result within <n> s
//!       (default 60) - exit 2 naming each engine that gave none
//!   perf_bench check-suite --suite=... --root=...
//!       the suite against its pages (zig build test runs it)
//!   perf_bench check-suite ... --cost-rows=<map> --memory-paths=<list>
//!       also every workload named by a targeted line of the row map or its
//!       baseline, and the memory list parsed (lane costfast1); and, for the
//!       same suite, what /performance/ knows its tests by: each test and
//!       each page has plain words of its own and no words are left of one
//!       that is gone (words.zig), and each group of tests is a kind of work
//!       or named as none (linux_report.zig)
//!   perf_bench daily-report --cost=<cost-tip-vs-base.txt> --merges=<git log file>
//!                  --today=<sha> --previous=<sha> [--host=<name>] [--out=<file>]
//!       the daily full cost run of main's report (daily.zig): the verdict,
//!       every row over the bar and the merges between the two mains; its
//!       last line, SUMMARY:, is the one held-files.md gets. Exit 0 within,
//!       1 over, 4 no verdict
//!   perf_bench gc-bench --gc-bench=<binary> --pin=<a Crane pin> --out=<dir>
//!                  --round=<n> --runs=<n> [--rows=a,b,...]
//!       gc_bench's rows, the Crane-only rows, into <out>/journal.jsonl
//!   perf_bench validate <journal.jsonl> ...
//!       read journals strictly; say what they hold
//!   perf_bench report --journals=<dir> --out=<dir> [--site-url=<url>]
//!                  [--control=<dir> --remeasured=<engine>[,<engine>...]]
//!       write /performance/ (index.html, card.png) from every *.jsonl
//!       below <dir>; with --control, the named engines' rows came from a
//!       second window whose Crane rows (below <control>) are its drift
//!       control, shown and compared on the page. A Crane-only round (the
//!       browsers' rows an earlier round's) is written only with a drift
//!       control within noise: crane_control, the binary that round
//!       measured as crane (docs/performance.md, "Re-measuring Crane")
//!   perf_bench report --journals=<Linux series dir> --archive=<macOS rounds dir>
//!                  [--safari=<Safari weekly dir>]
//!                  [--speedometer=<dir with linux/ and macos/>] [--jetstream=<dir>] [--motionmark=<dir>] --out=<dir> [--site-url=<url>]
//!       the Linux series' page (linux_report.zig, docs/performance.md "The
//!       Linux series"): <out>/index.html and card.png from the Linux
//!       journals and Safari's weekly ones; the archived macOS series' own
//!       page in <out>/macos/
//!   perf_bench relabel --out=<journal> [--round=<n>] [--drop=<engine>,...]
//!                  [--rename=<from>:<to> ...] [--build=<engine>:<text> ...] <journal>...
//!       a journal made into a published round's by a stated rule
//!       (relabel.zig): the round, engines dropped, renamed, their build text
//!   perf_bench toolchain --v8-dir=<V8 archive root> [--zig=<zig>]
//!       this host's build environment as BUILD_INFO tokens (toolchain.zig;
//!       lane build435, GH #435): `toolchain=<16 hex>` - the Zig, the target
//!       it resolves here, the V8 archives and, on macOS, the SDK and ld64 -
//!       then its parts. A console frozen with it can be timed as a byte copy
//!       on a host it was copied to, and pairs with a console from another
//!       host that names the same toolchain (window.zig)
//!   perf_bench shadow --mac=<pair out> --linux=<pair out> [--bar=1.03]
//!       one lane pair read both ways in the shadow week (shadow.zig): the
//!       Mac window's verdict and the Linux instruction job's, row by row;
//!       its last line, SHADOW:, is held-files.md's. Exit 1 on a disagreement
//!   perf_bench safari-view --port=<n>
//!       Safari's engine in a web view of the system, driven as safaridriver is
//!       (safari_view.zig); what a pin with `stand_in=` launches. macOS only
//!   perf_bench serve --root=<tests/perf> [--port=<n>]
//!       the pages alone, for a person to open in a browser
//!   perf_bench load --engine=crane|chrome --bin=<path> --out=<dir> [--ctx]
//!                   [--concurrency=5] [--pages=40] [--timeout-ms=20000]
//!                   [--urls=<file>] [--net] [--port=9410] [--no-warmup] [--renderer-process-limit=<n>]
//!       concurrent page loads over CDP, the external stress harness of GH
//!       #208 (load.zig): <concurrency> pages at once until <pages> loaded,
//!       in the default browser context or (--ctx) a context per page;
//!       results.jsonl, summary.json and proc.jsonl in <out>

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const journal = @import("journal.zig");
pub const stats = @import("stats.zig");
pub const suite = @import("suite.zig");
pub const proc = @import("proc.zig");
pub const server = @import("server.zig");
pub const engines = @import("engines.zig");
pub const cdp = @import("cdp.zig");
pub const mcp = @import("mcp.zig");
pub const webdriver = @import("webdriver.zig");
pub const collector = @import("collector.zig");
pub const runner = @import("runner.zig");
pub const gcbench = @import("gcbench.zig");
pub const report = @import("report.zig");
pub const card = @import("card.zig");
pub const chart = @import("chart.zig");
pub const cost = @import("cost.zig");
pub const count = @import("count.zig");
pub const fences = @import("fences.zig");
pub const tripwire = @import("tripwire.zig");
pub const daily_check = @import("daily_check.zig");
pub const window = @import("window.zig");
pub const load = @import("load.zig");
pub const daily = @import("daily.zig");
pub const linux_report = @import("linux_report.zig");
pub const words = @import("words.zig");
pub const standing = @import("standing.zig");
pub const speedometer = @import("speedometer.zig");
pub const suites = @import("suites.zig");
pub const relabel = @import("relabel.zig");
pub const shadow = @import("shadow.zig");
pub const toolchain = @import("toolchain.zig");
pub const safari_view = @import("safari_view.zig");
const cost_rows = @import("cost_rows");

/// The fatal path, bounded (lane infra1, queue 254, [ruling infra1-4]):
/// Zig std's segfault handler and panic, after the fatal signals are given
/// back their default actions and unblocked (a fault inside the handler then
/// ends the process with that signal, instead of spinning forever on macOS)
/// and a SIGALRM deadline is armed for any other hang
/// (tools/crash_handler.zig BoundedStdHandler). perf_bench runs in the pool's
/// timed windows: a fatal path that never ends holds the host.
pub const debug = struct {
    pub const handleSegfault = crash_handler.BoundedStdHandler(fatal_deadline_s).handleSegfault;
};
pub const panic = std.debug.FullPanic(crash_handler.BoundedStdHandler(fatal_deadline_s).panic);
const crash_handler = @import("crash_handler");
/// Seconds a crash's banner and stack trace may take.
const fatal_deadline_s = 15;

const usage =
    \\usage: perf_bench run|count|check|check-suite|gc-bench|validate|report|relabel|cost|fences|daily-check|window|shadow|toolchain|serve|safari-view|load [options]
    \\       (docs/performance.md; tools/perf_bench/main.zig lists every option)
    \\
;

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("perf_bench: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

/// `--key=value` options; repeated keys kept in order.
const Args = struct {
    positional: std.ArrayList([]const u8) = .empty,
    keys: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList([]const u8) = .empty,

    fn parse(arena: Allocator, argv: []const []const u8) !Args {
        var a: Args = .{};
        for (argv) |arg| {
            if (std.mem.startsWith(u8, arg, "--")) {
                const eq = std.mem.indexOfScalar(u8, arg, '=');
                try a.keys.append(arena, arg[2 .. eq orelse arg.len]);
                try a.values.append(arena, if (eq) |e| arg[e + 1 ..] else "");
            } else try a.positional.append(arena, arg);
        }
        return a;
    }

    fn get(a: *const Args, key: []const u8) ?[]const u8 {
        var i = a.keys.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, a.keys.items[i], key)) return a.values.items[i];
        }
        return null;
    }

    fn need(a: *const Args, key: []const u8) []const u8 {
        return a.get(key) orelse fail("--{s} is required", .{key});
    }

    fn all(a: *const Args, arena: Allocator, key: []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (a.keys.items, a.values.items) |k, v| if (std.mem.eql(u8, k, key)) try out.append(arena, v);
        return out.items;
    }

    fn int(a: *const Args, comptime T: type, key: []const u8, default: T) T {
        const v = a.get(key) orelse return default;
        return std.fmt.parseInt(T, v, 10) catch fail("--{s}={s} is not a number", .{ key, v });
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    if (argv.len < 2) {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    }
    const cmd = argv[1];
    const args = try Args.parse(arena, argv[2..]);
    if (std.mem.eql(u8, cmd, "check-suite")) {
        const s = try loadSuite(arena, io, args.need("suite"), args.need("root"));
        std.debug.print("perf_bench: suite OK: {d} pages, {d} workloads\n", .{ s.pages.len, countWorkloads(s) });
        if (args.get("cost-rows")) |path| {
            try checkCostRows(arena, io, s, path);
            try checkPageNames(arena, s);
        }
        if (args.get("memory-paths")) |path| {
            const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| fail("{s}: {t}", .{ path, err });
            var problem: cost_rows.Problem = .{};
            const list = cost_rows.parseMemory(arena, text, &problem) catch |err| switch (err) {
                error.OutOfMemory => return err,
                error.BadLine => fail("{s}:{d}: {s}", .{ path, problem.line_no, problem.text }),
            };
            std.debug.print("perf_bench: {s} OK: {d} path patterns, {d} calls\n", .{ path, list.patterns.len, list.calls.len });
        }
    } else if (std.mem.eql(u8, cmd, "safari-view")) {
        // Safari's engine in a web view of the system, driven as safaridriver is.
        safari_view.run(init.gpa, io, std.fmt.parseInt(u16, args.need("port"), 10) catch fail("--port=: a port", .{})) catch |err| fail("safari-view: {t}", .{err});
    } else if (std.mem.eql(u8, cmd, "check")) {
        const inputs = try checkInputs(arena, io, &args);
        try checkLaunches(init.gpa, arena, io, &args, inputs, init.environ_map);
        std.debug.print("perf_bench: inputs OK\n", .{});
    } else if (std.mem.eql(u8, cmd, "run")) {
        const inputs = try checkInputs(arena, io, &args);
        const out = args.need("out");
        var r = runner.Runner.init(init.gpa, io, .{
            .suite = inputs.suite,
            .root = args.need("root"),
            .out_dir = out,
            .profile_root = args.get("profiles") orelse try std.fmt.allocPrint(arena, "{s}/profiles", .{out}),
            .round = args.int(u32, "round", 0),
            .runs = args.int(u32, "runs", 1),
            // An adaptive pass's extension (lane costfast1): runs first-run
            // to runs - 1.
            .first_run = blk: {
                const first = args.int(u32, "first-run", 0);
                if (first >= args.int(u32, "runs", 1)) fail("--first-run={d} is not below --runs", .{first});
                break :blk first;
            },
            .pins = inputs.pins,
            .host = try hostInfo(arena, io),
            .environ = init.environ_map,
            .stop_files = try args.all(arena, "stop-file"),
            .only = args.get("only"),
            // --skip=<engine>:<page>, repeated: an engine left out of a page
            // (lane linperf1: the Linux report's Lightpanda).
            .skips = blk: {
                var list: std.ArrayList(runner.Skip) = .empty;
                for (try args.all(arena, "skip")) |text| try list.append(arena, runner.parseSkip(text) orelse fail("--skip={s}: <engine>:<page>", .{text}));
                break :blk list.items;
            },
            .iterations = args.int(u32, "iterations", 10),
            .warmup = args.int(u32, "warmup", 3),
            // A timed workload warms up for at least this long as well
            // (GitHub #76: runner.Config.warmup_ms).
            .warmup_ms = args.int(u32, "warmup-ms", 200),
            .settle_ms = args.int(u32, "settle-ms", 500),
            .port = args.int(u16, "port", 0),
            .collected = args.get("collected") != null or args.get("pressure") != null,
            .pressure = args.get("pressure") != null,
            .max_failed_in_a_row = args.int(u32, "max-timeouts", 3),
            .order = parseOrder(args.get("order")),
            // The footprint sampler's period (queue 81's probe: 50, 5, 1).
            .sample_ms = args.int(u32, "sample-ms", 50),
            // Pages side by side, in a pass that reads memory or instruction
            // counts alone.
            .at_once = args.int(u32, "at-once", 1),
            .instructions_only = args.get("instructions") != null,
            // The rounds so far: what a browser measured there stands while
            // nothing it rests on has moved (standing.zig, GitHub #1162).
            .before = if (args.get("series")) |dir| blk: {
                for ([_][]const u8{ "collected", "pressure", "instructions" }) |pass| if (args.get(pass) != null) fail("--series is for a round of the default pass, not with --{s}", .{pass});
                const memory = try arena.create(std.heap.ArenaAllocator);
                memory.* = .init(std.heap.page_allocator);
                break :blk .{ .records = try readJournals(memory.allocator(), io, dir), .memory = memory };
            } else null,
            .max_launches = args.int(u32, "max-launches", 0),
            .least_runs = args.int(u32, "least-runs", 1),
        });
        if (runner.atOnceProblem(r.config)) |why| fail("{s}", .{why});
        const outcome = try r.run();
        // How the run ended, in its exit status: a window script cannot
        // read a journal a STOP file or the guard cut short as a whole one.
        if (outcome != .complete) {
            var buf: [1024]u8 = undefined;
            var w: Io.Writer = .fixed(&buf);
            outcome.line(&w) catch {};
            std.debug.print("{s}", .{w.buffered()});
            std.process.exit(outcome.exitCode());
        }
    } else if (std.mem.eql(u8, cmd, "count")) {
        try runCount(init.gpa, arena, io, args, init.environ_map);
    } else if (std.mem.eql(u8, cmd, "window")) {
        // A shared window ([ruling tools3-1]): the members' own commands, in
        // a group file the window queue's keeper writes.
        if (args.get("group-plan") orelse args.get("group")) |group_path| {
            const text = Io.Dir.cwd().readFileAlloc(io, group_path, arena, .limited(1 << 20)) catch |err| fail("{s}: {t}", .{ group_path, err });
            const lines = try window.parseGroupFile(arena, text);
            if (lines.len == 0) fail("{s}: no member line", .{group_path});
            if (args.get("group-plan") != null) {
                var joined: std.ArrayList(window.Joined) = .empty;
                const p = try window.planGroup(arena, io, lines, &joined);
                var out: Io.Writer.Allocating = .init(arena);
                try window.writePlan(&out.writer, p);
                try Io.File.stdout().writeStreamingAll(io, out.written());
                return;
            }
            const head = switch (lines[0]) {
                .ok => |m| m,
                .problem => |p| fail("{s}: the head's line: {s}", .{ group_path, p.why }),
            };
            const s = try loadSuite(arena, io, head.opts.suite_path, head.opts.root);
            const code = try window.runGroup(init.gpa, arena, io, lines, args.need("group-out"), args.get("dry-run") != null, s, init.environ_map);
            std.process.exit(@backingInt(code));
        }
        const opts = switch (try window.parseOptions(arena, argv[2..], false)) {
            .ok => |o| o,
            .problem => |p| fail("{s}", .{p}),
        };
        const s = try loadSuite(arena, io, opts.suite_path, opts.root);
        const code = try window.run(init.gpa, arena, io, opts, s, init.environ_map);
        std.process.exit(@backingInt(code));
    } else if (std.mem.eql(u8, cmd, "toolchain")) {
        const in = toolchain.gather(arena, io, args.get("zig") orelse "zig", args.need("v8-dir")) catch |err| fail("toolchain: {t} (zig env, the V8 archive root {s}, or xcrun on macOS)", .{ err, args.need("v8-dir") });
        try Io.File.stdout().writeStreamingAll(io, try std.fmt.allocPrint(arena, "{s}\n", .{try toolchain.tokens(arena, in)}));
    } else if (std.mem.eql(u8, cmd, "gc-bench")) {
        try runGcBench(init.gpa, arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "validate")) {
        if (args.positional.items.len == 0) fail("validate: name one or more journals", .{});
        var bad = false;
        for (args.positional.items) |path| {
            const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| fail("{s}: {t}", .{ path, err });
            var failure: journal.Failure = .{};
            const records = journal.parseJournal(arena, bytes, &failure) catch |err| {
                std.debug.print("{s}:{d}: {t}\n", .{ path, failure.line, err });
                bad = true;
                continue;
            };
            var ok: usize = 0;
            for (records) |r| if (r.status == .ok) {
                ok += 1;
            };
            std.debug.print("{s}: {d} records, {d} ok\n", .{ path, records.len, ok });
        }
        if (bad) std.process.exit(1);
    } else if (std.mem.eql(u8, cmd, "report")) {
        if (args.get("archive") != null) try writeLinuxReport(arena, io, &args) else try writeReport(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "relabel")) {
        try runRelabel(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "shadow")) {
        try runShadow(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "cost")) {
        try writeCost(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "fences")) {
        try runFences(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "daily-check")) {
        try runDailyCheck(arena, io, &args);
    } else if (std.mem.eql(u8, cmd, "daily-report")) {
        const read = struct {
            fn f(a: Allocator, i: Io, path: []const u8) []const u8 {
                return Io.Dir.cwd().readFileAlloc(i, path, a, .limited(64 << 20)) catch "";
            }
        }.f;
        var out: Io.Writer.Allocating = .init(arena);
        const daily_report = try daily.write(arena, &out.writer, read(arena, io, args.need("cost")), read(arena, io, args.need("merges")), args.need("today"), args.need("previous"), args.get("host") orelse "?");
        try out.writer.print("SUMMARY: {s}\n", .{daily_report.summary});
        if (args.get("out")) |path| try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
        try Io.File.stdout().writeStreamingAll(io, out.written());
        std.process.exit(daily_report.outcome.exitCode());
    } else if (std.mem.eql(u8, cmd, "load")) {
        const urls: []const []const u8 = if (args.get("urls")) |path| try load.readUrls(arena, io, path) else &load.default_urls;
        const options: load.Options = .{
            .engine = std.meta.stringToEnum(load.Engine, args.get("engine") orelse "crane") orelse fail("--engine is crane or chrome", .{}),
            .bin = args.need("bin"),
            .out = args.need("out"),
            .contexts = args.get("ctx") != null,
            .concurrency = args.int(u32, "concurrency", 5),
            .pages = args.int(u32, "pages", 40),
            .timeout_ms = args.int(u32, "timeout-ms", 20_000),
            .net = args.get("net") != null,
            .port = args.int(u16, "port", 9410),
            .renderer_limit = if (args.get("renderer-process-limit") != null) args.int(u32, "renderer-process-limit", 1) else null,
            .urls = urls,
            .warmup_url = if (args.get("no-warmup") != null) null else "https://example.com/",
        };
        if (options.concurrency == 0 or options.pages == 0 or urls.len == 0) fail("--concurrency, --pages and the URL list must not be empty", .{});
        std.process.exit(try load.run(init.gpa, arena, io, &options));
    } else if (std.mem.eql(u8, cmd, "serve")) {
        const s = try server.Server.start(init.gpa, io, .{ .root = args.need("root"), .port = args.int(u16, "port", 8000) });
        defer s.stop();
        std.debug.print("perf_bench: serving {s} on http://127.0.0.1:{d}/ (Ctrl+C ends)\n", .{ args.need("root"), s.port() });
        while (true) Io.sleep(io, .fromSeconds(3600), .awake) catch {};
    } else {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    }
}

/// Every workload of the suite is named by a line of the row map with
/// globs, or by its baseline (lane costfast1, [ruling costfast1-1]): no row
/// is measured only when a lane's diff happens to touch a whole-suite path.
fn checkCostRows(arena: Allocator, io: Io, s: suite.Suite, path: []const u8) !void {
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| fail("{s}: {t}", .{ path, err });
    var problem: cost_rows.Problem = .{};
    const map = cost_rows.parseMap(arena, text, &problem) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.BadLine => fail("{s}:{d}: {s}", .{ path, problem.line_no, problem.text }),
    };
    var pages: std.ArrayList(cost_rows.Page) = .empty;
    for (s.pages) |p| try pages.append(arena, .{ .page = p.page, .workloads = p.workloads });
    const left = try cost_rows.unreached(arena, map, pages.items);
    for (left) |w| std.debug.print("perf_bench: {s}: no line with workload globs, and not the baseline, names {s}\n", .{ path, w });
    if (left.len > 0) fail("{d} workloads of the suite are measured only by a whole-suite pair: name each in {s}", .{ left.len, path });
    std.debug.print("perf_bench: {s} OK: {d} lines; every workload is named by a targeted line or the baseline\n", .{ path, map.lines.len });
}

/// What /performance/ knows the suite's tests by - the suite of the row map,
/// the one every round runs: the tests it has plain words for are there, and
/// every group of tests is a kind of work or named as none. A test renamed, or
/// a new group, would else leave the page in silence.
fn checkPageNames(arena: Allocator, s: suite.Suite) !void {
    const bare = try words.missing(arena, s);
    for (bare) |w| std.debug.print("perf_bench: tools/perf_bench/words.zig: {s} has no plain words, and /performance/ names every test by its own: one line, what a page does in one call of it\n", .{w});
    const same = try words.alike(arena, s);
    for (same) |w| std.debug.print("perf_bench: tools/perf_bench/words.zig: {s} has another test's words: \"{s}\"\n", .{ w, (try words.of(arena, w)).? });
    const gone = try words.unknown(arena, s);
    for (gone) |w| std.debug.print("perf_bench: tools/perf_bench/words.zig: {s} has words and is no row of the suite\n", .{w});
    const groups = try linux_report.unplaced(arena, s);
    for (groups) |g| std.debug.print("perf_bench: tools/perf_bench/linux_report.zig: no kind of work has the group {s}, and `kindless` does not name it\n", .{g});
    const problems = bare.len + same.len + gone.len + groups.len;
    if (problems > 0) fail("{d} names on /performance/ do not fit the suite", .{problems});
    std.debug.print("perf_bench: /performance/'s names OK: {d} tests and pages in plain words, {d} kinds of work\n", .{ (try words.rowsOf(arena, s)).len, linux_report.kinds.len });
}

fn countWorkloads(s: suite.Suite) usize {
    var n: usize = 0;
    for (s.pages) |p| n += p.workloads.len;
    return n;
}

const PageReader = struct {
    io: Io,
    root: []const u8,
    fn read(self: *const PageReader, arena: Allocator, path: []const u8) ?[]const u8 {
        const full = std.fmt.allocPrint(arena, "{s}/{s}", .{ self.root, path }) catch return null;
        return Io.Dir.cwd().readFileAlloc(self.io, full, arena, .limited(16 << 20)) catch null;
    }
};

/// The suite, held to its pages: exits 2 naming each problem.
fn loadSuite(arena: Allocator, io: Io, path: []const u8, root: []const u8) !suite.Suite {
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| fail("{s}: {t}", .{ path, err });
    const s = suite.parse(arena, bytes) catch |err| fail("{s}: {t}", .{ path, err });
    const reader: PageReader = .{ .io = io, .root = root };
    const problems = try suite.check(arena, s, &reader, PageReader.read);
    for (problems) |p| std.debug.print("{s}/{s}: {s} {s}\n", .{ root, p.page, p.what, p.workload });
    if (problems.len > 0) fail("{d} problems between {s} and its pages", .{ problems.len, path });
    return s;
}

const Inputs = struct { suite: suite.Suite, pins: []const engines.Pin };

/// Whether the crane at `binary` takes `--enable-test-utils` (GitHub #601):
/// its `--help` lists it. A console from before the switch exposes
/// TestUtils in every page and refuses a switch it does not know, so its
/// collecting launches go as they were timed (engines.Pin.test_utils_switch).
fn craneTakesTestUtilsSwitch(arena: Allocator, io: Io, path: []const u8, binary: []const u8) bool {
    const help = std.process.run(arena, io, .{ .argv = &.{ binary, "--help" } }) catch |err| fail("{s}: {s} --help: {t}", .{ path, binary, err });
    if (!help.term.success()) fail("{s}: {s} --help did not exit 0", .{ path, binary });
    const takes = engines.usageListsTestUtilsSwitch(help.stdout);
    std.debug.print("perf_bench: {s}: collecting launches {s}\n", .{ binary, if (takes) "pass " ++ engines.crane_collect_flag else "as before " ++ engines.crane_collect_flag ++ " (TestUtils in every page)" });
    return takes;
}

/// The window rule's input checks (every list non-empty, every binary its
/// pinned bytes), with each count printed.
fn checkInputs(arena: Allocator, io: Io, args: *const Args) !Inputs {
    const s = try loadSuite(arena, io, args.need("suite"), args.need("root"));
    std.debug.print("perf_bench: suite: {d} pages, {d} workloads\n", .{ s.pages.len, countWorkloads(s) });
    const pin_paths = try args.all(arena, "pin");
    if (pin_paths.len == 0) fail("no --pin: nothing to run", .{});
    var pins: std.ArrayList(engines.Pin) = .empty;
    for (pin_paths) |path| {
        const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 * 1024)) catch |err| fail("pin {s}: {t}", .{ path, err });
        var pin = engines.parsePin(arena, text) catch |err| fail("pin {s}: {t}", .{ path, err });
        var hex: [64]u8 = undefined;
        engines.sha256File(io, pin.binary, &hex) catch |err| fail("{s}: {s}: {t}", .{ path, pin.binary, err });
        if (!std.mem.eql(u8, &hex, pin.sha256)) fail("{s}: {s} is not the pinned binary (sha256 {s}, pinned {s})", .{ path, pin.binary, &hex, pin.sha256 });
        // GitHub #601: whether the console's collecting launches turn
        // TestUtils on with its switch, or it predates the switch.
        if (pin.name.isCrane() and engines.craneBinaryOf(pin.binary) == .crane) pin.test_utils_switch = craneTakesTestUtilsSwitch(arena, io, path, pin.binary);
        if (pin.name.isCrane()) pin.counted = try countedBeside(arena, io, pin.binary);
        if (pin.webdriver) |wd| Io.Dir.cwd().access(io, wd, .{}) catch fail("{s}: webdriver {s} missing", .{ path, wd });
        // A shared window's tips are several `crane` pins (checkPinSet).
        if (args.get("shared") == null) for (pins.items) |p| if (p.name == pin.name) fail("two pins for {s}", .{@tagName(pin.name)});
        std.debug.print("perf_bench: {s} {s}: {s} (sha256 OK){s}{s}\n", .{ @tagName(pin.name), pin.version, pin.binary, if (pin.target_cpu != null) ", for " else "", pin.target_cpu orelse "" });
        try pins.append(arena, pin);
    }
    engines.checkPinSet(pins.items, .{ .same_commit = args.get("same-commit") != null, .shared = args.get("shared") != null }) catch |err| switch (err) {
        error.PinDuplicateEngine => fail("two pins for one engine{s}", .{if (args.get("shared") != null) " (--shared: several tips, each its own binary - and one of every other engine)" else ""}),
        error.PinsSameCommit => fail("a Crane base and another Crane pin of the same commit compare nothing", .{}),
        error.PinsTwoCommits => fail("--same-commit, but the Crane base and the tip are two commits: a base-vs-base pair is one commit against itself", .{}),
        error.PinBaseWithoutTip => fail("a crane_base pin needs the crane pin it is the base of", .{}),
        error.PinQuickBesideRelease => fail("a " ++ journal.quick_build ++ " beside a release build: two kinds of build differ by more than the change; build both sides alike", .{}),
        // The user, 2026-11-06: one fixed CPU target for every Crane build
        // compared (docs/performance.md, "The CPU target").
        error.PinWrongTarget => {
            for (pins.items) |p| if (p.name.isCrane() and p.name != .crane_control) std.debug.print("perf_bench:   {s}: target_cpu {s}\n", .{ @tagName(p.name), p.target_cpu orelse "(none)" });
            fail("the Crane builds compared are built for different CPU targets: rebuild them with one -Dcpu", .{});
        },
    };
    std.debug.print("perf_bench: {d} engines pinned\n", .{pins.items.len});
    return .{ .suite = s, .pins = pins.items };
}

/// `perf_bench check`'s launches (perf1-guard, 2026-11-24): the check
/// page once in every pinned engine, in a scratch directory deleted after;
/// exits 2 naming each engine with no result for it. Pins alone say nothing
/// of a console whose every script throws (2026-11-23: every workload of
/// two windows timed out, 7 h and 5 h).
fn checkLaunches(gpa: Allocator, arena: Allocator, io: Io, args: *const Args, inputs: Inputs, environ: *const std.process.Environ.Map) !void {
    const root = args.need("root");
    const reader: PageReader = .{ .io = io, .root = root };
    if (reader.read(arena, runner.check_page.page) == null) fail("{s}/{s}: the check page is missing", .{ root, runner.check_page.page });
    const tmp_root = environ.get("TMPDIR") orelse "/tmp";
    const stamp = Io.Clock.real.now(io).nanoseconds;
    const dir = try std.fmt.allocPrint(arena, "{s}/perf_bench-check-{d}-{d}", .{ std.mem.trimEnd(u8, tmp_root, "/"), std.c.getpid(), stamp });
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};
    const timeout_s = args.int(u32, "check-timeout-s", runner.check_page.timeout_s);
    var page = runner.check_page;
    page.timeout_s = timeout_s;
    const pages = try arena.dupe(suite.Page, &.{page});
    std.debug.print("perf_bench: check: {s} once in each of {d} engines (no result in {d} s fails)\n", .{ page.page, inputs.pins.len, timeout_s });
    var r = runner.Runner.init(gpa, io, .{
        .suite = .{ .format = inputs.suite.format, .pages = pages },
        .root = root,
        .out_dir = dir,
        .profile_root = try std.fmt.allocPrint(arena, "{s}/profiles", .{dir}),
        .round = 0,
        .runs = 1,
        .pins = inputs.pins,
        .host = try hostInfo(arena, io),
        .environ = environ,
        .stop_files = try args.all(arena, "stop-file"),
        .iterations = 1,
        .warmup = 0,
        .warmup_ms = 0,
        .settle_ms = 100,
        .max_failed_in_a_row = 0,
    });
    const outcome = try r.run();
    if (outcome == .stopped) {
        std.debug.print("perf_bench: check: stopped by a STOP file\n", .{});
        std.process.exit(3);
    }
    const journal_path = try std.fmt.allocPrint(arena, "{s}/journal.jsonl", .{dir});
    const bytes = Io.Dir.cwd().readFileAlloc(io, journal_path, arena, .limited(16 << 20)) catch |err| fail("check: {s}: {t}", .{ journal_path, err });
    var failure: journal.Failure = .{};
    const records = journal.parseJournal(arena, bytes, &failure) catch |err| fail("check: {s}:{d}: {t}", .{ journal_path, failure.line, err });
    var all_problems: std.ArrayList([]const u8) = .empty;
    try all_problems.appendSlice(arena, try runner.checkProblems(arena, records, inputs.pins));
    // Each Crane build started from its snapshot (GitHub #211: it is built
    // into the binary, so a frozen dir's file list cannot say so).
    for (inputs.pins, 0..) |pin, i| {
        if (!pin.name.isCrane()) continue;
        const label = try engines.pinLabel(arena, inputs.pins, i);
        const log_path = try std.fmt.allocPrint(arena, "{s}/logs/{s}.0.0.log", .{ dir, label });
        const log = Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(16 << 20)) catch "";
        if (try runner.snapshotProblem(arena, label, log)) |p| try all_problems.append(arena, p);
    }
    const problems = all_problems.items;
    for (problems) |p| std.debug.print("perf_bench: check FAILED: {s}\n", .{p});
    if (problems.len > 0) {
        // Each failing engine's own output (its log's last lines), for the
        // first look, before the scratch directory goes.
        for (inputs.pins, 0..) |_, i| {
            const label = try engines.pinLabel(arena, inputs.pins, i);
            const named = for (problems) |p| {
                if (std.mem.startsWith(u8, p, label) and p.len > label.len and p[label.len] == ':') break true;
            } else false;
            if (!named) continue;
            const log_path = try std.fmt.allocPrint(arena, "{s}/logs/{s}.0.0.log", .{ dir, label });
            const log = Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(16 << 20)) catch "";
            std.debug.print("perf_bench: check: {s}'s output, its last lines:\n{s}\n", .{ label, lastLines(log, 20) });
        }
        fail("{d} problem(s) in the check launches of {d} engines (no result for {s}, or a Crane console without its snapshot): not a window's input", .{ problems.len, inputs.pins.len, runner.check_page.workloads[0] });
    }
    std.debug.print("perf_bench: check: every engine answered {s}, every Crane console from its snapshot\n", .{runner.check_page.workloads[0]});
}

/// `perf_bench count <base dir> <tip dir>` (count.zig): both consoles pinned
/// from their own dirs, the suite run for its instruction counts alone, and
/// the rows compared.
fn runCount(gpa: Allocator, arena: Allocator, io: Io, given: Args, environ: *const std.process.Environ.Map) !void {
    var args = given;
    const dirs = args.positional.items;
    if (dirs.len != 2) fail("count: name two console dirs, the base and the tip", .{});
    const out = args.need("out");
    Io.Dir.cwd().createDirPath(io, out) catch |err| fail("{s}: {t}", .{ out, err });
    for ([2]engines.Name{ .crane_base, .crane }, dirs) |name, dir| {
        const modes = try readConsoleFile(arena, io, dir, "crane.modes");
        const info = try readConsoleFile(arena, io, dir, "BUILD_INFO");
        const binary = try std.fs.path.join(arena, &.{ dir, "crane" });
        var hex: [64]u8 = undefined;
        engines.sha256File(io, binary, &hex) catch |err| fail("{s}: {t}", .{ binary, err });
        const text = count.pinText(arena, name, dir, modes, info, &hex) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NoCommit => fail("{s}/BUILD_INFO names no commit=<sha>: write one line, `commit=<sha> v8=<version>`", .{dir}),
            error.BadModes => fail("{s}/crane.modes has no optimize= and target_cpu= lines", .{dir}),
        };
        const pin = try std.fmt.allocPrint(arena, "{s}/{t}.pin", .{ out, name });
        Io.Dir.cwd().writeFile(io, .{ .sub_path = pin, .data = text }) catch |err| fail("{s}: {t}", .{ pin, err });
        try args.keys.append(arena, "pin");
        try args.values.append(arena, pin);
    }
    const inputs = try checkInputs(arena, io, &args);
    var r = runner.Runner.init(gpa, io, .{
        .suite = inputs.suite,
        .root = args.need("root"),
        .out_dir = out,
        .profile_root = try std.fmt.allocPrint(arena, "{s}/profiles", .{out}),
        .round = 0,
        .runs = args.int(u32, "runs", 3),
        .pins = inputs.pins,
        .host = try hostInfo(arena, io),
        .environ = environ,
        .stop_files = try args.all(arena, "stop-file"),
        .only = args.get("only"),
        // A page's rest between its workloads is for the clock and the
        // footprint, which are not read here.
        .settle_ms = 200,
        .order = .balanced,
        .at_once = args.int(u32, "at-once", 4),
        .instructions_only = true,
    });
    if (runner.atOnceProblem(r.config)) |why| fail("{s}", .{why});
    const outcome = try r.run();
    const path = try std.fmt.allocPrint(arena, "{s}/journal.jsonl", .{out});
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| fail("{s}: {t}", .{ path, err });
    var failure: journal.Failure = .{};
    const records = journal.parseJournal(arena, bytes, &failure) catch |err| fail("{s}:{d}: {t}", .{ path, failure.line, err });
    const rows = try count.rows(arena, records);
    var tsv: Io.Writer.Allocating = .init(arena);
    try count.writeTsv(&tsv.writer, rows);
    const tsv_path = try std.fmt.allocPrint(arena, "{s}/count.tsv", .{out});
    Io.Dir.cwd().writeFile(io, .{ .sub_path = tsv_path, .data = tsv.written() }) catch |err| fail("{s}: {t}", .{ tsv_path, err });
    var table: Io.Writer.Allocating = .init(arena);
    try table.writer.print("count: base {s}, tip {s}, each a {s}: a lane's own count, never a cost pair\n", .{ inputs.pins[0].version, inputs.pins[1].version, inputs.pins[0].build });
    try count.writeTable(&table.writer, arena, rows, args.int(u32, "most", 20));
    try Io.File.stdout().writeStreamingAll(io, table.written());
    // As `run` ends: a run cut short is not read as a whole one.
    if (outcome != .complete) {
        var buf: [1024]u8 = undefined;
        var w: Io.Writer = .fixed(&buf);
        outcome.line(&w) catch {};
        std.debug.print("{s}", .{w.buffered()});
        std.process.exit(outcome.exitCode());
    }
}

/// A small text file of a console dir, or the end of the run.
fn readConsoleFile(arena: Allocator, io: Io, dir: []const u8, file: []const u8) Allocator.Error![]const u8 {
    const path = try std.fs.path.join(arena, &.{ dir, file });
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 16)) catch |err| fail("{s}: {t}", .{ path, err });
}

/// `--order=rotate|balanced` (runner.Order; default rotate).
fn parseOrder(text: ?[]const u8) runner.Order {
    const t = text orelse return .rotate;
    return std.meta.stringToEnum(runner.Order, t) orelse fail("--order={s}: rotate or balanced", .{t});
}

/// The last `n` lines of `text` (all of it when it has fewer).
pub fn lastLines(text: []const u8, n: usize) []const u8 {
    const t = std.mem.trimEnd(u8, text, "\n");
    var seen: usize = 0;
    var i = t.len;
    while (i > 0) {
        i -= 1;
        if (t[i] == '\n') {
            seen += 1;
            if (seen == n) return t[i + 1 ..];
        }
    }
    return t;
}

test "the last lines of a log" {
    try std.testing.expectEqualStrings("c\nd", lastLines("a\nb\nc\nd\n", 2));
    try std.testing.expectEqualStrings("a\nb", lastLines("a\nb", 5));
    try std.testing.expectEqualStrings("", lastLines("", 3));
    try std.testing.expectEqualStrings("d", lastLines("a\nb\nc\nd", 1));
}

/// A command's first line of output, trimmed; "" when it fails.
fn capture(arena: Allocator, io: Io, argv: []const []const u8) []const u8 {
    const r = std.process.run(arena, io, .{ .argv = argv }) catch return "";
    return std.mem.trim(u8, r.stdout, " \t\r\n");
}

/// The measuring host, as every row records it.
pub fn hostInfo(arena: Allocator, io: Io) !journal.Host {
    // The Mac's LocalHostName where it has one, the name a window checks and
    // BUILD_INFO records (window.zig `hostName`; macos-2's `hostname -s` read
    // "Mac", lane chat3cal1); Linux's `hostname -s`.
    const name = window.hostName(arena, io) catch capture(arena, io, &.{ "hostname", "-s" });
    if (builtin.os.tag == .linux) {
        const release = capture(arena, io, &.{ "uname", "-r" });
        // /proc files are read to their end (their size reads 0, so a read
        // sized by the file's length gets nothing: linux-1's first rows said
        // "unknown", 0 cores, 0 bytes).
        const cpuinfo = proc.linux.readFile("/proc/cpuinfo", try arena.alloc(u8, 1 << 20)) orelse "";
        const meminfo = proc.linux.readFile("/proc/meminfo", try arena.alloc(u8, 64 << 10)) orelse "";
        const os_release = Io.Dir.cwd().readFileAlloc(io, "/etc/os-release", arena, .limited(1 << 20)) catch "";
        return .{
            .name = if (name.len > 0) name else "unknown",
            .os = try linuxOsName(arena, os_release, release),
            .arch = @tagName(builtin.cpu.arch),
            .cpu = linuxCpuName(cpuinfo) orelse "unknown",
            .cores = linuxCores(cpuinfo),
            .memory_bytes = linuxMemoryBytes(meminfo),
            .tuning = try linuxTuning(arena, cpuinfo, .{
                .smt = proc.linux.readFile("/sys/devices/system/cpu/smt/active", try arena.alloc(u8, 64)),
                .governor = proc.linux.readFile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", try arena.alloc(u8, 64)),
                .boost = proc.linux.readFile("/sys/devices/system/cpu/cpufreq/boost", try arena.alloc(u8, 64)),
                .nmi_watchdog = proc.linux.readFile("/proc/sys/kernel/nmi_watchdog", try arena.alloc(u8, 64)),
                .perf_event_paranoid = proc.linux.readFile("/proc/sys/kernel/perf_event_paranoid", try arena.alloc(u8, 64)),
            }),
        };
    }
    const product = capture(arena, io, &.{ "sw_vers", "-productVersion" });
    const build_v = capture(arena, io, &.{ "sw_vers", "-buildVersion" });
    const cpu = capture(arena, io, &.{ "sysctl", "-n", "machdep.cpu.brand_string" });
    const cores = std.fmt.parseInt(u32, capture(arena, io, &.{ "sysctl", "-n", "hw.ncpu" }), 10) catch 0;
    const mem = std.fmt.parseInt(u64, capture(arena, io, &.{ "sysctl", "-n", "hw.memsize" }), 10) catch 0;
    return .{
        .name = if (name.len > 0) name else "unknown",
        .os = if (product.len > 0) try std.fmt.allocPrint(arena, "macOS {s} ({s})", .{ product, build_v }) else @tagName(builtin.os.tag),
        .arch = @tagName(builtin.cpu.arch),
        .cpu = if (cpu.len > 0) cpu else "unknown",
        .cores = cores,
        .memory_bytes = mem,
    };
}

/// A Linux host's name for the journal: /etc/os-release's PRETTY_NAME and
/// the kernel's release ("Ubuntu 24.04.1 LTS (Linux 6.8.0-48-generic)").
fn linuxOsName(arena: Allocator, os_release: []const u8, kernel: []const u8) ![]const u8 {
    var pretty: []const u8 = "Linux";
    var lines = std.mem.splitScalar(u8, os_release, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "PRETTY_NAME=")) continue;
        const value = std.mem.trim(u8, line["PRETTY_NAME=".len..], " \t\r\"'");
        if (value.len > 0) pretty = value;
    }
    if (kernel.len == 0) return pretty;
    return std.fmt.allocPrint(arena, "{s} (Linux {s})", .{ pretty, kernel });
}

/// The value of /proc/cpuinfo's first `key` line ("model name\t: AMD ...").
fn cpuinfoValue(cpuinfo: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, cpuinfo, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..colon], " \t"), key)) continue;
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t\r");
        if (value.len > 0) return value;
    }
    return null;
}

/// What of the machine moves a figure and is not its name, its CPU or its
/// kernel (`journal.Host.tuning`): the CPU's microcode, whether each core
/// runs two threads, how its clock is governed, and what the kernel lets a
/// launch count (perf_event_linux.zig).
fn linuxTuning(arena: Allocator, cpuinfo: []const u8, files: struct {
    smt: ?[]const u8 = null,
    governor: ?[]const u8 = null,
    boost: ?[]const u8 = null,
    nmi_watchdog: ?[]const u8 = null,
    perf_event_paranoid: ?[]const u8 = null,
}) !?[]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "microcode", cpuinfoValue(cpuinfo, "microcode") },
        .{ "smt", files.smt },
        .{ "governor", files.governor },
        .{ "boost", files.boost },
        .{ "nmi_watchdog", files.nmi_watchdog },
        .{ "perf_event_paranoid", files.perf_event_paranoid },
    }) |part| {
        const text = std.mem.trim(u8, part[1] orelse continue, " \t\r\n");
        if (text.len > 0) try out.print(arena, "{s}{s}={s}", .{ if (out.items.len > 0) " " else "", part[0], text });
    }
    return if (out.items.len > 0) out.items else null;
}

/// The CPU's name: x86's "model name"; an Arm host has none and gives its
/// part numbers instead.
fn linuxCpuName(cpuinfo: []const u8) ?[]const u8 {
    return cpuinfoValue(cpuinfo, "model name") orelse cpuinfoValue(cpuinfo, "Model") orelse cpuinfoValue(cpuinfo, "CPU part");
}

/// How many logical CPUs /proc/cpuinfo lists (its "processor" lines).
fn linuxCores(cpuinfo: []const u8) u32 {
    var n: u32 = 0;
    var lines = std.mem.splitScalar(u8, cpuinfo, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, line[0..colon], " \t"), "processor")) n += 1;
    }
    return n;
}

/// /proc/meminfo's MemTotal ("MemTotal:       131811640 kB"), in bytes.
fn linuxMemoryBytes(meminfo: []const u8) u64 {
    var lines = std.mem.splitScalar(u8, meminfo, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "MemTotal:")) continue;
        var it = std.mem.tokenizeAny(u8, line["MemTotal:".len..], " \t");
        const kb = std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch return 0;
        return kb * 1024;
    }
    return 0;
}

test "this host's description on Linux: a CPU, its cores and its memory, read from /proc" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const host = try hostInfo(arena.allocator(), std.testing.io);
    try std.testing.expect(host.cores > 0);
    try std.testing.expect(host.memory_bytes > 0);
    try std.testing.expect(!std.mem.eql(u8, host.cpu, "unknown"));
    try std.testing.expect(std.mem.indexOf(u8, host.os, "Linux") != null);
}

test "a Linux host's description: its distribution and kernel, CPU, cores and memory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const os_release =
        \\PRETTY_NAME="Ubuntu 24.04.1 LTS"
        \\NAME="Ubuntu"
        \\VERSION_ID="24.04"
        \\
    ;
    try std.testing.expectEqualStrings("Ubuntu 24.04.1 LTS (Linux 6.8.0-48-generic)", try linuxOsName(a, os_release, "6.8.0-48-generic"));
    try std.testing.expectEqualStrings("Linux (Linux 6.8.0)", try linuxOsName(a, "", "6.8.0"));
    try std.testing.expectEqualStrings("Linux", try linuxOsName(a, "", ""));
    const cpuinfo = "processor\t: 0\nvendor_id\t: AuthenticAMD\nmodel name\t: AMD Ryzen 9 7950X 16-Core Processor\ncpu MHz\t\t: 4491.540\n\n" ++
        "processor\t: 1\nvendor_id\t: AuthenticAMD\nmodel name\t: AMD Ryzen 9 7950X 16-Core Processor\n";
    try std.testing.expectEqualStrings("AMD Ryzen 9 7950X 16-Core Processor", linuxCpuName(cpuinfo).?);
    try std.testing.expectEqual(@as(u32, 2), linuxCores(cpuinfo));
    try std.testing.expectEqual(@as(?[]const u8, null), linuxCpuName("processor\t: 0\n"));
    try std.testing.expectEqual(@as(u64, 131811640 * 1024), linuxMemoryBytes("MemTotal:       131811640 kB\nMemFree:        1024 kB\n"));
    try std.testing.expectEqual(@as(u64, 0), linuxMemoryBytes("MemFree: 1 kB\n"));
    // What else moves a figure: what the host says of it, and nothing for one that says nothing.
    try std.testing.expectEqualStrings("microcode=0xb700037 smt=1 governor=powersave boost=1 nmi_watchdog=0 perf_event_paranoid=1", (try linuxTuning(a, "processor\t: 0\nmicrocode\t: 0xb700037\n", .{ .smt = "1\n", .governor = "powersave\n", .boost = "1\n", .nmi_watchdog = "0\n", .perf_event_paranoid = "1\n" })).?);
    try std.testing.expectEqualStrings("governor=performance", (try linuxTuning(a, cpuinfo, .{ .governor = "performance\n", .boost = "\n" })).?);
    try std.testing.expectEqual(@as(?[]const u8, null), try linuxTuning(a, cpuinfo, .{}));
}

fn runGcBench(gpa: Allocator, arena: Allocator, io: Io, args: *const Args) !void {
    const bin = args.need("gc-bench");
    const pin_text = Io.Dir.cwd().readFileAlloc(io, args.need("pin"), arena, .limited(64 * 1024)) catch |err| fail("pin: {t}", .{err});
    const pin = engines.parsePin(arena, pin_text) catch |err| fail("pin: {t}", .{err});
    if (!pin.name.isCrane()) fail("gc-bench rows are Crane's: the pin is {s}'s", .{@tagName(pin.name)});
    var gc_hex: [64]u8 = undefined;
    engines.sha256File(io, bin, &gc_hex) catch |err| fail("{s}: {t}", .{ bin, err });
    var rows: std.ArrayList(gcbench.Row) = .empty;
    if (args.get("rows")) |list| {
        var it = std.mem.tokenizeScalar(u8, list, ',');
        while (it.next()) |name| try rows.append(arena, gcbench.find(name) orelse fail("no gc_bench row {s}", .{name}));
    } else try rows.appendSlice(arena, &gcbench.rows);
    const out = args.need("out");
    try Io.Dir.cwd().createDirPath(io, out);
    var dir = try Io.Dir.cwd().openDir(io, out, .{});
    defer dir.close(io);
    var file = try dir.createFile(io, "journal.jsonl", .{ .exclusive = true });
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(io, &buf);
    const host = try hostInfo(arena, io);
    const runs = args.int(u32, "runs", 5);
    const round = args.int(u32, "round", 0);
    const stop_file = args.get("stop-file");
    var run_i: u32 = 0;
    outer: while (run_i < runs) : (run_i += 1) {
        for (rows.items) |row| {
            if (stop_file) |f| if (Io.Dir.cwd().access(io, f, .{})) |_| break :outer else |_| {};
            var ra: std.heap.ArenaAllocator = .init(gpa);
            defer ra.deinit();
            const a = ra.allocator();
            const cmd = try gcbench.argv(a, bin, row);
            const ts = Io.Clock.real.now(io);
            const secs: u64 = @intCast(@divFloor(ts.nanoseconds, std.time.ns_per_s));
            const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
            const yd = es.getEpochDay().calculateYearDay();
            const md = yd.calculateMonthDay();
            const ds = es.getDaySeconds();
            const time = try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() });
            // In gc_bench's own directory, as the lanes' series run it (`cd
            // <bins> && ./gc_bench`): a gc_bench from before GitHub #211 reads
            // the snapshot file beside it; a later one carries its snapshot.
            const result = std.process.run(a, io, .{ .argv = cmd, .cwd = .{ .path = std.fs.path.dirname(bin) orelse "." } }) catch |err| fail("gc_bench: {t}", .{err});
            const text = try std.mem.concat(a, u8, &.{ result.stdout, result.stderr });
            const f = gcbench.parse(text);
            var rec: journal.Record = .{
                .format = journal.format_name,
                .round = round,
                .time = time,
                .host = host,
                .engine = .{ .name = pin.name, .version = pin.version, .build = pin.build, .commit = pin.commit, .optimize = pin.optimize, .target_cpu = pin.target_cpu, .v8 = pin.v8, .binary = bin, .binary_sha256 = &gc_hex, .flags = cmd[3..] },
                .page = "gc_bench",
                .workload = try std.fmt.allocPrint(a, "gc-bench.{s}", .{row.name}),
                .kind = .gc_bench,
                .run = run_i,
                .status = .ok,
                .ops = row.cycles,
                .instructions = f.instructions,
                .counters = try gcbench.counters(a, f),
            };
            if (f.wall_s) |s| rec.wall_ms = try a.dupe(f64, &.{s * 1000.0});
            // GNU time (Linux) reports no footprint: the largest resident size stands in (gcbench.zig).
            if (f.peak_footprint orelse f.max_rss) |p| rec.memory = .{ .footprint_start = 0, .footprint_end = p, .footprint_peak = p, .resident_end = f.max_rss orelse 0, .processes = 1 };
            const exited_ok = switch (result.term) {
                .exited => |code| code == 0,
                else => false,
            };
            if (!exited_ok or rec.wall_ms.len == 0 or rec.memory == null) {
                rec.status = .crash;
                rec.message = try std.fmt.allocPrint(a, "gc_bench ended {f}", .{result.term});
            }
            try journal.writeLine(&w.interface, rec);
            try w.interface.flush();
            std.debug.print("perf_bench: gc-bench.{s} run {d}: {s}\n", .{ row.name, run_i, @tagName(rec.status) });
        }
    }
}

/// A quick build's journal is a lane's own count: no verdict, report or
/// published round reads it (journal.zig `quick_build`).
fn refuseQuickBuild(path: []const u8, records: []const journal.Record) void {
    const r = journal.firstOfQuickBuild(records) orelse return;
    fail("{s}: rows of a " ++ journal.quick_build ++ " ({s} {s}): a lane's own count, never a cost pair, a report or a published round", .{ path, @tagName(r.engine.name), r.engine.version });
}

/// Every *.jsonl below `dir`.
fn readJournals(arena: Allocator, io: Io, dir_path: []const u8) ![]const journal.Record {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ dir_path, err });
    defer dir.close(io);
    var walker = try dir.walk(arena);
    defer walker.deinit();
    var paths: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.basename, ".jsonl")) continue;
        try paths.append(arena, try arena.dupe(u8, e.path));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    var all: std.ArrayList(journal.Record) = .empty;
    for (paths.items) |p| {
        const bytes = try dir.readFileAlloc(io, p, arena, .limited(1 << 30));
        var failure: journal.Failure = .{};
        const records = journal.parseJournal(arena, bytes, &failure) catch |err| fail("{s}/{s}:{d}: {t}", .{ dir_path, p, failure.line, err });
        refuseQuickBuild(try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir_path, p }), records);
        try all.appendSlice(arena, records);
    }
    if (all.items.len == 0) fail("no journal records below {s}", .{dir_path});
    std.debug.print("perf_bench: {d} records from {d} journals\n", .{ all.items.len, paths.items.len });
    return all.items;
}

/// One pass of a cost pair from the journals below `dir`.
fn costPass(arena: Allocator, io: Io, dir: []const u8) !cost.Pass {
    return cost.passOf(arena, try readJournals(arena, io, dir)) catch |err| switch (err) {
        error.NoTip => fail("{s}: no row of crane (the tip)", .{dir}),
        error.NoBase => fail("{s}: no row of crane_base (the base the tip is compared with)", .{dir}),
        error.TwoTips => fail("{s}: rows of two versions of crane - one pass compares one tip", .{dir}),
        error.TwoBases => fail("{s}: rows of two versions of crane_base - one pass compares one base", .{dir}),
        error.OutOfMemory => return err,
    };
}

/// `perf_bench daily-check`: the daily Linux round's checks (daily_check.zig).
fn runDailyCheck(arena: Allocator, io: Io, args: *const Args) !void {
    const dir = args.need("journals");
    const records = try readJournals(arena, io, dir);
    // --base-engine: the side today is read against - the last round's
    // console (crane_control, the round's) or a window's base (crane_base:
    // the checks read over a cost window's pass, a dry run on real rows).
    const base_engine = if (args.get("base-engine")) |t| (std.meta.stringToEnum(journal.EngineName, t) orelse fail("--base-engine={s}: no such engine", .{t})) else journal.EngineName.crane_control;
    const pass = cost.passOfEngines(arena, records, .crane, base_engine) catch |err| switch (err) {
        error.NoTip => fail("{s}: no row of crane (today's main)", .{dir}),
        error.NoBase => fail("{s}: no row of {t} (the side today is read against)", .{ dir, base_engine }),
        error.TwoTips, error.TwoBases => fail("{s}: two versions of one side", .{dir}),
        error.OutOfMemory => return err,
    };
    // The anchor, where the round pinned one.
    const anchor: ?cost.Pass = if (base_engine == .crane_base) null else cost.passOfEngines(arena, records, .crane, .crane_base) catch null;
    var store: fences.Store = .{};
    if (args.get("fences")) |path| store = fences.parse(arena, Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20)) catch |err| fail("--fences={s}: {t}", .{ path, err })) catch |err| fail("--fences={s}: not a fence store ({t})", .{ path, err });
    const fp: ?[]const u8 = if (args.get("fingerprint")) |p| (Io.Dir.cwd().readFileAlloc(io, p, arena, .limited(64 << 10)) catch null) else null;
    const prev: ?[]const u8 = if (args.get("previous-fingerprint")) |p| (Io.Dir.cwd().readFileAlloc(io, p, arena, .limited(64 << 10)) catch null) else null;
    var out: Io.Writer.Allocating = .init(arena);
    // The browsers beside themselves, over the rounds so far (this one is among them).
    const drifts: []const standing.Drift = if (args.get("series")) |series| blk: {
        const m = try report.build(arena, try readJournals(arena, io, series));
        break :blk try standing.drift(arena, &m, records[0].round);
    } else &.{};
    const res = try daily_check.check(arena, &out.writer, &pass, &store, fp, prev, if (anchor) |*ap| ap else null, drifts);
    if (args.get("out")) |path| try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = out.written() });
    try Io.File.stdout().writeStreamingAll(io, out.written());
    std.process.exit(if (res.alert()) 1 else 0);
}

/// `perf_bench fences`: the speed tripwire's store (fences.zig).
fn runFences(arena: Allocator, io: Io, args: *const Args) !void {
    const verb = if (args.positional.items.len > 0) args.positional.items[0] else fail("fences: seed or update", .{});
    const store_path = args.need("store");
    var store: fences.Store = .{};
    if (std.mem.eql(u8, verb, "seed")) {
        const path = args.need("replay");
        const raw = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| fail("{s}: {t}", .{ path, err });
        const text = if (std.mem.endsWith(u8, path, ".gz")) blk: {
            var in: Io.Reader = .fixed(raw);
            var out: Io.Writer.Allocating = .init(arena);
            var d: std.compress.flate.Decompress = .init(&in, .gzip, &.{});
            _ = d.reader.streamRemaining(&out.writer) catch |err| fail("{s}: {t}", .{ path, err });
            break :blk out.written();
        } else raw;
        const wins = fences.parseReplay(arena, text) catch |err| fail("{s}: not a replay ({t})", .{ path, err });
        store = try fences.seedFromReplay(arena, wins);
    } else if (std.mem.eql(u8, verb, "update")) {
        const existing = Io.Dir.cwd().readFileAlloc(io, store_path, arena, .limited(16 << 20)) catch |err| fail("{s}: {t}", .{ store_path, err });
        store = fences.parse(arena, existing) catch |err| fail("{s}: not a fence store ({t})", .{ store_path, err });
        const skip_taken = args.get("skip-taken") != null;
        const dirs = args.positional.items[1..];
        if (dirs.len == 0) fail("fences update: name one or more window directories", .{});
        const Win = struct { dir: []const u8, end: []const u8, samples: fences.WindowSamples };
        var wins: std.ArrayList(Win) = .empty;
        for (dirs) |dir| {
            const window_text = readIn(arena, io, dir, "WINDOW") orelse fail("{s}: no WINDOW - not a window's out", .{dir});
            const facts = fences.windowFacts(window_text);
            if (!std.mem.eql(u8, facts.os, "linux")) fail("{s}: os={s}: the fences are Linux windows' (a Mac's cycles are another host's)", .{ dir, facts.os });
            const log = readIn(arena, io, dir, "window.log") orelse "";
            const load_avg = fences.defaultLoadOf(log) orelse fail("{s}/window.log: no default pass's load - its regime is unknown", .{dir});
            const default_dir = try std.fs.path.join(arena, &.{ dir, "default" });
            const files = try journalFiles(arena, io, default_dir);
            const id = fences.windowId(files);
            const base_engine = std.meta.stringToEnum(journal.EngineName, facts.base_engine) orelse fail("{s}/WINDOW: base_engine={s} is no engine", .{ dir, facts.base_engine });
            const pass = cost.passOfEngines(arena, try readJournals(arena, io, default_dir), .crane, base_engine) catch |err| fail("{s}: no pair of crane and {t} ({t})", .{ default_dir, base_engine, err });
            const stats_rows = try cost.tripwireStats(arena, &pass, .{});
            try wins.append(arena, .{ .dir = dir, .end = (try fences.endStampOf(arena, log)) orelse "", .samples = .{
                .id = try arena.dupe(u8, &id),
                .regime = .ofLoad(load_avg),
                .samples = if (facts.samePair()) &.{} else try fences.samplesOf(arena, stats_rows),
            } });
        }
        // Oldest first, whatever order they were named in: the same inputs
        // write the same bytes.
        std.mem.sort(Win, wins.items, {}, struct {
            fn lt(_: void, x: Win, y: Win) bool {
                const o = std.mem.order(u8, x.end, y.end);
                if (o != .eq) return o == .lt;
                return std.mem.lessThan(u8, x.samples.id, y.samples.id);
            }
        }.lt);
        for (wins.items) |w| {
            fences.update(arena, &store, w.samples) catch |err| switch (err) {
                error.AlreadyTaken => if (skip_taken) {
                    std.debug.print("perf_bench fences: {s}: window {s} taken in already - skipped\n", .{ w.dir, w.samples.id });
                    continue;
                } else fail("{s}: window {s} is in the store already: nothing written (--skip-taken skips such windows)", .{ w.dir, w.samples.id }),
                error.OutOfMemory => return err,
            };
            std.debug.print("perf_bench fences: {s}: window {s}, {t}, {d} samples\n", .{ w.dir, w.samples.id, w.samples.regime, w.samples.samples.len });
        }
    } else fail("fences: {s}: seed or update", .{verb});
    var out: Io.Writer.Allocating = .init(arena);
    try fences.write(&out.writer, arena, &store);
    // Written whole, then moved into place.
    const tmp_path = try std.fmt.allocPrint(arena, "{s}.tmp", .{store_path});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = out.written() });
    try Io.Dir.cwd().rename(tmp_path, Io.Dir.cwd(), store_path, io);
    std.debug.print("perf_bench fences: {s}: {d} windows, {d} keys\n", .{ store_path, store.windows.items.len, store.lines.items.len });
}

/// `name` in `dir`, whole; null when it cannot be read.
fn readIn(arena: Allocator, io: Io, dir: []const u8, name: []const u8) ?[]const u8 {
    const path = std.fs.path.join(arena, &.{ dir, name }) catch return null;
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch null;
}

/// Every journal.jsonl below `dir_path`, its path relative to it and its
/// bytes (a window's id, fences.windowId).
fn journalFiles(arena: Allocator, io: Io, dir_path: []const u8) ![]fences.JournalFile {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ dir_path, err });
    defer dir.close(io);
    var walker = try dir.walk(arena);
    defer walker.deinit();
    var out: std.ArrayList(fences.JournalFile) = .empty;
    while (try walker.next(io)) |e| {
        if (e.kind != .file or !std.mem.eql(u8, e.basename, "journal.jsonl")) continue;
        const path = try arena.dupe(u8, e.path);
        try out.append(arena, .{ .path = path, .bytes = try dir.readFileAlloc(io, path, arena, .limited(1 << 30)) });
    }
    return out.items;
}

/// Whether any row of `pass` has cycles on both sides (the speed tripwire's
/// figure: Linux counts them, and macOS).
fn passHasCycles(pass: *const cost.Pass) bool {
    for (pass.rows) |*r| if (r.tip.of(.cycles).len > 0 and r.base.of(.cycles).len > 0) return true;
    return false;
}

fn writeCost(arena: Allocator, io: Io, args: *const Args) !void {
    // --memory alone (a window run with --steps=M,C): the memory pass is
    // judged by the rule, and time and instructions are not (cost.Options
    // `memory_only`; main, 2026-11-30).
    const memory_only = args.get("default") == null;
    if (memory_only and args.get("memory") == null) fail("cost needs --default=<dir>, --memory=<dir>, or both", .{});
    const default_dir = args.get("default") orelse args.need("memory");
    const default = try costPass(arena, io, default_dir);
    var memory: ?cost.Pass = null;
    if (args.get("memory")) |dir| memory = try costPass(arena, io, dir);
    // --pressure: the pressure pass, whose collected figure rule (b) reads
    // ([ruling mempress1-3]).
    var pressure: ?cost.Pass = null;
    if (args.get("pressure")) |dir| pressure = try costPass(arena, io, dir);
    // --second: the near-bar second read's pass (lane nearbar1): the pages of
    // the default pass's rows near the bar, timed again in the same window.
    var second: ?cost.Pass = null;
    if (args.get("second")) |dir| {
        if (memory_only) fail("--second is a default pass's second read: it needs --default", .{});
        second = try costPass(arena, io, dir);
    }
    const bar = if (args.get("bar")) |text| std.fmt.parseFloat(f64, text) catch fail("--bar={s} is not a ratio", .{text}) else cost.default_bar;
    if (!(bar > 1)) fail("--bar={d} is not above 1: the bar is the tip's figure over the base's", .{bar});
    // The speed tripwire (GitHub #692): read on a default pass with cycles.
    // Its regime from --regime, or from the load the window's default pass
    // read (--load: quiet under 3); beside the builds where neither is given
    // (the wider bars). Its fences from --fences (tests/perf/fences.tsv);
    // none given: every work-unchanged row at the cap.
    var store: fences.Store = .{};
    var trip: ?cost.TripwireOptions = null;
    const judge = args.get("judge") orelse "all";
    const confirm = std.mem.eql(u8, judge, "confirm");
    if (confirm and (memory_only or !passHasCycles(&default))) fail("--judge=confirm: a confirm judges a default pass's cycles and wall time, and {s} has no cycles", .{default_dir});
    if (!memory_only and passHasCycles(&default)) {
        const load_avg: ?f64 = if (args.get("load")) |text| std.fmt.parseFloat(f64, text) catch fail("--load={s} is not a number", .{text}) else null;
        const regime: fences.Regime = if (confirm) .quiet else if (args.get("regime")) |text|
            (std.meta.stringToEnum(fences.Regime, text) orelse fail("--regime={s}: quiet or loaded", .{text}))
        else if (load_avg) |l| fences.Regime.ofLoad(l) else .loaded;
        if (args.get("fences")) |path| store = fences.parse(arena, Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20)) catch |err| fail("--fences={s}: {t}", .{ path, err })) catch |err| fail("--fences={s}: not a fence store ({t})", .{ path, err });
        trip = .{
            .regime = regime,
            .load = load_avg,
            .store = &store,
            .store_name = args.get("fences") orelse "",
            .suite_bar = if (args.get("suite-bar")) |text| std.fmt.parseFloat(f64, text) catch fail("--suite-bar={s} is not a ratio", .{text}) else tripwire.suite_bar_job,
            .all_rows = confirm,
        };
    }
    var out: Io.Writer.Allocating = .init(arena);
    const summary = try cost.write(&out.writer, arena, &default, if (memory) |*p| p else null, .{
        .tripwire = trip,
        .bar = bar,
        .default_name = default_dir,
        .memory_name = args.get("memory") orelse "",
        .memory_only = memory_only,
        .pressure = if (pressure) |*p| p else null,
        .pressure_name = args.get("pressure") orelse "",
        .second = if (second) |*p| p else null,
        .second_name = args.get("second") orelse "",
        // --judge=instructions: an instruction verdict (a Linux job): time
        // reported, never judged (lane linperf1).
        // --judge=confirm: the speed tripwire's confirm (GitHub #692).
        .judge_time = if (std.mem.eql(u8, judge, "instructions") or confirm) false else if (std.mem.eql(u8, judge, "all")) true else fail("--judge={s}: instructions, confirm or all", .{judge}),
        .confirm = confirm,
    });
    // The table is the command's result: on stdout, appended (a streaming
    // write: stdout may be a log other processes write to).
    var buf: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buf);
    try stdout.interface.writeAll(out.written());
    try stdout.interface.flush();
    // Over the bar and not cleared: the command fails, so a window script
    // cannot read a table it did not look at as a pass.
    if (summary.failed()) std.process.exit(1);
}

fn writeReport(arena: Allocator, io: Io, args: *const Args) !void {
    const records = try readJournals(arena, io, args.need("journals"));
    const model = try report.build(arena, records);
    // --control=<dir> --remeasured=safari[,...]: some engines' rows come
    // from a second window, whose rows of Crane in <dir> are the drift
    // control (docs/performance.md, "Re-measuring an engine").
    var remeasured: ?report.Remeasured = null;
    var control: report.Model = undefined;
    if (args.get("control")) |dir| {
        const list = args.get("remeasured") orelse fail("--control needs --remeasured=<engine>[,<engine>...]", .{});
        var names: std.ArrayList(journal.EngineName) = .empty;
        var it = std.mem.tokenizeScalar(u8, list, ',');
        while (it.next()) |n| try names.append(arena, std.meta.stringToEnum(journal.EngineName, n) orelse fail("--remeasured: no engine {s}", .{n}));
        control = try report.build(arena, try readJournals(arena, io, dir));
        remeasured = .{ .engines = names.items, .control = &control };
        const d = try report.drift(arena, &model, &control, model.latest_round, .crane);
        std.debug.print("perf_bench: drift control: time {d:.3}, memory {d:.3} (over {d} and {d} workloads), {d} outside their band: {s}\n", .{ d.time_ratio orelse 0, d.memory_ratio orelse 0, d.time_n, d.memory_n, d.outside, if (d.within) "within noise" else "NOT within noise" });
    } else if (args.get("remeasured") != null) fail("--remeasured needs --control=<dir>", .{});
    // A Crane-only window (crane against crane_base): its comparison, and
    // every workload outside its band, on stderr as well as on the page.
    if (try report.baseTip(arena, &model, model.latest_round)) |bt| {
        // --base-drift=<dir>: the base's earlier rows (its own round, named
        // `crane` there), which the window's base rows must be within
        // noise of before the tip's rows are published.
        if (args.get("base-drift")) |dir| {
            const earlier = try report.build(arena, try readJournals(arena, io, dir));
            const d = try report.driftBetween(arena, &earlier, earlier.latest_round, .crane, &model, model.latest_round, .crane_base);
            std.debug.print("perf_bench: base drift (crane_base here / crane in {s}, round {d}): time {d:.3}, memory {d:.3} (over {d} and {d} workloads), {d} outside their band: {s}\n", .{ dir, earlier.latest_round, d.time_ratio orelse 0, d.memory_ratio orelse 0, d.time_n, d.memory_n, d.outside, if (d.within) "within noise" else "NOT within noise" });
        }
        std.debug.print("perf_bench: Crane {s} against its base {s}: time {d:.3}, memory {d:.3} (geometric means over {d} and {d} workloads), {d} outside their band\n", .{ bt.tip_version, bt.base_version, bt.time_ratio orelse 0, bt.memory_ratio orelse 0, bt.time_n, bt.memory_n, bt.outside.len });
        for (bt.rows) |row| {
            if (!row.outside) continue;
            std.debug.print("perf_bench:   moved {s}: time {d:.3}, steady {d:.3}, peak {d:.3} (band {d:.2})\n", .{ row.workload, row.time orelse 0, row.steady orelse 0, row.peak orelse 0, row.band });
        }
        // A row with two memory levels on one side only: the comparison
        // set the one-level side against a level of the other, which is
        // right for launch luck and blind to a change of the whole gap -
        // so each such row is named with both sides' counts (lane mem1).
        for (bt.rows) |row| for ([_]report.Measure{ .steady, .peak }) |measure| {
            if (try report.oneSidedLine(arena, row, measure)) |line| std.debug.print("perf_bench:   {s}\n", .{line});
        };
    }
    // A Crane-only round (crane_control): its drift control against the
    // round that measured the same binary, and what the CPU target alone did.
    if (try report.controlDrift(arena, &model, model.latest_round)) |cd| {
        if (cd.earlier_round) |r| {
            std.debug.print("perf_bench: drift control (crane_control {s} here / crane in round {d}): time {d:.3}, memory {d:.3} (over {d} and {d} workloads), {d} outside their band: {s}\n", .{ cd.version, r, cd.drift.time_ratio orelse 0, cd.drift.memory_ratio orelse 0, cd.drift.time_n, cd.drift.memory_n, cd.drift.outside, if (cd.drift.within) "within noise" else "NOT within noise" });
        } else std.debug.print("perf_bench: crane_control {s}: no earlier round measured its binary (sha256 {s})\n", .{ cd.version, cd.sha256 });
    }
    if (try report.targetAlone(arena, &model, model.latest_round)) |t| {
        std.debug.print("perf_bench: the CPU target alone (crane_base for {s} / crane_control for {s}): time {d:.3}, memory {d:.3} (over {d} and {d} workloads)\n", .{ t.base_target, t.control_target, t.versus.time_ratio orelse 0, t.versus.memory_ratio orelse 0, t.versus.time_n, t.versus.memory_n });
    }
    // The user's rule (2026-11-06): a Crane-only round's rows stand beside
    // the browsers' earlier rows only with a drift control within noise.
    switch (try report.standingOf(arena, &model, model.latest_round)) {
        .measured_together, .carried_within_noise => {},
        .carried_without_control => fail("round {d} sets Crane beside the browsers' rows from an earlier round, with no drift control (crane_control: the binary that round measured as crane): not published", .{model.latest_round}),
        .carried_drifted => fail("round {d}'s drift control is not within noise: the host moved since the browsers' rows were measured; not published", .{model.latest_round}),
    }
    const out = try report.render(arena, &model, .{ .site_url = args.get("site-url") orelse report.default_site_url, .remeasured = remeasured });
    const out_dir = args.need("out");
    try Io.Dir.cwd().createDirPath(io, out_dir);
    var dir = try Io.Dir.cwd().openDir(io, out_dir, .{});
    defer dir.close(io);
    var written: usize = 0;
    for ([_]struct { []const u8, []const u8 }{ .{ "index.html", out.index_html }, .{ "card.png", out.card_png } }) |f| {
        // Only what changed is written (a regeneration on the same journals
        // writes nothing).
        if (dir.readFileAlloc(io, f[0], arena, .limited(f[1].len + 1))) |old| {
            if (std.mem.eql(u8, old, f[1])) continue;
        } else |_| {}
        try dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
        written += 1;
    }
    std.debug.print("perf_bench: /performance/ for round {d} in {s}: {d} files written\n", .{ model.latest_round, out_dir, written });
}

/// `perf_bench relabel` (relabel.zig).
fn runRelabel(arena: Allocator, io: Io, args: *const Args) !void {
    if (args.positional.items.len == 0) fail("relabel: name one or more journals", .{});
    var opts: relabel.Options = .{};
    if (args.get("round")) |_| opts.round = args.int(u32, "round", 0);
    if (args.get("drop")) |text| opts.drop = (try relabel.parseEngines(arena, text)) orelse fail("--drop={s}: an engine is not one of the journal's names", .{text});
    var renames: std.ArrayList(relabel.Rename) = .empty;
    for (try args.all(arena, "rename")) |text| try renames.append(arena, relabel.parseRename(text) orelse fail("--rename={s}: <from>:<to>, two engine names", .{text}));
    opts.renames = renames.items;
    var builds: std.ArrayList(relabel.Build) = .empty;
    for (try args.all(arena, "build")) |text| try builds.append(arena, relabel.parseBuild(text) orelse fail("--build={s}: <engine>:<text>", .{text}));
    opts.builds = builds.items;
    var records: std.ArrayList(journal.Record) = .empty;
    for (args.positional.items) |path| {
        const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |err| fail("{s}: {t}", .{ path, err });
        var failure: journal.Failure = .{};
        const own = journal.parseJournal(arena, bytes, &failure) catch |err| fail("{s}:{d}: {t}", .{ path, failure.line, err });
        refuseQuickBuild(path, own);
        try records.appendSlice(arena, own);
    }
    const out_records = relabel.apply(arena, records.items, opts) catch |err| switch (err) {
        error.RenameMerges => fail("relabel: a rename onto an engine the journal still has would make two engines' rows one", .{}),
        error.NoSuchEngine => fail("relabel: a --rename or --build names an engine the journal does not have (after --drop)", .{}),
        error.OutOfMemory => return err,
        else => fail("relabel: a record does not validate after the change: {t}", .{err}),
    };
    var out: Io.Writer.Allocating = .init(arena);
    for (out_records) |r| try journal.writeLine(&out.writer, r);
    const out_path = args.need("out");
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = out.written() });
    std.debug.print("perf_bench: relabel: {d} of {d} records written to {s}\n", .{ out_records.len, records.items.len, out_path });
}

/// `perf_bench shadow` (shadow.zig): one pair's two outs, a Mac window's and
/// a Linux instruction job's.
fn runShadow(arena: Allocator, io: Io, args: *const Args) !void {
    const bar = if (args.get("bar")) |b| std.fmt.parseFloat(f64, b) catch fail("--bar={s} is not a number", .{b}) else cost.default_bar;
    var passes: [2]cost.Pass = undefined;
    var seconds: [2]?cost.Pass = .{ null, null };
    for ([_][]const u8{ "mac", "linux" }, 0..) |key, i| {
        const out = args.need(key);
        passes[i] = try costPass(arena, io, try std.fs.path.join(arena, &.{ out, "default" }));
        const second = try std.fs.path.join(arena, &.{ out, "second" });
        if (Io.Dir.cwd().access(io, second, .{})) |_| {
            seconds[i] = try costPass(arena, io, second);
        } else |_| {}
    }
    const r = try shadow.compare(arena, .{ .default = &passes[0], .second = if (seconds[0]) |*p| p else null }, .{ .default = &passes[1], .second = if (seconds[1]) |*p| p else null }, bar);
    var out: Io.Writer.Allocating = .init(arena);
    try shadow.write(&out.writer, r, passes[0].tip_version, passes[0].base_version);
    try Io.File.stdout().writeStreamingAll(io, out.written());
    std.process.exit(if (r.agrees()) 0 else 1);
}

/// Writes one page's files into `out_dir`, only those that changed.
fn writePageFiles(io: Io, arena: Allocator, out_dir: []const u8, out: report.Output) !usize {
    try Io.Dir.cwd().createDirPath(io, out_dir);
    var dir = try Io.Dir.cwd().openDir(io, out_dir, .{});
    defer dir.close(io);
    var written: usize = 0;
    for ([_]struct { []const u8, []const u8 }{ .{ "index.html", out.index_html }, .{ "card.png", out.card_png } }) |f| {
        if (dir.readFileAlloc(io, f[0], arena, .limited(f[1].len + 1))) |old| {
            if (std.mem.eql(u8, old, f[1])) continue;
        } else |_| {}
        try dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
        written += 1;
    }
    return written;
}

/// `perf_bench report --archive=...`: the Linux series' page and the
/// archive's (linux_report.zig).
/// What the rounds below `dir_path` say of themselves (`Remark.file` in a
/// round's directory), by their numbers.
fn readRemarks(arena: Allocator, io: Io, dir_path: []const u8) ![]const linux_report.Remark {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ dir_path, err });
    defer dir.close(io);
    var remarks: std.ArrayList(linux_report.Remark) = .empty;
    var entries = dir.iterate();
    while (try entries.next(io)) |e| {
        const round = std.fmt.parseInt(u32, e.name, 10) catch continue;
        const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ e.name, linux_report.Remark.file });
        const bytes = dir.readFileAlloc(io, path, arena, .limited(1 << 16)) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => continue,
            else => fail("{s}/{s}: {t}", .{ dir_path, path, err }),
        };
        const remark = linux_report.Remark.parse(arena, round, bytes) catch |err| switch (err) {
            error.OutOfMemory => |x| return x,
            error.NoDay => fail("{s}/{s}: its first line is not a day like 2026-12-25", .{ dir_path, path }),
            error.NoText => fail("{s}/{s}: it says nothing below the day", .{ dir_path, path }),
        };
        try remarks.append(arena, remark);
    }
    std.mem.sort(linux_report.Remark, remarks.items, {}, struct {
        fn lt(_: void, a: linux_report.Remark, b: linux_report.Remark) bool {
            return a.round < b.round;
        }
    }.lt);
    return remarks.items;
}

test "what the rounds say of themselves is read from their directories, with a journal there or without one (GitHub #1503)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][2][]const u8{
        .{ "9/remark.txt", "2026-12-06\nIt was cold.\n" },
        .{ "28/remark.txt", "2026-12-25\nOther tests ran.\n" },
        .{ "28/journal.jsonl", "" },
        .{ "27/note.txt", "Main 88c769fb5.\n" },
        // No round.
        .{ "old/remark.txt", "2026-12-25\nOf nothing.\n" },
    }) |f| {
        try tmp.dir.createDirPath(io, std.fs.path.dirname(f[0]).?);
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    }
    const remarks = try readRemarks(a, io, try tmp.dir.realPathFileAlloc(io, ".", a));
    try std.testing.expectEqual(@as(usize, 2), remarks.len);
    for (remarks, [_]u32{ 9, 28 }, [_][]const u8{ "It was cold.", "Other tests ran." }) |r, round, text| {
        try std.testing.expectEqual(round, r.round);
        try std.testing.expectEqualStrings(text, r.text);
    }
}

/// What the newest week below `dir_path` that has a journal says of itself: the
/// file `remark.txt` beside the journal.
fn readWeekWords(arena: Allocator, io: Io, dir_path: []const u8) !?[]const u8 {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ dir_path, err });
    defer dir.close(io);
    var newest: []const u8 = "";
    var entries = dir.iterate();
    while (try entries.next(io)) |e| {
        // "week-2026-12-26": the later day is the later text.
        if (!std.mem.startsWith(u8, e.name, "week-") or std.mem.order(u8, e.name, newest) != .gt) continue;
        dir.access(io, try std.fmt.allocPrint(arena, "{s}/journal.jsonl", .{e.name}), .{}) catch continue;
        newest = try arena.dupe(u8, e.name);
    }
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ newest, linux_report.Remark.file });
    const bytes = dir.readFileAlloc(io, path, arena, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return null,
        else => fail("{s}/{s}: {t}", .{ dir_path, path, err }),
    };
    const text = std.mem.trim(u8, bytes, " \t\r\n");
    return if (text.len == 0) null else text;
}

test "the words of the newest week on a Mac are read from beside its journal, and none of an older one (GitHub #1799)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", a);
    try std.testing.expectEqual(null, try readWeekWords(a, io, dir));
    for ([_][2][]const u8{ .{ "week-2026-12-13/journal.jsonl", "" }, .{ "week-2026-12-13/remark.txt", "Of the older one.\n" }, .{ "week-2026-12-20/remark.txt", "Of one without a journal.\n" } }) |f| {
        try tmp.dir.createDirPath(io, std.fs.path.dirname(f[0]).?);
        try tmp.dir.writeFile(io, .{ .sub_path = f[0], .data = f[1] });
    }
    try std.testing.expectEqualStrings("Of the older one.", (try readWeekWords(a, io, dir)).?);
    try tmp.dir.createDirPath(io, "week-2026-12-26");
    try tmp.dir.writeFile(io, .{ .sub_path = "week-2026-12-26/journal.jsonl", .data = "" });
    try std.testing.expectEqual(null, try readWeekWords(a, io, dir));
    try tmp.dir.writeFile(io, .{ .sub_path = "week-2026-12-26/remark.txt", .data = "Of the newest.\n" });
    try std.testing.expectEqualStrings("Of the newest.", (try readWeekWords(a, io, dir)).?);
}

/// How much of its counted profile the build of `binary` could use, by the
/// report that the build puts beside it, in percent; null where there is none.
fn countedBeside(arena: Allocator, io: Io, binary: []const u8) !?f64 {
    const path = try std.fmt.allocPrint(arena, "{s}.counted", .{binary});
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => fail("{s}: {t}", .{ path, err }),
    };
    return @import("counted_bar").percentOf(text);
}

test "how much of its counted profile a build could use is read from the report beside its binary, and from nothing else (GitHub #1703)" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]struct { []const u8, ?[]const u8, ?f64 }{
        .{ "aged", "80.5 percent of the counts are of functions that this program has as they were counted: 18119 of 19934 functions, counted on x86_64-linux at 88c769fb5\nthe most of the others, in percent of all counts:\n  1.91  style.engine.readStyle\n", 80.5 },
        .{ "whole", "100.0 percent of the counts are of functions that this program has as they were counted: 20403 of 20404 functions, counted on x86_64-linux at 5789253c5\n", 100 },
        .{ "plain", "no counted profile: -Dcounted-profile=none\n", null },
        // A console frozen before its build's report was kept beside it.
        .{ "before", null, null },
    }) |c| {
        try tmp.dir.createDirPath(io, c[0]);
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/crane", .{c[0]}), .data = "" });
        if (c[1]) |report_text| try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(a, "{s}/crane.counted", .{c[0]}), .data = report_text });
        const binary = try std.fmt.allocPrint(a, "{s}/{s}/crane", .{ try tmp.dir.realPathFileAlloc(io, ".", a), c[0] });
        try std.testing.expectEqual(c[2], try countedBeside(a, io, binary));
    }
}

/// Speedometer's files below `dir` (speedometer.zig). One that does not read is
/// named and left out: the page is not held back by a benchmark beside it.
fn readSpeedometer(arena: Allocator, io: Io, dir_path: []const u8) ![]const speedometer.Line {
    return readLines(speedometer.Line, arena, io, dir_path, speedometer.parse);
}

/// Those of JetStream or of MotionMark (suites.zig) below `dir`, which has linux/ and macos/ too.
fn readSuite(arena: Allocator, io: Io, args: *const Args, comptime kind: suites.Suite) !linux_report.Suite {
    const parse = struct {
        fn parse(a: Allocator, bytes: []const u8, failure: *journal.Failure) ![]const suites.Line {
            return suites.parse(a, kind, bytes, failure);
        }
    }.parse;
    const dir = args.get(@tagName(kind)) orelse return .{};
    return .{
        .linux = try readLines(suites.Line, arena, io, try std.fmt.allocPrint(arena, "{s}/linux", .{dir}), parse),
        .macos = try readLines(suites.Line, arena, io, try std.fmt.allocPrint(arena, "{s}/macos", .{dir}), parse),
    };
}

fn readLines(comptime Line: type, arena: Allocator, io: Io, dir_path: []const u8, parse: anytype) ![]const Line {
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var all: std.ArrayList(Line) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".jsonl")) continue;
        const bytes = try dir.readFileAlloc(io, e.name, arena, .limited(1 << 26));
        var failure: journal.Failure = .{};
        const lines = parse(arena, bytes, &failure) catch |err| {
            std.debug.print("perf_bench: left out: {s}/{s}:{d}: {t}\n", .{ dir_path, e.name, failure.line, err });
            continue;
        };
        try all.appendSlice(arena, lines);
    }
    return all.items;
}

fn writeLinuxReport(arena: Allocator, io: Io, args: *const Args) !void {
    const linux = try report.build(arena, try readJournals(arena, io, args.need("journals")));
    const archive = try report.build(arena, try readJournals(arena, io, args.need("archive")));
    var safari_model: report.Model = undefined;
    const safari: ?*const report.Model = if (args.get("safari")) |dir| blk: {
        safari_model = try report.buildWith(arena, try readJournals(arena, io, dir), .{ .leave_out_slow = true });
        break :blk &safari_model;
    } else null;
    for (linux.cells) |c| if (!std.mem.startsWith(u8, c.host.os, "Ubuntu") and std.mem.indexOf(u8, c.host.os, "Linux") == null)
        fail("--journals holds a row measured on {s}: the Linux series is Linux's rows alone", .{c.host.os});
    if (try linux_report.selfCheck(arena, &linux, linux.latest_round)) |sc| {
        std.debug.print("perf_bench: round {d}L: crane_control {s} ({s}) over crane: instructions {d:.4}, time {d:.4}, steady {d:.4}, peak {d:.4} over {d} workloads; furthest {s} {d:.4}\n", .{ linux.latest_round, sc.control_version, if (sc.same_binary) "a byte copy" else "another console", sc.versus.instr_ratio orelse 0, sc.versus.time_ratio orelse 0, sc.versus.memory_ratio orelse 0, sc.versus.peak_ratio orelse 0, sc.versus.instr_n, sc.worst_workload, sc.worst_instr orelse 0 });
    }
    const site_url = args.get("site-url") orelse report.default_site_url;
    const remarks = try readRemarks(arena, io, args.need("journals"));
    const speed: linux_report.Speedometer = if (args.get("speedometer")) |dir| .{
        .linux = try readSpeedometer(arena, io, try std.fmt.allocPrint(arena, "{s}/linux", .{dir})),
        .macos = try readSpeedometer(arena, io, try std.fmt.allocPrint(arena, "{s}/macos", .{dir})),
    } else .{};
    const page = try linux_report.render(arena, .{ .speedometer = speed, .jetstream = try readSuite(arena, io, args, .jetstream), .motionmark = try readSuite(arena, io, args, .motionmark), .linux = &linux, .remarks = remarks, .safari = safari, .week_words = if (args.get("safari")) |dir| try readWeekWords(arena, io, dir) else null }, .{ .site_url = site_url });
    const archive_page = try linux_report.renderArchive(arena, &archive, .{ .site_url = site_url });
    const out_dir = args.need("out");
    const written = try writePageFiles(io, arena, out_dir, page);
    const archive_dir = try std.fmt.allocPrint(arena, "{s}/macos", .{out_dir});
    const written_archive = try writePageFiles(io, arena, archive_dir, archive_page);
    std.debug.print("perf_bench: /performance/ for round {d}L in {s}: {d} files written; the archive (rounds to {d}) in {s}: {d}\n", .{ linux.latest_round, out_dir, written, archive.latest_round, archive_dir, written_archive });
}

test {
    _ = journal;
    _ = stats;
    _ = suite;
    _ = proc;
    _ = server;
    _ = engines;
    _ = safari_view;
    _ = cdp;
    _ = mcp;
    _ = webdriver;
    _ = collector;
    _ = runner;
    _ = gcbench;
    _ = report;
    _ = card;
    _ = chart;
    _ = cost;
    _ = count;
    _ = fences;
    _ = tripwire;
    _ = daily_check;
    _ = window;
    _ = load;
    _ = daily;
    _ = linux_report;
    _ = words;
    _ = standing;
    _ = speedometer;
    _ = suites;
    _ = relabel;
    _ = shadow;
    _ = toolchain;
}

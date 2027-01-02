//! `crane_release`: Crane's nightly - and, when the user tags one, release -
//! builds, from linux-1 (the user, 2026-11-27: "after these 8 are built we
//! should change this to use server1 to build. I also want to have a
//! nightly task to build `main` on github and release a nightly tarball").
//! It replaces the host-only crane-release.sh (bash and inline Python) that
//! lived in ~/crane-release-assets/bin on linux-1 (tools/AGENTS.md, "Tools
//! are Zig").
//!
//!     crane_release nightly [--dry-run [--commit=<full sha>] [--tool=<full sha>]] [--targets=<t>,...]
//!     crane_release changes <tag> [--repo=<git dir>]
//!     crane_release steps <vX.Y.Z> --commit=<full sha>
//!     crane_release step <name> <vX.Y.Z> --commit=<full sha> [--go[=<full sha>]]
//!     crane_release nightly-hold
//!     crane_release nightly-end
//!     crane_release build-target <target>,... --tag=<tag> --sha=<short> --out=<dir> [--repo=<dir>] [--hold [--dry-run]]
//!     crane_release publish <nightly tag>
//!     crane_release prune [--dry-run]
//!     crane_release symbols-upload <nightly tag>
//!     crane_release panic-sites [--dry-run] <nightly tag> <target> <module offset>
//!     crane_release install-units [--dry-run]
//!     crane_release package-check --source=<crane source tarball> --engine=<engine archive dir> [--repo=<dir>]
//!     crane_release install-runner [--dry-run]
//!     crane_release slot-exec --name=<holder> -- <command...>
//!     crane_release ci-hook started|completed
//!     crane_release scan <asset.tar.gz>... [--home=<dir>] [--user=<name>]
//!     crane_release mac-check
//!     crane_release engine-age
//!
//! Every build this tool runs on a pool host - a target's program, its
//! library, the package check - holds a pool build slot of its own on that
//! host first, the way a crane-remote.sh job does, so it waits out a timed
//! window (an overnight sweep, a cost pair) and a window's drain waits for
//! it (main's ruling, 2026-11-28; tools/release/pool_slot.zig). A build
//! already inside a slot (a crane-remote job, the CI job, `slot-exec`) or a
//! window takes none.
//! `slot-exec` holds one around another command: the systemd unit and the
//! macOS host's script build this tool itself under the previous build of
//! it. `ci-hook` is the CI runner's job hook: every job on the runner holds
//! a slot, whatever its workflow defines (a re-run of an old definition
//! included).
//!
//! `nightly` (linux-1, from the systemd timer in tools/release/systemd/):
//! fetches main into the release root's checkout (/opt/crane/src:
//! targets.Root - a root that names no machine, so the binaries' debug
//! information does not either), builds each target where it is
//! built (tools/release/targets.zig: the Linux ones here, the macOS ones on
//! the macOS host over ssh, with this tool built there from the same
//! commit; a dry run takes whichever macOS host of CRANE_MAC_HOSTS is free,
//! tools/release/nightly_hold.zig `chooseMac`), checks and runs each binary there (`build-target`), gathers the
//! assets and their SHA256SUMS in ~/crane-release-assets/builds/<tag>/,
//! publishes the GitHub pre-release with notes that say how each asset was
//! checked and never which machine built it (tools/release/notes.zig), and prunes (tools/release/retention.zig:
//! tonight's and the two nights before; a per-target Zig cache over its cap
//! is deleted whole; the macOS host's dist/ is emptied after each copy).
//!
//! The nightly holds its place (lane infra1, queue 238, [ruling infra1-1];
//! tools/release/nightly_hold.zig). A held window queue starts no lane
//! window: a drain in progress goes back to the head of its queue, and
//! builds run as usual. The unit's first step, `nightly-hold`, holds this
//! host's queue, and `nightly` holds the macOS host's when its part begins
//! there. What runs beside what is tools/release/phases.zig's: both hosts at
//! the same time, and on each all of its builds that its memory has room for
//! (tools/release/host_memory.zig). Each queue goes back when the last build
//! on that host is over, and on every return: the checks, the smokes, the
//! archives, the symbols and the upload come after it. A slot wait past an
//! hour raises an ALERT on its host's window queue, naming why it waits. The
//! unit's ExecStopPost, `nightly-end`, runs after every end systemd sees: it
//! releases the holds and writes one line to linux-1's window-queue events,
//! which the relay copies into held-files.md - a note when the nightly
//! published, an ALERT for every other end (12-05's timeout was silent).
//!
//! `build-target`: one target of this host or several, in the checkout
//! `--repo` (default: the current directory; the nightly's is the root's
//! src/), with the root's warm per-target Zig cache <root>/cache/<target>,
//! its global cache and its links to the toolchain's lib directory and to
//! the V8 archives (~/crane-release-assets/v8/<version>/<target>-static,
//! reached as <root>/v8/...): `zig build crane-release` and
//! `crane-lib-release`, at the same time, into the target's own
//! zig-out/<target>, then the linkage check and floors
//! (tools/release/linkage.zig), the smoke (tools/release/smoke.zig) where
//! the binary can run, then the asset and its record in `--out`, and the
//! scan of every file of the asset for this machine's paths. `--hold`: it
//! holds this host's window queue until the last build is over (as a dry run
//! holds it, with `--dry-run`). What a build writes is in `--out`, in
//! crane-<tag>-<target>-<part>.build.log, while it runs, and a failed one's
//! in this tool's log, whole. The root is CRANE_RELEASE_ROOT, default
//! /opt/crane.
//! The binary is built with the DSN its opt-in crash reports go to
//! (-Dcrash-report-dsn, GitHub #129), which is never in the tree: from
//! CRANE_SENTRY_DSN, else the owner-only file ~/crane-release-assets/
//! sentry-dsn on the host that builds (each release build host keeps
//! one); with neither, the build never sends, and the log says so.
//!
//! `publish <nightly tag>`: a nightly whose files are finished in builds/<tag>/
//! and could not be published: each file read against its sums, then the same
//! as at the end of the nightly. Its tags have to be there, or be such that
//! GitHub gives them to this host's token (tools/release/night_tags.zig,
//! GitHub #2207); what it says otherwise names the command that makes them.
//!
//! `--tool=<full sha>`, in a dry run: the macOS targets are made by the tool
//! of that commit, not by the tool of the commit that is built. So a changed
//! tool makes a published nightly once more (`--commit` names its commit, on
//! its own day), and what it makes is compared with what is published.
//!
//! `package-check`: crane-lib as a downstream project gets it - fetched by
//! URL and hash, not by path. The source tarball (what `git archive` of the
//! commit gives, which is what `zig fetch git+https://...#<ref>` unpacks:
//! no submodules) is fetched with `zig fetch file://...`, which keeps only
//! build.zig.zon's `.paths`; a copy of examples/zig-consumer names it by
//! that URL and hash and runs `zig build test`, which builds and runs the
//! Zig-module consumer and the C-ABI consumer (both print "ran 42"). The
//! example in the tree names crane by `.path = "../.."`, which sees the
//! whole checkout, so it never showed what a fetched package lacks.
//!
//! `install-runner` (linux-1, once): the self-hosted GitHub Actions runner
//! CI runs on (.github/workflows/test.yml; the user's CI decision,
//! 2026-11-27): GitHub's runner release for linux-x64, its SHA-256 checked
//! against the one its release notes publish, registered for this
//! repository with the labels `self-hosted, Linux, X64, crane-linux-2` (a
//! registration token from the gh authenticated here), and run by the user
//! unit tools/release/systemd/crane-ci-runner.service.
//!
//! `scan`: every file of each release asset read for the build machine's
//! paths (tools/release/scan.zig) - by default this host's home and user
//! name. `build-target` runs it on the asset it wrote and fails the target
//! on any finding, so a nightly that names its builder is never published
//! (the user, 2026-12-02: "strip them").
//!
//! `release <vX.Y.Z> --commit=<full sha>` ([ruling rel01-2] R4, 2026-12-15:
//! the release publishes the way the nightlies do): the nightly's run for
//! the tag main pushed - the same targets, checks, symbols upload and
//! notes - on the release channel: the program is `crane`, its version the
//! tag's, which must be build.zig.zon's; each macOS program is signed with
//! the Developer ID and notarized on the macOS release host, which holds
//! the signing keychain (CRANE_MAC_HOST; tools/release/signing.zig), and a
//! macOS asset that is not is refused; the GitHub releases are
//! `vX.Y.Z` ("Crane X.Y.Z", marked the latest) and `libcrane-vX.Y.Z`, never
//! pre-releases and never pruned. Before anything builds, it checks the
//! signing host (`checkSigningHost`, GitHub #494): what any macOS release
//! host needs (Rosetta 2 among it), the release keychain and its password
//! file, one valid Developer ID Application identity, the notarytool
//! profile answering, and no nightly or dry run building there; it refuses
//! with each thing missing. `mac-check` runs that check alone.
//!
//! `engine-age` says whether the V8 that the releases link still gets repairs
//! and how many it lacks (tools/release/engine_age.zig; docs/releasing.md,
//! "Which V8, and how old"): 0 when it is as it should be, 1 when it is late, 3
//! when nobody answered. The nightly asks too, and one that is late is an ALERT.
//!
//! `steps` and `step`: the whole of a release, step by step (steps.zig, GitHub
//! #1506), of which the run above is one. `steps` says where each stands, and
//! reads only. `step` does one, or says what it would write: it writes with
//! `--go`, and makes a version public with the commit repeated, `--go=<sha>`.
//! docs/releasing.md is the whole process.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linkage = @import("release_linkage");
const notes_text = @import("release_notes");
const changes = @import("release_changes");
const phases = @import("release_phases");
const release_steps = @import("release_steps");
const release_checks = @import("release_checks");
const output = phases.output;
const package = @import("release_package");
const pool_slot = @import("release_pool_slot");
const workflows = @import("release_workflows");
const remote_shell = @import("release_remote");
const retention = @import("release_retention");
const sentry = @import("release_sentry");
const scan = @import("release_scan");
const panic_sites = @import("release_panic_sites");
const smoke = @import("release_smoke");
const targets = @import("release_targets");
const window_common = @import("window_common");
const nightly_hold = @import("release_nightly_hold");
const night_tags = @import("release_night_tags");
const suffix_age = @import("release_suffix_age");
const engine_age = @import("release_engine_age");
const signing = @import("release_signing");
const Channel = @import("crane_channel").Channel;

const repo_slug = notes_text.repo_slug;
const repo_url = "https://github.com/" ++ repo_slug ++ ".git";
const engine_version = "16.0.141.32-1";

const Paths = struct {
    home: []const u8,
    assets: []const u8,
    /// The neutral root the release is built under (targets.Root): its
    /// checkout is `repo`, its V8 link `engine_root`'s parent, its caches
    /// `caches`.
    root: targets.Root,
    root_dir: []const u8,
    repo: []const u8,
    engine_root: []const u8,
    caches: []const u8,
    builds: []const u8,
    logs: []const u8,
    dist: []const u8,
    tool_prefix: []const u8,

    fn init(a: Allocator, home: []const u8, root_dir: []const u8) !Paths {
        const assets = try std.fs.path.join(a, &.{ home, "crane-release-assets" });
        const root: targets.Root = try .init(a, root_dir, engine_version);
        return .{
            .home = home,
            .assets = assets,
            .root = root,
            .root_dir = root_dir,
            .repo = root.src,
            .engine_root = root.engine_root,
            .caches = root.caches,
            .builds = try std.fs.path.join(a, &.{ assets, "builds" }),
            .logs = try std.fs.path.join(a, &.{ assets, "logs" }),
            .dist = try std.fs.path.join(a, &.{ assets, "dist" }),
            .tool_prefix = try std.fs.path.join(a, &.{ assets, "tool" }),
        };
    }
};

/// What a run prints, to stdout (the journal under systemd) and to its log
/// file: each line with the US Eastern time and, since several builds write at
/// the same time, with whose it is.
const Log = struct {
    io: Io,
    gpa: Allocator,
    /// One line, or one piece, at a time.
    mutex: *Io.Mutex,
    file: ?Io.File = null,
    /// Whose lines these are ("linux-arm64", "linux-arm64 library"); nothing
    /// for the run's own.
    from: []const u8 = "",

    /// A text of several lines is one piece, its first line the head.
    pub fn line(log: *const Log, comptime fmt: []const u8, args: anytype) void {
        const text = std.fmt.allocPrint(log.gpa, fmt, args) catch return;
        defer log.gpa.free(text);
        const end = std.mem.indexOfScalar(u8, text, '\n') orelse return log.say(text, null);
        log.say(text[0..end], text[end + 1 ..]);
    }

    /// `head`, and under it the lines of `under`: nobody else's line comes
    /// between them.
    fn say(log: *const Log, head: []const u8, under: ?[]const u8) void {
        var stamp_buffer: [40]u8 = undefined;
        const stamp = window_common.easternTime(&stamp_buffer, nowSeconds(log.io), false);
        // A text that begins with whose it is does not say it twice.
        const named = log.from.len == 0 or std.mem.startsWith(u8, head, log.from);
        const first = std.fmt.allocPrint(log.gpa, "[{s}] {s}{s}{s}", .{ stamp, if (named) "" else log.from, if (named) "" else ": ", head }) catch return;
        defer log.gpa.free(first);
        const each = if (log.from.len == 0) log.gpa.dupe(u8, "") catch return else std.fmt.allocPrint(log.gpa, "{s}:", .{log.from}) catch return;
        defer log.gpa.free(each);
        const text = if (under) |u| output.piece(log.gpa, first, each, u) catch return else std.fmt.allocPrint(log.gpa, "{s}\n", .{first}) catch return;
        defer log.gpa.free(text);
        log.raw(text);
    }

    /// Whole lines as they are: the tool on the other host has said whose.
    fn raw(log: *const Log, text: []const u8) void {
        log.mutex.lockUncancelable(log.io);
        defer log.mutex.unlock(log.io);
        Io.File.stdout().writeStreamingAll(log.io, text) catch {};
        if (log.file) |f| f.writeStreamingAll(log.io, text) catch {};
    }

    /// What a command wrote, when it wrote anything.
    fn wrote(log: *const Log, text: []const u8) void {
        const lines = std.mem.trim(u8, text, "\r\n");
        if (lines.len > 0) log.line("{s}", .{lines});
    }
};

fn nowSeconds(io: Io) i64 {
    return @intCast(@divFloor(Io.Clock.real.now(io).nanoseconds, std.time.ns_per_s));
}

const Context = struct {
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    env: *const std.process.Environ.Map,
    paths: Paths,
    log: *Log,
    /// Zig's own program. `zigIn` alone starts it.
    zig_program: []const u8,
    gh: []const u8,
    mac_host: []const u8,
    dry_run: bool = false,

    /// A pool build slot on this host for the build `name`, or the one this
    /// run already holds (tools/release/pool_slot.zig). A wait past an hour
    /// raises an ALERT on this host's window queue (`SlotLog`).
    fn slot(c: *Context, name: []const u8) !pool_slot.Held {
        var log: SlotLog = .{ .c = c };
        return pool_slot.claim(c.arena, c.io, .{ .home = c.paths.home }, c.env, name, &log);
    }

    /// `bash ~/crane-wq.sh <args...>` at `where`: this host's window queue,
    /// or another host's over ssh (tools/release/nightly_hold.zig). Its
    /// answer goes to the log; error.CommandFailed unless it exits 0.
    fn keeper(c: *Context, where: nightly_hold.Where, args: []const []const u8) !void {
        const argv = try nightly_hold.keeperArgv(c.arena, c.paths.home, where, args, remote_shell.shellQuote);
        const at: []const u8 = switch (where) {
            .here => "this host",
            .host => |h| h,
        };
        const result = std.process.run(c.arena, c.io, .{ .argv = argv }) catch |err| {
            c.log.line("window queue on {s}: {s}: {t}", .{ at, args[0], err });
            return err;
        };
        const out = std.mem.trim(u8, result.stdout, " \t\r\n");
        switch (result.term) {
            .exited => |code| if (code == 0) {
                c.log.line("window queue on {s}: {s}", .{ at, out });
                return;
            },
            else => {},
        }
        c.log.line("window queue on {s}: {s} failed ({any}): {s}{s}", .{ at, args[0], result.term, out, std.mem.trim(u8, result.stderr, " \t\r\n") });
        return error.CommandFailed;
    }

    /// An ALERT on this host's window queue, which the relay copies into
    /// held-files.md; the log keeps it too when the queue cannot.
    fn alert(c: *Context, text: []const u8) void {
        c.keeper(.here, &nightly_hold.alertArgs(text)) catch c.log.line("ALERT (not delivered to the window queue): {s}", .{text});
    }

    fn releaseSlot(c: *Context, held: pool_slot.Held) void {
        pool_slot.release(c.arena, c.io, .{ .home = c.paths.home }, held, c.log);
    }

    /// Run `argv` in `cwd`; what it wrote goes to the log when it has ended.
    /// error.CommandFailed unless it exits 0.
    fn exec(c: *Context, cwd: ?[]const u8, argv: []const []const u8) !void {
        c.log.line("$ {s}", .{try std.mem.join(c.arena, " ", argv)});
        const result = try std.process.run(c.arena, c.io, .{
            .argv = argv,
            .cwd = if (cwd) |d| .{ .path = d } else .inherit,
        });
        c.log.wrote(result.stdout);
        c.log.wrote(result.stderr);
        if (result.term.success()) return;
        c.log.line("  {f}", .{result.term});
        return error.CommandFailed;
    }

    /// Run a build: `argv` in `cwd`, all that it writes into the file `path`
    /// while it runs, its process in `pid`. The log has how long it took and
    /// what its processes held together, which is answered in MB, and all that a
    /// failed one wrote, in one piece. error.CommandFailed unless it exits 0.
    fn make(c: *Context, cwd: []const u8, argv: []const []const u8, path: []const u8, pid: ?*std.atomic.Value(i64)) !u64 {
        c.log.line("$ {s} > {s}", .{ try std.mem.join(c.arena, " ", argv), path });
        const began = nowSeconds(c.io);
        const ended = try output.into(c.arena, c.io, .{ .argv = argv, .cwd = cwd, .path = path, .pid = pid });
        const minutes = @divFloor(nowSeconds(c.io) - began + 30, 60);
        if (ended.term.success()) {
            c.log.line("made in {d} min; its processes held {d} MB together, the largest {d} MB", .{ minutes, ended.together_mb, ended.largest_mb orelse 0 });
            return ended.together_mb;
        }
        c.log.say(try std.fmt.allocPrint(c.arena, "FAILED after {d} min: {f}. It wrote", .{ minutes, ended.term }), ended.text);
        return error.CommandFailed;
    }

    /// Zig with `args`, after the words of `env`, in `tree`, which it builds
    /// (targets.zigIn).
    fn zigIn(c: *Context, tree: []const u8, env: []const []const u8, args: []const []const u8) !targets.Command {
        return targets.zigIn(c.arena, tree, env, c.zig_program, args);
    }

    /// Run `argv` and answer its stdout, trimmed; error.CommandFailed
    /// unless it exits 0.
    fn capture(c: *Context, cwd: ?[]const u8, argv: []const []const u8) ![]const u8 {
        const result = try std.process.run(c.arena, c.io, .{
            .argv = argv,
            .cwd = if (cwd) |d| .{ .path = d } else .inherit,
        });
        switch (result.term) {
            .exited => |code| if (code == 0) return std.mem.trim(u8, result.stdout, " \t\r\n"),
            else => {},
        }
        c.log.line("$ {s}: failed: {s}", .{ try std.mem.join(c.arena, " ", argv), std.mem.trim(u8, result.stderr, " \t\r\n") });
        return error.CommandFailed;
    }
};

/// The context of one of the things that a run does at the same time: an arena
/// of its own, and its name in the log.
const Own = struct {
    arena: std.heap.ArenaAllocator,
    log: Log,
    c: Context,

    fn init(own: *Own, c: *const Context, from: []const u8) *Context {
        own.arena = .init(c.gpa);
        own.log = c.log.*;
        own.log.from = from;
        own.c = c.*;
        own.c.arena = own.arena.allocator();
        own.c.log = &own.log;
        return &own.c;
    }

    fn deinit(own: *Own) void {
        own.arena.deinit();
    }
};

/// The log a release build's slot claim writes to: `Log`'s lines, and the
/// wait alert (pool_slot.claim) as an ALERT on this host's window queue.
const SlotLog = struct {
    c: *Context,

    pub fn line(s: *SlotLog, comptime fmt: []const u8, args: anytype) void {
        s.c.log.line(fmt, args);
    }

    pub fn waitAlert(s: *SlotLog, text: []const u8) void {
        s.c.log.line("pool slot: ALERT: {s}", .{text});
        s.c.alert(text);
    }
};

const usage =
    \\usage: crane_release nightly [--dry-run [--commit=<full sha>] [--tool=<full sha>]] [--targets=<target>,...]
    \\       crane_release release <vX.Y.Z> --commit=<full sha> [--dry-run] [--targets=<target>,...]
    \\       crane_release changes <tag> [--repo=<git dir>] [--commit=<full sha>]
    \\       crane_release steps <vX.Y.Z> --commit=<full sha>
    \\       crane_release step <name> <vX.Y.Z> --commit=<full sha> [--go[=<full sha>]]
    \\       crane_release nightly-hold
    \\       crane_release nightly-end
    \\       crane_release build-target <target>,... --tag=<tag> --sha=<short sha> --out=<dir> [--repo=<dir>] [--hold [--dry-run]]
    \\       crane_release publish <nightly tag>
    \\       crane_release prune [--dry-run]
    \\       crane_release symbols-upload <nightly tag>
    \\       crane_release panic-sites [--dry-run] <nightly tag> <target> <module offset>
    \\       crane_release install-units [--dry-run]
    \\       crane_release package-check --source=<crane source tarball> --engine=<engine archive dir> [--repo=<dir>]
    \\       crane_release library-check --targets=<target>,... [--repo=<dir>]
    \\       crane_release builds-check --targets=<target>,... [--repo=<dir>]
    \\       crane_release install-runner [--dry-run]
    \\       crane_release slot-exec --name=<holder> -- <command...>
    \\       crane_release ci-hook started|completed
    \\       crane_release scan <asset.tar.gz>... [--home=<dir>] [--user=<name>]
    \\       crane_release mac-check
    \\       crane_release engine-age
    \\targets: linux-x86_64, linux-arm64, macos-arm64, macos-x86_64
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var log_mutex: Io.Mutex = .init;
    var log: Log = .{ .io = io, .gpa = std.heap.c_allocator, .mutex = &log_mutex };
    if (args.len < 2) {
        try Io.File.stderr().writeStreamingAll(io, usage);
        return 2;
    }
    const home = init.environ_map.get("HOME") orelse {
        log.line("crane_release: HOME is not set", .{});
        return 2;
    };
    var c: Context = .{
        .gpa = std.heap.c_allocator,
        .arena = arena,
        .io = io,
        .env = init.environ_map,
        .paths = paths: {
            var paths: Paths = try .init(arena, home, init.environ_map.get("CRANE_RELEASE_ROOT") orelse targets.default_root);
            // A run outside the nightly (a lane's checkout, CI) keeps its own
            // Zig caches: a cache's manifests record some inputs by absolute
            // path, so two checkouts must not share one.
            if (init.environ_map.get("CRANE_RELEASE_CACHES")) |dir| paths.caches = dir;
            break :paths paths;
        },
        .log = &log,
        .zig_program = init.environ_map.get("CRANE_RELEASE_ZIG") orelse "zig",
        .gh = init.environ_map.get("CRANE_RELEASE_GH") orelse try std.fs.path.join(arena, &.{ home, ".local", "bin", "gh" }),
        .mac_host = init.environ_map.get("CRANE_MAC_HOST") orelse targets.default_mac_host,
    };
    const command = args[1];
    if (std.mem.eql(u8, command, "slot-exec")) return slotExec(&c, args[2..]);
    if (std.mem.eql(u8, command, "ci-hook")) return ciHook(&c, if (args.len > 2) args[2] else "");
    if (std.mem.eql(u8, command, "scan")) return scanCommand(&c, args[2..]);
    // Its own arguments: three positional ones, which the shared loop below
    // refuses ([ruling infra2-9]).
    if (std.mem.eql(u8, command, "panic-sites")) {
        const parsed = panic_sites.parseArgs(args[2..]) catch |err| {
            log.line("crane_release panic-sites: {s}", .{if (err == error.Offset) "the module offset is hex (0x optional)" else "usage: crane_release panic-sites [--dry-run] <nightly tag> <target> <module offset>"});
            return 2;
        };
        return panicSites(&c, parsed.tag, parsed.target, parsed.offset, parsed.dry_run) catch |err| {
            log.line("panic-sites: FAILED: {t}", .{err});
            return 1;
        };
    }
    if (std.mem.eql(u8, command, "changes")) return changesCommand(&c, args[2..]) catch |err| {
        log.line("changes: FAILED: {t}", .{err});
        return 1;
    };
    if (std.mem.eql(u8, command, "steps") or std.mem.eql(u8, command, "step")) return stepsCommand(&c, command.len == "steps".len, args[2..]) catch |err| {
        log.line("{s}: FAILED: {t}", .{ command, err });
        return 1;
    };
    if (std.mem.eql(u8, command, "mac-check")) {
        checkSigningHost(&c) catch return 1;
        return 0;
    }
    if (std.mem.eql(u8, command, "nightly-hold")) return nightlyHold(&c);
    if (std.mem.eql(u8, command, "nightly-end")) return nightlyEnd(&c);
    var target_list: ?[]const u8 = null;
    var tag: ?[]const u8 = null;
    var sha: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var repo: ?[]const u8 = null;
    var positional: ?[]const u8 = null;
    var source: ?[]const u8 = null;
    var engine: ?[]const u8 = null;
    var commit: ?[]const u8 = null;
    var tool: ?[]const u8 = null;
    var hold = false;
    for (args[2..]) |arg| {
        if (std.mem.eql(u8, arg, "--dry-run")) {
            c.dry_run = true;
        } else if (std.mem.eql(u8, arg, "--hold")) {
            hold = true;
        } else if (std.mem.startsWith(u8, arg, "--targets=")) {
            target_list = arg["--targets=".len..];
        } else if (std.mem.startsWith(u8, arg, "--tag=")) {
            tag = arg["--tag=".len..];
        } else if (std.mem.startsWith(u8, arg, "--sha=")) {
            sha = arg["--sha=".len..];
        } else if (std.mem.startsWith(u8, arg, "--out=")) {
            out = arg["--out=".len..];
        } else if (std.mem.startsWith(u8, arg, "--repo=")) {
            repo = arg["--repo=".len..];
        } else if (std.mem.startsWith(u8, arg, "--source=")) {
            source = arg["--source=".len..];
        } else if (std.mem.startsWith(u8, arg, "--engine=")) {
            engine = arg["--engine=".len..];
        } else if (std.mem.startsWith(u8, arg, "--commit=")) {
            commit = arg["--commit=".len..];
        } else if (std.mem.startsWith(u8, arg, "--tool=")) {
            tool = arg["--tool=".len..];
        } else if (positional == null and !std.mem.startsWith(u8, arg, "-")) {
            positional = arg;
        } else {
            log.line("crane_release: {s}: unknown argument", .{arg});
            try Io.File.stderr().writeStreamingAll(io, usage);
            return 2;
        }
    }
    if (std.mem.eql(u8, command, "nightly")) {
        // Where origin does not answer the run says so at its fetch.
        const listed = c.capture(null, &.{ "git", "ls-remote", repo_url, "refs/heads/" ++ phases.proven }) catch "";
        const ref = phases.sourceRef(c.dry_run, commit, listed) catch |err| {
            log.line("crane_release: --commit=<full sha> builds that commit in a dry run only ({t})", .{err});
            return 2;
        };
        const tool_ref = if (tool) |t| phases.sourceRef(c.dry_run, t, "") catch |err| {
            log.line("crane_release: --tool=<full sha> takes that commit's tool in a dry run only ({t})", .{err});
            return 2;
        } else null;
        return publishRun(&c, .nightly, target_list, ref, tool_ref);
    }
    if (std.mem.eql(u8, command, "release")) {
        const release_tag = positional orelse "";
        if (targets.channelOf(release_tag) != .release) {
            log.line("crane_release release: {s}: a release's tag is v<major>.<minor>.<patch> (build.zig.zon's .version)", .{release_tag});
            return 2;
        }
        const full = commit orelse "";
        if (!isFullSha(full)) {
            log.line("crane_release release {s}: --commit=<the full 40-digit commit the tag names> is required", .{release_tag});
            return 2;
        }
        return publishRun(&c, .{ .release = release_tag }, target_list, full, null);
    }
    if (std.mem.eql(u8, command, "build-target")) {
        const list = try targetsNamed(&c, positional orelse "") orelse return 2;
        if (tag == null or sha == null or out == null) {
            log.line("crane_release: build-target needs --tag, --sha and --out", .{});
            return 2;
        }
        return buildTargets(&c, list, repo orelse ".", tag.?, sha.?, out.?, hold) catch |err| {
            log.line("build-target: FAILED: {t}", .{err});
            return 1;
        };
    }
    if (std.mem.eql(u8, command, "symbols-upload")) {
        if (args.len < 3) {
            log.line("usage: crane_release symbols-upload <nightly tag>", .{});
            return 2;
        }
        return symbolsUpload(&c, args[2]) catch |err| {
            log.line("symbols-upload: FAILED: {t}", .{err});
            return 1;
        };
    }
    if (std.mem.eql(u8, command, "engine-age")) {
        const age = engineAge(&c) catch |err| {
            log.line("engine-age: could not be asked ({t})", .{err});
            return 3;
        };
        log.line("{s}", .{age.text});
        return @intFromBool(age.verdict == .late);
    }
    if (std.mem.eql(u8, command, "publish")) {
        if (args.len != 3 or !retention.isNightlyTag(args[2])) {
            log.line("usage: crane_release publish <nightly tag>", .{});
            return 2;
        }
        return publishFinished(&c, args[2]) catch |err| {
            log.line("publish: FAILED: {t}", .{err});
            return 1;
        };
    }
    if (std.mem.eql(u8, command, "prune")) {
        prune(&c) catch |err| {
            log.line("prune: FAILED: {t}", .{err});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "package-check")) {
        if (source == null or engine == null) {
            log.line("crane_release: package-check needs --source and --engine", .{});
            return 2;
        }
        _ = packageCheck(&c, repo orelse ".", source.?, engine.?, null, null) catch |err| {
            log.line("package-check: FAILED: {t}", .{err});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "library-check") or std.mem.eql(u8, command, "builds-check")) {
        const list = try targetsNamed(&c, target_list orelse "") orelse return 2;
        return buildsCheck(&c, list, repo orelse ".", if (std.mem.eql(u8, command, "library-check")) &.{.library} else &.{ .program, .library });
    }
    if (std.mem.eql(u8, command, "install-runner")) {
        installRunner(&c, repo orelse c.paths.repo) catch |err| {
            log.line("install-runner: FAILED: {t}", .{err});
            return 1;
        };
        return 0;
    }
    if (std.mem.eql(u8, command, "install-units")) {
        installUnits(&c) catch |err| {
            log.line("install-units: FAILED: {t}", .{err});
            return 1;
        };
        return 0;
    }
    try Io.File.stderr().writeStreamingAll(io, usage);
    return 2;
}

/// How old the list of public suffixes is that the checkout compiles in
/// (tools/release/suffix_age.zig).
fn suffixAge(c: *Context) !suffix_age.Age {
    const path = try std.fs.path.join(c.arena, &.{ c.paths.repo, "src", "url", "public_suffix_data.zig" });
    return suffix_age.of(c.arena, try Io.Dir.cwd().readFileAlloc(c.io, path, c.arena, .limited(4 << 20)), nowSeconds(c.io));
}

const EngineAge = struct { verdict: engine_age.Verdict, text: []const u8 };

/// Whether the V8 of this tool's releases still gets repairs and how many it
/// lacks, asked of V8's log of its branch and of Chrome's schedule.
fn engineAge(c: *Context) !EngineAge {
    const ours = engine_age.Version.parse(engine_version) orelse return error.EngineVersion;
    const next = engine_age.endsWith(ours.milestone());
    const log = try c.capture(null, &.{ "curl", "-fsSL", "--max-time", "30", try engine_age.logUrl(c.arena, ours) });
    const schedule = try c.capture(null, &.{ "curl", "-fsSL", "--max-time", "30", try engine_age.scheduleUrl(c.arena, next) });
    const missing = try engine_age.missingOf(c.arena, ours, log);
    const ends = try engine_age.stableDayOf(c.arena, next, schedule);
    const today: engine_age.Day = .ofSeconds(nowSeconds(c.io));
    return .{ .verdict = engine_age.judge(missing, ends, today), .text = try engine_age.say(c.arena, ours, missing, ends, today) };
}

/// What a run publishes: tonight's nightly, or the release a tag names
/// ([ruling rel01-2] R4: the same pipeline - its builds, checks, symbols,
/// notes and GitHub release - for both channels).
const Run = union(enum) {
    nightly,
    release: []const u8,

    fn channel(r: Run) Channel {
        return switch (r) {
            .nightly => .nightly,
            .release => .release,
        };
    }
};

/// The targets of a comma-separated list; null, and a line in the log, when
/// one is none.
fn targetsNamed(c: *Context, list: []const u8) !?[]targets.Target {
    var named: std.ArrayList(targets.Target) = .empty;
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |name| try named.append(c.arena, targets.byName(name) orelse {
        c.log.line("crane_release: '{s}': not a target", .{name});
        return null;
    });
    return named.items;
}

/// The nightly, or a release: see the file's comment. `tool`: the commit whose
/// tool works on the macOS host, when that is not the one that is built.
fn publishRun(c: *Context, what: Run, target_list: ?[]const u8, ref: []const u8, tool: ?[]const u8) !u8 {
    const io = c.io;
    try Io.Dir.cwd().createDirPath(io, c.paths.logs);
    try Io.Dir.cwd().createDirPath(io, c.paths.builds);

    // One run at a time (the timer's, a run by hand).
    const lock_path = try std.fs.path.join(c.arena, &.{ c.paths.assets, "release.lock" });
    var lock = try Io.Dir.cwd().createFile(io, lock_path, .{ .truncate = false });
    defer lock.close(io);
    if (!try lock.tryLock(io, .exclusive)) {
        c.log.line("crane_release: another run holds {s}", .{lock_path});
        return 1;
    }

    const now = nowSeconds(io);
    const tag = switch (what) {
        .nightly => try tonightTag(c),
        .release => |t| t,
    };
    const channel = what.channel();

    var stamp_buffer: [24]u8 = undefined;
    const log_path = try std.fmt.allocPrint(c.arena, "{s}/{s}-{s}.log", .{ c.paths.logs, tag, window_common.utcStamp(&stamp_buffer, now) });
    c.log.file = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true });
    defer if (c.log.file) |f| f.close(io);
    c.log.line("=== Crane {t} {s} ({s}) ===", .{ channel, tag, if (c.dry_run) "dry run: nothing is published or pruned on GitHub" else "publishing" });

    var chosen: std.ArrayList(targets.Target) = .empty;
    try chosen.appendSlice(c.arena, if (target_list) |list| try targetsNamed(c, list) orelse return 2 else &targets.all);

    // The window queues of the hosts it builds on: this host's from the
    // start (the unit's nightly-hold took it already), the macOS host's from
    // the start of its part (tools/release/phases.zig); each given back when
    // the last build on it is over, and here on every return.
    var holds: Holds = .{};
    const ended_note = try std.fmt.allocPrint(c.arena, "{s}: the run ended", .{tag});
    defer releaseQueues(c, &holds, ended_note);

    // The source, fetched into the neutral root's checkout.
    try findRoot(c);
    if (Io.Dir.cwd().access(io, try std.fs.path.join(c.arena, &.{ c.paths.repo, ".git" }), .{})) |_| {} else |_| {
        try c.exec(null, &.{ "git", "clone", "--depth", "1", repo_url, c.paths.repo });
    }
    try c.exec(c.paths.repo, &.{ "git", "fetch", "--depth", "1", "origin", ref });
    try c.exec(c.paths.repo, &.{ "git", "reset", "--hard", "FETCH_HEAD" });
    const full_sha = try c.capture(c.paths.repo, &.{ "git", "rev-parse", "HEAD" });
    const is_branch = std.mem.eql(u8, ref, "main") or std.mem.eql(u8, ref, phases.proven);
    if (!is_branch and !std.mem.eql(u8, ref, full_sha)) {
        c.log.line("crane_release: fetched {s}, not --commit={s}", .{ full_sha, ref });
        return 1;
    }
    try prepareRoot(c, c.paths.repo);
    const short_sha = try c.capture(c.paths.repo, &.{ "git", "rev-parse", "--short=9", "HEAD" });
    c.log.line("{s} is {s} ({s})", .{ if (is_branch) ref else "--commit", short_sha, full_sha });
    var lib_tag_buffer: [64]u8 = undefined;
    const lib_tag = try c.arena.dupe(u8, try retention.seriesTag(&lib_tag_buffer, .lib, tag));
    var night: ?Night = if (what == .nightly and !c.dry_run) .{ .c = c, .tags = try c.arena.dupe([]const u8, &.{ tag, lib_tag }), .commit = full_sha } else null;
    defer if (night) |*n| n.end();
    if (night) |*n| n.begin();
    // Nothing waits for this answer, and none holds nothing up.
    if (engineAge(c)) |age| {
        c.log.line("{s}", .{age.text});
        if (age.verdict == .late and !c.dry_run) c.alert(age.text);
    } else |err| c.log.line("engine-age: could not be asked ({t})", .{err});
    // A release publishes only the tree that says it is that version
    // (build.zig.zon, the one version string) at the commit its pushed tag
    // names: main tags first, then runs the release.
    var own_notes: ?ChangesText = null;
    if (what == .release) {
        const zon = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(c.arena, &.{ c.paths.repo, "build.zig.zon" }), c.arena, .limited(1 << 20));
        const version = targets.releaseVersion(tag, zon) catch |err| {
            c.log.line("crane_release release {s}: build.zig.zon at {s} does not say this version ({t}): bump .version there first", .{ tag, short_sha, err });
            return 1;
        };
        const listed = try c.capture(c.paths.repo, &.{ "git", "ls-remote", "--tags", "origin" });
        if (targets.tagCommit(listed, tag)) |tagged| {
            if (!std.mem.eql(u8, tagged, full_sha)) {
                c.log.line("crane_release release {s}: the pushed tag names {s}, not --commit={s}", .{ tag, tagged, full_sha });
                return 1;
            }
        } else if (!c.dry_run) {
            c.log.line("crane_release release {s}: no such tag on origin: push the tag (docs/releasing.md) before publishing", .{tag});
            return 1;
        }
        c.log.line("release {s}: version {s}, build.zig.zon's, at the tag's commit", .{ tag, version });
        // Its notes are read before the builds, which take an hour: whatever
        // is missing in them is found here (GitHub #1500).
        own_notes = try releaseText(c, tag, c.paths.repo, listed) orelse return 1;
        const left = try placesLeft(c, full_sha);
        for (left) |place| c.log.line("{s}{s}: still to be filled in: {s}", .{ if (c.dry_run) "WARNING: release " else "release ", tag, place });
        if (left.len > 0 and !c.dry_run) return 1;
    }

    // How old the list of public suffixes is that this tree compiles in. An
    // answer that cannot be had holds nothing up.
    if (suffixAge(c)) |age| {
        c.log.line("{s}", .{age.text});
        if (age.late() and !c.dry_run) c.alert(age.text);
    } else |err| c.log.line("the list of public suffixes does not say how old it is ({t})", .{err});

    const staging = try std.fmt.allocPrint(c.arena, "{s}/{s}.staging", .{ c.paths.builds, tag });
    Io.Dir.cwd().deleteTree(io, staging) catch {};
    try Io.Dir.cwd().createDirPath(io, staging);

    // A dry run's macOS host (lane drain1, [ruling drain1-5]): of the hosts
    // CRANE_MAC_HOSTS names, the ready one that no nightly or other dry run
    // holds and whose running window ends first. The nightly keeps its own.
    // A release's macOS targets build on CRANE_MAC_HOST, the signing host,
    // dry run or not: no other Mac holds the release keychain.
    for (chosen.items) |t| if (t.builder == .macos) {
        if (what == .release) {
            c.log.line("release: the macOS targets build and are signed on {s} (CRANE_MAC_HOST)", .{c.mac_host});
            checkSigningHost(c) catch |err| {
                c.log.line("=== the signing host {s} cannot build and sign this release ({t}): nothing was built ===", .{ c.mac_host, err });
                return 1;
            };
            break;
        }
        if (c.env.get(nightly_hold.mac_hosts_env)) |list| {
            if (!c.dry_run) {
                c.log.line("{s} is read by a dry run only; the nightly builds the macOS targets on {s}", .{ nightly_hold.mac_hosts_env, c.mac_host });
            } else {
                c.mac_host = chooseDryRunMac(c, list) catch |err| {
                    c.log.line("=== no macOS host can take the dry run's macOS targets ({t}): nothing was built ===", .{err});
                    return 1;
                };
            }
        }
        break;
    };

    // What is built here, and beside it what is built on the Mac.
    var here: std.ArrayList(targets.Target) = .empty;
    var there: std.ArrayList(targets.Target) = .empty;
    for (chosen.items) |t| try (if (t.builder == .linux) &here else &there).append(c.arena, t);
    var host: HostWork = try .init(c, .{
        .targets = here.items,
        .repo = c.paths.repo,
        .tag = tag,
        .short_sha = short_sha,
        .out = staging,
        .package_check = true,
        .held = &holds.here,
    });
    var mac_own: Own = undefined;
    defer mac_own.deinit();
    var mac: MacWork = .{
        .c = mac_own.init(c, c.mac_host),
        .targets = there.items,
        .held = &holds.mac,
        .tag = tag,
        .full_sha = full_sha,
        .short_sha = short_sha,
        .tool_sha = tool orelse full_sha,
        .staging = staging,
        .done_note = host.done_note,
    };
    const failed = host.unready + phases.run(io, host.runner(), host.builds, if (there.items.len > 0) mac.other() else null);
    if (failed != 0) {
        c.log.line("=== {d} failed (of {d} targets and the package check): nothing is published; the assets that built are in {s} ===", .{ failed, chosen.items.len, staging });
        return 1;
    }

    std.mem.sort(targets.Target, chosen.items, {}, struct {
        fn lessThan(_: void, a: targets.Target, b: targets.Target) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);

    // Two releases (queue 268): the CLI's (the program and its symbols) and
    // the library's own series. Each its SHA256SUMS.txt, in name order as
    // sha256sum -c reads it, and its NOTES.md.
    const lib_staging = try std.fmt.allocPrint(c.arena, "{s}/{s}.staging", .{ c.paths.builds, lib_tag });
    Io.Dir.cwd().deleteTree(io, lib_staging) catch {};
    try Io.Dir.cwd().createDirPath(io, lib_staging);
    var sums: std.ArrayList(u8) = .empty;
    var lib_sums: std.ArrayList(u8) = .empty;
    var entries: std.ArrayList(notes_text.Entry) = .empty;
    var lib_entries: std.ArrayList(notes_text.Entry) = .empty;
    for (chosen.items) |t| {
        const record = Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(c.arena, "{s}/crane-{s}-{s}.info", .{ staging, tag, t.name }), c.arena, .limited(64 << 10)) catch "";
        const summary = field(record, "summary") orelse "(no build record)";
        for ([_]package.Asset{ .cli, .symbols }) |kind| {
            const asset = try std.fmt.allocPrint(c.arena, "{s}.tar.gz", .{try package.assetName(c.arena, kind, tag, t.name)});
            var hex: [64]u8 = undefined;
            try window_common.sha256File(io, try std.fs.path.join(c.arena, &.{ staging, asset }), &hex);
            try sums.print(c.arena, "{s}  {s}\n", .{ &hex, asset });
            try entries.append(c.arena, .{ .asset = asset, .summary = switch (kind) {
                .cli => summary,
                else => notes_text.symbolsSummary(tag, if (t.builder == .macos) .dsym else .debuglink),
            } });
        }
        const lib_asset = try std.fmt.allocPrint(c.arena, "{s}.tar.gz", .{try package.assetName(c.arena, .lib, tag, t.name)});
        try Io.Dir.cwd().rename(try std.fs.path.join(c.arena, &.{ staging, lib_asset }), Io.Dir.cwd(), try std.fs.path.join(c.arena, &.{ lib_staging, lib_asset }), io);
        var hex: [64]u8 = undefined;
        try window_common.sha256File(io, try std.fs.path.join(c.arena, &.{ lib_staging, lib_asset }), &hex);
        try lib_sums.print(c.arena, "{s}  {s}\n", .{ &hex, lib_asset });
        try lib_entries.append(c.arena, .{ .asset = lib_asset, .summary = summary });
        // A release's macOS program: Apple's notarization log, published
        // beside it ([ruling rel01-4]); build-target wrote it.
        if (signing.required(channel, t.builder == .macos)) {
            const log_name = try notaryLogName(c.arena, tag, t.name);
            Io.Dir.cwd().access(io, try std.fs.path.join(c.arena, &.{ staging, log_name }), .{}) catch {
                c.log.line("{s}: no notarization log {s}: a release's macOS program is notarized, or nothing is published", .{ t.name, log_name });
                return 1;
            };
        }
    }
    var built_buffer: [40]u8 = undefined;
    const built_at = window_common.easternTime(&built_buffer, nowSeconds(io), true);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(c.arena, &.{ staging, "SHA256SUMS.txt" }), .data = sums.items });
    // A nightly's "Changes since" facts and their written summary; without
    // them (no earlier nightly, GitHub or git failing) the notes are as
    // before. A release's are its section of CHANGELOG.md.
    const since = own_notes orelse changesFor(c, tag, full_sha, null);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(c.arena, &.{ staging, "NOTES.md" }), .data = try notes_text.releaseNotesWith(c.arena, tag, short_sha, full_sha, entries.items, built_at, if (since) |s| s.section else null) });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(c.arena, &.{ lib_staging, "SHA256SUMS.txt" }), .data = lib_sums.items });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(c.arena, &.{ lib_staging, "NOTES.md" }), .data = try notes_text.libraryNotesWith(c.arena, lib_tag, short_sha, full_sha, lib_entries.items, built_at, if (since) |s| s.pointer else null) });

    // The debug information goes to Sentry (a dry run's does not:
    // sentry.delivery) and to this host's 90-day archive before anything is
    // published; a failed upload publishes nothing (queue 268a).
    // A dry run's assets never replace a nightly's (package.localDirs).
    const dirs = try package.localDirs(c.arena, c.paths.assets, tag, lib_tag, c.dry_run);
    for (dirs.replaced) |d| {
        Io.Dir.cwd().deleteTree(io, d) catch {};
        try Io.Dir.cwd().createDirPath(io, d);
    }
    try uploadSymbols(c, staging, tag, chosen.items);
    try archiveSymbols(c, staging, tag, chosen.items, dirs.symbols);

    const final = dirs.cli;
    const lib_final = dirs.lib;
    for ([_][2][]const u8{ .{ staging, final }, .{ lib_staging, lib_final } }) |pair| {
        Io.Dir.cwd().deleteTree(io, pair[1]) catch {};
        try Io.Dir.cwd().rename(pair[0], Io.Dir.cwd(), pair[1], io);
        c.log.line("assets in {s}", .{pair[1]});
    }

    if (c.dry_run) {
        c.log.line("=== DRY RUN done: nothing published; GitHub not pruned ===", .{});
        try pruneLocal(c);
        return 0;
    }
    if (night) |*n| {
        n.finished = true;
        if (!try n.hasTags()) return 1;
    }
    try publish(c, channel, .cli, tag, full_sha, final, chosen.items);
    try publish(c, channel, .lib, lib_tag, full_sha, lib_final, chosen.items);
    if (night) |*n| n.published = true;
    // A release is never pruned (retention.zig: only nightly-* tags are);
    // the nightlies' prune runs with the nightly.
    if (what == .nightly) try prune(c);
    c.log.line("=== DONE {s} ===", .{tag});
    return 0;
}

/// A release's macOS target's notarization log, an asset of its release.
fn notaryLogName(a: Allocator, tag: []const u8, target: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "crane-{s}-{s}.notary.json", .{ tag, target });
}

/// The pinned sentry-cli (tools/release/sentry.zig) in
/// ~/crane-release-assets/tools/, downloaded once and checked against its
/// SHA-256 before every use.
fn sentryCli(c: *Context) ![]const u8 {
    const a = c.arena;
    const io = c.io;
    const dir = try std.fs.path.join(a, &.{ c.paths.assets, "tools" });
    try Io.Dir.cwd().createDirPath(io, dir);
    const path = try std.fs.path.join(a, &.{ dir, "sentry-cli-" ++ sentry.cli_version });
    const have = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(256 << 20)) catch null;
    if (have == null or !sentry.isPinned(have.?)) {
        const part = try std.fmt.allocPrint(a, "{s}.part", .{path});
        try c.exec(null, &.{ "curl", "-fsSL", "-o", part, try sentry.downloadUrl(a) });
        const got = try Io.Dir.cwd().readFileAlloc(io, part, a, .limited(256 << 20));
        if (!sentry.isPinned(got)) {
            Io.Dir.cwd().deleteFile(io, part) catch {};
            c.log.line("symbols: the downloaded sentry-cli {s} is not the pinned one (SHA-256 {s}): refused", .{ sentry.cli_version, sentry.cli_sha256 });
            return error.SentryCliNotPinned;
        }
        try c.exec(null, &.{ "chmod", "755", part });
        try Io.Dir.cwd().rename(part, Io.Dir.cwd(), path, io);
    }
    return path;
}

/// Every target's debug information (the symbols assets in `dir`) to
/// Sentry: each file checked (`debug-files check`), then one `debug-files
/// upload --wait`. The token reaches sentry-cli only through its
/// environment: never a command line, never the log. A dry run needs the
/// token and the project like a nightly, checks the same files, and says in
/// its log what a nightly would have sent (sentry.delivery).
fn uploadSymbols(c: *Context, dir: []const u8, tag: []const u8, chosen: []const targets.Target) !void {
    const a = c.arena;
    const io = c.io;
    const token_path = try std.fs.path.join(a, &.{ c.paths.assets, "sentry-auth-token" });
    const project_path = try std.fs.path.join(a, &.{ c.paths.assets, "sentry-project" });
    const token_text = Io.Dir.cwd().readFileAlloc(io, token_path, a, .limited(64 << 10)) catch |err| {
        c.log.line("symbols: cannot read {s} ({t}): nothing is published", .{ token_path, err });
        return error.SentryToken;
    };
    const token = sentry.token(token_text) orelse {
        c.log.line("symbols: {s} is empty: nothing is published", .{token_path});
        return error.SentryToken;
    };
    const project_text = Io.Dir.cwd().readFileAlloc(io, project_path, a, .limited(64 << 10)) catch "";
    const project = sentry.parseProject(project_text) orelse {
        c.log.line("symbols: {s} does not hold <org>/<project>: nothing is published", .{project_path});
        return error.SentryProject;
    };
    const cli = try sentryCli(c);

    const unpacked = try std.fs.path.join(a, &.{ dir, "symbols.unpacked" });
    Io.Dir.cwd().deleteTree(io, unpacked) catch {};
    try Io.Dir.cwd().createDirPath(io, unpacked);
    defer Io.Dir.cwd().deleteTree(io, unpacked) catch {};
    var files: std.ArrayList(sentry.DebugFile) = .empty;
    for (chosen) |t| {
        const asset = try std.fmt.allocPrint(a, "{s}/{s}.tar.gz", .{ dir, try package.assetName(a, .symbols, tag, t.name) });
        try c.exec(null, &.{ "tar", "-xzf", asset, "-C", unpacked });
        // The tag's channel names the program (a release's is `crane`).
        const tag_channel: Channel = targets.channelOf(tag) orelse .nightly;
        const name = tag_channel.binaryName();
        // The debug file itself: sentry-cli's `check` reads a file, not a
        // bundle (12-07 dry run #3: the .dSYM directory failed the check),
        // and `upload` takes the file as well.
        const top = try package.topDirectory(a, .symbols, tag, t.name);
        const file = switch (t.builder) {
            .macos => try std.fmt.allocPrint(a, "{s}/{s}/bin/{s}.dSYM/Contents/Resources/DWARF/{s}", .{ unpacked, top, name, name }),
            .linux => try std.fmt.allocPrint(a, "{s}/{s}/bin/{s}.debug", .{ unpacked, top, name }),
        };
        const report = try c.capture(null, try sentry.checkArgv(a, cli, file));
        c.log.line("symbols: {s}: {s}", .{ t.name, report[0..@min(report.len, 400)] });
        try files.append(a, .{ .target = t.name, .path = file, .bytes = (try Io.Dir.cwd().statFile(io, file, .{})).size });
    }
    const argv = switch (try sentry.delivery(a, cli, project, files.items, c.dry_run)) {
        .upload => |argv| argv,
        .only_say => |lines| {
            for (lines) |l| c.log.line("symbols: {s}", .{l});
            return;
        },
    };
    var env = try c.env.clone(a);
    try env.put(sentry.token_variable, token);
    c.log.line("$ {s} (the token in its environment)", .{try std.mem.join(a, " ", argv)});
    const result = try std.process.run(a, io, .{ .argv = argv, .environ_map = &env });
    var lines = std.mem.splitScalar(u8, std.mem.trim(u8, result.stdout, " \t\r\n"), '\n');
    while (lines.next()) |l| if (l.len > 0) c.log.line("  {s}", .{l});
    if (!result.term.success()) {
        c.log.line("symbols: upload FAILED ({any}): {s}", .{ result.term, std.mem.trim(u8, result.stderr, " \t\r\n") });
        return error.SentryUpload;
    }
    c.log.line("symbols: {d} debug files on Sentry ({s}/{s})", .{ files.items.len, project.org, project.project });
}

/// The symbols assets to linux-1's archive, ~/crane-release-assets/symbols/
/// <tag>/, kept 90 days (`retention.symbols_keep_days`) - for a crash report
/// Sentry can no longer symbolize: `crane_release symbols-upload <tag>`.
fn archiveSymbols(c: *Context, dir: []const u8, tag: []const u8, chosen: []const targets.Target, into: []const u8) !void {
    const a = c.arena;
    const io = c.io;
    const root = try std.fs.path.join(a, &.{ c.paths.assets, "symbols" });
    try Io.Dir.cwd().createDirPath(io, into);
    for (chosen) |t| {
        const asset = try std.fmt.allocPrint(a, "{s}.tar.gz", .{try package.assetName(a, .symbols, tag, t.name)});
        try Io.Dir.cwd().copyFile(try std.fs.path.join(a, &.{ dir, asset }), Io.Dir.cwd(), try std.fs.path.join(a, &.{ into, asset }), io, .{});
    }
    c.log.line("symbols: archived in {s}", .{into});
    var archive = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return;
    defer archive.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = archive.iterate();
    while (try it.next(io)) |e| if (e.kind == .directory) try names.append(a, try a.dupe(u8, e.name));
    const now = nowSeconds(io);
    const today = @divFloor(now + window_common.easternOffsetHours(now) * 3600, std.time.s_per_day);
    for (try retention.symbolsToPrune(a, names.items, today, retention.symbols_keep_days)) |old| {
        c.log.line("symbols: deleting {s}/{s} (over {d} days)", .{ root, old, retention.symbols_keep_days });
        try archive.deleteTree(io, old);
    }
}

/// `symbols-upload <tag>`: the archived debug information of `tag` to
/// Sentry again (Sentry drops a debug file no event used for 90 days).
fn symbolsUpload(c: *Context, tag: []const u8) !u8 {
    const dir = try std.fs.path.join(c.arena, &.{ c.paths.assets, "symbols", tag });
    var chosen: std.ArrayList(targets.Target) = .empty;
    for (targets.all) |t| {
        const asset = try std.fmt.allocPrint(c.arena, "{s}/{s}.tar.gz", .{ dir, try package.assetName(c.arena, .symbols, tag, t.name) });
        if (Io.Dir.cwd().access(c.io, asset, .{})) |_| try chosen.append(c.arena, t) else |_| {}
    }
    if (chosen.items.len == 0) {
        c.log.line("symbols-upload: {s} holds no symbols asset of {s}", .{ dir, tag });
        return 1;
    }
    try uploadSymbols(c, dir, tag, chosen.items);
    return 0;
}

/// `panic-sites <tag> <target> <offset>` (queue 270, tools/release/
/// panic_sites.zig): the checks a crash frame's merged panic call stands
/// for. The program and its debug file are unpacked from the nightly's
/// assets kept here (builds/<tag>/ and symbols/<tag>/) into a scratch
/// directory, deleted after; the frame's module offset becomes an address
/// at the program's load address; llvm-dwarfdump finds its function,
/// llvm-objdump its block and every branch into it, llvm-symbolizer each
/// branch's inline chain. Zig cannot keep such calls apart:
/// codeberg.org/ziglang/zig/issues/37915.
fn panicSites(c: *Context, tag: []const u8, target_name: []const u8, offset: u64, dry_run: bool) !u8 {
    const t = targets.byName(target_name) orelse {
        c.log.line("panic-sites: no target {s} (linux-x86_64, linux-arm64, macos-arm64, macos-x86_64)", .{target_name});
        return 2;
    };
    const scratch = try std.fmt.allocPrint(c.arena, "{s}/tmp/panic-sites-{s}-{s}", .{ c.paths.assets, tag, t.name });
    Io.Dir.cwd().deleteTree(c.io, scratch) catch {};
    try Io.Dir.cwd().createDirPath(c.io, scratch);
    defer Io.Dir.cwd().deleteTree(c.io, scratch) catch {};
    // A dry run's assets are apart from the nightly's (package.localDirs).
    const dirs = try package.localDirs(c.arena, c.paths.assets, tag, tag, dry_run);
    const cli = try std.fmt.allocPrint(c.arena, "{s}/{s}.tar.gz", .{ dirs.cli, try package.assetName(c.arena, .cli, tag, t.name) });
    const symbols = try std.fmt.allocPrint(c.arena, "{s}/{s}.tar.gz", .{ dirs.symbols, try package.assetName(c.arena, .symbols, tag, t.name) });
    _ = try c.capture(null, &.{ "tar", "-xzf", cli, "-C", scratch });
    _ = try c.capture(null, &.{ "tar", "-xzf", symbols, "-C", scratch });
    const bin = try std.fmt.allocPrint(c.arena, "{s}/{s}/bin", .{ scratch, try package.topDirectory(c.arena, .cli, tag, t.name) });
    const tag_channel: Channel = targets.channelOf(tag) orelse .nightly;
    const name = tag_channel.binaryName();
    const program = try std.fmt.allocPrint(c.arena, "{s}/{s}", .{ bin, name });
    const debug = switch (t.builder) {
        .macos => try std.fmt.allocPrint(c.arena, "{s}/{s}.dSYM/Contents/Resources/DWARF/{s}", .{ bin, name, name }),
        .linux => try std.fmt.allocPrint(c.arena, "{s}/{s}.debug", .{ bin, name }),
    };
    const bytes = try Io.Dir.cwd().readFileAlloc(c.io, program, c.arena, .limited(2 << 30));
    const load = panic_sites.loadAddress(bytes) orelse {
        c.log.line("panic-sites: {s} has no load address I can read", .{program});
        return 1;
    };
    const address = load + offset;
    const at_text = try std.fmt.allocPrint(c.arena, "0x{x}", .{address});
    const lookup = try c.capture(null, &.{ "llvm-dwarfdump", try std.fmt.allocPrint(c.arena, "--lookup={s}", .{at_text}), debug });
    const function = panic_sites.parseLookup(lookup) orelse {
        c.log.line("panic-sites: {s} (offset 0x{x}) is in no function of {s}", .{ at_text, offset, debug });
        return 1;
    };
    const disassembly = try c.capture(null, &.{ "llvm-objdump", "-d", "--no-show-raw-insn", try std.fmt.allocPrint(c.arena, "--start-address=0x{x}", .{function.low}), try std.fmt.allocPrint(c.arena, "--stop-address=0x{x}", .{function.high}), program });
    const insns = try panic_sites.parseDisassembly(c.arena, disassembly);
    const at = panic_sites.indexAt(insns, address) orelse {
        c.log.line("panic-sites: no instruction at {s}", .{at_text});
        return 1;
    };
    const block = panic_sites.blockStart(insns, at);
    const sites = try panic_sites.sitesInto(c.arena, insns, block);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(c.arena, &.{ "llvm-symbolizer", try std.fmt.allocPrint(c.arena, "--obj={s}", .{debug}), "--output-style=JSON", "--inlines", at_text });
    for (sites) |site| try argv.append(c.arena, try std.fmt.allocPrint(c.arena, "0x{x}", .{site.address}));
    const chains = try panic_sites.parseSymbolizer(c.arena, try c.capture(null, argv.items));

    var buffer: [4096]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(c.io, &buffer);
    const w = &out.interface;
    try w.print("panic-sites: {s} {s}, module offset 0x{x} = 0x{x} (load address 0x{x}): {s} {s}\n", .{ tag, t.name, offset, address, load, insns[at].mnemonic, chainText(c.arena, if (chains.len > 0) chains[0] else &.{}) });
    try w.print("  its block starts at 0x{x} (offset 0x{x}) and is entered from {d} place(s):\n", .{ block, block - load, sites.len });
    for (sites, 0..) |site, i| {
        const chain = if (i + 1 < chains.len) chains[i + 1] else &.{};
        try w.print("  0x{x} (offset 0x{x}) {s}{s}: {s}\n", .{ site.address, site.address - load, site.mnemonic, if (site.fallthrough) " (falls through unless it never returns)" else "", chainText(c.arena, chain) });
    }
    try w.print("  (Zig merges a function's panic calls: {s})\n", .{panic_sites.zig_issue});
    try w.flush();
    return 0;
}

/// An inline chain as `function (file:line:column) <- caller (...)`.
fn chainText(a: std.mem.Allocator, chain: []const panic_sites.InlineFrame) []const u8 {
    if (chain.len == 0) return "?";
    var text: std.ArrayList(u8) = .empty;
    for (chain, 0..) |f, i| {
        text.print(a, "{s}{s} ({s}:{d}:{d})", .{ if (i == 0) "" else " <- ", f.function, f.file, f.line, f.column }) catch return "?";
    }
    return text.items;
}

/// One host's part of a run, on that host, as tools/release/phases.zig
/// schedules it: the Linux host's in the nightly itself, the macOS host's in
/// the `build-target` that the nightly starts over there.
const HostWork = struct {
    c: *Context,
    what: What,
    work: []const TargetWork,
    builds: []const phases.Build,
    /// Each build's name in the log, and its `zig build` while it runs, else 0.
    names: []const []const u8,
    pids: []std.atomic.Value(i64),
    /// Targets that could not even begin.
    unready: usize,
    /// What the window queue is told when the last build is over.
    done_note: []const u8,

    const What = struct {
        targets: []const targets.Target,
        repo: []const u8,
        tag: []const u8,
        short_sha: []const u8,
        out: []const u8,
        package_check: bool = false,
        /// Whether this run holds the host's window queue; null: it never does.
        held: ?*bool,
    };

    fn init(c: *Context, what: What) !HostWork {
        const a = c.arena;
        var work: std.ArrayList(TargetWork) = .empty;
        var memory_of: std.ArrayList(phases.TargetMemory) = .empty;
        var unready: usize = 0;
        // What the builds install is made anew each time, each target's in a
        // directory of its own below this one.
        if (what.targets.len > 0) Io.Dir.cwd().deleteTree(c.io, try std.fs.path.join(a, &.{ what.repo, "zig-out" })) catch {};
        for (what.targets) |t| {
            try work.append(a, prepareTarget(c, t, what) catch |err| {
                c.log.line("{s}: FAILED: {t}", .{ t.name, err });
                unready += 1;
                continue;
            });
            try memory_of.append(a, .{ .program_mb = t.program_memory_gb * 1024, .library_mb = t.library_memory_gb * 1024 });
        }
        const builds = try phases.buildsOf(a, if (what.package_check) targets.package_check_memory_gb * 1024 else null, memory_of.items);
        const names = try a.alloc([]const u8, builds.len);
        const pids = try a.alloc(std.atomic.Value(i64), builds.len);
        for (builds, names, pids) |b, *name, *pid| {
            name.* = if (b.target) |t| try std.fmt.allocPrint(a, "{s} {t}", .{ work.items[t].t.name, b.part }) else "package-check";
            pid.* = .init(0);
        }
        return .{ .c = c, .what = what, .work = work.items, .builds = builds, .names = names, .pids = pids, .unready = unready, .done_note = try nightly_hold.doneNote(a, what.tag, c.dry_run) };
    }

    fn runner(w: *HostWork) phases.Runner {
        return .{ .ctx = w, .hold = hold, .release = release, .memory = memory, .waits = waits, .build = build, .finish = finish, .look_again = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } } };
    }

    fn of(ctx: *anyopaque) *HostWork {
        return @ptrCast(@alignCast(ctx));
    }

    fn hold(ctx: *anyopaque) void {
        const w = of(ctx);
        if (w.what.held) |held| holdQueue(w.c, w.what.tag, held, .here);
    }

    fn release(ctx: *anyopaque) void {
        const w = of(ctx);
        if (w.what.held) |held| releaseQueue(w.c, held, .here, w.done_note);
    }

    /// A host whose memory cannot be read makes one build at a time.
    fn memory(ctx: *anyopaque, held: []u64) u64 {
        const w = of(ctx);
        const roots = w.c.gpa.alloc(i64, held.len) catch return 0;
        defer w.c.gpa.free(roots);
        for (roots, w.pids) |*root, *pid| root.* = pid.load(.acquire);
        return phases.memory.now(w.c.gpa, w.c.io, roots, held) catch |err| {
            w.c.log.line("this host's memory could not be read ({t}): one build at a time", .{err});
            @memset(held, 0);
            return 0;
        };
    }

    fn waits(ctx: *anyopaque, index: usize, room_mb: u64) void {
        const w = of(ctx);
        w.c.log.line("{s}: waits for memory: it needs {d} GB, and {d} GB are left for it", .{ w.names[index], w.builds[index].memory_mb >> 10, room_mb >> 10 });
    }

    fn build(ctx: *anyopaque, index: usize) bool {
        const w = of(ctx);
        var own: Own = undefined;
        const c = own.init(w.c, w.names[index]);
        defer own.deinit();
        const b = w.builds[index];
        const held_mb = (if (b.target) |t| makePart(c, &w.work[t], b.part, &w.pids[index]) else nightlyPackageCheck(c, w.what.short_sha, w.what.out, &w.pids[index])) catch |err| {
            // A build that failed has said so, with all that it wrote.
            if (err != error.CommandFailed) c.log.line("FAILED: {t}", .{err});
            return false;
        };
        const remark = phases.remarkOn(c.arena, w.names[index], b, held_mb) catch null;
        if (remark) |r| if (r.alert) c.alert(r.text) else c.log.line("{s}", .{r.text});
        return true;
    }

    fn finish(ctx: *anyopaque, target: usize) bool {
        const w = of(ctx);
        const t = &w.work[target];
        var own: Own = undefined;
        const c = own.init(w.c, t.t.name);
        defer own.deinit();
        finishTarget(c, t) catch |err| {
            c.log.line("FAILED: {t}", .{err});
            return false;
        };
        return true;
    }
};

/// The macOS host's part of a run, seen from this host.
const MacWork = struct {
    /// Its own context: it is used on a thread of its own.
    c: *Context,
    targets: []const targets.Target,
    held: *bool,
    tag: []const u8,
    full_sha: []const u8,
    short_sha: []const u8,
    tool_sha: []const u8,
    staging: []const u8,
    done_note: []const u8,

    fn other(m: *MacWork) phases.Other {
        return .{ .ctx = m, .hold = hold, .part = part, .release = release };
    }

    fn of(ctx: *anyopaque) *MacWork {
        return @ptrCast(@alignCast(ctx));
    }

    fn hold(ctx: *anyopaque) void {
        const m = of(ctx);
        holdQueue(m.c, m.tag, m.held, .{ .host = m.c.mac_host });
    }

    /// The tool over there has given the queue back when its last build was
    /// over; this covers one that ended before it could.
    fn release(ctx: *anyopaque) void {
        const m = of(ctx);
        releaseQueue(m.c, m.held, .{ .host = m.c.mac_host }, m.done_note);
    }

    fn part(ctx: *anyopaque) usize {
        const m = of(ctx);
        return buildOnMac(m) catch |err| {
            m.c.log.line("FAILED: {t}", .{err});
            return m.targets.len;
        };
    }
};

/// crane-lib as a dependent project fetches it (`package-check`): a nightly
/// whose package does not build for a consumer is not published.
fn nightlyPackageCheck(c: *Context, short_sha: []const u8, staging: []const u8, pid: *std.atomic.Value(i64)) !u64 {
    const io = c.io;
    const t = targets.byName("linux-x86_64").?;
    var engine_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const engine_dir = try c.arena.dupe(u8, try targets.engineDir(&engine_buffer, c.paths.engine_root, t));
    const source = try std.fmt.allocPrint(c.arena, "{s}/crane-src-{s}.tar.gz", .{ staging, short_sha });
    _ = c.capture(c.paths.repo, &.{ "git", "archive", "--format=tar.gz", "--prefix=crane/", "-o", source, "HEAD" }) catch |err| {
        c.log.line("package-check: git archive: {t}", .{err});
        return err;
    };
    defer Io.Dir.cwd().deleteFile(io, source) catch {};
    const cache = try std.fs.path.join(c.arena, &.{ c.paths.caches, "package-check" });
    // Here, and not before the builds begin: 124 GB take a minute to delete,
    // and nobody but this check waits for that.
    try cacheUnderCap(c, "package-check", cache);
    return packageCheck(c, c.paths.repo, source, engine_dir, cache, pid);
}

/// Tonight's tag: the US Eastern date (retention.nightlyTag).
fn tonightTag(c: *Context) ![]const u8 {
    const now = nowSeconds(c.io);
    const local = now + window_common.easternOffsetHours(now) * 3600;
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(local) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    var tag_buffer: [32]u8 = undefined;
    return c.arena.dupe(u8, try retention.nightlyTag(&tag_buffer, yd.year, md.month.numeric(), md.day_index + 1));
}

/// What is new, for the notes: tonight's nightly's "Changes since" (lane
/// notes1), or a release's section of CHANGELOG.md. The section is for the
/// program's release, the one-line pointer for the library's.
const ChangesText = struct { section: []const u8, pointer: []const u8 };

/// A release's own text for its notes, from CHANGELOG.md in `dir`
/// (`changes.releaseSection`); `listed`: the tags of origin, as `git ls-remote
/// --tags` lists them. Null when there is none to publish, and the log says
/// what is missing.
fn releaseText(c: *Context, tag: []const u8, dir: []const u8, listed: []const u8) !?ChangesText {
    const a = c.arena;
    const changelog = Io.Dir.cwd().readFileAlloc(c.io, try std.fs.path.join(a, &.{ dir, "CHANGELOG.md" }), a, .limited(16 << 20)) catch |err| {
        c.log.line("release {s}: no notes: CHANGELOG.md: {t}", .{ tag, err });
        return null;
    };
    const previous = changes.previousRelease(try targets.tagNames(a, listed), tag);
    switch (try changes.releaseSection(a, repo_slug, tag, previous, changelog)) {
        .refused => |why| {
            c.log.line("release {s}: no notes: {s}", .{ tag, why });
            return null;
        },
        // Its places come with those of the other pages (`placesLeft`).
        .open => |o| return .{ .section = o.text, .pointer = try changes.releasePointer(a, repo_slug, tag) },
        .text => |text| {
            c.log.line("release {s}: its notes say what is new in {d} characters, from CHANGELOG.md", .{ tag, text.len });
            return .{ .section = text, .pointer = try changes.releasePointer(a, repo_slug, tag) };
        },
    }
}

/// Every place of a page at `commit` that is still to be filled in, as
/// "README.md:30: {{GEN_PASSED}}": the numbers of a release are measured last
/// (docs/releasing.md, which writes about them, is left out).
fn placesLeft(c: *Context, commit: []const u8) ![]const []const u8 {
    const a = c.arena;
    const result = try std.process.run(a, c.io, .{ .argv = &.{
        "git", "-C", c.paths.repo, "grep", "-n", "-o", "-E", "\\{\\{[A-Z0-9_]+\\}\\}", commit, "--", "*.md", ":(exclude)docs/releasing.md", ":(exclude)docs/lessons", ":(exclude)tests", ":(exclude)specs", ":(exclude)src",
    } });
    // 1: nothing is found.
    if (result.term == .exited and result.term.exited == 1 and result.stderr.len == 0) return &.{};
    if (!result.term.success()) {
        c.log.line("the pages at {s}: git grep: {f}: {s}", .{ commit, result.term, std.mem.trim(u8, result.stderr, " \r\n") });
        return error.CommandFailed;
    }
    var places: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, result.stdout, '\n');
    while (lines.next()) |line| {
        // <commit>:<file>:<line>:<placeholder>
        if (line.len <= commit.len + 1) continue;
        const rest = line[commit.len + 1 ..];
        const last = std.mem.lastIndexOfScalar(u8, rest, ':') orelse continue;
        try places.append(a, try std.fmt.allocPrint(a, "{s}: {s}", .{ rest[0..last], rest[last + 1 ..] }));
    }
    return places.toOwnedSlice(a);
}

/// `changesInner`, but a failure of any kind (GitHub, git, the writer) is
/// logged and answers null: the notes publish without the section, and the
/// nightly is never failed by it.
fn changesFor(c: *Context, this_tag: []const u8, this_sha: []const u8, history: ?[]const u8) ?ChangesText {
    return changesInner(c, this_tag, this_sha, history) catch |err| {
        c.log.line("changes: no \"Changes since\" section ({t}); the notes publish without it", .{err});
        return null;
    };
}

fn isFullSha(s: []const u8) bool {
    if (s.len != 40) return false;
    for (s) |ch| if (!std.ascii.isHex(ch)) return false;
    return true;
}

/// How long before the commit that is built `commit` was made, in seconds; null where nobody can say: the clone has its own commit alone, so that one is fetched.
fn secondsBefore(c: *Context, commit: ?[]const u8) ?i64 {
    const other = commit orelse return null;
    c.exec(c.paths.repo, &.{ "git", "fetch", "--quiet", "--depth", "1", "origin", other }) catch return null;
    var at: [2]i64 = undefined;
    for (&at, [_][]const u8{ other, "HEAD" }) |*seconds, which|
        seconds.* = std.fmt.parseInt(i64, c.capture(c.paths.repo, &.{ "git", "log", "-1", "--format=%ct", which }) catch return null, 10) catch return null;
    return at[1] - at[0];
}

/// Whether `commit` is `head` or behind it, in the history at `dir`: a commit
/// that this history does not have is not.
fn hasCommit(c: *Context, dir: []const u8, commit: []const u8, head: []const u8) !bool {
    const result = try std.process.run(c.arena, c.io, .{ .argv = &.{ "git", "-C", dir, "merge-base", "--is-ancestor", commit, head } });
    return result.term.success();
}

fn changesInner(c: *Context, this_tag: []const u8, this_sha: []const u8, history: ?[]const u8) !?ChangesText {
    const a = c.arena;
    const listed = try c.capture(null, &.{ c.gh, "release", "list", "--repo", repo_slug, "--limit", "100", "--json", "tagName,publishedAt" });
    const Release = struct { tagName: []const u8, publishedAt: ?[]const u8 = null };
    const releases = try std.json.parseFromSliceLeaky([]const Release, a, listed, .{ .ignore_unknown_fields = true });
    var tags: std.ArrayList([]const u8) = .empty;
    var published: std.ArrayList(changes.Published) = .empty;
    for (releases) |r| {
        try tags.append(a, r.tagName);
        // No time: a draft, which nobody has seen.
        if (r.publishedAt) |at| if (changes.parseIso(at) catch null) |seconds| try published.append(a, .{ .tag = r.tagName, .at = seconds });
    }
    const nightly_before = changes.previousNightly(tags.items, this_tag) orelse {
        c.log.line("changes: no nightly before {s}: the notes carry no \"Changes since\" section", .{this_tag});
        return null;
    };
    const info_json = try c.capture(null, &.{ c.gh, "release", "view", nightly_before, "--repo", repo_slug, "--json", "createdAt,body" });
    const Info = struct { createdAt: []const u8, body: []const u8 = "" };
    const info = try std.json.parseFromSliceLeaky(Info, a, info_json, .{ .ignore_unknown_fields = true });
    // By its tag: a release that was made from a tag that was there says "main".
    const nightly_sha = try commitOfTag(c, nightly_before) orelse return error.NoSuchTag;
    if (!isFullSha(nightly_sha) or !isFullSha(this_sha)) return error.NotACommit;

    // The window's history: a bare, blob-less clone kept beside the assets,
    // as far back as the previous nightly's day (the nightly's own checkout
    // is one commit deep).
    const dir = history orelse dir: {
        const path = try std.fs.path.join(a, &.{ c.paths.assets, "changes-history" });
        if (Io.Dir.cwd().access(c.io, try std.fs.path.join(a, &.{ path, "HEAD" }), .{})) |_| {} else |_| {
            try c.exec(null, &.{ "git", "init", "--bare", "--quiet", path });
            try c.exec(path, &.{ "git", "remote", "add", "origin", repo_url });
        }
        const since = try changes.formatIso(a, try changes.parseIso(info.createdAt) - 3 * 86400);
        try c.exec(path, &.{ "git", "fetch", "--quiet", "--filter=blob:none", try std.fmt.allocPrint(a, "--shallow-since={s}", .{since}), "origin", this_sha });
        break :dir path;
    };
    // From a release that came out since the nightly before, when this nightly has its commit.
    var prev_tag = nightly_before;
    var prev_sha = nightly_sha;
    if (changes.releaseSince(published.items, nightly_before)) |release| {
        const at = try commitOfTag(c, release);
        if (at != null and try hasCommit(c, dir, at.?, this_sha)) {
            prev_tag = release;
            prev_sha = at.?;
        } else c.log.line("changes: {s} came out after {s}, and its commit is not in this nightly's history: the notes begin at the nightly", .{ release, nightly_before });
    }
    const prev_time = try changes.parseIso(try c.capture(null, &.{ "git", "-C", dir, "log", "-1", "--format=%cI", prev_sha }));
    const this_time = try changes.parseIso(try c.capture(null, &.{ "git", "-C", dir, "log", "-1", "--format=%cI", this_sha }));
    const range = try std.fmt.allocPrint(a, "{s}..{s}", .{ prev_sha, this_sha });
    const raw_log = try c.capture(null, &.{ "git", "-C", dir, "log", "--first-parent", "--reverse", changes.log_format, range });
    const commits = try changes.parseLog(a, raw_log);
    const issues_json = try c.capture(null, &.{ c.gh, "issue", "list", "--repo", repo_slug, "--state", "all", "--limit", "5000", "--json", "number,closedAt,title" });
    const issues = try changes.parseIssues(a, issues_json);
    var facts: changes.Facts = .{
        .prev_tag = prev_tag,
        .nightly_before = if (std.mem.eql(u8, prev_tag, nightly_before)) null else nightly_before,
        .prev_sha = prev_sha,
        .this_sha = this_sha,
        .commits = commits,
        .issues_closed = try changes.issuesClosed(a, commits, issues, prev_time, this_time),
        .prs = try changes.prsReferenced(a, commits),
    };
    c.log.line("changes: {s} -> {s}: {d} first-parent commits, {d} issues closed", .{ prev_tag, this_tag, commits.len, facts.issues_closed.len });

    // The notes come from the merges' own trailers (changes.zig, #589). The
    // written summary stays only for a window with none, facts alone when
    // there is no key or any guard fails.
    if (try changes.anyTrailers(a, commits)) {
        c.log.line("changes: the notes are the merges' Release-note trailers; no written summary is asked for", .{});
    } else if (c.env.get("OPENROUTER_API_KEY")) |key| {
        var curl: CurlTransport = .{ .c = c, .key = key };
        switch (changes.prose.generate(a, .{ .ctx = &curl, .post = CurlTransport.post }, facts, issues, changes.previousProse(info.body))) {
            .prose => |text| {
                facts.prose = text;
                c.log.line("changes: written summary accepted ({s}, {d} bytes)", .{ changes.prose.model, text.len });
            },
            .dropped => |why| c.log.line("changes: no written summary ({s}); the section carries its facts alone", .{why}),
        }
    } else c.log.line("changes: no OPENROUTER_API_KEY: the section carries its facts alone", .{});
    const rendered = try changes.render(a, repo_slug, facts);
    // A merge with no usable trailer is named here, in the log of the nightly, never silently flat.
    for (rendered.warnings) |warning| c.log.line("{s}", .{warning});
    if (rendered.warnings.len == 0) c.log.line("changes: every merge of the window carries its release note", .{});
    return .{
        .section = rendered.text,
        .pointer = try changes.libraryPointer(a, repo_slug, prev_tag, this_tag),
    };
}

/// One OpenRouter call through curl (already a tool of this release's
/// pipeline). The key reaches curl only through a mode-600 config file that
/// is deleted straight after: never a command line, never the log.
const CurlTransport = struct {
    c: *Context,
    key: []const u8,

    fn post(ctx: *anyopaque, a: Allocator, body: []const u8) anyerror![]const u8 {
        const self: *CurlTransport = @ptrCast(@alignCast(ctx));
        const c = self.c;
        for (self.key) |ch| if (ch < 0x21 or ch > 0x7e or ch == '"' or ch == '\\') return error.BadKey;
        const cfg = try std.fs.path.join(a, &.{ c.paths.assets, "prose-curl.cfg" });
        const req = try std.fs.path.join(a, &.{ c.paths.assets, "prose-request.json" });
        defer Io.Dir.cwd().deleteFile(c.io, cfg) catch {};
        defer Io.Dir.cwd().deleteFile(c.io, req) catch {};
        try Io.Dir.cwd().writeFile(c.io, .{ .sub_path = cfg, .data = "" });
        try c.exec(null, &.{ "chmod", "600", cfg });
        const config = try std.fmt.allocPrint(a, "url = \"{s}\"\nheader = \"Authorization: Bearer {s}\"\nheader = \"Content-Type: application/json\"\n", .{ changes.prose.endpoint, self.key });
        try Io.Dir.cwd().writeFile(c.io, .{ .sub_path = cfg, .data = config });
        try Io.Dir.cwd().writeFile(c.io, .{ .sub_path = req, .data = body });
        const timeout = try std.fmt.allocPrint(a, "{d}", .{changes.prose.timeout_seconds});
        return c.capture(null, &.{ "curl", "-sS", "--fail", "--max-time", timeout, "--config", cfg, "--data-binary", try std.fmt.allocPrint(a, "@{s}", .{req}) });
    }
};

/// `crane_release changes <this nightly tag> [--repo=<git dir>]`: the
/// section the nightly would put in that release's notes, printed (the
/// dry run of the notes; nothing is published or edited). The window runs
/// from the nightly before it, or a release since, to that release's commit.
/// `--commit=<full sha>`: of a nightly that is not made yet, at that commit.
///
/// `crane_release changes vX.Y.Z [--repo=<checkout>]`: what a release's notes
/// will say is new, from that checkout's CHANGELOG.md (the current directory's
/// without `--repo`), or what is missing there.
fn changesCommand(c: *Context, args: []const []const u8) !u8 {
    var tag: ?[]const u8 = null;
    var history: ?[]const u8 = null;
    var commit: ?[]const u8 = null;
    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--repo=")) history = arg["--repo=".len..] else if (std.mem.startsWith(u8, arg, "--commit=")) commit = arg["--commit=".len..] else if (!std.mem.startsWith(u8, arg, "-")) tag = arg else {
            c.log.line("crane_release: changes: {s}: unknown argument", .{arg});
            return 2;
        }
    }
    const this_tag = tag orelse {
        c.log.line("usage: crane_release changes <tag> [--repo=<git dir>] [--commit=<full sha>]", .{});
        return 2;
    };
    if (targets.channelOf(this_tag) == .release) {
        const dir = history orelse ".";
        const text = try releaseText(c, this_tag, dir, try c.capture(dir, &.{ "git", "ls-remote", "--tags", "origin" })) orelse return 1;
        try Io.File.stdout().writeStreamingAll(c.io, text.section);
        return 0;
    }
    const sha = commit orelse try commitOfTag(c, this_tag) orelse {
        c.log.line("crane_release changes {s}: no such tag: --commit=<full sha> says what it will be", .{this_tag});
        return 1;
    };
    const text = changesFor(c, this_tag, sha, history) orelse return 1;
    try Io.File.stdout().writeStreamingAll(c.io, text.section);
    return 0;
}

/// The commit that a tag of the repository names, or null when it has no such tag.
fn commitOfTag(c: *Context, tag: []const u8) !?[]const u8 {
    const listed = try c.capture(null, &.{ "git", "ls-remote", "--tags", repo_url, try std.fmt.allocPrint(c.arena, "refs/tags/{s}*", .{tag}) });
    return targets.tagCommit(listed, tag);
}

/// Which window queues this run holds: this host's (linux-1, the Linux
/// targets and the package check) and the macOS host's.
const Holds = struct { here: bool = false, mac: bool = false };

/// Hold one host's window queue (tools/release/nightly_hold.zig). A queue
/// that cannot be held - no keeper there, the host unreachable - never stops
/// the nightly: an ALERT says a window may start in front of its builds
/// there.
fn holdQueue(c: *Context, tag: []const u8, held: *bool, where: nightly_hold.Where) void {
    const args = nightly_hold.holdArgs(c.arena, tag, c.dry_run) catch return;
    if (c.keeper(where, args)) |_| {
        held.* = true;
    } else |err| switch (where) {
        .here => c.alert(std.fmt.allocPrint(c.arena, "{s}: could not hold this host's window queue ({t}): a window may start in front of the nightly's builds here", .{ tag, err }) catch return),
        .host => |h| c.alert(std.fmt.allocPrint(c.arena, "{s}: could not hold {s}'s window queue ({t}): a window may start there in front of the macOS targets", .{ tag, h, err }) catch return),
    }
}

/// Give one window queue back, once (`held` is cleared either way: a
/// failed release lapses at the hold's lease, and the keeper says so).
fn releaseQueue(c: *Context, held: *bool, where: nightly_hold.Where, note: []const u8) void {
    if (!held.*) return;
    held.* = false;
    c.keeper(where, &nightly_hold.unholdArgs(note, c.dry_run)) catch {};
}

fn releaseQueues(c: *Context, holds: *Holds, note: []const u8) void {
    releaseQueue(c, &holds.here, .here, note);
    releaseQueue(c, &holds.mac, .{ .host = c.mac_host }, note);
}

/// `nightly-hold`: the unit's first step, before the fetch and the tool's
/// own build (12-05's first wait was that build's slot). It holds this
/// host's window queue - the macOS host's is held when its part begins
/// (queue 261; `nightly_hold.hold_mac_at_start`); it always exits 0
/// (the unit runs it with `-`), an ALERT naming a queue it could not hold.
fn nightlyHold(c: *Context) !u8 {
    const tag = try tonightTag(c);
    c.log.line("nightly-hold: {s}: holding the window queue of this host{s} for {d} min at most", .{ tag, if (nightly_hold.hold_mac_at_start) " and the macOS host's" else "", nightly_hold.lease_minutes });
    var holds: Holds = .{};
    holdQueue(c, tag, &holds.here, .here);
    if (nightly_hold.hold_mac_at_start) holdQueue(c, tag, &holds.mac, .{ .host = c.mac_host });
    return 0;
}

/// This run's log: the newest file in the logs directory, unless it is
/// older than a hold's lease (then this run wrote none).
fn newestLog(c: *Context) ?nightly_hold.LogSeen {
    const io = c.io;
    var dir = Io.Dir.cwd().openDir(io, c.paths.logs, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var best: ?[]const u8 = null;
    var best_ns: i96 = 0;
    var it = dir.iterate();
    while (it.next(io) catch return null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".log")) continue;
        const stat = dir.statFile(io, entry.name, .{}) catch continue;
        if (best == null or stat.mtime.nanoseconds > best_ns) {
            best = c.arena.dupe(u8, entry.name) catch return null;
            best_ns = stat.mtime.nanoseconds;
        }
    }
    const name = best orelse return null;
    const age_s = nowSeconds(io) - @as(i64, @intCast(@divFloor(best_ns, std.time.ns_per_s)));
    if (age_s > @as(i64, nightly_hold.lease_minutes) * 60) return null;
    const text = dir.readFileAlloc(io, name, c.arena, .limited(16 << 20)) catch return null;
    return .{ .text = text, .path_from_home = std.fmt.allocPrint(c.arena, "crane-release-assets/logs/{s}", .{name}) catch return null };
}

/// `nightly-end`: the unit's ExecStopPost, after every end systemd sees.
/// The one line first (a note when it published, an ALERT otherwise), then
/// both window queues back (idempotent: `nightly` gave them back already
/// unless it was killed).
fn nightlyEnd(c: *Context) !u8 {
    const ending = nightly_hold.Ending.fromEnv(c.env);
    const seen = newestLog(c);
    const line = try nightly_hold.outcome(c.arena, ending, seen);
    c.log.line("nightly-end: {s}{s}", .{ if (line.alert) "ALERT: " else "", line.text });
    if (line.alert) c.alert(line.text) else c.keeper(.here, &nightly_hold.noteArgs(line.text)) catch {};
    const tag = if (seen) |s| nightly_hold.tagOf(s.text) orelse "the nightly" else "the nightly";
    const note = try std.fmt.allocPrint(c.arena, "{s} ended: systemd result {s}", .{ tag, ending.service_result orelse "unknown" });
    var holds: Holds = .{ .here = true, .mac = true };
    releaseQueues(c, &holds, note);
    // A run that was ended has not done it: no tag without a release, but for
    // a night whose files are finished.
    if (retention.isNightlyTag(tag)) {
        const files = try std.fs.path.join(c.arena, &.{ c.paths.builds, tag, "NOTES.md" });
        const finished = if (Io.Dir.cwd().access(c.io, files, .{})) |_| true else |_| false;
        var buffer: [64]u8 = undefined;
        var night: Night = .{ .c = c, .tags = &.{ tag, try retention.seriesTag(&buffer, .lib, tag) }, .commit = "", .finished = finished };
        night.end();
    }
    return 0;
}

/// `key=value` lines: the value of `key`.
fn field(record: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        if (line.len > key.len and std.mem.startsWith(u8, line, key) and line[key.len] == '=') return line[key.len + 1 ..];
    }
    return null;
}

/// The pinned Zig on a macOS build host, as its shell names it.
const mac_zig = "$HOME/crane-toolchains/zig-0.17.1/bin/zig";

/// A dry run's macOS host (nightly_hold.chooseMac): each host of `list`
/// probed over ssh (nightly_hold.macProbeScript), every answer logged, the
/// choice returned; error.NoMacHost when none can take the dry run.
fn chooseDryRunMac(c: *Context, list: []const u8) ![]const u8 {
    const hosts = try nightly_hold.macCandidates(c.arena, list);
    if (hosts.len == 0) return error.NoMacHost;
    const script = try nightly_hold.macProbeScript(c.arena, c.paths.root_dir, mac_zig, engine_version);
    const command = try remote_shell.bashCommand(c.arena, script);
    const probes = try c.arena.alloc(nightly_hold.MacProbe, hosts.len);
    for (hosts, probes) |h, *p| {
        const out: []const u8 = if (std.process.run(c.arena, c.io, .{ .argv = &.{ "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", h, command } })) |r| r.stdout else |_| "";
        p.* = nightly_hold.parseMacProbe(h, out);
    }
    c.log.line("dry run: the macOS hosts ({s}): {s}", .{ nightly_hold.mac_hosts_env, try nightly_hold.macSummary(c.arena, probes) });
    const host = nightly_hold.chooseMac(probes, c.mac_host) orelse return error.NoMacHost;
    c.log.line("dry run: the macOS targets build on {s}; its window queue is held from the start of its part, as the nightly's is", .{host});
    return host;
}

/// A release's signing host, CRANE_MAC_HOST, asked before anything builds
/// (GitHub #494: the 0.1 release dry run, 2026-12-15, failed its
/// macos-x86_64 target minutes in on a host with no Rosetta 2). One ssh
/// call runs the base probe every dry-run Mac answers
/// (nightly_hold.macProbeScript) and the signing checks
/// (signing.hostProbeScript); each problem is logged, and any refuses the
/// release (error.SigningHost). Only verdicts are logged: no identity, no
/// path of the host's beyond the release's own, nothing secret.
fn checkSigningHost(c: *Context) !void {
    const base = try nightly_hold.macProbeScript(c.arena, c.paths.root_dir, mac_zig, engine_version);
    const script = try std.mem.concat(c.arena, u8, &.{ base, try signing.hostProbeScript(c.arena) });
    const command = try remote_shell.bashCommand(c.arena, script);
    const out: []const u8 = if (std.process.run(c.arena, c.io, .{ .argv = &.{ "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", c.mac_host, command } })) |r| r.stdout else |_| "";
    var problems: std.ArrayList([]const u8) = .empty;
    if (try nightly_hold.releaseMacProblem(c.arena, nightly_hold.parseMacProbe(c.mac_host, out))) |p| try problems.append(c.arena, p);
    try problems.appendSlice(c.arena, try signing.hostProblems(c.arena, try signing.parseHostProbe(c.arena, out)));
    if (problems.items.len == 0) {
        c.log.line("signing host {s}: ready - the release root, the pinned Zig, the DSN, both macOS V8 archives, a C compiler, Rosetta 2, the release keychain with one valid Developer ID Application identity, the notarytool profile answering", .{c.mac_host});
        return;
    }
    for (problems.items) |p| c.log.line("signing host {s}: {s}", .{ c.mac_host, p });
    return error.SigningHost;
}

/// The macOS targets are built on the macOS host, by this tool built there
/// from the same commit (or from `--tool`'s), and their assets copied back.
/// There, too, each build holds a pool build slot: the tool's own build under
/// the previous build of the tool (`slot-exec`, run from a copy so the build
/// can replace it), then `build-target`, which takes one for each of its own
/// and gives the host's window queue back when the last of them is over.
/// Answers how many of the targets failed.
fn buildOnMac(m: *MacWork) !usize {
    const c = m.c;
    const a = c.arena;
    var names: std.ArrayList(u8) = .empty;
    for (m.targets, 0..) |t, i| try names.print(a, "{s}{s}", .{ if (i == 0) "" else ",", t.name });
    // A release signs there, two programs at the same time: the keychain is
    // locked again when both are done.
    const at_end = if (targets.channelOf(m.tag) == .release) "; " ++ signing.lock_command else "";
    const script = try std.fmt.allocPrint(a,
        \\set -e
        \\export CRANE_RELEASE_ROOT={s}
        \\R="$CRANE_RELEASE_ROOT/src"
        \\test -d "$CRANE_RELEASE_ROOT" || {{ echo "no $CRANE_RELEASE_ROOT: create it once with sudo install -d -o $(id -un) $CRANE_RELEASE_ROOT" >&2; exit 1; }}
        \\[ -d "$R/.git" ] || git clone --depth 1 {s} "$R"
        \\git -C "$R" fetch --depth 1 origin {s}
        \\git -C "$R" reset --hard FETCH_HEAD
        \\mkdir -p "$HOME/crane-release-assets/dist" "$HOME/crane-release-assets/caches/release-tool"
        \\rm -f "$HOME/crane-release-assets/dist/"crane-* "$HOME/crane-release-assets/dist/"libcrane-*
        \\cd "$R"
        \\T="$HOME/crane-release-assets/tool/bin/crane_release"
        \\S="$HOME/crane-release-assets/crane_release-slot"
        \\trap 'rm -f "$S"{s}' EXIT
        \\C="$HOME/crane-release-assets/caches/release-tool"; P="$HOME/crane-release-assets/tool"
        \\if [ -x "$T" ]; then cp "$T" "$S"; "$S" slot-exec --name=release-tool -- {s} build release-tool -j2 --cache-dir "$C" --prefix "$P"
        \\else {s} build release-tool -j2 --cache-dir "$C" --prefix "$P"; fi
        \\git -C "$R" fetch --depth 1 origin {s}
        \\git -C "$R" reset --hard FETCH_HEAD
        \\test "$(git -C "$R" rev-parse HEAD)" = {s}
        \\CRANE_RELEASE_ZIG={s} "$T" build-target {s} --tag={s} --sha={s} --out="$HOME/crane-release-assets/dist" --hold{s}
    , .{ c.paths.root_dir, repo_url, m.tool_sha, at_end, mac_zig, mac_zig, m.full_sha, m.full_sha, mac_zig, names.items, m.tag, m.short_sha, if (c.dry_run) " --dry-run" else "" });
    c.log.line("{s} at {s}, by the tool of {s}", .{ names.items, m.full_sha, m.tool_sha });
    // Under bash, whatever the macOS host's login shell is: zsh's NOMATCH
    // stopped this script on an empty dist (tools/release/remote.zig). What
    // it writes comes as it is written, a failed build's log in one piece.
    var lines: MacLines = .{ .log = c.log };
    const term = try output.relay(c.gpa, c.io, &.{ "ssh", "-o", "BatchMode=yes", "-o", "ServerAliveInterval=30", c.mac_host, try remote_shell.bashCommand(a, script) }, &lines);
    if (!term.success()) c.log.line("build-target {f}", .{term});
    var failed: usize = 0;
    for (m.targets) |t| copyFromMac(c, t, m.tag, m.staging) catch |err| {
        c.log.line("{s}: FAILED on {s}: {t}", .{ t.name, c.mac_host, err });
        failed += 1;
    };
    if (failed != 0 or !term.success()) return @max(failed, 1);
    // The macOS host keeps no assets: they live on linux-1 (and GitHub). Of a
    // part that failed everything stays, for whoever reads why - a smoke's
    // output, a trace that the log names - and the next run takes it away
    // before it begins.
    c.exec(null, &.{ "ssh", "-o", "BatchMode=yes", c.mac_host, try remote_shell.bashCommand(a, "rm -f \"$HOME/crane-release-assets/dist/\"crane-* \"$HOME/crane-release-assets/dist/\"libcrane-*") }) catch {};
    return 0;
}

/// What the macOS host writes: the tool's lines have their time and their
/// target already; git's and the compiler's get the host's name.
const MacLines = struct {
    log: *const Log,

    pub fn piece(l: *MacLines, text: []const u8) void {
        if (std.mem.startsWith(u8, text, "[")) l.log.raw(text) else l.log.wrote(text);
    }
};

/// One target's assets from the macOS host. Its record is the first: a target
/// that failed over there has none.
fn copyFromMac(c: *Context, t: targets.Target, tag: []const u8, staging: []const u8) !void {
    var assets: std.ArrayList([]const u8) = .empty;
    inline for (.{ "crane-{s}-{s}.info", "crane-{s}-{s}.tar.gz", "crane-{s}-{s}-symbols.tar.gz", "libcrane-{s}-{s}.tar.gz" }) |pattern| try assets.append(c.arena, try std.fmt.allocPrint(c.arena, pattern, .{ tag, t.name }));
    // A release's notarization log, an asset of its release.
    if (signing.required(targets.channelOf(tag) orelse .nightly, true)) try assets.append(c.arena, try notaryLogName(c.arena, tag, t.name));
    for (assets.items) |name| try c.exec(null, &.{ "scp", "-q", "-o", "BatchMode=yes", try std.fmt.allocPrint(c.arena, "{s}:crane-release-assets/dist/{s}", .{ c.mac_host, name }), try std.fs.path.join(c.arena, &.{ staging, name }) });
}

/// The DSN the published builds' opt-in crash reports go to (GitHub #129):
/// CRANE_SENTRY_DSN, else ~/crane-release-assets/sentry-dsn (its first line);
/// empty when neither is there.
fn crashReportDsn(c: *Context) ![]const u8 {
    if (c.env.get("CRANE_SENTRY_DSN")) |value| return std.mem.trim(u8, value, " \t\r\n");
    const path = try std.fs.path.join(c.arena, &.{ c.paths.assets, "sentry-dsn" });
    const bytes = Io.Dir.cwd().readFileAlloc(c.io, path, c.arena, .limited(4096)) catch |err| switch (err) {
        error.FileNotFound => return "",
        else => return err,
    };
    const line = bytes[0 .. std.mem.indexOfScalar(u8, bytes, '\n') orelse bytes.len];
    return std.mem.trim(u8, line, " \t\r");
}

/// A Zig cache only grows: one over the cap is deleted whole before a build
/// that uses it (tools/release/retention.zig).
fn cacheUnderCap(c: *Context, name: []const u8, path: []const u8) !void {
    const kept = try retention.keepUnderCap(c.arena, c.io, path, retention.cache_cap_bytes);
    if (kept.emptied) {
        c.log.line("{s}: its Zig cache was {d} MB, over the {d} MB cap: deleted whole (the build fills it again)", .{ name, kept.size >> 20, retention.cache_cap_bytes >> 20 });
    } else c.log.line("{s}: Zig cache {s}, {d} MB", .{ name, path, kept.size >> 20 });
}

/// `slot-exec --name=<holder> -- <command...>`: the command, holding a pool
/// build slot on this host (or the one this run inherits); the command sees
/// CRANE_POOL_SLOT, so a build inside it takes no second slot. Its exit
/// status is the command's.
fn slotExec(c: *Context, args: []const []const u8) !u8 {
    var name: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--")) break;
        if (std.mem.startsWith(u8, args[i], "--name=")) name = args[i]["--name=".len..] else {
            c.log.line("crane_release: slot-exec: {s}: unknown argument", .{args[i]});
            return 2;
        }
    }
    if (name == null or i + 1 >= args.len) {
        c.log.line("crane_release: slot-exec needs --name=<holder> -- <command...>", .{});
        return 2;
    }
    const argv = args[i + 1 ..];
    const held = try c.slot(name.?);
    defer c.releaseSlot(held);
    var env = try c.env.clone(c.arena);
    if (held.slot) |n| try env.put(pool_slot.env_slot, try std.fmt.allocPrint(c.arena, "{d}", .{n}));
    var child = try std.process.spawn(c.io, .{ .argv = argv, .environ_map = &env });
    const term = try child.wait(c.io);
    return switch (term) {
        .exited => |code| code,
        else => 1,
    };
}

/// `ci-hook started|completed`: the GitHub Actions runner's job hooks
/// (ACTIONS_RUNNER_HOOK_JOB_STARTED / _COMPLETED in ~/actions-runner/.env,
/// written by install-runner). Every job on the runner holds a pool build
/// slot for its whole length - the reserved CI slot, ~/crane-slots/ci
/// (pool_slot.zig, queue 282) - whatever its workflow defines: GitHub runs a
/// workflow as the run's commit defines it, so a re-run of a run queued
/// before the workflow took a slot would otherwise run unslotted (main's
/// ruling, 2026-11-28). The holder is the job's Runner.Worker, which lives
/// exactly as long as the job: a killed runner leaves a dead holder, which
/// the next claim reclaims. The job's steps find the slot by its holder's
/// name, `ci-<GITHUB_RUN_ID>` (pool_slot.inherited, and the workflow's own
/// claim step), and CRANE_POOL_SLOT goes into GITHUB_ENV where the runner
/// gives the hook one.
fn ciHook(c: *Context, phase: []const u8) !u8 {
    const run_id = c.env.get(pool_slot.env_run) orelse {
        c.log.line("ci-hook: GITHUB_RUN_ID is not set: not a job's hook", .{});
        return 2;
    };
    const name = try pool_slot.ciName(c.arena, run_id);
    const host: pool_slot.Host = .{ .home = c.paths.home };
    const worker = try pool_slot.runnerWorkerPid(c.arena, c.io, pool_slot.ownPid()) orelse {
        c.log.line("ci-hook: no Runner.Worker among this process's ancestors: not run by the runner", .{});
        return 1;
    };
    if (std.mem.eql(u8, phase, "started")) {
        // Run as the job's first step after the hook: the hook's slot is
        // this job's already; a second would nest (main, 12:43 PM ET).
        const slot = if (try pool_slot.liveSlotNamed(c.arena, c.io, host, name)) |n| held: {
            c.log.line("ci-hook: the runner's job hook holds build slot {s} for {s} already: taking none", .{ try pool_slot.slotName(c.arena, n), name });
            break :held n;
        } else (try pool_slot.claimAs(c.arena, c.io, host, c.env, name, worker, c.log)).slot orelse return 0;
        // The reserved CI slot is `ci` (queue 282): CRANE_POOL_SLOT=ci.
        const slot_name = try pool_slot.slotName(c.arena, slot);
        for ([_][]const u8{ "GITHUB_ENV", "GITHUB_OUTPUT" }) |file| if (c.env.get(file)) |path| {
            const line = if (std.mem.eql(u8, file, "GITHUB_ENV")) try std.fmt.allocPrint(c.arena, "{s}={s}\n", .{ pool_slot.env_slot, slot_name }) else try std.fmt.allocPrint(c.arena, "slot={s}\n", .{slot_name});
            appendFile(c.io, path, line) catch |err| c.log.line("ci-hook: {s}: {t}; the job finds its slot by the holder's name", .{ file, err });
        };
        return 0;
    }
    if (std.mem.eql(u8, phase, "completed")) {
        const held = try pool_slot.heldBy(c.arena, c.io, host, name, worker) orelse {
            c.log.line("ci-hook: {s} holds no build slot here", .{name});
            return 0;
        };
        pool_slot.release(c.arena, c.io, host, held, c.log);
        return 0;
    }
    c.log.line("crane_release: ci-hook started|completed", .{});
    return 2;
}

fn appendFile(io: Io, path: []const u8, text: []const u8) !void {
    var file = try Io.Dir.cwd().createFile(io, path, .{ .truncate = false });
    defer file.close(io);
    try file.writePositionalAll(io, text, try file.length(io));
}

/// The job hooks: this tool's own copy beside them (a later build of the
/// tool replacing ~/crane-release-assets/tool never changes a hook
/// mid-job), the two scripts the runner runs, and their names in the
/// runner's .env (read when run.sh starts).
fn installHooks(c: *Context, dir: []const u8) !void {
    const io = c.io;
    const a = c.arena;
    const hooks = try std.fs.path.join(a, &.{ dir, "hooks" });
    const tool = try std.fs.path.join(a, &.{ hooks, "crane_release" });
    const started = try std.fs.path.join(a, &.{ hooks, "job-started.sh" });
    const completed = try std.fs.path.join(a, &.{ hooks, "job-completed.sh" });
    c.log.line("install-runner: job hooks {s} and {s}, running {s}", .{ started, completed, tool });
    if (c.dry_run) return;
    try Io.Dir.cwd().createDirPath(io, hooks);
    const self = try std.process.executablePathAlloc(io, a);
    try Io.Dir.cwd().copyFile(self, Io.Dir.cwd(), tool, io, .{});
    for ([_][2][]const u8{ .{ started, "started" }, .{ completed, "completed" } }) |hook| {
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = hook[0], .data = try std.fmt.allocPrint(a,
            \\#!/bin/bash
            \\# The runner's job-{s} hook, written by crane_release install-runner
            \\# (tools/release/main.zig, ci-hook): every job holds a pool build slot.
            \\exec "{s}" ci-hook {s}
            \\
        , .{ hook[1], tool, hook[1] }) });
    }
    try c.exec(null, &.{ "chmod", "755", tool, started, completed });
    // The runner's .env: our two names, the rest as config.sh wrote it.
    const env_path = try std.fs.path.join(a, &.{ dir, ".env" });
    const old = Io.Dir.cwd().readFileAlloc(io, env_path, a, .limited(1 << 20)) catch "";
    var text: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, old, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or std.mem.startsWith(u8, line, "ACTIONS_RUNNER_HOOK_JOB_")) continue;
        try text.print(a, "{s}\n", .{line});
    }
    try text.print(a, "ACTIONS_RUNNER_HOOK_JOB_STARTED={s}\nACTIONS_RUNNER_HOOK_JOB_COMPLETED={s}\n", .{ started, completed });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = env_path, .data = text.items });
}

/// `build-target`: targets of this host, side by side as its memory allows:
/// see the file's comment. `hold`: it holds the host's window queue from here
/// to the end of the last build.
fn buildTargets(c: *Context, list: []const targets.Target, repo: []const u8, tag: []const u8, short_sha: []const u8, out: []const u8, hold: bool) !u8 {
    const tree = try Io.Dir.cwd().realPathFileAlloc(c.io, repo, c.arena);
    try prepareRoot(c, tree);
    try Io.Dir.cwd().createDirPath(c.io, out);
    var holds: Holds = .{};
    var host: HostWork = try .init(c, .{
        .targets = list,
        .repo = tree,
        .tag = tag,
        .short_sha = short_sha,
        .out = out,
        .held = if (hold) &holds.here else null,
    });
    const failed = host.unready + phases.runHost(c.io, host.runner(), host.builds);
    return if (failed == 0) 0 else 1;
}

/// One target on the host that builds it: where its files go, and what its two
/// builds are told.
const TargetWork = struct {
    t: targets.Target,
    repo: []const u8,
    tag: []const u8,
    short_sha: []const u8,
    out: []const u8,
    channel: Channel,
    engine_dir: []const u8,
    cache: []const u8,
    /// What its builds install, in a directory of its own: another target's
    /// are made at the same time.
    zig_out: []const u8,
    /// `zig build`'s arguments after the step.
    args: []const []const u8,
};

/// Before either of a target's builds: its cache, its directories and its
/// arguments.
fn prepareTarget(c: *Context, t: targets.Target, what: HostWork.What) !TargetWork {
    const io = c.io;
    const a = c.arena;
    const cache = try std.fs.path.join(a, &.{ c.paths.caches, t.name });
    try cacheUnderCap(c, t.name, cache);
    var engine_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const engine_dir = try a.dupe(u8, try targets.engineDir(&engine_buffer, c.paths.engine_root, t));
    const zig_out = try std.fs.path.join(a, &.{ what.repo, "zig-out", t.name });

    // The tag says the channel: a nightly's binary is crane-nightly
    // (tools/crane_channel.zig), a release's crane. A release builds only the
    // tree whose build.zig.zon names its version. The build is told the
    // full commit (CDP's Browser.getVersion revision states it; the version
    // line shows nine digits).
    const channel = targets.channelOf(what.tag) orelse {
        c.log.line("{s}: {s} is neither a release's tag (vX.Y.Z) nor a nightly's", .{ t.name, what.tag });
        return error.NotAReleaseTag;
    };
    const full_sha = try c.capture(what.repo, &.{ "git", "rev-parse", "HEAD" });
    const version = switch (channel) {
        .nightly => targets.versionOf(.nightly, what.tag),
        .release => targets.releaseVersion(what.tag, try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ what.repo, "build.zig.zon" }), a, .limited(1 << 20))) catch |err| {
            c.log.line("{s}: build.zig.zon does not say {s} ({t})", .{ t.name, what.tag, err });
            return err;
        },
    };
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(a, try targets.zigArgs(a, t, engine_dir, channel, version, full_sha));
    const dsn = try crashReportDsn(c);
    if (dsn.len != 0) try args.append(a, try std.fmt.allocPrint(a, "-Dcrash-report-dsn={s}", .{dsn})) else c.log.line("{s}: no crash-report DSN (CRANE_SENTRY_DSN or {s}/sentry-dsn): this build never sends crash reports", .{ t.name, c.paths.assets });
    return .{
        .t = t,
        .repo = what.repo,
        .tag = what.tag,
        .short_sha = what.short_sha,
        .out = what.out,
        .channel = channel,
        .engine_dir = engine_dir,
        .cache = cache,
        .zig_out = zig_out,
        .args = args.items,
    };
}

/// A target's program or its library: one `zig build`, in a pool build slot of
/// its own. The two share the target's cache, in which the one waits for what
/// the other is making. Answers what its processes held together, in MB.
fn makePart(c: *Context, w: *const TargetWork, part: phases.Part, pid: *std.atomic.Value(i64)) !u64 {
    const a = c.arena;
    const step = switch (part) {
        .program => "crane-release",
        .library => "crane-lib-release",
        .package_check => unreachable,
    };
    const held = try c.slot(try std.fmt.allocPrint(a, "release-{s}-{t}", .{ w.t.name, part }));
    defer c.releaseSlot(held);
    var env: std.ArrayList([]const u8) = .empty;
    // Every zig it runs uses the root's lib directory and global cache
    // (targets.Root), through the pool's zig shim (-j budget, QoS).
    try env.appendSlice(a, try c.paths.root.zigEnv(a));
    // Under qemu-user the target's C library comes from QEMU_LD_PREFIX:
    // with qemu registered in binfmt_misc the kernel starts a foreign
    // program itself, and the build runner's own `qemu -L` (-fqemu
    // --libc-runtimes) is never used ("qemu-aarch64: Could not open
    // '/lib/ld-linux-aarch64.so.1'", linux-1 2026-11-27).
    if (w.t.run == .qemu) try env.append(a, try std.fmt.allocPrint(a, "QEMU_LD_PREFIX={s}", .{try w.t.qemuLdPrefix(a)}));
    // The program's build runs the generator of the engine's startup data once more, whatever its cache has: `finishTarget` compares.
    try Io.Dir.cwd().createDirPath(c.io, w.zig_out);
    const startup_again: []const []const u8 = if (part == .program) &.{ "snapshot-generator", "--", try startupAgainPath(a, w.zig_out) } else &.{};
    const build = try c.zigIn(w.repo, env.items, try std.mem.concat(a, []const u8, &.{ &.{ "build", step, "-j2", "--cache-dir", w.cache, "--prefix", w.zig_out }, w.args, startup_again }));
    return c.make(build.cwd, build.argv, try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}-{t}.build.log", .{ w.out, w.tag, w.t.name, part }), pid);
}

/// Where a target's build writes the engine's startup data a second time.
fn startupAgainPath(a: std.mem.Allocator, zig_out: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ zig_out, "startup-data-again.bin" });
}

/// What is left of a target when its program and its library are made: the
/// checks, the smoke, the assets and theirs. No build, and so no hold.
fn finishTarget(c: *Context, w: *const TargetWork) !void {
    const io = c.io;
    const a = c.arena;
    const t = w.t;
    const repo = w.repo;
    const tag = w.tag;
    const short_sha = w.short_sha;
    const out = w.out;
    const channel = w.channel;
    const engine_dir = w.engine_dir;
    const zig_out = w.zig_out;

    // What was built is the release build, by its own modes file.
    const modes_path = try std.fs.path.join(a, &.{ zig_out, "bin", try std.fmt.allocPrint(a, "{s}.modes", .{channel.binaryName()}) });
    const modes = try Io.Dir.cwd().readFileAlloc(io, modes_path, a, .limited(1 << 16));
    if (targets.modesProblem(modes)) |problem| {
        c.log.line("{s}: {s}: {s}: {s}", .{ t.name, modes_path, problem, std.mem.trim(u8, modes, "\n") });
        return error.NotTheReleaseBuild;
    }

    // The shipped program carries no debug information (queue 268,
    // [ruling infra1-6] Q3): it goes to the symbols asset, and to Sentry.
    try stripBinary(c, t, zig_out, channel);

    // What the binary loads, and its floors.
    const binary = try std.fs.path.join(a, &.{ zig_out, "bin", channel.binaryName() });
    const bytes = try Io.Dir.cwd().readFileAlloc(io, binary, a, .limited(4 << 30));
    const linked = try linkage.read(a, bytes);
    var summary_text: Io.Writer.Allocating = .init(a);
    try linkage.summary(linked, &summary_text.writer);
    c.log.line("{s}: {s}", .{ t.name, std.mem.trim(u8, summary_text.written(), "\n") });
    var problems_text: Io.Writer.Allocating = .init(a);
    const floors: linkage.Floors = .{
        .glibc = if (t.glibcFloor()) |f| linkage.parseVersion(f) else null,
        .macos = if (t.macosFloor()) |f| linkage.parseVersion(f) else null,
    };
    if (try linkage.check(linked, floors, &problems_text.writer) != 0) {
        c.log.line("{s}: {s}", .{ t.name, problems_text.written() });
        return error.Linkage;
    }

    // The engine's startup data that it starts from, and that the library's users start from, is what the generator writes again.
    const startup_again = try startupAgainPath(a, zig_out);
    const anew = try Io.Dir.cwd().readFileAlloc(io, startup_again, a, .limited(1 << 30));
    const library = try std.fs.path.join(a, &.{ zig_out, "lib", "libcrane.a" });
    for ([_][]const u8{ binary, library }, [_][]const u8{ bytes, try Io.Dir.cwd().readFileAlloc(io, library, a, .limited(4 << 30)) }) |path, held| {
        const problem = release_checks.startupDataProblem(held, anew) orelse continue;
        c.log.line("{s}: {s}: {s} (made again: {s})", .{ t.name, path, problem, startup_again });
        return error.StartupData;
    }
    c.log.line("{s}: the program and the library hold the startup data that the generator writes again ({d} bytes)", .{ t.name, anew.len });

    // Run it, as the user would: here, under Rosetta, or under qemu-user.
    const log_path = try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}.smoke.log", .{ out, tag, t.name });
    var ran: notes_text.Smoke = .not_run;
    // A release's macOS program is signed and notarized after its smoke,
    // then smoke-run again as signed ([ruling rel01-3], rel01-4).
    var signed = false;
    switch (t.run) {
        .native, .rosetta => {
            const result = try smoke.run(c.gpa, io, &.{}, binary, log_path);
            defer result.deinit(c.gpa);
            c.log.line("{s}: smoke: {s}; banner: {s}", .{ t.name, try smoke.words(a, result), result.banner });
            if (!result.passed()) return error.Smoke;
            try crashSmoke(c, t, &.{}, binary, try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}.crash", .{ out, tag, t.name }));
            try smokeHotCheck(c, io, t.name, &.{}, binary, log_path);
            ran = if (t.run == .native) .native else .rosetta;
            if (signing.required(channel, t.builder == .macos)) {
                try signAndNotarize(c, t, repo, binary, try std.fs.path.join(a, &.{ out, try notaryLogName(a, tag, t.name) }));
                const again = try smoke.run(c.gpa, io, &.{}, binary, try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}.signed-smoke.log", .{ out, tag, t.name }));
                defer again.deinit(c.gpa);
                c.log.line("{s}: smoke of the signed program: {s}", .{ t.name, try smoke.words(a, again) });
                if (!again.passed()) return error.Smoke;
                try crashSmoke(c, t, &.{}, binary, try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}.signed-crash", .{ out, tag, t.name }));
                signed = true;
            }
        },
        .qemu => {
            const libc = try t.qemuLdPrefix(a);
            if (Io.Dir.cwd().access(io, libc, .{})) |_| {
                const result = try smoke.run(c.gpa, io, &.{ "qemu-aarch64", "-L", libc }, binary, log_path);
                defer result.deinit(c.gpa);
                c.log.line("{s}: smoke under qemu-aarch64: {s}", .{ t.name, try smoke.words(a, result) });
                if (!result.passed()) return error.Smoke;
                try crashSmoke(c, t, &.{ "qemu-aarch64", "-L", libc }, binary, try std.fmt.allocPrint(a, "{s}/crane-{s}-{s}.crash", .{ out, tag, t.name }));
                try smokeHotCheck(c, io, t.name, &.{ "qemu-aarch64", "-L", libc }, binary, log_path);
                ran = .qemu;
            } else |_| {
                c.log.line("{s}: NOT RUN: no {s} (Ubuntu's libc6-arm64-cross) for qemu-aarch64", .{ t.name, libc });
                ran = .not_run;
            }
        },
    }

    // The asset.
    const name = try std.fmt.allocPrint(a, "crane-{s}-{s}", .{ tag, t.name });
    const asked = try c.zigIn(repo, &.{}, &.{"version"});
    const zig_version = c.capture(asked.cwd, asked.argv) catch "?";
    const provenance = Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ engine_dir, "PROVENANCE" }), a, .limited(64 << 10)) catch "";
    // Only "V8 <tag> (<commit>)": the first line also names the host that built V8.
    const engine_line = notes_text.v8Line(provenance);
    var floor_text: []const u8 = "";
    if (t.glibcFloor()) |f| floor_text = try std.fmt.allocPrint(a, "glibc {s}+", .{f});
    if (t.macosFloor()) |f| floor_text = try std.fmt.allocPrint(a, "macOS {s}+", .{f});
    // A release refuses a macOS program that is not signed and notarized.
    signing.gate(channel, t.builder == .macos, signed) catch |err| {
        c.log.line("{s}: a release's macOS program must be signed and notarized, and this one is not: nothing is packaged", .{t.name});
        return err;
    };
    // Run under an emulator: the builder is another architecture.
    const cross = t.run != .native;
    // What its optimizer had of the counted profile, by the build's report. An
    // old one stops nothing ([ruling rel805-18]): it is said here and in the notes.
    const counted = Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ zig_out, "bin", try std.fmt.allocPrint(a, "{s}.counted", .{channel.binaryName()}) }), a, .limited(1 << 16)) catch "no report of its counted profile\n";
    c.log.line("{s}: {s}", .{ t.name, try notes_text.countedLine(a, counted, secondsBefore(c, notes_text.countedAt(counted))) });
    const summary_line = try std.fmt.allocPrint(a, "{s}{s}{s}", .{
        try notes_text.summaryLine(a, cross, floor_text, ran),
        if (signed) "; signed (Developer ID) and notarized" else "",
        try notes_text.countedText(a, counted),
    });
    const build_info = try notes_text.buildInfo(a, .{
        .target = t.name,
        .tag = tag,
        .commit = short_sha,
        .zig = zig_version,
        .v8 = engine_line,
        .floor = floor_text,
        .linkage = std.mem.trim(u8, summary_text.written(), "\n"),
        .smoke = ran,
        .summary = summary_line,
    });
    // The record has its name when everything of the target has passed.
    const record_path = try std.fmt.allocPrint(a, "{s}/{s}.info", .{ out, name });
    const info_path = try std.fmt.allocPrint(a, "{s}.part", .{record_path});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = info_path, .data = build_info });

    // The three assets (queue 268): the program, its symbols, the library.
    // No file of any may name this machine: its home, its user, its
    // toolchain, caches or the pool's mirrors (tools/release/scan.zig).
    const layout: package.Layout = .{
        .zig_out = zig_out,
        .repo = repo,
        .info_path = info_path,
        .debug = if (t.builder == .macos) .dsym else .debuglink,
        .engine_dir = engine_dir,
    };
    try Io.Dir.cwd().createDirPath(io, out);
    for ([_]package.Asset{ .cli, .symbols, .lib }) |kind| {
        const asset = try std.fmt.allocPrint(a, "{s}/{s}.tar.gz", .{ out, try package.assetName(a, kind, tag, t.name) });
        const files = try package.write(c.gpa, io, asset, try package.topDirectory(a, kind, tag, t.name), try package.assetEntries(a, kind, channel, layout));
        const stat = try Io.Dir.cwd().statFile(io, asset, .{});
        c.log.line("{s}: {s} ({d} files, {d} MB)", .{ t.name, asset, files, stat.size >> 20 });
        if (try scanAsset(c, asset, c.paths.home, builderUser(c)) != 0) {
            Io.Dir.cwd().deleteFile(io, asset) catch {};
            return error.BuilderPaths;
        }
    }
    // GitHub #116: a C program links the library asset alone and runs.
    try libraryConsumerCheck(c, t, repo, out, tag);
    try Io.Dir.cwd().rename(info_path, Io.Dir.cwd(), record_path, io);
}

/// A release's macOS program, signed with the Developer ID and notarized
/// (tools/release/signing.zig, steps 1-4): on the macOS release host, from
/// its release keychain. Nothing secret reaches a command line or the log:
/// the keychain's password goes to `security -i` on its standard input,
/// the identity and the notary credentials are named, never read. The
/// notary's log is written to `notary_log` whatever the answer.
fn signAndNotarize(c: *Context, t: targets.Target, repo: []const u8, binary: []const u8, notary_log: []const u8) !void {
    const a = c.arena;
    const io = c.io;
    const keychain = try std.fs.path.join(a, &.{ c.paths.home, signing.keychain_in_home });
    const password_path = try std.fs.path.join(a, &.{ c.paths.home, signing.password_in_home });
    Io.Dir.cwd().access(io, keychain, .{}) catch {
        c.log.line("{s}: no release keychain ({s}) on this host: a release's macOS targets build on the host that holds it (docs/releasing.md, \"Signing\")", .{ t.name, keychain });
        return error.Unsigned;
    };
    // 1. Unlock the keychain for this session.
    {
        const pass = Io.Dir.cwd().readFileAlloc(io, password_path, a, .limited(4096)) catch |err| {
            c.log.line("{s}: cannot read the release keychain's password file {s} ({t})", .{ t.name, password_path, err });
            return error.Unsigned;
        };
        const command = signing.unlockCommand(a, keychain, pass) catch |err| switch (err) {
            error.UnsafePassword => {
                c.log.line("{s}: the release keychain's password, or its path, holds white space, a quote or a control character, which security -i cannot take: set one without", .{t.name});
                return error.Unsigned;
            },
            else => |e| return e,
        };
        @memset(pass, 0);
        c.log.line("$ security -i (unlock-keychain {s}; the password on its standard input)", .{keychain});
        var child = try std.process.spawn(io, .{ .argv = &.{ "security", "-i" }, .stdin = .pipe, .stdout = .ignore, .stderr = .ignore });
        child.stdin.?.writeStreamingAll(io, command) catch {};
        @memset(command, 0);
        child.stdin.?.close(io);
        child.stdin = null;
        const term = try child.wait(io);
        switch (term) {
            .exited => |code| if (code != 0) {
                c.log.line("{s}: security -i exited {d}: the release keychain did not unlock", .{ t.name, code });
                return error.Unsigned;
            },
            else => return error.Unsigned,
        }
    }
    // 2. Sign: the Developer ID, the hardened runtime, a secure timestamp,
    // V8's JIT entitlement.
    const entitlements = try std.fs.path.join(a, &.{ repo, signing.entitlements_in_repo });
    const named = Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ c.paths.home, signing.identity_in_home }), a, .limited(4096)) catch "";
    const sign_as = if (std.mem.trim(u8, named, " \t\r\n").len > 0) std.mem.trim(u8, named, " \t\r\n") else signing.identity;
    try c.exec(null, try signing.codesignArgv(a, keychain, entitlements, sign_as, binary));
    // 3. Notarize: Apple's answer, and its log whatever it is.
    const zip = try std.fmt.allocPrint(a, "{s}.notarize.zip", .{binary});
    defer Io.Dir.cwd().deleteFile(io, zip) catch {};
    try c.exec(null, try signing.zipArgv(a, binary, zip));
    const submitted = try std.process.run(a, io, .{ .argv = try signing.notarySubmitArgv(a, zip, keychain) });
    const answer = signing.parseNotary(a, submitted.stdout) catch {
        c.log.line("{s}: notarytool gave no answer ({any}): {s}", .{ t.name, submitted.term, std.mem.trim(u8, submitted.stderr, " \t\r\n") });
        return error.Notarization;
    };
    c.exec(null, try signing.notaryLogArgv(a, answer.id, keychain, notary_log)) catch c.log.line("{s}: the notary's log of {s} could not be fetched", .{ t.name, answer.id });
    if (!answer.accepted()) {
        c.log.line("{s}: notarization {s}: {s} (its log: {s})", .{ t.name, answer.id, answer.status, notary_log });
        return error.Notarization;
    }
    c.log.line("{s}: notarized ({s}: Accepted)", .{ t.name, answer.id });
    // 4. Check what was signed, as a user's Mac will.
    try c.exec(null, &.{ "codesign", "--verify", "--strict", "--verbose=2", binary });
    const shown = try std.process.run(a, io, .{ .argv = &.{ "codesign", "-dvv", binary } });
    signing.check(signing.parseDisplay(shown.stderr)) catch |err| {
        c.log.line("{s}: codesign -dvv: {t}", .{ t.name, err });
        return error.Unsigned;
    };
    const assessed = try std.process.run(a, io, .{ .argv = try signing.spctlArgv(a, binary) });
    if (!signing.spctlAccepted(assessed.stderr) and !signing.spctlAccepted(assessed.stdout)) {
        c.log.line("{s}: spctl does not accept it as a notarized Developer ID program: {s}", .{ t.name, std.mem.trim(u8, assessed.stderr, " \t\r\n") });
        return error.Unsigned;
    }
    c.log.line("{s}: signed (Developer ID, hardened runtime, timestamp) and notarized; spctl accepts it", .{t.name});
}

/// The shipped program without its debug information (queue 268,
/// [ruling infra1-6] Q3, as the 12-07 dry run revised it), which stays beside
/// it for the symbols asset.
///
/// Linux: llvm-objcopy - `--only-keep-debug` writes <program>.debug (the
/// DWARF and the symbol table), then `--strip-all --add-gnu-debuglink` leaves
/// the program its dynamic symbols, its build ID and a link to that file.
/// The pinned toolchain's `zig objcopy --strip-all --extract-to` answers
/// "error: unimplemented" for these binaries, and the Linux host's GNU
/// objcopy cannot read aarch64 ELF; llvm-objcopy reads both targets (the
/// 12-07 dry run: linux-arm64 356 MB -> 94 MB + a 262 MB .debug).
///
/// macOS: nothing is stripped. The program holds no DWARF - dsymutil wrote
/// it to the dSYM at build time, which is the symbols asset - and Apple's
/// strip refuses a Zig-linked Mach-O ("symbols referenced by indirect symbol
/// table entries that can't be stripped": -S, -x and none alike, 12-07), so
/// the program keeps its symbol table and its linker's ad-hoc signature.
fn stripBinary(c: *Context, t: targets.Target, zig_out: []const u8, channel: Channel) !void {
    const a = c.arena;
    const io = c.io;
    const name = channel.binaryName();
    const binary = try std.fs.path.join(a, &.{ zig_out, "bin", name });
    const before = (try Io.Dir.cwd().statFile(io, binary, .{})).size;
    switch (t.builder) {
        .macos => {
            c.log.line("{s}: {s} kept as linked ({d} MB): its DWARF is in the dSYM; Apple's strip refuses a Zig-linked Mach-O", .{ t.name, name, before >> 20 });
            return;
        },
        .linux => {
            const version = c.capture(null, &.{ "llvm-objcopy", "--version" }) catch {
                c.log.line("{s}: no llvm-objcopy on this host (a Linux release host prerequisite, docs/releasing.md): the program cannot be stripped", .{t.name});
                return error.NoObjcopy;
            };
            const major = targets.llvmMajor(version) orelse 0;
            if (major != targets.llvm_objcopy_major) {
                c.log.line("{s}: llvm-objcopy is LLVM {d}, not {d} (tools/release/targets.zig llvm_objcopy_major): change it there to move on", .{ t.name, major, targets.llvm_objcopy_major });
                return error.ObjcopyVersion;
            }
            c.log.line("{s}: llvm-objcopy, LLVM {d}", .{ t.name, major });
            const debug = try std.fmt.allocPrint(a, "{s}.debug", .{binary});
            const stripped = try std.fmt.allocPrint(a, "{s}.stripped", .{binary});
            Io.Dir.cwd().deleteFile(io, debug) catch {};
            Io.Dir.cwd().deleteFile(io, stripped) catch {};
            try c.exec(null, &.{ "llvm-objcopy", "--only-keep-debug", binary, debug });
            try c.exec(null, &.{ "llvm-objcopy", "--strip-all", try std.fmt.allocPrint(a, "--add-gnu-debuglink={s}", .{debug}), binary, stripped });
            try c.exec(null, &.{ "chmod", "755", stripped });
            try Io.Dir.cwd().rename(stripped, Io.Dir.cwd(), binary, io);
        },
    }
    const after = (try Io.Dir.cwd().statFile(io, binary, .{})).size;
    c.log.line("{s}: stripped {s}: {d} MB -> {d} MB", .{ t.name, name, before >> 20, after >> 20 });
}

/// GitHub #116: the library asset links into a C program by itself. The
/// asset is unpacked; examples/c-consumer/main.c is compiled against ONLY the
/// unpacked include/ and lib/libcrane.a plus lib/crane-link.txt's system
/// libraries, then run here, under Rosetta or under qemu-user as the
/// program's smoke is, and must print "ran 42". The compiler is the one a C
/// user of that target has: on macOS the system's `cc` (Apple clang and
/// ld64, the SDK found as Xcode finds it), `-arch` and the macOS floor; on
/// Linux the pinned toolchain's `zig cc` for the target and its glibc floor
/// (the arm64 asset is linked on the x86_64 host). `zig cc` with an explicit
/// macOS target finds no SDK frameworks (12-07 dry run: "unable to find
/// system framework", --sysroot and -F alike).
fn libraryConsumerCheck(c: *Context, t: targets.Target, repo: []const u8, out: []const u8, tag: []const u8) !void {
    const a = c.arena;
    const io = c.io;
    const asset = try std.fmt.allocPrint(a, "{s}/{s}.tar.gz", .{ out, try package.assetName(a, .lib, tag, t.name) });
    const dir = try std.fmt.allocPrint(a, "{s}.consumer", .{asset});
    Io.Dir.cwd().deleteTree(io, dir) catch {};
    try Io.Dir.cwd().createDirPath(io, dir);
    defer Io.Dir.cwd().deleteTree(io, dir) catch {};
    try c.exec(null, &.{ "tar", "-xzf", asset, "-C", dir });
    const root = try std.fs.path.join(a, &.{ dir, try package.topDirectory(a, .lib, tag, t.name) });
    return linkAndRunConsumer(c, t, repo, root);
}

/// The same for a library that was only built: `root` has its include/ and lib/.
fn linkAndRunConsumer(c: *Context, t: targets.Target, repo: []const u8, root: []const u8) !void {
    const a = c.arena;
    const io = c.io;
    const link_text = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ root, "lib", "crane-link.txt" }), a, .limited(64 << 10));
    const exe = try std.fs.path.join(a, &.{ root, "c-consumer" });
    // What the compiler gets, whichever it is.
    var words: std.ArrayList([]const u8) = .empty;
    try words.appendSlice(a, &.{
        try std.fs.path.join(a, &.{ repo, "examples", "c-consumer", "main.c" }),
        "-I",
        try std.fs.path.join(a, &.{ root, "include" }),
        try std.fs.path.join(a, &.{ root, "lib", "libcrane.a" }),
    });
    var system = std.mem.tokenizeAny(u8, link_text, " \t\r\n");
    while (system.next()) |w| try words.append(a, w);
    try words.appendSlice(a, &.{ "-o", exe });
    var linker: []const u8 = "cc";
    const link: targets.Command = switch (t.builder) {
        .macos => .{ .cwd = repo, .argv = try std.mem.concat(a, []const u8, &.{
            &.{ "cc", "-arch", if (std.mem.startsWith(u8, t.zig_target, "aarch64")) "arm64" else "x86_64", try std.fmt.allocPrint(a, "-mmacosx-version-min={s}", .{targets.macos_floor}) },
            words.items,
        }) },
        // The host's own C compiler, as a user links it (GitHub #225: zig cc
        // adds libm by itself, so the check passed while gcc/GNU ld failed
        // the published line). A target this host's cc does not build for
        // (linux-arm64 here: no aarch64 C toolchain, only the runtime
        // libraries qemu needs) is linked with zig cc, and the log says so.
        .linux => if (t.run == .native) .{ .cwd = repo, .argv = try std.mem.concat(a, []const u8, &.{ &.{"cc"}, words.items }) } else foreign: {
            c.log.line("{s}: library consumer linked with zig cc: no {s} C toolchain on this host (the link line is the native target's code)", .{ t.name, t.zig_target });
            linker = "zig cc";
            break :foreign try c.zigIn(repo, try c.paths.root.zigEnv(a), try std.mem.concat(a, []const u8, &.{ &.{ "cc", "-target", t.zig_target, try std.fmt.allocPrint(a, "-mcpu={s}", .{t.cpu}) }, words.items }));
        },
    };
    try c.exec(link.cwd, link.argv);
    // The library brings all else along, so a program that links it loads what
    // Crane's own loads. (A Linux program names the unwinder too, libgcc_s,
    // which every distribution's C compiler has.)
    if (t.builder == .macos) {
        const linked = try linkage.read(a, try Io.Dir.cwd().readFileAlloc(io, exe, a, .limited(4 << 30)));
        var problems: Io.Writer.Allocating = .init(a);
        if (try linkage.check(linked, .{}, &problems.writer) != 0) {
            c.log.line("{s}: library consumer: {s}", .{ t.name, std.mem.trim(u8, problems.written(), "\n") });
            return error.LibraryConsumer;
        }
    }
    var run: std.ArrayList([]const u8) = .empty;
    switch (t.run) {
        .native, .rosetta => {},
        .qemu => {
            const libc = try t.qemuLdPrefix(a);
            Io.Dir.cwd().access(io, libc, .{}) catch {
                c.log.line("{s}: library consumer NOT RUN: no {s} for qemu-aarch64 (it linked)", .{ t.name, libc });
                return;
            };
            try run.appendSlice(a, &.{ "qemu-aarch64", "-L", libc });
        },
    }
    try run.append(a, exe);
    // Its stdout's answer, and its stderr, where the process says it started
    // without a snapshot: the consumer passes no snapshot_path, so it starts
    // from the one built into lib/libcrane.a (GitHub #211), or fails here.
    const ran = try std.process.run(a, io, .{ .argv = run.items });
    const answer = std.mem.trim(u8, ran.stdout, " \t\r\n");
    const exited_ok = switch (ran.term) {
        .exited => |code| code == 0,
        else => false,
    };
    if (!exited_ok or std.mem.indexOf(u8, answer, "ran 42") == null) {
        c.log.line("{s}: library consumer printed {s}, not ran 42 ({any}): {s}", .{ t.name, answer, ran.term, std.mem.trim(u8, ran.stderr, " \t\r\n") });
        return error.LibraryConsumer;
    }
    if (smoke.startedWithoutSnapshot(ran.stderr)) {
        c.log.line("{s}: library consumer started without the snapshot built into lib/libcrane.a: {s}", .{ t.name, std.mem.trim(u8, ran.stderr, " \t\r\n") });
        return error.LibraryConsumer;
    }
    c.log.line("{s}: library consumer: linked lib/libcrane.a + crane-link.txt ({s}) alone with {s}, ran 42 from its built-in snapshot", .{ t.name, std.mem.trim(u8, link_text, " \t\r\n"), linker });
}

/// `library-check`: the library of each target as the nightly makes it, and the C program that is linked with it
/// alone, checked and run (`linkAndRunConsumer`). Nothing is packed or published. On December 30, 2026 the check of what
/// that program loads was wrong for an Intel Mac, and only the nightly found it (GitHub #2313). `builds-check`: the
/// program of each beside it, and its smoke. So the evening makes all that the night makes (GitHub #2185). One that
/// fails keeps no other from being made: each is said, with what failed, and the last line names them all.
fn buildsCheck(c: *Context, list: []const targets.Target, repo: []const u8, parts: []const phases.Part) !u8 {
    var failed: std.ArrayList(u8) = .empty;
    for (list) |t| for (parts) |part| buildCheck(c, t, repo, part) catch |err| {
        c.log.line("{s}: the {t}: FAILED: {t}", .{ t.name, part, err });
        try failed.print(c.arena, "{s}{s} ({t})", .{ if (failed.items.len == 0) "" else ", ", t.name, part });
    };
    if (failed.items.len == 0) return 0;
    c.log.line("FAILED, and the nightly would fail with it: {s}", .{failed.items});
    return 1;
}

fn buildCheck(c: *Context, t: targets.Target, repo: []const u8, part: phases.Part) !void {
    const a = c.arena;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const engine_dir = try a.dupe(u8, try targets.engineDir(&buffer, c.paths.engine_root, t));
    Io.Dir.cwd().access(c.io, engine_dir, .{}) catch {
        c.log.line("{s}: this host has no engine for it: {s}", .{ t.name, engine_dir });
        return error.NoEngine;
    };
    const root = try std.fs.path.resolve(a, &.{ repo, "zig-out", try std.fmt.allocPrint(a, "{t}-{s}", .{ part, t.name }) });
    // A pool's tree has no git: what the program says of its commit is nobody's to read here.
    const args = try targets.zigArgs(a, t, engine_dir, .nightly, "builds-check", &@as([40]u8, @splat('0')));
    // As `makePart` has it: the target's C library for the programs that the build runs under qemu.
    const env: []const []const u8 = if (t.run == .qemu) &.{try std.fmt.allocPrint(a, "QEMU_LD_PREFIX={s}", .{try t.qemuLdPrefix(a)})} else &.{};
    const step = switch (part) {
        .program => "crane-release",
        .library => "crane-lib-release",
        .package_check => unreachable,
    };
    const build = try c.zigIn(repo, env, try std.mem.concat(a, []const u8, &.{ &.{ "build", step, "-j2", "--prefix", root }, args }));
    try c.exec(build.cwd, build.argv);
    if (part == .library) return linkAndRunConsumer(c, t, repo, root);
    const prefix: []const []const u8 = if (t.run == .qemu) &.{ "qemu-aarch64", "-L", try t.qemuLdPrefix(a) } else &.{};
    const result = try smoke.run(c.gpa, c.io, prefix, try std.fs.path.join(a, &.{ root, "bin", Channel.nightly.binaryName() }), try std.fs.path.join(a, &.{ root, "smoke.log" }));
    defer result.deinit(c.gpa);
    c.log.line("{s}: smoke: {s}; banner: {s}", .{ t.name, try smoke.words(a, result), result.banner });
    if (!result.passed()) return error.Smoke;
}

/// The crash that each program is asked for before it is packed (GitHub
/// #1102): a panic below a page's script, whose trace has to go through the
/// engine and out again, down to `main`. The names in it come from what the
/// build leaves beside the program, its `.debug` file or its dSYM. It is
/// the one place where a fault of the engine's archive shows that every
/// other check passes: functions whose stack frames are described wrongly,
/// or not at all (GitHub #51). `stem`: the log, and the home that the
/// program gets for its crash log.
fn crashSmoke(c: *Context, t: targets.Target, prefix: []const []const u8, binary: []const u8, stem: []const u8) !void {
    const log_path = try std.fmt.allocPrint(c.arena, "{s}.log", .{stem});
    const home = try std.fmt.allocPrint(c.arena, "{s}.home", .{stem});
    defer Io.Dir.cwd().deleteTree(c.io, home) catch {};
    const result = try smoke.crashInScript(c.gpa, c.io, .{ .environ = c.env, .prefix = prefix, .binary = binary, .home = home, .log_path = log_path });
    c.log.line("{s}: a crash below a page's script{s}: exit status {?d}; {s}", .{ t.name, if (prefix.len > 0) " under qemu-aarch64" else "", result.status, if (result.problem) |p| p.text() else "its trace goes through the engine down to main" });
    if (result.problem == null) return;
    c.log.line("{s}: the trace is in {s}", .{ t.name, log_path });
    return error.CrashTrace;
}

/// The program's deliberate crash in a function that pages run all the time
/// (smoke.zig `runHotCheck`): a safety check there still ends the process,
/// though its optimizer knew that no page ever failed it.
fn smokeHotCheck(c: *Context, io: Io, target: []const u8, prefix: []const []const u8, binary: []const u8, log_path: []const u8) !void {
    const crash_log = try std.fmt.allocPrint(c.arena, "{s}.hot-check", .{log_path});
    const crash = try smoke.runHotCheck(c.gpa, io, prefix, binary, crash_log);
    c.log.line("{s}: a failed check in a hot function: {s}; exit status {?d}", .{ target, if (crash.said) "it said which" else "NOT SAID", crash.exit_status });
    if (!crash.passed()) return error.Smoke;
}

/// One of the night's pre-releases on GitHub (`series`: the CLI's, with its
/// symbols assets, or the library's), created or (a second run the same
/// night) updated.
fn publish(c: *Context, channel: Channel, series: retention.Series, tag: []const u8, full_sha: []const u8, dir: []const u8, published: []const targets.Target) !void {
    const night = if (series == .lib) tag["libcrane-".len..] else tag;
    var assets: std.ArrayList([]const u8) = .empty;
    for (published) |t| {
        const kinds: []const package.Asset = if (series == .lib) &.{.lib} else &.{ .cli, .symbols };
        for (kinds) |kind| try assets.append(c.arena, try std.fmt.allocPrint(c.arena, "{s}/{s}.tar.gz", .{ dir, try package.assetName(c.arena, kind, night, t.name) }));
        // A release's macOS program's notarization log ([ruling rel01-4]).
        if (series == .cli and signing.required(channel, t.builder == .macos)) try assets.append(c.arena, try std.fs.path.join(c.arena, &.{ dir, try notaryLogName(c.arena, night, t.name) }));
    }
    try assets.append(c.arena, try std.fs.path.join(c.arena, &.{ dir, "SHA256SUMS.txt" }));
    const notes = try std.fs.path.join(c.arena, &.{ dir, "NOTES.md" });
    const exists = if (c.capture(null, &.{ c.gh, "release", "view", tag, "--repo", repo_slug, "--json", "tagName" })) |_| true else |_| false;
    var argv: std.ArrayList([]const u8) = .empty;
    if (exists and channel == .release) {
        // A run before this one stopped here. What is out stays as it is:
        // somebody may have checked its sum already.
        const out = try c.capture(null, &.{ c.gh, "release", "view", tag, "--repo", repo_slug, "--json", "assets", "-q", ".assets[].name" });
        try argv.appendSlice(c.arena, &.{ c.gh, "release", "upload", tag, "--repo", repo_slug });
        const none = argv.items.len;
        next: for (assets.items) |asset| {
            var names = std.mem.splitScalar(u8, out, '\n');
            while (names.next()) |name| if (std.mem.eql(u8, name, std.fs.path.basename(asset))) continue :next;
            try argv.append(c.arena, asset);
        }
        if (argv.items.len > none) try c.exec(null, argv.items);
        const latest = if (series == .cli) "--latest" else "--latest=false";
        try c.exec(null, &.{ c.gh, "release", "edit", tag, "--repo", repo_slug, "--draft=false", latest, "--notes-file", notes });
    } else if (exists) {
        try argv.appendSlice(c.arena, &.{ c.gh, "release", "upload", tag });
        try argv.appendSlice(c.arena, assets.items);
        try argv.appendSlice(c.arena, &.{ "--repo", repo_slug, "--clobber" });
        try c.exec(null, argv.items);
        try c.exec(null, &.{ c.gh, "release", "edit", tag, "--repo", repo_slug, "--notes-file", notes });
    } else {
        try argv.appendSlice(c.arena, &.{ c.gh, "release", "create", tag });
        try argv.appendSlice(c.arena, assets.items);
        switch (channel) {
            .nightly => {
                const date = night["nightly-".len..];
                const title = if (series == .lib) try std.fmt.allocPrint(c.arena, "libcrane Nightly ({s})", .{date}) else try std.fmt.allocPrint(c.arena, "Crane Nightly ({s})", .{date});
                // The tag is there (tools/release/night_tags.zig): GitHub, asked
                // to make it here, may refuse it to this token (GitHub #2207).
                try argv.appendSlice(c.arena, &.{ "--repo", repo_slug, "--verify-tag", "--prerelease", "--title", title, "--notes-file", notes });
            },
            // A release: "Crane X.Y.Z" on the tag main pushed (`publishRun`
            // checked it names full_sha), marked the latest release, which
            // the installer's default reads; and "libcrane X.Y.Z", whose
            // tag GitHub makes at the same commit, never the latest.
            .release => {
                const version = night[1..];
                switch (series) {
                    .cli => try argv.appendSlice(c.arena, &.{ "--repo", repo_slug, "--verify-tag", "--latest", "--title", try std.fmt.allocPrint(c.arena, "Crane {s}", .{version}), "--notes-file", notes }),
                    .lib => try argv.appendSlice(c.arena, &.{ "--repo", repo_slug, "--target", full_sha, "--latest=false", "--title", try std.fmt.allocPrint(c.arena, "libcrane {s}", .{version}), "--notes-file", notes }),
                }
            },
        }
        try c.exec(null, argv.items);
    }
    c.log.line("published https://github.com/{s}/releases/tag/{s}", .{ repo_slug, tag });
}

/// The tags of the night that a run publishes (tools/release/night_tags.zig).
const Night = struct {
    c: *Context,
    /// The program's and the library's.
    tags: []const []const u8,
    commit: []const u8,
    /// Its files are finished: they stay, and so do its tags.
    finished: bool = false,
    published: bool = false,

    /// The tags that are wanted from somebody whose key may make them.
    fn wantedPath(n: *Night) ![]const u8 {
        return std.fs.path.join(n.c.arena, &.{ n.c.paths.assets, "tags-wanted" });
    }

    /// Nothing that goes wrong here holds the builds up: the tags are asked for
    /// once more when the files are finished.
    fn begin(n: *Night) void {
        const wanted = night_tags.begin(n.c.arena, n.world(), n.tags, n.commit) catch |err| {
            n.c.log.line("the night's tags could not be made yet ({t})", .{err});
            return;
        };
        n.want(wanted) catch |err| n.c.log.line("tags-wanted could not be written ({t})", .{err});
        if (wanted.len == 0) return n.c.log.line("the night's tags are at {s}", .{n.commit});
        n.c.log.line("GitHub refuses this token the night's tags at {s}, whose workflows are not main's: they are wanted from somebody who may make them", .{n.commit});
    }

    fn want(n: *Night, wanted: []const []const u8) !void {
        const path = try n.wantedPath();
        if (wanted.len == 0) return Io.Dir.cwd().deleteFile(n.c.io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => err,
        };
        try Io.Dir.cwd().writeFile(n.c.io, .{ .sub_path = path, .data = try night_tags.wantedText(n.c.arena, wanted, n.commit) });
    }

    /// Whether the releases can be made. Where not, says what makes the tags, and what comes then.
    fn hasTags(n: *Night) !bool {
        const c = n.c;
        const lacking = try night_tags.missing(c.arena, n.world(), n.tags, n.commit);
        try n.want(lacking);
        if (lacking.len == 0) return true;
        const text = try std.fmt.allocPrint(c.arena, "{s} is finished and not published: GitHub refuses its tags to this host. Make them with `{s}`, then run `crane_release publish {s}` here", .{ n.tags[0], try night_tags.pushCommand(c.arena, lacking, n.commit), n.tags[0] });
        c.log.line("{s}", .{text});
        c.alert(text);
        return false;
    }

    fn end(n: *Night) void {
        if (n.published) return n.want(&.{}) catch {};
        if (n.finished) return;
        n.want(&.{}) catch {};
        night_tags.takeBack(n.world(), n.tags) catch |err| n.c.log.line("the night's tags could not be taken away ({t})", .{err});
    }

    fn world(n: *Night) night_tags.World {
        return .{ .ctx = n, .vtable = &.{ .commitOf = commitOf, .isPublished = isPublished, .make = make, .take = take } };
    }

    fn of(ctx: *anyopaque) *Night {
        return @ptrCast(@alignCast(ctx));
    }

    fn commitOf(ctx: *anyopaque, tag: []const u8) anyerror!?[]const u8 {
        return commitOfTag(of(ctx).c, tag);
    }

    fn isPublished(ctx: *anyopaque, tag: []const u8) anyerror!bool {
        const c = of(ctx).c;
        // One that GitHub does not answer for is no release that is not there.
        const listed = try c.capture(null, &.{ c.gh, "release", "list", "--repo", repo_slug, "--limit", "200", "--json", "tagName", "-q", ".[].tagName" });
        var names = std.mem.tokenizeAny(u8, listed, "\r\n");
        while (names.next()) |name| if (std.mem.eql(u8, name, tag)) return true;
        return false;
    }

    fn make(ctx: *anyopaque, tag: []const u8, commit: []const u8) anyerror!bool {
        const c = of(ctx).c;
        _ = c.capture(null, &.{ c.gh, "api", "-X", "POST", "repos/" ++ repo_slug ++ "/git/refs", "-f", try std.fmt.allocPrint(c.arena, "ref=refs/tags/{s}", .{tag}), "-f", try std.fmt.allocPrint(c.arena, "sha={s}", .{commit}) }) catch return false;
        c.log.line("the tag {s} is at {s}", .{ tag, commit });
        return true;
    }

    fn take(ctx: *anyopaque, tag: []const u8) anyerror!void {
        const c = of(ctx).c;
        _ = try c.capture(null, &.{ c.gh, "api", "-X", "DELETE", try std.fmt.allocPrint(c.arena, "repos/" ++ repo_slug ++ "/git/refs/tags/{s}", .{tag}) });
        c.log.line("the tag {s} is taken away: no release has it", .{tag});
    }
};

/// `publish <nightly tag>`: see the file's comment.
fn publishFinished(c: *Context, tag: []const u8) !u8 {
    const io = c.io;
    var lock = try Io.Dir.cwd().createFile(io, try std.fs.path.join(c.arena, &.{ c.paths.assets, "release.lock" }), .{ .truncate = false });
    defer lock.close(io);
    if (!try lock.tryLock(io, .exclusive)) {
        c.log.line("crane_release: another run is under way", .{});
        return 1;
    }
    var buffer: [64]u8 = undefined;
    const lib_tag = try c.arena.dupe(u8, try retention.seriesTag(&buffer, .lib, tag));
    var commit: []const u8 = "";
    var made: std.ArrayList(targets.Target) = .empty;
    const dir = try std.fs.path.join(c.arena, &.{ c.paths.builds, tag });
    for (targets.all) |t| {
        const record = Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(c.arena, "{s}/crane-{s}-{s}.info", .{ dir, tag, t.name }), c.arena, .limited(64 << 10)) catch continue;
        commit = field(record, "commit") orelse "";
        try made.append(c.arena, t);
    }
    if (made.items.len == 0) {
        c.log.line("publish {s}: no finished files in {s}", .{ tag, dir });
        return 1;
    }
    // The same files, whole: they may have lain there for days.
    for ([_][]const u8{ tag, lib_tag }) |name| {
        const from = try std.fs.path.join(c.arena, &.{ c.paths.builds, name });
        const sums = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(c.arena, &.{ from, "SHA256SUMS.txt" }), c.arena, .limited(1 << 20));
        for (try night_tags.sumsOf(c.arena, sums)) |sum| {
            var hex: [64]u8 = undefined;
            try window_common.sha256File(io, try std.fs.path.join(c.arena, &.{ from, sum.file }), &hex);
            if (std.mem.eql(u8, &hex, sum.hex)) continue;
            c.log.line("publish {s}: {s} is not the file of its sum", .{ tag, sum.file });
            return 1;
        }
    }
    const notes = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(c.arena, &.{ dir, "NOTES.md" }), c.arena, .limited(1 << 20));
    const full_sha = night_tags.commitIn(notes, commit) orelse {
        c.log.line("publish {s}: its notes do not name its commit {s} in full", .{ tag, commit });
        return 1;
    };
    var night: Night = .{ .c = c, .tags = try c.arena.dupe([]const u8, &.{ tag, lib_tag }), .commit = full_sha, .finished = true };
    defer night.end();
    if (!try night.hasTags()) return 1;
    try publish(c, .nightly, .cli, tag, full_sha, dir, made.items);
    try publish(c, .nightly, .lib, lib_tag, full_sha, try std.fs.path.join(c.arena, &.{ c.paths.builds, lib_tag }), made.items);
    night.published = true;
    try prune(c);
    return 0;
}

/// GitHub's nightlies beyond the kept ones, with their tags, then the local
/// archives the same way.
fn prune(c: *Context) !void {
    const listed = try c.capture(null, &.{ c.gh, "release", "list", "--repo", repo_slug, "--limit", "200", "--json", "tagName" });
    const Release = struct { tagName: []const u8 };
    const releases = try std.json.parseFromSliceLeaky([]const Release, c.arena, listed, .{ .ignore_unknown_fields = true });
    var tags: std.ArrayList([]const u8) = .empty;
    for (releases) |r| try tags.append(c.arena, r.tagName);
    for ([_]retention.Series{ .cli, .lib }) |series| for (try retention.seriesToPrune(c.arena, tags.items, series, retention.keep_nightlies)) |tag| {
        if (c.dry_run) {
            c.log.line("prune (dry run): would delete the GitHub release and tag {s}", .{tag});
            continue;
        }
        c.log.line("prune: deleting the GitHub release and tag {s}", .{tag});
        try c.exec(null, &.{ c.gh, "release", "delete", tag, "--repo", repo_slug, "--yes", "--cleanup-tag" });
    };
    try pruneLocal(c);
}

/// ~/crane-release-assets/builds/: the kept nightlies only.
fn pruneLocal(c: *Context) !void {
    const io = c.io;
    var dir = Io.Dir.cwd().openDir(io, c.paths.builds, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (entry.kind == .directory) try names.append(c.arena, try c.arena.dupe(u8, entry.name));
    var old: std.ArrayList([]const u8) = .empty;
    for ([_]retention.Series{ .cli, .lib }) |series| try old.appendSlice(c.arena, try retention.seriesToPrune(c.arena, names.items, series, retention.keep_nightlies));
    for (old.items) |name| {
        if (c.dry_run) {
            c.log.line("prune (dry run): would delete {s}/{s}", .{ c.paths.builds, name });
            continue;
        }
        c.log.line("prune: deleting {s}/{s}", .{ c.paths.builds, name });
        try dir.deleteTree(io, name);
    }
}

/// `steps <tag> --commit=<sha>`: where each step of the release stands.
/// `step <name> <tag> --commit=<sha> [--go[=<sha>]]`: one of them
/// (tools/release/steps.zig).
fn stepsCommand(c: *Context, all: bool, args: []const []const u8) !u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var commit: []const u8 = "";
    var go: release_steps.Go = .no;
    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--commit=")) {
            commit = arg["--commit=".len..];
        } else if (std.mem.eql(u8, arg, "--go") and !all) {
            go = .yes;
        } else if (std.mem.startsWith(u8, arg, "--go=") and !all) {
            go = .{ .sure = arg["--go=".len..] };
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            try names.append(c.arena, arg);
        } else {
            c.log.line("crane_release: {s}: unknown argument", .{arg});
            return 2;
        }
    }
    const step: ?release_steps.Step = if (all or names.items.len == 0) null else std.meta.stringToEnum(release_steps.Step, names.items[0]) orelse {
        c.log.line("crane_release step: {s} is none of a release's steps", .{names.items[0]});
        for (std.enums.values(release_steps.Step)) |s| c.log.line("  {t}: {s}", .{ s, s.says() });
        return 2;
    };
    const wanted: usize = if (all) 1 else 2;
    if (names.items.len != wanted or targets.channelOf(names.items[wanted - 1]) != .release or !isFullSha(commit)) {
        c.log.line("usage: crane_release {s} <vX.Y.Z> --commit=<the full 40-digit commit>{s}", .{ if (all) "steps" else "step <name>", if (all) "" else " [--go[=<commit>]]" });
        return 2;
    }
    const tag = names.items[wanted - 1];
    var w: StepsWorld = .{ .c = c, .tag = tag, .commit = commit, .dir = try std.fs.path.join(c.arena, &.{ c.paths.assets, "release", tag }) };
    try w.facts();
    return if (step) |s| release_steps.run(w.world(), c.arena, w.release, s, go) else release_steps.survey(w.world(), c.arena, w.release);
}

/// What a release's steps see and do from here (release_steps.World): GitHub
/// through `gh` and `git`, this host, and the ones that ssh reaches.
const StepsWorld = struct {
    c: *Context,
    tag: []const u8,
    commit: []const u8,
    /// The proofs, a file for each step, and the packages:
    /// ~/crane-release-assets/release/<tag>.
    dir: []const u8,
    release: release_steps.Release = undefined,

    fn world(w: *StepsWorld) release_steps.World {
        return .{ .ctx = w, .vtable = &.{ .read = read, .write = write, .work = work, .packages = packages, .proof = proof, .leave = leave, .say = say } };
    }

    fn of(ctx: *anyopaque) *StepsWorld {
        return @ptrCast(@alignCast(ctx));
    }

    /// `gh` is where this host keeps it.
    fn command(w: *StepsWorld, argv: []const []const u8) ![]const []const u8 {
        const own = try w.c.arena.dupe([]const u8, argv);
        if (std.mem.eql(u8, own[0], "gh")) own[0] = w.c.gh;
        return own;
    }

    fn read(ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8 {
        const w = of(ctx);
        const result = try std.process.run(w.c.arena, w.c.io, .{ .argv = try w.command(argv) });
        if (!result.term.success()) return error.CommandFailed;
        return std.mem.trim(u8, result.stdout, " \r\n");
    }

    fn write(ctx: *anyopaque, argv: []const []const u8) anyerror![]const u8 {
        const w = of(ctx);
        return w.c.capture(null, try w.command(argv));
    }

    fn say(ctx: *anyopaque, line: []const u8) void {
        of(ctx).c.log.line("{s}", .{line});
    }

    fn proofPath(w: *StepsWorld, step: release_steps.Step) ![]const u8 {
        return std.fmt.allocPrint(w.c.arena, "{s}/{t}.proof", .{ w.dir, step });
    }

    fn proof(ctx: *anyopaque, step: release_steps.Step) anyerror!?[]const u8 {
        const w = of(ctx);
        return Io.Dir.cwd().readFileAlloc(w.c.io, try w.proofPath(step), w.c.arena, .limited(64 << 10)) catch |err| switch (err) {
            error.FileNotFound => null,
            else => err,
        };
    }

    fn leave(ctx: *anyopaque, step: release_steps.Step, text: []const u8) anyerror!void {
        const w = of(ctx);
        try Io.Dir.cwd().createDirPath(w.c.io, w.dir);
        var buffer: [40]u8 = undefined;
        const now = window_common.easternTime(&buffer, nowSeconds(w.c.io), true);
        try Io.Dir.cwd().writeFile(w.c.io, .{ .sub_path = try w.proofPath(step), .data = try std.fmt.allocPrint(w.c.arena, "{s}{s}\n", .{ text, now }) });
    }

    /// A file of the released commit.
    fn at(w: *StepsWorld, path: []const u8) ![]const u8 {
        return w.c.capture(w.c.paths.repo, &.{ "git", "show", try std.fmt.allocPrint(w.c.arena, "{s}:{s}", .{ w.commit, path }) });
    }

    /// Reads the release from its commit, which this host's checkout gets from
    /// GitHub when it does not have it. The working tree stays as it is.
    fn facts(w: *StepsWorld) !void {
        const c = w.c;
        const a = c.arena;
        const here = try std.process.run(a, c.io, .{ .argv = &.{ "git", "-C", c.paths.repo, "cat-file", "-e", try std.fmt.allocPrint(a, "{s}^{{commit}}", .{w.commit}) } });
        if (!here.term.success()) try c.exec(c.paths.repo, &.{ "git", "fetch", "--quiet", "--depth", "1", "origin", w.commit });
        const zon = try w.at("build.zig.zon");
        const version = w.tag[1..];

        var forks: std.ArrayList(release_steps.Fork) = .empty;
        try forks.appendSlice(a, try release_steps.pinnedForks(a, zon));
        // The web platform tests, "160000 commit <sha>\ttests/wpt".
        var tree = std.mem.tokenizeAny(u8, try c.capture(c.paths.repo, &.{ "git", "ls-tree", w.commit, "tests/wpt" }), " \t");
        _ = tree.next();
        _ = tree.next();
        const pin = tree.next() orelse "";
        if (!release_steps.isCommit(pin)) return error.NoTestsPin;
        try forks.append(a, .{ .name = "wpt", .commit = pin });

        var program: std.ArrayList([]const u8) = .empty;
        var library: std.ArrayList([]const u8) = .empty;
        for (targets.all) |t| {
            for ([_]package.Asset{ .cli, .symbols }) |kind| try program.append(a, try std.fmt.allocPrint(a, "{s}.tar.gz", .{try package.assetName(a, kind, w.tag, t.name)}));
            if (signing.required(.release, t.builder == .macos)) try program.append(a, try notaryLogName(a, w.tag, t.name));
            try library.append(a, try std.fmt.allocPrint(a, "{s}.tar.gz", .{try package.assetName(a, .lib, w.tag, t.name)}));
        }
        for ([_]*std.ArrayList([]const u8){ &program, &library }) |list| try list.append(a, "SHA256SUMS.txt");

        var problems: std.ArrayList([]const u8) = .empty;
        _ = targets.releaseVersion(w.tag, zon) catch |err| try problems.append(a, try std.fmt.allocPrint(a, "build.zig.zon does not say the version {s} ({t})", .{ version, err }));
        switch (try changes.releaseSection(a, repo_slug, w.tag, null, try w.at("CHANGELOG.md"))) {
            .text, .open => {},
            .refused => |why| try problems.append(a, why),
        }
        w.release = .{
            .version = version,
            .commit = w.commit,
            .forks = forks.items,
            .packages = try release_steps.pinnedPackages(a, zon),
            .program_files = program.items,
            .library_files = library.items,
            .built = w.built(program.items, library.items),
            .profile_commit = w.profileCommit(zon) catch null,
            .problems = problems.items,
            .placeholders = try placesLeft(c, w.commit),
        };
    }

    fn libraryTag(w: *StepsWorld) ![]const u8 {
        var buffer: [64]u8 = undefined;
        return w.c.arena.dupe(u8, try retention.seriesTag(&buffer, .lib, w.tag));
    }

    /// Whether a run of this commit has left every file of both releases here.
    fn built(w: *StepsWorld, program: []const []const u8, library: []const []const u8) bool {
        return w.has(w.tag, program) and w.has(w.libraryTag() catch return false, library);
    }

    fn has(w: *StepsWorld, name: []const u8, files: []const []const u8) bool {
        const c = w.c;
        var dir = Io.Dir.cwd().openDir(c.io, std.fs.path.join(c.arena, &.{ c.paths.builds, name }) catch return false, .{}) catch return false;
        defer dir.close(c.io);
        for (files) |file| dir.access(c.io, file, .{}) catch return false;
        const notes = dir.readFileAlloc(c.io, "NOTES.md", c.arena, .limited(1 << 20)) catch return false;
        return std.mem.indexOf(u8, notes, w.commit) != null;
    }

    /// The commit of the counted profile that build.zig.zon pins, as the
    /// package says it.
    fn profileCommit(w: *StepsWorld, zon: []const u8) !?[]const u8 {
        const c = w.c;
        const at_pin = std.mem.indexOf(u8, zon, ".counted_profile = .{") orelse return null;
        const marker = ".url = \"";
        const start = (std.mem.indexOfPos(u8, zon, at_pin, marker) orelse return null) + marker.len;
        const url = zon[start .. std.mem.indexOfScalarPos(u8, zon, start, '"') orelse return null];
        const name = std.fs.path.basename(url);
        const file = try std.fs.path.join(c.arena, &.{ w.dir, name });
        Io.Dir.cwd().access(c.io, file, .{}) catch {
            try Io.Dir.cwd().createDirPath(c.io, w.dir);
            const part = try std.fmt.allocPrint(c.arena, "{s}.part", .{file});
            _ = try c.capture(null, &.{ "curl", "-fsSL", "-o", part, url });
            try Io.Dir.cwd().rename(part, Io.Dir.cwd(), file, c.io);
        };
        const member = try std.fmt.allocPrint(c.arena, "{s}/x86_64-linux.profile", .{name[0 .. name.len - ".tar.gz".len]});
        // The head alone: a profile is a line for every function.
        return release_steps.profileCommit(try c.capture(null, &.{ "bash", "-c", "tar -xzOf \"$1\" \"$2\" 2> /dev/null | head -8", "profile", file, member }));
    }

    // ---- the works ------------------------------------------------------

    fn work(ctx: *anyopaque, what: release_steps.Work) anyerror!bool {
        const w = of(ctx);
        const c = w.c;
        switch (what) {
            .packages => return w.makePackages(),
            .hosts => return w.checkHosts(),
            .check => return w.checkPublished(),
            .rehearse, .release => {
                c.dry_run = what == .rehearse;
                // The run closes the log file that it opened for itself.
                defer {
                    c.dry_run = false;
                    c.log.file = null;
                }
                return try publishRun(c, .{ .release = w.tag }, null, w.commit, null) == 0;
            },
            .publish_built => {
                for ([_]retention.Series{ .cli, .lib }) |series| {
                    const name = if (series == .cli) w.tag else try w.libraryTag();
                    try publish(c, .release, series, name, w.commit, try std.fs.path.join(c.arena, &.{ c.paths.builds, name }), &targets.all);
                }
                return true;
            },
        }
    }

    fn packagesDir(w: *StepsWorld) ![]const u8 {
        return std.fs.path.join(w.c.arena, &.{ w.dir, "packages" });
    }

    /// What `makePackages` left, when it is of this commit's pins.
    fn packages(ctx: *anyopaque) anyerror![]const []const u8 {
        const w = of(ctx);
        const c = w.c;
        const dir_path = try w.packagesDir();
        const sums = Io.Dir.cwd().readFileAlloc(c.io, try std.fs.path.join(c.arena, &.{ dir_path, "SHA256SUMS" }), c.arena, .limited(1 << 20)) catch |err| switch (err) {
            error.FileNotFound => return &.{},
            else => return err,
        };
        for (w.release.packages) |hash| if (std.mem.indexOf(u8, sums, hash) == null) return &.{};
        var files: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.splitScalar(u8, sums, '\n');
        while (lines.next()) |line| if (line.len > 66) try files.append(c.arena, try std.fs.path.join(c.arena, &.{ dir_path, line[66..] }));
        try files.append(c.arena, try std.fs.path.join(c.arena, &.{ dir_path, "SHA256SUMS" }));
        return files.toOwnedSlice(c.arena);
    }

    /// Every package that a build of the commit fetches, from the network into
    /// an empty cache, as the cache holds it: a file named by its content hash.
    /// Each must give back that hash, and a second fetch must find them all with
    /// no network (docs/releasing.md, "Dependencies and their tags").
    fn makePackages(w: *StepsWorld) !bool {
        const c = w.c;
        const a = c.arena;
        const io = c.io;
        const made = try w.packagesDir();
        const tmp = try std.fs.path.join(a, &.{ w.dir, "packages.tmp" });
        for ([_][]const u8{ made, tmp }) |d| Io.Dir.cwd().deleteTree(io, d) catch {};
        defer Io.Dir.cwd().deleteTree(io, tmp) catch {};
        const checkout = try std.fs.path.join(a, &.{ tmp, "src" });
        try Io.Dir.cwd().createDirPath(io, checkout);
        // A tree of the commit of its own: the nightly's stays as it is.
        _ = try c.capture(null, &.{ "bash", "-o", "pipefail", "-c", "git -C \"$1\" archive \"$2\" | tar -xf - -C \"$3\"", "tree", c.paths.repo, w.commit, checkout });
        const fetch = [_][]const u8{ "build", "--fetch=all", "-j2" };
        const from_network = try c.zigIn(checkout, &.{
            "env",
            try std.fmt.allocPrint(a, "ZIG_GLOBAL_CACHE_DIR={s}/first", .{tmp}),
            try std.fmt.allocPrint(a, "ZIG_LOCAL_PKG_DIR={s}/first-trees", .{tmp}),
        }, &fetch);
        try c.exec(from_network.cwd, from_network.argv);

        const fetched = try std.fs.path.join(a, &.{ tmp, "first", "p" });
        var names: std.ArrayList([]const u8) = .empty;
        {
            var dir = try Io.Dir.cwd().openDir(io, fetched, .{ .iterate = true });
            defer dir.close(io);
            var it = dir.iterate();
            while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".tar.gz")) try names.append(a, try a.dupe(u8, entry.name));
        }
        std.mem.sort([]const u8, names.items, {}, struct {
            fn lessThan(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.lessThan);
        for (w.release.packages) |hash| {
            const name = try std.fmt.allocPrint(a, "{s}.tar.gz", .{hash});
            for (names.items) |n| {
                if (std.mem.eql(u8, n, name)) break;
            } else {
                c.log.line("the package {s} of build.zig.zon was not fetched", .{hash});
                return false;
            }
        }
        // One cache for all of them, without its packages each time: in a new
        // one Zig first compiles its fetch program, for 90 s.
        const own = try std.fs.path.join(a, &.{ tmp, "own" });
        var sums: std.ArrayList(u8) = .empty;
        const second = try std.fs.path.join(a, &.{ tmp, "second", "p" });
        try Io.Dir.cwd().createDirPath(io, second);
        for (names.items) |name| {
            const file = try std.fs.path.join(a, &.{ fetched, name });
            Io.Dir.cwd().deleteTree(io, try std.fs.path.join(a, &.{ own, "p" })) catch {};
            const asked = try c.zigIn(checkout, &.{ "env", try std.fmt.allocPrint(a, "ZIG_GLOBAL_CACHE_DIR={s}", .{own}) }, &.{ "fetch", file });
            const hash = try c.capture(asked.cwd, asked.argv);
            if (!std.mem.eql(u8, hash, name[0 .. name.len - ".tar.gz".len])) {
                c.log.line("the package {s} gives back another hash: {s}", .{ name, hash });
                return false;
            }
            var hex: [64]u8 = undefined;
            try window_common.sha256File(io, file, &hex);
            try sums.print(a, "{s}  {s}\n", .{ &hex, name });
            try Io.Dir.cwd().copyFile(file, Io.Dir.cwd(), try std.fs.path.join(a, &.{ second, name }), io, .{});
        }
        // Nobody listens on port 9: whatever still asks the network fails.
        const dead = "http://127.0.0.1:9";
        const from_cache = try c.zigIn(checkout, &.{
            "env",
            "https_proxy=" ++ dead,
            "http_proxy=" ++ dead,
            "HTTPS_PROXY=" ++ dead,
            "HTTP_PROXY=" ++ dead,
            "ALL_PROXY=" ++ dead,
            try std.fmt.allocPrint(a, "ZIG_GLOBAL_CACHE_DIR={s}/second", .{tmp}),
            try std.fmt.allocPrint(a, "ZIG_LOCAL_PKG_DIR={s}/second-trees", .{tmp}),
        }, &fetch);
        try c.exec(from_cache.cwd, from_cache.argv);
        try Io.Dir.cwd().rename(second, Io.Dir.cwd(), made, io);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ made, "SHA256SUMS" }), .data = sums.items });
        c.log.line("{d} packages in {s}: each has its own hash, and a build finds them all with no network", .{ names.items.len, made });
        return true;
    }

    /// The engine's archives on both hosts, against the published ones; the
    /// toolchain's release; and that the signing host can build and sign.
    fn checkHosts(w: *StepsWorld) !bool {
        const c = w.c;
        const a = c.arena;
        var good = true;
        const engine_tag = "v8-prebuilt-" ++ engine_version;
        const listed = try c.capture(null, &.{ c.gh, "release", "view", engine_tag, "--repo", repo_slug, "--json", "assets", "-q", ".assets[] | .name + \" \" + (.digest // \"\")" });
        for ([_]targets.Builder{ .linux, .macos }) |builder| {
            var names: std.ArrayList([]const u8) = .empty;
            for (targets.all) |t| if (t.builder == builder) try names.append(a, t.name);
            const archives = release_checks.publishedArchives(a, engine_version, names.items, listed) catch {
                c.log.line("{s} does not have a static archive for each target", .{engine_tag});
                return false;
            };
            const where = if (builder == .linux) "this host" else c.mac_host;
            const said = try w.answers(if (builder == .linux) null else c.mac_host, try release_checks.engineScript(a, engine_version, archives));
            for (try release_checks.problems(a, said, names.items)) |p| {
                c.log.line("the engine's archives on {s}: {s}", .{ where, p });
                good = false;
            }
        }
        const pinned = try w.at("tools/zig_toolchain.zig");
        const marker = "pub const pinned_version = \"";
        const start = (std.mem.indexOf(u8, pinned, marker) orelse return error.NoToolchain) + marker.len;
        const zig_version = pinned[start .. std.mem.indexOfScalarPos(u8, pinned, start, '"') orelse return error.NoToolchain];
        // A tag's name has no `+`.
        const toolchain = try std.mem.replaceOwned(u8, a, try std.fmt.allocPrint(a, "toolchain-zig-{s}", .{zig_version}), "+", ".");
        const kept = c.capture(null, &.{ c.gh, "release", "view", toolchain, "--repo", repo_slug, "--json", "assets", "-q", ".assets | length" }) catch "0";
        if (std.mem.eql(u8, kept, "0")) {
            c.log.line("no release {s} keeps the toolchain that builds this commit", .{toolchain});
            good = false;
        }
        checkSigningHost(c) catch {
            good = false;
        };
        return good;
    }

    /// What a script says on this host, or on another over ssh.
    fn answers(w: *StepsWorld, host: ?[]const u8, script: []const u8) ![]const u8 {
        const c = w.c;
        const argv: []const []const u8 = if (host) |h| &.{ "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", h, try remote_shell.bashCommand(c.arena, script) } else &.{ "bash", "-c", script };
        const result = try std.process.run(c.arena, c.io, .{ .argv = argv });
        return result.stdout;
    }

    /// From the published files alone (docs/releasing.md, "Verifying a
    /// release"): in an empty container on this host, and in a home directory of
    /// its own on an arm64 host and on a Mac, neither of which built them.
    /// CRANE_CHECK_ARM64 and CRANE_CHECK_MAC name those two.
    fn checkPublished(w: *StepsWorld) !bool {
        const c = w.c;
        const a = c.arena;
        const listed = try c.capture(null, &.{ "git", "ls-remote", "--tags", repo_url });
        const previous = changes.previousRelease(try targets.tagNames(a, listed), w.tag);
        const version: release_checks.Version = .{ .version = w.release.version, .short = w.commit[0..9], .previous = if (previous) |p| p[1..] else null };
        const container = try release_checks.inContainer(a, try remote_shell.shellQuote(a, try release_checks.linuxScript(a, .container, version)));
        const Place = struct { name: []const u8, host: ?[]const u8, script: []const u8, wanted: []const []const u8 };
        var places: std.ArrayList(Place) = .empty;
        try places.append(a, .{ .name = "linux-x86_64", .host = null, .script = container, .wanted = release_checks.linuxAnswers(version) });
        var good = true;
        for ([_]struct { env: []const u8, name: []const u8, script: []const u8, wanted: []const []const u8 }{
            .{ .env = "CRANE_CHECK_ARM64", .name = "linux-arm64", .script = try release_checks.linuxScript(a, .home, version), .wanted = release_checks.linuxAnswers(version) },
            .{ .env = "CRANE_CHECK_MAC", .name = "macOS", .script = try release_checks.macScript(a, version), .wanted = &release_checks.mac_answers },
        }) |p| {
            if (c.env.get(p.env)) |host| {
                try places.append(a, .{ .name = p.name, .host = host, .script = p.script, .wanted = p.wanted });
            } else {
                c.log.line("{s} is not checked: {s} names no host for it", .{ p.name, p.env });
                good = false;
            }
        }
        for (places.items) |p| {
            const found = try release_checks.problems(a, try w.answers(p.host, p.script), p.wanted);
            for (found) |why| c.log.line("{s}: {s}", .{ p.name, why });
            if (found.len == 0) c.log.line("{s}: {s}: right", .{ p.name, try std.mem.join(a, ", ", p.wanted) }) else good = false;
        }
        return good;
    }
};

/// The units in tools/release/systemd/, into the user's systemd directory,
/// and the timer enabled.
fn installUnits(c: *Context) !void {
    const io = c.io;
    const dest = try std.fs.path.join(c.arena, &.{ c.paths.home, ".config", "systemd", "user" });
    try Io.Dir.cwd().createDirPath(io, dest);
    for ([_][]const u8{ "crane-nightly.service", "crane-nightly.timer" }) |unit| {
        const from = try std.fs.path.join(c.arena, &.{ c.paths.repo, "tools", "release", "systemd", unit });
        const to = try std.fs.path.join(c.arena, &.{ dest, unit });
        if (c.dry_run) {
            c.log.line("install-units (dry run): would copy {s} to {s}", .{ from, to });
            continue;
        }
        try Io.Dir.cwd().copyFile(from, Io.Dir.cwd(), to, io, .{});
        c.log.line("install-units: {s}", .{to});
    }
    if (c.dry_run) return;
    try c.exec(null, &.{ "systemctl", "--user", "daemon-reload" });
    try c.exec(null, &.{ "systemctl", "--user", "enable", "--now", "crane-nightly.timer" });
    try c.exec(null, &.{ "systemctl", "--user", "list-timers", "crane-nightly.timer" });
}

/// crane-lib fetched as a dependency by URL and hash: see the file's comment.
/// Answers what the processes of its build held together, in MB.
fn packageCheck(c: *Context, repo: []const u8, source: []const u8, engine_dir: []const u8, cache: ?[]const u8, pid: ?*std.atomic.Value(i64)) !u64 {
    const io = c.io;
    const a = c.arena;
    const held = try c.slot("release-package-check");
    defer c.releaseSlot(held);
    const cwd = try Io.Dir.cwd().realPathFileAlloc(io, ".", a);
    const abs_source = if (std.fs.path.isAbsolute(source)) source else try std.fs.path.join(a, &.{ cwd, source });
    const abs_repo = if (std.fs.path.isAbsolute(repo)) repo else try std.fs.path.join(a, &.{ cwd, repo });
    const work = try std.fs.path.join(a, &.{ abs_repo, "tmp", "package-check" });
    Io.Dir.cwd().deleteTree(io, work) catch {};
    const consumer = try std.fs.path.join(a, &.{ work, "consumer" });
    try Io.Dir.cwd().createDirPath(io, try std.fs.path.join(a, &.{ consumer, "src" }));
    const example = try std.fs.path.join(a, &.{ abs_repo, "examples", "zig-consumer" });
    for ([_][]const u8{ "build.zig", "src/main.zig", "src/capi_main.zig" }) |file| {
        try Io.Dir.cwd().copyFile(try std.fs.path.join(a, &.{ example, file }), Io.Dir.cwd(), try std.fs.path.join(a, &.{ consumer, file }), io, .{});
    }
    const url = try std.fmt.allocPrint(a, "file://{s}", .{abs_source});
    // The hash from a throwaway global cache: Zig 0.17's `zig fetch` reports
    // the hash of the package with its tarball's one top-level directory
    // stripped, but stores the unstripped tree in the cache's p/, where the
    // consumer's build then finds it, unpacks it with the extra directory
    // and fails on a hash mismatch (lane rel2, 2026-11-27, with sqlite.org's
    // tarball). The consumer's build fetches the URL itself, and stores it
    // right.
    const fetch_cache = try std.fs.path.join(a, &.{ work, "fetch-cache" });
    const fetch = try c.zigIn(consumer, &.{ "env", try std.fmt.allocPrint(a, "ZIG_GLOBAL_CACHE_DIR={s}", .{fetch_cache}) }, &.{ "fetch", url });
    const fetched = try c.capture(fetch.cwd, fetch.argv);
    const hash = std.mem.trim(u8, fetched[(std.mem.lastIndexOfScalar(u8, fetched, '\n') orelse 0)..], " \n");
    c.log.line("package-check: {s} is {s}", .{ url, hash });
    // The example's build.zig.zon, with crane named by URL and hash.
    const zon = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(a, &.{ example, "build.zig.zon" }), a, .limited(64 << 10));
    const by_path = ".path = \"../..\",";
    const at = std.mem.indexOf(u8, zon, by_path) orelse return error.ExampleNamesCraneOtherwise;
    const by_hash = try std.fmt.allocPrint(a, ".url = \"{s}\",\n            .hash = \"{s}\",", .{ url, hash });
    const rewritten = try std.mem.concat(a, u8, &.{ zon[0..at], by_hash, zon[at + by_path.len ..] });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ consumer, "build.zig.zon" }), .data = rewritten });
    const own_cache: []const []const u8 = if (cache) |dir| &.{ "--cache-dir", dir } else &.{};
    const build = try c.zigIn(consumer, &.{}, try std.mem.concat(a, []const u8, &.{ &.{ "build", "test", "-j2", try std.fmt.allocPrint(a, "-Dv8-dir={s}", .{engine_dir}) }, own_cache }));
    const held_mb = try c.make(build.cwd, build.argv, try std.fs.path.join(a, &.{ work, "build.log" }), pid);
    c.log.line("package-check: OK - crane fetched by URL and hash built both consumers, and both ran", .{});
    Io.Dir.cwd().deleteTree(io, work) catch {};
    return held_mb;
}

/// The runner's label and name, the ones tools/release/workflows.zig holds
/// the workflows to.
const runner_label = workflows.runner_label;
const runner_name = workflows.runner_name;

/// The self-hosted runner: see the file's comment.
fn installRunner(c: *Context, repo: []const u8) !void {
    const io = c.io;
    const a = c.arena;
    const dir = try std.fs.path.join(a, &.{ c.paths.home, "actions-runner" });
    const configured = if (Io.Dir.cwd().access(io, try std.fs.path.join(a, &.{ dir, ".runner" }), .{})) |_| true else |_| false;
    if (!configured) {
        // GitHub's runner release: its tag and the SHA-256 its notes give for
        // the linux-x64 tarball (`<!-- BEGIN SHA linux-x64 -->...<!-- END SHA
        // linux-x64 -->`).
        const release_json = try c.capture(null, &.{ c.gh, "api", "repos/actions/runner/releases/latest" });
        const Release = struct { tag_name: []const u8, body: []const u8 };
        const release = try std.json.parseFromSliceLeaky(Release, a, release_json, .{ .ignore_unknown_fields = true });
        const version = if (std.mem.startsWith(u8, release.tag_name, "v")) release.tag_name[1..] else release.tag_name;
        const begin = "<!-- BEGIN SHA linux-x64 -->";
        const at = std.mem.indexOf(u8, release.body, begin) orelse return error.NoPublishedSha;
        const sha = release.body[at + begin.len ..][0..64];
        const tarball = try std.fmt.allocPrint(a, "actions-runner-linux-x64-{s}.tar.gz", .{version});
        const url = try std.fmt.allocPrint(a, "https://github.com/actions/runner/releases/download/v{s}/{s}", .{ version, tarball });
        c.log.line("install-runner: {s} (published SHA-256 {s})", .{ url, sha });
        if (!c.dry_run) try downloadAndConfigure(c, dir, tarball, url, sha);
    } else c.log.line("install-runner: {s} is configured already", .{dir});
    // The runner takes jobs once run.sh starts (the unit below): first, the
    // job hooks that give every job a pool slot, and no queued run whose
    // definition would run here without one.
    try installHooks(c, dir);
    try cancelUnsafeRuns(c);
    if (c.dry_run) return;
    const dest = try std.fs.path.join(a, &.{ c.paths.home, ".config", "systemd", "user" });
    try Io.Dir.cwd().createDirPath(io, dest);
    const unit = "crane-ci-runner.service";
    try Io.Dir.cwd().copyFile(try std.fs.path.join(a, &.{ repo, "tools", "release", "systemd", unit }), Io.Dir.cwd(), try std.fs.path.join(a, &.{ dest, unit }), io, .{});
    try c.exec(null, &.{ "systemctl", "--user", "daemon-reload" });
    try c.exec(null, &.{ "systemctl", "--user", "enable", "--now", unit });
    try c.exec(null, &.{ "systemctl", "--user", "--no-pager", "status", unit });
    // A job hook is an always() step, and the runner never cancels one
    // (actions/runner src/Runner.Worker/StepsRunner.cs re-tests a running
    // step's condition on a cancel; docs/adrs/1751-runner-job-hooks.md:
    // hooks "always() execute"), so `gh run cancel` leaves a job waiting
    // in its hook for a window to end; force-cancel bypasses always()
    // (main's ruling, 6:19 PM ET 2026-11-28).
    c.log.line("install-runner: to cancel a job waiting in its hook: gh api -X POST repos/" ++ repo_slug ++ "/actions/runs/<id>/force-cancel", .{});
}

/// The runner's release tarball into `dir`, checked against its published
/// SHA-256, and the runner registered with a token from the gh here.
fn downloadAndConfigure(c: *Context, dir: []const u8, tarball: []const u8, url: []const u8, sha: []const u8) !void {
    const io = c.io;
    const a = c.arena;
    try Io.Dir.cwd().createDirPath(io, dir);
    const path = try std.fs.path.join(a, &.{ dir, tarball });
    try c.exec(null, &.{ "curl", "-fsSL", "-o", path, url });
    var hex: [64]u8 = undefined;
    try window_common.sha256File(io, path, &hex);
    if (!std.mem.eql(u8, &hex, sha)) {
        c.log.line("install-runner: {s} has SHA-256 {s}, not the published {s}", .{ tarball, &hex, sha });
        return error.ShaMismatch;
    }
    try c.exec(dir, &.{ "tar", "-xzf", tarball });
    try Io.Dir.cwd().deleteFile(io, path);
    const token = try c.capture(null, &.{ c.gh, "api", "-X", "POST", "repos/" ++ repo_slug ++ "/actions/runners/registration-token", "--jq", ".token" });
    try c.exec(dir, &.{ "./config.sh", "--unattended", "--url", "https://github.com/" ++ repo_slug, "--token", token, "--name", runner_name, "--labels", runner_label, "--work", "_work", "--replace" });
}

/// Cancel each queued run whose workflow, as its own commit defines it,
/// would run on this runner without a pool build slot
/// (workflows.unsafeOnRunner): GitHub runs a workflow as its triggering
/// commit defines it, so a run queued before the slot claim landed runs
/// unslotted (run 46161194646, queued at a17f3145e, lane rel2, 2026-11-28).
/// A definition that cannot be read stops the install: the runner does not
/// come online beside a run nobody checked. A dry run only lists them.
fn cancelUnsafeRuns(c: *Context) !void {
    const a = c.arena;
    var checked: usize = 0;
    var unsafe: usize = 0;
    for ([_][]const u8{ "queued", "pending", "waiting", "requested" }) |status| {
        const json = try c.capture(null, &.{ c.gh, "api", try std.fmt.allocPrint(a, "repos/" ++ repo_slug ++ "/actions/runs?status={s}&per_page=100", .{status}) });
        for (try workflows.parseRuns(a, json)) |run| {
            if (!std.mem.startsWith(u8, run.path, ".github/workflows/")) continue;
            checked += 1;
            const definition = c.capture(null, &.{ c.gh, "api", "-H", "Accept: application/vnd.github.raw", try std.fmt.allocPrint(a, "repos/" ++ repo_slug ++ "/contents/{s}?ref={s}", .{ run.path, run.head_sha }) }) catch |err| {
                c.log.line("install-runner: run {d} ({s}): {s} at {s} cannot be read; not starting the runner beside it", .{ run.id, run.name, run.path, run.head_sha[0..@min(run.head_sha.len, 9)] });
                return err;
            };
            if (!workflows.unsafeOnRunner(try workflows.read(a, definition))) continue;
            unsafe += 1;
            c.log.line("install-runner: run {d} ({s}, {s}) is defined by {s} at {s}, whose job on this runner takes no pool build slot: {s}", .{ run.id, run.name, run.status, run.path, run.head_sha[0..@min(run.head_sha.len, 9)], if (c.dry_run) "it would be cancelled" else "cancelling it" });
            if (c.dry_run) continue;
            try c.exec(null, &.{ c.gh, "run", "cancel", try std.fmt.allocPrint(a, "{d}", .{run.id}), "--repo", repo_slug });
        }
    }
    c.log.line("install-runner: {d} queued run{s} checked, {d} unsafe on this runner", .{ checked, if (checked == 1) "" else "s", unsafe });
}

/// The builder's user name: USER, else LOGNAME, else the home's last
/// component (scan.forbidden).
fn builderUser(c: *Context) ?[]const u8 {
    return c.env.get("USER") orelse c.env.get("LOGNAME");
}

/// Every file of `asset` scanned for the paths of the builder whose home is
/// `home` (tools/release/scan.zig), each finding logged with the string it
/// was seen in. Answers the number of findings.
fn scanAsset(c: *Context, asset: []const u8, home: []const u8, user: ?[]const u8) !usize {
    const patterns = try scan.forbidden(c.arena, home, user);
    var files: usize = 0;
    const findings = try scan.scanTarball(c.arena, c.gpa, c.io, asset, patterns, &files);
    if (findings.len == 0) {
        c.log.line("scan: {s}: {d} files, none names this build machine ({d} strings looked for)", .{ asset, files, patterns.len });
        return 0;
    }
    var text: Io.Writer.Allocating = .init(c.arena);
    try scan.report(findings, &text.writer);
    c.log.line("scan: {s}: {d} files; BUILDER PATHS ({d} findings):\n{s}", .{ asset, files, findings.len, std.mem.trimEnd(u8, text.written(), "\n") });
    return findings.len;
}

/// `scan <asset>... [--home=<dir>] [--user=<name>]`: see the file's comment.
/// Exit status 1 when any asset names the builder.
fn scanCommand(c: *Context, args: []const []const u8) !u8 {
    var home = c.paths.home;
    var user = builderUser(c);
    var assets: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        if (std.mem.startsWith(u8, arg, "--home=")) {
            home = arg["--home=".len..];
        } else if (std.mem.startsWith(u8, arg, "--user=")) {
            user = arg["--user=".len..];
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            try assets.append(c.arena, arg);
        } else {
            c.log.line("crane_release: scan: {s}: unknown argument", .{arg});
            return 2;
        }
    }
    if (assets.items.len == 0) {
        c.log.line("crane_release: scan needs at least one asset", .{});
        return 2;
    }
    var found: usize = 0;
    for (assets.items) |asset| found += scanAsset(c, asset, home, user) catch |err| {
        c.log.line("scan: {s}: {t}", .{ asset, err });
        return 1;
    };
    return if (found == 0) 0 else 1;
}

/// Refuses to begin without the release root, which root makes once.
fn findRoot(c: *Context) !void {
    Io.Dir.cwd().access(c.io, c.paths.root_dir, .{}) catch {
        c.log.line("crane_release: the release root {s} does not exist; root makes it once: sudo install -d -o $USER {s}", .{ c.paths.root_dir, c.paths.root_dir });
        return error.NoReleaseRoot;
    };
}

/// The neutral root (targets.Root), ready for a build: it exists - root
/// made it once, owned by this user - and holds the release's caches and
/// its two links, `zig-lib` to the lib directory of the zig this run uses
/// (`zig env`) and `v8` to the V8 archives (~/crane-release-assets/v8, or
/// CRANE_RELEASE_V8). A link already right is kept. `tree` is the checkout that
/// is built, at its commit already: the Zig that it pins is the one that is asked.
fn prepareRoot(c: *Context, tree: []const u8) !void {
    const io = c.io;
    const r = c.paths.root;
    try findRoot(c);
    // The toolchain's own lib directory, not one ZIG_LIB_DIR already names.
    const asked = try c.zigIn(tree, &.{ "env", "-u", "ZIG_LIB_DIR" }, &.{"env"});
    const printed_lib_dir = targets.libDirFromZigEnv(try c.capture(asked.cwd, asked.argv)) orelse {
        c.log.line("crane_release: `{s}` names no lib_dir", .{try std.mem.join(c.arena, " ", asked.argv)});
        return error.NoZigLibDir;
    };
    // Relative when the toolchain is under the directory that `zig env` ran in
    // (targets.absoluteLibDir).
    const lib_dir = try targets.absoluteLibDir(c.arena, asked.cwd, printed_lib_dir);
    // CRANE_RELEASE_V8: another directory of <version>/<target>-static
    // archives (a proof build on a host that is not a release host).
    const engine_dir = c.env.get("CRANE_RELEASE_V8") orelse try std.fs.path.join(c.arena, &.{ c.paths.assets, "v8" });
    try targets.prepareRoot(io, r, lib_dir, engine_dir, c.log);
}

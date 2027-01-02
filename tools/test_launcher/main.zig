//! Crane's test launcher: runs ONE compiled Zig test executable as many
//! child processes, in seeded batches, and classifies every failure.
//!
//!   test_launcher <test-exe> [--jobs=N] [--batch=B] [--seed=S] [--no-shuffle]
//!                 [--timeout=SECONDS] [--alone-runs=R] [--only-batch=K]
//!                 [--filter=PATTERN]... [--out=FILE.jsonl] [--list] ...
//!
//! `zig build test` runs every test executable through this, in server mode
//! (`--listen=-`, server.zig): the build runner talks the Zig test-runner
//! protocol to the launcher as it would to the executable. Run by hand, it
//! prints its own report.
//!
//! Why, and from whom (tmp/plans/test-architecture-recommendation.md):
//! Chromium's base/test/launcher (10 tests per child process, 1 for browser
//! tests, one job per core, a failed test retried alone), V8's run-tests.py
//! (one seed per run, passed to every test, reruns with the same seed) and
//! WebKit's api-tests runner (restart after a crash, blame the test). Unlike
//! WebKit's and Gecko's shuffles, ours is seeded and printed, so a failure
//! replays; unlike all of them, a test that passes only on retry is not a
//! pass.
//!
//! Batch size 1 gives per-test process isolation from the one compiled
//! suite binary (the retired `-Dtest-isolation=file` compiled 1,592
//! executables for less); batch 0 runs the whole suite in one process.
//!
//! The seed: `zig build test` uses one derived from the test executable's
//! bytes (`--launch-seed=digest`, the server-mode default), so an unchanged
//! executable gets the same plan and the build runner's cache can skip it;
//! explicit shuffled runs pass `--launch-seed=random` (or a value). Either
//! way the seed is printed with a replay command.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const plan_mod = @import("plan.zig");
const sched = @import("scheduler.zig");
const child_mod = @import("child.zig");
const report = @import("report.zig");
const server_mod = @import("server.zig");
const Slots = @import("slots.zig").Slots;
const verify_mod = @import("verify.zig");
const filter_mod = @import("filter.zig");
const written_mod = @import("written.zig");
const asked_mod = @import("asked.zig");
const spawn_mod = @import("spawn.zig");
const instructions = @import("instructions.zig");

test {
    _ = plan_mod;
    _ = sched;
    _ = child_mod;
    _ = report;
    _ = server_mod;
    _ = @import("slots.zig");
    _ = @import("spawn.zig");
    _ = @import("standing.zig");
    _ = verify_mod;
    _ = filter_mod;
    _ = written_mod;
    _ = asked_mod;
    _ = @import("filter_check.zig");
    _ = instructions;
    _ = Args;
    // Analyse main, so `zig build test` catches what only the executable uses.
    _ = &main;
}

/// Where the run's seed comes from.
const SeedSpec = union(enum) {
    /// A hash of the test executable's bytes: the same executable, the same
    /// plan (what `zig build test` uses, so its cache holds).
    digest,
    /// Fresh, printed.
    random,
    value: u64,

    fn parse(text: []const u8) !SeedSpec {
        if (std.mem.eql(u8, text, "digest")) return .digest;
        if (std.mem.eql(u8, text, "random")) return .random;
        return .{ .value = try plan_mod.parseSeed(text) };
    }
};

/// ThreadSanitizer's slowdown, for the per-test timeout: tests-dom's 642
/// tests took 153 s of test time plain and 1,413 s under TSAN on chat.local
/// (9.2x; the heaviest 30.6 s -> past 300 s, lane tsan1, 2026-11-02). Gecko
/// gives TSAN 120 s where a plain run gets 45 s (tmp/analysis/test-research/
/// gecko.md). The timeout is there to catch hangs: 4x (1,200 s by default)
/// leaves the heaviest test of tests-dom four times its TSAN time.
const tsan_timeout_factor = 4;

const Args = struct {
    exe: ?[]const u8 = null,
    jobs: ?u32 = null,
    batch: u32 = 10,
    /// `--seed=`; in server mode the build runner passes its own `--seed=`,
    /// which is ignored there (only `--launch-seed=` counts).
    seed: ?SeedSpec = null,
    launch_seed: ?SeedSpec = null,
    shuffle: bool = true,
    timeout_s: u32 = 60,
    slow_factor: u32 = 4,
    alone_runs: u8 = 2,
    /// `--chance-runs=R` (scheduler.Options.chance_runs).
    chance_runs: u32 = 0,
    only_batch: ?u32 = null,
    /// `--filter=PATTERN`, repeatable: run-time selection (filter.zig) - a
    /// test runs when any pattern matches its whole name (`*`: any run of
    /// characters), or in a grouped executable its name without its group's
    /// prefix. None: every test.
    filters: []const []const u8 = &.{},
    /// `--own=NAME`: the tests of the program's own file, NAME.zig, are run, and those of the files that it imports are left to the programs
    /// of theirs (GitHub #2043: some ran in twelve). That each such file has one is `zig build check-src-tests`' to say, which asks the same
    /// programs for their `--list` with the same `--own` (tools/src_test_reach.zig).
    own: ?[]const u8 = null,
    /// `--filter-note=PATH`: where the run writes how many tests the patterns
    /// took (filter.zig `Note`).
    filter_note: ?[]const u8 = null,
    /// `--asked-note=PATH`: where the run writes which tests asked for the setting of the suite's second run (asked.zig).
    asked_note: ?[]const u8 = null,
    /// `--asked-of=PATH`: the note of the first run. Who passed there and never asked is left out; all run where it says nothing of this program and seed.
    asked_of: ?[]const u8 = null,
    /// `--asked-all`: with `asked_of`, nobody is left out, and one who never asked and does not pass as in the first run fails this one.
    asked_all: bool = false,
    out: ?[]const u8 = null,
    timings: ?[]const u8 = null,
    slots_dir: ?[]const u8 = null,
    cache_dir: ?[]const u8 = null,
    name: ?[]const u8 = null,
    slow: []const []const u8 = &.{},
    list: bool = false,
    listen: bool = false,
    /// The executable is built with ThreadSanitizer (-Dsanitize-thread).
    sanitize_thread: bool = false,
    tsan_suppressions: ?[]const u8 = null,
    /// `--tsan-symbolizer=PATH`: what names the functions of its reports
    /// (tools/symbolizer.zig).
    tsan_symbolizer: ?[]const u8 = null,
    /// The many-Browsers variant (-Dmany-browsers).
    many_browsers: bool = false,
    /// Tests that need their process to themselves (`--alone=NAME`, each with
    /// the `--alone-reason=` after it): under --many-browsers each runs in a
    /// process of its own, with no busy Browser beside it, and the run names
    /// each with its reason - declared, never a silent skip (build.zig
    /// suite_configs `alone`).
    alone: []const Declared = &.{},
    /// Tests that hold much memory (`--heavy=NAME`, each with the `--heavy-reason=`
    /// after it): each runs in a process of its own, and one of them at a time in
    /// the whole build (build.zig suite_configs `heavy`, GitHub #2160).
    heavy: []const Declared = &.{},
    /// Tests excluded from the ThreadSanitizer variant (`--tsan-skip=NAME`,
    /// each with the `--tsan-skip-reason=` after it): under
    /// --sanitize-thread each is not run - reported as skipped - and the run
    /// names it with its reason. Only a test whose subject is real time
    /// itself, which the instrumentation's slowdown changes (V8's status
    /// files SKIP such tests under tsan); a test that merely waits on a time
    /// budget is fixed to wait on its condition instead (build.zig
    /// suite_configs `tsan_skip`).
    tsan_skip: []const Declared = &.{},
    /// The held-loop variant (-Dheld-loop=MS; `--held-loop=MS`): each call
    /// that turns a Browser's event loop loses its own time before its first
    /// turn, this many milliseconds at most (child.zig `held_loop_variable`).
    held_loop: ?u32 = null,
    /// Report every non-pass without failing (server.Session.report_only).
    report_only: bool = false,
    /// Verify mode (verify.zig): the tests whose names start with any of
    /// these, `verify_batched` times in one process and `verify_alone` times
    /// each alone.
    verify: []const []const u8 = &.{},
    verify_batched: u32 = 10,
    verify_alone: u32 = 5,
    /// A verify prefix no test of this executable starts with is not a
    /// failure (`--verify-may-miss`): build.zig hands a src/ module root's
    /// executable every verify file under its root's directory, and a file
    /// of another module there has none of its tests - the executable of the
    /// module that owns the file verifies it.
    verify_may_miss: bool = false,
    /// `--verify-touched=`: what the change itself adds or changes among them, by `written.idOf`
    /// of a test's title, with commas. Null: nobody said it, and every test counts as such.
    verify_touched: ?[]const u8 = null,
    /// Groups that keep their own batching (`--group=PREFIX=B`): one
    /// executable holding several suites' tests (build.zig's one-binary
    /// layout) batches each suite as its own executable was - B tests per
    /// process, 0 for the whole group in one - and never puts two groups'
    /// tests in one process. A test is in the group of the longest prefix
    /// its name starts with; a test in none is batched with `--batch`.
    groups: []const Group = &.{},
    /// Tests that never run beside the busy Browser (`--plain=PREFIX`): a
    /// suite whose own executable links no V8, so the many-Browsers variant
    /// never ran one beside it there.
    plain: []const []const u8 = &.{},
    /// Variables set in every process the launcher starts (`--child-env=
    /// NAME=VALUE`, repeatable), over its own environment. A build sets a
    /// child's variable this way rather than in the launcher's environment:
    /// Zig 0.17 copies the whole configure-time environment into a Run step
    /// that sets one variable, and a cached configuration then hands a later
    /// build that stale environment (build.zig's engine-late run; lane cfg1).
    child_env: []const [2][]const u8 = &.{},
    /// The executable is built without debug information (`--stripped`,
    /// build.zig's -Dstrip-tests): a failure says that its trace has no line
    /// numbers, and how to get them (`stripped_note`).
    stripped: bool = false,
    /// A compiler that stays has put changes into the executable
    /// (`--patched=FILE`, build.zig's -Dstay): a failure says that the lines of
    /// its trace may be others (`patched_note`). The file has other bytes when
    /// the executable has, and is read for the digest seed in its place: such an
    /// executable has some hundred megabytes, and one follows each edit.
    patched: ?[]const u8 = null,
    /// The executable's root file (`--written=FILE`, build.zig's -Dstay): its
    /// tests are compared with those that its files have (written.zig).
    written: ?[]const u8 = null,
    /// The directory of its root file (`--files=DIR`): what the files there say
    /// of their tests has to have each of the executable's, since build.zig's
    /// -Dtest-filter does not make one for a test that no file says (written.zig `unsaid`).
    files: ?[]const u8 = null,

    fn parse(arena: std.mem.Allocator, args: []const []const u8) !Args {
        var a: Args = .{};
        var slow: std.ArrayList([]const u8) = .empty;
        var verify: std.ArrayList([]const u8) = .empty;
        var alone: std.ArrayList(Declared) = .empty;
        var heavy: std.ArrayList(Declared) = .empty;
        var tsan_skip: std.ArrayList(Declared) = .empty;
        var groups: std.ArrayList(Group) = .empty;
        var plain: std.ArrayList([]const u8) = .empty;
        var filters: std.ArrayList([]const u8) = .empty;
        var child_env: std.ArrayList([2][]const u8) = .empty;
        for (args) |arg| {
            if (value(arg, "--jobs=") orelse value(arg, "--parallel=")) |v| {
                // --parallel= too: the pool's crane-measure.sh rewrites it to
                // the runner share a run gets.
                a.jobs = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--batch=")) |v| {
                a.batch = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--seed=")) |v| {
                a.seed = try SeedSpec.parse(v);
            } else if (value(arg, "--launch-seed=")) |v| {
                a.launch_seed = try SeedSpec.parse(v);
            } else if (std.mem.eql(u8, arg, "--no-shuffle")) {
                a.shuffle = false;
            } else if (value(arg, "--timeout=")) |v| {
                a.timeout_s = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--slow-factor=")) |v| {
                a.slow_factor = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--slow=")) |v| {
                try slow.append(arena, v);
            } else if (value(arg, "--alone-runs=")) |v| {
                a.alone_runs = @min(try std.fmt.parseUnsigned(u8, v, 10), sched.max_alone_runs);
            } else if (value(arg, "--only-batch=")) |v| {
                a.only_batch = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--filter=")) |v| {
                if (v.len == 0) return error.EmptyFilter;
                try filters.append(arena, v);
            } else if (value(arg, "--own=")) |v| {
                if (v.len == 0) return error.EmptyOwn;
                a.own = v;
            } else if (value(arg, "--out=")) |v| {
                a.out = v;
            } else if (value(arg, "--timings=")) |v| {
                a.timings = v;
            } else if (value(arg, "--slots-dir=")) |v| {
                a.slots_dir = v;
            } else if (value(arg, "--cache-dir=")) |v| {
                a.cache_dir = v;
            } else if (value(arg, "--name=")) |v| {
                a.name = v;
            } else if (std.mem.eql(u8, arg, "--list")) {
                a.list = true;
            } else if (std.mem.eql(u8, arg, "--sanitize-thread")) {
                a.sanitize_thread = true;
            } else if (value(arg, "--tsan-suppressions=")) |v| {
                a.tsan_suppressions = v;
            } else if (value(arg, "--tsan-symbolizer=")) |v| {
                a.tsan_symbolizer = v;
            } else if (std.mem.eql(u8, arg, "--many-browsers")) {
                a.many_browsers = true;
            } else if (value(arg, "--chance-runs=")) |v| {
                a.chance_runs = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--heavy=")) |v| {
                try heavy.append(arena, .{ .name = v });
            } else if (value(arg, "--heavy-reason=")) |v| {
                if (heavy.items.len == 0) return error.HeavyReasonWithoutHeavy;
                heavy.items[heavy.items.len - 1].reason = v;
            } else if (value(arg, "--alone=")) |v| {
                try alone.append(arena, .{ .name = v });
            } else if (value(arg, "--alone-reason=")) |v| {
                if (alone.items.len == 0) return error.AloneReasonWithoutAlone;
                alone.items[alone.items.len - 1].reason = v;
            } else if (value(arg, "--held-loop=")) |v| {
                a.held_loop = try std.fmt.parseUnsigned(u32, v, 10);
                if (a.held_loop == 0) return error.HeldLoopWithoutTime;
            } else if (value(arg, "--tsan-skip=")) |v| {
                try tsan_skip.append(arena, .{ .name = v });
            } else if (value(arg, "--tsan-skip-reason=")) |v| {
                if (tsan_skip.items.len == 0) return error.TsanSkipReasonWithoutTsanSkip;
                tsan_skip.items[tsan_skip.items.len - 1].reason = v;
            } else if (std.mem.eql(u8, arg, "--report-only")) {
                a.report_only = true;
            } else if (std.mem.eql(u8, arg, "--stripped")) {
                a.stripped = true;
            } else if (value(arg, "--patched=")) |v| {
                a.patched = v;
            } else if (value(arg, "--written=")) |v| {
                a.written = v;
            } else if (value(arg, "--files=")) |v| {
                a.files = v;
            } else if (value(arg, "--verify=")) |v| {
                try verify.append(arena, v);
            } else if (value(arg, "--verify-batched=")) |v| {
                a.verify_batched = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--verify-alone=")) |v| {
                a.verify_alone = try std.fmt.parseUnsigned(u32, v, 10);
            } else if (value(arg, "--verify-touched=")) |v| {
                a.verify_touched = v;
            } else if (std.mem.eql(u8, arg, "--verify-may-miss")) {
                a.verify_may_miss = true;
            } else if (value(arg, "--group=")) |v| {
                try groups.append(arena, try Group.parse(v));
            } else if (value(arg, "--plain=")) |v| {
                if (v.len == 0) return error.EmptyPlainPrefix;
                try plain.append(arena, v);
            } else if (value(arg, "--child-env=")) |v| {
                const eq = std.mem.indexOfScalar(u8, v, '=') orelse return error.BadChildEnv;
                if (eq == 0) return error.BadChildEnv;
                try child_env.append(arena, .{ v[0..eq], v[eq + 1 ..] });
            } else if (value(arg, "--filter-note=")) |v| {
                a.filter_note = v;
            } else if (value(arg, "--asked-note=")) |v| {
                a.asked_note = v;
            } else if (value(arg, "--asked-of=")) |v| {
                a.asked_of = v;
            } else if (std.mem.eql(u8, arg, "--asked-all")) {
                a.asked_all = true;
            } else if (std.mem.eql(u8, arg, "--listen=-")) {
                a.listen = true;
            } else if (std.mem.startsWith(u8, arg, "--")) {
                return error.UnknownOption;
            } else if (a.exe == null) {
                a.exe = arg;
            } else return error.UnexpectedArgument;
        }
        if (a.exe == null) return error.MissingExecutable;
        if (a.tsan_suppressions != null and !a.sanitize_thread) return error.SuppressionsWithoutSanitizeThread;
        if (a.tsan_symbolizer != null and !a.sanitize_thread) return error.SymbolizerWithoutSanitizeThread;
        a.slow = slow.items;
        a.verify = verify.items;
        a.alone = alone.items;
        for (a.alone) |declared| if (declared.reason.len == 0) return error.AloneWithoutReason;
        a.heavy = heavy.items;
        for (a.heavy) |declared| if (declared.reason.len == 0) return error.HeavyWithoutReason;
        a.tsan_skip = tsan_skip.items;
        for (a.tsan_skip) |declared| if (declared.reason.len == 0) return error.TsanSkipWithoutReason;
        a.groups = groups.items;
        a.plain = plain.items;
        a.filters = filters.items;
        a.child_env = child_env.items;
        // Verify mode is a run of its own, with its own report: never the
        // build runner's protocol.
        if (a.verify.len != 0 and a.listen) return error.VerifyInServerMode;
        if (a.verify_may_miss and a.verify.len == 0) return error.VerifyMayMissWithoutVerify;
        return a;
    }

    fn value(arg: []const u8, comptime prefix: []const u8) ?[]const u8 {
        return if (std.mem.startsWith(u8, arg, prefix)) arg[prefix.len..] else null;
    }

    /// The per-test timeout in force: `--timeout`, times
    /// `tsan_timeout_factor` for an executable built with ThreadSanitizer.
    fn effectiveTimeout(a: Args) u32 {
        return if (a.sanitize_thread) a.timeout_s *| tsan_timeout_factor else a.timeout_s;
    }

    /// Whether its report goes to the error output, which the build shows as a step ends. In server mode the other one is the
    /// protocol; of a step that repeats tests, which expects an exit code alone, the build does not read the other one at all.
    fn saysOnStderr(self: Args) bool {
        return self.listen or self.verify.len != 0;
    }

    /// The seed spec in force: `--launch-seed=` first; then, outside server
    /// mode, `--seed=`; then the mode's default (server: digest; by hand:
    /// random).
    fn seedSpec(a: Args) SeedSpec {
        if (a.launch_seed) |s| return s;
        if (!a.listen) if (a.seed) |s| return s;
        return if (a.listen) .digest else .random;
    }
};

/// A group of an executable's tests that keeps its own batching
/// (`--group=PREFIX=B`, Args.groups).
pub const Group = struct {
    /// The tests whose names start with it: a suite's, "<dir>." in the
    /// one-binary layout's names ("html.editing2_join_test.test.joins").
    prefix: []const u8,
    /// Tests per process; 0: the whole group in one.
    batch: u32,

    /// "PREFIX=B": the batch size after the last '='.
    fn parse(v: []const u8) !Group {
        const eq = std.mem.lastIndexOfScalar(u8, v, '=') orelse return error.GroupWithoutBatch;
        if (eq == 0) return error.EmptyGroupPrefix;
        return .{ .prefix = v[0..eq], .batch = try std.fmt.parseUnsigned(u32, v[eq + 1 ..], 10) };
    }
};

/// Each test's group for the plan (`plan.Options.group`): 1 + the index in
/// `groups` of the longest prefix its name starts with, 0 for none.
fn assignGroups(arena: std.mem.Allocator, names: []const []const u8, groups: []const Group) ![]u16 {
    const out = try arena.alloc(u16, names.len);
    for (names, out) |n, *g| {
        g.* = 0;
        var best: usize = 0;
        for (groups, 1..) |group, i| {
            if (group.prefix.len > best and std.mem.startsWith(u8, n, group.prefix)) {
                best = group.prefix.len;
                g.* = @intCast(i);
            }
        }
    }
    return out;
}

/// Whether each test's name starts with one of `prefixes` (`--plain`).
fn markPrefixed(arena: std.mem.Allocator, names: []const []const u8, prefixes: []const []const u8) ![]bool {
    const out = try arena.alloc(bool, names.len);
    for (names, out) |n, *m| {
        m.* = false;
        for (prefixes) |p| if (std.mem.startsWith(u8, n, p)) {
            m.* = true;
            break;
        };
    }
    return out;
}

/// A test declared by name with its reason: one that needs its process to
/// itself (`--alone`), or one excluded from the ThreadSanitizer variant
/// (`--tsan-skip`).
pub const Declared = struct {
    /// The test's full name.
    name: []const u8,
    /// Why: what about it a second Browser, or the instrumentation's
    /// slowdown, would change. Required.
    reason: []const u8 = "",
};

const usage =
    \\usage: test_launcher <test-exe> [options]
    \\  --batch=B         tests per child process (default 10; 1 = per-test isolation; 0 = the whole suite)
    \\  --jobs=N          child processes at once (default: the CPU count; --parallel=N is the same)
    \\  --seed=S          the run's seed: decimal, 0x hex, `random` or `digest` (default: random, printed)
    \\  --launch-seed=S   the same, and the one that counts in server mode (default there: digest)
    \\  --no-shuffle      index order, as the build runner runs (batches still apply)
    \\  --timeout=S       per-test timeout in seconds (default 60)
    \\  --slow=NAME       a test (full name) declared slow: its timeout is --slow-factor times longer
    \\  --slow-factor=F   default 4 (Chromium's and V8's SLOW)
    \\  --alone-runs=R    re-runs of each failed test alone (default 2)
    \\  --only-batch=K    run only batch K of the plan the seed and batch size make
    \\  --filter=PATTERN  only the tests PATTERN matches, selected at run time (repeatable: any pattern):
    \\                    the whole name, `*` any run of characters - `mutation_test*` a file's tests,
    \\                    `*removes*` any name holding "removes", a full name one test; in a grouped
    \\                    executable also the name without its group's prefix (filter.zig)
    \\  --filter-note=FILE  write how many tests the patterns took (read by filter_check.zig)
    \\  --asked-note=FILE   write which tests asked for the setting of the suite's second run (asked.zig)
    \\  --asked-of=FILE     leave out who never asked, by the note of the first run of this program and seed
    \\                      (with --launch-seed=random the seed is that run's)
    \\  --asked-all         with --asked-of: leave nobody out, and fail where one who never asked differs
    \\  --out=FILE        the result file, one JSON line per test (+ FILE.log: failures' output)
    \\  --timings=FILE    an earlier result file: claim the longest batches first
    \\  --slots-dir=DIR   share a cap of --jobs test processes with every launcher using DIR
    \\  --name=NAME       the suite's name in the report (default: the executable's)
    \\  --listen=-        server mode: answer the Zig test-runner protocol (what `zig build test` does)
    \\  --sanitize-thread the executable is built with ThreadSanitizer: TSAN_OPTIONS=halt_on_error=1 in
    \\                    every child, so a race crashes its process and is blamed on the running test
    \\  --tsan-suppressions=FILE  with --sanitize-thread: the suppression file (proven false positives only)
    \\  --child-env=NAME=VALUE  set NAME in every process the launcher starts (repeatable)
    \\  --many-browsers   the many-Browsers variant: every test runs beside a busy Browser on another
    \\                    thread (CRANE_TEST_MANY_BROWSERS=1; the Crane test runner starts it)
    \\  --chance-runs=R   a FLAKY test - it failed or timed out once, and passed alone and after the tests before
    \\                    it - runs alone R times more, several at once; when all pass its verdict is CHANCE,
    \\                    printed and counted, and no failure (default 0: FLAKY stands)
    \\  --alone=NAME      with --many-browsers: a test (full name) that needs its process to itself runs in
    \\                    one of its own with no busy Browser, and the run names it; each needs the
    \\  --alone-reason=R  that follows it: why (printed with it)
    \\  --heavy=NAME      a test (full name, or a pattern of it with *) that holds more than 1 GB of memory
    \\                    runs in a process of its own, and one of them at a time among all launchers
    \\                    that share --slots-dir; each needs the
    \\  --heavy-reason=R  that follows it: what takes the memory
    \\  --tsan-skip=NAME  with --sanitize-thread: a test (full name) whose subject is real time is not run, and
    \\                    the run names it; each needs the
    \\  --tsan-skip-reason=R  that follows it: why (printed with it)
    \\  --held-loop=MS    the held-loop variant: each call that turns a Browser's event loop loses its own
    \\                    time before its first turn, MS milliseconds at most (CRANE_TEST_HELD_LOOP)
    \\  --verify=PREFIX   verify mode: the tests whose names start with PREFIX (repeatable; build.zig's
    \\                    test-verify passes one per changed file, "<file>.test."), each run
    \\                    --verify-batched times in one process and --verify-alone times alone;
    \\                    any run that is not a pass fails (defaults 10 and 5)
    \\  --verify-touched=IDS  with --verify: the tests that the change adds or changes themselves, by the numbers
    \\                    of their titles, or \"none\"; another one that takes over a second is run twice in one
    \\                    process and once alone (without it every test counts as changed)
    \\  --verify-may-miss with --verify: a prefix no test of this executable starts with is not a failure
    \\                    (a src/ module root's executable: build.zig hands it every verify file under its
    \\                    root's directory, and the module that owns a file verifies it)
    \\  --report-only     print and record every verdict, but answer the build runner `pass` for a
    \\                    failure and exit 0 for one: a variant's report mode (a TEMPORARY suite row)
    \\  --group=PREFIX=B  the tests whose names start with PREFIX are batched B per process (0: all in one),
    \\                    never with another group's: each suite of one executable keeps its batching
    \\                    (repeatable; the longest prefix wins; the rest take --batch)
    \\  --stripped        the executable has no debug information (build.zig's -Dstrip-tests): a failure says so
    \\  --patched=FILE    a compiler that stays has put changes into it (build.zig's -Dstay): a failure says that
    \\                    the line numbers of its trace may be others. FILE is another one with each change:
    \\                    the digest seed is of it
    \\  --written=FILE    FILE is its root, and a compiler that stays has made it (build.zig's -Dstay): a test
    \\                    that no file has any more is not run, and nothing is when it lacks one that a
    \\                    file has
    \\  --files=DIR       the directory of its root file: each of its tests has to be one that a file there
    \\                    says to be there, as -Dtest-filter reads them before it makes an executable
    \\  --plain=PREFIX    with --many-browsers: the tests whose names start with PREFIX run without the
    \\                    busy Browser (a suite that links no V8 as an executable of its own; repeatable)
    \\
;

/// What a failure in a stripped executable prints after its replay line.
const stripped_note = "  no names and no line numbers: built without debug information. `zig build test-launch -j2 -Dtest-file=<the test's file> -Dstrip-tests=false` has them, and takes longer\n";

/// The same for one that a compiler that stays has patched.
const patched_note = "  the program was patched (-Dstay): the names of the functions in a trace are right, its line numbers may be others. Without -Dstay they are right, and it takes longer\n";

test "args: options, defaults, and errors" {
    // An arena: a repeatable option's list (--filter) is the arena's.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "zig-out/x", "--jobs=4", "--batch=1", "--seed=0x10", "--no-shuffle", "--timeout=5", "--alone-runs=3", "--only-batch=2", "--filter=css", "--out=o.jsonl" });
    try std.testing.expectEqualStrings("zig-out/x", a.exe.?);
    try std.testing.expectEqual(@as(?u32, 4), a.jobs);
    try std.testing.expectEqual(@as(u32, 1), a.batch);
    try std.testing.expectEqual(SeedSpec{ .value = 16 }, a.seedSpec());
    try std.testing.expect(!a.shuffle);
    try std.testing.expectEqual(@as(u32, 5), a.timeout_s);
    try std.testing.expectEqual(@as(u8, 3), a.alone_runs);
    try std.testing.expectEqual(20, (try Args.parse(arena, &.{ "x", "--chance-runs=20" })).chance_runs);
    try std.testing.expectEqual(@as(?u32, 2), a.only_batch);
    try std.testing.expectEqual(@as(usize, 1), a.filters.len);
    try std.testing.expectEqualStrings("css", a.filters[0]);
    const d = try Args.parse(arena, &.{"x"});
    try std.testing.expectEqual(@as(u32, 10), d.batch);
    try std.testing.expect(d.shuffle);
    try std.testing.expectEqual(SeedSpec.random, d.seedSpec());
    try std.testing.expectEqual(@as(?u32, 3), (try Args.parse(arena, &.{ "x", "--parallel=3" })).jobs);
    const t = try Args.parse(arena, &.{ "x", "--sanitize-thread", "--tsan-suppressions=/s.txt", "--tsan-symbolizer=/bin/llvm-symbolizer", "--many-browsers", "--report-only" });
    try std.testing.expect(t.sanitize_thread and t.many_browsers and t.report_only);
    try std.testing.expectEqualStrings("/s.txt", t.tsan_suppressions.?);
    try std.testing.expectEqualStrings("/bin/llvm-symbolizer", t.tsan_symbolizer.?);
    try std.testing.expectError(error.SymbolizerWithoutSanitizeThread, Args.parse(arena, &.{ "x", "--tsan-symbolizer=/s" }));
    try std.testing.expect(!d.sanitize_thread and !d.many_browsers);
    try std.testing.expectError(error.SuppressionsWithoutSanitizeThread, Args.parse(arena, &.{ "x", "--tsan-suppressions=/s.txt" }));
    // ThreadSanitizer's slowdown stretches the timeout; nothing else does.
    try std.testing.expectEqual(@as(u32, 300 * tsan_timeout_factor), (try Args.parse(arena, &.{ "x", "--sanitize-thread", "--timeout=300" })).effectiveTimeout());
    try std.testing.expectEqual(@as(u32, 300), (try Args.parse(arena, &.{ "x", "--many-browsers", "--timeout=300" })).effectiveTimeout());
    try std.testing.expectEqual(@as(u32, 10), d.verify_batched);
    try std.testing.expectEqual(@as(u32, 5), d.verify_alone);
    try std.testing.expectError(error.MissingExecutable, Args.parse(arena, &.{}));
    try std.testing.expectError(error.UnknownOption, Args.parse(arena, &.{ "x", "--bogus" }));
    try std.testing.expectError(error.UnexpectedArgument, Args.parse(arena, &.{ "x", "y" }));
}

test "args: --stripped, an executable built without debug information; a run knows none by itself (GitHub #817)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expect((try Args.parse(arena, &.{ "x", "--stripped" })).stripped);
    try std.testing.expect(!(try Args.parse(arena, &.{"x"})).stripped);
    // A Debug build has none by default where LLVM makes its code: the option is named.
    try std.testing.expect(std.mem.indexOf(u8, stripped_note, "-Dstrip-tests=false") != null);
}

test "args: --written, the root of an executable that a compiler that stays has made (GitHub #2036)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("src/dom/root.zig", (try Args.parse(arena, &.{ "x", "--written=src/dom/root.zig" })).written.?);
    try std.testing.expectEqual(null, (try Args.parse(arena, &.{"x"})).written);
}

test "args: --patched, an executable that a compiler that stays has changed (GitHub #2036)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("which.sum", (try Args.parse(arena, &.{ "x", "--patched=which.sum" })).patched.?);
    try std.testing.expectEqual(null, (try Args.parse(arena, &.{"x"})).patched);
    try std.testing.expect(std.mem.indexOf(u8, patched_note, "-Dstay") != null);
}

test "args: --child-env repeats, each NAME=VALUE split at its first '='; no '=' or no name is refused" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "x", "--child-env=CRANE_TEST_ENGINE_EARLY=0", "--child-env=OPTS=a=b", "--child-env=EMPTY=" });
    try std.testing.expectEqual(@as(usize, 3), a.child_env.len);
    try std.testing.expectEqualStrings("CRANE_TEST_ENGINE_EARLY", a.child_env[0][0]);
    try std.testing.expectEqualStrings("0", a.child_env[0][1]);
    try std.testing.expectEqualStrings("OPTS", a.child_env[1][0]);
    try std.testing.expectEqualStrings("a=b", a.child_env[1][1]);
    try std.testing.expectEqualStrings("", a.child_env[2][1]);
    try std.testing.expectEqual(@as(usize, 0), (try Args.parse(arena, &.{"x"})).child_env.len);
    try std.testing.expectError(error.BadChildEnv, Args.parse(arena, &.{ "x", "--child-env=NOVALUE" }));
    try std.testing.expectError(error.BadChildEnv, Args.parse(arena, &.{ "x", "--child-env==1" }));
}

test "args: --filter repeats, each a pattern; an empty one is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const f = try Args.parse(arena, &.{ "x", "--filter=mutation_test*", "--filter=*range*", "--listen=-" });
    try std.testing.expectEqual(@as(usize, 2), f.filters.len);
    try std.testing.expectEqualStrings("mutation_test*", f.filters[0]);
    try std.testing.expectEqualStrings("*range*", f.filters[1]);
    try std.testing.expectEqual(@as(usize, 0), (try Args.parse(arena, &.{"x"})).filters.len);
    try std.testing.expectError(error.EmptyFilter, Args.parse(arena, &.{ "x", "--filter=" }));
}

test "args: verify mode - prefixes, run counts, and never in server mode" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const v = try Args.parse(arena, &.{ "x", "--verify=a_test.test.", "--verify=sub.b_test.test.", "--verify-batched=1", "--verify-alone=0" });
    try std.testing.expectEqual(@as(usize, 2), v.verify.len);
    try std.testing.expectEqualStrings("sub.b_test.test.", v.verify[1]);
    try std.testing.expectEqual(@as(u32, 1), v.verify_batched);
    try std.testing.expectEqual(@as(u32, 0), v.verify_alone);
    try std.testing.expectError(error.VerifyInServerMode, Args.parse(arena, &.{ "x", "--verify=a.", "--listen=-" }));
}

test "args: what a repetition says goes to the error output, which the build collects from a step that runs beside others" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expect((try Args.parse(arena, &.{ "x", "--verify=a.test." })).saysOnStderr());
    try testing.expect(!(try Args.parse(arena, &.{"x"})).saysOnStderr());
}

test "args: --verify-may-miss, for a src/ module root's executable, is off unless asked and needs --verify" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const m = try Args.parse(arena, &.{ "x", "--verify=parser.tokenizer.test.", "--verify-may-miss" });
    try std.testing.expect(m.verify_may_miss);
    try std.testing.expect(!(try Args.parse(arena, &.{ "x", "--verify=a.test." })).verify_may_miss);
    try std.testing.expectError(error.VerifyMayMissWithoutVerify, Args.parse(arena, &.{ "x", "--verify-may-miss" }));
}

test "verify's exit status: a prefix no test of the executable starts with fails it, unless the prefix may miss" {
    // A tests/<dir> executable holds every file build.zig names to it: a
    // prefix with no test there is a file with no test blocks.
    try std.testing.expectEqual(@as(u8, 1), verifyStatus(.{ .failed = 0, .verified = 0, .unmatched = 1, .may_miss = false }));
    // A src/ module root's executable is handed every verify file under its
    // root's directory, and another module's file has none of its tests: the
    // module that owns the file verifies it (tools/src_test_reach.zig holds
    // that one does).
    try std.testing.expectEqual(@as(u8, 0), verifyStatus(.{ .failed = 0, .verified = 0, .unmatched = 2, .may_miss = true }));
    try std.testing.expectEqual(@as(u8, 0), verifyStatus(.{ .failed = 0, .verified = 3, .unmatched = 1, .may_miss = false }));
    // A failed verification fails, may miss or not.
    try std.testing.expectEqual(@as(u8, 1), verifyStatus(.{ .failed = 1, .verified = 3, .unmatched = 0, .may_miss = true }));
    try std.testing.expectEqual(@as(u8, 1), verifyStatus(.{ .failed = 1, .verified = 3, .unmatched = 0, .may_miss = false }));
}

/// Marks the test of that name, or those that a name with a `*` is the pattern of (filter.zig
/// `glob`). Whether there is one.
fn markDeclared(marked: []bool, names: []const []const u8, declared: []const u8) bool {
    var found = false;
    for (marked, names) |*is, name| if (std.mem.eql(u8, name, declared) or filter_mod.glob(declared, name)) {
        is.* = true;
        found = true;
    };
    return found;
}

test "a declared name is a test's own, or a pattern of it, and one that names none says so" {
    const names = [_][]const u8{ "f.test.fills a heap", "f.test.what * is", "f.test.what a heap is" };
    var marked: [names.len]bool = @splat(false);
    try std.testing.expect(markDeclared(&marked, &names, "f.test.fills a heap"));
    try std.testing.expectEqualSlices(bool, &.{ true, false, false }, &marked);
    try std.testing.expect(!markDeclared(&marked, &names, "f.test.fills"));
    try std.testing.expect(markDeclared(&marked, &names, "f.test.what a * is"));
    try std.testing.expectEqualSlices(bool, &.{ true, false, true }, &marked);
}

test "args: a test declared heavy carries its reason, and one without a reason is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "x", "--heavy=f.test.fills a heap", "--heavy-reason=V8 ends a process at 4 GB" });
    try std.testing.expectEqual(@as(usize, 1), a.heavy.len);
    try std.testing.expectEqualStrings("f.test.fills a heap", a.heavy[0].name);
    try std.testing.expectEqualStrings("V8 ends a process at 4 GB", a.heavy[0].reason);
    try std.testing.expectError(error.HeavyWithoutReason, Args.parse(arena, &.{ "x", "--heavy=f.test.t" }));
    try std.testing.expectError(error.HeavyReasonWithoutHeavy, Args.parse(arena, &.{ "x", "--heavy-reason=why" }));
}

test "args: a test declared alone carries its reason, and one without a reason is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "x", "--many-browsers", "--alone=f.test.counts the process", "--alone-reason=reads a process-wide count", "--alone=g.test.first isolate", "--alone-reason=must make the first isolate" });
    try std.testing.expectEqual(@as(usize, 2), a.alone.len);
    try std.testing.expectEqualStrings("f.test.counts the process", a.alone[0].name);
    try std.testing.expectEqualStrings("reads a process-wide count", a.alone[0].reason);
    try std.testing.expectEqualStrings("must make the first isolate", a.alone[1].reason);
    try std.testing.expectError(error.AloneWithoutReason, Args.parse(arena, &.{ "x", "--alone=f.test.t" }));
    try std.testing.expectError(error.AloneReasonWithoutAlone, Args.parse(arena, &.{ "x", "--alone-reason=why" }));
    const t = try Args.parse(arena, &.{ "x", "--sanitize-thread", "--tsan-skip=f.test.measured", "--tsan-skip-reason=its subject is real time" });
    try std.testing.expectEqual(@as(usize, 1), t.tsan_skip.len);
    try std.testing.expectEqualStrings("its subject is real time", t.tsan_skip[0].reason);
    try std.testing.expectError(error.TsanSkipWithoutReason, Args.parse(arena, &.{ "x", "--tsan-skip=f.test.t" }));
    try std.testing.expectError(error.TsanSkipReasonWithoutTsanSkip, Args.parse(arena, &.{ "x", "--tsan-skip-reason=why" }));
}

test "args: how long the held loop holds a call at most, and that a hold of no time is refused (GitHub #1447)" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqual(@as(?u32, null), (try Args.parse(arena, &.{"x"})).held_loop);
    try std.testing.expectEqual(@as(?u32, 500), (try Args.parse(arena, &.{ "x", "--held-loop=500" })).held_loop);
    // A hold of no time is none: it is asked for by mistake.
    try std.testing.expectError(error.HeldLoopWithoutTime, Args.parse(arena, &.{ "x", "--held-loop=0" }));
}

/// Whether the test `name` is one of the file `own`.zig, the program's root.
fn isOf(own: []const u8, name: []const u8) bool {
    return std.mem.startsWith(u8, name, own) and name.len > own.len and name[own.len] == '.';
}

test "a program's own file: its tests, and not those of the files that it imports" {
    try std.testing.expect(isOf("config", "config.test.every folder is named"));
    try std.testing.expect(isOf("config", "config.Table.test.a row"));
    try std.testing.expect(!isOf("config", "configurations.test.agree"));
    try std.testing.expect(!isOf("config", "manifest.test.config.zig is read"));
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const args = try Args.parse(arena_state.allocator(), &.{ "x", "--own=config", "--list" });
    try std.testing.expectEqualStrings("config", args.own.?);
    try std.testing.expectError(error.EmptyOwn, Args.parse(arena_state.allocator(), &.{ "x", "--own=" }));
}

test "args: groups keep their own batch size, and plain prefixes are listed" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const a = try Args.parse(arena, &.{ "tests", "--batch=10", "--group=html.=1", "--group=v8.=1", "--group=css.=0", "--plain=css." });
    try std.testing.expectEqual(@as(usize, 3), a.groups.len);
    try std.testing.expectEqualStrings("html.", a.groups[0].prefix);
    try std.testing.expectEqual(@as(u32, 1), a.groups[0].batch);
    try std.testing.expectEqual(@as(u32, 0), a.groups[2].batch);
    try std.testing.expectEqual(@as(usize, 1), a.plain.len);
    try std.testing.expectEqualStrings("css.", a.plain[0]);
    // The batch size is after the LAST '=': a prefix may hold one.
    const e = try Args.parse(arena, &.{ "x", "--group=a=b.=4" });
    try std.testing.expectEqualStrings("a=b.", e.groups[0].prefix);
    try std.testing.expectEqual(@as(u32, 4), e.groups[0].batch);
    try std.testing.expectError(error.GroupWithoutBatch, Args.parse(arena, &.{ "x", "--group=html." }));
    try std.testing.expectError(error.EmptyGroupPrefix, Args.parse(arena, &.{ "x", "--group==1" }));
    try std.testing.expectError(error.InvalidCharacter, Args.parse(arena, &.{ "x", "--group=html.=one" }));
    try std.testing.expectError(error.EmptyPlainPrefix, Args.parse(arena, &.{ "x", "--plain=" }));
    // None given: no groups, nothing plain.
    const d = try Args.parse(arena, &.{"x"});
    try std.testing.expectEqual(@as(usize, 0), d.groups.len);
    try std.testing.expectEqual(@as(usize, 0), d.plain.len);
}

test "a test is in the group of the longest prefix its name starts with" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const names = [_][]const u8{ "html.a_test.test.one", "html.nav.b_test.test.two", "dom.c_test.test.three", "tests.d.test_0", "htmlx.e_test.test.four" };
    const groups = [_]Group{ .{ .prefix = "html.", .batch = 1 }, .{ .prefix = "dom.", .batch = 1 }, .{ .prefix = "html.nav.", .batch = 0 } };
    const g = try assignGroups(arena, &names, &groups);
    try std.testing.expectEqualSlices(u16, &.{ 1, 3, 2, 0, 0 }, g);
    const plain = try markPrefixed(arena, &names, &.{ "dom.", "tests." });
    try std.testing.expectEqualSlices(bool, &.{ false, false, true, true, false }, plain);
}

test "args: server mode takes the digest seed and ignores the build runner's --seed" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // What `zig build test` passes: our options, then the build runner's.
    const a = try Args.parse(arena, &.{ "tests-css", "--batch=10", "--slow=a.test.slow one", "--slow=b", "--cache-dir=.zig-cache", "--seed=0x1234", "--listen=-" });
    try std.testing.expect(a.listen);
    try std.testing.expectEqual(SeedSpec.digest, a.seedSpec());
    try std.testing.expectEqualStrings(".zig-cache", a.cache_dir.?);
    try std.testing.expectEqual(@as(usize, 2), a.slow.len);
    try std.testing.expectEqualStrings("a.test.slow one", a.slow[0]);
    // -Dlaunch-seed=random / a value.
    const r = try Args.parse(arena, &.{ "x", "--launch-seed=random", "--seed=0x1234", "--listen=-" });
    try std.testing.expectEqual(SeedSpec.random, r.seedSpec());
    const v = try Args.parse(arena, &.{ "x", "--launch-seed=0x7a11", "--listen=-" });
    try std.testing.expectEqual(SeedSpec{ .value = 0x7a11 }, v.seedSpec());
    try std.testing.expectEqual(SeedSpec.digest, try SeedSpec.parse("digest"));
}

/// The digest seed: a hash of the executable's bytes. The same build of a
/// suite gets the same plan; a rebuilt one, a new plan. (The hash need not
/// be stable across Zig versions: a replay names the seed itself.)
///
/// It is taken 256 bytes at a time, in one vector: the launcher is a Debug
/// build, whose Wyhash takes 9 instructions for each byte, and a test program
/// has 256 MB, or over a GB with its debug information. Of the 3.9 billion
/// instructions before the first test of tests/html, 2.3 were for this
/// (x86-64 Linux; GitHub #2043).
fn seedFromFile(io: Io, path: []const u8) !u64 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buf: [1 << 16]u8 = undefined;
    var r = file.reader(io, &.{});
    var digest: Digest = .{};
    while (true) {
        const had = r.interface.readSliceShort(&buf) catch return r.err.?;
        digest.update(buf[0..had]);
        if (had < buf.len) break;
    }
    return digest.final();
}

/// A hash of a file's bytes, which come in whole blocks but for the last.
const Digest = struct {
    lanes: Lanes = @splat(0x811c9dc5),
    length: u64 = 0,

    const Lanes = @Vector(64, u32);
    const block = @sizeOf(Lanes);

    fn update(self: *Digest, bytes: []const u8) void {
        self.length += bytes.len;
        var lanes = self.lanes;
        var at: usize = 0;
        while (at + block <= bytes.len) : (at += block) lanes = step(lanes, bytes[at..][0..block]);
        if (at < bytes.len) {
            var last: [block]u8 = @splat(0);
            @memcpy(last[0 .. bytes.len - at], bytes[at..]);
            lanes = step(lanes, &last);
        }
        self.lanes = lanes;
    }

    /// FNV-1a's step for each 32 bits: another word leaves another state, whatever comes after it.
    inline fn step(lanes: Lanes, bytes: *const [block]u8) Lanes {
        return (lanes ^ @as(Lanes, @bitCast(bytes.*))) *% @as(Lanes, @splat(0x01000193));
    }

    fn final(self: *const Digest) u64 {
        return std.hash.Wyhash.hash(self.length, std.mem.asBytes(&@as([64]u32, self.lanes)));
    }
};

test "the digest seed is a function of the executable's bytes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a", .data = "the same bytes" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b", .data = "the same bytes" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "c", .data = "other bytes" });
    const base = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(base);
    var paths: [3][]u8 = undefined;
    for (&paths, [_][]const u8{ "a", "b", "c" }) |*p, n| p.* = try std.fs.path.join(testing.allocator, &.{ base, n });
    defer for (paths) |p| testing.allocator.free(p);
    const a = try seedFromFile(testing.io, paths[0]);
    try testing.expectEqual(a, try seedFromFile(testing.io, paths[1]));
    try testing.expect(a != try seedFromFile(testing.io, paths[2]));
}

test "one other byte anywhere, or one more, is another digest seed, over many reads of the file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/program", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const bytes = try testing.allocator.alloc(u8, (3 << 16) + 1000);
    defer testing.allocator.free(bytes);
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    random_state.random().bytes(bytes);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "program", .data = bytes });
    const seed = try seedFromFile(testing.io, path);
    try testing.expectEqual(seed, try seedFromFile(testing.io, path));
    for ([_]usize{ 0, 255, 256, (1 << 16) - 1, 1 << 16, (2 << 16) + 77, 3 << 16, bytes.len - 1 }) |at| {
        bytes[at] ^= 0x10;
        defer bytes[at] ^= 0x10;
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "program", .data = bytes });
        try testing.expect(seed != try seedFromFile(testing.io, path));
    }
    // The bytes that fill up the last block are none of the file's.
    bytes[bytes.len - 1] = 0;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "program", .data = bytes });
    const with_zero = try seedFromFile(testing.io, path);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "program", .data = bytes[0 .. bytes.len - 1] });
    try testing.expect(with_zero != try seedFromFile(testing.io, path));
}

const Printer = struct {
    out: *Io.Writer,
    names: []const []const u8,
    seed: u64,
    step: u32,
    /// The run's result file (--out), whose `.log` keeps the failures' output.
    results: ?[]const u8,

    fn onVerdict(ctx: ?*anyopaque, t: u32, rec: *const sched.TestRecord) void {
        const p: *Printer = @ptrCast(@alignCast(ctx.?));
        if (rec.verdict.ok()) return;
        report.writeVerdictBlock(p.out, p.names[t], rec, p.seed, p.results) catch {};
        p.out.flush() catch {};
    }

    fn onProgress(ctx: ?*anyopaque, done: u32, total: u32) void {
        const p: *Printer = @ptrCast(@alignCast(ctx.?));
        if (done % p.step != 0 and done != total) return;
        p.out.print("  {d}/{d} batches\n", .{ done, total }) catch {};
        p.out.flush() catch {};
    }
};

/// Which program names the functions of ThreadSanitizer's reports: the wrong
/// one costs each process that meets a report minutes (GitHub #1081).
fn namesFrom(symbolizer: ?[]const u8) []const u8 {
    return symbolizer orelse switch (builtin.os.tag) {
        .linux => "llvm-symbolizer on PATH, else addr2line",
        else => "the system's symbolizer",
    };
}

fn fmtSeconds(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

const testing = std.testing;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    // First, before a thread or a child exists: let go of the pipe ends a
    // racing spawn of zig build's runner handed this process, which would
    // keep another launcher's output open past its exit (spawn.zig).
    const stray_pipes = spawn_mod.closeStrayInheritedPipes(io, init.environ_map);
    const gpa = init.gpa;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Streaming, not positional: stdout and stderr are often files other
    // writers append to (a log shared with `time` and the pool scripts), and
    // a positional writer would overwrite them from offset 0.
    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = Io.File.stdout().writerStreaming(io, &stdout_buf);
    var stderr_buf: [8192]u8 = undefined;
    var stderr_writer = Io.File.stderr().writerStreaming(io, &stderr_buf);

    const argv = try init.minimal.args.toSlice(arena);
    const args = Args.parse(arena, argv[1..]) catch |err| {
        const w = &stderr_writer.interface;
        try w.print("test_launcher: {t}\n{s}", .{ err, usage });
        try w.flush();
        std.process.exit(2);
    };
    const out = if (args.saysOnStderr()) &stderr_writer.interface else &stdout_writer.interface;
    defer out.flush() catch {};

    const exe = args.exe.?;
    const name = args.name orelse std.fs.path.basename(exe);
    // Who does the same here as in the first run, by that one's note (asked.zig), which is of one program.
    const wants_to_know = args.asked_note != null or args.asked_of != null;
    const program: u64 = if (wants_to_know) seedFromFile(io, args.patched orelse exe) catch |err| launcherFailure(out, "could not read {s}: {f}", .{ name, exe, child_mod.FmtError{ .err = err } }) else 0;
    const note_of_who_asked: ?[]const u8 = if (args.asked_of) |path| Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch null else null;
    const seed: u64 = switch (args.seedSpec()) {
        .value => |v| v,
        .digest => seedFromFile(io, args.patched orelse exe) catch |err|
            launcherFailure(out, "could not read {s} for its seed: {f}", .{ name, exe, child_mod.FmtError{ .err = err } }),
        .random => seed: {
            // (The note is of one seed too: one that this run drew would be another.)
            if (note_of_who_asked) |text| if (asked_mod.seedOf(text, program)) |first| {
                try out.print("test_launcher: {s}: its seed is the first run's, by the note of who asked: 0x{x}\n", .{ name, first });
                break :seed first;
            };
            var bytes: [8]u8 = undefined;
            io.random(&bytes);
            break :seed std.mem.readInt(u64, &bytes, .little);
        },
    };
    const jobs: u32 = args.jobs orelse @intCast(std.Thread.getCpuCount() catch 1);
    const child_argv = [_][]const u8{
        exe,
        "--listen=-",
        try std.fmt.allocPrint(arena, "--seed=0x{x}", .{plan_mod.childSeed(seed)}),
    };

    const started = Io.Clock.Timestamp.now(io, .awake);
    var listing_environ = try child_mod.listingEnvironment(gpa, init.environ_map, args.child_env);
    defer if (listing_environ) |*env| env.deinit();
    const md = child_mod.queryMetadataIn(gpa, io, &child_argv, if (listing_environ) |*env| env else null) catch |err|
        launcherFailure(out, "could not list the tests of {s}: {f}", .{ name, exe, child_mod.FmtError{ .err = err } });
    defer md.deinit(gpa);
    if (args.sanitize_thread) try out.print("test_launcher: {s} [ThreadSanitizer]: the names in a report come from {s}\n", .{ name, namesFrom(args.tsan_symbolizer) });

    var index_of: std.StringHashMapUnmanaged(u32) = .empty;
    for (md.names, 0..) |n, i| try index_of.put(arena, n, @intCast(i));

    // Groups (`--group`): each suite of a one-binary executable keeps the
    // batching it had as an executable of its own; a filter also matches a
    // test's name without its group's prefix.
    const group_of = try assignGroups(arena, md.names, args.groups);
    const filter: filter_mod.Filter = .{ .patterns = args.filters };
    // What the filter took (all, unfiltered), as the build runner lists it.
    var listed: std.ArrayList(u32) = .empty;

    var others: usize = 0;

    const of: asked_mod.Of = .{ .program = program, .seed = seed, .names = md.names };
    const same = try arena.alloc(bool, md.names.len);
    @memset(same, false);
    if (args.asked_of) |path| {
        const said: asked_mod.Read = if (note_of_who_asked) |text| try asked_mod.read(arena, text, of) else .{ .no = "it cannot be read" };
        switch (said) {
            .words => |words| for (words, same) |word, *is| {
                is.* = word == .same;
            },
            .no => |why| {
                // (GitHub #2662: every test ran twice, and nobody saw it.)
                if (args.listen and note_of_who_asked != null and asked_mod.isOfAnother(note_of_who_asked.?, program, args.seedSpec() == .random))
                    launcherFailure(out, "the first run of this build left a note of who asked of another program ({s})", .{ name, path });
                try out.print("test_launcher: {s}: nobody is left out, for the first run's note of who asked says nothing: {s} ({s})\n", .{ name, why, path });
            },
        }
    }
    var left_out: usize = 0;
    // (By a filter, or by another program: as in the first run.)
    var not_for_this_run: usize = 0;

    var selected: std.ArrayList(u32) = .empty;
    const is_selected = try arena.alloc(bool, md.names.len);
    @memset(is_selected, false);
    // Excluded from the ThreadSanitizer variant: not run (a skip to the build
    // runner), each named with its reason - declared, never silent - and a
    // name the executable lacks reported, as for --slow.
    const tsan_skipped = try arena.alloc(bool, md.names.len);
    @memset(tsan_skipped, false);
    if (args.sanitize_thread) {
        for (args.tsan_skip) |declared| {
            const i = index_of.get(declared.name) orelse {
                try out.print("test_launcher: {s}: --tsan-skip names no test of this executable: {s}\n", .{ name, declared.name });
                continue;
            };
            tsan_skipped[i] = true;
        }
    }
    if (args.files) |directory| {
        const unsaid = written_mod.unsaid(arena, io, directory, md.names) catch |err|
            launcherFailure(out, "could not read the tests of the files in {s}: {f}", .{ name, directory, child_mod.FmtError{ .err = err } });
        if (unsaid.len > 0) launcherFailure(out, "no file in {s} says that it has {s} ({d} such tests), so -Dtest-filter would not make this executable for it: tools/test_launcher/written.zig `Said` has to know this kind", .{ name, directory, unsaid[0], unsaid.len });
    }
    const gone: ?[]const bool = if (args.written) |root| found: {
        const found = written_mod.look(arena, io, root, md.names) catch |err|
            launcherFailure(out, "could not compare the tests of {s} with those of its files: {f}", .{ name, root, child_mod.FmtError{ .err = err } });
        if (found.lacking.len > 0) launcherFailure(out, "it lacks {d} tests that its files have, the first of them {s}: a file was saved after it was made, or it was made of older ones", .{ name, found.lacking.len, found.lacking[0] });
        break :found found.left;
    } else null;
    if (gone) |left| {
        const count = std.mem.countScalar(bool, left, true);
        if (count > 0) try out.print("test_launcher: {s}: {d} tests are left in it that no file has any more, and are not run: {s}{s}\n", .{ name, count, md.names[std.mem.findScalar(bool, left, true).?], if (count > 1) ", ..." else "" });
    }
    for (md.names, md.expects_panic, group_of, 0..) |n, panics, g, i| {
        not_for_this_run += 1;
        if (args.own) |own| if (!isOf(own, n)) {
            others += 1;
            continue;
        };
        if (gone) |left| if (left[i]) continue;
        if (!filter.selects(n, if (g == 0) null else args.groups[g - 1].prefix)) continue;
        if (same[i] and !args.asked_all) {
            left_out += 1;
            not_for_this_run -= 1;
            continue;
        }
        try listed.append(arena, @intCast(i));
        if (panics) continue;
        if (tsan_skipped[i]) {
            for (args.tsan_skip) |declared| if (std.mem.eql(u8, declared.name, n)) {
                try out.print("test_launcher: {s} [ThreadSanitizer]: SKIPPED, not run under ThreadSanitizer: {s}: {s}\n", .{ name, n, declared.reason });
                break;
            };
            continue;
        }
        try selected.append(arena, @intCast(i));
        is_selected[i] = true;
        not_for_this_run -= 1;
    }

    if (args.own) |own| if (others == md.names.len and others != 0)
        launcherFailure(out, "{s} has no test of its own file, {s}.zig, which --own names", .{ name, exe, own });

    if (args.list) {
        for (selected.items) |i| try out.print("{s}\n", .{md.names[i]});
        return;
    }

    // Declared slow tests. A name the executable lacks is reported: the
    // list must not outlive its tests unnoticed.
    const slow = try arena.alloc(bool, md.names.len);
    @memset(slow, false);
    for (args.slow) |n| {
        if (index_of.get(n)) |i| slow[i] = true else try out.print("test_launcher: {s}: --slow names no test of this executable: {s}\n", .{ name, n });
    }

    // Declared alone: only the many-Browsers variant has a second Browser to
    // keep away. Each selected one is named with its reason - a test run
    // without the variant is declared, never silent - and a name the
    // executable lacks is reported, as for --slow.
    const alone = try arena.alloc(bool, md.names.len);
    @memset(alone, false);
    if (args.many_browsers) {
        for (args.alone) |declared| {
            // A name ending in ".test." declares every test of that file.
            if (isFilePrefix(declared.name)) {
                var matched: usize = 0;
                for (md.names, 0..) |n, i| {
                    if (!std.mem.startsWith(u8, n, declared.name)) continue;
                    alone[i] = true;
                    matched += 1;
                }
                if (matched == 0) try out.print("test_launcher: {s}: --alone names no test of this executable: {s}\n", .{ name, declared.name });
                try out.print("test_launcher: {s} [many Browsers]: runs ALONE, without the busy Browser: every test of {s} ({d}): {s}\n", .{ name, declared.name, matched, declared.reason });
                continue;
            }
            const i = index_of.get(declared.name) orelse {
                try out.print("test_launcher: {s}: --alone names no test of this executable: {s}\n", .{ name, declared.name });
                continue;
            };
            alone[i] = true;
            if (is_selected[i]) try out.print("test_launcher: {s} [many Browsers]: runs ALONE, without the busy Browser: {s}: {s}\n", .{ name, declared.name, declared.reason });
        }
    }

    // Declared heavy: a process of its own in every variant.
    const heavy = try arena.alloc(bool, md.names.len);
    @memset(heavy, false);
    for (args.heavy) |declared| {
        // A selection of a suite's files may have none of it (-Dtest-file).
        if (!markDeclared(heavy, md.names, declared.name) and selected.items.len == md.names.len)
            try out.print("test_launcher: {s}: --heavy names no test of this executable: {s}\n", .{ name, declared.name });
    }
    const by_itself = try arena.alloc(bool, md.names.len);
    for (by_itself, alone, heavy) |*b, a, h| b.* = h or (a and args.many_browsers);

    const group_batch = try arena.alloc(u32, args.groups.len);
    for (args.groups, group_batch) |g, *size| size.* = g.batch;
    // Plain (`--plain`): the tests of a suite whose own executable links no
    // V8 never run beside the busy Browser, there or here - named, as an
    // alone test is.
    const plain = try markPrefixed(arena, md.names, args.plain);
    if (args.many_browsers) for (args.plain) |prefix| {
        var matched: usize = 0;
        for (md.names, is_selected) |n, sel| {
            if (sel and std.mem.startsWith(u8, n, prefix)) matched += 1;
        }
        try out.print("test_launcher: {s} [many Browsers]: runs WITHOUT the busy Browser: every test of {s} ({d}): its suite links no V8 as an executable of its own\n", .{ name, prefix, matched });
    };

    var plan = try plan_mod.make(gpa, selected.items, .{
        .seed = seed,
        .shuffle = args.shuffle,
        .batch_size = args.batch,
        .alone = by_itself,
        .group = group_of,
        .group_batch = group_batch,
    });
    defer plan.deinit(gpa);

    // Longest batches first, from an earlier run's durations.
    var claim_order: ?[]u32 = null;
    defer if (claim_order) |o| gpa.free(o);
    if (args.timings) |path| timings: {
        const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20)) catch break :timings;
        const expected = try arena.alloc(?u64, md.names.len);
        @memset(expected, null);
        report.readTimings(arena, text, &index_of, expected);
        claim_order = try sched.longestFirst(gpa, &plan, expected);
    }

    var executor = try child_mod.Executor.init(gpa, io, &child_argv, @as(u64, args.effectiveTimeout()) * std.time.ns_per_s, jobs);
    defer executor.deinit();
    // Every test child: the launcher's environment with the time zone and
    // locale fixed and the proxies cleared (child.testEnvironment).
    var test_environ = try child_mod.testEnvironment(gpa, init.environ_map, .{
        .sanitize_thread = if (args.sanitize_thread) .{ .suppressions = args.tsan_suppressions, .symbolizer = args.tsan_symbolizer } else null,
        .many_browsers = args.many_browsers,
        .held_loop_ms = args.held_loop,
        .child_env = args.child_env,
    });
    defer test_environ.deinit();
    executor.environ_map = &test_environ;
    // A process that runs a test declared alone: the same, without the busy
    // Browser.
    var alone_environ = try child_mod.testEnvironment(gpa, init.environ_map, .{
        .sanitize_thread = if (args.sanitize_thread) .{ .suppressions = args.tsan_suppressions, .symbolizer = args.tsan_symbolizer } else null,
        .many_browsers = false,
        .held_loop_ms = args.held_loop,
        .child_env = args.child_env,
    });
    defer alone_environ.deinit();
    executor.alone_environ_map = &alone_environ;
    // Without the busy Browser: an alone test's process, and a plain one's.
    const no_busy = try arena.alloc(bool, md.names.len);
    for (no_busy, alone, plain) |*n, a, p| n.* = a or p;
    executor.alone = no_busy;
    executor.heavy = heavy;
    if (args.asked_note != null) {
        executor.asked = try arena.alloc(std.atomic.Value(bool), md.names.len);
        @memset(executor.asked, .init(false));
    }
    executor.slow = slow;
    executor.slow_factor = args.slow_factor;
    // The build-wide process cap: the given directory, or in server mode one
    // in the build's cache, which every launcher of the build shares.
    const slots_dir: ?[]const u8 = args.slots_dir orelse if (args.listen and args.cache_dir != null)
        try std.fs.path.join(arena, &.{ args.cache_dir.?, "test-launcher-slots" })
    else
        null;
    var slots: ?Slots = if (slots_dir) |d| (Slots.open(io, d, jobs) catch |err|
        launcherFailure(out, "could not open the test-process slot directory {s}: {f}", .{ name, d, child_mod.FmtError{ .err = err } })) else null;
    defer if (slots) |*s| s.close();
    if (slots) |*s| executor.slots = s;

    if (args.verify.len != 0) {
        const status = try runVerify(gpa, io, arena, out, name, md, args, &executor, jobs, plan_mod.childSeed(seed));
        try out.flush();
        if (status != 0) std.process.exit(status);
        return;
    }

    // A replay runs the same variants: the race, the busy Browser or the hold
    // is part of what failed.
    var replay_groups: Io.Writer.Allocating = .init(arena);
    if (args.held_loop) |ms| try replay_groups.writer.print(" --held-loop={d}", .{ms});
    for (args.groups) |g| try replay_groups.writer.print(" --group={s}={d}", .{ g.prefix, g.batch });
    for (args.plain) |p| try replay_groups.writer.print(" --plain={s}", .{p});
    // The same selection: the plan's batches are made from the selected tests.
    for (args.filters) |f| try replay_groups.writer.print(" '--filter={s}'", .{f});
    if (args.own) |own| try replay_groups.writer.print(" --own={s}", .{own});
    const replay = try std.fmt.allocPrint(arena, "test_launcher {s} --seed=0x{x} --batch={d}{s}{s}{s}{s}", .{
        exe,                                                    seed,                                               args.batch,              if (args.shuffle) "" else " --no-shuffle",
        if (args.sanitize_thread) " --sanitize-thread" else "", if (args.many_browsers) " --many-browsers" else "", replay_groups.written(),
    });

    var printer: Printer = .{
        .out = out,
        .names = md.names,
        .seed = seed,
        .step = @max(@as(u32, @intCast(plan.batches.len / 10)), 1),
        .results = args.out,
    };
    var session: server_mod.Session = undefined;
    var run = try sched.Run.init(gpa, io, &plan, md.names.len, executor.executor(), .{
        .jobs = jobs,
        .alone_runs = args.alone_runs,
        .chance_runs = args.chance_runs,
        .on_verdict = if (args.listen) server_mod.Session.onVerdict else Printer.onVerdict,
        .on_verdict_ctx = if (args.listen) @ptrCast(&session) else @ptrCast(&printer),
        .on_progress = if (args.listen) null else Printer.onProgress,
        .only_batch = args.only_batch,
        .claim_order = claim_order,
    });
    defer run.deinit();

    if (args.listen) {
        session = try server_mod.Session.init(gpa, io, md.names, md.expects_panic, is_selected, &run, seed);
        session.report_only = args.report_only;
        session.results = args.out;
        if (filter.active() or args.own != null or left_out != 0) session.listed = listed.items;
        defer session.deinit(gpa);
        var stdin_buf: [4096]u8 = undefined;
        var stdin_reader = Io.File.stdin().readerStreaming(io, &stdin_buf);
        try server_mod.serve(&session, gpa, &stdin_reader.interface, &stdout_writer.interface, out);
        session.finish();
        if (session.run_error) |err| return err;
    } else {
        try out.print(
            "test_launcher: {s}: {d} tests, seed 0x{x}, {s}, batch {d} -> {d} processes, {d} jobs, timeout {d} s\n  replay: {s}\n",
            .{
                name,       selected.items.len, seed, if (args.shuffle) "shuffled" else "index order",
                args.batch, plan.batches.len,   jobs, args.effectiveTimeout(),
                replay,
            },
        );
        try out.flush();
        try run.execute();
    }
    const wall_ns: u64 = @intCast(started.untilNow(io).raw.nanoseconds);

    const c = run.counts();
    const exit_failures = executor.exit_failures.load(.monotonic);
    const cpu_s = fmtSeconds(executor.cpu_ns.load(.monotonic));
    const rss_mb = executor.peak_rss.load(.monotonic) / (1 << 20);
    // The variants the suite ran under, after its name: a nightly greps the
    // line, and a report-only suite's failures must not read as a gate's.
    const variants = try std.fmt.allocPrint(arena, "{s}{s}{s}{s}", .{
        if (args.sanitize_thread) " [ThreadSanitizer]" else "",
        if (args.many_browsers) " [many Browsers]" else "",
        if (args.held_loop != null) " [held loop]" else "",
        if (args.report_only) " [REPORT-ONLY]" else "",
    });
    // A filtered run says in its line what it took ("filter P: 12 of 642
    // tests; ..."); one that took nothing says so instead of counts - it ran
    // nothing, and passes.
    var note: Io.Writer.Allocating = .init(arena);
    if (args.filter_note) |path| {
        var said: Io.Writer.Allocating = .init(arena);
        try (filter_mod.Note{ .suite = name, .matched = listed.items.len, .total = md.names.len }).write(&said.writer);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = said.written() }) catch |err|
            launcherFailure(out, "could not write {s}: {f}", .{ name, path, child_mod.FmtError{ .err = err } });
    }
    if (others != 0) try note.writer.print("{d} tests of the files that it imports are left to their own programs; ", .{others});
    if (left_out != 0) try note.writer.print("{d} tests are left out, for they never asked; ", .{left_out});
    if (filter.active()) {
        try filter.writeNote(&note.writer, listed.items.len, md.names.len);
        try note.writer.writeAll(if (listed.items.len == 0) "" else "; ");
    }
    // Only where there is one: whoever reads the line knows it as it was.
    const chance = if (c.chance == 0) "" else try std.fmt.allocPrint(arena, " CHANCE {d}", .{c.chance});
    if (filter.active() and listed.items.len == 0) {
        try out.print("test_launcher: {s}{s}: {s}\n", .{ name, variants, note.written() });
    } else if (args.listen) {
        // One line per suite: in `zig build test` this is the step's stderr,
        // which prints each suite's seed and its own wall time. The replay
        // command only when something did not pass.
        try out.print(
            "test_launcher: {s}{s}: {s}seed 0x{x}, batch {d}: PASS {d} SKIP {d} FAIL {d} ORDER-DEPENDENT {d} FLAKY {d} NOT-RUN {d} LAUNCHER-ERROR {d}{s}; wall {d:.1} s, child CPU {d:.1} s, {d} processes, peak child RSS {d} MB\n",
            .{ name, variants, note.written(), seed, args.batch, c.pass, c.skip, c.fail, c.order_dependent, c.flaky, c.not_run, c.launcher_error, chance, fmtSeconds(wall_ns), cpu_s, run.processes.load(.monotonic), rss_mb },
        );
        if (c.bad() + c.chance != 0) try out.print("  replay: {s}\n{s}", .{ replay, if (args.stripped) stripped_note else if (args.patched != null) patched_note else "" });
        if (exit_failures != 0) try out.print("  {d} test processes exited non-zero after exit\n", .{exit_failures});
        if (stray_pipes != 0) try out.print("  closed {d} pipe ends inherited from a racing spawn of the build runner (spawn.zig)\n", .{stray_pipes});
    } else try out.print(
        "test_launcher: {s}{s}: {s}PASS {d}  SKIP {d}  FAIL {d}  ORDER-DEPENDENT {d}  FLAKY {d}  NOT-RUN {d}  LAUNCHER-ERROR {d}{s}  (seed 0x{x}, batch {d}, {d} jobs)\n" ++
            "  wall {d:.1} s, child CPU {d:.1} s, {d} processes, peak child RSS {d} MB, {d} exited non-zero after exit\n",
        .{
            name,                variants, note.written(),                 c.pass, c.skip,        c.fail, c.order_dependent, c.flaky, c.not_run, c.launcher_error, chance, seed, args.batch, jobs,
            fmtSeconds(wall_ns), cpu_s,    run.processes.load(.monotonic), rss_mb, exit_failures,
        },
    );

    var slowest: report.Slowest = .{};
    for (run.records, 0..) |*rec, t| slowest.add(@intCast(t), rec.ns);
    try slowest.write(out, md.names);
    const times = try arena.alloc(report.Time, run.records.len);
    for (times, run.records, 0..) |*time, *rec, t| time.* = .{ .test_index = @intCast(t), .ns = rec.ns, .limit_ns = executor.timeoutFor(@intCast(t)) };
    try report.writeNearLimits(arena, out, md.names, times);
    const largest = executor.largest();
    try largest.write(out, md.names);
    // The thread checker and a busy Browser hold more than the test does.
    const undeclared = if (args.sanitize_thread or args.many_browsers) 0 else try largest.writeUndeclared(out, name, md.names, heavy);
    try instructions.writeCostly(out, gpa, md.names, run.records);

    // What the launcher could not run fails the run; say what, once.
    try report.writeLauncherErrors(out, gpa, name, md.names, run.records);
    // And what never ran (exitStatus fails it too), once.
    if (c.not_run != 0) try out.print("error: 'test {s}' failed: NOT-RUN, {d} test{s} never ran{s}\n", .{
        name,
        c.not_run,
        if (c.not_run == 1) "" else "s",
        if (args.listen) " (server mode runs a test only when the build runner asks for it, and it asked for none of these)" else "",
    });

    // Whoever is left out is so by the note alone: with those that ran, they are all that the first run had.
    const ran = c.pass + c.skip + c.fail + c.order_dependent + c.flaky + c.chance;
    if (args.asked_of != null and c.not_run + c.launcher_error == 0 and left_out + ran + not_for_this_run != md.names.len)
        launcherFailure(out, "{d} tests are left out and {d} ran, of {d}", .{ name, left_out, ran, md.names.len - not_for_this_run });
    var differ: usize = 0;
    if (args.asked_all) for (same, run.records, md.names) |is, *record, n| if (is and record.verdict != .pass) {
        differ += 1;
        try out.print("error: 'test {s}' failed: {s} passed in the first run and never asked, and here it is {s}: it reads the setting where the runner does not see it (tools/test_launcher/asked.zig)\n", .{ name, n, record.verdict.label() });
    };
    if (args.asked_note) |path| {
        const words = try arena.alloc(asked_mod.Word, md.names.len);
        for (words, run.records, executor.asked) |*word, *record, *asked| word.* = if (record.verdict != .pass or !record.ran) .other else if (asked.load(.monotonic)) .asked else .same;
        var said: Io.Writer.Allocating = .init(arena);
        try asked_mod.write(&said.writer, of, words);
        Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = said.written() }) catch |err|
            launcherFailure(out, "could not write {s}: {f}", .{ name, path, child_mod.FmtError{ .err = err } });
    }

    if (args.out) |path| {
        writeResults(io, arena, path, md.names, &plan, &run, seed) catch |err|
            launcherFailure(out, "could not write the result file {s}: {f}", .{ name, path, child_mod.FmtError{ .err = err } });
        if (!args.listen) try out.print("  results: {s} (failure output: {s}.log)\n", .{ path, path });
    }
    try out.flush();

    const status = if (undeclared + differ != 0) 1 else exitStatus(args.listen, args.report_only, c, exit_failures);
    if (status != 0) std.process.exit(status);
}

/// Verify mode (verify.zig): the tests named by `args.verify`'s prefixes,
/// batched and alone; the report, the result file, and the exit status - 1
/// when any test's verification failed or no prefix named a test.
/// Whether a declared `--alone` name is a whole file's prefix, "<file>.test.":
/// every test of the file (test names are "<path>.test.<name>").
fn isFilePrefix(declared: []const u8) bool {
    return std.mem.endsWith(u8, declared, ".test.");
}

test "a declared name ending in .test. is a whole file's tests" {
    try std.testing.expect(isFilePrefix("context_counter_test.test."));
    try std.testing.expect(!isFilePrefix("context_counter_test.test.a named getter frees the string it returns"));
}

/// The entry of `list` that declares the test `test_name`, if any.
fn declaredIn(list: []const Declared, test_name: []const u8) ?Declared {
    for (list) |declared| if (std.mem.eql(u8, declared.name, test_name)) return declared;
    return null;
}

fn runVerify(gpa: std.mem.Allocator, io: Io, arena: std.mem.Allocator, out: *Io.Writer, name: []const u8, md: child_mod.Metadata, args: Args, executor: *child_mod.Executor, jobs: u32, seed: u32) !u8 {
    var tests: std.ArrayList(u32) = .empty;
    var unmatched: u32 = 0;
    for (args.verify) |prefix| {
        var matched = false;
        for (md.names, md.expects_panic, 0..) |n, panics, i| {
            if (panics or !std.mem.startsWith(u8, n, prefix)) continue;
            matched = true;
            // Excluded from the ThreadSanitizer variant (`--tsan-skip`): not
            // verified under it either, and said so.
            if (args.sanitize_thread) if (declaredIn(args.tsan_skip, n)) |declared| {
                try out.print("test_launcher: {s} [ThreadSanitizer]: verify: SKIPPED, not run under ThreadSanitizer: {s}: {s}\n", .{ name, n, declared.reason });
                continue;
            };
            if (std.mem.indexOfScalar(u32, tests.items, @intCast(i)) == null) try tests.append(arena, @intCast(i));
        }
        if (!matched) {
            unmatched += 1;
            try out.print("test_launcher: {s}: verify: no test of this executable starts with \"{s}\" ({s})\n", .{
                name, prefix, if (args.verify_may_miss) "another module's file: the executable of the module that owns it verifies it" else "a file with no test blocks is not verified",
            });
        }
    }
    const touched: ?[]const bool = if (args.verify_touched) |ids| blk: {
        const all = try arena.alloc(bool, tests.items.len);
        for (tests.items, all) |t, *is| is.* = written_mod.isTouched(ids, md.names[t]);
        break :blk all;
    } else null;
    const options: verify_mod.Options = .{ .batched = args.verify_batched, .alone = args.verify_alone, .jobs = jobs, .touched = touched, .seed = seed };
    try out.print("test_launcher: {s}{s}{s}: verify {d} tests from {d} files: each file's {d} times in one process, {d} times each alone\n", .{
        name,            if (args.sanitize_thread) " [ThreadSanitizer]" else "", if (args.held_loop != null) " [held loop]" else "",
        tests.items.len, args.verify.len,                                        options.batched,
        options.alone,
    });
    try out.flush();
    if (tests.items.len == 0) return verifyStatus(.{ .failed = 0, .verified = 0, .unmatched = unmatched, .may_miss = args.verify_may_miss });
    var v = try verify_mod.Verify.init(gpa, io, executor.executor(), tests.items, md.names, options);
    defer v.deinit();
    try v.execute();
    try v.writeReport(out, md.names);
    const failed = v.failures();
    try out.print("test_launcher: {s}: verify: {d} of {d} tests PASS, {d} FAIL; {d} processes\n", .{
        name, tests.items.len - failed, tests.items.len, failed, v.processes.load(.monotonic),
    });
    if (args.out) |path| {
        var aw: Io.Writer.Allocating = .init(arena);
        for (tests.items, v.outcomes) |t, o| {
            try aw.writer.writeAll("{\"test\":");
            try std.json.Stringify.value(md.names[t], .{}, &aw.writer);
            try aw.writer.print(",\"verify\":\"{s}\",\"batched\":[{d},{d}],\"alone\":[{d},{d}]", .{
                if (o.passed(options)) "PASS" else "FAIL", o.batched_ok, options.batched - o.batched_left, o.alone_ok, options.alone - o.alone_left,
            });
            if (o.first_bad) |bad| try aw.writer.print(",\"first_failure\":{{\"phase\":\"{t}\",\"run\":{d},\"status\":\"{t}\"}}", .{ bad.phase, bad.run, bad.status });
            try aw.writer.writeAll("}\n");
        }
        if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = aw.written() });
        try out.print("  results: {s}\n", .{path});
    }
    return verifyStatus(.{ .failed = failed, .verified = @intCast(tests.items.len), .unmatched = unmatched, .may_miss = args.verify_may_miss });
}

/// What a verify run counted, for its exit status (`verifyStatus`).
const VerifyCounts = struct {
    /// Tests whose verification failed.
    failed: u32,
    /// Tests verified.
    verified: u32,
    /// Prefixes no test of the executable starts with.
    unmatched: u32,
    /// `--verify-may-miss`: an unmatched prefix is another module's file.
    may_miss: bool,
};

/// Verify's exit status: 1 when a test's verification failed, or when no
/// prefix named a test and none may miss (a file with no test blocks).
fn verifyStatus(c: VerifyCounts) u8 {
    if (c.failed != 0) return 1;
    if (c.verified == 0 and c.unmatched != 0 and !c.may_miss) return 1;
    return 0;
}

/// The launcher's exit status. In server mode the verdicts reached the build
/// runner test by test, and what has no test to blame fails the step here: a
/// child that exited non-zero after `exit`, and a test the launcher could
/// not run (LAUNCHER-ERROR, answered `skip`: the build runner then reports
/// the step failed, "test process unexpectedly exited with code 1", with the
/// launcher's account of the cause). By hand, any non-pass fails the run.
/// `--report-only` fails only for the launcher's own failure: a variant's
/// findings - the tests' verdicts and an exit after the last test - are
/// printed and recorded, not failed.
///
/// A test that never ran (NOT-RUN) fails the run in every mode: nothing gave
/// it a verdict, so nothing passed. In server mode a run starts at the build
/// runner's first `run_test`, and one whose build runner asked for none - a
/// hand replay given `--listen=-` with no protocol on its stdin (vm1,
/// 2026-11-17: "NOT-RUN 2893", exit 0) - ran nothing; a test the build
/// runner did ask for was answered `fail` already, and the step fails either
/// way. Report-only excuses a variant's findings, not a run that did not
/// happen.
fn exitStatus(listen: bool, report_only: bool, c: sched.Run.Counts, exit_failures: u32) u8 {
    if (c.launcher_error != 0) return 1;
    if (c.not_run != 0) return 1;
    if (report_only) return 0;
    if (exit_failures != 0) return 1;
    if (!listen and c.bad() != 0) return 1;
    return 0;
}

test "exit status: a launcher error fails the run in server mode too, where a test's failure does not" {
    // Server mode: failures went to the build runner as failures.
    try testing.expectEqual(@as(u8, 0), exitStatus(true, false, .{ .pass = 3, .fail = 1, .flaky = 1 }, 0));
    try testing.expectEqual(@as(u8, 1), exitStatus(true, false, .{ .pass = 3, .launcher_error = 1 }, 0));
    try testing.expectEqual(@as(u8, 1), exitStatus(true, false, .{ .pass = 3 }, 1));
    try testing.expectEqual(@as(u8, 0), exitStatus(true, false, .{ .pass = 3, .skip = 2 }, 0));
    // By hand: any non-pass.
    try testing.expectEqual(@as(u8, 1), exitStatus(false, false, .{ .pass = 3, .fail = 1 }, 0));
    try testing.expectEqual(@as(u8, 1), exitStatus(false, false, .{ .pass = 3, .launcher_error = 1 }, 0));
    try testing.expectEqual(@as(u8, 0), exitStatus(false, false, .{ .pass = 3, .skip = 1 }, 0));
    // Chance is told, and fails nothing.
    try testing.expectEqual(@as(u8, 0), exitStatus(false, false, .{ .pass = 3, .chance = 1 }, 0));
    // Report-only: only the launcher's own failure fails.
    try testing.expectEqual(@as(u8, 0), exitStatus(false, true, .{ .pass = 3, .fail = 1, .flaky = 2 }, 0));
    try testing.expectEqual(@as(u8, 0), exitStatus(true, true, .{ .pass = 3 }, 1));
    try testing.expectEqual(@as(u8, 1), exitStatus(true, true, .{ .pass = 3, .launcher_error = 1 }, 0));
}

test "exit status: a test that never ran fails the run, in server mode and report-only too" {
    // vm1, 2026-11-17: a replay given `--listen=-` by hand, whose stdin
    // never spoke the protocol, listed 2,893 tests, ran none ("NOT-RUN
    // 2893") and exited 0. Nothing ran: that is the launcher's failure,
    // never a pass.
    try testing.expectEqual(@as(u8, 1), exitStatus(true, false, .{ .not_run = 2893 }, 0));
    try testing.expectEqual(@as(u8, 1), exitStatus(true, true, .{ .not_run = 2893 }, 0));
    // Some ran, some never did: still a failure.
    try testing.expectEqual(@as(u8, 1), exitStatus(true, false, .{ .pass = 3, .not_run = 1 }, 0));
    try testing.expectEqual(@as(u8, 1), exitStatus(false, true, .{ .pass = 3, .not_run = 1 }, 0));
    // A run with nothing selected ran nothing and owes nothing.
    try testing.expectEqual(@as(u8, 0), exitStatus(true, false, .{}, 0));
}

/// A failure of the launcher itself, outside any test (it could not list
/// the tests, open the slot directory, write the results): printed with its
/// cause as an `error: '<step>' failed:` line (the form gate scripts grep,
/// as `report.writeLauncherErrors`), and the run fails - in server mode,
/// the step, with no test blamed. `args` starts with the suite's name.
fn launcherFailure(out: *Io.Writer, comptime what: []const u8, args: anytype) noreturn {
    out.print("error: 'test {s}' failed: LAUNCHER-ERROR: " ++ what ++ "\n", args) catch {};
    out.flush() catch {};
    std.process.exit(1);
}

/// The result file (one JSON line per test, `report.writeLine`) and, beside
/// it, `<path>.log`: the output of every test that did not pass.
fn writeResults(io: Io, arena: std.mem.Allocator, path: []const u8, names: []const []const u8, plan: *const plan_mod.Plan, run: *const sched.Run, seed: u64) !void {
    var aw: Io.Writer.Allocating = .init(arena);
    for (0..run.batchCount()) |k| {
        for (plan.batchTests(run.batchId(@intCast(k)))) |t| {
            try report.writeLine(&aw.writer, names[t], t, &run.records[t], seed);
        }
    }
    if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = aw.written() });
    var log: Io.Writer.Allocating = .init(arena);
    for (0..run.batchCount()) |k| {
        for (plan.batchTests(run.batchId(@intCast(k)))) |t| {
            const rec = &run.records[t];
            if (rec.verdict.ok()) continue;
            try log.writer.print("=== {s} {s} (batch {d} position {d}, seed 0x{x})\n{s}{s}\n", .{
                rec.verdict.label(), names[t], rec.batch, rec.position, seed, rec.cause, rec.output,
            });
        }
    }
    const log_path = try std.fmt.allocPrint(arena, "{s}.log", .{path});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = log_path, .data = log.written() });
}

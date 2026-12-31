//! Verify mode: the gate for new and changed tests, before they land.
//!
//! Every engine runs a test it has just been given more than once before it
//! trusts it: Gecko's test-verify (TV) runs each new or changed test 10 times
//! in one browser, 5 times each in a fresh one, then both again in chaos
//! mode, and stops at the first failure (testing/mochitest/runtests.py
//! verifyTests); Chromium's flakiness check runs new tests 20 times; WebKit's
//! commit queue repeats changed layout tests 10 (or 100) times
//! (tmp/analysis/test-research/gecko.md, chromium.md, webkit.md). A test
//! that passes once and fails one time in ten is a flake from its first day,
//! and the one-flake-then-bug rule starts with a bug nobody owns.
//!
//! Crane's form, for the tests of one test executable that a branch added or
//! changed (build.zig `test-verify`, which names them by file):
//!   - batched: the selected tests of each file, in order, `batched` times
//!     over, in ONE process of the file's own - so a test that passes alone
//!     but not after itself, or after the others of its file, fails here. The
//!     files run side by side (GitHub #1052): in one process for the whole
//!     selection, a batch's 397 files took two hours of one processor;
//!   - alone:   each selected test `alone` times, each in a fresh process.
//! Each of these repeats has another seed (std.testing.random_seed), so that a test which draws from it
//! draws something else each time. A test of a changed file that the change itself does not touch
//! (`Options.touched`) and that takes more than a second is repeated twice and once: the 57 slow ones of one
//! file of the layout took 65 of its 84 minutes (GitHub #2179).
//! Any run that is not a pass (fail, crash, timeout, leak, an error logged -
//! the Crane test runner's state check among them) fails the test's
//! verification. Under -Dsanitize-thread the same mode runs once
//! (build.zig: batched 1, alone 0) - "once under ThreadSanitizer".
//!
//! The process work goes through the scheduler's `Executor`, so this is
//! tested with a fake one (below) and runs real processes through child.zig.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const sched = @import("scheduler.zig");
const report = @import("report.zig");

pub const Options = struct {
    /// Runs of a file's selected tests in one process.
    batched: u32 = 10,
    /// Runs of each test alone, each in a fresh process.
    alone: u32 = 5,
    jobs: u32 = 1,
    /// Whether each selected test, in the order of `tests`, is new or changed itself; null: all of them are.
    /// Another one that takes more than `slow_ns` is repeated `slow_batched` and `slow_alone` times.
    touched: ?[]const bool = null,
    /// The seed that a process gets. Each repeat of a test has another one from here on.
    seed: u32 = 0,
};

/// A test of a changed file that the change does not touch is repeated less often when it takes longer than this.
const slow_ns = std.time.ns_per_s;
const slow_batched = 2;
const slow_alone = 1;

pub const Phase = enum { batched, alone };

/// One selected test's runs.
pub const Outcome = struct {
    batched_runs: u32 = 0,
    batched_ok: u32 = 0,
    alone_runs: u32 = 0,
    alone_ok: u32 = 0,
    /// What the fastest of the runs took: the others waited for the host.
    fastest_ns: u64 = std.math.maxInt(u64),
    /// Runs that are left out, for the change does not touch the test and it is slow.
    batched_left: u32 = 0,
    alone_left: u32 = 0,
    /// The first run that was not a pass: its phase, its number (from 1)
    /// and status; `output` is what it printed.
    first_bad: ?struct { phase: Phase, run: u32, status: sched.Status, seed: u32 } = null,
    output: []u8 = &.{},

    pub fn passed(o: Outcome, options: Options) bool {
        return o.first_bad == null and o.batched_runs + o.batched_left == options.batched and o.alone_runs + o.alone_left == options.alone;
    }
};

pub const Verify = struct {
    gpa: Allocator,
    io: Io,
    exec: sched.Executor,
    /// The selected tests, by index into the executable's test list.
    tests: []const u32,
    /// The same tests, those of one file together, and where each file's end.
    by_file: []u32,
    file_ends: []usize,
    options: Options,
    /// One per selected test, in `tests` order.
    outcomes: []Outcome,
    next_job: std.atomic.Value(u32) = .init(0),
    lock: Io.Mutex = .init,
    /// Processes started.
    processes: std.atomic.Value(u32) = .init(0),

    /// `names`: the executable's test names, by the same index.
    pub fn init(gpa: Allocator, io: Io, exec: sched.Executor, tests: []const u32, names: []const []const u8, options: Options) !Verify {
        const outcomes = try gpa.alloc(Outcome, tests.len);
        errdefer gpa.free(outcomes);
        for (outcomes) |*o| o.* = .{};
        const by_file = try gpa.alloc(u32, tests.len);
        errdefer gpa.free(by_file);
        var ends: std.ArrayList(usize) = .empty;
        errdefer ends.deinit(gpa);
        var taken: usize = 0;
        for (tests, 0..) |first, at| {
            const file = fileOf(names[first]);
            const seen = for (tests[0..at]) |before| {
                if (std.mem.eql(u8, fileOf(names[before]), file)) break true;
            } else false;
            if (seen) continue;
            for (tests[at..]) |t| if (std.mem.eql(u8, fileOf(names[t]), file)) {
                by_file[taken] = t;
                taken += 1;
            };
            try ends.append(gpa, taken);
        }
        return .{ .gpa = gpa, .io = io, .exec = exec, .tests = tests, .by_file = by_file, .file_ends = try ends.toOwnedSlice(gpa), .options = options, .outcomes = outcomes };
    }

    /// The file of a test named "<path>.test.<name>".
    fn fileOf(name: []const u8) []const u8 {
        return name[0 .. std.mem.indexOf(u8, name, ".test.") orelse name.len];
    }

    pub fn deinit(v: *Verify) void {
        for (v.outcomes) |o| v.gpa.free(o.output);
        v.gpa.free(v.outcomes);
        v.gpa.free(v.by_file);
        v.gpa.free(v.file_ends);
    }

    /// One job for each file's batched sequence (when asked for); then one
    /// per (test, alone run). Those that are one test's stand together.
    fn jobCount(v: *const Verify) u32 {
        return v.batchedJobs() + @as(u32, @intCast(v.tests.len)) * v.options.alone;
    }

    fn isTouched(v: *const Verify, position: usize) bool {
        return if (v.options.touched) |all| all[position] else true;
    }

    /// Whether a test has been repeated often enough before this run of it, which is then counted as left out.
    fn isEnough(v: *Verify, position: usize, phase: Phase, round: u32) bool {
        if (v.isTouched(position)) return false;
        if (round <= switch (phase) {
            .batched => @as(u32, slow_batched),
            .alone => slow_alone,
        }) return false;
        v.lock.lockUncancelable(v.io);
        defer v.lock.unlock(v.io);
        const o = &v.outcomes[position];
        if (o.fastest_ns <= slow_ns or o.fastest_ns == std.math.maxInt(u64)) return false;
        switch (phase) {
            .batched => o.batched_left += 1,
            .alone => o.alone_left += 1,
        }
        return true;
    }

    fn batchedJobs(v: *const Verify) u32 {
        return if (v.options.batched == 0) 0 else @intCast(v.file_ends.len);
    }

    pub fn execute(v: *Verify) !void {
        const jobs = @max(v.options.jobs, 1);
        if (jobs == 1) return v.worker(0);
        var group: Io.Group = .init;
        defer group.cancel(v.io);
        for (0..jobs) |w| {
            group.concurrent(v.io, worker, .{ v, @as(u32, @intCast(w)) }) catch |err| switch (err) {
                error.ConcurrencyUnavailable => try v.worker(@intCast(w)),
            };
        }
        try group.await(v.io);
    }

    fn worker(v: *Verify, w: u32) Io.Cancelable!void {
        const total = v.jobCount();
        const batched_jobs = v.batchedJobs();
        while (true) {
            const job = v.next_job.fetchAdd(1, .monotonic);
            if (job >= total) return;
            if (job < batched_jobs) {
                const start = if (job == 0) 0 else v.file_ends[job - 1];
                v.runBatched(w, v.by_file[start..v.file_ends[job]]);
                continue;
            }
            const k = job - batched_jobs;
            const position = k / v.options.alone;
            const number = k % v.options.alone + 1;
            if (v.isTouched(position)) {
                v.runAlone(w, position, number);
            } else if (number == 1) {
                // How long it takes is known after the first run: the others follow it here.
                for (1..v.options.alone + 1) |n| v.runAlone(w, position, @intCast(n));
            }
        }
    }

    fn runAlone(v: *Verify, w: u32, position: usize, number: u32) void {
        if (v.isEnough(position, .alone, number)) return;
        v.runSequence(w, &.{v.tests[position]}, .alone, .{ .number = number });
    }

    /// The selected tests of one file, `batched` times, as one sequence in
    /// one process (a new one only after a crash or timeout kills it).
    fn runBatched(v: *Verify, w: u32, file: []const u32) void {
        const sequence = v.gpa.alloc(u32, file.len * v.options.batched) catch {
            v.record(v.positionOf(file[0]), .batched, 1, v.options.seed, .{ .status = .launcher_error, .output = &.{} });
            return;
        };
        defer v.gpa.free(sequence);
        for (0..v.options.batched) |k| @memcpy(sequence[k * file.len ..][0..file.len], file);
        v.runSequence(w, sequence, .batched, .{ .per_round = file.len });
    }

    /// A run's number: that of the round, of so many tests each, or itself.
    const Rounds = union(enum) {
        per_round: usize,
        number: u32,

        fn of(r: Rounds, i: usize) u32 {
            return switch (r) {
                .per_round => |tests| @intCast(i / tests + 1),
                .number => |n| n,
            };
        }

        /// What a process that begins with run `i` of the sequence adds to its seed: the rounds that
        /// are over, or for a run alone those of the batched process and the runs before it.
        fn offset(r: Rounds, i: usize, batched: u32) u32 {
            return switch (r) {
                .per_round => |tests| @intCast(i / tests),
                .number => |n| batched + n - 1,
            };
        }

        /// How often a process has run a test before, so many runs after its first one.
        fn before(r: Rounds, runs: usize) u32 {
            return switch (r) {
                .per_round => |tests| @intCast(runs / tests),
                .number => 0,
            };
        }
    };

    /// Runs `sequence` in order, restarting after a crash or timeout. In the
    /// batched phase a test's run number is its round.
    fn runSequence(v: *Verify, w: u32, sequence: []const u32, phase: Phase, rounds: Rounds) void {
        var i: usize = 0;
        while (i < sequence.len) {
            _ = v.processes.fetchAdd(1, .monotonic);
            var why: Io.Writer.Allocating = .init(v.gpa);
            defer why.deinit();
            const began = i;
            const offset = rounds.offset(i, v.options.batched);
            if (v.exec.vtable.seed) |set| set(v.exec.ptr, w, offset);
            v.exec.vtable.start(v.exec.ptr, w, sequence[i..], &why.writer) catch |err| {
                while (i < sequence.len) : (i += 1) {
                    const msg: []u8 = std.fmt.allocPrint(v.gpa, "launcher: could not start the test process: {s}\n", .{
                        if (why.written().len != 0) why.written() else @errorName(err),
                    }) catch &.{};
                    v.record(v.positionOf(sequence[i]), phase, rounds.of(i), v.options.seed +% offset, .{ .status = .launcher_error, .output = msg });
                }
                return;
            };
            while (i < sequence.len) {
                const t = sequence[i];
                const round = rounds.of(i);
                // The test's own runner adds one for each time that the process has run it (tests/test_runner/runner.zig).
                const seed = v.options.seed +% offset +% rounds.before(i - began);
                i += 1;
                if (phase == .batched and v.isEnough(v.positionOf(t), phase, round)) continue;
                const res = v.exec.vtable.run(v.exec.ptr, w, t) catch |err| sched.RunResult{
                    .status = .crash,
                    .output = std.fmt.allocPrint(v.gpa, "launcher: lost the test process: {t}\n", .{err}) catch &.{},
                };
                const dead = res.status.killsProcess();
                v.record(v.positionOf(t), phase, round, seed, res);
                if (dead) break;
            }
            v.exec.vtable.stop(v.exec.ptr, w);
        }
    }

    fn positionOf(v: *const Verify, t: u32) usize {
        return std.mem.indexOfScalar(u32, v.tests, t).?;
    }

    fn record(v: *Verify, position: usize, phase: Phase, round: u32, seed: u32, res: sched.RunResult) void {
        v.lock.lockUncancelable(v.io);
        defer v.lock.unlock(v.io);
        const o = &v.outcomes[position];
        const ok = res.status.ok();
        if (res.status != .launcher_error) o.fastest_ns = @min(o.fastest_ns, res.ns);
        switch (phase) {
            .batched => {
                o.batched_runs += 1;
                o.batched_ok += @intFromBool(ok);
            },
            .alone => {
                o.alone_runs += 1;
                o.alone_ok += @intFromBool(ok);
            },
        }
        if (!ok and o.first_bad == null) {
            o.first_bad = .{ .phase = phase, .run = round, .status = res.status, .seed = seed };
            o.output = res.output;
        } else v.gpa.free(res.output);
    }

    pub fn failures(v: *const Verify) u32 {
        var n: u32 = 0;
        for (v.outcomes) |o| n += @intFromBool(!o.passed(v.options));
        return n;
    }

    /// One line per test: "VERIFY PASS|FAIL <name>: batched a/b in one
    /// process, alone c/d", then for a failure its first bad run and the
    /// tail of what it printed. After them the slow tests.
    pub fn writeReport(v: *const Verify, w: *Io.Writer, names: []const []const u8) Io.Writer.Error!void {
        for (v.tests, v.outcomes) |t, o| {
            try w.print("VERIFY {s} {s}: batched {d}/{d} in one process, alone {d}/{d}\n", .{
                if (o.passed(v.options)) "PASS" else "FAIL", names[t], o.batched_ok, v.options.batched - o.batched_left, o.alone_ok, v.options.alone - o.alone_left,
            });
            if (o.first_bad) |bad| {
                try w.print("  first failure: {t} run {d}: {t}\n", .{ bad.phase, bad.run, bad.status });
                try w.print("  its seed: 0x{x}\n", .{bad.seed});
                var lines = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, o.output, "\n"), '\n');
                var tail: [30][]const u8 = undefined;
                var n: usize = 0;
                while (lines.next()) |line| : (n += 1) {
                    if (n == tail.len) break;
                    tail[n] = line;
                }
                while (n > 0) {
                    n -= 1;
                    try w.print("  | {s}\n", .{tail[n]});
                }
            }
        }
        var slowest: report.Slowest = .{};
        for (v.tests, v.outcomes) |t, o| if (o.fastest_ns != std.math.maxInt(u64)) slowest.add(t, o.fastest_ns);
        try slowest.write(w, names);
    }
};

// ---------------------------------------------------------------------------
// Tests, with a fake executor.

const testing = std.testing;

/// Test 0 passes; test 1 fails on its 3rd run in a process that has run it
/// before (it fails after itself); test 2 fails on its 7th run overall
/// (a 1-in-N flake); test 3 crashes the second time that it runs alone,
/// wherever its batched process stands then.
const Fake = struct {
    gpa: Allocator,
    runs: [4]std.atomic.Value(u32) = @splat(.init(0)),
    alone_runs: [4]std.atomic.Value(u32) = @splat(.init(0)),
    /// Per worker: whether its current process was started for one run alone,
    /// and how often each test ran in it.
    alone: [4]bool = @splat(false),
    in_process: [4][4]u32 = @splat(@splat(0)),
    starts: std.atomic.Value(u32) = .init(0),
    /// How long a run of each test takes: its first run half as long again, as on a busy host.
    takes: [4]u64 = @splat(1),
    /// Every run passes.
    is_sound: bool = false,
    /// What each process of one test alone was told to add to its seed.
    offsets: [32]u32 = @splat(0),
    told: std.atomic.Value(u32) = .init(0),

    fn seed(ptr: *anyopaque, _: u32, offset: u32) void {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        if (offset > 0) f.offsets[f.told.fetchAdd(1, .monotonic)] = offset;
    }

    fn executor(f: *Fake) sched.Executor {
        return .{ .ptr = f, .vtable = &.{ .start = start, .run = run, .stop = stop, .seed = seed } };
    }
    fn start(ptr: *anyopaque, w: u32, tests: []const u32, _: *Io.Writer) anyerror!void {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        _ = f.starts.fetchAdd(1, .monotonic);
        f.alone[w] = tests.len == 1;
        f.in_process[w] = @splat(0);
    }
    fn stop(_: *anyopaque, _: u32) void {}
    fn run(ptr: *anyopaque, w: u32, t: u32) anyerror!sched.RunResult {
        const f: *Fake = @ptrCast(@alignCast(ptr));
        const overall = f.runs[t].fetchAdd(1, .monotonic) + 1;
        f.in_process[w][t] += 1;
        const here = f.in_process[w][t];
        const status: sched.Status = if (f.is_sound) .pass else switch (t) {
            1 => if (here == 3) .fail else .pass,
            2 => if (overall == 7) .fail else .pass,
            3 => if (f.alone[w] and f.alone_runs[3].fetchAdd(1, .monotonic) == 1) .crash else .pass,
            else => .pass,
        };
        const out: []u8 = if (status.ok()) &.{} else try std.fmt.allocPrint(f.gpa, "test {d} said no on run {d}\n", .{ t, overall });
        return .{ .status = status, .ns = if (overall == 1) f.takes[t] + f.takes[t] / 2 else f.takes[t], .output = out };
    }
};

const one_file = [_][]const u8{ "a.test.zero", "a.test.one", "a.test.two", "a.test.three" };

test "verify: each file's tests are repeated in a process of their own, the files side by side" {
    var fake: Fake = .{ .gpa = testing.allocator };
    // Tests 0 and 3 are of one file, 1 and 2 of another, asked for in turns.
    const names = [_][]const u8{ "a.test.zero", "b.test.one", "b.test.two", "a.test.three" };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1, 3, 2 }, &names, .{ .batched = 5, .alone = 0, .jobs = 2 });
    defer v.deinit();
    try testing.expectEqualSlices(u32, &.{ 0, 3, 1, 2 }, v.by_file);
    try testing.expectEqualSlices(usize, &.{ 2, 4 }, v.file_ends);
    try v.execute();
    // One process for each file, and every test five times in its file's.
    try testing.expectEqual(@as(u32, 2), v.processes.load(.monotonic));
    for (v.outcomes) |o| try testing.expectEqual(@as(u32, 5), o.batched_runs);
    try testing.expect(v.outcomes[0].passed(v.options));
    // Test 1 fails after itself still, in its third round.
    try testing.expectEqual(Phase.batched, v.outcomes[1].first_bad.?.phase);
    try testing.expectEqual(@as(u32, 3), v.outcomes[1].first_bad.?.run);
}

test "verify: a test whose every run takes more than ten seconds is named with its fastest, the slowest first" {
    const seconds = std.time.ns_per_s;
    var fake: Fake = .{ .gpa = testing.allocator, .takes = .{ 11 * seconds, 63 * seconds, 9 * seconds, 1 } };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1, 2, 3 }, &one_file, .{ .batched = 2, .alone = 2, .jobs = 1 });
    defer v.deinit();
    try v.execute();
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try v.writeReport(&out.writer, &.{ "a.test.zero", "a.test.one", "a.test.two", "a.test.three" });
    const slow = out.written()[std.mem.indexOf(u8, out.written(), "  slow: ") orelse return error.NoSlowTestNamed ..];
    try testing.expectEqualStrings("  slow: 63.0 s: a.test.one\n  slow: 11.0 s: a.test.zero\n", slow);
}

test "verify: a test that passes every run passes; one that fails once in ten, or only after itself, fails, naming its first bad run" {
    var fake: Fake = .{ .gpa = testing.allocator };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1, 2 }, &one_file, .{ .batched = 10, .alone = 5, .jobs = 1 });
    defer v.deinit();
    try v.execute();
    // Test 0: 10/10 batched, 5/5 alone.
    try testing.expect(v.outcomes[0].passed(v.options));
    try testing.expectEqual(@as(u32, 10), v.outcomes[0].batched_ok);
    try testing.expectEqual(@as(u32, 5), v.outcomes[0].alone_ok);
    // Test 1 fails its third run in the batched process - only after itself.
    try testing.expect(!v.outcomes[1].passed(v.options));
    try testing.expectEqual(Phase.batched, v.outcomes[1].first_bad.?.phase);
    try testing.expectEqual(@as(u32, 3), v.outcomes[1].first_bad.?.run);
    try testing.expectEqual(@as(u32, 5), v.outcomes[1].alone_ok);
    // Test 2's 7th run overall fails: batched round 7.
    try testing.expect(!v.outcomes[2].passed(v.options));
    try testing.expectEqual(@as(u32, 7), v.outcomes[2].first_bad.?.run);
    try testing.expectEqual(@as(u32, 2), v.failures());
    // One process for the batched phase, one per alone run.
    try testing.expectEqual(@as(u32, 1 + 3 * 5), v.processes.load(.monotonic));

    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try v.writeReport(&out.writer, &.{ "a.test.zero", "a.test.one", "a.test.two" });
    const text = out.written();
    try testing.expect(std.mem.indexOf(u8, text, "VERIFY PASS a.test.zero: batched 10/10 in one process, alone 5/5") != null);
    try testing.expect(std.mem.indexOf(u8, text, "VERIFY FAIL a.test.one: batched 9/10 in one process, alone 5/5") != null);
    try testing.expect(std.mem.indexOf(u8, text, "first failure: batched run 3: fail") != null);
    try testing.expect(std.mem.indexOf(u8, text, "| test 1 said no on run 3") != null);
}

test "verify: a crash in an alone run fails the test and the next runs go on in new processes, several jobs at once" {
    var fake: Fake = .{ .gpa = testing.allocator };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 3 }, &one_file, .{ .batched = 2, .alone = 5, .jobs = 3 });
    defer v.deinit();
    try v.execute();
    try testing.expect(v.outcomes[0].passed(v.options));
    const o = v.outcomes[1];
    try testing.expect(!o.passed(v.options));
    try testing.expectEqual(sched.Status.crash, o.first_bad.?.status);
    try testing.expectEqual(@as(u32, 5), o.alone_runs);
    try testing.expectEqual(@as(u32, 4), o.alone_ok);
}

test "the stand-in crashes in a run alone, also where two of them come before the batched process (GitHub #1232)" {
    var fake: Fake = .{ .gpa = testing.allocator };
    const exec = fake.executor();
    var said: Io.Writer.Allocating = .init(testing.allocator);
    defer said.deinit();
    // Two runs alone, then the batched process's first: with three jobs a busy
    // machine may order them so.
    var got: [3]sched.Status = undefined;
    for (&got, [_][]const u32{ &.{3}, &.{3}, &.{ 0, 3, 0, 3 } }, [_]u32{ 1, 2, 0 }) |*status, tests, w| {
        try exec.vtable.start(exec.ptr, w, tests, &said.writer);
        const result = try exec.vtable.run(exec.ptr, w, 3);
        testing.allocator.free(result.output);
        exec.vtable.stop(exec.ptr, w);
        status.* = result.status;
    }
    try testing.expectEqualSlices(sched.Status, &.{ .pass, .crash, .pass }, &got);
}

test "verify: a slow test that the change does not touch is repeated twice and once; a short one and a touched one as often as ever" {
    const seconds = std.time.ns_per_s;
    for ([_]u32{ 1, 3 }) |jobs| {
        var fake: Fake = .{ .gpa = testing.allocator, .is_sound = true, .takes = .{ 2 * seconds, 2 * seconds, seconds / 2, 1 } };
        var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1, 2, 3 }, &one_file, .{ .batched = 10, .alone = 5, .jobs = jobs, .touched = &.{ true, false, false, false } });
        defer v.deinit();
        try v.execute();
        for (v.outcomes, [_][2]u32{ .{ 10, 5 }, .{ 2, 1 }, .{ 10, 5 }, .{ 10, 5 } }) |o, runs| {
            try testing.expectEqual(runs[0], o.batched_runs);
            try testing.expectEqual(runs[1], o.alone_runs);
            try testing.expect(o.passed(v.options));
        }
        try testing.expectEqual(0, v.failures());
        var out: Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try v.writeReport(&out.writer, &one_file);
        try testing.expect(std.mem.indexOf(u8, out.written(), "VERIFY PASS a.test.zero: batched 10/10 in one process, alone 5/5") != null);
        // It says how often it ran, and does not claim more.
        try testing.expect(std.mem.indexOf(u8, out.written(), "VERIFY PASS a.test.one: batched 2/2 in one process, alone 1/1") != null);
    }
    // Where nobody says what is new, everything is.
    var fake: Fake = .{ .gpa = testing.allocator, .is_sound = true, .takes = @splat(2 * seconds) };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1 }, &one_file, .{ .batched = 3, .alone = 2 });
    defer v.deinit();
    try v.execute();
    try testing.expectEqual(3, v.outcomes[1].batched_runs);
}

test "verify: each run of a test alone has a seed of its own, behind those of the rounds, and a failure says its seed" {
    var fake: Fake = .{ .gpa = testing.allocator };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{1}, &one_file, .{ .batched = 10, .alone = 5, .seed = 0x100 });
    defer v.deinit();
    try v.execute();
    try testing.expectEqual(5, fake.told.load(.monotonic));
    try testing.expectEqualSlices(u32, &.{ 10, 11, 12, 13, 14 }, fake.offsets[0..5]);
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try v.writeReport(&out.writer, &one_file);
    // Its third round.
    try testing.expect(std.mem.indexOf(u8, out.written(), "  first failure: batched run 3: fail\n  its seed: 0x102\n") != null);
}

test "real processes: a test that draws from its seed draws something else in each repeat" {
    const fixture = @import("launcher_fixture");
    const child_mod = @import("child.zig");
    const gpa = testing.allocator;
    const argv = [_][]const u8{ fixture.state_path, "--listen=-", "--seed=0x1" };
    const md = try child_mod.queryMetadata(gpa, testing.io, &argv);
    defer md.deinit(gpa);
    const index: u32 = for (md.names, 0..) |n, i| {
        if (std.mem.endsWith(u8, n, "test.draws something else each time that it runs in a process")) break @intCast(i);
    } else return error.FixtureTestMissing;
    var exec = try child_mod.Executor.init(gpa, testing.io, &argv, 120 * std.time.ns_per_s, 1);
    defer exec.deinit();
    var v = try Verify.init(gpa, testing.io, exec.executor(), &.{index}, md.names, .{ .batched = 4, .alone = 2, .seed = 1 });
    defer v.deinit();
    try v.execute();
    try testing.expectEqual(4, v.outcomes[0].batched_ok);
    try testing.expectEqual(2, v.outcomes[0].alone_ok);
    const other = try exec.argvOf(gpa, 11);
    defer exec.freeArgv(gpa, other);
    try testing.expectEqualStrings("--seed=0xc", other[2]);
    try testing.expectEqualStrings(fixture.state_path, other[0]);
}

test "verify under ThreadSanitizer: once, in one process, no alone runs" {
    var fake: Fake = .{ .gpa = testing.allocator };
    var v = try Verify.init(testing.allocator, testing.io, fake.executor(), &.{ 0, 1 }, &one_file, .{ .batched = 1, .alone = 0 });
    defer v.deinit();
    try v.execute();
    try testing.expectEqual(@as(u32, 0), v.failures());
    try testing.expectEqual(@as(u32, 1), v.processes.load(.monotonic));
    try testing.expectEqual(@as(u32, 1), v.outcomes[1].batched_runs);
}

test "real processes: verify mode catches the fixture's test that fails on its third run in a process, and passes a clean one" {
    // build.zig compiles tools/test_launcher/fixture_test.zig and passes its path.
    const fixture = @import("launcher_fixture");
    const child_mod = @import("child.zig");
    const gpa = testing.allocator;
    const io = testing.io;
    const argv = [_][]const u8{ fixture.path, "--listen=-", "--seed=0x1" };
    const md = try child_mod.queryMetadata(gpa, io, &argv);
    defer md.deinit(gpa);
    var selected: [2]u32 = undefined;
    for ([_][]const u8{ "test.passes", "test.fails on its third run in a process" }, &selected) |want, *index| {
        index.* = for (md.names, 0..) |n, i| {
            if (std.mem.endsWith(u8, n, want)) break @intCast(i);
        } else return error.FixtureTestMissing;
    }
    var exec = try child_mod.Executor.init(gpa, io, &argv, 30 * std.time.ns_per_s, 2);
    defer exec.deinit();
    var v = try Verify.init(gpa, io, exec.executor(), &selected, md.names, .{ .batched = 10, .alone = 5, .jobs = 2 });
    defer v.deinit();
    try v.execute();
    errdefer std.debug.print("{s}\n", .{v.outcomes[1].output});
    // The clean test: 10/10 in one process, 5/5 alone.
    try testing.expect(v.outcomes[0].passed(v.options));
    // The flake: passes alone every time, fails in round 3 of the batched run.
    const flaky = v.outcomes[1];
    try testing.expect(!flaky.passed(v.options));
    try testing.expectEqual(Phase.batched, flaky.first_bad.?.phase);
    try testing.expectEqual(@as(u32, 3), flaky.first_bad.?.run);
    try testing.expectEqual(@as(u32, 9), flaky.batched_ok);
    try testing.expectEqual(@as(u32, 5), flaky.alone_ok);
    try testing.expectEqual(@as(u32, 1), v.failures());
}

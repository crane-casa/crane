//! The machine-readable result file: one JSON object per line, one line per
//! test the run selected, in run order (batch, then position), so a reader
//! sees each test after the tests that ran before it in its process.
//!
//!   {"name":"...","index":12,"status":"ORDER-DEPENDENT","first":"fail",
//!    "alone":["pass","pass"],"replay":"fail","batch":3,"position":4,
//!    "seed":"0x1f","duration_ms":12.5,"instructions":28300000}
//!
//! `instructions` is null where nothing counted them (instructions.zig).

const std = @import("std");
const sched = @import("scheduler.zig");

pub fn writeJsonString(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...8, 11, 12, 14...0x1f, 0x7f => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}

pub fn writeLine(w: *std.Io.Writer, name: []const u8, index: u32, rec: *const sched.TestRecord, seed: u64) std.Io.Writer.Error!void {
    try w.writeAll("{\"name\":");
    try writeJsonString(w, name);
    try w.print(",\"index\":{d},\"status\":\"{s}\",\"first\":\"{t}\",\"alone\":[", .{ index, rec.verdict.label(), rec.first });
    for (rec.aloneRuns(), 0..) |s, i| {
        if (i != 0) try w.writeByte(',');
        try w.print("\"{t}\"", .{s});
    }
    try w.writeAll("],\"replay\":");
    if (rec.replay) |s| try w.print("\"{t}\"", .{s}) else try w.writeAll("null");
    if (rec.chance_runs != 0) try w.print(",\"chance\":[{d},{d}]", .{ rec.chance_ok, rec.chance_runs });
    if (rec.cause.len != 0) {
        try w.writeAll(",\"cause\":");
        try writeJsonString(w, std.mem.trimEnd(u8, rec.cause, "\n"));
    }
    try w.print(",\"batch\":{d},\"position\":{d},\"seed\":\"0x{x}\",\"duration_ms\":{d}.{d:0>3},\"instructions\":", .{
        rec.batch, rec.position, seed, rec.ns / std.time.ns_per_ms, (rec.ns / std.time.ns_per_us) % 1000,
    });
    if (rec.instructions) |count| try w.print("{d}}}\n", .{count}) else try w.writeAll("null}\n");
}

/// The slowest tests of a run, of those that took more than ten seconds each,
/// so that such a test is seen when it is written (GitHub #878). It costs far
/// more than its one run: `zig build test-verify` runs a new test ten times in
/// one process and five times alone, on each system, before it may land.
///
/// The time is the clock's, so a busy host names a test that is not slow. It
/// is told, and fails nothing.
pub const Slowest = struct {
    const Taken = struct { test_index: u32, ns: u64 };
    const slow_ns = 10 * std.time.ns_per_s;

    named: [10]Taken = undefined,
    len: usize = 0,
    /// How many took that long, named or not.
    count: usize = 0,

    pub fn add(s: *Slowest, test_index: u32, ns: u64) void {
        if (ns <= slow_ns) return;
        s.count += 1;
        var at = s.len;
        while (at > 0 and s.named[at - 1].ns < ns) at -= 1;
        if (at == s.named.len) return;
        s.len = @min(s.len + 1, s.named.len);
        std.mem.copyBackwards(Taken, s.named[at + 1 .. s.len], s.named[at .. s.len - 1]);
        s.named[at] = .{ .test_index = test_index, .ns = ns };
    }

    pub fn write(s: *const Slowest, w: *std.Io.Writer, names: []const []const u8) std.Io.Writer.Error!void {
        for (s.named[0..s.len]) |one| try w.print("  slow: {d:.1} s: {s}\n", .{ @as(f64, @floatFromInt(one.ns)) / std.time.ns_per_s, names[one.test_index] });
        if (s.count > s.len) try w.print("  slow: and {d} more\n", .{s.count - s.len});
    }
};

/// What a test took of the time that it may take: a test declared slow may take longer.
pub const Time = struct {
    test_index: u32,
    ns: u64,
    limit_ns: u64,

    fn isNearer(_: void, a: Time, b: Time) bool {
        return @as(u128, a.ns) * b.limit_ns > @as(u128, b.ns) * a.limit_ns;
    }
};

/// Names every test that took more than a third of its limit, the nearest to it first. With more
/// beside it on the machine such a test runs into the limit, and its suite fails for that alone
/// (GitHub #2202): it does less in one run, or is declared slow with the reason
/// (`SuiteConfig.slow`), before it does.
pub fn writeNearLimits(arena: std.mem.Allocator, w: *std.Io.Writer, names: []const []const u8, times: []const Time) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    var near: std.ArrayList(Time) = .empty;
    for (times) |t| if (t.ns > t.limit_ns / 3) try near.append(arena, t);
    std.mem.sort(Time, near.items, {}, Time.isNearer);
    for (near.items) |t| try w.print("  near its limit: {d:.1} s of {d}: {s}\n", .{ @as(f64, @floatFromInt(t.ns)) / std.time.ns_per_s, t.limit_ns / std.time.ns_per_s, names[t.test_index] });
}

test "every test that took more than a third of its limit is named with it, the nearest first" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const s = std.time.ns_per_s;
    const names = [_][]const u8{ "a.test.a third", "a.test.a little more", "a.test.slow, and far from it", "a.test.over it", "a.test.slow, and near it" };
    var aw: std.Io.Writer.Allocating = .init(state.allocator());
    try writeNearLimits(state.allocator(), &aw.writer, &names, &.{
        .{ .test_index = 0, .ns = 100 * s, .limit_ns = 300 * s },
        .{ .test_index = 1, .ns = 101 * s, .limit_ns = 300 * s },
        .{ .test_index = 2, .ns = 400 * s, .limit_ns = 1200 * s },
        .{ .test_index = 3, .ns = 300 * s + s / 10, .limit_ns = 300 * s },
        .{ .test_index = 4, .ns = 500 * s, .limit_ns = 1200 * s },
    });
    try testing.expectEqualStrings(
        \\  near its limit: 300.1 s of 300: a.test.over it
        \\  near its limit: 500.0 s of 1200: a.test.slow, and near it
        \\  near its limit: 101.0 s of 300: a.test.a little more
        \\
    , aw.written());
}

/// The processes that held much memory at their worst, with the tests that each ran: which of
/// them it was, `--batch=1` says. A build on a machine with 16 GB runs one test process for each
/// core beside the compiler (GitHub #2160).
pub const Largest = struct {
    pub const Process = struct {
        bytes: u64 = 0,
        /// The first of its tests, and how many it had.
        tests: [10]u32 = undefined,
        count: usize = 0,

        pub fn of(bytes: u64, tests: []const u32) Process {
            var self: Process = .{ .bytes = bytes, .count = tests.len };
            const named = @min(tests.len, self.tests.len);
            @memcpy(self.tests[0..named], tests[0..named]);
            return self;
        }
    };
    const much = 1_000_000_000;
    /// How many of them a run names.
    const said = 5;

    /// More than are named: those that are declared must not hide one that is not.
    named: [16]Process = @splat(.{}),

    pub fn add(self: *Largest, process: Process) void {
        if (process.bytes < much) return;
        var at = self.named.len;
        while (at > 0 and self.named[at - 1].bytes < process.bytes) at -= 1;
        if (at == self.named.len) return;
        std.mem.copyBackwards(Process, self.named[at + 1 ..], self.named[at .. self.named.len - 1]);
        self.named[at] = process;
    }

    pub fn write(self: *const Largest, w: *std.Io.Writer, names: []const []const u8) std.Io.Writer.Error!void {
        for (self.named[0..said]) |process| {
            if (process.bytes == 0) return;
            try w.print("  held {d:.2} GB in one process: ", .{@as(f64, @floatFromInt(process.bytes)) / 1e9});
            const named = @min(process.count, process.tests.len);
            if (process.count != 1) try w.print("one of {d} tests, ", .{process.count});
            for (process.tests[0..named], 0..) |t, i| try w.print("{s}{s}", .{ if (i == 0) "" else "; ", names[t] });
            try w.writeAll(if (named < process.count) "; ...\n" else "\n");
        }
    }

    /// The error of each of these processes that ran no test declared heavy, and how many there were.
    pub fn writeUndeclared(self: *const Largest, w: *std.Io.Writer, suite: []const u8, names: []const []const u8, heavy: []const bool) std.Io.Writer.Error!usize {
        var count: usize = 0;
        for (self.named) |process| {
            const tests = process.tests[0..@min(process.count, process.tests.len)];
            if (process.bytes == 0 or tests.len == 0) continue;
            for (tests) |t| {
                if (t < heavy.len and heavy[t]) break;
            } else {
                count += 1;
                try w.print("error: 'test {s}' failed: a process held {d:.2} GB, {s}{s}. A test that holds more than 1 GB is declared (tools/test_suites.zig `heavy`), and then no two of them run beside each other; -Dlaunch-batch=1 says which test it is, and whether it can do with less is the first question\n", .{
                    suite,                                                     @as(f64, @floatFromInt(process.bytes)) / 1e9,
                    if (process.count == 1) "" else "the first of its tests ", names[tests[0]],
                });
            }
        }
        return count;
    }
};

test "the five processes that held the most are named with their tests, the largest first, and none that held little" {
    const names = [_][]const u8{ "a.test.0", "a.test.1", "a.test.2" };
    var largest: Largest = .{};
    var none: std.Io.Writer.Allocating = .init(testing.allocator);
    defer none.deinit();
    largest.add(.of(999_999_999, &.{0}));
    try largest.write(&none.writer, &names);
    try testing.expectEqualStrings("", none.written());
    for ([_]u64{ 1_500, 4_330, 1_100, 2_000, 1_200, 1_300, 1_400 }) |megabytes| largest.add(.of(megabytes * 1_000_000, if (megabytes == 4_330) &.{ 2, 0 } else &.{1}));
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try largest.write(&aw.writer, &names);
    try testing.expectEqualStrings(
        \\  held 4.33 GB in one process: one of 2 tests, a.test.2; a.test.0
        \\  held 2.00 GB in one process: a.test.1
        \\  held 1.50 GB in one process: a.test.1
        \\  held 1.40 GB in one process: a.test.1
        \\  held 1.30 GB in one process: a.test.1
        \\
    , aw.written());
    // Each that no declaration explains is an error.
    var errors: std.Io.Writer.Allocating = .init(testing.allocator);
    defer errors.deinit();
    try testing.expectEqual(@as(usize, 6), try largest.writeUndeclared(&errors.writer, "tests-a", &names, &.{ false, false, true }));
    try testing.expectEqual(@as(usize, 6), std.mem.count(u8, errors.written(), "error: 'test tests-a' failed: a process held "));
    try testing.expect(std.mem.indexOf(u8, errors.written(), "4.33") == null);
    try testing.expectEqual(@as(usize, 0), try largest.writeUndeclared(&errors.writer, "tests-a", &names, &.{ true, true, true }));
    // A process with many tests names the first ten.
    var many: Largest = .{};
    many.add(.of(1_000_000_000, &@as([12]u32, @splat(0))));
    var long: std.Io.Writer.Allocating = .init(testing.allocator);
    defer long.deinit();
    try many.write(&long.writer, &names);
    try testing.expect(std.mem.endsWith(u8, long.written(), "a.test.0; ...\n"));
    try testing.expectEqual(@as(usize, 10), std.mem.count(u8, long.written(), "a.test.0"));
}

test "the ten slowest tests are named, the slowest first, and how many more there are" {
    const names = try testing.allocator.alloc([]const u8, 14);
    defer testing.allocator.free(names);
    @memset(names, "a.test.it");
    names[3] = "a.test.the slowest";
    names[7] = "a.test.the next";
    var slowest: Slowest = .{};
    for (0..names.len) |i| slowest.add(@intCast(i), switch (i) {
        3 => 100,
        7 => 99,
        // Ten seconds are not more than ten.
        0 => 10,
        else => 20 + i,
    } * std.time.ns_per_s);
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try slowest.write(&aw.writer, names);
    try testing.expect(std.mem.startsWith(u8, aw.written(), "  slow: 100.0 s: a.test.the slowest\n  slow: 99.0 s: a.test.the next\n  slow: 33.0 s: a.test.it\n"));
    try testing.expect(std.mem.endsWith(u8, aw.written(), "  slow: 25.0 s: a.test.it\n  slow: and 3 more\n"));
    try testing.expectEqual(11, std.mem.count(u8, aw.written(), "\n"));
}

/// A test that did not pass, for a person: its verdict, name, how its first
/// run ended, where it ran (batch, position, seed), its alone runs and its
/// prefix replay, then the end of its output.
///
///   FAIL css.x_test.test.it (first run: fail, batch 3 position 4, seed 0x1f; alone: fail fail)
///
/// A test the launcher could not start says so instead, and names why:
///
///   LAUNCHER-ERROR x.test.it (not run: the launcher could not start its process, batch 0 position 4, seed 0x1f)
///   launcher: could not start the test process: could not spawn ...
///
/// `results`: the run's result file (--out), or null when it has none.
pub fn writeVerdictBlock(w: *std.Io.Writer, name: []const u8, rec: *const sched.TestRecord, seed: u64, results: ?[]const u8) std.Io.Writer.Error!void {
    if (rec.first == .launcher_error) {
        try w.print("{s} {s} (not run: the launcher could not start its process, batch {d} position {d}, seed 0x{x})\n{s}\n", .{
            rec.verdict.label(), name, rec.batch, rec.position, seed, std.mem.trimEnd(u8, rec.cause, "\n"),
        });
        return;
    }
    try w.print("{s} {s} (first run: {t}, batch {d} position {d}, seed 0x{x}; alone:", .{
        rec.verdict.label(), name, rec.first, rec.batch, rec.position, seed,
    });
    for (rec.aloneRuns()) |s| try w.print(" {t}", .{s});
    if (rec.replay) |s| try w.print("; after the tests before it in its process (from position {d}): {t}", .{ rec.process_start, s });
    if (rec.chance_runs != 0) try w.print("; alone again: {d} of {d}", .{ rec.chance_ok, rec.chance_runs });
    try w.writeAll(")\n");
    if (rec.cause.len != 0) try w.print("{s}\n", .{std.mem.trimEnd(u8, rec.cause, "\n")});
    try writeOutputExcerpt(w, rec.output, results);
}

/// Lines of a test's output a verdict block shows: its last `tail_lines`,
/// and, when a crash report starts above them, that report's first
/// `crash_head_lines`.
const tail_lines = 40;
const crash_head_lines = 20;

/// What a verdict block shows of a test's output: its end, and the start of
/// the crash report that ended it when that is above the end - the panic
/// message or the signal, and the frames nearest it, which name the cause.
/// The end alone lost them: a panic 44 lines above the end of a shuffled
/// tests-v8 process's output kept only its frames from gc.onObjectFreed
/// down, and a test's own hook panicking on `current.?` was read as a
/// crash in the wrapper cache (lane crashes7: workerteardown1_global_last_test).
///
/// Where lines are left out it says how many, and where they are kept: a line
/// that a reader looks for and does not find may stand there (GitHub #1435).
fn writeOutputExcerpt(w: *std.Io.Writer, output: []const u8, results: ?[]const u8) std.Io.Writer.Error!void {
    const tail = lastLines(output, tail_lines);
    if (tail.len == 0) return;
    const tail_at = @intFromPtr(tail.ptr) - @intFromPtr(output.ptr);
    const crash_at = lastCrashStart(output[0..tail_at]) orelse tail_at;
    try writeLeftOut(w, output[0..crash_at], results);
    if (crash_at < tail_at) {
        const head = firstLines(output[crash_at..tail_at], crash_head_lines);
        try w.print("{s}\n", .{std.mem.trimEnd(u8, head, "\n")});
        try writeLeftOut(w, output[crash_at + head.len .. tail_at], results);
    }
    try w.print("{s}\n", .{tail});
}

/// `lines`, each with its newline, stand here and are not shown.
fn writeLeftOut(w: *std.Io.Writer, lines: []const u8, results: ?[]const u8) std.Io.Writer.Error!void {
    const count = std.mem.countScalar(u8, lines, '\n');
    if (count == 0) return;
    try w.print("... {d} line{s} left out here; ", .{ count, if (count == 1) "" else "s" });
    if (results) |path| try w.print("the whole output is in {s}.log\n", .{path}) else try w.writeAll("--out=FILE keeps the whole output, in FILE.log\n");
}

/// Where the last crash report in `s` begins: a line Zig's panic or signal
/// handler starts one with (`thread N panic: `, `Segmentation fault at
/// address`, ...), ThreadSanitizer's, or the launcher's of a test at its
/// limit. The last one, since a process
/// ends at its crash and earlier tests of its batch may print panics they
/// expect.
fn lastCrashStart(s: []const u8) ?usize {
    var found: ?usize = null;
    var start: usize = 0;
    while (start < s.len) {
        const end = std.mem.indexOfScalarPos(u8, s, start, '\n') orelse s.len;
        if (startsCrash(s[start..end])) found = start;
        start = end + 1;
    }
    return found;
}

fn startsCrash(line: []const u8) bool {
    if (std.mem.startsWith(u8, line, "WARNING: ThreadSanitizer:")) return true;
    // No crash, but ended too, and what it did is said first (child.zig `timedOut`).
    if (std.mem.startsWith(u8, line, "launcher: test timed out after ")) return true;
    var rest = line;
    // Zig names the thread first: "thread 136140834 panic: ...".
    if (std.mem.startsWith(u8, rest, "thread ")) {
        var i: usize = "thread ".len;
        while (i < rest.len and std.ascii.isDigit(rest[i])) i += 1;
        if (i == "thread ".len or i == rest.len or rest[i] != ' ') return false;
        rest = rest[i + 1 ..];
    }
    const starts = [_][]const u8{ "panic: ", "Segmentation fault at address", "Bus error at address", "Illegal instruction at address" };
    for (starts) |prefix| if (std.mem.startsWith(u8, rest, prefix)) return true;
    return false;
}

/// The first `n` lines of `s`, each with its newline.
fn firstLines(s: []const u8, n: usize) []const u8 {
    var count: usize = 0;
    for (s, 0..) |c, i| {
        if (c != '\n') continue;
        count += 1;
        if (count == n) return s[0 .. i + 1];
    }
    return s;
}

/// The tests the launcher could not run, once per run, grouped by cause:
/// what fails the run when a test process could not be started. Each cause
/// is one line in the build runner's own form, `error: '<step>' failed:`,
/// naming the suite's step (never a test: none failed), the path and the
/// errno - the line gate scripts grep for (tmp/remote/gate-main.sh:
/// `^error: '`), so a run whose skipped tests hide a launcher failure never
/// reads green. The tests it hit follow, indented.
///
///   error: 'test tests-x' failed: LAUNCHER-ERROR, 3 tests not run (the launcher failed, not them): launcher: could not start the test process: could not take a test-process slot, /c/test-launcher-slots/slot-0: FileNotFound (ENOENT)
///       x.test.one
///       ...
pub fn writeLauncherErrors(w: *std.Io.Writer, gpa: std.mem.Allocator, suite: []const u8, names: []const []const u8, records: []const sched.TestRecord) !void {
    const Cause = struct { text: []const u8, count: u32 = 0, first: [max_named]u32 = undefined };
    var causes: std.ArrayList(Cause) = .empty;
    defer causes.deinit(gpa);
    for (records, 0..) |*rec, t| {
        if (rec.verdict != .launcher_error) continue;
        const text = std.mem.trimEnd(u8, rec.cause, "\n");
        const c = for (causes.items) |*c| {
            if (std.mem.eql(u8, c.text, text)) break c;
        } else c: {
            try causes.append(gpa, .{ .text = text });
            break :c &causes.items[causes.items.len - 1];
        };
        if (c.count < max_named) c.first[c.count] = @intCast(t);
        c.count += 1;
    }
    for (causes.items) |c| {
        try w.print("error: 'test {s}' failed: LAUNCHER-ERROR, {d} test{s} not run (the launcher failed, not {s}): {s}\n", .{
            suite,                                                  c.count, if (c.count == 1) "" else "s", if (c.count == 1) "it" else "them",
            if (c.text.len != 0) c.text else "(no cause recorded)",
        });
        for (c.first[0..@min(c.count, max_named)]) |t| try w.print("      {s}\n", .{names[t]});
        if (c.count > max_named) try w.print("      and {d} more\n", .{c.count - max_named});
    }
}

/// Tests named per cause in `writeLauncherErrors`.
const max_named = 5;

/// The last `n` lines of `s`: the end of a test's output (`writeOutputExcerpt`).
pub fn lastLines(s: []const u8, n: usize) []const u8 {
    const trimmed = std.mem.trimEnd(u8, s, "\n");
    var count: usize = 0;
    var i = trimmed.len;
    while (i > 0) : (i -= 1) {
        if (trimmed[i - 1] == '\n') {
            count += 1;
            if (count == n) return trimmed[i..];
        }
    }
    return trimmed;
}

/// Durations from an earlier run's result file, by test name: the input of
/// the longest-first claim order. Lines that do not parse are skipped (an
/// old or truncated file only loses its timings). `index_of` maps a name to
/// this run's test index; `out[i]` gets that test's duration in ns.
pub fn readTimings(gpa: std.mem.Allocator, text: []const u8, index_of: *const std.StringHashMapUnmanaged(u32), out: []?u64) void {
    const Line = struct { name: []const u8, duration_ms: f64 };
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(Line, gpa, line, .{ .ignore_unknown_fields = true }) catch continue;
        defer parsed.deinit();
        const i = index_of.get(parsed.value.name) orelse continue;
        if (i >= out.len or parsed.value.duration_ms < 0) continue;
        out[i] = @intFromFloat(parsed.value.duration_ms * std.time.ns_per_ms);
    }
}

const testing = std.testing;

test "lastLines keeps the end" {
    try testing.expectEqualStrings("c\nd", lastLines("a\nb\nc\nd\n", 2));
    try testing.expectEqualStrings("a\nb", lastLines("a\nb", 5));
    try testing.expectEqualStrings("", lastLines("", 5));
}

test "a verdict block names the verdict, the runs, the batch, the seed and the output's end" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var rec: sched.TestRecord = .{ .batch = 2, .position = 1, .first = .crash, .ran = true, .verdict = .fail };
    rec.alone[0] = .crash;
    rec.alone_len = 1;
    var output = "panic: here\n".*;
    rec.output = &output;
    try writeVerdictBlock(&aw.writer, "x.test.boom", &rec, 0x2a, null);
    try testing.expectEqualStrings("FAIL x.test.boom (first run: crash, batch 2 position 1, seed 0x2a; alone: crash)\npanic: here\n", aw.written());
}

/// A panic's trace of `frames` frames under its message, as Zig prints one:
/// three lines a frame (where, the source line, the caret).
fn panicTrace(buf: []u8, frames: usize) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("thread 1 panic: attempt to use null value\n") catch unreachable;
    for (0..frames) |i| w.print("/src/f{d}.zig:1:1: 0x1 in f{d} (t)\n    f{d}();\n    ^\n", .{ i, i, i }) catch unreachable;
    return w.buffered();
}

test "a crash whose trace is longer than the tail: its block keeps the panic and the frames nearest it" {
    // Lane crashes7: workerteardown1's hook panicked on `current.?` 44 lines
    // above the end of its process's output, so a block of the last 40 lines
    // began at the third frame - gc.onObjectFreed - and the panic and the
    // hook that raised it were read as a crash in the wrapper cache.
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var buf: [4096]u8 = undefined;
    const trace = panicTrace(&buf, 15);
    var output: [4096]u8 = undefined;
    const prefix = "an earlier test's line\n";
    @memcpy(output[0..prefix.len], prefix);
    @memcpy(output[prefix.len..][0..trace.len], trace);
    var rec: sched.TestRecord = .{ .batch = 0, .position = 1118, .first = .crash, .ran = true, .verdict = .flaky, .output = output[0 .. prefix.len + trace.len] };
    rec.alone[0] = .pass;
    rec.alone_len = 1;
    try writeVerdictBlock(&aw.writer, "x.test.hooked", &rec, 0x171a, null);
    const block = aw.written();
    // The panic and the frame that raised it, then the rest of the trace -
    // every line of it once, none lost between the two.
    try testing.expect(std.mem.indexOf(u8, block, "thread 1 panic: attempt to use null value\n/src/f0.zig:1:1: 0x1 in f0 (t)\n") != null);
    try testing.expect(std.mem.indexOf(u8, block, "f14();\n    ^\n") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, block, "in f1 (t)"));
    try testing.expect(std.mem.indexOf(u8, block, "\n...\n") == null);
    // What came before the crash is not the crash's: only that there was some.
    try testing.expect(std.mem.indexOf(u8, block, "an earlier test's line") == null);
    try testing.expect(std.mem.indexOf(u8, block, "alone: pass)\n... 1 line left out here;") != null);
    try testing.expectEqual(1, std.mem.count(u8, block, "left out here"));
}

test "a crash far above the end of the output: its first lines, a gap, then the end" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var buf: [16384]u8 = undefined;
    const trace = panicTrace(&buf, 60);
    var rec: sched.TestRecord = .{ .batch = 0, .position = 3, .first = .crash, .ran = true, .verdict = .fail, .output = @constCast(trace) };
    rec.alone[0] = .crash;
    rec.alone_len = 1;
    try writeVerdictBlock(&aw.writer, "x.test.deep", &rec, 0x3, null);
    const block = aw.written();
    try testing.expect(std.mem.indexOf(u8, block, "thread 1 panic: attempt to use null value\n/src/f0.zig") != null);
    try testing.expect(std.mem.indexOf(u8, block, "\n... 121 lines left out here;") != null);
    try testing.expectEqual(1, std.mem.count(u8, block, "left out here"));
    try testing.expect(std.mem.indexOf(u8, block, "in f30 (t)") == null);
    try testing.expect(std.mem.indexOf(u8, block, "f59();\n    ^\n") != null);
}

test "the crash that ends the output is the one shown: a signal, a sanitizer's report, or what the launcher says of a test at its limit" {
    inline for (.{ "Segmentation fault at address 0x10", "Bus error at address 0x8", "Illegal instruction at address 0x4", "WARNING: ThreadSanitizer: data race (pid=1)", "launcher: test timed out after 300 s" }) |first| {
        var aw: std.Io.Writer.Allocating = .init(testing.allocator);
        defer aw.deinit();
        var output: [8192]u8 = undefined;
        var w: std.Io.Writer = .fixed(&output);
        // An earlier test's expected panic, long before the crash.
        try w.writeAll("thread 2 panic: an expected one\n");
        for (0..50) |i| try w.print("line {d}\n", .{i});
        try w.print("{s}\n", .{first});
        for (0..60) |i| try w.print("frame {d}\n", .{i});
        var rec: sched.TestRecord = .{ .batch = 0, .position = 9, .first = .crash, .ran = true, .verdict = .fail, .output = w.buffered() };
        rec.alone[0] = .crash;
        rec.alone_len = 1;
        try writeVerdictBlock(&aw.writer, "x.test.signal", &rec, 0x9, null);
        const block = aw.written();
        try testing.expect(std.mem.indexOf(u8, block, first ++ "\nframe 0\n") != null);
        try testing.expect(std.mem.indexOf(u8, block, "an expected one") == null);
        try testing.expect(std.mem.indexOf(u8, block, "frame 59") != null);
    }
}

test "output with no crash in it, or one inside the end: how much is above the end and where it is kept, then the end" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var output: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&output);
    for (0..100) |i| try w.print("line {d}\n", .{i});
    var rec: sched.TestRecord = .{ .batch = 0, .position = 0, .first = .fail, .ran = true, .verdict = .fail, .output = w.buffered() };
    try writeVerdictBlock(&aw.writer, "x.test.plain", &rec, 0x1, "tmp/test-launch/tests-x.jsonl");
    const name = "FAIL x.test.plain (first run: fail, batch 0 position 0, seed 0x1; alone:)\n";
    const expected = try std.fmt.allocPrint(testing.allocator, name ++ "... 60 lines left out here; the whole output is in tmp/test-launch/tests-x.jsonl.log\n{s}\n", .{lastLines(w.buffered(), 40)});
    defer testing.allocator.free(expected);
    try testing.expectEqualStrings(expected, aw.written());

    // A crash inside the last 40 lines is shown by the end alone.
    aw.clearRetainingCapacity();
    w = .fixed(&output);
    for (0..100) |i| try w.print("line {d}\n", .{i});
    try w.writeAll("thread 1 panic: near the end\n");
    for (0..10) |i| try w.print("frame {d}\n", .{i});
    rec.output = w.buffered();
    try writeVerdictBlock(&aw.writer, "x.test.plain", &rec, 0x1, null);
    const expected_near = try std.fmt.allocPrint(testing.allocator, name ++ "... 71 lines left out here; --out=FILE keeps the whole output, in FILE.log\n{s}\n", .{lastLines(w.buffered(), 40)});
    defer testing.allocator.free(expected_near);
    try testing.expectEqualStrings(expected_near, aw.written());

    // One that is shown whole says nothing.
    aw.clearRetainingCapacity();
    w = .fixed(&output);
    for (0..40) |i| try w.print("line {d}\n", .{i});
    rec.output = w.buffered();
    try writeVerdictBlock(&aw.writer, "x.test.plain", &rec, 0x1, null);
    const whole = try std.fmt.allocPrint(testing.allocator, name ++ "{s}", .{w.buffered()});
    defer testing.allocator.free(whole);
    try testing.expectEqualStrings(whole, aw.written());
}

test "a test the launcher could not start: its block says it did not run, and why" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var cause = "launcher: could not start the test process: could not spawn /x/t: FileNotFound (ENOENT); it is not there now\n".*;
    const rec: sched.TestRecord = .{ .batch = 0, .position = 4, .first = .launcher_error, .ran = true, .verdict = .launcher_error, .cause = &cause };
    try writeVerdictBlock(&aw.writer, "x.test.it", &rec, 0x1f, null);
    try testing.expectEqualStrings(
        "LAUNCHER-ERROR x.test.it (not run: the launcher could not start its process, batch 0 position 4, seed 0x1f)\n" ++
            "launcher: could not start the test process: could not spawn /x/t: FileNotFound (ENOENT); it is not there now\n",
        aw.written(),
    );
}

test "a failure whose classification the launcher could not finish: its runs, the cause, then its output" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var cause = "launcher: could not start the test process: no slot\n".*;
    var output = "expected 1, found 2\n".*;
    var rec: sched.TestRecord = .{ .batch = 1, .position = 2, .first = .fail, .ran = true, .verdict = .launcher_error, .cause = &cause, .output = &output };
    rec.alone[0] = .launcher_error;
    rec.alone_len = 1;
    try writeVerdictBlock(&aw.writer, "x.test.it", &rec, 0x2, null);
    try testing.expectEqualStrings(
        "LAUNCHER-ERROR x.test.it (first run: fail, batch 1 position 2, seed 0x2; alone: launcher_error)\n" ++
            "launcher: could not start the test process: no slot\nexpected 1, found 2\n",
        aw.written(),
    );
}

test "a verdict of chance says how often it passed alone" {
    var rec: sched.TestRecord = .{ .batch = 3, .position = 4, .first = .timeout, .ran = true, .alone_len = 2, .replay = .pass, .chance_runs = 20, .chance_ok = 20, .verdict = .chance };
    rec.alone[0] = .pass;
    rec.alone[1] = .pass;
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try writeVerdictBlock(&aw.writer, "x.test.it", &rec, 0x1f, null);
    try testing.expect(std.mem.startsWith(u8, aw.written(), "CHANCE x.test.it (first run: timeout, batch 3 position 4, seed 0x1f; alone: pass pass; after the tests before it in its process (from position 0): pass; alone again: 20 of 20)\n"));
    aw.clearRetainingCapacity();
    try writeLine(&aw.writer, "x.test.it", 7, &rec, 0x1f);
    try testing.expect(std.mem.find(u8, aw.written(), "\"status\":\"CHANCE\",\"first\":\"timeout\",\"alone\":[\"pass\",\"pass\"],\"replay\":\"pass\",\"chance\":[20,20],\"batch\":3") != null);
}

test "the launcher errors of a run, once, grouped by cause, with the tests they hit" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var slot_cause = "launcher: could not start the test process: could not take a test-process slot, /c/slot-0: FileNotFound (ENOENT)\n".*;
    var spawn_cause = "launcher: could not start the test process: could not spawn /x/t: FileBusy (ETXTBSY); it is there now\n".*;
    const names = [_][]const u8{ "s.test.0", "s.test.1", "s.test.2", "s.test.3", "s.test.4", "s.test.5", "s.test.6", "s.test.7", "s.test.8" };
    var records: [names.len]sched.TestRecord = @splat(.{ .verdict = .pass });
    for (0..7) |t| records[t] = .{ .first = .launcher_error, .verdict = .launcher_error, .cause = &slot_cause };
    records[8] = .{ .first = .launcher_error, .verdict = .launcher_error, .cause = &spawn_cause };
    try writeLauncherErrors(&aw.writer, testing.allocator, "tests-s", &names, &records);
    try testing.expectEqualStrings(
        "error: 'test tests-s' failed: LAUNCHER-ERROR, 7 tests not run (the launcher failed, not them): launcher: could not start the test process: could not take a test-process slot, /c/slot-0: FileNotFound (ENOENT)\n" ++
            "      s.test.0\n      s.test.1\n      s.test.2\n      s.test.3\n      s.test.4\n      and 2 more\n" ++
            "error: 'test tests-s' failed: LAUNCHER-ERROR, 1 test not run (the launcher failed, not it): launcher: could not start the test process: could not spawn /x/t: FileBusy (ETXTBSY); it is there now\n" ++
            "      s.test.8\n",
        aw.written(),
    );
    // What the gate scripts grep finds every cause, and nothing else.
    var it = std.mem.splitScalar(u8, aw.written(), '\n');
    var gate_lines: u32 = 0;
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "error: '")) gate_lines += 1;
    }
    try testing.expectEqual(@as(u32, 2), gate_lines);
    // None: nothing printed.
    var clean: std.Io.Writer.Allocating = .init(testing.allocator);
    defer clean.deinit();
    try writeLauncherErrors(&clean.writer, testing.allocator, "tests-s", &names, records[7..8]);
    try testing.expectEqual(@as(usize, 0), clean.written().len);
}

test "timings: an earlier result file's durations by name; bad lines and unknown names are skipped" {
    var index_of: std.StringHashMapUnmanaged(u32) = .empty;
    defer index_of.deinit(testing.allocator);
    try index_of.put(testing.allocator, "a.test.one", 0);
    try index_of.put(testing.allocator, "a.test.two", 1);
    var out = [_]?u64{ null, null, null };
    readTimings(testing.allocator,
        \\{"name":"a.test.two","index":1,"status":"PASS","duration_ms":12.500}
        \\not json
        \\{"name":"gone.test","duration_ms":3.000}
        \\{"name":"a.test.one","duration_ms":0.250,"seed":"0x1"}
    , &index_of, &out);
    try testing.expectEqual(@as(?u64, 250_000), out[0]);
    try testing.expectEqual(@as(?u64, 12_500_000), out[1]);
    try testing.expectEqual(@as(?u64, null), out[2]);
}

test "json strings escape quotes, backslashes and control characters" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    try writeJsonString(&aw.writer, "a\"b\\c\nd\x01");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\nd\\u0001\"", aw.written());
}

test "a LAUNCHER-ERROR result line carries its cause" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var cause = "launcher: could not start the test process: no slot\n".*;
    const rec: sched.TestRecord = .{ .first = .launcher_error, .ran = true, .verdict = .launcher_error, .cause = &cause };
    try writeLine(&aw.writer, "x.test.it", 0, &rec, 0x1);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("LAUNCHER-ERROR", parsed.value.object.get("status").?.string);
    try testing.expectEqualStrings("launcher_error", parsed.value.object.get("first").?.string);
    try testing.expectEqualStrings("launcher: could not start the test process: no slot", parsed.value.object.get("cause").?.string);
}

test "a result line carries the verdict, the runs, the batch and the seed" {
    var aw: std.Io.Writer.Allocating = .init(testing.allocator);
    defer aw.deinit();
    var rec: sched.TestRecord = .{ .batch = 3, .position = 4, .first = .fail, .ran = true, .ns = 12_500_000, .instructions = 28_300_000, .verdict = .order_dependent, .replay = .fail };
    rec.alone[0] = .pass;
    rec.alone[1] = .pass;
    rec.alone_len = 2;
    try writeLine(&aw.writer, "css.x_test.test.it \"works\"", 12, &rec, 0x1f);
    try testing.expectEqualStrings(
        "{\"name\":\"css.x_test.test.it \\\"works\\\"\",\"index\":12,\"status\":\"ORDER-DEPENDENT\",\"first\":\"fail\"," ++
            "\"alone\":[\"pass\",\"pass\"],\"replay\":\"fail\",\"batch\":3,\"position\":4,\"seed\":\"0x1f\",\"duration_ms\":12.500,\"instructions\":28300000}\n",
        aw.written(),
    );
    // Every line is valid JSON.
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, aw.written(), .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("ORDER-DEPENDENT", parsed.value.object.get("status").?.string);
}

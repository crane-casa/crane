//! Speedometer 3.1 (GitHub #1173): the benchmark that the makers of Chrome,
//! Firefox and Safari agree on, run whole and unchanged beside the suite of
//! tests/perf/. It has files of its own, one for each round of a machine, one
//! line in it for each engine that the round measured (`Line`): the score that
//! the benchmark worked out, and of each of its 20 tests every iteration's
//! time, the script's part ("sync") and the part that ends after the page was
//! drawn ("async") apart.
//!
//! A round measures Crane. Another browser's figures stand from the newest
//! round that measured it, on the same machine and with the same benchmark
//! (`Shown`): the page says of which round they are.

const std = @import("std");
const Allocator = std.mem.Allocator;
const journal = @import("journal.zig");
const standing = @import("standing.zig");
const stats = @import("stats.zig");

pub const format_name = "crane-speedometer/1";

pub const Benchmark = struct { version: []const u8, commit: []const u8 };

/// The mean of the iterations' scores and the benchmark's own 95 in 100
/// interval of it.
pub const Score = struct { value: f64, delta: f64 };

pub const Part = enum { script, drawing };

pub const Test = struct {
    name: []const u8,
    /// Every iteration's milliseconds, in the order they ran.
    sync_ms: []const f64,
    async_ms: []const f64,
    /// Why its time does not count: the page had other elements after a step
    /// than it has in Chrome and Firefox.
    message: ?[]const u8 = null,

    /// The middle iteration of a part; null for a test without a usable time.
    pub fn middle(t: *const Test, arena: Allocator, part: Part) !?f64 {
        if (t.message != null) return null;
        return stats.median(arena, switch (part) {
            .script => t.sync_ms,
            .drawing => t.async_ms,
        });
    }
};

/// One engine's figures of one round.
pub const Line = struct {
    format: []const u8,
    round: u32,
    /// UTC, "2026-12-28T10:10:00Z".
    time: []const u8,
    host: journal.Host,
    engine: journal.Engine,
    /// What ran is not the browser itself but its engine in a web view of the
    /// system (safari_view.zig): Safari's, on a Mac whose screen is locked.
    web_view: bool = false,
    benchmark: Benchmark,
    /// How often each test ran.
    iterations: u32,
    status: enum { ok, failed },
    message: ?[]const u8 = null,
    score: ?Score = null,
    tests: []const Test = &.{},

    pub fn find(l: *const Line, name: []const u8) ?*const Test {
        for (l.tests) |*t| if (std.mem.eql(u8, t.name, name)) return t;
        return null;
    }

    pub fn counts(l: *const Line) bool {
        return l.status == .ok and l.score != null;
    }
};

/// Every line of a file; blank ones are skipped, and so is what a line says
/// beyond `Line` (the runs' counters). On a bad line, `failure` says which and
/// why.
pub fn parse(arena: Allocator, bytes: []const u8, failure: *journal.Failure) ![]const Line {
    var out: std.ArrayList(Line) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const text = std.mem.trim(u8, raw, " \t\r");
        if (text.len == 0) continue;
        try out.append(arena, parseLine(arena, text) catch |err| {
            failure.* = .{ .line = n, .err = err };
            return err;
        });
    }
    return out.items;
}

fn parseLine(arena: Allocator, text: []const u8) !Line {
    const l = try std.json.parseFromSliceLeaky(Line, arena, text, .{ .ignore_unknown_fields = true });
    if (!std.mem.eql(u8, l.format, format_name)) return error.UnknownFormat;
    if (l.status == .ok and l.tests.len == 0) return error.NoTests;
    return l;
}

pub const Shown = ShownOf(Line);

/// What one machine's files of a benchmark show: its newest Crane, the Crane of the round
/// before, and the other browsers' figures as they stand. `L` is a file's line, of this
/// benchmark or of those of suites.zig.
pub fn ShownOf(comptime L: type) type {
    return struct {
        const Self = @This();

        now: *const L,
        before: ?*const L = null,
        /// In the order they were asked for.
        others: []const *const L = &.{},

        /// Null where no round of Crane counts.
        pub fn of(arena: Allocator, lines: []const L, others: []const journal.EngineName) !?Self {
            const now = newest(lines, .crane, null, std.math.maxInt(u32)) orelse return null;
            var theirs: std.ArrayList(*const L) = .empty;
            for (others) |e| if (newest(lines, e, now, now.round)) |l| try theirs.append(arena, l);
            return .{ .now = now, .before = if (now.round > 0) newest(lines, .crane, now, now.round - 1) else null, .others = theirs.items };
        }

        /// `engine`'s newest line that counts, of a round up to `last`, on the machine and with the benchmark of `beside`.
        fn newest(lines: []const L, engine: journal.EngineName, beside: ?*const L, last: u32) ?*const L {
            var best: ?*const L = null;
            for (lines) |*l| {
                if (l.engine.name != engine or !l.counts() or l.round > last) continue;
                if (beside) |b| if (!standing.sameMachine(&l.host, &b.host) or !std.mem.eql(u8, l.benchmark.commit, b.benchmark.commit)) continue;
                if (best == null or l.round > best.?.round) best = l;
            }
            return best;
        }
    };
}

// ---------------------------------------------------------------------------

const testing = std.testing;

const machine = "\"host\":{\"name\":\"m\",\"os\":\"Ubuntu 26.04.1 LTS (Linux 7.0.0-48-generic)\",\"arch\":\"x86_64\",\"cpu\":\"AMD RYZEN AI MAX+ 395 w/ Radeon 8060S\",\"cores\":32,\"memory_bytes\":131730464768,\"tuning\":\"smt=1\"}";

fn lineOf(arena: Allocator, round: u32, name: []const u8, version: []const u8, host: []const u8, commit: []const u8, status: []const u8, score: f64) ![]const u8 {
    return std.fmt.allocPrint(arena, "{{\"format\":\"crane-speedometer/1\",\"round\":{d},\"time\":\"2026-12-28T10:10:00Z\",{s},\"engine\":{{\"name\":\"{s}\",\"version\":\"{s}\",\"build\":\"b\",\"commit\":null,\"binary\":\"/b/x\",\"binary_sha256\":\"abababababababababababababababababababababababababababababababab\",\"flags\":[\"--headless\"]}},\"benchmark\":{{\"version\":\"3.1\",\"commit\":\"{s}\"}},\"iterations\":4,\"status\":\"{s}\",\"message\":null,\"score\":{{\"value\":{d},\"delta\":0.4}},\"tests\":[{{\"name\":\"TodoMVC-Vue\",\"sync_ms\":[4,9,5,6],\"async_ms\":[20,30,22,24],\"elements\":[7,7]}},{{\"name\":\"Perf-Dashboard\",\"sync_ms\":[40,41,42,43],\"async_ms\":[1,1,1,1],\"elements\":[3],\"message\":\"other elements\"}}],\"runs\":[{{\"seconds\":8.0}}]}}\n", .{ round, host, name, version, commit, status, score });
}

test "a file of Speedometer's figures: a line for each engine, the middle iteration of each part, and what the page does not read skipped (GitHub #1173)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: journal.Failure = .{};
    const lines = try parse(a, try std.mem.concat(a, u8, &.{ try lineOf(a, 31, "crane", "aaa", machine, "c1", "ok", 15.25), "\n", try lineOf(a, 31, "chrome", "160.0", machine, "c1", "ok", 24) }), &failure);
    try testing.expectEqual(@as(usize, 2), lines.len);
    const crane = lines[0];
    try testing.expectEqual(journal.EngineName.crane, crane.engine.name);
    try testing.expectEqual(@as(f64, 15.25), crane.score.?.value);
    try testing.expectEqual(@as(?f64, 5.5), try crane.find("TodoMVC-Vue").?.middle(a, .script));
    try testing.expectEqual(@as(?f64, 23), try crane.find("TodoMVC-Vue").?.middle(a, .drawing));
    // A test that made another page than Chrome and Firefox has no time.
    try testing.expectEqual(@as(?f64, null), try crane.find("Perf-Dashboard").?.middle(a, .script));
    try testing.expect(crane.find("TodoMVC-jQuery") == null);
}

test "a line that is not one of Speedometer's is refused, and the failure says which line it is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: journal.Failure = .{};
    const good = try lineOf(a, 31, "crane", "aaa", machine, "c1", "ok", 15);
    const other = try std.mem.replaceOwned(u8, a, good, "crane-speedometer/1", "crane-perf/1");
    try testing.expectError(error.UnknownFormat, parse(a, try std.mem.concat(a, u8, &.{ good, other }), &failure));
    try testing.expectEqual(@as(usize, 2), failure.line);
    try testing.expectError(error.NoTests, parse(a, try std.mem.replaceOwned(u8, a, good, good[std.mem.indexOf(u8, good, "\"tests\":").?..std.mem.indexOf(u8, good, ",\"runs\"").?], "\"tests\":[]"), &failure));
}

test "what a machine's files show: the newest Crane, the round before it, and each browser's newest figure on this machine with this benchmark" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const elsewhere = try std.mem.replaceOwned(u8, a, machine, "\"cores\":32", "\"cores\":16");
    // A restart leaves a few MB less, on the same machine; another kernel makes it another one (standing.zig).
    const restarted = try std.mem.replaceOwned(u8, a, machine, "131730464768", "131725000000");
    const upgraded = try std.mem.replaceOwned(u8, a, machine, "7.0.0-48", "7.0.0-49");
    var failure: journal.Failure = .{};
    const lines = try parse(a, try std.mem.concat(a, u8, &.{
        try lineOf(a, 33, "crane", "c33", restarted, "c1", "ok", 18),
        try lineOf(a, 33, "chrome", "161.0", restarted, "c1", "failed", 1),
        try lineOf(a, 34, "firefox", "163.0", elsewhere, "c1", "ok", 9),
        try lineOf(a, 32, "firefox", "162.1", machine, "c0", "ok", 8),
        try lineOf(a, 32, "chrome", "160.1", upgraded, "c1", "ok", 30),
        try lineOf(a, 31, "firefox", "162.0", machine, "c1", "ok", 19),
        try lineOf(a, 31, "chrome", "160.0", machine, "c1", "ok", 24),
        try lineOf(a, 30, "chrome", "159.0", machine, "c1", "ok", 23),
        try lineOf(a, 31, "crane", "c31", machine, "c1", "ok", 15),
        try lineOf(a, 32, "crane", "c32", machine, "c1", "ok", 16),
        try lineOf(a, 34, "crane", "c34", machine, "c1", "failed", 2),
    }), &failure);
    const shown = (try Shown.of(a, lines, &.{ .chrome, .firefox, .safari })) orelse return error.NothingShown;
    try testing.expectEqualStrings("c33", shown.now.engine.version);
    try testing.expectEqualStrings("c32", shown.before.?.engine.version);
    try testing.expectEqual(@as(usize, 2), shown.others.len);
    try testing.expectEqualStrings("160.0", shown.others[0].engine.version);
    try testing.expectEqualStrings("162.0", shown.others[1].engine.version);
    // No Crane, nothing to show.
    try testing.expect(try Shown.of(a, lines[3..7], &.{.chrome}) == null);
}

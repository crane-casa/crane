//! JetStream 3 (GitHub #1174) and MotionMark 1.3.2's tests on a canvas (GitHub #2015), run unchanged beside the suite of tests/perf/, as Speedometer is
//! (speedometer.zig): files of their own, one for each round of a machine, one line in it for each engine that the round measured (`Line`).
//!
//! In both a higher number is better. JetStream works a score out of its 77 programs, which compute and draw nothing. MotionMark's score is of eight tests, and
//! seven of them draw what Crane paints only for who asks for the picture (GitHub #2735): a line has the tests that ran, each with its score, and none of the whole.

const std = @import("std");
const Allocator = std.mem.Allocator;
const journal = @import("journal.zig");
const speedometer = @import("speedometer.zig");

pub const format_name = "crane-suites/1";

pub const Suite = enum { jetstream, motionmark };

pub const Test = struct {
    name: []const u8,
    /// The average of its runs; null for one that no run finished.
    score: ?f64 = null,
};

/// One engine's figures of one round.
pub const Line = struct {
    format: []const u8,
    suite: Suite,
    /// Some tests alone, to try the way: no figure of the benchmark.
    part: ?[]const u8 = null,
    round: u32,
    /// UTC, "2026-12-28T10:10:00Z".
    time: []const u8,
    host: journal.Host,
    engine: journal.Engine,
    /// As in Speedometer's line.
    web_view: bool = false,
    benchmark: speedometer.Benchmark,
    status: enum { ok, failed },
    message: ?[]const u8 = null,
    /// The benchmark's own, the average of its runs; MotionMark has none here.
    score: ?f64 = null,
    tests: []const Test = &.{},

    pub fn find(l: *const Line, name: []const u8) ?*const Test {
        for (l.tests) |*t| if (std.mem.eql(u8, t.name, name)) return t;
        return null;
    }

    pub fn counts(l: *const Line) bool {
        if (l.status != .ok or l.part != null) return false;
        if (l.suite == .jetstream) return l.score != null;
        for (l.tests) |t| if (t.score != null) return true;
        return false;
    }
};

pub const Shown = speedometer.ShownOf(Line);

/// Every line of a file of `suite`, as speedometer.parse reads its own.
pub fn parse(arena: Allocator, suite: Suite, bytes: []const u8, failure: *journal.Failure) ![]const Line {
    var out: std.ArrayList(Line) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const text = std.mem.trim(u8, raw, " \t\r");
        if (text.len == 0) continue;
        try out.append(arena, parseLine(arena, suite, text) catch |err| {
            failure.* = .{ .line = n, .err = err };
            return err;
        });
    }
    return out.items;
}

fn parseLine(arena: Allocator, suite: Suite, text: []const u8) !Line {
    const l = try std.json.parseFromSliceLeaky(Line, arena, text, .{ .ignore_unknown_fields = true });
    if (!std.mem.eql(u8, l.format, format_name)) return error.UnknownFormat;
    if (l.suite != suite) return error.AnotherSuite;
    if (l.status == .ok and l.tests.len == 0) return error.NoTests;
    return l;
}

// ---------------------------------------------------------------------------

const testing = std.testing;

fn lineOf(arena: Allocator, suite: []const u8, round: u32, name: []const u8, score: []const u8, test_score: []const u8, part: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "{{\"format\": \"crane-suites/1\", \"suite\": \"{s}\", \"part\": {s}, \"round\": {d}, \"time\": \"2026-12-28T10:10:00Z\", \"host\": {{\"name\": \"m\", \"os\": \"macOS 27.3 (26C62)\", \"arch\": \"arm64\", \"cpu\": \"Apple M5 Pro\", \"cores\": 18, \"memory_bytes\": 68719476736, \"tuning\": \"\"}}, \"engine\": {{\"name\": \"{s}\", \"version\": \"1\", \"build\": \"b\", \"commit\": null, \"binary\": \"/b/x\", \"binary_sha256\": \"abababababababababababababababababababababababababababababababab\", \"flags\": []}}, \"web_view\": false, \"benchmark\": {{\"version\": \"3.0\", \"commit\": \"c1\"}}, \"status\": \"ok\", \"message\": null, \"score\": {s}, \"tests\": [{{\"name\": \"Images\", \"runs\": [{{\"Score\": 2.5}}], \"failed\": 0, \"score\": {s}}}], \"runs\": [{{\"seconds\": 8.0}}]}}\n", .{ suite, part, round, name, score, test_score });
}

test "a file of JetStream's figures and one of MotionMark's: the whole benchmark's score of the one, each test's of the other" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: journal.Failure = .{};
    const jet = try parse(a, .jetstream, try std.mem.concat(a, u8, &.{ try lineOf(a, "jetstream", 31, "crane", "500.687", "159.6", "null"), "\n", try lineOf(a, "jetstream", 31, "safari", "521.1", "166.7", "null") }), &failure);
    try testing.expectEqual(@as(usize, 2), jet.len);
    try testing.expect(jet[0].counts());
    try testing.expectEqual(@as(?f64, 500.687), jet[0].score);
    const images = try parse(a, .motionmark, try lineOf(a, "motionmark", 31, "crane", "null", "62.65", "null"), &failure);
    try testing.expect(images[0].counts());
    try testing.expectEqual(@as(?f64, 62.65), images[0].find("Images").?.score);
    // The newest that counts: not a run of some tests, nor one that no test finished in.
    const lines = try parse(a, .motionmark, try std.mem.concat(a, u8, &.{ try lineOf(a, "motionmark", 31, "crane", "null", "62.65", "null"), try lineOf(a, "motionmark", 33, "crane", "null", "70", "\"Images\""), try lineOf(a, "motionmark", 32, "crane", "null", "null", "null"), try lineOf(a, "motionmark", 31, "chrome", "null", "1226", "null") }), &failure);
    const shown = (try Shown.of(a, lines, &.{ .chrome, .firefox })) orelse return error.NothingShown;
    try testing.expectEqual(@as(u32, 31), shown.now.round);
    try testing.expectEqual(@as(usize, 1), shown.others.len);
}

test "a line of another benchmark or format is refused, and the failure says which line it is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var failure: journal.Failure = .{};
    const good = try lineOf(a, "jetstream", 31, "crane", "500", "159", "null");
    try testing.expectError(error.AnotherSuite, parse(a, .jetstream, try std.mem.concat(a, u8, &.{ good, try lineOf(a, "motionmark", 31, "crane", "null", "62", "null") }), &failure));
    try testing.expectEqual(@as(usize, 2), failure.line);
    try testing.expectError(error.UnknownFormat, parse(a, .jetstream, try std.mem.replaceOwned(u8, a, good, "crane-suites/1", "crane-perf/1"), &failure));
}

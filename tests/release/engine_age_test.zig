//! tools/release/engine_age.zig: whether the V8 that a release links still gets
//! repairs, and how many it lacks (GitHub #1354).

const std = @import("std");
const testing = std.testing;
const engine_age = @import("release_engine_age");
const Version = engine_age.Version;
const Day = engine_age.Day;

const ours = Version.parse("16.0.141.32-1").?;

/// V8's log of a branch, in Googlesource's form, with its line before the JSON.
/// Two patches and the changes that they hold came after ours.
const log_two_later =
    \\)]}'
    \\{
    \\  "log": [
    \\    { "commit": "e1", "committer": { "name": "bot", "time": "Wed Jan 06 13:30:52 2027" }, "message": "Version 16.0.141.34\n\nVersion incremented at https://example.org\n" },
    \\    { "commit": "e2", "committer": { "name": "bot", "time": "Wed Jan 06 11:00:00 2027" }, "message": "[M160] [maglev] A repair\n\nVersion 16.0.141.99 is in the text and no patch\n" },
    \\    { "commit": "e3", "committer": { "name": "bot", "time": "Mon Jan 04 08:00:01 2027" }, "message": "Version 16.0.141.33\n" },
    \\    { "commit": "e4", "committer": { "name": "bot", "time": "Wed Dec 23 13:30:52 2026" }, "message": "Version 16.0.141.32\n" },
    \\    { "commit": "e5", "committer": { "name": "bot", "time": "Wed Dec 23 13:28:04 2026" }, "message": "[M160] [x64][wasm] Another\n" }
    \\  ]
    \\}
;
const log_ours_newest =
    \\)]}'
    \\{ "log": [ { "committer": { "time": "Wed Dec 23 13:30:52 2026" }, "message": "Version 16.0.141.32\n" } ] }
;
/// Chrome's schedule of milestone 164, with what else it says of it.
const schedule_164 =
    \\{"mstones":[{"mstone":164,"branch_point":"2027-02-08T00:00:00","stable_date":"2027-03-02T00:00:00","stable_refresh_first":"2027-03-09T00:00:00","owners":{"mac":"x"}}]}
;

fn day(text: []const u8) !Day {
    var buffer: [128]u8 = undefined;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    return engine_age.stableDayOf(arena.allocator(), 1, try std.fmt.bufPrint(&buffer, "{{\"mstones\":[{{\"mstone\":1,\"stable_date\":\"{s}T00:00:00\"}}]}}", .{text}));
}

test "V8's numbers, with the archives' number behind them or without, and the Chrome that ships them" {
    try testing.expectEqual(Version{ .major = 16, .minor = 0, .build = 141, .patch = 32 }, ours);
    try testing.expectEqual(ours, Version.parse("16.0.141.32").?);
    try testing.expectEqual(@as(u32, 160), ours.milestone());
    try testing.expectEqual(@as(u32, 157), Version.parse("15.7.112.43-3").?.milestone());
    for ([_][]const u8{ "", "16", "16.0.141", "16.0.141.x", "16.0.141.32.1" }) |bad| try testing.expectEqual(@as(?Version, null), Version.parse(bad));
}

test "an extended stable milestone's V8 is repaired until the next one's, another's until the next milestone's" {
    try testing.expectEqual(@as(u32, 164), engine_age.endsWith(160));
    try testing.expectEqual(@as(u32, 158), engine_age.endsWith(157));
    try testing.expectEqual(@as(u32, 160), engine_age.endsWith(159));
}

test "the addresses asked: V8's log of our branch, and Chrome's schedule of a milestone" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("https://chromium.googlesource.com/v8/v8/+log/refs/branch-heads/16.0?format=JSON&n=200", try engine_age.logUrl(arena.allocator(), ours));
    try testing.expectEqualStrings("https://chromiumdash.appspot.com/fetch_milestone_schedule?mstone=164", try engine_age.scheduleUrl(arena.allocator(), 164));
}

test "what the branch has that we lack: the newest patch, and the first one with its day" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const two = try engine_age.missingOf(a, ours, log_two_later);
    try testing.expectEqual(@as(u32, 34), two.newest.patch);
    try testing.expectEqual(@as(u32, 33), two.since.?.version.patch);
    try testing.expectEqual((try day("2027-01-04")).number, two.since.?.day.number);

    const none = try engine_age.missingOf(a, ours, log_ours_newest);
    try testing.expectEqual(ours, none.newest);
    try testing.expect(none.since == null);

    // Another branch's log, or an error page, is no answer: never "newest".
    try testing.expectError(error.NoPatch, engine_age.missingOf(a, Version.parse("16.4.1.1").?, log_two_later));
    try testing.expectError(error.NoLog, engine_age.missingOf(a, ours, "Not Found"));
}

test "a branch is told from Chrome's schedule, and a schedule without the milestone is no answer" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ends = try engine_age.stableDayOf(arena.allocator(), 164, schedule_164);
    try testing.expectEqualStrings("March 2, 2027", try std.fmt.allocPrint(arena.allocator(), "{f}", .{ends}));
    try testing.expectError(error.NoMilestone, engine_age.stableDayOf(arena.allocator(), 168, schedule_164));
}

test "a day by its number: the first, a leap day, a year's end, and the clock's seconds" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(@as(i64, 0), (try day("1970-01-01")).number);
    try testing.expectEqual(@as(i64, 11016), (try day("2000-02-29")).number);
    for ([_][2][]const u8{ .{ "1970-01-01", "January 1, 1970" }, .{ "2000-02-29", "February 29, 2000" }, .{ "2026-12-31", "December 31, 2026" }, .{ "2028-03-01", "March 1, 2028" } }) |pair| {
        try testing.expectEqualStrings(pair[1], try std.fmt.allocPrint(a, "{f}", .{try day(pair[0])}));
    }
    // December 25, 2026, 10:09:46 UTC.
    try testing.expectEqual((try day("2026-12-25")).number, Day.ofSeconds(1798193386).number);
}

test "the verdict: the newest, a few patches short, time for the next branch, and late" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ends = try day("2027-03-02");
    const none = try engine_age.missingOf(a, ours, log_ours_newest);
    const two = try engine_age.missingOf(a, ours, log_two_later);
    const Case = struct { missing: engine_age.Missing, today: []const u8, verdict: engine_age.Verdict, said: []const u8 };
    for ([_]Case{
        .{ .missing = none, .today = "2026-12-25", .verdict = .newest, .said = "V8 16.0.141.32 (Chrome 160's) is the newest of its branch. The branch gets repairs until Chrome 164 is out on March 2, 2027." },
        .{ .missing = two, .today = "2027-01-05", .verdict = .lacks, .said = "V8 16.0.141.32 (Chrome 160's) lacks 2 patches of its branch: the first came 1 day ago, the newest is 16.0.141.34. The branch gets repairs until Chrome 164 is out on March 2, 2027." },
        .{ .missing = two, .today = "2027-02-01", .verdict = .lacks, .said = "V8 16.0.141.32 (Chrome 160's) lacks 2 patches of its branch: the first came 28 days ago, the newest is 16.0.141.34. The branch gets repairs until Chrome 164 is out on March 2, 2027." },
        .{ .missing = two, .today = "2027-02-02", .verdict = .late, .said = "V8 16.0.141.32 (Chrome 160's) lacks 2 patches of its branch: the first came 29 days ago, the newest is 16.0.141.34. The branch gets repairs until Chrome 164 is out on March 2, 2027. Build 16.0.141.34." },
        .{ .missing = none, .today = "2027-02-02", .verdict = .ending, .said = "V8 16.0.141.32 (Chrome 160's) is the newest of its branch. The branch gets repairs until Chrome 164 is out on March 2, 2027. Time to build V8 16.4." },
        .{ .missing = none, .today = "2027-03-02", .verdict = .late, .said = "V8 16.0.141.32 (Chrome 160's) is the newest of its branch. The branch has had no repairs since Chrome 164 came out on March 2, 2027. Build V8 16.4." },
    }) |case| {
        const today = try day(case.today);
        try testing.expectEqual(case.verdict, engine_age.judge(case.missing, ends, today));
        try testing.expectEqualStrings(case.said, try engine_age.say(a, ours, case.missing, ends, today));
    }
}

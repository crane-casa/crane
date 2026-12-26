//! tools/release/suffix_age.zig: how old the list of public suffixes is that a
//! release compiles in, and when the nightly brings that before main (GitHub
//! #1627).

const std = @import("std");
const testing = std.testing;
const suffix_age = @import("release_suffix_age");
const fixtures = @import("release_fixtures");

/// src/url/public_suffix_data.zig, as tools/url/generate_psl.zig writes it.
const list_file =
    \\//! Mozilla's Public Suffix List
    \\
    \\const std = @import("std");
    \\
    \\/// When the list was made, as it says at its top.
    \\pub const PSL_VERSION = "2026-12-23_14-22-00_UTC";
    \\
;
/// December 26, 2026, 7:00:37 AM UTC: the nightly of that day.
const nightly: i64 = 1798268437;
const day: i64 = std.time.s_per_day;

test "the list's age in days, and the word that it is time for a new one after sixty" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { now: i64, days: i64, late: bool, text: []const u8 };
    for ([_]Case{
        .{ .now = nightly, .days = 3, .late = false, .text = "The list of public suffixes is of December 23, 2026: 3 days old." },
        .{ .now = nightly - 2 * day, .days = 1, .late = false, .text = "The list of public suffixes is of December 23, 2026: 1 day old." },
        .{ .now = nightly - 3 * day, .days = 0, .late = false, .text = "The list of public suffixes is of December 23, 2026: 0 days old." },
        // A clock that is behind.
        .{ .now = nightly - 5 * day, .days = 0, .late = false, .text = "The list of public suffixes is of December 23, 2026: 0 days old." },
        .{ .now = nightly + 57 * day, .days = 60, .late = false, .text = "The list of public suffixes is of December 23, 2026: 60 days old." },
        .{ .now = nightly + 58 * day, .days = 61, .late = true, .text = "The list of public suffixes is of December 23, 2026: 61 days old. Make it anew (docs/releasing.md, \"The list of public suffixes\")." },
    }) |case| {
        const age = try suffix_age.of(a, list_file, case.now);
        try testing.expectEqual(case.days, age.days);
        try testing.expectEqual(case.late, age.late());
        try testing.expectEqualStrings(case.text, age.text);
    }
}

test "a leap day and a year's end are days as any other" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // March 1, 2028, midnight UTC: two days after February 28 in a leap year.
    const file = try std.mem.replaceOwned(u8, a, list_file, "2026-12-23", "2028-02-28");
    try testing.expectEqual(@as(i64, 2), (try suffix_age.of(a, file, 1835481600)).days);
    // January 1, 2027, midnight UTC.
    try testing.expectEqual(@as(i64, 9), (try suffix_age.of(a, list_file, 1798761600)).days);
}

test "a file that does not say when its list was made is no answer, never a young list" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{ .{ "PSL_VERSION", "PSL_NAME" }, .{ "2026-12-23", "yesterday " }, .{ "2026-12-23", "2026-13-23" }, .{ "2026-12-23", "2027-02-29" }, .{ "2026-12-23_14-22-00_UTC\";", "2026" } }) |change| {
        try testing.expectError(error.NoVersion, suffix_age.of(a, try std.mem.replaceOwned(u8, a, list_file, change[0], change[1]), nightly));
    }
}

test "the list that is compiled in says when it was made" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixtures.suffix_list, a, .limited(4 << 20));
    _ = try suffix_age.of(a, file, nightly);
}

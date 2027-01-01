//! `field-sizing: content`: a field, a text area, a drop-down box and a list box are as large as what they show (CSS Forms 1 7.1; GitHub #1769). Pages write it so that a text area grows with what is
//! typed into it; here it kept the size of its rows and columns.
//!
//! The rows are in sel667_fitted_fields.js, which a browser runs as it stands.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn answers(source: []const u8, expected: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_fitted_fields.js"));
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

/// As in Chrome 160 where no scrollbar takes room, but that a list box has 15px for one in its width here, as without `field-sizing`. In Firefox 162 and Safari 27.3 an empty control is 0 or 2 px wide and not 1, a large hint is as high as another line, a number has 18 or 12 px more than its digits and not 11, and the paddings and rows of
/// drop-down boxes and lists are others.
fn rows() !void {
    try answers("fields()",
        \\a field: 17.8 20
        \\with a hint too: 8.9 20
        \\its hint: 104.1 20
        \\a large hint: 73.4 34
        \\nothing: 1 20
        \\longer than there is room: 625.2 20
        \\held: 100 20
        \\at least: 100 20
        \\a block: 17.8 20
        \\spaces: 35.6 20
        \\with a size: 17.8 20
        \\a number: 19.9 20
        \\no number: 12 20
        \\the hint of one: 36.8 20
        \\a password: 11.2 20
        \\capitals: 21.3 20
        \\an area: 26.7 20
        \\an empty one: 1 20
        \\rows and columns: 26.7 20
        \\two lines: 26.7 40
        \\a line that is begun: 26.7 40
        \\a long line: 398 40
        \\of a width: 100 160
        \\held: 100 160
        \\of a height: 398 30
        \\held down: 100 50
        \\in one line: 625.2 20
        \\wrap: 625.2 20
        \\its hint: 398 40
        \\at least so high: 26.7 64
        \\a float: 398 40
        \\a large hint of one: 120 320
        \\a small one: 12.9 20
        \\held in itself: 0 0
        \\and a field: 0 0
        \\to a size: 30 10
        \\along its lines: 0 60
        \\as narrow as can be: 43.6 360
        \\positioned: 625.2 20
        \\an item: 198 80
        \\an item with a least height: 298 64
        \\an item of a column: 198 80
        \\one at the start of it: 198 80
        \\in a grid: 198 80
        \\a drop-down box: 28.9 19
        \\another choice: 146.3 19
        \\a popup of many: 92.9 19
        \\one of them taken: 146.3 19
        \\two of them: 92.9 19
        \\one held in itself: 0 0
        \\and a drop-down box: 0 0
        \\a list box: 63.5 121.2
        \\a high one: 27.9 40.4
        \\an empty one: 15 0
    );
}

test "a control with field-sizing: content is as large as what it shows" {
    try helpers.onFreshThread(rows);
}

fn steps() !void {
    try answers("fieldsThen()", "1 20, 25.8 20, 8.9 60, 16 80, 33.8 20, 33.8 20, 67.6 20, 1 20, 34.7 20, 22.4 20, 17.8 20, 52.5, 0, 17.8");
}

test "a control with field-sizing: content grows and shrinks with what it shows" {
    try helpers.onFreshThread(steps);
}

/// A Debug build lays the page out again behind each layout, whole, and ends where the two are not the same.
fn anyOnes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_fitted_fields.js"));
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..12) |round| {
        const seed = random.random().int(u32);
        errdefer std.debug.print("page {d} of the run of 0x{x}, seed {d}\n", .{ round, testing.random_seed, seed });
        var buffer: [64]u8 = undefined;
        const said = try page.evaluate(try std.fmt.bufPrint(&buffer, "anyFields({d}, 60)", .{seed}));
        defer testing.allocator.free(said);
        try testing.expectEqualStrings("done", said);
    }
}

test "what changes in or around a control with field-sizing: content is laid out as a page that begins so" {
    try helpers.onFreshThread(anyOnes);
}

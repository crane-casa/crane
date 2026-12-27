//! An image has the width, the height and the shape that the source of its picture says which names its image, where that has a width or
//! a height (HTML 4.8.4.3.9 "update the source set", steps 4.1 and 5.12, and 15.4.3; GitHub #1680).
//!
//! picture_dimensions.js asks: a table, which is held against what Chrome 160, Firefox 162 and Safari 27.3 all say of it
//! (picture_dimensions_three_browsers.txt), and pictures that are changed at random, held against the text of the specification.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;
const library = @embedFile("picture_dimensions.js");
const of_three_browsers = @embedFile("picture_dimensions_three_browsers.txt");

/// Where Crane says something else than the three. Where a number of the source is a percentage, or none, they keep what the image's own
/// attribute maps to; in the specification the source's two attributes stand in the place of the image's, and one that maps to nothing is
/// as if it were not there. So an image never has a width of one picture and a shape of another.
const otherwise = [_][2][]const u8{
    .{ "percentages", "50% 100% auto" },
    .{ "one percentage", "50% 31px auto" },
    .{ "one that is no number", "auto 31px auto" },
};

fn table() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    const said = try page.evaluate("table()");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, std.mem.trimEnd(u8, of_three_browsers, "\n"), '\n');
    while (wanted.next()) |line| {
        const got = lines.next() orelse return error.TestUnexpectedResult;
        const name = std.mem.cutScalar(u8, line, '|').?;
        const want = for (otherwise) |one| {
            if (std.mem.eql(u8, std.mem.trim(u8, name[0], " "), one[0])) break one[1];
        } else std.mem.trim(u8, name[1], " ");
        if (std.mem.startsWith(u8, got, name[0]) and std.mem.eql(u8, std.mem.trim(u8, got[name[0].len + 1 ..], " "), want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ got, want });
    }
    try std.testing.expect(lines.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "an image is as wide and as high as the source says that names it" {
    try helpers.onFreshThread(table);
}

fn wander() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    for (0..24) |round| {
        const seed = std.testing.random_seed +% @as(u32, @intCast(round)) *% 7919;
        const script = try std.fmt.allocPrint(a, "wander({d}, 60)", .{seed});
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        errdefer std.debug.print("seed {d}: {s}\n", .{ seed, said });
        try std.testing.expectEqualStrings("as it is written", said);
    }
}

test "an image's style follows its sources, whatever happens to them" {
    try helpers.onFreshThread(wander);
}

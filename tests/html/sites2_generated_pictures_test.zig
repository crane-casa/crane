//! A picture in a pseudo-element's `content`, or as the marker of a list item, has room in its line, as large as it is itself (CSS Content 3 2,
//! CSS Lists 3 3.2; GitHub #1708). generated_pictures.js asks what is where; Chrome 160, Firefox 162 and Safari 27.3 say the same of all 78 rows
//! (generated_pictures_three_browsers.txt).
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn table() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("generated_pictures.js"));
    try page.run("globalThis.said = ''; table().then((lines) => { said = lines; }, (error) => { said = `${error}`; });");
    try page.settle();
    const said = try page.evaluate("said");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, std.mem.trimEnd(u8, @embedFile("generated_pictures_three_browsers.txt"), "\n"), '\n');
    while (wanted.next()) |want| {
        const got = lines.next() orelse "";
        if (std.mem.eql(u8, got, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ got, want });
    }
    try std.testing.expect(lines.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "a picture that a style sheet puts into a page has its room" {
    try helpers.onFreshThread(table);
}

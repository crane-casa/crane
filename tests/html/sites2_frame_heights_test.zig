//! A box that is as high as its page, in a page without a doctype whose frame says its margins (GitHub #1709, #1746): the margins of the body are taken off the height of the
//! window, those that the frame says too. frame_heights.js asks; Chrome 160, Firefox 162 and Safari 27.3 say the same of all 14 rows (frame_heights_three_browsers.txt).
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn table() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("frame_heights.js"));
    try page.run("globalThis.said = ''; table().then((lines) => { said = lines; }, (error) => { said = `${error}`; });");
    try page.settle();
    const said = try page.evaluate("said");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var rows = std.mem.splitScalar(u8, std.mem.trimEnd(u8, @embedFile("frame_heights_three_browsers.txt"), "\n"), '\n');
    while (rows.next()) |want| {
        const got = lines.next() orelse "";
        if (std.mem.eql(u8, got, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ got, want });
    }
    try std.testing.expect(lines.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "a box as high as its page leaves room for the margins that the frame says" {
    try helpers.onFreshThread(table);
}

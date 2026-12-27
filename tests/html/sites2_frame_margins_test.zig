//! How far the text of a page in a frame keeps from its edges (HTML 15.3.2; GitHub #1709): `marginheight` and `marginwidth` of an iframe or a frame, behind what the
//! body says itself. frame_margins.js asks; Chrome 160, Firefox 162 and Safari 27.3 say the same of 42 rows (frame_margins_three_browsers.txt). In 14 more they differ
//! (frame_margins_by_the_text.txt).
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn expectRows(comptime asked: []const u8, comptime wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("frame_margins.js"));
    try page.run("globalThis.said = ''; " ++ asked ++ "().then((lines) => { said = lines; }, (error) => { said = `${error}`; });");
    try page.settle();
    const said = try page.evaluate("said");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var rows = std.mem.splitScalar(u8, std.mem.trimEnd(u8, @embedFile(wanted), "\n"), '\n');
    while (rows.next()) |want| {
        const got = lines.next() orelse "";
        if (std.mem.eql(u8, got, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ got, want });
    }
    try std.testing.expect(lines.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

fn agreed() !void {
    try expectRows("table", "frame_margins_three_browsers.txt");
}

fn textsOwn() !void {
    try expectRows("textsOwn", "frame_margins_by_the_text.txt");
}

test "the margins of a page in a frame are those that the frame says, where the page says none" {
    try helpers.onFreshThread(agreed);
}

test "and the body's own attributes stand before them" {
    try helpers.onFreshThread(textsOwn);
}

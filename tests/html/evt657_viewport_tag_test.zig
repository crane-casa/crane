//! What a phone's browser makes of a `<meta name="viewport">`: how it is read, how large the page is laid out for it, and how much
//! smaller it is shown (GitHub #1280). The pages themselves are tests/devtools/evt657_phone_viewport_test.zig's.
//!
//! Each row is what Chrome for Testing 160.0.8195.19 gives with `mobile: true` (wpt-results/lanes/evt657/clients/
//! phone-viewport-chrome.txt, phone-events-chrome.txt), but for the last few, which say so.
const std = @import("std");
const testing = std.testing;
const window = @import("html").window;

/// `tag`: null for a page with none. `want`: the layout viewport, then the scale that the page is shown at first.
fn expect(width: f64, height: f64, tag: ?[]const u8, want: []const u8) !void {
    if (comptime !@hasDecl(window, "viewport_tag")) return error.TestExpectedAViewportTag;
    const read: window.viewport_tag.Tag = if (tag) |content| .parse(content) else .{};
    const got = read.layout(.{ .width = width, .height = height }, 0);
    var buffer: [96]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{d} {d} at {d:.3}", .{ @floor(got.width), @floor(got.height), got.scale });
    errdefer std.debug.print("{d}x{d}, {s}\n", .{ width, height, tag orelse "no tag" });
    try testing.expectEqualStrings(want, text);
}

test "evt657 viewport tag: the size that a page is laid out at and its scale, for each of what a tag can say" {
    for ([_]struct { ?[]const u8, []const u8 }{
        .{ null, "980 1960 at 0.408" },
        .{ "", "980 1960 at 0.408" },
        .{ "width=device-width", "400 800 at 1.000" },
        .{ "width=device-width, initial-scale=1", "400 800 at 1.000" },
        .{ "width=600", "600 1200 at 0.667" },
        .{ "width=600, initial-scale=1", "600 1200 at 1.000" },
        .{ "width=200", "200 400 at 2.000" },
        .{ "width=1200", "1200 2400 at 0.333" },
        .{ "initial-scale=1", "400 800 at 1.000" },
        .{ "initial-scale=2", "200 400 at 2.000" },
        .{ "initial-scale=0.5", "800 1600 at 0.500" },
        .{ "width=device-width, initial-scale=2", "400 800 at 2.000" },
        .{ "width=device-width, minimum-scale=0.5", "400 800 at 1.000" },
        .{ "width=device-height", "800 1600 at 0.500" },
        .{ "height=500", "980 500 at 0.408" },
        .{ "height=device-height", "980 800 at 0.408" },
        .{ "width=600, height=500", "600 500 at 0.667" },
        .{ "height=500, initial-scale=1", "400 800 at 1.000" },
        .{ "width=0", "80 160 at 5.000" },
        .{ "width=-5", "980 1960 at 0.408" },
        .{ "width=20000", "10000 20000 at 0.250" },
        .{ "width=abc", "980 1960 at 0.408" },
        .{ "width=300px", "300 600 at 1.333" },
        .{ "width=600; initial-scale=1", "600 1200 at 1.000" },
        .{ "width = 600 ,initial-scale = 1", "600 1200 at 1.000" },
        .{ "WIDTH=600", "600 1200 at 0.667" },
        .{ "width:600", "980 1960 at 0.408" },
        .{ "width=600,width=700", "700 1400 at 0.571" },
        .{ "user-scalable=no", "980 1960 at 0.408" },
        .{ "initial-scale=1, maximum-scale=1, user-scalable=no", "400 800 at 1.000" },
        .{ "width=yes", "980 1960 at 0.408" },
        .{ "minimum-scale=1", "980 1960 at 1.000" },
        .{ "maximum-scale=1", "980 1960 at 0.408" },
        .{ "initial-scale=0", "1600 3200 at 0.250" },
        .{ "initial-scale=20", "80 160 at 5.000" },
        .{ "width=device-width, interactive-widget=resizes-content", "400 800 at 1.000" },
        .{ "width=980", "980 1960 at 0.408" },
        // Not asked of Chrome. A semicolon ends a pair as a comma does, as the specification lets it; Chrome reads the second pair only
        // after a space too.
        .{ "width=600;initial-scale=1", "600 1200 at 1.000" },
        .{ "\twidth\n=\r device-width ,,; =", "400 800 at 1.000" },
        .{ "width", "980 1960 at 0.408" },
        .{ "width=", "980 1960 at 0.408" },
        .{ "width=,initial-scale=1", "400 800 at 1.000" },
        .{ "initial-scale=yes", "400 800 at 1.000" },
        .{ "initial-scale=-1, width=600", "600 1200 at 0.667" },
        .{ "width=1e2", "100 200 at 4.000" },
        .{ "width=+500", "500 1000 at 0.800" },
        .{ "width=.5e3px", "500 1000 at 0.800" },
        .{ "width=inf", "980 1960 at 0.408" },
        .{ "width=1e99", "10000 20000 at 0.250" },
        .{ "minimum-scale=9, initial-scale=9", "80 160 at 5.000" },
        .{ "minimum-scale=9, maximum-scale=1, initial-scale=1", "44 88 at 9.000" },
        .{ "maximum-scale=0.1", "1600 3200 at 0.250" },
        .{ "height=500, user-scalable=no", "980 500 at 1.600" },
    }) |row| try expect(400, 800, row[0], row[1]);
}

test "evt657 viewport tag: the devices of a phone, a tablet, one on its side and one that is wider than 980 pixels" {
    for ([_]struct { f64, f64, []const u8, []const u8, []const u8 }{
        .{ 412, 915, "980 2176 at 0.420", "600 1332 at 0.687", "588 1307 at 0.700" },
        .{ 393, 851, "980 2122 at 0.401", "600 1299 at 0.655", "561 1215 at 0.700" },
        .{ 360, 640, "980 1742 at 0.367", "600 1066 at 0.600", "514 914 at 0.700" },
        .{ 768, 1024, "980 1306 at 0.784", "600 800 at 1.280", "1097 1462 at 0.700" },
        .{ 915, 412, "980 441 at 0.934", "600 270 at 1.525", "1307 588 at 0.700" },
        .{ 1100, 700, "1100 700 at 1.000", "600 381 at 1.833", "1571 1000 at 0.700" },
    }) |row| {
        try expect(row[0], row[1], null, row[2]);
        try expect(row[0], row[1], "width=600", row[3]);
        try expect(row[0], row[1], "initial-scale=0.7", row[4]);
    }
}

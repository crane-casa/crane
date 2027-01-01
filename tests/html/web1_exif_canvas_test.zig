//! A picture whose Exif data says its resolution is as large in a canvas as it is in the page: the rectangles of drawImage() are given in that size, and not
//! in pixels. (upstream: density-size-correction/density-corrected-image-in-canvas.html, whose three files hold one picture of 100 by 50 pixels)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const testing = std.testing;

const folder = "tests/wpt/density-size-correction/resources/";
/// Its name on the page, and its file.
const pictures = [_][2][]const u8{
    .{ "plain", folder ++ "exif-resolution-none.jpg" },
    .{ "half", folder ++ "exif-resolution-valid-hires.jpg" },
    .{ "twice", folder ++ "exif-resolution-valid-lores.jpg" },
};

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(expected, said);
}

fn rectangles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    for (pictures) |picture| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, picture[1], testing.allocator, .limited(1 << 16));
        defer testing.allocator.free(bytes);
        const script = try std.fmt.allocPrint(testing.allocator, "globalThis.{s} = new Image(); {s}.src = 'data:image/jpeg;base64,{b64}';", .{ picture[0], picture[0], bytes });
        defer testing.allocator.free(script);
        try page.run(script);
    }
    try page.settle();
    try page.run(
        \\globalThis.drawn = (image, ...where) => { const canvas = document.createElement('canvas'); canvas.width = 220; canvas.height = 120; const c = canvas.getContext('2d'); c.drawImage(image, ...where); return c; };
        \\globalThis.pixels = (...of) => [...drawn(...of).getImageData(0, 0, 3, 3).data];
        \\const near = (a, b) => a.every((v, i) => Math.abs(v - b[i]) <= 32);
        \\globalThis.same = (image, ...where) => near(pixels(image, ...where, 0, 0, 3, 3), pixels(plain, 40, 5, 20, 5, 0, 0, 3, 3));
        \\// How far to the right and down something is drawn.
        \\globalThis.reach = (...of) => { const d = drawn(...of).getImageData(0, 0, 220, 120).data; let x = 0, y = 0; for (let i = 3; i < d.length; i += 4) if (d[i]) { x = Math.max(x, (i >> 2) % 220 + 1); y = Math.max(y, Math.floor((i >> 2) / 220) + 1); } return x + ' by ' + y; };
    );
    try expect(page, "100 50 200", "[plain, half, twice].map((i) => i.naturalWidth).join(' ')");
    // The same part of the picture of each.
    try expect(page, "true true", "same(half, 20, 2.5, 10, 2.5) + ' ' + same(twice, 80, 10, 40, 10)");
    // With no source rectangle it is as large as on the page, and one that goes over its edge is cut off there.
    try expect(page, "100 by 50, 50 by 25, 200 by 100", "[plain, half, twice].map((i) => reach(i, 0, 0)).join(', ')");
    try expect(page, "10 by 10", "reach(half, 40, 15, 20, 20, 0, 0, 20, 20)");
}

test "the rectangles of drawImage() are in the size that a picture's Exif resolution gives it" {
    try helpers.onFreshThread(rectangles);
}

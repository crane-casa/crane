//! The numbers of a stranger's drawing (GitHub #1535). NanoSVG makes ints of them, and one that no int holds has no meaning in C: in the build that ships
//! it ended the browser, from an `<img>` of one line. A number that does not fit is held to what does, as browsers have it, or the picture is broken.

const std = @import("std");
const platform = @import("platform");
const testing = std.testing;

const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 };
const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\">";

fn decoded(allocator: std.mem.Allocator, text: []const u8) platform.ImageError!platform.DecodedImage {
    return platform.decodeImage(allocator, .from("image/svg+xml"), .from(text), limits);
}

const Pixel = struct { x: usize, y: usize, is: [4]u8 };

fn expectDrawn(content: []const u8, pixels: []const Pixel) !void {
    const text = try std.mem.concat(testing.allocator, u8, &.{ head, content, "</svg>" });
    defer testing.allocator.free(text);
    const image = try decoded(testing.allocator, text);
    defer image.free(testing.allocator);
    errdefer std.debug.print("{s}: {t}\n", .{ content, image.status });
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expectEqual([2]u32{ 10, 10 }, [2]u32{ image.width, image.height });
    for (pixels) |pixel| {
        errdefer std.debug.print("at {d}, {d}\n", .{ pixel.x, pixel.y });
        try testing.expectEqual(pixel.is, image.pixels.slice()[(pixel.y * 10 + pixel.x) * 4 ..][0..4].*);
    }
}

/// The size is known, and nothing is drawn.
fn expectBroken(content: []const u8) !void {
    const text = try std.mem.concat(testing.allocator, u8, &.{ head, content, "</svg>" });
    defer testing.allocator.free(text);
    const image = try decoded(testing.allocator, text);
    defer image.free(testing.allocator);
    errdefer std.debug.print("{s}: {t}\n", .{ content, image.status });
    try testing.expectEqual(platform.ImageDecodeStatus.corrupt, image.status);
    try testing.expect(image.empty);
    try testing.expect(std.mem.allEqual(u8, image.pixels.slice(), 0));
}

const red: [4]u8 = .{ 255, 0, 0, 255 };
const nothing: [4]u8 = @splat(0);

test "a color of more percent than there are is the most that a color can be" {
    for ([_][]const u8{ "100", "101", "9999999999", "99999999999999999999999999999999999999999999999999" }) |percent| {
        var content: [200]u8 = undefined;
        try expectDrawn(try std.fmt.bufPrint(&content, "<rect fill=\"rgb({s}%,0%,0%)\" width=\"5\" height=\"10\"/>", .{percent}), &.{ .{ .x = 2, .y = 2, .is = red }, .{ .x = 7, .y = 2, .is = nothing } });
    }
}

test "an opacity of 0 is 0 however large its exponent is" {
    // (0 times what no double holds.)
    const page = "<linearGradient id=\"a\"><stop offset=\"0\" stop-color=\"red\" stop-opacity=\"0e999\"/><stop offset=\"1\" stop-color=\"red\" stop-opacity=\"0e999\"/></linearGradient>";
    for ([_][]const u8{
        "<rect fill=\"red\" fill-opacity=\"0e999\" width=\"10\" height=\"10\"/>",
        "<rect fill=\"none\" stroke=\"red\" stroke-width=\"9\" stroke-opacity=\"0e999\" width=\"10\" height=\"10\"/>",
        page ++ "<rect fill=\"url(#a)\" width=\"10\" height=\"10\"/>",
    }) |content| try expectDrawn(content, &.{.{ .x = 1, .y = 1, .is = nothing }});
    try expectDrawn("<rect fill=\"red\" fill-opacity=\"1e999\" width=\"10\" height=\"10\"/>", &.{.{ .x = 1, .y = 1, .is = red }});
}

test "an arc whose radii are too large for a number is a straight line, as in Chrome" {
    // Below the line from corner to corner, and nothing above it.
    const pixels = [_]Pixel{ .{ .x = 2, .y = 7, .is = red }, .{ .x = 7, .y = 2, .is = nothing } };
    for ([_][]const u8{ "1e30", "9999999999", "1e400", "99999999999999999999999" }) |radius| {
        var content: [200]u8 = undefined;
        try expectDrawn(try std.fmt.bufPrint(&content, "<path fill=\"red\" d=\"M0 0A{s} {s} 0 0 1 10 10H0z\"/>", .{ radius, radius }), &pixels);
    }
}

test "a drawing whose lines end where no number is, or are too wide for one, is broken" {
    try expectBroken("<path fill=\"red\" d=\"M0 0A5 5 0 0 1 1e30 1e30H0z\"/>");
    try expectBroken("<path stroke=\"red\" stroke-width=\"1e30\" stroke-linejoin=\"round\" stroke-linecap=\"round\" d=\"M0 0L5 5L0 10\"/>");
}

test "a line in dashes too small to be seen, or too many, is a whole line, and is drawn in the time of one" {
    const pixels = [_]Pixel{ .{ .x = 0, .y = 5, .is = red }, .{ .x = 9, .y = 5, .is = red }, .{ .x = 5, .y = 0, .is = nothing } };
    // (From 2048 on a ten-thousandth is less than the next number: its steps went nowhere.)
    try expectDrawn("<path fill=\"none\" stroke=\"red\" stroke-width=\"4\" stroke-dasharray=\"0.0001\" d=\"M0 5.5H200000\"/>", &pixels);
    // One of some size among the small ones, and a longer way than it can go in a million.
    try expectDrawn("<path fill=\"none\" stroke=\"red\" stroke-width=\"4\" stroke-dasharray=\"0.13 0.00001\" d=\"M0 5.5H200000M200000 5.5H0M0 5.5H200000\"/>", &pixels);
    // Dashes as they are meant.
    try expectDrawn("<path fill=\"none\" stroke=\"red\" stroke-width=\"4\" stroke-dasharray=\"5\" d=\"M0 5.5H10\"/>", &.{ .{ .x = 2, .y = 5, .is = red }, .{ .x = 7, .y = 5, .is = nothing } });
}

/// Every element and every attribute with a number that NanoSVG reads.
const all =
    \\<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="20" height="18" viewBox="1 2 40 36">
    \\<style>.a{fill-opacity:0.9;stroke-width:2.5}</style>
    \\<defs>
    \\<linearGradient id="l" x1="1" y1="2" x2="30" y2="25" gradientTransform="rotate(12 3 4)"><stop offset="0.1" stop-color="rgb(10%,20%,30%)" stop-opacity="0.8"/><stop offset="70%" stop-color="#123456"/></linearGradient>
    \\<radialGradient id="r" cx="11" cy="12" r="13" fx="9" fy="8" gradientUnits="userSpaceOnUse"><stop offset="0"/><stop offset="1" stop-color="rgb(1,2,3)"/></radialGradient>
    \\</defs>
    \\<g transform="matrix(1 0.1 0.2 1 3 4) translate(1 2)" opacity="0.7">
    \\<rect class="a" x="1" y="2" width="12" height="9" rx="3" ry="2" fill="url(#l)" stroke="url(#r)"/>
    \\<circle cx="9" cy="8" r="6" fill="url(#r)" transform="scale(1.5 0.5)"/>
    \\<ellipse cx="12" cy="13" rx="4" ry="5" fill="rgb(50%,60%,70%)" transform="skewX(10) skewY(20)"/>
    \\<line x1="1" y1="2" x2="13" y2="14" stroke="red" stroke-width="3" stroke-dasharray="3 2" stroke-dashoffset="1" stroke-linecap="round"/>
    \\<polyline points="1,2 5,9 13,4" stroke="blue" stroke-linejoin="round" fill="none"/>
    \\<polygon points="3,4 8,9 11,2" stroke="green" stroke-linejoin="miter" stroke-miterlimit="7" fill-opacity="0.4" stroke-opacity="0.6"/>
    \\<path d="M1 2L5 6H9V11C1 2 3 4 5 6S7 8 9 10Q4 5 6 7T8 9A5 4 30 1 0 12 13m1 2l3 1h2v-3c1 2 3 1 2 2s1 1 2 2q1 0 1 2t1 1a3 2 9 0 1 4 4z" stroke="red" stroke-width="1.5pt" stroke-linejoin="bevel"/>
    \\</g>
    \\</svg>
;

/// How many letters at the beginning of `text` are a number.
fn numberLength(text: []const u8) usize {
    var at: usize = @intFromBool(text[0] == '-');
    while (at < text.len and (std.ascii.isDigit(text[at]) or text[at] == '.')) at += 1;
    return if (at > 0 and std.ascii.isDigit(text[at - 1])) at else 0;
}

test "every number of a drawing may be any: it is drawn, or broken, and always in the size that its header says" {
    const whole = try decoded(testing.allocator, all);
    defer whole.free(testing.allocator);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, whole.status);
    const others = [_][]const u8{
        "0",          "-0",         "1e-30",      "1e-7",        "0.0001",               "1e7",       "1e10",  "1e19", "1e30",  "-1e30", "3.5e38", "1e39", "1e400",
        "0e999",      "-1e400",     "2147483647", "-2147483648", "99999999999999999999", "9999999%",  "-100%", "65536", "32768", "-",     ".",      "1e",   "",
        "1000000000", "-999999999",
    };
    var drawn: usize = 0;
    var broken: usize = 0;
    var at: usize = 0;
    var changed: std.ArrayList(u8) = .empty;
    defer changed.deinit(testing.allocator);
    while (at < all.len) {
        const len = numberLength(all[at..]);
        defer at += @max(len, 1);
        if (len == 0) continue;
        for (others) |other| {
            changed.clearRetainingCapacity();
            try changed.appendSlice(testing.allocator, all[0..at]);
            try changed.appendSlice(testing.allocator, other);
            try changed.appendSlice(testing.allocator, all[at + len ..]);
            errdefer std.debug.print("\"{s}\" at {d}, before {s}\n", .{ other, at, all[at + len ..][0..@min(20, all.len - at - len)] });
            const small: platform.ImageLimits = .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 };
            const header = platform.decodeImageMetadata(.from("image/svg+xml"), .from(changed.items), small);
            const image = platform.decodeImage(testing.allocator, .from("image/svg+xml"), .from(changed.items), small) catch |err| {
                try testing.expectError(err, header);
                broken += 1;
                continue;
            };
            defer image.free(testing.allocator);
            const size = try header;
            try testing.expectEqual([2]u32{ size.width, size.height }, [2]u32{ image.width, image.height });
            if (image.status == .complete) drawn += 1 else broken += 1;
        }
    }
    // Numbers that are read and drawn, and numbers that break a drawing.
    try testing.expect(drawn > 1000 and broken > 100);
}

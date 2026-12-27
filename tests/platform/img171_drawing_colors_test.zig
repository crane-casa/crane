//! The colors of an SVG picture (GitHub #1575): NanoSVG knows six digits, `rgb()` and small names, and takes everything else for gray.
//! Chrome 159, Firefox 161 and Safari 27.3 were asked for each of these drawings, and the answers are theirs; where one of them has another, its line says so.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");
const testing = std.testing;

const svg: checks.Format = .{ .mime = "image/svg+xml", .dir = "", .extension = "svg" };
const Color = [4]u8;

/// The color of a place in a picture of 20 by 20, but for 2 in each sample: a gradient's are not made alike everywhere, and an opacity is cut off, not rounded.
/// The browsers have the samples with the alpha worked in, so below a small one each is known to a step of that alone.
fn expectColor(is: Color, comptime format: []const u8, arguments: anytype) !void {
    const text = try std.fmt.allocPrint(testing.allocator, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\">" ++ format ++ "</svg>", arguments);
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{text});
    try testing.expectEqual(platform.ImageDecodeStatus.complete, (try checks.expectSound(svg, text, checks.limits)).?);
    const image = try svg.decode(testing.allocator, text, checks.limits);
    defer image.free(testing.allocator);
    const pixel = image.pixels.slice()[(12 * 20 + 10) * 4 ..][0..4].*;
    if (is[3] == 0 and pixel[3] == 0) return;
    const near = 2 + 255 / @as(u16, @max(is[3], 1)) - 1;
    for (is, pixel) |want, has| if (@max(want, has) - @min(want, has) > near) return testing.expectEqual(is, pixel);
}

const square = "<rect width=\"20\" height=\"20\"";
const gradient = "<linearGradient id=\"g\"><stop stop-color=\"lime\"/></linearGradient>";

test "a color is what CSS says, for a fill, in a style and in a gradient, and what is none is as if it was not there" {
    // As an attribute of a square in a group that is blue, in a style behind a yellow one, and of a stop.
    const Case = struct { []const u8, Color, Color, Color };
    for ([_]Case{
        .{ "lime", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "LIME", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "LightGoldenrodYellow", .{ 250, 250, 210, 255 }, .{ 250, 250, 210, 255 }, .{ 250, 250, 210, 255 } },
        .{ "transparent", .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 } },
        .{ "nonsense", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "currentColor", .{ 0, 255, 255, 255 }, .{ 0, 255, 255, 255 }, .{ 0, 255, 255, 255 } },
        .{ "CURRENTCOLOR", .{ 0, 255, 255, 255 }, .{ 0, 255, 255, 255 }, .{ 0, 255, 255, 255 } },
        .{ "inherit", .{ 0, 0, 255, 255 }, .{ 0, 0, 255, 255 }, .{ 0, 0, 0, 255 } },
        .{ "unset", .{ 0, 0, 255, 255 }, .{ 0, 0, 255, 255 }, .{ 0, 0, 0, 255 } },
        .{ "initial", .{ 0, 0, 0, 255 }, .{ 0, 0, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "none", .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 255 } },
        .{ "NONE", .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 0 }, .{ 0, 0, 0, 255 } },
        .{ "rebeccapurple", .{ 102, 51, 153, 255 }, .{ 102, 51, 153, 255 }, .{ 102, 51, 153, 255 } },
        .{ "grey", .{ 128, 128, 128, 255 }, .{ 128, 128, 128, 255 }, .{ 128, 128, 128, 255 } },
        .{ "#0f0", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "#0F08", .{ 0, 255, 0, 136 }, .{ 0, 255, 0, 136 }, .{ 0, 255, 0, 136 } },
        .{ "#00ff00", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "#00FF0080", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "#00ff0", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "#0g0", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "#", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "#00ff00ff0", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "rgb(0,255,0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb( 0 , 255 , 0 )", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0 255 0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0 255 0 / 50%)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 253, 0, 128 } },
        .{ "rgb(0 255 0 / .5)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "rgba(0,255,0,.5)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "rgba(0,255,0,50%)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "rgb(0,255,0,.5)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "rgba(0,255,0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0%,100%,0%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(-5,300,0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0,254.6,0.4)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0,255)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "rgb(0,255,0,1,1)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "rgb(0,255 0)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "rgb(0 255 0 .5)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "RGB(0,255,0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0,1e30,0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(none 255 0)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "rgb(0px,255,0)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "rgb (0,255,0)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "hsl(120,100%,50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(120deg 100% 50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsla(120,100%,50%,.5)", .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 }, .{ 0, 255, 0, 128 } },
        .{ "hsl(480,100%,50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(-240,100%,50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(.33333333turn 100% 50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(120,100%,25%)", .{ 0, 128, 0, 255 }, .{ 0, 128, 0, 255 }, .{ 0, 127, 0, 255 } },
        .{ "hsl(120,0%,50%)", .{ 128, 128, 128, 255 }, .{ 128, 128, 128, 255 }, .{ 127, 127, 127, 255 } },
        .{ "hsl(120 100% 50% / 25%)", .{ 0, 255, 0, 64 }, .{ 0, 255, 0, 64 }, .{ 0, 251, 0, 64 } },
        .{ "hsl(200,60%,70%)", .{ 133, 194, 224, 255 }, .{ 133, 194, 224, 255 }, .{ 132, 193, 224, 255 } },
        .{ "hsl(133.33grad,100%,50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(2.0943951rad,100%,50%)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
        .{ "hsl(120,100,50)", .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 }, .{ 0, 0, 0, 255 } },
        .{ "hsl(120 100 50)", .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 255, 0, 255 } },
    }) |case| {
        try expectColor(case[1], "<g fill=\"#00f\" color=\"#0ff\">" ++ square ++ " fill=\"{s}\"/></g>", .{case[0]});
        try expectColor(case[2], "<style>.a{{fill:#ff0;fill:{s}}}</style><g fill=\"#00f\" color=\"#0ff\">" ++ square ++ " class=\"a\"/></g>", .{case[0]});
        try expectColor(case[3], "<linearGradient id=\"h\"><stop color=\"#0ff\" stop-color=\"{s}\"/></linearGradient>" ++ square ++ " fill=\"url(#h)\"/>", .{case[0]});
    }
}

test "what nothing is drawn on has no color, and what is covered in part has all of its own" {
    // A square whose right and lower edges cover a half of their pixels.
    for ([_][]const u8{ "", " fill-opacity=\".5\"" }) |opacity| {
        const text = try std.fmt.allocPrint(testing.allocator, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\"><path fill=\"#0f8\"{s} d=\"M5 5h9.5v9.5H5z\"/></svg>", .{opacity});
        defer testing.allocator.free(text);
        const image = try svg.decode(testing.allocator, text, checks.limits);
        defer image.free(testing.allocator);
        const pixels = image.pixels.slice();
        var covered: usize = 0;
        for (0..20 * 20) |i| {
            const pixel = pixels[i * 4 ..][0..4].*;
            errdefer std.debug.print("pixel {d}, {d} of {s}\n", .{ i % 20, i / 20, text });
            if (pixel[3] == 0) try testing.expectEqual(Color{ 0, 0, 0, 0 }, pixel) else {
                covered += 1;
                try testing.expectEqual([2]u8{ 0, 255 }, pixel[0..2].*);
                // (The alpha is worked into it, cut off, and taken out again.)
                try testing.expect(pixel[2] <= 0x88 and pixel[2] >= 0x88 - 1 - 255 / @as(u16, pixel[3]));
            }
        }
        try testing.expectEqual(10 * 10, covered);
    }
}

test "a gradient is named with quotes or without" {
    const Case = struct { []const u8, Color };
    for ([_]Case{
        .{ "url(#g)", .{ 0, 255, 0, 255 } },
        .{ "url( #g )", .{ 0, 255, 0, 255 } },
        .{ "url('#g')", .{ 0, 255, 0, 255 } },
        .{ "url(#none)", .{ 0, 0, 0, 0 } },
        .{ "URL(#g)", .{ 0, 255, 0, 255 } },
        .{ "url(#g) red", .{ 0, 255, 0, 255 } },
    }) |case| {
        try expectColor(case[1], gradient ++ "<g fill=\"#00f\">" ++ square ++ " fill=\"{s}\"/></g>", .{case[0]});
        try expectColor(case[1], gradient ++ "<style>.a{{fill:{s}}}</style>" ++ square ++ " class=\"a\"/>", .{case[0]});
    }
}

test "the alpha of a color and the opacity of a paint are handed down apart, and seen together" {
    const Case = struct { []const u8, Color };
    for (comptime [_]Case{
        .{ square ++ " fill=\"rgba(0,255,0,.5)\" fill-opacity=\".5\"/>", .{ 0, 255, 0, 64 } },
        .{ "<g fill=\"rgba(0,255,0,.5)\">" ++ square ++ "/></g>", .{ 0, 255, 0, 128 } },
        .{ "<g fill=\"rgba(0,255,0,.5)\">" ++ square ++ " fill-opacity=\".5\"/></g>", .{ 0, 255, 0, 64 } },
        .{ "<g fill-opacity=\".5\">" ++ square ++ " fill=\"rgba(0,255,0,.5)\"/></g>", .{ 0, 255, 0, 64 } },
        .{ "<g fill=\"rgba(255,0,0,.5)\">" ++ square ++ " fill=\"lime\"/></g>", .{ 0, 255, 0, 255 } },
        .{ "<g fill=\"rgba(255,0,0,.5)\"/>" ++ square ++ " fill=\"lime\"/>", .{ 0, 255, 0, 255 } },
        .{ square ++ " fill=\"lime\" fill-opacity=\"50%\"/>", .{ 0, 255, 0, 128 } },
        .{ square ++ " fill=\"lime\" opacity=\"50%\"/>", .{ 0, 255, 0, 128 } },
        .{ "<path d=\"M0 10h20\" stroke-width=\"20\" stroke=\"rgba(0,255,0,.5)\"/>", .{ 0, 255, 0, 128 } },
        .{ "<path d=\"M0 10h20\" stroke-width=\"20\" stroke=\"hsl(120,100%,50%)\" stroke-opacity=\".5\"/>", .{ 0, 255, 0, 128 } },
    }) |case| try expectColor(case[1], "{s}", .{case[0]});
}

test "what a group says of color and visibility holds for what is in it, and no longer" {
    const Case = struct { []const u8, Color };
    for (comptime [_]Case{
        .{ "<g color=\"lime\"><g>" ++ square ++ " fill=\"currentColor\"/></g></g>", .{ 0, 255, 0, 255 } },
        .{ square ++ " fill=\"currentColor\" color=\"lime\"/>", .{ 0, 255, 0, 255 } },
        .{ "<style>.a{color:lime}</style><g class=\"a\">" ++ square ++ " fill=\"currentColor\"/></g>", .{ 0, 255, 0, 255 } },
        .{ "<g color=\"lime\"><g color=\"nonsense\">" ++ square ++ " fill=\"currentColor\"/></g></g>", .{ 0, 255, 0, 255 } },
        .{ "<g color=\"lime\"><g color=\"currentColor\">" ++ square ++ " fill=\"currentColor\"/></g></g>", .{ 0, 255, 0, 255 } },
        .{ "<g color=\"lime\"/>" ++ square ++ " fill=\"currentColor\"/>", .{ 0, 0, 0, 255 } },
        .{ "<g stroke=\"lime\" stroke-width=\"20\"><path d=\"M0 10h20\" stroke=\"initial\"/></g>", .{ 0, 0, 0, 0 } },
        .{ square ++ " fill=\"lime\" visibility=\"hidden\"/>", .{ 0, 0, 0, 0 } },
        .{ "<g visibility=\"hidden\">" ++ square ++ " fill=\"lime\"/></g>", .{ 0, 0, 0, 0 } },
        .{ "<g visibility=\"hidden\">" ++ square ++ " fill=\"lime\" visibility=\"visible\"/></g>", .{ 0, 255, 0, 255 } },
        // (Safari draws this one.)
        .{ "<g style=\"visibility:collapse\">" ++ square ++ " fill=\"lime\"/></g>", .{ 0, 0, 0, 0 } },
        .{ "<g stroke-width=\"20\" stroke=\"lime\"><path d=\"M0 10h20\" stroke-width=\"inherit\"/></g>", .{ 0, 255, 0, 255 } },
    }) |case| try expectColor(case[1], "{s}", .{case[0]});
}

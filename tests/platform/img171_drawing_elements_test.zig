//! Where the shapes of an SVG picture stand (GitHub #1573) and which of them are drawn (GitHub #1574). Chrome 159, Firefox 161 and Safari 27.3 were asked for each
//! of these drawings, and the answers are theirs; where one of them has another, its line says so.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");
const testing = std.testing;

const svg: checks.Format = .{ .mime = "image/svg+xml", .dir = "", .extension = "svg" };
const head = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"40\">";

/// The place of what is drawn: its left, top, right and bottom.
const Box = [4]usize;
const nothing: Box = @splat(0);

/// `content` in a picture of 40 by 40 has all its lime in `box`, and nothing of another color; and it is the same whatever was in memory before.
fn expectBox(content: []const u8, box: Box) !void {
    return expectBoxNear(content, box, 255, 0);
}

/// The same, where a pixel has `least` for its alpha or more (the edge of a curve covers a part of one, and what covers less than a half is not looked at), and
/// each side of the box may be `away`: how the library joins two lines is not what every test asks.
fn expectBoxNear(content: []const u8, box: Box, least: u8, away: usize) !void {
    const text = try std.mem.concat(testing.allocator, u8, &.{ head, content, "</svg>" });
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{content});
    try testing.expectEqual(platform.ImageDecodeStatus.complete, (try checks.expectSound(svg, text, checks.limits)).?);
    const image = try svg.decode(testing.allocator, text, checks.limits);
    defer image.free(testing.allocator);
    var is: Box = .{ 40, 40, 0, 0 };
    for (0..40) |y| for (0..40) |x| {
        const pixel = image.pixels.slice()[(y * 40 + x) * 4 ..][0..4].*;
        if (pixel[3] < 128) continue;
        try testing.expectEqual([3]u8{ 0, 255, 0 }, pixel[0..3].*);
        try testing.expect(pixel[3] >= least);
        is = .{ @min(is[0], x), @min(is[1], y), @max(is[2], x + 1), @max(is[3], y + 1) };
    };
    if (is[2] == 0) is = nothing;
    for (box, is) |want, side| if (@max(want, side) - @min(want, side) > away) return testing.expectEqual(box, is);
}

const at_home: Box = .{ 0, 0, 10, 10 };

test "a transform moves what it says, and one with an error in it moves nothing" {
    const Case = struct { []const u8, Box };
    for ([_]Case{
        .{ "translate(20)", .{ 20, 0, 30, 10 } },
        .{ "translate(20,10)", .{ 20, 10, 30, 20 } },
        .{ "\n translate \t( 20 , 10 ) ", .{ 20, 10, 30, 20 } },
        .{ "translate(20)translate(0,10)", .{ 20, 10, 30, 20 } },
        .{ "translate(20),translate(0 10)", .{ 20, 10, 30, 20 } },
        .{ "translate(20-5)", .{ 20, 0, 30, 5 } },
        .{ "translate(+2e1)", .{ 20, 0, 30, 10 } },
        .{ "translate(.5e1)", .{ 5, 0, 15, 10 } },
        .{ "translate(2000e-2,1e+1)", .{ 20, 10, 30, 20 } },
        .{ "scale(2)", .{ 0, 0, 20, 20 } },
        .{ "scale(1 2)", .{ 0, 0, 10, 20 } },
        .{ "rotate(180 10 10)", .{ 10, 10, 20, 20 } },
        .{ "rotate(180)translate(-20 -10)", .{ 10, 0, 20, 10 } },
        .{ "matrix(1 0 0 1 20 10)", .{ 20, 10, 30, 20 } },
        .{ "", at_home },
        // Numbers that are missing, and that nobody may read.
        .{ "translate()", at_home },
        .{ "scale()", at_home },
        .{ "rotate()", at_home },
        .{ "rotate(90 10)", at_home },
        .{ "skewX()", at_home },
        .{ "skewY( )", at_home },
        .{ "matrix()", at_home },
        .{ "matrix(1 0 0 1 20)", at_home },
        .{ "matrix(1 0 0 1 20 10 5)", at_home },
        .{ "translate(20", at_home },
        .{ "translate", at_home },
        .{ "scale(1,2,3)", at_home },
        .{ "translate(20,10,5)", at_home },
        // What stands beside them.
        .{ "translate(20),,translate(0,10)", at_home }, // (Firefox takes two commas for one.)
        .{ "translate(20) foo", at_home },
        .{ "foo translate(20)", at_home },
        .{ "translate(20) ,", at_home },
        .{ ", translate(20)", at_home },
        .{ "translate(20,,10)", at_home },
        .{ "translate(20,10,)", at_home },
        .{ "translate(,20)", at_home },
        .{ "translate(20.)", at_home },
        .{ "translate(2e)", at_home },
        .{ "translate(2e-)", at_home },
        .{ "translate(-)", at_home },
        .{ "translate(20px,10px)", at_home },
        .{ "rotate(180deg)", at_home },
        .{ "TRANSLATE(20)", at_home },
        .{ "translateX(20)", at_home },
        .{ "none", at_home },
    }) |case| {
        var content: [200]u8 = undefined;
        try expectBox(try std.fmt.bufPrint(&content, "<rect width=\"10\" height=\"10\" fill=\"lime\" transform=\"{s}\"/>", .{case[0]}), case[1]);
    }
}

test "a transform in a style is written as CSS has it, and takes the place of the attribute" {
    const Case = struct { []const u8, Box };
    for ([_]Case{
        .{ "translate(20px)", .{ 20, 0, 30, 10 } },
        .{ "translate(20px,10px)", .{ 20, 10, 30, 20 } },
        .{ "translate(0,10px)", .{ 0, 10, 10, 20 } },
        .{ "translate(20px)translate(0px,10px)", .{ 20, 10, 30, 20 } },
        .{ "translate(-5px)", .{ 0, 0, 5, 10 } },
        .{ "scale(2)", .{ 0, 0, 20, 20 } },
        .{ "scale(1,2)", .{ 0, 0, 10, 20 } },
        .{ "matrix(1,0,0,1,20,10)", .{ 20, 10, 30, 20 } },
        .{ "rotate(180deg) translate(-20px,-10px)", .{ 10, 0, 20, 10 } },
        .{ "none", at_home }, // (Safari goes on with the attribute's.)
    }) |case| {
        var content: [300]u8 = undefined;
        try expectBox(try std.fmt.bufPrint(&content, "<style>.a{{transform:{s}}}</style><rect width=\"10\" height=\"10\" fill=\"lime\" class=\"a\"/>", .{case[0]}), case[1]);
        try expectBox(try std.fmt.bufPrint(&content, "<rect transform=\"translate(3)\" width=\"10\" height=\"10\" fill=\"lime\" style=\"transform:{s}\"/>", .{case[0]}), case[1]);
    }
    // One that CSS does not have leaves the one before it.
    for ([_][]const u8{ "translate()", "translate(20,10)", "translate(20px 10px)", "translate(20px),translate(0px,10px)", "translate(20px) foo", "translate (20px)", "translate(20px,10px,5px)", "matrix(1 0 0 1 20 10)", "rotate(90)", "rotate(180deg,10,10)", "scale(2px)" }) |wrong| {
        var content: [300]u8 = undefined;
        try expectBox(try std.fmt.bufPrint(&content, "<style>.a{{transform:translate(0,20px);transform:{s}}}</style><rect width=\"10\" height=\"10\" fill=\"lime\" class=\"a\"/>", .{wrong}), .{ 0, 20, 10, 30 });
    }
}

test "a path is drawn until the first error in its data, and no farther" {
    // (SVG 2, 9.5.4. A line of ten pixels, so that the box says which parts of it are there.)
    const Case = struct { []const u8, Box };
    for ([_]Case{
        .{ "M5 5h20B 0 v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20b 0 v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 x v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20#90 v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 v", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 v z", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 l10", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 l10 0 5", .{ 5, 0, 35, 10 } },
        .{ "M5 5h20 l0 10 0", .{ 5, 0, 30, 15 } },
        .{ "M5 5h20 l0 10 0 x", .{ 5, 0, 30, 15 } },
        .{ "M5 5h20 v10 10 x", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20 v10,,10", .{ 5, 0, 30, 15 } },
        .{ "M5 5h20,v20", .{ 5, 0, 30, 25 } }, // (Firefox takes the comma for an error.)
        .{ "M5 5h20 , v20", .{ 5, 0, 30, 25 } }, // (Firefox takes the comma for an error.)
        .{ "M5 5h20,,v20", .{ 5, 0, 25, 10 } },
        .{ "M,5 5h20", nothing },
        .{ "M5,,5h20", nothing },
        .{ "M5 5,h20", .{ 5, 0, 25, 10 } }, // (Firefox takes the comma for an error.)
        .{ "M5 5,20 5", .{ 5, 0, 20, 10 } },
        .{ "M5 5 25 5", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20v2e1", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20v2e", .{ 5, 0, 30, 10 } },
        .{ "M5 5h20v20.", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20v.2e2", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20v+20", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20v++20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20v2-0", .{ 5, 0, 30, 10 } },
        .{ "M5 5h1.0.19e2", .{ 5, 0, 25, 10 } },
        .{ "h20 M5 5h20", nothing },
        .{ "x M5 5h20", nothing },
        .{ " ,M5 5h20", nothing },
        .{ "M5 5h20zv20", .{ 0, 0, 25, 25 } },
        .{ "M5 5h20z v20 h5", .{ 0, 0, 25, 30 } },
        .{ "M5 5h20z 5 5", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20Z20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 0 0 0 0 20", .{ 5, 0, 25, 30 } },
        .{ "M5 5h20a5 5 0 000 20", .{ 5, 0, 25, 30 } },
        .{ "M5 5h20a5 5 0 01 0 20", .{ 5, 0, 40, 30 } },
        .{ "M5 5h20a5 5 0 2 0 0 20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 0 0 0 0", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 0 1.0 0 0 20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5,5,0,0,0,0,20", .{ 5, 0, 25, 30 } },
        .{ "M5 5h20a-5 5 0 0 0 0 20", .{ 5, 0, 25, 30 } },
        .{ "M5 5h20c0 5 0 10 0", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20c0 5 0 10 0 20 1", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20s0 10 0 20 q0 0", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20t0 10 0", .{ 5, 0, 30, 15 } },
        .{ "M5 5h20 NaN v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 v20px", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20 v20;", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20 v20%", .{ 5, 0, 30, 25 } },
        .{ "M 5 5 M 25", nothing },
        .{ "M5 5h20m0 5 0 20 1", .{ 5, 0, 30, 30 } },
        .{ "M5 5h20a5 5 0 00.5 20", .{ 5, 0, 26, 30 } },
        .{ "M5 5h20a5 5 0 0,1,.5 20", .{ 5, 0, 40, 30 } },
        .{ "M5 5h20a5. 5 0 0 0 0 20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 0 0 0 0. 20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 30.5.0 0 0 20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20a5 5 0 00-.5 20", .{ 5, 0, 25, 30 } },
        .{ "M5 5h20z,v20", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 v-.5", .{ 5, 0, 30, 10 } },
        .{ "M5 5h20 v2.5.5", .{ 5, 0, 30, 10 } },
        .{ "M5 5h20 v2.5.", .{ 5, 0, 30, 10 } },
        .{ "M5 5h20 v.", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20 v-", .{ 5, 0, 25, 10 } },
        .{ "m5 5 20 0", .{ 5, 0, 25, 10 } },
        .{ "M5 5h20V25H5V5", .{ 0, 0, 30, 30 } },
        .{ "M5 5h2E1v20", .{ 5, 0, 30, 25 } },
        .{ "M5 5h20\nv20\t", .{ 5, 0, 30, 25 } },
    }) |case| {
        var content: [300]u8 = undefined;
        errdefer std.debug.print("{s}\n", .{case[0]});
        try expectBoxNear(try std.fmt.bufPrint(&content, "<path fill=\"none\" stroke=\"lime\" stroke-width=\"10\" d=\"{s}\"/>", .{case[0]}), case[1], 128, 1);
    }
}

test "what stands in a matrix that has no inverse is not drawn, and a gradient in one as small as it may be is" {
    const stops = "<linearGradient id=\"g\"><stop stop-color=\"lime\"/></linearGradient>";
    try expectBox("<g transform=\"scale(0,1)\"><path stroke=\"lime\" stroke-width=\"20\" d=\"M20 0v40\"/></g>", nothing);
    try expectBox(stops ++ "<g transform=\"scale(0,1)\"><rect fill=\"url(#g)\" stroke=\"url(#g)\" stroke-width=\"20\" width=\"20\" height=\"40\"/></g>", nothing);
    try expectBox(stops ++ "<g transform=\"scale(0)\"><rect fill=\"url(#g)\" width=\"20\" height=\"40\"/></g>", nothing);
    try expectBox(stops ++ "<g transform=\"scale(.0005)\"><rect fill=\"url(#g)\" width=\"40000\" height=\"40000\"/></g>", .{ 0, 0, 20, 20 });
    try expectBox("<linearGradient id=\"g\" gradientTransform=\"scale()\"><stop offset=\".5\" stop-color=\"lime\"/><stop offset=\".5\" stop-color=\"lime\"/></linearGradient><rect fill=\"url(#g)\" width=\"10\" height=\"10\"/>", at_home);
}

test "what is drawn stands in svg, g, a or switch, and nowhere else" {
    const shape = "<rect width=\"10\" height=\"10\" fill=\"lime\"/>";
    inline for (.{ "g", "a", "svg", "switch" }) |name| {
        try expectBox("<" ++ name ++ ">" ++ shape ++ "</" ++ name ++ ">", at_home);
        // Its paint is handed down.
        try expectBox("<" ++ name ++ " fill=\"lime\"><rect width=\"10\" height=\"10\"/></" ++ name ++ ">", at_home);
    }
    inline for (.{ "mask", "clipPath", "symbol", "pattern", "marker", "filter", "title", "desc", "metadata", "text", "foreignObject", "linearGradient", "radialGradient", "unknown", "defs" }) |name| {
        try expectBox("<" ++ name ++ ">" ++ shape ++ "</" ++ name ++ ">", nothing);
        try expectBox("<" ++ name ++ "><g>" ++ shape ++ "</g></" ++ name ++ ">", nothing);
    }
    try expectBox("<rect width=\"20\" height=\"20\" fill=\"lime\"><rect width=\"40\" height=\"40\" fill=\"lime\"/></rect>", .{ 0, 0, 20, 20 });
    try expectBox("<path fill=\"lime\" d=\"M0 0h20v20h-20z\"><g><rect width=\"40\" height=\"40\" fill=\"lime\"/></g></path>", .{ 0, 0, 20, 20 });
}

test "what a use or a paint shows is drawn where it stands, and so is an svg in a foreignObject" {
    // Crane has no `use` and no patterns. What they show stands often enough where they show it, as here; without it a logo of a real page was gone.
    const shape = "<rect width=\"10\" height=\"10\" fill=\"lime\"/>";
    const red = "<rect width=\"40\" height=\"40\" fill=\"red\"/>";
    try expectBox("<symbol id=\"a.b-1\">" ++ shape ++ "</symbol><use href=\"#a.b-1\"/>", at_home);
    try expectBox("<g><use href='#s'/></g><symbol id=\"s\"><g>" ++ shape ++ "</g></symbol>", at_home);
    try expectBox("<symbol id=\"s\">" ++ shape ++ "</symbol><symbol id=\"sr\">" ++ red ++ "</symbol><symbol>" ++ red ++ "</symbol><use href=\"#s\"/>", at_home);
    try expectBox("<g fill=\"lime\"><symbol id=\"s\"><g fill=\"red\"/></symbol><rect width=\"10\" height=\"10\"/><use href=\"#s\"/></g>", at_home);
    try expectBox("<pattern id=\"p\" width=\"1\" height=\"1\">" ++ shape ++ "</pattern><rect width=\"10\" height=\"10\" fill=\"url(#p)\"/>", at_home);
    try expectBox("<pattern id=\"p\" width=\"1\" height=\"1\">" ++ red ++ "</pattern><pattern id=\"q\" width=\"1\" height=\"1\">" ++ shape ++ "</pattern><rect width=\"10\" height=\"10\" fill=\"url( '#q' )\"/>", at_home);
    // What is not drawn itself shows nothing of them either.
    try expectBox("<mask><symbol id=\"s\">" ++ red ++ "</symbol></mask>" ++ shape ++ "<g display=\"none\"><use href=\"#s\"/></g>", at_home);
    // The svg is a picture of its own there; other shapes have none that they could stand in.
    const foreign = "<foreignObject width=\"40\" height=\"40\">";
    try expectBox(foreign ++ "<svg>" ++ shape ++ "</svg></foreignObject>", at_home);
    try expectBox(foreign ++ red ++ "<svg>" ++ shape ++ "</svg>" ++ red ++ "<g>" ++ red ++ "</g></foreignObject>", at_home);
    try expectBox(foreign ++ "<svg/></foreignObject>" ++ foreign ++ red ++ "</foreignObject>" ++ shape, at_home);
    try expectBox(foreign ++ "<svg>" ++ foreign ++ red ++ "<svg><g/></svg>" ++ red ++ "</foreignObject>" ++ shape ++ "</svg>" ++ red ++ "</foreignObject>", at_home);
    try expectBox("<mask>" ++ foreign ++ "<svg>" ++ red ++ "</svg></foreignObject></mask>" ++ shape, at_home);
}

test "a logo that is all in a symbol, and shown by a use, is there" {
    // The form of a real page's logo, which was gone for a day: no size, a symbol with the view of the whole, its paint in a style sheet of its own, and clips
    // that lost their ids on the way and cut nothing.
    const logo = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 90 30\"><symbol xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 90 30\" id=\"5a1e-b7\"><defs>" ++
        "<style>.k-1{fill:none}.k-2{fill:#0f0;clip-path:url(#cut)}</style><clipPath transform=\"translate(0 0)\"><rect class=\"k-1\" width=\"90\" height=\"30\"></rect></clipPath></defs>" ++
        "<title>A logo</title><g id=\"Layer_2\"><g class=\"k-2\"><polygon points=\"0 0 0 30 30 30 30 0 0 0\"></polygon></g>" ++
        "<path class=\"k-2\" d=\"M60,0h30v15H60Z\" transform=\"translate(0 0)\"></path></g></symbol><use href=\"#5a1e-b7\"></use></svg>";
    const image = try svg.decode(testing.allocator, logo, checks.limits);
    defer image.free(testing.allocator);
    try testing.expectEqual([2]u32{ 300, 100 }, [2]u32{ image.width, image.height });
    for ([_][3]usize{ .{ 50, 50, 255 }, .{ 150, 50, 0 }, .{ 250, 25, 255 }, .{ 250, 75, 0 } }) |point| {
        const pixel = image.pixels.slice()[(point[1] * 300 + point[0]) * 4 ..][0..4].*;
        try testing.expectEqual(if (point[2] == 0) [4]u8{ 0, 0, 0, 0 } else [4]u8{ 0, 255, 0, 255 }, pixel);
    }
}

test "a group in what is not drawn changes nothing behind it" {
    inline for (.{ "defs", "mask", "symbol" }) |name| {
        try expectBox("<g fill=\"lime\"><" ++ name ++ "><g/></" ++ name ++ "><rect width=\"10\" height=\"10\"/></g>", at_home);
        try expectBox("<g fill=\"lime\"><g><" ++ name ++ "><g fill=\"red\"><g/></g></" ++ name ++ "><rect width=\"10\" height=\"10\"/></g></g>", at_home);
    }
}

test "groups may stand in each other as deep as they like, and each ends where it does" {
    // (The library has room for 127, and took one more away for each element that was deeper. Firefox and Safari draw nothing of what stands in 3,000.)
    for ([_]usize{ 100, 124, 125, 126, 127, 128, 200, 3_000 }) |deep| {
        errdefer std.debug.print("{d} deep\n", .{deep});
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, "<g fill=\"lime\">");
        for (0..deep) |i| try text.print(testing.allocator, "<g fill=\"{s}\" transform=\"translate({d})\">", .{ if (i + 1 == deep) "lime" else "red", @as(i32, if (i % 2 == 0) 5 else -5) });
        const at: usize = if (deep % 2 == 1) 5 else 0;
        try text.appendSlice(testing.allocator, "<rect width=\"9\" height=\"9\"/><rect width=\"10\" height=\"10\"/>");
        for (0..deep) |_| try text.appendSlice(testing.allocator, "</g>");
        try text.appendSlice(testing.allocator, "<rect y=\"10\" width=\"30\" height=\"10\"/></g>");
        try expectBox(text.items, .{ 0, 0, 30, 20 });
        // By itself, without what stands behind it.
        const end = std.mem.indexOf(u8, text.items, "<rect y=").?;
        text.shrinkRetainingCapacity(end);
        try text.appendSlice(testing.allocator, "</g>");
        try expectBox(text.items, .{ at, 0, at + 10, 10 });
    }
}

test "a gradient is found wherever it stands, by its first name, and through all that name each other" {
    const stops = "<stop stop-color=\"lime\"/>";
    const shape = "<rect fill=\"url(#g)\" width=\"10\" height=\"10\"/>";
    try expectBox(shape ++ "<linearGradient id=\"g\">" ++ stops ++ "</linearGradient>", at_home);
    try expectBox("<mask><g><linearGradient id=\"g\">" ++ stops ++ "</linearGradient></g></mask>" ++ shape, at_home);
    // (Safari takes the last of two that have one name.)
    try expectBox("<linearGradient id=\"g\">" ++ stops ++ "</linearGradient><linearGradient id=\"g\"><stop stop-color=\"red\"/></linearGradient>" ++ shape, at_home);
    try expectBox("<linearGradient id=\"g\"/>" ++ shape, nothing);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    // Forty in a row, and forty in a circle. (Firefox draws nothing for the row either.)
    inline for (.{ at_home, nothing }) |box| {
        text.clearRetainingCapacity();
        try text.appendSlice(testing.allocator, "<linearGradient id=\"g\" href=\"#g0\"/>");
        for (0..40) |i| try text.print(testing.allocator, "<linearGradient id=\"g{d}\" href=\"#g{d}\"/>", .{ i, if (i == 39 and box[2] == 0) 0 else i + 1 });
        try text.appendSlice(testing.allocator, "<linearGradient id=\"g40\">" ++ stops ++ "</linearGradient>" ++ shape);
        try expectBox(text.items, box);
    }
}

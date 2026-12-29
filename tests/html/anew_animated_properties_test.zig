//! In which type <animate> animates each CSS property that is a presentation attribute (SVG 2, 6.6; SVG Animations 2, 2.17): what the style is a quarter and
//! three quarters of the way from one value to another. src/dom/smil/attribute_types.zig, `ofCssProperty`, has the table and what Chrome 160, Firefox 162
//! and Safari 27.3 say to the same page. (GitHub #2225.)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct { property: []const u8, from: []const u8, to: []const u8, quarter: []const u8, three_quarters: []const u8 };

const cases = [_]Case{
    // Gone through: all three browsers.
    .{ .property = "fill", .from = "rgb(0,0,0)", .to = "rgb(100,100,100)", .quarter = "rgb(25, 25, 25)", .three_quarters = "rgb(75, 75, 75)" },
    .{ .property = "lighting-color", .from = "rgb(0,0,0)", .to = "rgb(100,100,100)", .quarter = "rgb(25, 25, 25)", .three_quarters = "rgb(75, 75, 75)" },
    .{ .property = "flood-opacity", .from = "0", .to = "1", .quarter = "0.25", .three_quarters = "0.75" },
    .{ .property = "stroke-miterlimit", .from = "1", .to = "3", .quarter = "1.5", .three_quarters = "2.5" },
    .{ .property = "font-size", .from = "10px", .to = "20px", .quarter = "12.5px", .three_quarters = "17.5px" },
    .{ .property = "letter-spacing", .from = "0px", .to = "10px", .quarter = "2.5px", .three_quarters = "7.5px" },
    .{ .property = "rx", .from = "0px", .to = "10px", .quarter = "2.5px", .three_quarters = "7.5px" },
    .{ .property = "stroke-dasharray", .from = "0px, 10px", .to = "10px, 20px", .quarter = "2.5px, 12.5px", .three_quarters = "7.5px, 17.5px" },
    // Firefox alone.
    .{ .property = "font-weight", .from = "100", .to = "900", .quarter = "300", .three_quarters = "700" },
    .{ .property = "font-stretch", .from = "50%", .to = "100%", .quarter = "62.5%", .three_quarters = "87.5%" },
    .{ .property = "font-size-adjust", .from = "0", .to = "1", .quarter = "0.25", .three_quarters = "0.75" },
    // One after the other: all three.
    .{ .property = "display", .from = "inline", .to = "block", .quarter = "inline", .three_quarters = "block" },
    .{ .property = "visibility", .from = "hidden", .to = "visible", .quarter = "hidden", .three_quarters = "visible" },
    .{ .property = "font-variant", .from = "normal", .to = "small-caps", .quarter = "normal", .three_quarters = "small-caps" },
    .{ .property = "marker-end", .from = "none", .to = "url(#a)", .quarter = "none", .three_quarters = "url(\"#a\")" },
    .{ .property = "cursor", .from = "auto", .to = "pointer", .quarter = "auto", .three_quarters = "pointer" },
    // Chrome and Safari; Firefox goes through them.
    .{ .property = "filter", .from = "blur(0px)", .to = "blur(10px)", .quarter = "blur(0px)", .three_quarters = "blur(10px)" },
    .{ .property = "clip-path", .from = "circle(10px)", .to = "circle(20px)", .quarter = "circle(10px)", .three_quarters = "circle(20px)" },
    // In the list of SVG 2, and animated by none of the three.
    .{ .property = "transform-origin", .from = "0px 0px", .to = "10px 20px", .quarter = "2.5px 5px", .three_quarters = "7.5px 15px" },
    .{ .property = "white-space", .from = "normal", .to = "pre", .quarter = "normal", .three_quarters = "pre" },
    .{ .property = "text-overflow", .from = "clip", .to = "ellipsis", .quarter = "clip", .three_quarters = "ellipsis" },
    // "Animatable: no", and what is no presentation attribute.
    .{ .property = "direction", .from = "ltr", .to = "rtl", .quarter = "ltr", .three_quarters = "ltr" },
    .{ .property = "writing-mode", .from = "vertical-lr", .to = "vertical-rl", .quarter = "horizontal-tb", .three_quarters = "horizontal-tb" },
    .{ .property = "mix-blend-mode", .from = "normal", .to = "multiply", .quarter = "normal", .three_quarters = "normal" },
};

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var failures: usize = 0;
    for (cases) |case| {
        const markup = try std.fmt.allocPrint(std.testing.allocator, "<svg width=100 height=100><rect width=5 height=5><animate attributeName='{s}' from='{s}' to='{s}' dur=4s fill=freeze /></rect></svg>", .{ case.property, case.from, case.to });
        defer std.testing.allocator.free(markup);
        const source = try std.fmt.allocPrint(std.testing.allocator, "document.body.innerHTML = {f}; svg = document.body.firstChild; svg.pauseAnimations();", .{std.json.fmt(markup, .{})});
        defer std.testing.allocator.free(source);
        try page.run(source);
        for ([_][]const u8{ "1", "3" }, [_][]const u8{ case.quarter, case.three_quarters }) |second, expected| {
            const seek = try std.fmt.allocPrint(std.testing.allocator, "svg.setCurrentTime({s})", .{second});
            defer std.testing.allocator.free(seek);
            try page.run(seek);
            try page.settle();
            const ask = try std.fmt.allocPrint(std.testing.allocator, "getComputedStyle(svg.firstChild).getPropertyValue('{s}')", .{case.property});
            defer std.testing.allocator.free(ask);
            const said = try page.evaluate(ask);
            defer std.testing.allocator.free(said);
            if (std.mem.eql(u8, said, expected)) continue;
            std.debug.print("{s} at {s} s: expected {s}, got {s}\n", .{ case.property, second, expected, said });
            failures += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failures);
}

test "each presentation attribute is animated in the type that its property's grammar has" {
    try helpers.onFreshThread(run);
}

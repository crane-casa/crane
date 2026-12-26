//! How large a drawing is (SVG 2 8.6 "Intrinsic sizing properties of SVG content"; CSS Images 3 5.1; CSS 2 10.3.2): one with a `viewBox` has its
//! ratio, and no size: it is as wide as its place, where that does not depend on it, and else nothing. It was 300 by 150 pixels everywhere.
//!
//! The rows are Chrome 160's and Firefox 162's, which agree in each of them (wpt-results/lanes/parse2/evidence/
//! svg-viewbox-sizes-chrome-firefox-crane.txt and svg-viewbox-sizes2-chrome-firefox-crane.txt; GitHub #1277).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "inline", "<svg id=t viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "inline, with a text", "text <svg id=t viewBox=\"0 0 200 100\"></svg> more", "400 x 200" },
    .{ "block", "<svg id=t viewBox=\"0 0 200 100\" style=\"display:block\"></svg>", "400 x 200" },
    .{ "inline-block", "<svg id=t viewBox=\"0 0 200 100\" style=\"display:inline-block\"></svg>", "400 x 200" },
    .{ "in an inline-block", "<div style=\"display:inline-block\"><svg id=t viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "in a float", "<div style=\"float:left\"><svg id=t viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "a float", "<svg id=t viewBox=\"0 0 200 100\" style=\"float:left\"></svg>", "400 x 200" },
    .{ "absolute", "<div style=\"position:relative;height:300px\"><svg id=t viewBox=\"0 0 200 100\" style=\"position:absolute\"></svg></div>", "400 x 200" },
    .{ "absolute, left and right 0", "<div style=\"position:relative;height:300px\"><svg id=t viewBox=\"0 0 200 100\" style=\"position:absolute;left:0;right:0\"></svg></div>", "400 x 200" },
    .{ "in a table cell", "<table cellpadding=0 cellspacing=0><td><svg id=t viewBox=\"0 0 200 100\"></svg></table>", "0 x 0" },
    .{ "height 50px", "<svg id=t viewBox=\"0 0 200 100\" style=\"height:50px\"></svg>", "100 x 50" },
    .{ "width 50%", "<svg id=t viewBox=\"0 0 200 100\" style=\"width:50%\"></svg>", "200 x 100" },
    .{ "max-width 100px", "<svg id=t viewBox=\"0 0 200 100\" style=\"max-width:100px\"></svg>", "100 x 50" },
    .{ "max-height 50px", "<svg id=t viewBox=\"0 0 200 100\" style=\"max-height:50px\"></svg>", "100 x 50" },
    .{ "height 100%", "<svg id=t viewBox=\"0 0 200 100\" style=\"height:100%\"></svg>", "400 x 200" },
    .{ "padding 10px", "<svg id=t viewBox=\"0 0 200 100\" style=\"padding:10px\"></svg>", "400 x 210" },
    .{ "in a span", "<span><svg id=t viewBox=\"0 0 200 100\"></svg></span>", "400 x 200" },
    .{ "two of them", "<svg id=t viewBox=\"0 0 200 100\"></svg><svg viewBox=\"0 0 10 10\"></svg>", "400 x 200" },
    .{ "in a button", "<button style=\"padding:0;border:0\"><svg id=t viewBox=\"0 0 200 100\"></svg></button>", "0 x 0" },
    .{ "in a narrower block", "<div style=\"width:120px\"><svg id=t viewBox=\"0 0 200 100\"></svg></div>", "120 x 60" },
    .{ "margin 0 20px", "<svg id=t viewBox=\"0 0 200 100\" style=\"margin:0 20px\"></svg>", "360 x 180" },
    .{ "no viewBox", "<svg id=t></svg>", "300 x 150" },
    .{ "no viewBox, width=100", "<svg id=t width=100></svg>", "100 x 150" },
    .{ "no viewBox, height=100", "<svg id=t height=100></svg>", "300 x 100" },
    .{ "no viewBox, width=100%", "<svg id=t width=\"100%\"></svg>", "400 x 150" },
    .{ "width=100", "<svg id=t width=100 viewBox=\"0 0 200 100\"></svg>", "100 x 50" },
    .{ "height=100", "<svg id=t height=100 viewBox=\"0 0 200 100\"></svg>", "200 x 100" },
    .{ "width=100 height=100", "<svg id=t width=100 height=100 viewBox=\"0 0 200 100\"></svg>", "100 x 100" },
    .{ "width=100%", "<svg id=t width=\"100%\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "width=100% height=100%", "<svg id=t width=\"100%\" height=\"100%\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "height=100%", "<svg id=t height=\"100%\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "width=100% height=100% in 80px", "<div style=\"height:80px\"><svg id=t width=\"100%\" height=\"100%\" viewBox=\"0 0 200 100\"></svg></div>", "400 x 80" },
    .{ "height=100% in 80px", "<div style=\"height:80px\"><svg id=t height=\"100%\" viewBox=\"0 0 200 100\"></svg></div>", "160 x 80" },
    .{ "preserveAspectRatio none", "<svg id=t preserveAspectRatio=\"none\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "viewBox 0 0 0 100", "<svg id=t viewBox=\"0 0 0 100\"></svg>", "300 x 150" },
    .{ "viewBox 0 0 200 0", "<svg id=t viewBox=\"0 0 200 0\"></svg>", "300 x 150" },
    .{ "viewBox -5 -5 200 100", "<svg id=t viewBox=\"-5 -5 200 100\"></svg>", "400 x 200" },
    .{ "viewBox with commas", "<svg id=t viewBox=\"0,0,200,100\"></svg>", "400 x 200" },
    .{ "viewBox wrong", "<svg id=t viewBox=\"0 0 200\"></svg>", "300 x 150" },
    .{ "viewBox negative", "<svg id=t viewBox=\"0 0 -200 100\"></svg>", "300 x 150" },
    .{ "width=100 height=50, CSS width auto", "<svg id=t width=100 height=50 style=\"width:auto\" viewBox=\"0 0 200 200\"></svg>", "100 x 50" },
    .{ "width=100 height=50, CSS both auto", "<svg id=t width=100 height=50 style=\"width:auto;height:auto\" viewBox=\"0 0 200 100\"></svg>", "100 x 50" },
    .{ "width=100 height=50, CSS both auto, no viewBox", "<svg id=t width=100 height=50 style=\"width:auto;height:auto\"></svg>", "100 x 50" },
    .{ "aspect-ratio 1", "<svg id=t style=\"aspect-ratio:1\" viewBox=\"0 0 200 100\"></svg>", "400 x 400" },
    .{ "aspect-ratio auto 1", "<svg id=t style=\"aspect-ratio:auto 1\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "aspect-ratio 1, no viewBox", "<svg id=t style=\"aspect-ratio:1\"></svg>", "400 x 400" },
    .{ "border-box, padding 10px", "<svg id=t style=\"box-sizing:border-box;padding:10px\" viewBox=\"0 0 200 100\"></svg>", "400 x 210" },
    .{ "min-width 500px", "<svg id=t style=\"min-width:500px\" viewBox=\"0 0 200 100\"></svg>", "500 x 250" },
    .{ "min-height 300px", "<svg id=t style=\"min-height:300px\" viewBox=\"0 0 200 100\"></svg>", "600 x 300" },
    .{ "max-width 100%", "<svg id=t style=\"max-width:100%\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "float in a float", "<div style=\"float:left\"><svg id=t style=\"float:left\" viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "width 50% in a float", "<div style=\"float:left\"><svg id=t style=\"width:50%\" viewBox=\"0 0 200 100\"></svg></div>", "150 x 75" },
    .{ "height 50px in a float", "<div style=\"float:left\"><svg id=t style=\"height:50px\" viewBox=\"0 0 200 100\"></svg></div>", "100 x 50" },
    .{ "max-width 100% in a float", "<div style=\"float:left\"><svg id=t style=\"max-width:100%\" viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "min-width 40px in a float", "<div style=\"float:left\"><svg id=t style=\"min-width:40px\" viewBox=\"0 0 200 100\"></svg></div>", "40 x 20" },
    .{ "absolute, top and bottom 0", "<div style=\"position:relative;height:80px\"><svg id=t style=\"position:absolute;top:0;bottom:0\" viewBox=\"0 0 200 100\"></svg></div>", "400 x 200" },
    .{ "absolute, inset 0", "<div style=\"position:relative;height:80px\"><svg id=t style=\"position:absolute;inset:0\" viewBox=\"0 0 200 100\"></svg></div>", "400 x 200" },
    .{ "absolute, left 100px", "<div style=\"position:relative;height:80px\"><svg id=t style=\"position:absolute;left:100px\" viewBox=\"0 0 200 100\"></svg></div>", "300 x 150" },
    .{ "absolute in a float", "<div style=\"float:left;position:relative\">word<svg id=t style=\"position:absolute\" viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "block in a float", "<div style=\"float:left\"><svg id=t style=\"display:block\" viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "content-visibility", "<div style=\"width:max-content\"><svg id=t viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "in min-content", "<div style=\"width:min-content\"><svg id=t viewBox=\"0 0 200 100\"></svg></div>", "0 x 0" },
    .{ "in a list item", "<ul style=\"margin:0;padding-left:40px\"><li><svg id=t viewBox=\"0 0 200 100\"></svg></ul>", "360 x 180" },
    .{ "text-indent 30px", "<p style=\"text-indent:30px;margin:0\"><svg id=t viewBox=\"0 0 200 100\"></svg></p>", "400 x 200" },
    .{ "zoom 2", "<svg id=t style=\"zoom:2\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
    .{ "vertical-align middle", "<svg id=t style=\"vertical-align:middle\" viewBox=\"0 0 200 100\"></svg>", "400 x 200" },
};

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0; font: 10px/20px Ahem }</style>'; document.body.innerHTML = '<div id=w style="width: 400px"></div>';
        \\const plain = n => Math.round(n * 100) / 100;
        \\globalThis.size = (markup = w.innerHTML) => { if (markup !== w.innerHTML) w.innerHTML = markup; const r = document.getElementById('t').getBoundingClientRect(); return plain(r.width) + ' x ' + plain(r.height); };
    );
    var failures: usize = 0;
    for (rows) |row| {
        const code = try std.fmt.allocPrint(testing.allocator, "size('{s}')", .{row[1]});
        defer testing.allocator.free(code);
        const got = try page.evaluate(code);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, row[2], got)) continue;
        failures += 1;
        std.debug.print("{s}: expected {s}, got {s}\n", .{ row[0], row[2], got });
    }
    try testing.expectEqual(0, failures);
}

test "a drawing with a viewBox is as wide as its place, with the viewBox's ratio" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(sizes);
}

fn follows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0 } svg { display: block }</style>';
        \\document.body.innerHTML = '<div id=w style="width: 400px"><svg id=t viewBox="0 0 200 100"><rect id=r width=100 height=100 /></svg><p id=p style="margin: 0">x</p></div>';
        \\const plain = n => Math.round(n * 100) / 100, box = e => { const r = e.getBoundingClientRect(); return [r.width, r.height].map(plain).join('x'); };
        \\globalThis.now = () => box(t) + ' ' + box(r) + ' p at ' + plain(p.getBoundingClientRect().y) + ', ' + document.elementFromPoint(10, 10).id;
    );
    for ([_][2][]const u8{
        .{ "0", "400x200 200x200 p at 200, r" },
        .{ "t.setAttribute('viewBox', '0 0 100 100')", "400x400 400x400 p at 400, r" },
        .{ "w.style.width = '100px'", "100x100 100x100 p at 100, r" },
        .{ "t.setAttribute('width', 50)", "50x50 50x50 p at 50, r" },
        .{ "t.setAttribute('height', 20)", "50x20 20x20 p at 20, t" },
        .{ "t.removeAttribute('width')", "20x20 20x20 p at 20, r" },
        .{ "t.style.height = 'auto'", "20x20 20x20 p at 20, r" },
        .{ "t.removeAttribute('height')", "100x100 100x100 p at 100, r" },
        .{ "t.viewBox.baseVal.width = 200", "100x50 50x50 p at 50, r" },
        .{ "t.removeAttribute('viewBox')", "300x150 100x100 p at 150, r" },
    }) |step| {
        errdefer std.debug.print("after {s}\n", .{step[0]});
        try page.run(step[0]);
        const got = try page.evaluate("now()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step[1], got);
    }
}

test "a drawing's size follows its attributes and its place, and what is drawn in it follows it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(follows);
}

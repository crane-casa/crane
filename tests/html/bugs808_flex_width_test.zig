//! How wide a flex container is that takes its width from its items (CSS Flexbox 9.9.1): in a row that does not wrap they stand beside one
//! another, so it is as wide as all of them (GitHub #512, which owns their layout). The values are those of Chrome 159, Firefox 161 and
//! Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// both(style, items): how wide a box of that style is with `width: min-content` and with `max-content`. An `i` is an inline-block, 20 px wide;
/// A is an item of two of them, 20 and 40 wide, B one of 30.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} body{width:1000px} i{display:inline-block;width:20px;height:10px}</style>';
    \\globalThis.A = '<span><i></i><i style="width:40px"></i></span>';
    \\globalThis.B = '<span><i style="width:30px"></i></span>';
    \\globalThis.width = markup => { document.body.innerHTML = markup; return (document.getElementById('x') || document.body.firstElementChild).getBoundingClientRect().width; };
    \\globalThis.both = (style, items) => ['min-content', 'max-content'].map(w => width(`<div style="${style};width:${w}">${items}</div>`)).join(' ');
;

const Case = struct { []const u8, []const u8 };

fn check(cases: []const Case) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for (cases) |case| {
        const source, const expected = case;
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn values() !void {
    try check(&.{
        .{ "both('display:block', A + B)", "40 90" },
        .{ "both('display:flex', A + B)", "70 90" },
        .{ "both('display:inline-flex', A + B)", "70 90" },
        .{ "both('display:flex;flex-direction:row-reverse', A + B)", "70 90" },
        // On several lines, the widest one of one item at the least.
        .{ "both('display:flex;flex-wrap:wrap', A + B)", "40 90" },
        .{ "both('display:flex;flex-flow:row-reverse wrap-reverse', A + B)", "40 90" },
        // Under one another.
        .{ "both('display:flex;flex-direction:column', A + B)", "40 60" },
        .{ "both('display:flex;flex-direction:column-reverse', A + B)", "40 60" },
        // The gaps between the items of a line.
        .{ "both('display:flex;gap:5px', A + B + B)", "110 130" },
        .{ "both('display:flex;gap:5px', A)", "40 60" },
        .{ "both('display:flex;gap:5px', '')", "0 0" },
        .{ "both('display:flex;gap:7px 5px;flex-wrap:wrap', A + B)", "40 95" },
        .{ "both('display:flex;gap:5px;flex-direction:column', A + B)", "40 60" },
        // An item's own edges and limits.
        .{ "both('display:flex', A.replace('<span', '<span style=\"margin:0 3px;padding:0 2px;border:solid;border-width:0 1px\"') + B)", "82 102" },
        .{ "both('display:flex', A.replace('<span', '<span style=\"min-width:100px\"') + B)", "130 130" },
        .{ "both('display:flex', A.replace('<span', '<span style=\"width:55px\"') + B)", "85 85" },
        // What is out of the flow is no item.
        .{ "both('display:flex;gap:5px', A + '<span style=\"position:absolute;width:500px\"></span>' + B)", "75 95" },
        // Where such a container is in the way of being as wide as there is room.
        .{ "width('<div style=\"float:left;display:flex\">' + A + B + '</div>')", "90" },
        .{ "width('<div style=\"width:80px\"><div id=x style=\"float:left;display:flex\">' + A + B + '</div></div>')", "80" },
        .{ "width('<div style=\"width:50px\"><div id=x style=\"float:left;display:flex\">' + A + B + '</div></div>')", "70" },
        .{ "width('<div style=\"float:left\"><div style=\"display:inline-flex\">' + A + B + '</div><i></i></div>')", "110" },
        .{ "width('<div style=\"display:flex\"><div id=x style=\"display:flex;width:max-content\">' + A + '<div style=\"display:flex\">' + B + B + '</div></div></div>')", "120" },
        .{ "both('display:grid', A + B)", "40 60" },
    });
}

test "a flex container in a row is as wide by its contents as its items are together (CSS Flexbox 9.9.1; GitHub #512)" {
    try helpers.onFreshThread(values);
}

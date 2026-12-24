//! `width: min-content`, `max-content` and `fit-content` (CSS Sizing 3 3.2) of a box that would take its width from its contents without
//! them too - a float, an inline-block, a positioned box - and of one in a box that does (5.2). The values are those of Chrome 159, Firefox
//! 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// each(style): how wide a box of that style is with each of the three widths, in a box of 80 px and in one of 1000. It holds inline-blocks
/// of 20, 40 and 30 px. inside(style): how wide a box is with `width: min-content` and with `max-content` that has such a box of that style
/// in it.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} i{display:inline-block;width:20px;height:10px}</style>';
    \\globalThis.I = '<i></i><i style="width:40px"></i><i style="width:30px"></i>';
    \\globalThis.width = markup => { document.body.innerHTML = markup; return document.getElementById('x').getBoundingClientRect().width; };
    \\globalThis.each = style => [80, 1000].map(room => ['min-content', 'max-content', 'fit-content'].map(w => width(`<div style="position:relative;width:${room}px"><div id=x style="${style};width:${w}">${I}</div></div>`)).join()).join(' ');
    \\globalThis.inside = style => ['min-content', 'max-content'].map(w => width(`<div id=x style="width:${w}"><div style="${style}">${I}</div></div>`)).join();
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
        .{ "each('')", "40,90,80 40,90,90" },
        .{ "each('float:left')", "40,90,80 40,90,90" },
        .{ "each('float:right')", "40,90,80 40,90,90" },
        .{ "each('display:inline-block')", "40,90,80 40,90,90" },
        .{ "each('position:absolute')", "40,90,80 40,90,90" },
        .{ "each('position:absolute;left:0;right:0')", "40,90,80 40,90,90" },
        .{ "each('float:left;padding:0 5px;box-sizing:border-box')", "50,100,80 50,100,100" },
        .{ "each('float:left;max-width:60px')", "40,60,60 40,60,60" },
        .{ "each('float:left;min-width:60px')", "60,90,80 60,90,90" },
        // What a box takes in the one around it.
        .{ "inside('')", "40,90" },
        .{ "inside('width:min-content')", "40,40" },
        .{ "inside('width:max-content')", "90,90" },
        .{ "inside('width:fit-content')", "40,90" },
        .{ "inside('float:left;width:min-content')", "40,40" },
        .{ "inside('display:inline-block;width:max-content;padding:0 5px')", "100,100" },
    });
}

test "a box that is as wide as its contents take has the width of them that its style names (CSS Sizing 3 3.2, 5.2)" {
    try helpers.onFreshThread(values);
}

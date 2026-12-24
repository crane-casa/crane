//! Where an absolutely positioned box without insets stands beside text: where its first box would, had it not been positioned (CSS 2 10.3.7
//! and 10.6.4; GitHub #1073) - a block under the line, an inline box on it. The values are those of Chrome 159, Firefox 161 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// at(markup): of each `.a`, in letters from the left and px from the top. A line is 20 px high.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} body{font:16px/20px monospace;width:300px} .a{position:absolute;width:30px;height:30px}</style>';
    \\document.body.innerHTML = '<div id=h><span id=x>xxxxxxxxxx</span></div>';
    \\const H = document.getElementById('h'), ch = document.getElementById('x').getBoundingClientRect().width / 10;
    \\globalThis.at = markup => { H.innerHTML = markup; return [...H.querySelectorAll('.a')].map(e => { const r = e.getBoundingClientRect(); return Math.round(r.x / ch) + ',' + Math.round(r.y); }).join(' '); };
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

fn places() !void {
    try check(&.{
        // A block after something on the line: under it, at the left, wherever the text is.
        .{ "at('<div>abc<div class=a></div></div>')", "0,20" },
        .{ "at('<ul style=\"list-style:none;padding:0\"><li><a href=x>abc</a>\\n<ul class=a></ul></li></ul>')", "0,20" },
        .{ "at('<div>abc<div class=a></div>def</div>')", "0,20" },
        .{ "at('<div>abc<b><div class=a></div></b></div>')", "0,20" },
        .{ "at('<div><span style=\"display:inline-block\">abc<div class=a></div></span></div>')", "0,20" },
        .{ "at('<div>abc <b style=\"position:relative\">def<div class=a></div></b></div>')", "0,20" },
        .{ "at('<div style=\"text-align:center\">abc<div class=a></div></div>')", "0,20" },
        .{ "at('<div>' + 'abcd '.repeat(8) + '<div class=a></div></div>')", "0,40" },
        .{ "at('<div><img width=10 height=50><div class=a></div></div>').split(',')[1] > 50", "true" },
        .{ "['flex', 'grid', 'table', 'list-item', 'flow-root'].map(d => at(`<div>abc<b class=a style=\"display:${d}\"></b></div>`)).join(' ')", "0,20 0,20 0,20 0,20 0,20" },
        // With nothing on the line before it: at its top.
        .{ "at('<div><div class=a></div>def</div>')", "0,0" },
        .{ "at('<div> <div class=a></div>x</div>')", "0,0" },
        .{ "at('<div><b></b><div class=a></div></div>')", "0,0" },
        .{ "at('<div>abc<br><div class=a></div></div>')", "0,20" },
        .{ "at('<div><p>abc</p><div class=a></div></div>')", "0,20" },
        // What was inline is on the line.
        .{ "at('<div>abc<span class=a></span></div>')", "3,0" },
        .{ "['inline', 'inline-block', 'inline-flex', 'inline-grid', 'inline-table'].map(d => at(`<div>abc<div class=a style=\"display:${d}\"></div></div>`)).join(' ')", "3,0 3,0 3,0 3,0 3,0" },
        .{ "at('<div style=\"text-align:center\">abc<span class=a></span></div>')", "17,0" },
        // It goes where the other does as its display changes.
        .{ "at('<div>abc<div class=a></div></div>'); const e = document.querySelector('.a'), y = () => Math.round(e.getBoundingClientRect().y), was = y(); e.style.display = 'inline'; const now = y(); e.style.display = ''; [was, now, y()].join()", "20,0,20" },
        // And the menu does not cover its link.
        .{ "H.innerHTML = '<ul style=\"list-style:none;padding:0\"><li><a href=x id=l>Shop</a><ul style=\"position:absolute;padding:0\"><li>Hats</li></ul></li></ul>'; document.elementFromPoint(5, 10).id", "l" },
    });
}

test "an absolutely positioned block after text stands under it, and what was inline on the line" {
    try helpers.onFreshThread(places);
}

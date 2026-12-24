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

fn sides() !void {
    try check(&.{
        // In a right-to-left block, its right edge at the right side, whatever is beside it.
        .{ "globalThis.px = markup => { H.innerHTML = markup; return [...H.querySelectorAll('.a, .w')].map(e => { const r = e.getBoundingClientRect(); return Math.round(r.x) + ',' + Math.round(r.y); }).join(' '); }; px('<div dir=rtl><div class=a></div></div>')", "270,0" },
        .{ "['abc', '<p>abc</p>', '<b dir=ltr>abc</b>'].map(text => px(`<div dir=rtl>${text}<div class=a></div></div>`)).join(' ')", "270,20 270,20 270,20" },
        .{ "px('<div dir=rtl style=\"padding:0 20px 0 10px\">abc<div class=a></div></div>')", "250,20" },
        .{ "px('<div dir=rtl><div class=a style=\"margin-right:7px;margin-left:3px\"></div></div>')", "263,0" },
        .{ "['text-align:left', 'text-align:center', 'text-indent:40px'].map(style => px(`<div dir=rtl style=\"${style}\"><div class=a></div></div>`)).join(' ')", "270,0 270,0 270,0" },
        .{ "px('<div dir=rtl><div style=\"float:right;width:50px;height:50px\"></div><div class=a></div></div>')", "270,0" },
        .{ "px('<div dir=rtl><div class=a style=\"position:fixed\"></div></div>')", "270,0" },
        // The block that it was met in says which side, not the box itself, nor its containing block.
        .{ "px('<div dir=rtl><div class=a dir=ltr></div></div>') + ' ' + px('<div><div class=a dir=rtl></div></div>')", "270,0 0,0" },
        .{ "px('<div dir=rtl style=\"position:relative\"><div dir=ltr><div class=a></div></div></div>') + ' ' + px('<div style=\"position:relative\"><div dir=rtl><div class=a></div></div></div>')", "0,0 270,0" },
        // What was inline stands before the text that comes after it, and after what comes before.
        .{ "px('<div dir=rtl><span class=a></span></div>') + ' ' + px('<div dir=rtl><span class=a></span>abc</div>')", "270,0 270,0" },
        .{ "px('<div dir=rtl>abc<span class=a></span></div>').split(',')[0] - Math.round(270 - 3 * ch)", "0" },
        // As wide as there is room from there on.
        .{ "globalThis.wide = markup => { H.innerHTML = markup; const r = document.querySelector('.w').getBoundingClientRect(); return [r.x, r.right].map(Math.round).join(); }; globalThis.words = 'abcd '.repeat(14); wide(`<div dir=rtl style=\"margin-left:100px;width:200px\"><div class=w style=\"position:absolute\">${words}</div></div>`)", "0,300" },
        .{ "wide(`<div dir=rtl style=\"margin-left:100px;width:200px;position:relative\"><div class=w style=\"position:absolute\">${words}</div></div>`)", "100,300" },
        .{ "wide(`<div style=\"position:relative\"><div dir=rtl style=\"width:200px\"><div class=w style=\"position:absolute\">${words}</div></div></div>`)", "0,200" },
    });
}

test "in a right-to-left block an absolutely positioned box without insets has its right edge where its first box would have it" {
    try helpers.onFreshThread(sides);
}

fn alone() !void {
    try check(&.{
        // What was inline, on a line that has nothing else: where text-align, the indent and the floats leave it.
        .{ "globalThis.px = markup => { H.innerHTML = markup; return [...H.querySelectorAll('.a')].map(e => { const r = e.getBoundingClientRect(); return Math.round(r.x) + ',' + Math.round(r.y); }).join(' '); }; ['left', 'center', 'right', 'end', 'justify'].map(a => px(`<div style=\"text-align:${a}\"><span class=a></span></div>`)).join(' ')", "0,0 150,0 300,0 300,0 0,0" },
        .{ "['left', 'center', 'right', 'end', 'justify'].map(a => px(`<div dir=rtl style=\"text-align:${a}\"><span class=a></span></div>`)).join(' ')", "-30,0 120,0 270,0 -30,0 270,0" },
        .{ "px('<div style=\"text-align:center\"><p>abc</p><span class=a></span></div>') + ' ' + px('<div style=\"text-align:center\"><span class=a></span><p>abc</p></div>')", "150,20 150,0" },
        .{ "px('<div style=\"text-align:center;padding-left:20px\"><span class=a></span></div>')", "160,0" },
        .{ "px('<div style=\"text-indent:40px\"><span class=a></span></div>') + ' ' + px('<div dir=rtl style=\"text-indent:40px\"><span class=a></span></div>')", "40,0 230,0" },
        .{ "['left', 'right'].map(f => ['', 'text-align:center'].map(a => px(`<div style=\"${a}\"><div style=\"float:${f};width:50px;height:50px\"></div><span class=a></span></div>`)).join(' ')).join(' ')", "50,0 175,0 0,0 125,0" },
        .{ "px('<div dir=rtl><div style=\"float:right;width:50px;height:50px\"></div><span class=a></span></div>')", "220,0" },
        .{ "px('<div style=\"text-align:center\"><div style=\"float:left;width:50px;height:50px\"></div><p>abc</p><span class=a></span></div>')", "175,20" },
        .{ "px('<div style=\"text-align:center\"><span class=a></span><span class=a></span></div>')", "150,0 150,0" },
        // A block does not follow them.
        .{ "px('<div style=\"text-align:center;text-indent:40px\"><div class=a></div></div>')", "0,0" },
        // It follows the alignment as that changes.
        .{ "H.innerHTML = '<div id=d><span class=a></span></div>'; const e = document.querySelector('.a'), x = () => Math.round(e.getBoundingClientRect().x), was = x(); d.style.textAlign = 'center'; const now = x(); d.dir = 'rtl'; d.style.textAlign = ''; [was, now, x()].join()", "0,150,270" },
    });
}

test "an absolutely positioned box that was inline, alone in its block, stands where text-align, the indent and the floats leave it" {
    try helpers.onFreshThread(alone);
}

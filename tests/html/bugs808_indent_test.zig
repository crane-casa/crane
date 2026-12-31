//! Which line `text-indent` moves, and what it adds to the width of a box from its text (CSS Text 3 8.1; GitHub #1091). The values are those of Chrome 159,
//! Firefox 161 and Safari 27.3; the static position after a block is that of Firefox, and the widths under a long negative indent
//! are those of Chrome 160, which are the text's: no box of its contents is narrower than its longest word (CSS Sizing 3 2.1).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// at(style, markup): where `#i` begins in a block of 300 px. size(style, markup): how large the box itself is. A `t` is 10 by 5 px in a line.
const script =
    \\document.head.innerHTML = '<style>*{margin:0;padding:0} body{font:16px/20px monospace;width:600px} i{font-style:normal} t{display:inline-block;width:10px;height:5px} .f{float:left;width:10px;height:5px}</style>';
    \\globalThis.f = v => Math.round(v * 100) / 100;
    \\globalThis.at = (style, markup) => { document.body.innerHTML = `<div id=o style="width:300px;${style}">${markup}</div>`; return f(document.getElementById('i').getBoundingClientRect().x - document.getElementById('o').getBoundingClientRect().x); };
    \\globalThis.size = (style, markup) => { document.body.innerHTML = `<div id=o style="${style}">${markup}</div>`; const r = document.getElementById('o').getBoundingClientRect(); return f(r.width) + 'x' + f(r.height); };
    \\globalThis.t = '<t></t>';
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

fn lines() !void {
    try check(&.{
        // The first line of the block, and not what comes after a block in it.
        .{ "['<p>a</p><i id=i>b</i>', '<i id=i>b</i><p>a</p>', '<p>a</p><i id=i>b</i><p>c</p>', '<p>a</p>x<br><i id=i>b</i>', '<p style=\"height:0\"></p><i id=i>b</i>'].map(m => at('text-indent:30px', m)).join()", "0,30,0,0,0" },
        // What is not in the flow is not before it.
        .{ "['<p style=\"display:none\">a</p><i id=i>b</i><p>c</p>', '<b class=f></b><i id=i>b</i><p>c</p>', '<p style=\"position:absolute\">x</p><i id=i>b</i><p>c</p>'].map(m => at('text-indent:30px', m)).join()", "30,40,30" },
        // Nor after a block in an inline box.
        .{ "['<span><p>a</p><i id=i>b</i></span>', '<span><i id=i>b</i><p>a</p></span>', 'x<span><p>a</p><i id=i>b</i></span>'].map(m => at('text-indent:30px', m)).join()", "0,30,0" },
        // So stands what would be on that line.
        .{ "['<span id=i style=\"position:absolute\">x</span>', '<span id=i style=\"position:absolute\">x</span><p>a</p>', '<p>a</p><span id=i style=\"position:absolute\">x</span>', '<p>a</p><span id=i style=\"position:absolute\">x</span>text', '<span><p>a</p><span id=i style=\"position:absolute\">x</span></span>'].map(m => at('text-indent:30px', m)).join()", "30,30,0,0,0" },
        // As the block before it comes and goes.
        .{ "const was = at('text-indent:30px', '<p id=p>a</p><i id=i>b</i><p>c</p>'), o = document.getElementById('o'), x = () => f(document.getElementById('i').getBoundingClientRect().x - o.getBoundingClientRect().x); document.getElementById('p').style.display = 'none'; const now = x(); document.getElementById('p').style.display = ''; const again = x(); document.getElementById('p').remove(); [was, now, again, x()].join()", "0,30,0,30" },
    });
}

test "an indent is of the first line of a block, not of the text after a block in it" {
    try helpers.onFreshThread(lines);
}

fn widths() !void {
    try check(&.{
        // (A picture behind an indent of less than nothing takes its own 10: Chrome 159, and CSS Sizing 3 2.1. In Firefox 162 and Safari 27.3 it takes none where it is hidden. A word that is hidden takes none in
        // the three. GitHub #2127, #2362.)
        .{ "['0', '30px', '-20px', '-99px', '10%', 'calc(10% + 7px)', 'max(10%, 7px)'].map(v => size('width:max-content;text-indent:' + v, t + t + t)).join(' ')", "30x20 60x20 10x20 10x20 30x40 37x40 37x20" },
        .{ "['0', '30px', '-20px', '-99px', '10%', 'calc(10% + 7px)'].map(v => size('width:min-content;text-indent:' + v, t + t + t)).join(' ')", "10x60 40x40 10x20 10x20 10x60 17x60" },
        .{ "['max-content', 'min-content'].map(w => ['x y', 'x' + t + ' y'].map(m => size('width:' + w + ';text-indent:-999px', m))).join(' ')", "0x20,10x20 0x20,10x20" },
        // One that hides a part leaves what is still to be seen, and one of more than nothing adds to it.
        .{ "['-10px', '-25px', '10px'].map(v => ['max-content', 'min-content'].map(w => size('width:' + w + ';text-indent:' + v, t + t + t))).join(' ')", "20x20,10x40 10x20,10x20 40x20,20x40" },
        .{ "['word-break:break-all', 'overflow-wrap:anywhere'].map(s => ['max-content', 'min-content'].map(w => size(s + ';width:' + w + ';text-indent:-9999px', 'two words'))).join(' ')", "0x20,0x20 0x20,0x20" },
        // The first line's alone.
        .{ "[t + '<br>' + t + t + t + t + t, t + t + '<br>' + t].map((m, k) => size('width:max-content;text-indent:' + [30, -5][k] + 'px', m)).join(' ')", "50x40 15x40" },
        .{ "size('width:max-content;text-indent:30px', '<p style=\"text-indent:0\">' + t + '</p>' + t)", "10x40" },
        // Nothing on a line has none.
        .{ "['', '<b style=\"position:absolute\">x</b>', '<b class=f></b>', '<b class=f></b>' + t].map(m => size('width:max-content;text-indent:30px', m)).join(' ')", "0x0 0x0 10x0 50x20" },
        // The boxes that are as wide as their text.
        .{ "['display:inline-block', 'float:left', 'position:absolute', 'width:fit-content'].map(s => size(s + ';text-indent:30px', t) + ' ' + size(s + ';text-indent:-9999px', 'Logo')).join(' ')", "40x20 0x20 40x20 0x20 40x20 0x20 40x20 0x20" },
    });
}

test "the indent of the first line is in the width of a box from its text" {
    try helpers.onFreshThread(widths);
}

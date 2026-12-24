//! Where a line breaks beside an inline-block, an image or another atomic inline (CSS Text 3 5.1: the `white-space` of the nearest box around
//! both sides decides), and how wide a box is that takes its width from its contents (CSS Sizing 3 2.2 and 5.1). The values are those of Chrome
//! 159, Firefox 161 and Safari 27.3, but where a case says so.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Of a block of 300 px whose letters are `ch` wide: places(markup): the line (from 0) that each `b` and `i` is on, and how far from the left; `b` is
/// 200 px wide, `i` 50. wide(markup): of each element with an id its width in letters, and its lines. A line is 20 px high.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} body{font:16px/20px monospace;width:300px} b,i,.b{display:inline-block} b,i{height:10px} b{width:200px} i{width:50px} .n{white-space:nowrap} .f{float:left} .m{width:min-content}</style>';
    \\document.body.innerHTML = '<div id=h></div>';
    \\const H = document.getElementById('h');
    \\H.innerHTML = '<span id=x>xxxxxxxxxx</span>';
    \\globalThis.ch = document.getElementById('x').getBoundingClientRect().width / 10;
    \\const f = v => Math.round(v * 10) / 10;
    \\globalThis.places = markup => { H.innerHTML = '<div>' + markup + '</div>'; return [...H.querySelectorAll('b,i')].map(e => { const r = e.getBoundingClientRect(); return Math.floor(r.y / 20) + ':' + f(r.x); }).join(' '); };
    \\globalThis.wide = markup => { H.innerHTML = markup; return [...H.querySelectorAll('[id]')].map(e => { const r = e.getBoundingClientRect(); return f(r.width / ch) + 'x' + Math.round(r.height / 20); }).join(' '); };
    \\globalThis.px = markup => { H.innerHTML = markup; return [...H.querySelectorAll('[id]')].map(e => { const r = e.getBoundingClientRect(); return f(r.width) + 'x' + Math.round(r.height / 20); }).join(' '); };
    \\globalThis.L = 'aaaaaaaa bbbbbbbb cccccccc dddddddd eeeeeeee';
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

fn breaks() !void {
    try check(&.{
        .{ "places('<b></b><b></b><i></i>')", "0:0 1:0 1:200" },
        .{ "places('<div class=n><b></b><b></b><i></i></div>')", "0:0 0:200 0:400" },
        .{ "places('<div class=n><b></b>\\n<b></b></div>') == '0:0 0:' + Math.round((200 + ch) * 10) / 10", "true" },
        .{ "places('<div style=\"white-space:pre\"><b></b><b></b></div>')", "0:0 0:200" },
        .{ "places('<div class=n><img width=200 height=10><i></i><img width=200 height=10><i></i></div>')", "0:200 0:450" },
        // In an inline element, which begins on the next line with what is in it.
        .{ "places('<span class=n><b></b><b></b><i></i></span>')", "0:0 0:200 0:400" },
        .{ "places('aa <span class=n><b></b><i></i><i></i></span>')", "1:0 1:200 1:250" },
        .{ "places('<b></b><span class=n><b></b><i></i></span>')", "0:0 1:0 1:200" },
        // The box around both sides says it, not the ones that each is in.
        .{ "places('<div class=n><b></b><span style=\"white-space:normal\"><b></b><i></i></span></div>')", "0:0 0:200 1:0" },
        .{ "places('<div class=n><b></b><span style=\"white-space:normal\"> <b></b> <i></i></span></div>').split(' ')[1]", "1:0" },
        // Beside text, too.
        .{ "places('<div class=n>' + 'a'.repeat(30) + '<i></i>aaaaa<i></i></div>').replace(/:[^ ]*/g, '')", "0 0" },
        .{ "places('a'.repeat(30) + '<i></i>aaaaa<i></i>').replace(/:[^ ]*/g, '')", "1 1" },
        .{ "places('<i></i>' + 'a'.repeat(28) + '<i></i>').replace(/:[^ ]*/g, '')", "0 2" },
        .{ "H.innerHTML = '<div><i></i><span id=t>' + 'a'.repeat(28) + '</span></div>'; const own = $ => document.getElementById($).getBoundingClientRect(); [own('t').x, own('t').y > 15].join()", "0,true" },
        .{ "H.innerHTML = '<div class=n><i></i><span id=t>' + 'a'.repeat(28) + '</span></div>'; [document.getElementById('t').getBoundingClientRect().x, document.getElementById('t').getBoundingClientRect().y < 15].join()", "50,true" },
        // The start of an inline element goes with what is in it.
        .{ "H.innerHTML = '<div><b></b><span id=s style=\"border-left:5px solid\"><b id=t></b></span></div>'; const s = document.getElementById('s').getClientRects(), t = document.getElementById('t').getBoundingClientRect(); [s.length, t.x, t.y > 15].join()", "1,5,true" },
        // A float does not end a word, and one that a line has room for changes nothing about what does not break.
        .{ "places('<div class=n><b></b><span class=f>x</span><b></b></div>') == '0:' + Math.round(ch * 10) / 10 + ' 0:' + Math.round((200 + ch) * 10) / 10", "true" },
    });
}

test "a line breaks beside an inline-block or an image where the box around both sides wraps" {
    try helpers.onFreshThread(breaks);
}

fn widths() !void {
    try check(&.{
        // What wraps in a box wraps in the box that is sized by it.
        .{ "px('<div class=f id=a><span class=b id=c>' + L + '</span></div>')", "300x2 300x2" },
        .{ "px('<div class=f id=a><div class=f id=c>' + L + '</div></div>')", "300x2 300x2" },
        .{ "px('<div class=b id=a><p><span class=b>' + L + '</span></p></div>')", "300x2" },
        .{ "wide('<div class=m id=a><span class=b id=c>' + L + '</span></div>')", "8x5 8x5" },
        .{ "wide('<div class=m id=a><div class=f id=c>' + L + '</div></div>').split(' ')[1]", "8x5" },
        .{ "wide('<div class=m id=a><span class=b><span class=b>' + L + '</span></span></div>')", "8x5" },
        .{ "wide('<div class=f id=a><span class=b id=c>aa bb</span></div>')", "5x1 5x1" },
        // Its own least and largest width with it.
        .{ "px('<div class=f id=a><span class=b id=c style=\"max-width:100px\">' + L + '</span></div>')", "100x5 100x5" },
        .{ "px('<div class=m id=a><span class=b id=c style=\"min-width:120px\">a b</span></div>')", "120x1 120x1" },
        .{ "px('<div class=m id=a><span class=b id=c style=\"width:120px\">a b</span></div>')", "120x1 120x1" },
        .{ "wide('<div class=f id=a><span class=b id=c style=\"max-width:50%\">aa bb</span></div>').split(' ')[0]", "5x2" },
        // As those that are of its contents: `min-width: min-content` goes before a `max-width`.
        .{ "px('<div class=f id=a><p id=c style=\"min-width:min-content;max-width:10px\"><i></i><i></i></p></div>')", "50x2 50x2" },
        .{ "px('<div class=f id=a><p id=c style=\"width:10px;min-width:max-content\"><i></i><i></i></p></div>')", "100x1 100x1" },
        .{ "['max-width:max-content', 'max-width:min-content', 'max-width:fit-content', 'width:10px;min-width:min-content', 'width:10px;min-width:fit-content', 'width:290px;max-width:max-content;padding:0 5px'].map(s => px(`<p id=c style=\"${s}\"><i></i><i></i></p>`)).join(' ')", "100x1 50x2 100x1 50x2 100x1 110x1" },
        // A table is no narrower than its contents, whatever it says.
        .{ "['max-width:10px', 'width:10px', 'width:80px;max-width:10px', 'width:80px'].map(s => px(`<div class=f id=a><table id=c style=\"${s};border-spacing:0\"><td style=\"padding:0\"><i></i></table></div>`)).join(' ')", "50x1 50x1 50x1 50x1 50x1 50x1 80x1 80x1" },
        // What stays on one line counts as one, without the space that ends it.
        .{ "wide('<div class=\"m n\" id=a>' + L + '</div>')", "44x1" },
        .{ "wide('<div class=\"m n\" id=a>aa bb </div>')", "5x1" },
        .{ "wide('<div class=m id=a>x <span class=n>aa bb cc</span> y</div>')", "8x3" },
        .{ "wide('<div class=m id=a style=\"white-space:pre\">aa bb\\ncc</div>')", "5x2" },
        .{ "wide('<div class=m id=a style=\"white-space:pre-wrap\">aa bbb\\ncc</div>')", "3x3" },
        .{ "px('<div class=\"m n\" id=a><i></i><i></i></div>')", "100x1" },
        .{ "px('<div class=\"f n\" id=a><b></b><b></b></div>')", "400x1" },
        .{ "px('<div class=m id=a><i></i><i></i></div>')", "50x2" },
        .{ "px('<div class=f id=a><b></b><b></b></div>')", "300x2" },
        .{ "wide('<div class=\"m n\" id=a>aaa<i></i>bbbb</div>') == (Math.round((7 + 50 / ch) * 10) / 10) + 'x1'", "true" },
        .{ "px('<div class=m id=a>aaa<i></i>bbbb</div>')", "50x3" },
    });
}

test "a box that is sized by its contents is as narrow as they can be, those of an inline-block and a float in it too" {
    try helpers.onFreshThread(widths);
}

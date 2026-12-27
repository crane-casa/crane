//! What stands beside what on a line: an inline-block on its last line (CSS 2.1 10.8.1; GitHub #1058), a field and a button on their text, which is in
//! the middle of them (HTML 15.5.3 "button layout", 15.5.6; GitHub #1029), and a button made with <input>, which is as large as its label
//! (15.5.12; GitHub #1049). The values are those of Chrome 159, Firefox 161 and Safari 27.3 but for the fonts' own, and for the part of a px that a baseline
//! is down: Safari's (GitHub #1664).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// at(markup): of `#c`, beside an empty inline-block that stands on the line's baseline: its height, how far under its top the baseline is,
/// and the line's height. A line of text is 20 px high here, and the letters are in the middle of it: 14.85 px above their baseline and 3.77 px below it,
/// so that the baseline is 15.54 px down (CSS 2 10.8.1), as in Safari 27.3. Chrome 160 has whole px, 15, and Firefox 162 has 15.5.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} body{font:16px/20px monospace} #h{position:absolute;left:0;top:0;white-space:nowrap} i{display:inline-block;width:0;height:0} .b{display:inline-block} button,input,select,textarea{font:16px/20px monospace;padding:0;border:0}</style>';
    \\document.body.innerHTML = '<div id=h></div>';
    \\const H = document.getElementById('h'), f = v => Math.round(v * 100) / 100;
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.put = markup => { H.innerHTML = '<i id=b></i>' + markup; return $('c'); };
    \\globalThis.at = markup => { const r = put(markup).getBoundingClientRect(); return [f(r.height), f($('b').getBoundingClientRect().bottom - r.top), f(H.getBoundingClientRect().height)].join(); };
    \\globalThis.r = e => { const b = e.getBoundingClientRect(); return [b.x, b.y, b.width, b.height].map(f).join(); };
    \\globalThis.within = markup => { put(markup); const o = $('c').getBoundingClientRect(); return [f(o.width) + 'x' + f(o.height), ...[...document.querySelectorAll('#c *')].map(e => { const q = e.getBoundingClientRect(); return [q.x - o.x, q.y - o.y, q.width, q.height].map(f).join(); })].join(' | '); };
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

fn lastLines() !void {
    try check(&.{
        .{ "at('<span class=b id=c>a<br>b</span>')", "40,35.54,40" },
        .{ "at('<span class=b id=c>a<br>b<br>c</span>')", "60,55.54,60" },
        .{ "at('<span class=b id=c style=\"height:80px\">a<br>b</span>')", "80,35.54,80" },
        .{ "at('<span class=b id=c>a<br></span>')", "20,15.54,20" },
        .{ "at('<div class=b id=c style=\"white-space:pre\">a\\n\\n</div>')", "40,35.54,40" },
        // Of its blocks', the last that has a line, in what is in it too.
        .{ "at('<div class=b id=c><p>a</p><p>b</p></div>')", "40,35.54,40" },
        .{ "at('<div class=b id=c><p>a</p><p>b<br>c</p></div>')", "60,55.54,60" },
        .{ "at('<div class=b id=c><p>a</p><p style=\"height:30px\"></p></div>')", "50,15.54,50" },
        .{ "at('<div class=b id=c><p>a</p><div class=b>b<br>c</div></div>')", "60,55.54,60" },
        .{ "at('<div class=b id=c>a<br><div class=b>b<br>c</div><br>d</div>')", "80,75.54,80" },
        .{ "at('<div class=b id=c><b>a<p>b</p>c</b></div>')", "60,55.54,60" },
        // Not of what is out of the flow.
        .{ "at('<div class=b id=c><p>a</p><p style=\"float:left\">b</p></div>')", "40,15.54,40" },
        .{ "at('<div class=b id=c><p>a</p><p style=\"position:absolute\">b</p></div>')", "20,15.54,20" },
        // Its bottom edge where it scrolls, or says that nothing in it matters outside.
        .{ "at('<div class=b id=c style=\"overflow:hidden\">a<br>b</div>')", "40,40,44.46" },
        .{ "at('<div class=b id=c style=\"overflow:clip\">a<br>b</div>')", "40,35.54,40" },
        .{ "at('<div class=b id=c style=\"contain:layout\">a<br>b</div>')", "40,40,44.46" },
        // A flex and a grid container have their first one, and what is in them with them.
        .{ "at('<div style=\"display:inline-flex;flex-direction:column\" id=c><p>a</p><p>b</p></div>')", "40,15.54,40" },
        .{ "at('<div style=\"display:inline-grid\" id=c><p>a<br>c</p><p>b</p></div>')", "60,15.54,60" },
        .{ "at('<div class=b id=c><p>a</p><div style=\"display:flex;flex-direction:column\"><p>b</p><p>c</p></div></div>')", "60,35.54,60" },
        // A table's lines are none of an inline-block's, which stands on its bottom edge then.
        .{ "at('<div class=b id=c><div style=\"display:table-cell\">a<br>b</div></div>')", "40,40,44.46" },
        .{ "at('<div class=b id=c><div style=\"display:table\"><p style=\"display:table-row\"><b style=\"display:table-cell\">a<br>b</b></p></div></div>')", "40,40,44.46" },
        .{ "at('<div class=b id=c><p>x</p><div><div style=\"display:table-cell\">a<br>b</div></div></div>')", "60,15.54,60" },
        // The other of the two where `baseline-source` names it (CSS Inline 3 4.2.1; Chrome and Firefox), whatever `overflow` says.
        .{ "['', ';overflow:hidden'].map(s => at(`<div class=b id=c style=\"baseline-source:first${s}\"><p>a</p><p>b<br>c</p></div>`)).join(' ')", "60,15.54,60 60,15.54,60" },
        .{ "['display:inline-block;overflow:hidden', 'display:inline-flex;flex-direction:column', 'display:inline-grid'].map(s => at(`<div id=c style=\"${s};baseline-source:last\"><p>a</p><p>b<br>c</p></div>`)).join(' ')", "60,55.54,60 60,55.54,60 60,55.54,60" },
        // One that becomes the other.
        .{ "const c = put('<div class=b id=c><p>a</p><p>b</p></div>'); const line = () => f($('b').getBoundingClientRect().bottom - c.getBoundingClientRect().top); const was = line(); c.style.display = 'inline-grid'; const now = line(); c.style.display = ''; [was, now, line()].join()", "35.54,15.54,35.54" },
    });
}

test "an inline-block stands on its last line, a flex or a grid container on its first" {
    try helpers.onFreshThread(lastLines);
}

fn fields() !void {
    try check(&.{
        // Its text in the middle, with a value or none, whatever room there is.
        .{ "['', 'value=abc', 'placeholder=abc', 'type=password value=a', 'type=search', 'type=number value=1', 'type=date'].map(a => at(`<input id=c ${a} style=\"height:100px\">`)).join(' ')", "100,55.54,100 100,55.54,100 100,55.54,100 100,55.54,100 100,55.54,100 100,55.54,100 100,55.54,100" },
        .{ "at('<input id=c>')", "20,15.54,20" },
        .{ "at('<input id=c style=\"height:8px\">')", "8,9.54,20" },
        // Its letters are in the middle where the field is said to be higher than its line, and its line where it is not, or where that is only the least that it is.
        .{ "['20px', '21px', '22px', 'calc(10px + 1em)'].map(h => at(`<input id=c style=\"height:${h}\">`)).join(' ')", "20,15.54,20 21,16.04,21 22,16.54,22 26,18.54,26" },
        // (Of no height a half is none: the field is as high as its line, which Chrome takes from it for any percentage.)
        .{ "['100px', 'auto'].map(h => at(`<span class=b style=\"height:${h}\"><input id=c style=\"height:50%\"></span>`)).join(' ')", "50,30.54,100 20,15.54,20" },
        .{ "['min-height:100px', 'max-height:8px', 'height:40px;line-height:40px', 'height:40px;line-height:30px', 'height:100px;padding:10px 0;box-sizing:border-box'].map(s => at(`<input id=c style=\"${s}\">`)).join(' ')", "100,55.54,100 8,9.54,20 40,25.54,40 40,25.54,40 100,55.54,100" },
        .{ "at('<input id=c style=\"height:50px;padding:10px 0 30px;border:3px solid;box-sizing:content-box\">')", "96,43.54,96" },
        .{ "at('<input id=c style=\"height:100px;margin:5px 0 9px\">')", "100,55.54,114" },
        .{ "at('<input id=c style=\"height:100px;overflow:hidden\">')", "100,55.54,100" },
        .{ "at('<select id=c style=\"height:100px\"><option>a</select>')", "100,55.54,100" },
        .{ "at('<select id=c style=\"height:100px\"></select>')", "100,55.54,100" },
        // A drop-down box that is lower than what it says has that at its top.
        .{ "['auto', '8px', '20px', '22px'].map(h => at(`<select id=c style=\"height:${h}\"><option>a</select>`)).join(' ')", "21,16.04,21 8,16.04,20.5 20,16.04,20.5 22,16.54,22" },
        .{ "['auto', '8px', '20px', '22px'].map(h => at(`<select id=c style=\"appearance:none;height:${h}\"><option>a</select>`)).join(' ')", "20,15.54,20 8,15.54,20 20,15.54,20 22,16.54,22" },
        // A file's text is at its top, in a button that has its own edge; a text area, a slider and a picture stand on their bottom edge.
        .{ "at('<input type=file id=c style=\"height:100px\">')", "100,18.04,100" },
        .{ "at('<textarea id=c style=\"height:100px;margin-bottom:9px\">a</textarea>')", "100,109,113.46" },
        .{ "at('<input type=range id=c style=\"height:100px\">')", "100,100,104.46" },
        // A box to tick stands on its own edge, whatever its margins are.
        .{ "at('<input type=checkbox id=c style=\"height:40px;margin:5px 0 9px\">')", "40,40,54" },
        .{ "at('<input type=radio id=c style=\"height:40px;margin:5px 0 9px\">')", "40,40,54" },
        // One that the page draws on its margin edge, as a picture.
        .{ "['checkbox', 'radio'].map(t => at(`<input type=${t} id=c style=\"height:40px;margin:5px 0 9px;appearance:none\">`)).join(' ')", "40,49,58.46 40,49,58.46" },
        // A control and a picture are on the line in what would be a part of a table (CSS Tables 3 2.1; Safari and Chrome leave out some).
        .{ "['<input type=button value=a', '<input', '<input type=file', '<img src=\"data:,\" width=9 height=9'].map(e => ['table-row', 'table-cell', 'table-caption', 'table-column'].map(d => { H.innerHTML = `${e} style=\"display:${d}\">${e} style=\"display:${d}\">`; const [a, b] = H.children; return a.getBoundingClientRect().y === b.getBoundingClientRect().y && a.getBoundingClientRect().x < b.getBoundingClientRect().x; }).join()).join(' ')", "true,true,true,true true,true,true,true true,true,true,true true,true,true,true" },
    });
}

test "a field stands on its text, which is in the middle of it" {
    try helpers.onFreshThread(fields);
}

fn buttons() !void {
    try check(&.{
        .{ "at('<button id=c style=\"height:100px\">a</button>')", "100,55.54,100" },
        .{ "at('<button id=c style=\"height:100px\">a<br>b</button>')", "100,65.54,100" },
        .{ "at('<button id=c style=\"height:100px\"><p>a</p><p>b</p></button>')", "100,65.54,100" },
        .{ "at('<button id=c style=\"min-height:100px;padding:10px 0 30px\">a</button>')", "100,45.54,100" },
        .{ "at('<button id=c style=\"height:100px;overflow:hidden\">a</button>')", "100,55.54,100" },
        .{ "at('<button id=c style=\"height:10px\">a</button>')", "10,15.54,20" },
        // An empty one, or one of a picture alone in a block, stands on its content box's edge.
        .{ "at('<button id=c style=\"height:100px;padding:0 0 10px\"></button>')", "100,90,100" },
        .{ "at('<button id=c style=\"height:100px\"><p style=\"height:30px\"></p></button>')", "100,100,104.46" },
        // One that is a flex or a grid container puts its contents where that says.
        .{ "at('<button id=c style=\"height:100px;display:inline-flex\"><p>a</p></button>')", "100,15.54,100" },
        .{ "within('<button id=c style=\"height:100px;display:flex;align-items:flex-start\"><p>a</p></button>').split(' | ')[1].split(',')[1]", "0" },
        // What is in it, all of it together.
        .{ "within('<button id=c style=\"height:100px;padding:10px 0 30px\"><p style=\"height:10px;width:30px\"></p><p style=\"height:16px;width:20px\"></p></button>')", "30x100 | 0,27,30,10 | 0,37,20,16" },
        .{ "within('<button id=c style=\"height:100px;width:100px;display:block\"><p style=\"height:50%;width:10px\"></p></button>')", "100x100 | 0,25,10,50" },
        .{ "within('<button id=c style=\"height:100px;width:100px;position:relative\"><p style=\"position:absolute;width:10px;height:10px\"></p><p style=\"position:absolute;top:0;left:3px;width:10px;height:10px\"></p>x</button>')", "100x100 | 0,40,10,10 | 3,0,10,10" },
        .{ "within('<button id=c style=\"height:20px\"><p style=\"height:60px;width:30px\"></p></button>')", "30x20 | 0,0,30,60" },
        // It moves with the room that there is, and with what comes into it.
        .{ "put('<button id=c style=\"height:100px\"><b id=t>a</b></button>'); const y = () => $('t').getBoundingClientRect().y - $('c').getBoundingClientRect().y, first = y(), c = $('c'); c.style.height = '60px'; const lower = y() - first; c.append(document.createElement('br'), 'b'); const two = y() - first; c.lastChild.data = ''; [lower, two].join()", "-20,-30" },
        // A point over it is over what is there.
        .{ "put('<button id=c style=\"height:100px;width:50px\"><p id=t style=\"height:10px\"></p></button>'); [44, 46, 54, 56].map(y => document.elementFromPoint(5, y).id).join()", "c,t,t,c" },
        // display: inline has no effect on it.
        .{ "at('<button id=c style=\"height:100px;display:inline\">a</button>')", "100,55.54,100" },
    });
}

test "a button's contents are in the middle of it, and it stands on their last line" {
    try helpers.onFreshThread(buttons);
}

fn labels() !void {
    try check(&.{
        .{ "const width = text => { const s = document.createElement('span'); s.style.whiteSpace = 'pre'; s.textContent = text; H.append(s); const w = s.getBoundingClientRect().width; s.remove(); return w; }; globalThis.wide = (markup, text) => { put(markup); const c = $('c').getBoundingClientRect(), wanted = width(text); return Math.abs(c.width - wanted) < 0.05 ? 'ok ' + f(c.height) : f(c.width) + ' not ' + f(wanted); }; wide('<input type=submit id=c value=\"Send the form\">', 'Send the form')", "ok 20" },
        .{ "[wide('<input type=button id=c value=\"abc   def\">', 'abc   def'), wide('<input type=RESET id=c value=abc>', 'abc'), wide('<input type=submit id=c>', 'Submit'), wide('<input type=reset id=c>', 'Reset'), wide('<input type=button id=c>', ''), wide('<input type=submit id=c value=\"\">', '')].join()", "ok 20,ok 20,ok 20,ok 20,ok 20,ok 20" },
        // On its lines, never broken; in the middle.
        .{ "at('<input type=button id=c value=\"abc\">')", "20,15.54,20" },
        .{ "at('<input type=button id=c value=\"abc&#10;def\">')", "40,35.54,40" },
        .{ "at('<input type=button id=c value=\"abc def\" style=\"width:30px\">')", "20,15.54,20" },
        .{ "at('<input type=button id=c value=\"abc\" style=\"height:100px\">')", "100,55.54,100" },
        .{ "at('<input type=button id=c style=\"height:100px\">')", "100,55.54,100" },
        .{ "at('<input type=button id=c value=\"abc\" style=\"height:100px;display:inline-flex\">')", "100,55.54,100" },
        // Another label, another type.
        .{ "put('<input type=button id=c value=a>'); const c = $('c'), w = () => c.getBoundingClientRect().width, one = w(); c.value = 'abcd'; const four = w() / one; c.setAttribute('value', 'ab'); const two = w() / one; c.type = 'reset'; c.removeAttribute('value'); [four, two, w() / one].map(f).join()", "4,2,5" },
        // A point over it hits it.
        .{ "put('<input type=submit id=c>'); const box = $('c').getBoundingClientRect(); document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2).id", "c" },
        // The page of the issue.
        .{ "H.innerHTML = '<style>.q input,.q button,.q select{width:120px;height:30px;padding:0;border:0;font:14px monospace}</style><form class=q id=q style=\"position:absolute;left:140px;top:200px\"><input id=a><button id=b1>send</button><input id=a2 value=x><select id=s1><option>x</select><input type=submit id=s2></form>'; ['a', 'b1', 'a2', 's1', 's2'].map(id => r($(id))).join(' ') + ' ' + f($('q').getBoundingClientRect().height)", "140,200,120,30 260,200,120,30 380,200,120,30 500,200,120,30 620,200,120,30 30" },
    });
}

test "a button made with <input> is as large as its label, and stands beside a field and another button" {
    try helpers.onFreshThread(labels);
}

//! What is in the top layer is above the page, whoever asks what is at a point (CSS Position 4 3; GitHub #1048). The values are those of Chrome
//! 159, Firefox 161 and Safari 27.3; where a box has no insets, and what its offsetParent is, those of Chrome alone, which are the text's.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// show(markup, rules): the page, without what the one before left open. at(x, y): what is there, the topmost first.
const script =
    \\document.head.innerHTML = '<style>*{margin:0} body{font:16px/20px monospace;width:600px} .p{margin:0;border:0;padding:0;left:0;top:0;right:auto;bottom:auto;width:50px;height:50px} .d{margin:0;border:0;padding:0;left:100px;top:100px;width:50px;height:50px}</style><style id=st></style>';
    \\globalThis.$ = id => document.getElementById(id);
    \\globalThis.show = (markup, rules = '') => { for (const d of document.querySelectorAll('dialog')) d.close(); $('st').textContent = rules; document.body.innerHTML = markup; scrollTo(0, 0); };
    \\globalThis.at = (x, y) => { const all = document.elementsFromPoint(x, y), one = document.elementFromPoint(x, y); return (one === all[0] ? '' : 'another ') + all.map(e => e.id || e.localName).join('>'); };
    \\globalThis.box = id => { const r = $(id).getBoundingClientRect(); return [r.x, r.y, r.width, r.height].map(v => Math.round(v * 100) / 100).join(); };
    \\globalThis.cover = '<div id=cover style="position:absolute;left:0;top:0;width:400px;height:400px;z-index:99"></div>';
    \\globalThis.pop = (id, style = '', inside = '') => `<div id=${id} class=p popover=manual style="${style}">${inside}</div>`;
    \\globalThis.dialog = (id, style = '', inside = '') => `<dialog id=${id} class=d style="${style}">${inside}</dialog>`;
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
        // Each in a scope of its own.
        const scoped = try std.fmt.allocPrint(testing.allocator, "(0, eval)({f})", .{std.json.fmt(source, .{})});
        defer testing.allocator.free(scoped);
        const got = try page.evaluate(scoped);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, expected, got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ source, expected, got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

fn above() !void {
    try check(&.{
        // Above what has a z-index, while it shows.
        .{ "show(cover + pop('p')); const was = at(5, 5); $('p').showPopover(); const now = at(5, 5); $('p').hidePopover(); [was, now, at(5, 5)].join(' ')", "cover>html p>cover>html cover>html" },
        // In the order of the top layer: the last to come is above, whatever comes later in the tree or has a z-index.
        .{ "show(cover + pop('p', 'z-index:9') + pop('q')); $('p').showPopover(); $('q').showPopover(); const one = at(5, 5); $('p').hidePopover(); $('p').showPopover(); [one, at(5, 5)].join(' ')", "q>p>cover>html p>q>cover>html" },
        .{ "show(pop('p') + dialog('d', 'left:0;top:0')); $('p').showPopover(); $('d').showModal(); const one = at(5, 5); $('p').hidePopover(); $('p').showPopover(); [one, at(5, 5), at(300, 300)].join(' ')", "d>html d>html d>html" },
        .{ "show(dialog('d', '', pop('p', 'left:100px;top:100px'))); $('d').showModal(); $('p').showPopover(); at(110, 110)", "p>d>html" },
        // Of two modal dialogs the last one's backdrop is above the first.
        .{ "show(cover + dialog('d') + dialog('e', 'left:120px')); $('d').showModal(); $('e').showModal(); const one = [at(110, 110), at(130, 110), at(5, 5)].join(' '); $('e').close(); [one, at(110, 110), at(5, 5)].join(' ')", "e>html e>html e>html d>html d>html" },
        // One that is no modal dialog is in the page.
        .{ "show(cover + dialog('d', 'position:fixed')); $('d').show(); at(110, 110)", "cover>d>html" },
        // What is in one is there with it: a fixed box too, and one that is a popover of its own.
        .{ "show(cover + pop('p', 'left:30px', '<i id=f style=\"position:fixed;left:0;top:0;width:9px;height:9px\"></i>')); $('p').showPopover(); [box('f'), at(5, 5)].join(' ')", "0,0,9,9 f>cover>html" },
        .{ "show(cover + pop('p', 'overflow:hidden;width:20px;height:20px', pop('q', 'left:30px'))); $('p').showPopover(); $('q').showPopover(); [at(5, 5), at(35, 5), box('q')].join(' ')", "p>cover>html q>cover>html 30,0,50,50" },
        // It goes with its style, and comes with it.
        .{ "show(cover + pop('p')); $('p').showPopover(); $('p').style.display = 'none'; const one = at(5, 5); $('p').style.display = ''; const two = at(5, 5); $('p').remove(); [one, two, at(5, 5)].join(' ')", "cover>html p>cover>html cover>html" },
        // A text in it is found there.
        .{ "show(cover + pop('p', '', 'menu')); $('p').showPopover(); const c = document.caretPositionFromPoint(5, 5); c.offsetNode.data", "menu" },
    });
}

test "a popover, a modal dialog and what is in them are above the page, and above each other in the order that they came" {
    try helpers.onFreshThread(above);
}

fn around() !void {
    try check(&.{
        // Nothing around it clips it, holds it or scrolls it.
        .{ "show('<div style=\"overflow:hidden;width:10px;height:10px;position:relative\">' + pop('p', 'left:100px') + '</div>'); $('p').showPopover(); [box('p'), at(110, 5)].join(' ')", "100,0,50,50 p>body>html" },
        .{ "['transform:translate(50px,60px)', 'contain:paint;position:absolute;left:70px;top:70px', 'position:fixed;left:7px;top:7px'].map(s => { show(`<div style=\"${s};width:10px;height:10px\">` + pop('p', 'left:100px') + '</div>'); $('p').showPopover(); return box('p') + ' ' + at(110, 5).split('>')[0]; }).join(' ')", "100,0,50,50 p 100,0,50,50 p 100,0,50,50 p" },
        .{ "show('<div id=c style=\"overflow:auto;width:100px;height:100px\"><p style=\"height:500px\"></p>' + pop('p', 'left:200px') + '</div>'); $('p').showPopover(); $('c').scrollTop = 200; [box('p'), at(210, 5).split('>')[0], $('c').scrollHeight].join(' ')", "200,0,50,50 p 500" },
        // `position: absolute` is in the page's own block, not in the box around it: it scrolls with the page, which scrolls to it.
        .{ "globalThis.tall = '<p style=\"height:3000px\"></p>'; show(tall + '<div style=\"position:relative;margin-left:50px\">' + pop('p', 'position:absolute;left:20px;top:300px') + '</div>'); $('p').showPopover(); const one = box('p'); scrollTo(0, 100); [one, box('p'), at(25, 205).split('>')[0]].join(' ')", "20,300,50,50 20,200,50,50 p" },
        .{ "show('<div id=c style=\"position:relative;overflow:hidden;width:100px;height:100px\">' + pop('p', 'position:absolute;top:5000px') + '</div>'); $('p').showPopover(); const one = [document.documentElement.scrollHeight, $('c').scrollHeight]; $('p').style.position = 'fixed'; [...one, document.documentElement.scrollHeight === innerHeight].join()", "5050,100,true" },
        .{ "show('<div style=\"position:fixed;left:5px;top:5px;width:90px;height:90px\">' + pop('p', 'position:absolute;top:40px') + '</div>' + tall); $('p').showPopover(); scrollTo(0, 30); [box('p'), at(1, 11).split('>')[0]].join(' ')", "0,10,50,50 p" },
        .{ "show('<div style=\"position:relative;width:100px;height:100px\">' + pop('p', 'position:absolute;width:50%;height:50%') + '</div>'); $('p').showPopover(); const r = $('p').getBoundingClientRect(); [r.width * 2 === document.documentElement.clientWidth, r.height * 2 === innerHeight].join()", "true,true" },
        // What is absolutely positioned in it is in it.
        .{ "show(pop('p', 'left:30px;top:40px', '<i id=f style=\"position:absolute;left:5px;top:6px;width:9px;height:9px\"></i>')); $('p').showPopover(); box('f')", "35,46,9,9" },
        // It moves nothing in the page.
        .{ "show('<p>one</p>' + pop('p') + '<p id=two>two</p>'); const was = box('two'); $('p').showPopover(); was === box('two')", "true" },
        // Without insets it stands at zero from the block that holds it (CSS Position 4 3.1).
        .{ "['fixed', 'absolute'].map(s => { show('<p style=\"height:70px\"></p><div style=\"margin-left:50px;position:relative\">abc' + pop('p', `position:${s};left:auto;top:auto`) + '</div>'); $('p').showPopover(); return box('p'); }).join(' ')", "0,0,50,50 0,0,50,50" },
        .{ "show('<div dir=rtl>abc' + pop('p', 'left:auto;top:auto') + '</div>'); $('p').showPopover(); const one = box('p'); document.documentElement.dir = 'rtl'; const r = $('p').getBoundingClientRect(); const two = [document.documentElement.clientWidth - r.right, r.y].join(); document.documentElement.dir = ''; [one, two].join(' ')", "0,0,50,50 0,0" },
        // Its offsetParent is what it is placed in: none.
        .{ "['fixed', 'absolute'].map(s => { show('<div style=\"position:relative;transform:translate(0);margin:50px\">' + pop('p', `position:${s};left:20px;top:30px`) + '</div>'); $('p').showPopover(); return [$('p').offsetParent, $('p').offsetLeft, $('p').offsetTop].join(); }).join(' ')", ",20,30 ,20,30" },
        // With no box around it, or one that is not seen, it is not there either; `contents` makes it a box.
        .{ "['display:none', 'visibility:hidden'].map(s => { show(`<div style=\"${s}\">` + pop('p') + '</div>'); $('p').showPopover(); return box('p') + ' ' + at(5, 5); }).join(' ')", "0,0,0,0 html 0,0,50,50 html" },
        .{ "show(pop('p', 'display:contents')); $('p').showPopover(); [box('p'), at(5, 5)].join(' ')", "0,0,50,50 p>html" },
        .{ "show('ab<span id=p class=p popover>m</span>cd'); $('p').showPopover(); [box('p'), at(5, 5).split('>')[0]].join(' ')", "0,0,50,50 p" },
    });
}

test "nothing around a box in the top layer clips it, holds it or scrolls it" {
    try helpers.onFreshThread(around);
}

fn backdrops() !void {
    try check(&.{
        // It is the dialog's, and as large as the viewport, or as its style has it.
        .{ "show(cover + dialog('d')); $('d').showModal(); const c = getComputedStyle($('d'), '::backdrop'); [at(5, 5), at(500, 300), c.position, c.width === document.documentElement.clientWidth + 'px', c.top].join(' ')", "d>html d>html fixed true 0px" },
        .{ "show(cover + dialog('d'), '#d::backdrop { inset: auto; left: 0; top: 0; width: 20px; height: 20px }'); $('d').showModal(); [at(5, 5), at(30, 30), getComputedStyle($('d'), '::backdrop').width].join(' ')", "d>html html 20px" },
        .{ "show(cover + tall + dialog('d'), '#d::backdrop { position: absolute; inset: auto; top: 50px; left: 0; width: 20px; height: 20px }'); $('d').showModal(); scrollTo(0, 40); const all = [at(5, 5), at(5, 15), at(5, 45)].join(' '); $('d').close(); scrollTo(0, 0); all", "html d>html html" },
        .{ "show(cover + dialog('d'), '#d::backdrop { display: none }'); $('d').showModal(); const one = at(5, 5); $('st').textContent = ''; const two = at(5, 5); $('st').textContent = '#d::backdrop { inset: 0 0 0 300px }'; [one, two, at(5, 5), at(305, 5)].join(' ')", "html d>html html d>html" },
        // A popover's is there, and no pointer hits it.
        .{ "show(cover + pop('p'), '#p::backdrop { pointer-events: auto !important }'); $('p').showPopover(); [at(200, 200), getComputedStyle($('p'), '::backdrop').width === document.documentElement.clientWidth + 'px'].join(' ')", "cover>html true" },
        // What is in the dialog is not moved by it, nor does the dialog scroll to it.
        .{ "show(dialog('d', '', '<b id=t>x</b>')); $('d').show(); const was = box('t'); $('d').close(); $('d').showModal(); [was === box('t'), $('d').scrollWidth, $('d').scrollHeight].join()", "true,50,50" },
    });
}

test "a ::backdrop is a box, where its style puts it, below its element and above everything before it" {
    try helpers.onFreshThread(backdrops);
}

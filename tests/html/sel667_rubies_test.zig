//! Rubies in Ahem at 10 px, whose notes are half as large (CSS Ruby 1; html_layout/ruby.zig). Each number is worked out from the text; the pictures of css/css-ruby are the picture's own gate.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn stand() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.cssText = 'margin: 0; font: 10px/20px Ahem';
        \\globalThis.said = [];
        \\const put = (html) => { document.body.innerHTML = `<div id=d>${html}</div>`; const at = d.getBoundingClientRect();
        \\  said.push([...d.querySelectorAll('[id]')].map((one) => { const r = one.getBoundingClientRect(); return one.id + '=' + [r.x - at.x, r.y - at.y, r.width, r.height].join(); }).join(' ') + ' ' + at.height); };
        \\// The note is over the middle of its base, right on it, and as wide as that, with its letters apart in it (4.2: "space-around").
        \\put('<ruby id=r>AAAA<rt id=n>b</rt></ruby>');
        \\// A base with nothing in it is there, as wide as its column, and white space behind the note is none (2.2).
        \\put('<ruby><rb id=b></rb><rt id=n>bb</rt> </ruby>');
        \\put('<ruby><rb></rb><rt id=n><div id=i style="width: 40px">bb</div></rt>\n</ruby>');
        \\// The text of a paragraph is indented, and what is over a base is none.
        \\put('<div style="text-indent: 30px"><ruby>AA<rt><span id=s style="display: inline-block">b</span></rt></ruby></div>');
        \\// A line ends beside a ruby as beside its base (3.4.1): not behind an opening bracket, nor before a closing one.
        \\put('<div style="width: 20px">\u3042\uFF08<ruby>\u3079<rt>r</rt></ruby>\u304B</div>');
        \\put('<div style="width: 20px">\u3042<ruby>\u3079<rt>r</rt></ruby>\uFF09\u304B</div>');
        \\put('<div style="width: 20px">\u3042<ruby>\u3079<rt>r</rt></ruby>\u304B</div>');
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\r=0,5,40,10 n=0,0,40,5 20
        \\b=0,5,10,10 n=0,0,10,5 20
        \\n=0,0,40,5 i=0,0,40,5 20
        \\s=37.5,0,5,5 20
        \\ 60
        \\ 60
        \\ 40
    , said);
}

test "a note stands over the middle of its base, whatever is in that, and a line ends beside the two as beside the base" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(stand);
}

/// Where the notes of two rubies are, beside a letter between them that both may be over: `[left end, right end]` of each, and of the letter.
fn standBesideAnother() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.cssText = 'margin: 0; font: 20px/40px Ahem';
        \\globalThis.said = [];
        \\const put = (html) => { document.body.innerHTML = html;
        \\  said.push([...document.querySelectorAll('rt, span')].map((one) => { const r = one.getBoundingClientRect(); return [r.left, r.right].join('-'); }).join(' ')); };
        \\// Each note is 20 px wider than its base, and may go over 5 px of a letter at either end of it.
        \\for (const size of [15, 10, 7, 4]) put(`<ruby>x<rt>aaaa</rt></ruby><span style="font-size: ${size}px">c</span><ruby>x<rt>bbbb</rt></ruby>`);
        \\// White space at an end of what is under a note is no place that takes room, and what is in it is one place, however long it is written.
        \\put('b<ruby>x\n      <rt>aaaa</rt></ruby>');
        \\put('b<ruby>x \n   x<rt>aaaaaaaaaaaa</rt></ruby>');
        \\// A third of a pixel is none that a page can add to: its places are in 64ths, as in the browsers.
        \\put('b<ruby>x x x<rt>aaaaaaaaaaaa</rt></ruby>');
        \\// The letters under a note are as wide as they are, and the ruby is behind them.
        \\put('<span>bcd</span><ruby>x<rt>aaaa</rt></ruby><span>bcd</span>');
        \\{ const r = document.querySelector('ruby').getBoundingClientRect(); said.push([r.left, r.right].join('-')); }
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\0-40 35-50 45-85
        \\0-40 35-45 40-80
        \\0-40 35-42 40-80
        \\0-40 36-40 40-80
        \\15-55
        \\15-135
        \\16.671875-136.671875
        \\0-60 55-95 90-150
        \\60-90
    , said);
}

test "two notes that go over the letter between them do not go over one another, and white space at the end of a base has no share of the room" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(standBesideAnother);
}

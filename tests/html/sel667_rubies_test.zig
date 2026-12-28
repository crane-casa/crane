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

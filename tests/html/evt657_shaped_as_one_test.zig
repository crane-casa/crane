//! A text is shaped as one through the elements that it is in, and apart where the specification says so (CSS Text 3 7.3): at the edge of an inline
//! box with a margin, a border or a padding that is not zero, with another `vertical-align` than its initial value, or that isolates its text
//! (GitHub #514). "AV" is narrower than an "A" and a "V" in most fonts, so its width says whether the two were shaped as one.
//!
//! Chrome 160, Firefox 162 and Safari 27.3's WebKit were asked. All three have each text of `apart` apart, but for `plaintext`, which Firefox has as
//! one. Firefox has each text of `one` as one, but for the edges of zero, where it parts them (one is 0 %); Chrome each but for `vertical-align: 0`,
//! which is the initial value since the property is a shorthand (CSS Inline 3 4.2: `baseline` and a shift of 0); WebKit shapes the text of each element
//! by itself, which the specification does not allow.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn edges() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const answer = try page.evaluate(
        \\(() => { const box = document.body.appendChild(document.createElement('div')), off = []; box.style.cssText = 'font: 100px "Liberation Serif"; width: max-content';
        \\const wide = (html) => { box.innerHTML = html; return box.getBoundingClientRect().width; }, joined = wide('AV'), two = wide('A') + wide('V');
        \\if (two - joined < 10) return 'there is nothing between the two letters: ' + joined + ' and ' + two;
        \\const V = (css) => `A<span style="${css}">V</span>`, one = { 'a span': 'A<span>V</span>', 'a comment': 'A<!-- -->V', 'a link': 'A<a href=x>V</a>', 'a line under it': 'A<u>V</u>', 'another colour': V('color: red; background: blue; opacity: .5'),
        \\  'edges of zero': V('padding: 0; margin: 0 0%; border: 0 solid'), 'a line height': V('line-height: 3'), 'relative': V('position: relative'), 'one line': V('white-space: nowrap'), 'a shift of 0': V('vertical-align: 0') };
        \\const apart = { 'an isolate': [V('unicode-bidi: isolate')], 'an isolate that ends': ['<span style="unicode-bidi: isolate">A</span>V'], 'one in others': ['A<b style="font-weight: inherit"><span><bdi>V</bdi></span></b>'], 'a direction': ['A<span dir=ltr>V</span>'],
        \\  'an output': ['A<output>V</output>'], 'isolate-override': [V('unicode-bidi: isolate-override')], 'below': ['A<sub style="font-size: inherit">V</sub>'], 'at the top': [V('vertical-align: top')], 'higher, and it ends': ['<span style="vertical-align: 3px">A</span>V'],
        \\  'a padding': [V('padding-left: 10px'), 10], 'a margin': [V('margin-left: 10px'), 10], 'a border': [V('border-left: 10px solid'), 10], 'a padding that ends': ['<span style="padding-right: 10px">A</span>V', 10],
        \\  'a padding and a margin that take it back': [V('padding: 0 10px; margin: 0 -10px')], 'plaintext': [V('unicode-bidi: plaintext')] };
        \\const see = (what, is, want) => { if (Math.abs(is - want) > 0.05) off.push(`${what}: ${is.toFixed(2)} for ${want.toFixed(2)}`); };
        \\for (const what in one) see(what, wide(one[what]), joined); for (const what in apart) see(what, wide(apart[what][0]), two + (apart[what][1] ?? 0));
        // As wide as a box makes itself for them, and as they are in one of a width of its own.
        \\box.style.width = '900px'; const inside = (html) => { box.innerHTML = '<span>' + html + '</span>'; return box.firstChild.getBoundingClientRect().width; };
        \\for (const what in one) see(what + ', in a line', inside(one[what]), joined); for (const what in apart) see(what + ', in a line', inside(apart[what][0]), two + (apart[what][1] ?? 0));
        \\return off.length ? off.length + ' off: ' + off.join('; ') : 'ok'; })()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "evt657 shaped as one: a text through its elements, and apart where one has an edge, stands elsewhere or isolates its text" {
    try helpers.onFreshThread(edges);
}

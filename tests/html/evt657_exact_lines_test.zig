//! A line is as high as CSS 2 10.8.1 says (CSS Inline 3 5.3, the same): "Half the leading is added above A and the other half below D", where A and D are the
//! font's and no whole px (GitHub #1664). With whole ones a line that has two sizes of letters on it is up to a pixel too low or too high, and a page of many
//! such lines ends somewhere else.
//!
//! Each number is made by that rule from the heights that the fonts say (hhea, in 1/2048 em). Safari 27.3's WebKit has all 185 of them, to 0.02 px a line; Chrome
//! 160, which rounds A and D and cuts the half down to a whole px, has 40, and Firefox 162, which rounds A and D up, 26. `line-height: normal` is left to the
//! browser: here the sum of A, D and the line gap, each in whole px, as in Chrome and in WebKit.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn lines() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const answer = try page.evaluate(
        \\(() => { document.body.style.margin = '0'; const box = document.body.appendChild(document.createElement('div')), off = []; let asked = 0;
        \\const fonts = { 'Liberation Sans': [1854, 434, 67], 'Liberation Serif': [1825, 443, 87], 'Liberation Mono': [1705, 615, 0], 'DejaVu Sans Mono': [1901, 483, 0] };
        // How far a box of `size` px in a font goes above its baseline and below it, and its letters.
        \\const boxOf = (font, size, height) => { const [A, D, gap] = fonts[font].map((units) => units * size / 2048), L = height === 'normal' ? Math.round(A) + Math.round(D) + Math.round(gap) : height; const above = A + (L - A - D) / 2; return { above, below: L - above, A, D }; };
        \\const see = (what, is, want, lines = 1) => { asked++; if (Math.abs(is - want) > 0.02 * lines) off.push(`${what}: ${is.toFixed(3)} for ${want.toFixed(3)}`); };
        \\const seen = (e) => { const r = e.getBoundingClientRect(); return [r.top - box.getBoundingClientRect().top, r.height]; };
        \\for (const [font, size, inner, small] of [['Liberation Sans', 16, 'DejaVu Sans Mono', 14], ['Liberation Sans', 16, 'Liberation Mono', 13], ['Liberation Sans', 17, 'Liberation Sans', 12], ['Liberation Serif', 15, 'Liberation Mono', 13.6], ['Liberation Serif', 20, 'Liberation Sans', 11]]) for (const height of [20, 21, 24, 28, 14, 'normal']) {
        \\  const what = `${size}px ${font} with ${small}px ${inner}, line-height ${height}`, one = boxOf(font, size, height), two = boxOf(inner, small, height), above = Math.max(one.above, two.above);
        \\  box.style.cssText = `font: ${size}px "${font}"; line-height: ${height}${height === 'normal' ? '' : 'px'}`; box.innerHTML = `x <code style="font: ${small}px '${inner}'; line-height: inherit">y</code>`;
        \\  see(what, box.getBoundingClientRect().height, above + Math.max(one.below, two.below)); const [top, high] = seen(box.lastChild); see(what + ', its letters', top, above - two.A); see(what + ', how high', high, two.A + two.D);
        \\  box.innerHTML = 'x<span>y</span>'; const [first, own] = seen(box.lastChild); see(what + ', the first font alone', box.getBoundingClientRect().height, one.above + one.below); see(what + ', its own letters', first, one.above - one.A); see(what + ', their height', own, one.A + one.D); }
        // Forty paragraphs with code in them: what each is off by is forty times as much at the end.
        \\box.style.cssText = 'font: 17px "Liberation Sans"; line-height: 30px'; box.innerHTML = '<p style="margin: 0 0 10px">Text with <code style="font-family: Liberation Mono; font-size: 13.6px">code</code> in it</p>'.repeat(40); { const a = boxOf('Liberation Sans', 17, 30), b = boxOf('Liberation Mono', 13.6, 30); see('forty paragraphs', box.getBoundingClientRect().height, 40 * (Math.max(a.above, b.above) + Math.max(a.below, b.below)) + 39 * 10, 40); }
        // A range in a line has the letters' height, a caret too.
        \\box.style.cssText = 'font: 16px "Liberation Sans"; line-height: 20px'; box.textContent = 'xyz'; { const r = document.createRange(), one = boxOf('Liberation Sans', 16, 20); r.setStart(box.firstChild, 1); r.setEnd(box.firstChild, 2); see('a range', r.getBoundingClientRect().top, one.above - one.A); see('how high it is', r.getBoundingClientRect().height, one.A + one.D); }
        // text-top and text-bottom are the edges of the letters (CSS 2 10.8.1).
        \\for (const edge of ['text-top', 'text-bottom']) { box.innerHTML = `x<i style="display: inline-block; width: 5px; height: 9px; vertical-align: ${edge}"></i>`; const one = boxOf('Liberation Sans', 16, 20), [top] = seen(box.lastChild); see(edge, top, edge === 'text-top' ? one.above - one.A : one.above + one.D - 9); }
        \\return off.length ? `${off.length} of ${asked} off: ` + off.slice(0, 12).join('; ') : 'ok'; })()
    );
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

test "evt657 exact lines: half of the leading is above the letters and half below, by the font's own heights" {
    try helpers.onFreshThread(lines);
}

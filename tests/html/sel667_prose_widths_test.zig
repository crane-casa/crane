//! What prose is written with has the width of its own letters in a layout: quotation marks, dashes and ellipses, the letters of Czech, Polish,
//! Greek, Russian and Vietnamese, currency signs, arrows and stars. Each of them was as wide as an "n" (GitHub #1204), so a line of such a text
//! ended elsewhere than in a browser, and what was invisible - a soft hyphen, a joiner, the marks for right and left - had a width too.
//!
//! The figures are those of Chrome 160 on Linux, which lands on the faces that the kit has the widths of (Liberation 2.1.5, DejaVu 2.37). They
//! have what a face takes away between two letters in them: half a hundredth of a line of prose, which is a line more or less now and then.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\const phrases = ['It\u2019s what we\u2019ve got \u2014 and it\u2019s what they\u2019d said: \u201Cdon\u2019t wait\u2026 don\u2019t ask\u201D.', '„Příliš žluťoučký kůň“ úpěl ďábelské ódy \u2013 \u201Ařekl\u2018.',
        \\  '«Съешь же ещё этих мягких французских булок», да выпей чаю\u2026', '„Zażółć gęślą jaźń\u201D i İstanbul\u2019da şöyle ığ', 'Ξεσκεπάζω την ψυχοφθόρα βδελυγμία', 'Tôi có thể ăn thủy tinh mà không hại gì',
        \\  '\u20AC 5 \u2192 \u20B9 400 \u2022 \u2122 © \u2116 3 \u2264 4 \u2260 5 \u2212 1 \u2039a\u203A \u2153 x\u2074', '\u2713 done \u2717 not \u2605\u2605\u2605\u2606 \u2318K \u25B2 \u25BC \u25B8 \u2630',
        \\  'co\u00ADop\u200Ber\u200Cate\u200Dd\u200E \u200F\u2060'];
        \\const chrome = { '16px "Times New Roman"': [473.98, 322.88, 452.75, 263.89, 247.56, 252.84, 288.81, 253.34, 74.19], 'bold 16px "Times New Roman"': [502.84, 343.67, 480.98, 278.23, 261.19, 268.95, 290.91, 256.66, 79.53],
        \\  '16px Arial': [500.98, 338.64, 493.86, 283.70, 272.81, 275.73, 311.52, 262.75, 84.52], 'bold 16px Arial': [545.55, 373.08, 527.59, 308.53, 293.50, 296.89, 315.08, 267.73, 90.69],
        \\  '16px "Courier New"': [700.92, 480.08, 566.50, 403.27, 316.86, 374.47, 403.84, 305, 105.63], '16px monospace': [703.20, 481.64, 568.34, 404.58, 317.89, 375.69, 404.58, 274.44, 105.97],
        \\  '16px "DejaVu Sans"': [583.61, 381.59, 566.13, 324.77, 305.89, 313.38, 359.05, 269.58, 96.13], '16px "DejaVu Serif"': [588.23, 393.48, 562.89, 328.95, 311.58, 319.05, 356.83, 270.92, 96.36] };
        \\const span = document.createElement('span'); span.style.whiteSpace = 'pre'; document.body.append(span); const off = [];
        \\for (const font in chrome) { span.style.font = font; phrases.forEach((phrase, i) => { span.textContent = phrase; const is = span.getBoundingClientRect().width, want = chrome[font][i]; if (Math.abs(is - want) > 0.05) off.push(font + ' ' + phrase + ': ' + is.toFixed(2) + ' for ' + want); }); }
        // Letters that are next to one another in different elements, or with a space or nothing that is seen between them.
        \\span.style.font = '200px "Times New Roman"';
        \\for (const [source, want] of [['AV', 2694], ['To', 2132], ['A V', 3320], ['a A', 2787], ['P. ', 1936], ['A\u00A0V', 3470], ['T\u00ADo', 2132], ['T\u200Bo', 2132], ['A<b style="font-weight: normal">V</b>', 2694], ['A <b style="font-weight: normal">V</b>', 3320],
        \\  ['<i style="font-style: normal">A</i><i style="font-style: normal">V</i>', 2694], ['A<i style="font-style: normal; padding-left: 1px">V</i>', 2968], ['A<b style="font-weight: normal; font-size: 100px">V</b>', 2218]]) {
        \\  span.innerHTML = source; const is = span.getBoundingClientRect().width / 200 * 2048; if (Math.abs(is - want) > 1.5) off.push(source + ': ' + is.toFixed(0) + ' for ' + want); }
        \\if (off.length) return off.join('\n');
        // So the lines end where they do in Chrome.
        \\const p = document.createElement('p'); p.style.cssText = 'font: 16px "Times New Roman"; width: 300px; margin: 0'; document.body.append(p);
        \\const heights = phrases.slice(0, 6).map((phrase) => { p.textContent = (phrase + ' ').repeat(6); return p.getBoundingClientRect().height; }).join(' ');
        \\if (heights !== '180 126 180 108 108 108') return 'heights ' + heights;
    );
}

test "prose is as wide as its own letters, marks and signs are" {
    try helpers.onFreshThread(widths);
}

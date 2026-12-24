//! What prose is written with has the width of its own letters in a layout: quotation marks, dashes and ellipses, the letters of Czech, Polish,
//! Greek, Russian and Vietnamese, currency signs, arrows and stars. Each of them was as wide as an "n" (GitHub #1204), so a line of such a text
//! ended elsewhere than in a browser, and what was invisible - a soft hyphen, a joiner, the marks for right and left - had a width too.
//!
//! The figures are those of Chrome 160 on Linux, which lands on the faces that the kit has the widths of (Liberation 2.1.5, DejaVu 2.37), with
//! `font-kerning: none`: the kit does no shaping.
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
        \\const chrome = { '16px "Times New Roman"': [476.33, 322.88, 454.28, 263.89, 248.78, 252.84, 288.81, 253.34, 74.19], 'bold 16px "Times New Roman"': [504.03, 343.67, 482.20, 278.23, 262.42, 268.95, 290.91, 256.66, 79.53],
        \\  '16px Arial': [501.56, 338.64, 494.91, 283.70, 274.92, 275.73, 311.52, 262.75, 84.52], 'bold 16px Arial': [546.73, 373.08, 529.27, 308.53, 295.67, 296.89, 315.08, 267.73, 90.69],
        \\  '16px "Courier New"': [700.92, 480.08, 566.50, 403.27, 316.86, 374.47, 403.84, 305, 105.63], '16px monospace': [703.20, 481.64, 568.34, 404.58, 317.89, 375.69, 404.58, 274.44, 105.97],
        \\  '16px "DejaVu Sans"': [583.61, 385.59, 566.13, 324.77, 305.89, 315.47, 359.05, 269.58, 96.13], '16px "DejaVu Serif"': [588.23, 393.48, 562.89, 328.95, 311.58, 319.66, 356.83, 270.92, 96.36] };
        \\const span = document.createElement('span'); span.style.whiteSpace = 'pre'; document.body.append(span); const off = [];
        \\for (const font in chrome) { span.style.font = font; phrases.forEach((phrase, i) => { span.textContent = phrase; const is = span.getBoundingClientRect().width, want = chrome[font][i]; if (Math.abs(is - want) > 0.8) off.push(font + ' ' + phrase + ': ' + is.toFixed(2) + ' for ' + want); }); }
        \\if (off.length) return off.join('\n');
        // So the lines end where they do in Chrome.
        \\const p = document.createElement('p'); p.style.cssText = 'font: 16px "Times New Roman"; width: 300px; margin: 0'; document.body.append(p);
        \\const heights = phrases.slice(0, 6).map((phrase) => { p.textContent = (phrase + ' ').repeat(6); return p.getBoundingClientRect().height; }).join(' ');
        \\if (heights !== '198 126 180 108 108 108') return 'heights ' + heights;
    );
}

test "prose is as wide as its own letters, marks and signs are" {
    try helpers.onFreshThread(widths);
}

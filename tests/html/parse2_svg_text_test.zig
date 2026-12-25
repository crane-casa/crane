//! The text of a drawing (SVG 2 11; GitHub #1167): its box was one of nothing, no point found it, and the methods that tell where its letters are
//! were not there.
//!
//! parse2_svg_text_cases.js holds the drawings and the answers, and says how many are others.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_svg_text_cases.js");

fn texts() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("0 wrong", answer);
}

test "the letters of a drawing are where the browsers have them (GitHub #1167)" {
    try helpers.onFreshThread(texts);
}

/// Every number that a page can write goes through the algorithm, the renderer's measures and the hit tests.
fn numbers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const many = ['0', '-1', '1e38', '-1e38', '1e39', '1e-39', '3.4e38 1e38', 'NaN', '1e9%', '', '1 2 3 4 5 6 7 8 9', '1e30em'];
        \\const put = m => { document.body.innerHTML = `<svg width=300 height=200 style="display:block"><path id=p d="M0 0h50v50h-50z"/>${m}</svg>`; return document.querySelector('text'); };
        \\const ask = t => { let n = 0; for (const e of [t, ...t.querySelectorAll('*')]) {
        \\  for (const f of [() => e.getBBox(), () => e.getBoundingClientRect(), () => e.getScreenCTM(), () => e.getNumberOfChars(), () => e.getComputedTextLength(), () => e.getSubStringLength(0, 9), () => e.getStartPositionOfChar(1), () => e.getEndPositionOfChar(1), () => e.getExtentOfChar(1), () => e.getRotationOfChar(1), () => e.getCharNumAtPosition({ x: NaN, y: Infinity }), () => e.getCharNumAtPosition(new DOMPoint(5, 5)), () => e.selectSubString(0, 99)]) try { f(); n++; } catch (x) { if (!(x instanceof DOMException)) throw x; } }
        \\  const range = document.createRange(); range.selectNodeContents(t); range.getClientRects(); document.elementsFromPoint(5, 5); document.caretPositionFromPoint(5, 5); return n; };
        \\globalThis.asked = 0;
        \\for (const v of many) for (const m of [
        \\  `<text x="${v}" y="${v}">ab cd</text>`, `<text dx="${v}" dy="${v}" rotate="${v}">ab cd</text>`, `<text textLength="${v}">ab cd</text>`, `<text textLength="${v}" lengthAdjust=spacingAndGlyphs>a<tspan textLength="${v}">b c</tspan>d</text>`,
        \\  `<text font-size="${v}">ab cd</text>`, `<text style="font-size: ${v}px; letter-spacing: ${v}px; word-spacing: ${v}px; baseline-shift: ${v}px">ab cd</text>`, `<text transform="scale(${v})">ab cd</text>`, `<g transform="matrix(${v} 0 0 ${v} ${v} 0)"><text>ab cd</text></g>`,
        \\  `<text><textPath href="#p" startOffset="${v}">ab cd</textPath></text>`, `<text><textPath path="M0 0 L ${v} ${v}">ab cd</textPath></text>`, `<text writing-mode="vertical-rl" x="${v}">ab cd</text>`, `<text text-anchor="middle" x="${v}" textLength="${v}">ab<tspan x="${v}">cd</tspan></text>`,
        \\]) asked += ask(put(m));
        \\for (const m of ['<text></text>', '<text> </text>', '<text>\u0301</text>', '<text>\u00ad\u200e</text>', '<text>\ud83d\ude00\ud83d</text>', '<text><tspan></tspan><textPath href="#p"></textPath></text>', '<text><textPath href="#none">ab</textPath></text>', '<text><textPath path="M0 0">ab</textPath></text>', '<text><textPath path="M0 0z">ab</textPath></text>']) asked += ask(put(m));
    );
    const said = try page.evaluate("String(asked > 1000)");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("true", said);
}

test "no number that a page writes breaks the text of a drawing (GitHub #1167)" {
    if (comptime !std.mem.eql(u8, @import("platform").name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(numbers);
}

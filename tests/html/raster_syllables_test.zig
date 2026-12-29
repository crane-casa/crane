//! A text of the scripts of India is as wide as the syllables that its font has for it (GitHub #2061): several characters are one sign there, by the font's rules (`GSUB`, `GPOS`; src/picture/glyphs/syllables.zig).
//! Crane had measured, and drawn, each character by itself.
//!
//! The rows are in px, with WPT's font for Hindi: Chrome 159 and Firefox 161 on a Mac have the same widths, but for the letter-spacing, which Chrome puts behind the half of an N as well (323.50). Firefox has it
//! behind each letter as a reader counts them (CSS Text 4 8.2, "typographic character units"), and so has Crane. Safari was not asked.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const script =
    \\globalThis.rows = (async () => {
    \\  const out = [], face = new FontFace('hindi', Uint8Array.from(atob(file), (c) => c.charCodeAt(0))); document.fonts.add(face); await face.load();
    \\  document.body.style.margin = '0';
    \\  const box = document.body.appendChild(document.createElement('div')), say = (css, text) => { box.style.cssText = 'position: absolute; white-space: pre; font: 100px hindi; ' + css; box.textContent = text; out.push(box.getBoundingClientRect().width); };
    \\  for (const word of ['क्षिते', 'हिन्दी', 'र्क', 'प्रार्थना', 'श्रीमती', 'स्त्री', 'राष्ट्रपति', 'द्वितीय', 'विद्यार्थी', 'क्\u200Cष', 'क्\u200Dष', 'ि', '१२३ क', 'हिन्दी में समाचार।']) say('', word);
    \\  say('letter-spacing: 10px', 'क्षिते'); say('letter-spacing: 10px', 'हिन्दी में');
    \\  say('white-space: normal; width: min-content', 'हिन्दी राष्ट्रपति'); say('white-space: normal; width: min-content; overflow-wrap: anywhere', 'राष्ट्रपति');
    \\  // Where its letters are, and a canvas.
    \\  say('', 'राष्ट्रपतिक्षिते'); const text = box.firstChild;
    \\  for (const [from, to] of [[0, 2], [2, 7], [7, 8], [8, 10], [10, 14], [14, 16]]) { const range = document.createRange(); range.setStart(text, from); range.setEnd(text, to); out.push(range.getBoundingClientRect().left); }
    \\  const canvas = document.createElement('canvas').getContext('2d'); canvas.font = '100px hindi'; out.push(canvas.measureText('राष्ट्रपतिक्षिते').width);
    \\  return out;
    \\})();
;

const expected = [_]f64{
    154.06, 187.75, 76.23,  228.23, 238.34, 119.92, 264.91, 228.72, 265.83, 134.05, 116.61, 76.86,  267.44, 620.38,
    174.06, 313.50, 264.89, 82.88,  418.95, 0,      66.80,  125.19, 182.03, 264.89, 361.95, 418.95,
};

fn rows() !void {
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/noto/NotoSansDevanagari-Regular.ttf", allocator, .limited(1 << 20));
    defer allocator.free(font);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(font.len));
    defer allocator.free(text);
    const source = try std.mem.concat(allocator, u8, &.{ "globalThis.file = '", encoder.encode(text, font), "';" });
    defer allocator.free(source);
    try page.run(source);
    try page.run(script);
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join(' '); }, (x) => { said = 'threw ' + x; });");
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(said !== null)");
        defer allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the page's rows");
        try page.turn();
    }
    const said = try page.evaluate("said");
    defer allocator.free(said);
    errdefer std.debug.print("{s}\n", .{said});
    var each = std.mem.splitScalar(u8, said, ' ');
    var off: usize = 0;
    for (expected, 0..) |want, i| {
        const got = try std.fmt.parseFloat(f64, each.next() orelse return error.TooFew);
        // (Each syllable is rounded to 1/2048 em, and the browsers' texts to a hundredth of a px.)
        if (@abs(want - got) <= 0.15) continue;
        off += 1;
        std.debug.print("{d}: want {d}, got {d}\n", .{ i, want, got });
    }
    try testing.expectEqual(0, off);
    try testing.expectEqual(null, each.next());
}

test "a text of Hindi is as wide as the syllables that its font has for it" {
    try helpers.onFreshThread(rows);
}

//! What the letters of a canvas's text cover is looked for when a page asks for it, and then once (GitHub #2728).
//!
//! measureText() drew every letter of a text with an arrow, a dash or a euro sign in it, whatever the page read: 909,000 instructions for a label of 80 letters, where the same one with "to" in the arrow's place took 32,500.
//! Chrome 160 has the widths from the shaped text and the four `actualBoundingBox` figures with them; here they come when one of them is read, and are those of the moment that the text was measured.
//!
//! In a script whose letters make syllables each letter looked for the first one of its stretch again, so that twice the letters took four times as long (GitHub #2714).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const setup =
    \\globalThis.context = document.createElement('canvas').getContext('2d'); context.font = '12px sans-serif';
    \\globalThis.wide = (text, times) => { let all = 0; for (let i = 0; i < times; i++) all += context.measureText(text).width; return all > 0 ? 'ok' : 'no width'; };
    \\globalThis.covers = (text) => { const m = context.measureText(text), all = m.actualBoundingBoxLeft + m.actualBoundingBoxRight + m.actualBoundingBoxAscent + m.actualBoundingBoxDescent; return m.width > 0 && all > 0 ? 'ok' : 'covers nothing'; };
    \\'ok'
;

/// The fewest of three.
fn instructionsOf(fixture: *Fixture, source: []const u8) !u64 {
    // (What is asked the first time has its fonts opened.)
    try fixture.expectOk(source);
    return instruction_count.perCall(1, 3, Fixture.expectOk, .{ fixture, source });
}

test "a text with an arrow is as soon measured as one without, where a page reads its width alone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    const plain = try instructionsOf(&fixture, "wide('Lehigh Valley International (ABE) to Detroit Metropolitan-Wayne County (DTW): 681 km', 40)");
    const arrow = try instructionsOf(&fixture, "wide('Lehigh Valley International (ABE) \\u2192 Detroit Metropolitan-Wayne County (DTW): 681 km', 40)");
    errdefer std.debug.print("{d} instructions for 40 texts, {d} with an arrow in each\n", .{ plain, arrow });
    try testing.expect(arrow < plain * 2);
}

test "what a text covers takes twice as long for twice the letters, where they make syllables" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    // Thai, Khmer and Hindi: a letter and a vowel.
    inline for (.{ "\\u0e01\\u0e32", "\\u1780\\u17b6", "\\u0915\\u093f" }) |syllable| {
        const some = try instructionsOf(&fixture, "covers('" ++ syllable ++ "'.repeat(120))");
        const twice = try instructionsOf(&fixture, "covers('" ++ syllable ++ "'.repeat(240))");
        errdefer std.debug.print("{s}: {d} instructions for 120 syllables, {d} for 240\n", .{ syllable, some, twice });
        try testing.expect(twice < some * 5 / 2);
    }
}

/// A text that is measured, then the page does something, then what it covers is read: as read at once.
const later =
    \\globalThis.said = null;
    \\(async () => {
    \\  const rows = [], names = ['Left', 'Right', 'Ascent', 'Descent'].map((side) => 'actualBoundingBox' + side), figures = (m) => names.map((name) => m[name].toFixed(3)).join();
    \\  const bytes = Uint8Array.from(atob(file), (c) => c.charCodeAt(0)), face = await new FontFace('own', bytes).load(); document.fonts.add(face);
    \\  const canvas = document.createElement('canvas'), c = canvas.getContext('2d'), font = '40px own, serif', long = 'tree \u2192 '.repeat(200);
    \\  const undo = () => { c.reset(); c.font = font; if (!document.fonts.has(face)) document.fonts.add(face); };
    \\  const does = {
    \\    'nothing': () => {}, 'another font': () => { c.font = '9px monospace'; }, 'another text in it': () => { c.measureText('\u2190 other'); }, 'another side': () => { c.textAlign = 'right'; c.textBaseline = 'top'; c.direction = 'rtl'; },
    \\    'a canvas that starts anew': () => c.reset(), 'a font that goes': () => { document.fonts.delete(face); }, 'a font that goes, and another text': () => { document.fonts.delete(face); c.measureText('tree \u2192'); },
    \\  };
    \\  for (const [text, how] of [['tree', {}], ['tree \u2192 three', {}], ['\u2192', {}], ['\u05d0\u05d1 tree', { direction: 'rtl' }], ['tree', { textAlign: 'center', textBaseline: 'middle', letterSpacing: '3px' }], ['\u0e01\u0e32', { font: '40px sans-serif' }], [long, {}], [' ', {}]]) {
    \\    undo(); Object.assign(c, how); const now = figures(c.measureText(text));
    \\    for (const [what, step] of Object.entries(does)) {
    \\      undo(); Object.assign(c, how); const m = c.measureText(text); step(); const got = figures(m), again = figures(m);
    \\      if (got !== now || again !== now) rows.push(`${text.slice(0, 20)}, ${what}: ${got} and ${again} for ${now}`);
    \\    }
    \\  }
    \\  // (The font is another one than without it, and so is what it covers.)
    \\  undo(); const own = figures(c.measureText('tree')); document.fonts.delete(face); if (own === figures(c.measureText('tree'))) rows.push('the font is not there');
    \\  // Those that nobody asks, and a canvas that nobody has.
    \\  undo(); globalThis.kept = []; for (let i = 0; i < 300; i++) { const m = c.measureText('tree \u2192 ' + i); if (i % 3 === 0) m.actualBoundingBoxLeft; if (i % 5 === 0) kept.push(m); }
    \\  globalThis.left = new OffscreenCanvas(9, 9).getContext('2d').measureText('\u2192 left');
    \\  said = rows.join('; ') || 'ok';
    \\})().catch((x) => { said = 'threw ' + x; });
;

fn whenItIsRead() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/platform/fixtures/fonts/inter-headline.ttf", testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(bytes);
    const encoder = std.base64.standard.Encoder;
    const text = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
    defer testing.allocator.free(text);
    const source = try std.fmt.allocPrint(testing.allocator, "globalThis.file = '{s}';", .{encoder.encode(text, bytes)});
    defer testing.allocator.free(source);
    try page.run(source);
    try page.run(later);
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluate("String(said)");
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, said, "null")) break try testing.expectEqualStrings("ok", said);
        try give.check("the page's figures");
        try page.turn();
    }
    const left = try page.evaluate("collectNow(), collectNow(), String(left.actualBoundingBoxRight > 9 && kept.every((m) => m.actualBoundingBoxRight > 9))");
    defer testing.allocator.free(left);
    try testing.expectEqualStrings("true", left);
}

test "what a text covers is what it covered when it was measured, whatever the page does before it asks" {
    try helpers.onFreshThread(whenItIsRead);
}

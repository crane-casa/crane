//! What a variable font has between two letters goes by its axes too: by the weight, and in a font with an axis for optical sizes by the size of the text
//! (GitHub #514). Google's Inter is one: its letters stand closer in a headline than in a text of 14 px, and Crane had them as in the small text.
//!
//! The widths are in px, as Chrome 160, Firefox 162 and Safari 27.3's WebKit answer with this font; Firefox's bold and black ones of two rows are 0.3 % wider.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const widths =
    \\globalThis.off = null;
    \\(async () => {
    \\  const face = new FontFace('Inter', Uint8Array.from(atob(file), (c) => c.charCodeAt(0)), { weight: '100 900' }); document.fonts.add(await face.load());
    \\  const span = document.body.appendChild(document.createElement('span')), all = [];
    \\  const texts = ['To AV Type', 'Today we attempt it', 'LAYOUT', 'Fast, very Tall Tower'], rows = { '16px': [85.19, 147.23, 63.27, 153.8], '32px': [155.59, 272.2, 119.44, 279.58], '700 32px': [163.03, 289.89, 124.44, 297.66], '900 60px': [317.56, 571.77, 241.27, 586.97] };
    \\  for (const font in rows) texts.forEach((text, i) => {
    \\    span.style.cssText = `white-space: pre; font: ${font} Inter`; span.textContent = text; const is = span.getBoundingClientRect().width, want = rows[font][i];
    \\    if (Math.abs(is - want) > 0.1) all.push(`${font} "${text}": ${is.toFixed(2)} for ${want}`);
    \\  });
    \\  off = all.length ? all.length + ' of 16 off: ' + all.join('; ') : 'ok';
    \\})().catch((x) => { off = 'threw ' + x; });
;

/// A font with that axis is another one for each size, and a page has it, loses it and has it again. A text has no other width then than the same text new, which is laid out
/// beside it at each step, whatever became of the text while the page had no font. (Chrome 160, Firefox 162 and Safari 27.3: 66.08, 122.47 at first and again, and 77.06, 154.13 between.)
const comes_back =
    \\globalThis.off = null;
    \\(async () => {
    \\  const bytes = Uint8Array.from(atob(file), (c) => c.charCodeAt(0)), faces = [];
    \\  for (const [name, weight] of [['One', '100 900'], ['Two', '100 900'], ['One', '700'], ['One', '100 900']]) faces.push(await new FontFace(name, bytes, { weight }).load());
    \\  const box = document.body.appendChild(document.createElement('div')), wrong = [], fonts = document.fonts, width = (e) => e.getBoundingClientRect().width;
    \\  const add = (font) => { const e = document.createElement('span'); e.style.cssText = `position: absolute; white-space: pre; font: ${font}`; e.textContent = 'Headline'; box.append(e); return e; };
    \\  const check = (what) => { for (const e of [...box.children]) { const is = width(e), copy = e.cloneNode(true); box.append(copy); const want = width(copy); copy.remove(); if (is !== want) wrong.push(`${what}, ${e.style.font}: ${is.toFixed(2)}, and new ${want.toFixed(2)}`); } };
    \\  const small = add('16px One, monospace'), large = add('32px One, monospace'), both = () => [width(small), width(large)].map((w) => w.toFixed(1)).join(' ');
    \\  const said = [both()]; fonts.add(faces[0]); said.push(both()); fonts.delete(faces[0]); said.push(both()); fonts.add(faces[0]); said.push(both()); check('the font is back');
    \\  // One that is bold while the page has no font at all, and was so before.
    \\  small.style.fontWeight = 700; const bold = width(small); small.style.fontWeight = ''; width(small); fonts.delete(faces[0]); width(small); small.style.fontWeight = 700; width(small); fonts.add(faces[0]); check('it is back for a bold text');
    \\  if (width(small) !== bold) wrong.push(`bold: ${width(small)} for ${bold}`);
    \\  if (said[1] !== '66.1 122.5' || said[3] !== said[1] || said[2] !== said[0]) wrong.push(said.join(', '));
    \\  // And in any order: a font comes or goes, a text is another one, comes or goes.
    \\  let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\  const font = () => `${one(['', '700 ', '300 '])}${one([14, 16, 20, 32, 40])}px ${one(['One', 'Two', 'One, Two', 'Two, One', 'Arial'])}, monospace`;
    \\  for (let i = 0; i < 400 && !wrong.length; i++) {
    \\    const act = next(5); if (act < 2) { const face = one(faces); if (!fonts.delete(face)) fonts.add(face); } else if (act === 2) one([...box.children]).style.font = font(); else if (act === 3) { if (box.children.length < 12) add(font()); } else if (box.children.length > 2) one([...box.children]).remove();
    \\    if (next(3)) check('step ' + i);
    \\  }
    \\  off = wrong.join('; ') || 'ok';
    \\})().catch((x) => { off = 'threw ' + x; });
;

fn expectOk(script: []const u8) !void {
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
    try page.run(script);
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluate("String(off)");
        defer testing.allocator.free(said);
        if (!std.mem.eql(u8, said, "null")) return testing.expectEqualStrings("ok", said);
        try give.check("the font");
        try page.turn();
    }
}

fn headlines() !void {
    try expectOk(widths);
}

fn comesBack() !void {
    var number: [16]u8 = undefined;
    const seed = try std.fmt.bufPrint(&number, "{d}", .{testing.random_seed >> 1 | 1});
    errdefer std.debug.print("the texts of seed {s}\n", .{seed});
    const script = try std.mem.replaceOwned(u8, testing.allocator, comes_back, "@SEED@", seed);
    defer testing.allocator.free(script);
    try expectOk(script);
}

test "a text has its font's own width again once a font with optical sizes that had gone is back" {
    try helpers.onFreshThread(comesBack);
}

test "evt657 variable kerning: a headline's letters stand as close as the font has them at its size and its weight" {
    try helpers.onFreshThread(headlines);
}

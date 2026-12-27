//! What a variable font has between two letters goes by its axes too: by the weight, and in a font with an axis for optical sizes by the size of the text
//! (GitHub #514). Google's Inter is one: its letters stand closer in a headline than in a text of 14 px, and Crane had them as in the small text.
//!
//! The widths are in px, as Chrome 160, Firefox 162 and Safari 27.3's WebKit answer with this font; Firefox's bold and black ones of two rows are 0.3 % wider.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const script =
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

fn headlines() !void {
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

test "evt657 variable kerning: a headline's letters stand as close as the font has them at its size and its weight" {
    try helpers.onFreshThread(headlines);
}

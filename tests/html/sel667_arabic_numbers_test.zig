//! A number in the digits of Arabic or of Persian runs from left to right, as every number does (UAX 9, "Arabic Number"; GitHub #2497), in a font whose rules join letters too. Crane had drawn 123 as 321 there,
//! on the page and on a canvas: with the rules for the letters, which run to the left. Each was as wide as it is.
//!
//! The same of a page's text and in a font without rules: tests/wpt/crane/sel667-arabic-numbers.html and -canvas.html.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn numbers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    defer page.close();
    const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/noto/NotoNaskhArabic-regular.woff2", allocator, .limited(1 << 20));
    defer allocator.free(font);
    const encoder = std.base64.standard.Encoder;
    const text = try allocator.alloc(u8, encoder.calcSize(font.len));
    defer allocator.free(text);
    const source = try std.mem.concat(allocator, u8, &.{ "globalThis.file = '", encoder.encode(text, font), "';" });
    defer allocator.free(source);
    try page.run(source);
    try page.run(
        \\globalThis.numbers = async () => {
        \\  const face = new FontFace('joins', Uint8Array.from(atob(file), (c) => c.charCodeAt(0))); document.fonts.add(face); await face.load();
        \\  const out = [], drawn = (draw) => { const c = Object.assign(document.createElement('canvas'), { width: 400, height: 80 }).getContext('2d'); c.font = '40px joins'; draw(c); return c.getImageData(0, 0, 400, 80).data; };
        \\  // Where a column has anything that is more than half there.
        \\  const columns = (pixels) => { const all = []; for (let x = 0; x < 400; x++) { let any = false; for (let y = 0; y < 80; y++) any ||= pixels[4 * (400 * y + x) + 3] > 127; all.push(any ? 1 : 0); } return all; };
        \\  for (const number of ['١٢٣', '١', '۱۲۳۴۵۶', '١٢٫٥', '٣١/١٢/٢٠٢٦']) {
        \\    const whole = columns(drawn((c) => c.fillText(number, 10, 60)));
        \\    const apart = columns(drawn((c) => { let x = 10; for (const digit of number) { c.fillText(digit, x, 60); x += c.measureText(digit).width; } }));
        \\    let off = 0; for (let x = 0; x < 400; x++) off += whole[x] ^ apart[x];
        \\    out.push(`${number}: ${off <= 2 * number.length}`);
        \\  }
        \\  // And the letters beside one go to the left, as ever.
        \\  const word = columns(drawn((c) => c.fillText('سنة ١٢٣', 10, 60))), first = columns(drawn((c) => c.fillText('١', 10, 60)));
        \\  out.push(`a word behind it: ${word.slice(10, 20).join('') === first.slice(10, 20).join('')}`);
        \\  return out.join('\n');
        \\};
        \\var said = 'nothing'; numbers().then((text) => { said = text; }, (e) => { said = String(e); });
    );
    try page.settle();
    const answer = try page.evaluate("said");
    defer allocator.free(answer);
    try testing.expectEqualStrings(
        \\١٢٣: true
        \\١: true
        \\۱۲۳۴۵۶: true
        \\١٢٫٥: true
        \\٣١/١٢/٢٠٢٦: true
        \\a word behind it: true
    , answer);
}

test "a number in Arabic digits runs to the right in a font that joins letters" {
    try helpers.onFreshThread(numbers);
}

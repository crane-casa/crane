//! Where a font of the page's own counts besides its texts (GitHub #514): in a canvas from the moment that it is there (HTML 4.12.5.1.4: a font that is not loaded when it
//! is used is "treated as if it was an unknown font"), in the length `lh`, and in how wide a text field and a text area are.
//!
//! The rows are in px, with WPT's fonts, and three browsers were asked. Chrome 160 on Linux has each of them. Firefox 162 there and Safari 27.3's WebKit on a Mac
//! have the canvas' widths too. A line is higher in Firefox where the font is Lato or the one for Japanese, by its own rounding (`3lh` is 75 and 90), and in WebKit
//! where it is Exo, whose other metrics count on a Mac (81). How wide a field is, no two of them agree on: `(size-1) x avg + max` by HTML (15.5.3), but which numbers of
//! a font are its average and its widest character is not said there. Crane takes Chrome's: OS/2's average, and the box around every glyph.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const files = [_][]const u8{ "css/css-fonts/support/fonts/Exo-DemiBold.otf", "fonts/Lato-Medium.ttf", "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt.otf" };

const script =
    \\// `files`: base64 of the fonts by name.
    \\globalThis.rows = (async () => {
    \\  const out = [], bytes = (name) => Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0)), box = document.body.appendChild(document.createElement('div')); document.body.style.margin = '0';
    \\  const size = (e) => { const r = e.getBoundingClientRect(); return `${r.width.toFixed(2)} ${r.height.toFixed(2)}`; };
    \\  // A canvas: a font counts from when it is there.
    \\  const c = document.createElement('canvas').getContext('2d'), say = (what, font, text = 'To AV') => { c.font = font; const m = c.measureText(text); out.push(`${what}: ${m.width.toFixed(2)} ${(m.fontBoundingBoxAscent + m.fontBoundingBoxDescent).toFixed(2)}`); };
    \\  say('a canvas before', '20px exo, monospace'); const exo = new FontFace('exo', bytes('Exo-DemiBold.otf')); document.fonts.add(exo); await exo.load(); say('it came', '20px exo, monospace'); say('and larger', '40px exo');
    \\  document.fonts.delete(exo); say('it is gone', '20px exo, monospace'); document.fonts.add(exo); say('and back', '20px exo, monospace'); c.letterSpacing = '2px'; say('spaced', '20px exo'); c.letterSpacing = '0px';
    \\  const o = new OffscreenCanvas(10, 10).getContext('2d'); o.font = '20px exo'; out.push(`an offscreen canvas: ${o.measureText('To AV').width.toFixed(2)}`);
    \\  // How high a line is, as a length; and fields.
    \\  for (const [family, name, more] of [['lato', 'Lato-Medium.ttf', ''], ['cjk', 'NotoSansCJKjp-Regular-subset-halt.otf', ''], ['geneva', 'Lato-Medium.ttf', ''], ['larger', 'Exo-DemiBold.otf', 'size-adjust: 150%; ascent-override: 80%; descent-override: 30%; line-gap-override: 10%']]) {
    \\    document.head.appendChild(document.createElement('style')).textContent = `@font-face { font-family: ${family}; src: url(data:font/ttf;base64,${files[name]}); ${more} }`; await document.fonts.load(`20px ${family}`, 'e'); }
    \\  for (const list of ['exo', 'exo, serif', 'lato', 'larger', 'geneva', 'cjk', 'Geneva Neue, geneva']) {
    \\    box.style.cssText = `font: 20px ${list}; height: 3lh; width: 10px`; out.push(`3lh in ${list}: ${size(box)}`); box.style.cssText = '';
    \\    const plain = `font: 20px ${list}; border: 0; padding: 0; margin: 0`; box.innerHTML = `<input size=20 style="${plain}"><br><textarea cols=20 rows=3 style="${plain}"></textarea>`; out.push(`fields in ${list}: ${size(box.firstChild)}`, `and a text area: ${size(box.lastChild)}`); box.innerHTML = '';
    \\  }
    \\  return out;
    \\})().catch((x) => ['threw ' + x + ' ' + x.stack]);
;

const expected =
    \\a canvas before: 60.21 24.00
    \\it came: 49.70 20.00
    \\and larger: 99.40 40.00
    \\it is gone: 60.21 24.00
    \\and back: 49.70 20.00
    \\spaced: 59.70 20.00
    \\an offscreen canvas: 49.70
    \\3lh in exo: 10.00 66.00
    \\fields in exo: 237.00 22.00
    \\and a text area: 235.00 66.00
    \\3lh in exo, serif: 10.00 66.00
    \\fields in exo, serif: 237.00 22.00
    \\and a text area: 235.00 66.00
    \\3lh in lato: 10.00 72.00
    \\fields in lato: 250.00 24.00
    \\and a text area: 238.00 72.00
    \\3lh in larger: 10.00 108.00
    \\fields in larger: 352.00 36.00
    \\and a text area: 340.00 108.00
    \\3lh in geneva: 10.00 72.00
    \\fields in geneva: 250.00 24.00
    \\and a text area: 238.00 72.00
    \\3lh in cjk: 10.00 87.00
    \\fields in cjk: 222.00 29.00
    \\and a text area: 237.00 87.00
    \\3lh in Geneva Neue, geneva: 10.00 72.00
    \\fields in Geneva Neue, geneva: 250.00 24.00
    \\and a text area: 238.00 72.00
;

fn numbersOf(row: []const u8) ![2]f64 {
    var words = std.mem.splitScalar(u8, row[(std.mem.lastIndexOf(u8, row, ": ") orelse return error.NoNumbers) + 2 ..], ' ');
    var numbers: [2]f64 = @splat(0);
    for (&numbers, 0..) |*number, i| number.* = try std.fmt.parseFloat(f64, words.next() orelse if (i == 0) return error.NoNumbers else break);
    return numbers;
}

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.files = {};");
    for (files) |file| {
        var name: [256]u8 = undefined;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.bufPrint(&name, "tests/wpt/{s}", .{file}), testing.allocator, .limited(4 << 20));
        defer testing.allocator.free(bytes);
        const encoder = std.base64.standard.Encoder;
        const text = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
        defer testing.allocator.free(text);
        const source = try std.fmt.allocPrint(testing.allocator, "files['{s}'] = '{s}';", .{ std.fs.path.basename(file), encoder.encode(text, bytes) });
        defer testing.allocator.free(source);
        try page.run(source);
    }
    try page.run(script);
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join('\\n'); });");
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(said !== null)");
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the page's rows");
        try page.turn();
    }
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    var off: usize = 0;
    var had = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, expected, '\n');
    while (wanted.next()) |want| {
        const got = had.next() orelse "";
        const a = try numbersOf(want);
        const b = numbersOf(got) catch @as([2]f64, @splat(std.math.nan(f64)));
        // (A width of letters that are each rounded to 1/2048 em.)
        if (@abs(a[0] - b[0]) <= 0.03 and @abs(a[1] - b[1]) <= 0.03) continue;
        off += 1;
        std.debug.print("want {s}\n got {s}\n", .{ want, got });
    }
    try testing.expectEqual(0, off);
}

test "a font of the page's own counts in a canvas, in lh and in a field" {
    try helpers.onFreshThread(rows);
}

//! A text in a font of the page's own is as wide as that font says, and its lines as high (GitHub #514): the advances of its letters and what stands between two of
//! them, at the weight, the width and the size that a style asks a variable font for; cut up by unicode-range, drawn larger by size-adjust, and beside the
//! installed fonts of the list. Crane had measured every such text by the next installed font.
//!
//! The rows are in px, with WPT's fonts, and three browsers were asked: `expected` says where they differ, and whose answer a row is then.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const files = [_]struct { []const u8, []const u8 }{
    .{ "Exo-DemiBold.otf", "css/css-fonts/support/fonts/Exo-DemiBold.otf" },
    .{ "Lato-Medium.ttf", "fonts/Lato-Medium.ttf" },
    .{ "Inter-VF.subset.ttf", "css/css-fonts/support/fonts/Inter-VF.subset.ttf" },
    .{ "RobotoExtremo-VF.subset.ttf", "css/css-fonts/support/fonts/RobotoExtremo-VF.subset.ttf" },
    .{ "Exo2-SemiBold.otf", "css/css-fonts/support/fonts/Exo2-SemiBold.otf" },
};

const script =
    \\// `files`: base64 of the fonts by name. Each row: what is measured, its width and height.
    \\globalThis.rows = (async () => {
    \\  const out = [], bytes = (name) => Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0));
    \\  const add = async (family, name, descriptors) => { const face = new FontFace(family, bytes(name), descriptors); document.fonts.add(face); await face.load(); return face; };
    \\  document.body.style.margin = '0';
    \\  const box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'position: absolute; white-space: pre';
    \\  const say = (what, css, text) => { box.style.cssText = 'position: absolute; white-space: pre; ' + css; box.textContent = text; const r = box.getBoundingClientRect(); out.push(`${what}: ${r.width.toFixed(2)} ${r.height.toFixed(2)}`); };
    \\  say('none is there', 'font: 20px exo, monospace', 'To AV');
    \\  await add('exo', 'Exo-DemiBold.otf'); await add('lato', 'Lato-Medium.ttf'); await add('inter', 'Inter-VF.subset.ttf', { weight: '100 900' }); await add('one weight', 'Inter-VF.subset.ttf'); await add('roboto', 'RobotoExtremo-VF.subset.ttf', { weight: '100 900', stretch: '75% 125%' });
    \\  const text = 'Today AV. Yellow Wave, “Tokyo” LT; fjord 1,117.';
    \\  say('exo', 'font: 20px exo, monospace', text);
    \\  say('exo at 13.5px', 'font: 13.5px exo', text);
    \\  say('exo with letter-spacing', 'font: 20px exo; letter-spacing: 1px; word-spacing: 3px', text);
    \\  say('lato', 'font: 16px lato, serif', text);
    \\  say('lato, what it has beyond ASCII', 'font: 16px lato', 'Łódź, Áccent ÀV “V” — Tö');
    \\  say('lato, Cyrillic', 'font: 16px lato', 'Газета «Тхту» AТV');
    \\  for (const weight of [100, 400, 550, 700, 900]) say('inter ' + weight, `font: ${weight} 40px inter`, 'etxetx');
    \\  say('a rule of one weight', 'font: 700 40px "one weight"', 'etxetx');
    \\  say('by a setting', 'font: 40px inter; font-variation-settings: "wght" 700', 'etxetx');
    \\  // What a rule says of the axes, and what it leaves to the font.
    \\  const rule = (family, name, more) => { document.head.appendChild(document.createElement('style')).textContent = `@font-face { font-family: "${family}"; src: url(data:font/ttf;base64,${files[name]}); ${more} }`; return document.fonts.load(`40px "${family}"`, 'e'); };
    \\  await rule('open', 'Inter-VF.subset.ttf', ''); await rule('normal', 'Inter-VF.subset.ttf', 'font-weight: normal'); await rule('part', 'Inter-VF.subset.ttf', 'font-weight: 300 600');
    \\  await rule('set', 'Inter-VF.subset.ttf', 'font-weight: 100 900; font-variation-settings: "wght" 700'); await rule('wide', 'RobotoExtremo-VF.subset.ttf', ''); await rule('narrow', 'RobotoExtremo-VF.subset.ttf', 'font-stretch: normal');
    \\  say('a rule that says no weight', 'font: 700 40px open', 'etxetx');
    \\  say('a rule of weight normal', 'font: 700 40px "normal"', 'etxetx');
    \\  say('a rule of some weights, below', 'font: 100 40px part', 'etxetx');
    \\  say('a rule of some weights, above', 'font: 700 40px part', 'etxetx');
    \\  say('a rule with a setting', 'font: 40px set', 'etxetx');
    \\  say('and the style has one', 'font: 40px set; font-variation-settings: "wght" 400', 'etxetx');
    \\  say('a rule that says no width', 'font: 40px wide; font-stretch: 125%', 'etxetx');
    \\  say('a rule of width normal', 'font: 40px narrow; font-stretch: 125%', 'etxetx');
    \\  say('without optical sizing', 'font: 40px wide; font-optical-sizing: none', 'etxetx');
    \\  for (const size of [10, 40, 100]) say('roboto at ' + size, `font: ${size}px roboto`, 'etxetx');
    \\  say('roboto wide', 'font: 40px roboto; font-stretch: 125%', 'etxetx');
    \\  say('what the font has not', 'font: 40px inter, monospace', 'e-t x');
    \\  say('behind an installed one', 'font: 40px "DejaVu Sans Mono", inter', 'etx');
    \\  say('after a generic one', 'font: 40px monospace, inter', 'etx');
    \\  say('after generic ones that have no font', 'font: 40px ui-rounded, cursive, inter, monospace', 'etx');
    \\  await add('cut', 'Lato-Medium.ttf', { unicodeRange: 'U+61-7A' }); await add('cut', 'Exo-DemiBold.otf', { unicodeRange: 'U+20-60' });
    \\  say('cut by unicode-range', 'font: 20px cut', text);
    \\  document.head.appendChild(document.createElement('style')).textContent = `@font-face { font-family: larger; src: url(data:font/otf;base64,${files['Exo-DemiBold.otf']}); size-adjust: 150%; ascent-override: 80%; descent-override: 30%; line-gap-override: 10% }`;
    \\  await document.fonts.load('20px larger');
    \\  say('size-adjust and overrides', 'font: 20px larger', text);
    \\  say('lines of its own height', 'font: 20px exo; white-space: pre-wrap', 'one\ntwo\nthree');
    \\  say('a line height', 'font: 20px/1.5 lato', 'one');
    \\  // A family of the page's own hides an installed one, whether its font is there or not.
    \\  document.fonts.add(new FontFace('DejaVu Sans Mono', 'url(nowhere.woff)'));
    \\  say('a hidden installed one', 'font: 40px "DejaVu Sans Mono", inter', 'etx'); say('ten zeros of what is behind it', 'font: 20px "DejaVu Sans Mono", lato; width: 10ch', '');
    \\  // Letters that are one glyph: "fi", and in a font of symbols a whole word.
    \\  await add('two', 'Exo2-SemiBold.otf'); const words = 'find the official office offer, afflicted';
    \\  say('ligatures', 'font: 40px two', words); say('without them', 'font: 40px two; font-variant-ligatures: none', words); say('with a letter-spacing', 'font: 40px two; letter-spacing: 1px', words);
    \\  say('switched off', 'font: 40px two; font-feature-settings: "liga" 0', words);
    \\  const symbols = "AAEAAAALAIAAAwAwR1NVQiGSJhoAAANwAAAAnE9TLzJE/0eYAAABOAAAAGBjbWFwAW4CCwAAAdwAAABkZ2x5ZsErwSgAAAJkAAAAaGhlYWRi/ERkAAAAvAAAADZoaGVhBwkGtgAAAPQAAAAkaG10eE" +
    \\  "JoAAAAAAGYAAAARGxvY2EANABOAAACQAAAACRtYXhwABMABgAAARgAAAAgbmFtZcYImcQAAALMAAAAgXBvc3QAAwAAAAADUAAAACAAAQAAAAEAACZuErxfDzz1AAED6AAAAAAAAAAAAAAAAAAAAAAA" +
    \\  "ZAAAA4QDhAAAAAMAAgAAAAAAAAABAAAD6AAAAAAF3AAAAMgDIAABAAAAAAAAAAAAAAAAAAAAEQABAAAAEQAEAAEAAAAAAAIAAAAAAAAAAAAAAAAAAAAAAAMD6AGQAAUABAAAAAAAAAAAAAAAAAAAAA" +
    \\  "AAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAD8/Pz8AAAAgAHcD6AAAAAAD6AAAAAAAAAAAAAAAAAAAAAAAIAANAfQAAAPoAAAD6AAAA+gAAAPoAAAD6AAAA+gAAAPoAAAD6AAAA+gAAAPo" +
    \\  "AAAD6AAAA+gAAAPoAAAD6AAABdwAAAPoAAAAAAACAAAAAwAAABQAAwABAAAAFAAEAFAAAAAQABAAAwAAACAAXwBhAGYAbwB0AHf//wAAACAAXwBhAGQAbwByAHb////s/6z/oP+e/5b/lP+TAAEAAA" +
    \\  "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAANABoAJwA0AAEAZAAAA4QDhAADAAAzESERZAMgA4T8fAAAAQBkAAADhAOEAAMAADMRIRFkAyADhPx8AAABAGQAAAOEA4QA" +
    \\  "AwAAMxEhEWQDIAOE/HwAAAEAZAAAA4QDhAADAAAzESERZAMgA4T8fAAAAAAEADYAAQAAAAAAAQASAAAAAQAAAAAAAgAHABIAAwABBAkAAQAkABkAAwABBAkAAgAOAD1DcmFuZSBUZXN0IFN5bWJvbH" +
    \\  "NSZWd1bGFyAEMAcgBhAG4AZQAgAFQAZQBzAHQAIABTAHkAbQBiAG8AbABzAFIAZQBnAHUAbABhAHIAAAAAAwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAACgAkADIAAkRGTFQADmxh" +
    \\  "dG4ADgAEAAAAAP//AAEAAAABbGlnYQAIAAAAAQAAAAEABAAEAAAAAQAIAAEAVAADAAwALAA6AAEABAAOAA0ABgAGAAUACgALAAQABQAGAAoAAQAGAAIAAQAEAA0ABAAIAAEABgACAAYAFAAQAAYACQ" +
    \\  "ALAAUABAAEAA8AAgAJAAEAAwABAAcACA==";
    \\  const tagged = (tag) => Uint8Array.from(atob(symbols).replace('liga', tag), (c) => c.charCodeAt(0));
    \\  for (const [family, tag] of [['symbols', 'liga'], ['required', 'rlig']]) { const face = new FontFace(family, tagged(tag)); document.fonts.add(face); await face.load(); }
    \\  for (const word of ['star', 'arrow_forward', 'star arrow_forward', 'tv', 'tv_off', 'dtv', 'rest']) say('symbols: ' + word, 'font: 24px symbols', word);
    \\  say('a symbol with a letter-spacing', 'font: 24px symbols; letter-spacing: 2px', 'star'); say('without ligatures', 'font: 24px symbols; font-variant-ligatures: none', 'star'); say('without common ones', 'font: 24px symbols; font-variant-ligatures: no-common-ligatures', 'star');
    \\  say('asked for with a letter-spacing', 'font: 24px symbols; letter-spacing: 2px; font-feature-settings: "liga"', 'star');
    \\  say('required', 'font: 24px required', 'star'); say('required, with a letter-spacing', 'font: 24px required; letter-spacing: 2px', 'star'); say('required, without ligatures', 'font: 24px required; font-variant-ligatures: none', 'star');
    \\  say('in a box that has room for one', 'font: 24px symbols; white-space: normal; overflow-wrap: break-word; width: 30px', 'arrow_forward'); say('as narrow as it goes', 'font: 24px symbols; white-space: normal; overflow-wrap: anywhere; width: min-content', 'arrow_forward');
    \\  box.innerHTML = '<button style="all: unset; font: 24px symbols">tv_off</button>'; box.style.cssText = 'position: absolute; font: 24px symbols'; out.push(`a button of one symbol: ${box.getBoundingClientRect().width.toFixed(2)}`);
    \\  // Generated text.
    \\  document.head.appendChild(document.createElement('style')).textContent = '.of::before { content: "To AV"; font: 20px generated, monospace }'; box.className = 'of';
    \\  const generated = new FontFace('generated', bytes('Exo-DemiBold.otf')); say('generated text', '', ''); document.fonts.add(generated); await generated.load(); say('whose font came', '', ''); document.fonts.delete(generated); say('and is gone', '', ''); box.className = '';
    \\  // One that comes later.
    \\  const late = new FontFace('late', bytes('Exo-DemiBold.otf')); document.fonts.add(late);
    \\  await late.load(); say('one that came', 'font: 20px late', 'To AV');
    \\  document.fonts.delete(late); say('and went', 'font: 20px late, monospace', 'To AV');
    \\  // One whose rule gets another name, while the text stays as it is.
    \\  const again = (what) => { const r = box.getBoundingClientRect(); out.push(`${what}: ${r.width.toFixed(2)} ${r.height.toFixed(2)}`); };
    \\  await rule('first name 1', 'Exo-DemiBold.otf', ''); say('a rule of one name', 'font: 20px "first name 1", monospace', 'To AV'); [...document.styleSheets].at(-1).cssRules[0].style.fontFamily = '"second name 2"'; again('that has another one now');
    \\  box.style.fontFamily = '"second name 2", monospace'; box.offsetWidth; await document.fonts.load('20px "second name 2"', 'To AV'); again('and the text too');
    \\  // Of a family whose font is of another weight: a face of the text's weight that has none of its letters, and one that is no font.
    \\  await add('weights', 'Exo-DemiBold.otf', { weight: '700' }); say('one of another weight', 'font: 20px weights, monospace', 'To AV');
    \\  const ten = document.body.appendChild(document.createElement('div')); ten.style.cssText = 'font: 20px weights, monospace; width: 10ch'; const zeros = (what) => out.push(`ten zeros of ${what}: ${parseFloat(getComputedStyle(ten).width).toFixed(2)}`); zeros('it');
    \\  const its = new FontFace('weights', 'url(nowhere.woff)', { unicodeRange: 'U+4E00-9FFF' }); document.fonts.add(its); again('one of its own weight without its letters');
    \\  document.fonts.delete(its); again('which goes'); const broken = new FontFace('weights', new Uint8Array(8)); document.fonts.add(broken); zeros('the next font'); await broken.loaded.catch(() => 0); again('one that is no font'); zeros('it again');
    \\  // A drawing's text, a field, and a canvas would be the same.
    \\  const svg = document.body.appendChild(document.createElementNS('http://www.w3.org/2000/svg', 'svg')); svg.innerHTML = '<text font-family="exo" font-size="20">Today AV.</text>';
    \\  out.push(`in a drawing: ${svg.firstChild.getComputedTextLength().toFixed(2)}`);
    \\  return out;
    \\})().catch((x) => ['threw ' + x + ' ' + x.stack]);
;

/// Chrome 160 and Firefox 162 on Linux and Safari 27.3's WebKit on a Mac have the same widths, but for these:
/// - "A rule of width normal": `normal` is 100 % (CSS Fonts 4 4.4 and 2.3), so the font goes no wider. So in Firefox and WebKit; Chrome takes it for a rule that says
///   nothing (122.55), though it takes a weight of `normal` for 400.
/// - "One that is no font": the face is "treated as not present in the family" (5.2 step 3), so the text has the one of another weight. So in WebKit
///   (CSSFontFaceSet::fontFace); Chrome and Firefox leave it to the next family of the list (60.22).
/// - A rule of one weight, for a bolder text: the letters are the font's, as in Chrome. Firefox and WebKit draw them bolder by themselves, and wider for it: by 5
///   and by 7 px. The specification says nothing of the width (6.5, `font-synthesis`), and Crane draws nothing.
/// - WebKit has the texts with spaces in Exo and in Lato up to a tenth wider, and a `font-variation-settings` of a rule does nothing there. Firefox has a text of
///   two faces and one with Exo 2's ligatures up to 2.6 px wider, and does not see that a rule has got another name.
/// The heights are those of Chrome on Linux. Firefox rounds a line in another way (Lato's 20, Roboto's 53, the symbols' 28.8), and on a Mac a font's other metrics
/// count: Exo's lines are 27 high there in Chrome and in WebKit.
///
/// Where Crane is off, the last two numbers are by how much it may be, for a reason: a glyph for three letters - "ffi" - counts as those of the first two and of
/// the last two here; Lato's Cyrillic pairs are beyond the room that a face has for them; the pairs of a variable font are those of its own weight; and a line
/// whose letters are of two fonts is as high as both in the browsers.
const expected =
    \\none is there: 60.22 24.00
    \\exo: 409.25 22.00
    \\exo at 13.5px: 276.25 15.00
    \\exo with letter-spacing: 477.25 22.00
    \\lato: 331.84 19.00
    \\lato, what it has beyond ASCII: 176.95 19.00
    \\lato, Cyrillic: 130.53 19.00 4.7
    \\inter 100: 113.08 49.00
    \\inter 400: 117.97 49.00
    \\inter 550: 121.00 49.00
    \\inter 700: 124.00 49.00 0.2
    \\inter 900: 128.02 49.00 0.2
    \\a rule of one weight: 117.97 49.00
    \\by a setting: 124.00 49.00 0.2
    \\a rule that says no weight: 124.00 49.00 0.2
    \\a rule of weight normal: 117.97 49.00
    \\a rule of some weights, below: 116.34 49.00
    \\a rule of some weights, above: 121.98 49.00 0.2
    \\a rule with a setting: 124.00 49.00 0.2
    \\and the style has one: 117.97 49.00
    \\a rule that says no width: 122.55 47.00
    \\a rule of width normal: 100.08 47.00
    \\without optical sizing: 105.00 47.00
    \\roboto at 10: 27.22 11.00
    \\roboto at 40: 100.08 47.00
    \\roboto at 100: 223.83 117.00
    \\roboto wide: 122.55 47.00
    \\what the font has not: 107.61 49.00
    \\behind an installed one: 72.25 46.00
    \\after a generic one: 72.25 46.00
    \\after generic ones that have no font: 59.44 49.00
    \\cut by unicode-range: 415.34 25.00 0.4 3
    \\size-adjust and overrides: 613.88 36.00
    \\lines of its own height: 47.55 66.00
    \\a line height: 33.17 30.00
    \\a hidden installed one: 59.44 49.00
    \\ten zeros of what is behind it: 115.98 0.00
    \\ligatures: 661.64 48.00 2.4
    \\without them: 673.05 48.00
    \\with a letter-spacing: 714.05 48.00
    \\switched off: 673.05 48.00
    \\symbols: star: 24.00 24.00
    \\symbols: arrow_forward: 24.00 24.00
    \\symbols: star arrow_forward: 72.00 24.00
    \\symbols: tv: 36.00 24.00
    \\symbols: tv_off: 24.00 24.00
    \\symbols: dtv: 60.00 24.00
    \\symbols: rest: 96.00 24.00
    \\a symbol with a letter-spacing: 104.00 24.00
    \\without ligatures: 96.00 24.00
    \\without common ones: 96.00 24.00
    \\asked for with a letter-spacing: 26.00 24.00
    \\required: 24.00 24.00
    \\required, with a letter-spacing: 26.00 24.00
    \\required, without ligatures: 24.00 24.00
    \\in a box that has room for one: 30.00 24.00
    \\as narrow as it goes: 24.00 24.00
    \\a button of one symbol: 24.00
    \\generated text: 60.22 24.00
    \\whose font came: 49.70 22.00
    \\and is gone: 60.22 24.00
    \\one that came: 49.70 22.00
    \\and went: 60.22 24.00
    \\a rule of one name: 49.70 22.00
    \\that has another one now: 60.22 24.00
    \\and the text too: 49.70 22.00
    \\one of another weight: 49.70 22.00
    \\ten zeros of it: 126.98
    \\one of its own weight without its letters: 60.22 24.00
    \\which goes: 49.70 22.00
    \\ten zeros of the next font: 120.41
    \\one that is no font: 49.70 22.00
    \\ten zeros of it again: 126.98
    \\in a drawing: 85.23
;

/// The page has the fonts' files, by their names, in `files`.
pub fn giveFiles(page: helpers.Page) !void {
    try page.run("globalThis.files = {};");
    for (files) |file| {
        var name: [256]u8 = undefined;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.bufPrint(&name, "tests/wpt/{s}", .{file[1]}), testing.allocator, .limited(4 << 20));
        defer testing.allocator.free(bytes);
        const encoder = std.base64.standard.Encoder;
        const text = try testing.allocator.alloc(u8, encoder.calcSize(bytes.len));
        defer testing.allocator.free(text);
        const source = try std.fmt.allocPrint(testing.allocator, "files['{s}'] = '{s}';", .{ file[0], encoder.encode(text, bytes) });
        defer testing.allocator.free(source);
        try page.run(source);
    }
}

/// The width and the height at the end of a row, or its width alone; and by how much each may be another.
fn numbersOf(row: []const u8) ![4]f64 {
    var words = std.mem.splitScalar(u8, row[(std.mem.lastIndexOf(u8, row, ": ") orelse return error.NoNumbers) + 2 ..], ' ');
    var numbers: [4]f64 = @splat(0);
    for (&numbers, 0..) |*number, i| number.* = try std.fmt.parseFloat(f64, words.next() orelse if (i == 0) return error.NoNumbers else break);
    return numbers;
}

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try giveFiles(page);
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
        const b = numbersOf(got) catch @as([4]f64, @splat(std.math.nan(f64)));
        // (A line of fifty letters that are each rounded to 1/2048 em, and the browsers' to a hundredth of a px.)
        if (@abs(a[0] - b[0]) <= @max(a[2], 0.1) and @abs(a[1] - b[1]) <= a[3]) continue;
        off += 1;
        std.debug.print("want {s}\n got {s}\n", .{ want, got });
    }
    try testing.expectEqual(0, off);
}

test "a text in a font of the page's own is as wide as the font says, and its lines as high" {
    try helpers.onFreshThread(rows);
}

/// How many boxes the page has had laid out.
fn layoutsOf(page: helpers.Page) !u64 {
    return platform.adapter.layoutBoxLayouts(html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform);
}

/// What `change` costs on a page of 300 paragraphs in Arial and three in `late`, once it is measured: how many boxes are laid out.
const changes = [_]struct { what: []const u8, change: []const u8, boxes: u64 }{
    // (Three paragraphs and their texts, and the three boxes around them.)
    .{ .what = "the font of three texts comes", .change = "document.fonts.add(late);", .boxes = 9 },
    .{ .what = "a font comes that no text names", .change = "document.fonts.add(new FontFace('nobody', bytes('Lato-Medium.ttf')));", .boxes = 0 },
    .{ .what = "one that has not loaded yet, of a family that no text names", .change = "document.fonts.add(new FontFace('neither', 'url(nowhere.woff)'));", .boxes = 0 },
    // (Its letters are none of the texts'. Until it has loaded nothing says that it is there.)
    .{ .what = "one that has not loaded, of a family that every text names and nobody has installed", .change = "document.fonts.add(new FontFace('everybody', 'url(nowhere.woff)', { unicodeRange: 'U+4E00-9FFF' }));", .boxes = 0 },
    .{ .what = "a second face of the family, of a weight that no text has", .change = "document.fonts.add(new FontFace('late', bytes('Inter-VF.subset.ttf'), { weight: '700' }));", .boxes = 0 },
    .{ .what = "the font of the three goes", .change = "document.fonts.delete(late);", .boxes = 9 },
    // (A name that is no list of words, which a style writes as a string.)
    .{ .what = "the font of three texts comes, whose name is in quotes", .change = "document.fonts.add(globalThis.quoted = new FontFace('late sans 3', bytes('Exo-DemiBold.otf')));", .boxes = 9 },
    .{ .what = "and goes", .change = "document.fonts.delete(quoted);", .boxes = 9 },
    .{ .what = "it comes again", .change = "document.fonts.add(quoted);", .boxes = 9 },
    .{ .what = "its family is another one, which three other texts have", .change = "quoted.family = 'late';", .boxes = 18 },
};

fn comes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try giveFiles(page);
    try page.run(
        \\globalThis.bytes = (name) => Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0)); globalThis.late = new FontFace('late', bytes('Exo-DemiBold.otf'));
        \\document.body.style.font = '16px everybody, arial'; document.body.innerHTML = '<p>a text in Arial, <b>of two parts</b></p>'.repeat(300) + '<div style="font-family: late, arial">' + '<p>To AV</p>'.repeat(3) + '</div>' + '<div style="font-family: \'Late Sans 3\', arial">' + '<p>To AV</p>'.repeat(3) + '</div>';
        \\document.body.offsetHeight;
    );
    try page.settle();
    for (changes) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        const before = try layoutsOf(page);
        try page.run(row.change);
        try page.settle();
        try page.run("document.body.offsetHeight;");
        const boxes = try layoutsOf(page) - before;
        if (boxes > row.boxes) std.debug.print("{d} boxes laid out\n", .{boxes});
        try testing.expect(boxes <= row.boxes and (boxes != 0) == (row.boxes != 0));
    }
}

test "a font that comes or goes has the texts laid out again whose list names it, and no other" {
    try helpers.onFreshThread(comes);
}

/// Each weight is a list of fonts of its own, and a page has 600: more than are kept when no layout has them. (A Debug build compares every layout with one of the
/// whole page, whose texts have the same fonts.)
fn many() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try giveFiles(page);
    try page.run(
        \\globalThis.late = new FontFace('exo', Uint8Array.from(atob(files['Exo-DemiBold.otf']), (c) => c.charCodeAt(0))); document.fonts.add(late); globalThis.ready = false; late.load().then(() => { ready = true; });
        \\document.body.innerHTML = Array.from({ length: 600 }, (_, i) => `<p style="font: ${i + 1} 16px exo"><b style="font-weight: inherit">To AV</b></p>`).join('');
    );
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate("String(ready)");
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) break;
        try give.check("the font");
        try page.turn();
    }
    const widths = "globalThis.widths = () => String(new Set([...document.querySelectorAll('b')].map((b) => b.getBoundingClientRect().width.toFixed(2))).size);";
    try page.run(widths);
    for ([_][]const u8{ "", "for (const b of document.querySelectorAll('b')) b.textContent = 'To AVA';", "document.body.style.width = '300px';" }) |change| {
        try page.run(change);
        const got = try page.evaluate("widths()");
        defer testing.allocator.free(got);
        // One font at every weight.
        try testing.expectEqualStrings("1", got);
    }
}

test "a page with more lists of fonts than are kept" {
    try helpers.onFreshThread(many);
}

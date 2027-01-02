//! The features of a font that move a letter by itself (`GPOS`, lookup type 1): `font-feature-settings: "palt"`, which the sheets of Japanese pages ask for, and "halt" and "cpsp" (CSS Fonts 4 7.2; GitHub #1665).
//! Crane had every letter as wide as without. Fractions, whose digits go by what stands beside each, were as wide as plain digits. And a page that asks for more than two dozen sets of features has each of them.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

fn open() !helpers.Page {
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    errdefer page.close();
    for ([_][2][]const u8{
        .{ "noto", "tests/wpt/fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt.otf" },
        .{ "linux", "tests/wpt/css/css-fonts/support/fonts/LinLibertine_Re-4.7.5.woff" },
    }) |own| {
        const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, own[1], allocator, .limited(4 << 20));
        defer allocator.free(font);
        const encoder = std.base64.standard.Encoder;
        const text = try allocator.alloc(u8, encoder.calcSize(font.len));
        defer allocator.free(text);
        const source = try std.mem.concat(allocator, u8, &.{ "globalThis.", own[0], " = Uint8Array.from(atob('", encoder.encode(text, font), "'), (c) => c.charCodeAt(0));" });
        defer allocator.free(source);
        try page.run(source);
    }
    try page.run(
        \\var said = 'nothing';
        \\(async () => { for (const name of ['noto', 'linux']) { const face = new FontFace(name, globalThis[name]); document.fonts.add(face); await face.load(); } said = 'there'; })().catch((e) => { said = String(e); });
    );
    try page.settle();
    return page;
}

/// As in Chrome 160, Firefox 162 and Safari 27.3, which are within a tenth of a px of one another; but that Safari has "palt" and "halt" together as "halt" alone.
fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run(
        \\const wide = (text, css) => { const s = document.createElement('span'); s.style.cssText = 'font: 100px noto; white-space: pre; position: absolute; text-spacing-trim: space-all;' + css; s.textContent = text; document.body.append(s); const w = s.getBoundingClientRect().width; s.remove(); return Math.round(w); };
        \\const rows = ['', 'font-feature-settings: "palt"', 'font-feature-settings: "halt"', 'font-feature-settings: "palt" 0', 'font-feature-settings: "palt", "halt"', 'font-feature-settings: "vpal"'].map((css) => `${css}: ${['「', '、', '「１２」', '（５）、', '＃'].map((text) => wide(text, css)).join(' ')}`);
        \\rows.push(Math.round(10 * (wide('ABCDEFGHIJKLMNOPQRST', 'font: 100px linux; font-kerning: none; font-feature-settings: "cpsp"') - wide('ABCDEFGHIJKLMNOPQRST', 'font: 100px linux; font-kerning: none'))) / 10);
        \\// Each of forty sets, and then the one that is another width.
        \\for (let i = 0; i < 40; i++) wide('「', `font-feature-settings: "ss${i + 10}"`);
        \\rows.push(wide('「', 'font-feature-settings: "palt", "ss99"'));
        \\said = `${said}\n${rows.join('\n')}`;
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\there
        \\: 100 100 400 400 100
        \\font-feature-settings: "palt": 50 50 252 226 82
        \\font-feature-settings: "halt": 50 50 300 250 100
        \\font-feature-settings: "palt" 0: 100 100 400 400 100
        \\font-feature-settings: "palt", "halt": 0 0 152 76 82
        \\font-feature-settings: "vpal": 100 100 400 400 100
        \\10
        \\50
    , answer);
}

test "a text is as wide as a feature that moves its letters makes it" {
    try helpers.onFreshThread(widths);
}

/// The first and the last column of a picture of `text` that has ink.
fn inkOf(page: helpers.Page, css: []const u8, text: []const u8) ![2]usize {
    const source = try std.fmt.allocPrint(testing.allocator, "document.body.style.margin = 0; document.body.innerHTML = `<p style='margin: 0; font: 100px/120px noto; white-space: pre; text-spacing-trim: space-all; {s}'>{s}</p>`", .{ css, text });
    defer testing.allocator.free(source);
    try page.run(source);
    try page.settle();
    const area: platform.Rect = .{ .width = 200, .height = 150 };
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    const seen = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(seen);
    var first: ?usize = null;
    var last: usize = 0;
    for (0..200) |x| {
        const has_ink = for (0..150) |y| {
            if (seen[(y * 200 + x) * 4] < 128) break true;
        } else false;
        if (!has_ink) continue;
        first = first orelse x;
        last = x;
    }
    return .{ first orelse return error.NoInk, last };
}

fn places() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // The ink of "「" begins 650 thousandths of an em from where the letter does, and "palt" moves it 481 to the left; "halt" 500.
    try testing.expectEqual(65, (try inkOf(page, "", "「"))[0]);
    try testing.expectEqual(17, (try inkOf(page, "font-feature-settings: \"palt\"", "「"))[0]);
    try testing.expectEqual(15, (try inkOf(page, "font-feature-settings: \"halt\"", "「"))[0]);
    // And the next letter stands where the first one ends.
    try testing.expectEqual(67, (try inkOf(page, "font-feature-settings: \"palt\"", "<span style='color: transparent'>「</span>「"))[0]);
}

test "a letter is drawn where a feature moves it" {
    try helpers.onFreshThread(places);
}

/// Within a tenth of a px as in Chrome 160, Firefox 162 and Safari 27.3, but for U+2044, which the first two have as a fraction without being asked.
fn fractionWidths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run(
        \\const span = (text, css) => { const s = document.createElement('span'); s.style.cssText = `font: 100px linux; white-space: pre; position: absolute; ${css}`; s.textContent = text; document.body.append(s); return s; };
        \\const tenths = (n) => Math.round(10 * n) / 10;
        \\const wide = (text, css) => { const s = span(text, css), w = s.getBoundingClientRect().width; s.remove(); return tenths(w); };
        \\const edges = (text, css) => { const s = span(text, css), out = []; for (let i = 0; i < text.length; i++) { const r = document.createRange(); r.setStart(s.firstChild, i); r.setEnd(s.firstChild, i + 1); out.push(tenths(r.getBoundingClientRect().right - s.getBoundingClientRect().left)); } s.remove(); return out.join(' '); };
        \\const on = 'font-variant-numeric: diagonal-fractions', rows = [];
        \\for (const css of ['', on, 'font-feature-settings: "frac"', `${on}; letter-spacing: 10px`, `${on}; font-variant-ligatures: none`, `${on}; direction: rtl`, 'font-variant-numeric: stacked-fractions'])
        \\  rows.push(`${css}: ${['1/2', '1/2 13/48', '1234567890', 'a1/2b', '1/8', '3/4, 5', '1.5/2', '7'].map((text) => wide(text, css)).join(' ')}`);
        \\for (const text of ['1/2', '13/48', 'a1/2b']) rows.push(edges(text, on));
        \\// In words that a line may end between, in a field, and in one that is wider than a font is asked for at once.
        \\const p = document.createElement('p'); p.style.cssText = `font: 100px linux; margin: 0; width: 150px; ${on}`; p.textContent = '1/2 13/48'; document.body.append(p); rows.push(p.getBoundingClientRect().height > wide('7', '') * 4 ? 'two lines' : 'one line'); p.remove();
        \\rows.push(wide('12345'.repeat(20), on) > 2000);
        \\said = `${said}\n${rows.join('\n')}`;
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\there
        \\: 120.3 353.6 439.9 215.3 120.3 211.3 186.3 44
        \\font-variant-numeric: diagonal-fractions: 65.8 218 320.3 160.8 65.8 156.8 131.8 44
        \\font-feature-settings: "frac": 65.8 218 320.3 160.8 65.8 156.8 131.8 44
        \\font-variant-numeric: diagonal-fractions; letter-spacing: 10px: 95.8 308 420.3 210.8 95.8 216.8 181.8 54
        \\font-variant-numeric: diagonal-fractions; font-variant-ligatures: none: 65.8 218 320.3 160.8 65.8 156.8 131.8 44
        \\font-variant-numeric: diagonal-fractions; direction: rtl: 65.8 218 320.3 160.8 65.8 156.8 131.8 44
        \\font-variant-numeric: stacked-fractions: 120.3 353.6 439.9 215.3 120.3 211.3 186.3 44
        \\30.7 35.1 65.8
        \\30.7 61.4 65.8 96.5 127.2
        \\45.7 76.4 80.8 111.5 160.8
        \\two lines
        \\true
    , answer);
}

test "a number is as wide as its font has it as a fraction, and each digit of it" {
    try helpers.onFreshThread(fractionWidths);
}

fn fractionPlaces() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    const css = "font-family: linux; font-variant-numeric: diagonal-fractions";
    // All of it is within its width, and there is as much between the first digit and the stroke as its place says.
    const whole = try inkOf(page, css, "1/2");
    try testing.expect(whole[1] < 66 and whole[1] > 55);
    // The last digit alone stands where it does in the whole.
    const last = try inkOf(page, css, "<span style='color: transparent'>1/2</span>7");
    try testing.expect(last[0] >= 66 and last[0] < 72);
}

test "a fraction is drawn within its width" {
    try helpers.onFreshThread(fractionPlaces);
}

/// WPT css/css-ruby/ruby-overhang-spaces-020.html, whose two pages both had full brackets as long as "halt" did nothing. Chrome 160 alone has `ruby-overhang: spaces`.
fn halvedBesideRuby() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run(
        \\const wide = (css, before, behind) => { const d = document.createElement('div'); d.style.cssText = `font: 20px noto; position: absolute; white-space: nowrap; text-spacing-trim: space-all; ruby-overhang: spaces; ruby-align: center`; d.innerHTML = `あ<i style='font-style: normal; ${css}'>${before}</i><ruby>あ<rt>ああああああああ</rt></ruby><i style='font-style: normal; ${css}'>${behind}</i>あ`; document.body.append(d); const w = d.getBoundingClientRect().width; d.remove(); return Math.round(10 * w) / 10; };
        \\const halt = 'font-feature-settings: "halt"', rows = [];
        \\// The small text is four em wide over one. Beside full brackets it goes over their empty halves, and halved ones have none.
        \\for (const [before, behind] of [['）', '（'], ['。', '「'], ['（', '）'], ['・', '・']]) rows.push(`${before}${behind} ${wide('', before, behind)} ${wide(halt, before, behind)}`);
        \\said = `${said}\n${rows.join('\n')}`;
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\there
        \\）（ 140 140
        \\。「 140 140
        \\（） 160 140
        \\・・ 150 140
    , answer);
}

test "the small text of a ruby goes over the empty half of a bracket, and over none that a feature took away" {
    try helpers.onFreshThread(halvedBesideRuby);
}

/// `text-spacing-trim` (CSS Text 4, 8.5; GitHub #2657). The widths and the edges of each letter are Chrome 160's, but for `trim-both` and `trim-all`, which it does
/// not know: those are as the specification has them. Firefox 162 and Safari 27.3 do not know the property, and have everything as with `space-all`.
fn trimmedWidths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run(
        \\const box = (html, css) => { const s = document.createElement('div'); s.style.cssText = `font: 100px noto; white-space: pre; position: absolute; ${css}`; s.innerHTML = html; document.body.append(s); return s; };
        \\const wide = (html, css) => { const s = box(html, css), r = s.getBoundingClientRect(); s.remove(); return Math.round(css.includes('vertical') ? r.height : r.width); };
        \\const edges = (html, css) => { const s = box(html, css), all = s.getBoundingClientRect(), out = [], texts = document.createTreeWalker(s, NodeFilter.SHOW_TEXT);
        \\  while (texts.nextNode()) { const node = texts.currentNode; for (let i = 0; i < node.length; i++) { const r = document.createRange(); r.setStart(node, i); r.setEnd(node, i + 1); const b = r.getBoundingClientRect(); out.push(`${node.data[i]}${Math.round(b.left - all.left)}-${Math.round(b.right - all.left)}${b.top - all.top > 50 ? '(2)' : ''}`); } }
        \\  s.remove(); return out.join(' '); };
        \\const pairs = ['国（（国', '国（）国', '国）（国', '国））国', '国）・国', '国）　国', '国・（国', '国　（国', '（国', '国）', '国。（国', '国。）国', '国：）国', '国）<span>（国</span>', '国<span>）</span>）国'], rows = [];
        \\for (const css of ['', 'text-spacing-trim: space-all', 'text-spacing-trim: trim-start', 'text-spacing-trim: trim-both', 'text-spacing-trim: trim-all', 'writing-mode: vertical-rl', 'font-feature-settings: "halt"', 'font-kerning: none'])
        \\  rows.push(`${css}: ${pairs.map((text) => wide(text, css)).join(' ')}`);
        \\for (const css of ['"halt"', '"palt"', '"vhal"', '"vpal"']) rows.push(`down, ${css}: ${['国（（国', '（国', '「１２」'].map((text) => wide(text, `writing-mode: vertical-rl; text-spacing-trim: space-all; font-feature-settings: ${css}`)).join(' ')}`);
        \\for (const [html, css] of [['国））（国', ''], ['国）<span>（国</span>', ''], ['国<span>）</span>）国', ''], ['国国国）国国国）', 'width: 400px; white-space: normal'], ['国国国）国国国）', 'width: 350px; white-space: normal'], ['（国国国（国国国', 'width: 400px; white-space: normal'],
        \\  ['（国国国（国国国', 'width: 400px; white-space: normal; text-spacing-trim: trim-start'], ['（国国国（国国国', 'width: 400px; white-space: normal; text-spacing-trim: space-first']]) rows.push(`${html} ${css} | ${edges(html, css)}`);
        \\// The narrowest and the widest that a box is for its text; an element's padding between two marks, which is none for them, a picture, and a larger mark behind a smaller one, where that one loses its half.
        \\for (const css of ['width: min-content', 'width: max-content', 'width: min-content; text-spacing-trim: trim-start', 'width: max-content; text-spacing-trim: trim-start']) rows.push(`${css}: ${['国）国', '（国', '国）（国', '国））国', '）（', '国）'].map((text) => wide(text, `white-space: normal; ${css}`)).join(' ')}`);
        \\rows.push(['国）<span style="padding-left: 20px">（国</span>', '国）<img style="width: 0">（国', '国）<br>（国', '国）<wbr>（国', '国）<span style="font-size: 150px">（国</span>', '<span style="font-size: 150px">国）</span>（国'].map((text) => wide(text, '')).join(' '));
        \\const c = document.createElement('canvas').getContext('2d'), i = document.createElement('input'); c.font = '100px noto'; i.style.cssText = 'font: 100px noto; width: 100px; border: 0; padding: 0'; i.value = '国）（国国'; document.body.append(i);
        \\// At the end of a line that lacks half a letter a bracket gives its half up, and a full stop, a comma and a colon do not (docs/deviations.md).
        \\rows.push(['）', '」', '、', '。', '：'].map((mark) => edges(`国国国${mark}国国`, 'width: 350px; white-space: normal').split(' ').filter((one) => !one.includes('(2)')).length).join(' '));
        \\// By the letters that the font has for the language: a colon and a comma in the middle of their square are none that close, and the quotation marks of Japanese are narrow.
        \\for (const language of ['ja', 'zh-hans', 'zh-hant']) rows.push(`${language}: ${['国：）国', '国、）国', '国）”（国'].map((text) => wide(`<span lang=${language}>${text}</span>`, '')).join(' ')}`);
        \\// Two elements of one style in two languages, at the same time.
        \\const two = box('<div lang=ja>国：）国</div><div lang=zh-hans>国：）国</div><div lang=zh-hant>国。）国</div>', 'width: max-content'); rows.push([...two.children].map((one) => { const r = document.createRange(); r.selectNodeContents(one); return Math.round(r.getBoundingClientRect().width); }).join(' ')); two.remove();
        \\// Each letter upright takes an em of a line that goes down, and half of one where "vhal" says so.
        \\rows.push(['', 'text-spacing-trim: space-all; font-feature-settings: "vhal"', 'text-spacing-trim: space-all'].map((css) => wide('国）（国', `writing-mode: vertical-rl; text-orientation: upright; ${css}`)).join(' '));
        \\// For traditional Chinese a colon stands on a line that goes down as it does along one, and the font has no half of it then.
        \\rows.push(['ja', 'zh-hant'].map((language) => wide(`<span lang=${language}>国：（国</span>`, 'writing-mode: vertical-rl')).join(' '));
        \\// A quotation mark that opens begins a line in Chinese, and may lose its half there, where nothing follows it too.
        \\for (const language of ['ja', 'zh-hans']) { const s = box('国国国国“', 'width: 400px; white-space: normal; text-spacing-trim: trim-start'); s.lang = language; const r = document.createRange(); r.setStart(s.firstChild, 4); r.setEnd(s.firstChild, 5); const mark = r.getBoundingClientRect(); rows.push(`${language} “ ${Math.round(mark.left - s.getBoundingClientRect().left)} ${Math.round(mark.width)}`); s.remove(); }
        \\{ const s = box('国国国「“', 'width: 400px; white-space: normal; text-spacing-trim: space-all'); s.lang = 'zh-hans'; const r = document.createRange(); r.setStart(s.firstChild, 3); r.setEnd(s.firstChild, 5); rows.push(`「“ on ${new Set([...r.getClientRects()].map((one) => one.top)).size} line`); s.remove(); }
        \\rows.push(`in a canvas ${Math.round(c.measureText('国）（国').width)}, in a field ${i.scrollWidth}`);
        \\said = `${said}\n${rows.join('\n')}`;
    );
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\there
        \\: 350 400 350 350 350 350 350 350 200 200 350 350 400 350 350
        \\text-spacing-trim: space-all: 400 400 400 400 400 400 400 400 200 200 400 400 400 400 400
        \\text-spacing-trim: trim-start: 350 400 350 350 350 350 350 350 150 200 350 350 400 350 350
        \\text-spacing-trim: trim-both: 350 400 350 350 350 350 350 350 150 150 350 350 400 350 350
        \\text-spacing-trim: trim-all: 300 300 300 300 300 350 300 350 150 150 300 300 300 300 300
        \\writing-mode: vertical-rl: 350 400 350 350 350 350 350 350 200 200 350 350 400 350 350
        \\font-feature-settings: "halt": 300 300 300 300 300 350 300 350 150 150 300 300 300 300 300
        \\font-kerning: none: 350 400 350 350 350 350 350 350 200 200 350 350 400 350 350
        \\down, "halt": 400 200 400
        \\down, "palt": 400 200 400
        \\down, "vhal": 300 150 300
        \\down, "vpal": 300 150 284
        \\国））（国  | 国0-100 ）100-150 ）150-250 （250-300 国300-400
        \\国）<span>（国</span>  | 国0-100 ）100-200 （200-250 国250-350
        \\国<span>）</span>）国  | 国0-100 ）100-150 ）150-250 国250-350
        \\国国国）国国国） width: 400px; white-space: normal | 国0-100 国100-200 国200-300 ）300-400 国0-100(2) 国100-200(2) 国200-300(2) ）300-400(2)
        \\国国国）国国国） width: 350px; white-space: normal | 国0-100 国100-200 国200-300 ）300-350 国0-100(2) 国100-200(2) 国200-300(2) ）300-350(2)
        \\（国国国（国国国 width: 400px; white-space: normal | （0-100 国100-200 国200-300 国300-400 （0-100(2) 国100-200(2) 国200-300(2) 国300-400(2)
        \\（国国国（国国国 width: 400px; white-space: normal; text-spacing-trim: trim-start | （0-50 国50-150 国150-250 国250-350 （0-50(2) 国50-150(2) 国150-250(2) 国250-350(2)
        \\（国国国（国国国 width: 400px; white-space: normal; text-spacing-trim: space-first | （0-100 国100-200 国200-300 国300-400 （0-50(2) 国50-150(2) 国150-250(2) 国250-350(2)
        \\width: min-content: 200 200 200 250 100 200
        \\width: max-content: 300 200 350 350 150 200
        \\width: min-content; text-spacing-trim: trim-start: 200 150 200 250 100 200
        \\width: max-content; text-spacing-trim: trim-start: 300 150 350 350 150 200
        \\370 400 200 400 450 450
        \\4 4 2 2 2
        \\ja: 400 350 398
        \\zh-hans: 350 350 400
        \\zh-hant: 400 400 400
        \\400 350 400
        \\350 300 400
        \\350 400
        \\ja “ 100 48
        \\zh-hans “ 0 50
        \\「“ on 1 line
        \\in a canvas 350, in a field 450
    , answer);
}

test "one of two empty halves beside one another is taken away, and one at the edge of a line where the style says so" {
    try helpers.onFreshThread(trimmedWidths);
}

/// Where a line may end before a quotation mark that opens, behind ideographs and with nothing behind it (UAX #14, LB19a; GitHub #2657): four of them and the mark in a box that is four wide. In Chrome 160 before “ in Chinese, if the font
/// has it as wide as an ideograph, whatever `text-spacing-trim` says, whether it is in the same element, and where a feature takes its empty half away; and not before ‘. In Safari 27.3 before both marks in every language and font, and in
/// Firefox 162 before none. Here ‘, which opens what is quoted in a quotation, is as “ is. By CSS Text 4 8.5 the property says how wide the marks are, and nothing of where a line may end.
fn openingQuotes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    try page.run(
        \\const rows = [];
        \\for (const family of ['noto', 'serif']) for (const trim of ['normal', 'space-all', 'space-first', 'trim-start']) {
        \\  const out = [];
        \\  for (const language of ['zh-hans', 'zh-hant', 'ja', 'en']) for (const mark of ['“', '‘']) for (const html of [`国国国国${mark}`, `国国国国<i style="font-style: normal">${mark}</i>`, `国国国国<i style='font-style: normal; font-feature-settings: "halt"'>${mark}</i>`]) {
        \\    const s = document.createElement('div'); s.lang = language; s.style.cssText = `font: 20px ${family}; width: 4em; text-spacing-trim: ${trim}`; s.innerHTML = html; document.body.append(s);
        \\    const r = document.createRange(); r.setStart(s.firstChild, 3); r.setEnd(s.firstChild, 4); const last = r.getBoundingClientRect(), box = s.getBoundingClientRect();
        \\    out.push(last.left - box.left > 50 && box.height > last.height * 1.5 ? 'before it' : 'no'); s.remove();
        \\  }
        \\  rows.push(`${family} ${trim}: ${['“', 'apart', 'halved', '‘', 'apart', 'halved'].map((name, n) => `${name} ${[0, 1, 2, 3].map((l) => out[6 * l + n] === 'no' ? '-' : ['hans', 'hant', 'ja', 'en'][l]).join(' ')}`).join(', ')}`);
        \\}
        \\said = rows.join('\n');
    );
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\noto normal: “ hans hant - -, apart hans hant - -, halved hans hant - -, ‘ hans hant - -, apart hans hant - -, halved hans hant - -
        \\noto space-all: “ hans hant - -, apart hans hant - -, halved hans hant - -, ‘ hans hant - -, apart hans hant - -, halved hans hant - -
        \\noto space-first: “ hans hant - -, apart hans hant - -, halved hans hant - -, ‘ hans hant - -, apart hans hant - -, halved hans hant - -
        \\noto trim-start: “ hans hant - -, apart hans hant - -, halved hans hant - -, ‘ hans hant - -, apart hans hant - -, halved hans hant - -
        \\serif normal: “ - - - -, apart - - - -, halved - - - -, ‘ - - - -, apart - - - -, halved - - - -
        \\serif space-all: “ - - - -, apart - - - -, halved - - - -, ‘ - - - -, apart - - - -, halved - - - -
        \\serif space-first: “ - - - -, apart - - - -, halved - - - -, ‘ - - - -, apart - - - -, halved - - - -
        \\serif trim-start: “ - - - -, apart - - - -, halved - - - -, ‘ - - - -, apart - - - -, halved - - - -
    , answer);
}

test "a line may end before “ and ‘ in Chinese where those are as wide as an ideograph, whatever `text-spacing-trim` says" {
    try helpers.onFreshThread(openingQuotes);
}

/// The pixels of `text` in `css`, which the caller frees.
fn pictureOf(page: helpers.Page, css: []const u8, text: []const u8) ![]u8 {
    const source = try std.fmt.allocPrint(testing.allocator, "document.body.style.margin = 0; document.body.innerHTML = `<style>i {{ font-style: normal; font-feature-settings: \"halt\", \"vhal\" }}</style><div lang=ja style='font: 40px/50px noto; width: 200px; height: 150px; {s}'>{s}</div>`", .{ css, text });
    defer testing.allocator.free(source);
    try page.run(source);
    try page.settle();
    const area: platform.Rect = .{ .width = 200, .height = 150 };
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    return html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
}

fn trimmedPictures() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    var wrong: usize = 0;
    // A text, and the same with what is trimmed written out.
    for ([_][2][]const u8{
        .{ "国（（国", "国（<i>（</i>国" },
        .{ "国））国", "国<i>）</i>）国" },
        .{ "国）（国", "国）<i>（</i>国" },
        .{ "国）・国", "国<i>）</i>・国" },
        .{ "国。「国", "国。<i>「</i>国" },
        .{ "国）<b style='font-weight: normal'>（国</b>", "国）<i>（</i>国" },
    }) |row| for ([_][]const u8{ "", "writing-mode: vertical-rl; " }) |mode| {
        errdefer std.debug.print("{s} {s}\n", .{ mode, row[0] });
        var css: [96]u8 = undefined;
        const seen = try pictureOf(page, mode, row[0]);
        defer testing.allocator.free(seen);
        const wanted = try pictureOf(page, try std.fmt.bufPrint(&css, "{s}text-spacing-trim: space-all", .{mode}), row[1]);
        defer testing.allocator.free(wanted);
        const plain = try pictureOf(page, try std.fmt.bufPrint(&css, "{s}text-spacing-trim: space-all", .{mode}), row[0]);
        defer testing.allocator.free(plain);
        if (!std.mem.eql(u8, seen, wanted) or std.mem.eql(u8, seen, plain)) {
            std.debug.print("{s}{s}: as written out {}, as without {}\n", .{ mode, row[0], std.mem.eql(u8, seen, wanted), std.mem.eql(u8, seen, plain) });
            wrong += 1;
        }
    };
    try testing.expectEqual(0, wrong);
}

test "a mark without its empty half is drawn as the font has it, along a line and down one" {
    try helpers.onFreshThread(trimmedPictures);
}

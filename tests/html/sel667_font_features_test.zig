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

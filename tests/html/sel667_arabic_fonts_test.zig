//! Arabic in the fonts that a page brings (GitHub #1588): a word is as wide as the font has it, whose rules make two glyphs of a letter, look at the letters around it and move those beside one another
//! (src/picture/glyphs/arabic.zig). Crane had the letters apart in five of the fonts that pages use the most.
//!
//! The widths are those of Chrome 160, Firefox 162 and Safari 27.3 at 100px, which agree to 0.02px in all of them. The fonts: tests/platform/fixtures/fonts/README.md, and one of web-platform-tests.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = testing.allocator;

const texts = [_][]const u8{ "السلام عليكم ورحمة الله وبركاته", "الله", "عليكم", "ورحمة", "السلا", "لام", "ا" };

const Font = struct { name: []const u8, file: []const u8, widths: [texts.len]f64 };

const fonts = [_]Font{
    .{ .name = "Noto Naskh", .file = "tests/wpt/fonts/noto/NotoNaskhArabic-regular.woff2", .widths = .{ 1126.63, 119.00, 209.67, 235.66, 172.27, 100.64, 23.78 } },
    .{ .name = "Noto Sans", .file = "tests/platform/fixtures/fonts/arabic-sans.ttf", .widths = .{ 1198.81, 128.41, 224.61, 242.70, 194.70, 106.61, 23.81 } },
    .{ .name = "Mada", .file = "tests/platform/fixtures/fonts/arabic-mada.ttf", .widths = .{ 1118.50, 105.91, 219.50, 218.41, 145.11, 104.20, 20.00 } },
    .{ .name = "Reem Kufi", .file = "tests/platform/fixtures/fonts/arabic-kufi.ttf", .widths = .{ 1149.61, 116.00, 280.50, 216.41, 157.00, 96.31, 22.00 } },
    .{ .name = "Amiri", .file = "tests/platform/fixtures/fonts/arabic-amiri.ttf", .widths = .{ 981.20, 95.41, 152.41, 190.81, 165.11, 109.41, 21.70 } },
};

/// Font `index` is the page's, by the family `f<index>`.
fn bring(page: helpers.Page, index: usize) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, fonts[index].file, a, .limited(1 << 20));
    defer a.free(bytes);
    const room = try a.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
    defer a.free(room);
    const script = try std.fmt.allocPrint(a, "globalThis.brought = null; new FontFace('f{d}', Uint8Array.from(atob('{s}'), (c) => c.charCodeAt(0))).load().then((face) => {{ document.fonts.add(face); brought = 'yes'; }}, (x) => {{ brought = 'threw ' + x; }});", .{ index, std.base64.standard.Encoder.encode(room, bytes) });
    defer a.free(script);
    try page.run(script);
    const give: give_up.Deadline = .default();
    while (true) {
        const said = try page.evaluate("String(brought)");
        defer a.free(said);
        if (!std.mem.eql(u8, said, "null")) return testing.expectEqualStrings("yes", said);
        try give.check("the font");
        try page.turn();
    }
}

fn widthOf(page: helpers.Page, comptime format: []const u8, arguments: anytype) !f64 {
    const script = try std.fmt.allocPrint(a, format, arguments);
    defer a.free(script);
    const said = try page.evaluate(script);
    defer a.free(said);
    return std.fmt.parseFloat(f64, said);
}

fn words() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.wide = (family, markup) => { const s = document.body.appendChild(document.createElement('span')); s.style.cssText = `font: 100px ${family}; white-space: nowrap; position: absolute`; s.innerHTML = markup; const w = s.getBoundingClientRect().width; s.remove(); return w; };");
    var failed: usize = 0;
    for (&fonts, 0..) |*font, i| {
        try bring(page, i);
        for (texts, font.widths) |text, wanted| {
            const is = try widthOf(page, "wide('f{d}', '{s}')", .{ i, text });
            // (A layout counts in 1/2048 em, 0.05px here: half of that for each word.)
            if (@abs(is - wanted) <= if (std.mem.indexOfScalar(u8, text, ' ') != null) 0.16 else @as(f64, 0.06)) continue;
            failed += 1;
            std.debug.print("{s}: {s} is {d:.2} wide, {d:.2} in the browsers\n", .{ font.name, text, is, wanted });
        }
    }
    try testing.expectEqual(0, failed);
}

test "a word of Arabic is as wide as the font of the page has it, whatever its rules make of the letters" {
    try helpers.onFreshThread(words);
}

/// What is in the word `السلام` of each of the four fonts from tests/platform/fixtures, in px at 100px.
const Parts = struct {
    /// Behind its third letter, and behind its lam, another element begins: how wide that is.
    lam: f64,
    alef: f64,
    /// With a non-joiner behind the third letter, and the two words of `السلام عليكم` with `word-spacing: 10px`.
    not_joined: f64,
    spaced: f64,
    /// Where each letter is from the left, and how wide.
    letters: [12]f64,
};

/// Chrome 160, Firefox 162 and Safari 27.3 agree on all but `letters`, to 0.03px. Safari has those in whole pixels, and the others are as here.
const parts = [_]Parts{
    .{ .lam = 108.30, .alef = 86.30, .not_joined = 283.30, .spaced = 503.70, .letters = .{ 219.30, 23.80, 193.30, 26.00, 108.30, 85.00, 86.30, 22.00, 48.40, 37.90, 0, 48.40 } },
    .{ .lam = 99.70, .alef = 84.50, .not_joined = 235.30, .spaced = 457.80, .letters = .{ 188.30, 20.00, 162.60, 25.70, 99.70, 62.90, 84.50, 15.20, 63.20, 21.30, 0, 63.20 } },
    .{ .lam = 103.80, .alef = 61.30, .not_joined = 235.30, .spaced = 521.80, .letters = .{ 196.30, 22.00, 173.80, 22.50, 103.80, 70.00, 61.30, 42.50, 61.30, 0, 0, 61.30 } },
    .{ .lam = 114.30, .alef = 89.80, .not_joined = 256.50, .spaced = 401.90, .letters = .{ 188.60, 21.70, 171.10, 17.50, 114.30, 56.80, 89.80, 24.50, 45.20, 44.60, 0, 45.20 } },
};

fn within() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.put = (family, markup, css) => { document.body.innerHTML = `<div style="font: 100px ${family}; white-space: nowrap; position: absolute; left: 0; direction: rtl"><span style="${css ?? ''}">${markup}</span></div>`; return document.body.firstChild.firstChild; };
        \\globalThis.inner = (family, markup) => put(family, markup).querySelector('i').getBoundingClientRect().width;
        \\globalThis.whole = (family, markup, css) => put(family, markup, css).getBoundingClientRect().width;
        \\globalThis.letter = (family, i) => { const s = put(family, 'السلام'), r = document.createRange(); r.setStart(s.firstChild, i >> 1); r.setEnd(s.firstChild, (i >> 1) + 1); const at = r.getBoundingClientRect(); return i & 1 ? at.width : at.left - s.getBoundingClientRect().left; };
    );
    var failed: usize = 0;
    const own = fonts[1..];
    for (own, &parts, 1..) |*font, *part, i| {
        try bring(page, i);
        const rows = [_]struct { []const u8, f64, f64 }{
            .{ "the element that begins with a lam", try widthOf(page, "inner('f{d}', 'الس<i style=\"font-style: normal\">لام</i>')", .{i}), part.lam },
            .{ "the element that begins with an alef", try widthOf(page, "inner('f{d}', 'السل<i style=\"font-style: normal\">ام</i>')", .{i}), part.alef },
            .{ "a non-joiner", try widthOf(page, "whole('f{d}', 'الس\u{200C}لام')", .{i}), part.not_joined },
            .{ "two words and their space", try widthOf(page, "whole('f{d}', 'السلام عليكم', 'word-spacing: 10px')", .{i}), part.spaced },
        };
        for (rows) |row| if (@abs(row[1] - row[2]) > 0.1) {
            failed += 1;
            std.debug.print("{s}: {s} is {d:.2} wide, {d:.2} in the browsers\n", .{ font.name, row[0], row[1], row[2] });
        };
        for (part.letters, 0..) |wanted, n| {
            const is = try widthOf(page, "letter('f{d}', {d})", .{ i, n });
            if (@abs(is - wanted) <= 0.1) continue;
            failed += 1;
            std.debug.print("{s}: letter {d}: {s} {d:.2}, {d:.2} in the browsers\n", .{ font.name, n / 2, if (n & 1 == 0) "at" else "wide", is, wanted });
        }
    }
    try testing.expectEqual(0, failed);
}

test "each letter of a word of Arabic, and each element that is in it, has its part of the word" {
    try helpers.onFreshThread(within);
}

/// Words whose first letter is as wide by itself as it is in none of them.
const drawn_words = [_][]const u8{ "لله", "عليكم", "محمد", "بسم", "سلام", "كتاب" };

fn drawn() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const area: platform.Rect = .{ .width = 500, .height = 300 };
    const columns: usize = 500;
    var failed: usize = 0;
    // (The others are cut to their widths, and have nothing to see: tests/platform/fixtures/fonts/README.md.)
    for (fonts[0..1], 0..) |*font, i| {
        try bring(page, i);
        for (drawn_words) |word| {
            const wide = try widthOf(page, "(() => {{ document.body.innerHTML = `<p dir=rtl style=\"margin: 0; position: absolute; left: 100px; top: 50px; font: 100px/200px f{d}; white-space: nowrap\">{s}</p>`; return document.querySelector('p').getBoundingClientRect().width; }})()", .{ i, word });
            try page.settle();
            const document = try interfaces.Window.get_document(page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage);
            var picture = (try html.page_picture.of(document, area, a)) orelse return error.NoPicture;
            defer picture.deinit();
            const seen = try html.page_picture.pixels(&picture, area, 1, .white, a);
            defer a.free(seen);
            var left: usize = columns;
            var right: usize = 0;
            for (0..seen.len / 4) |at| if (seen[4 * at] < 128) {
                left = @min(left, at % columns);
                right = @max(right, at % columns);
            };
            // (A letter may reach a little over its edge, or begin a little within it.)
            const from = @as(f64, @floatFromInt(left)) - 100;
            const over = @as(f64, @floatFromInt(right)) + 1 - 100 - wide;
            if (left < right and @abs(from) <= 9 and @abs(over) <= 9) continue;
            failed += 1;
            std.debug.print("{s}: {s} is seen from {d:.1} to {d:.1} of its {d:.1}\n", .{ font.name, word, from, wide + over, wide });
        }
    }
    try testing.expectEqual(0, failed);
}

test "a word of Arabic is drawn where the layout has it, however wide its first letter is by itself" {
    try helpers.onFreshThread(drawn);
}

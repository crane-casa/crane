//! Thai, Lao, Khmer and Burmese have no spaces between their words, and a line ends between two words all the same (GitHub #2239; CSS Text 4 6.1.1.1, UAX #14 LB1). Crane had such a phrase on one line, out of its box.
//!
//! Each row is where the lines of a text begin that has room for nothing, in UTF-16 units: so it does not hang on a font. Chrome 159 on a Mac has the same places, but in the last but one: of Tai Le
//! nobody has words, and the specification has a line end between any two letters then (6.1.1.3, "Fallback Breaking"), where Chrome ends none. Firefox 162 and Safari 27.3 were asked how many lines a paragraph of
//! each language has, and where they begin (the issue): both have what Chrome has, but that Firefox ends the Thai lines at other words.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct { css: []const u8 = "", html: []const u8, begins: []const u8 };

const thai = "ภาษาไทยเป็นภาษาที่มีระดับเสียง";
const cases = [_]Case{
    .{ .html = thai, .begins = "0 4 7 11 15 18 20 25" },
    .{ .html = "ພາສາລາວເປັນພາສາທີ່ມີວັນນະຍຸດ", .begins = "0 4 7 11 15 18 20" },
    .{ .html = "ភាសាខ្មែរគឺជាភាសាផ្លូវការរបស់ប្រទេសកម្ពុជា", .begins = "0 9 13 17 22 25 29" },
    .{ .html = "မြန်မာဘာသာစကားသည်မြန်မာနိုင်ငံ၏ရုံးသုံးဘာသာ", .begins = "0 10 14 17" },
    // The words are "forbidden ... except where opportunities exist due to Lexical Word Breaking" under keep-all.
    .{ .css = "word-break: keep-all", .html = thai, .begins = "0 4 7 11 15 18 20 25" },
    // `manual`: "Lexical Word Breaking must not be performed", and a line ends only where the page says so (CSS Text 4 6.1; GitHub #2361). The three browsers do not know the value, and break the words.
    .{ .css = "word-break: manual", .html = thai, .begins = "0" },
    .{ .css = "word-break: manual", .html = "ພາສາລາວເປັນພາສາທີ່ມີວັນນະຍຸດ", .begins = "0" },
    .{ .css = "word-break: manual", .html = "ភាសាខ្មែរគឺជាភាសាផ្លូវការរបស់ប្រទេសកម្ពុជា", .begins = "0" },
    .{ .css = "word-break: manual", .html = "မြန်မာဘာသာစကားသည်မြန်မာနိုင်ငံ၏ရုံးသုံးဘာသာ", .begins = "0" },
    .{ .css = "word-break: manual", .html = "ᥖᥭᥖᥬᥑᥨ", .begins = "0" },
    .{ .css = "word-break: manual", .html = "ภาษา<wbr>ไทย\u{200B}เป็น ภาษา", .begins = "0 4 8 13" },
    .{ .css = "word-break: manual", .html = "日本語 ab-c", .begins = "0 1 2 4 7" },
    .{ .css = "word-break: manual; overflow-wrap: anywhere", .html = "ไทย", .begins = "0 1 2" },
    .{ .css = "white-space: nowrap", .html = thai, .begins = "0" },
    // Signs and other letters beside them are as beside any letter (LB28, LB30), and a sign for a repeated word stays with what it repeats.
    .{ .html = "ภาษาไทย(เป็น)ภาษาABCที่มี12ระดับ“เสียง”ๆไป", .begins = "0 4 23" },
    .{ .html = "1ภาษาไทย2", .begins = "0 5" },
    .{ .html = "ภาษาລາວ", .begins = "0" },
    // A word that no dictionary has stays whole.
    .{ .html = "กขฃคฅฆงจฉชซฌญฎฏฐฑฒณ", .begins = "0" },
    .{ .html = "กรุงเทพมหานครอมรรัตนโกสินทร์", .begins = "0 13 16" },
    .{ .html = "ภาษา ไทยเป็น", .begins = "0 5 8" },
    // Words go through elements.
    .{ .html = "ภาษา<b>ไทย</b>เป็นภาษา", .begins = "0 4 7 11" },
    .{ .html = "ภา<b>ษาไทย</b>เป็น", .begins = "0 4 7" },
    .{ .html = "ภาษาไท<i></i>ยเป็น", .begins = "0 4 7" },
    .{ .html = "ไทย<br>ภาษา", .begins = "0 3" },
    // Tai Le, whose words nobody has.
    .{ .html = "ᥖᥭᥖᥬᥑᥨ", .begins = "0 1 2 3 4 5" },
    .{ .css = "word-break: keep-all", .html = "ᥖᥭᥖᥬᥑᥨ", .begins = "0" },
};

const script =
    \\globalThis.begins = (css, html) => { const box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'width: 0; font: 20px serif; ' + css; box.innerHTML = html;
    \\  const out = [], texts = document.createTreeWalker(box, 4); let top = -1e9, before = 0;
    \\  for (let text; (text = texts.nextNode()); before += text.length) for (let i = 0; i < text.length; i++) {
    \\    const one = document.createRange(); one.setStart(text, i); one.setEnd(text, i + 1); const rect = one.getClientRects()[0];
    \\    if (rect && rect.width && rect.top > top + 10) { out.push(before + i); top = rect.top; } }
    \\  box.remove(); return out.join(' '); };
;

fn rows() !void {
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var off: usize = 0;
    for (cases) |case| {
        const asked = try std.fmt.allocPrint(allocator, "begins({f}, {f})", .{ std.json.fmt(case.css, .{}), std.json.fmt(case.html, .{}) });
        defer allocator.free(asked);
        const got = try page.evaluate(asked);
        defer allocator.free(got);
        if (std.mem.eql(u8, got, case.begins)) continue;
        off += 1;
        std.debug.print("{s} {s}: want {s}, got {s}\n", .{ case.css, case.html, case.begins, got });
    }
    try testing.expectEqual(0, off);
}

test "a line of Thai, Lao, Khmer or Burmese ends between two words" {
    try helpers.onFreshThread(rows);
}

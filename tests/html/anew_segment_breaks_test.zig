//! The end of a source line in Chinese and Japanese text (CSS Text 3 4.1.3 "Segment Break Transformation Rules"; GitHub #2225): a paragraph that its author
//! wrote in several lines has no holes where those end. Each row is a content, and the same without its line's end or with a space in its place. The first ones
//! are of css/css-text/line-breaking/segment-break-transformation-*.html, whose references say what is joined.
//!
//! Firefox 162 has the same, but for the rows where the two characters are in two texts: it has a space there. Chrome 160 joins the rows with a zero-width space
//! alone, and Safari 27.3 none.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct {
    /// In `lang`, or no language that anybody said.
    lang: []const u8 = "",
    source: []const u8,
    /// As wide as this is.
    as: []const u8,
};

const rows = [_]Row{
    // removable-1 to -4: ideographs, spaces around the line's end and several of them, a zero-width space on either side.
    .{ .source = "一些\n中文", .as = "一些中文" },
    .{ .source = "一些\u{200B}\n中文", .as = "一些中文" },
    .{ .source = "一些\n\u{200B}中文", .as = "一些中文" },
    .{ .source = "一些\u{200B}\n언문", .as = "一些언문" },
    .{ .source = "一些 \n \n \n 中文", .as = "一些中文" },
    .{ .source = "一些 \n\t\u{200B}中文", .as = "一些中文" },
    // unremovable-1 to -4, and spaces without a line's end.
    .{ .source = "一些\n언문", .as = "一些 언문" },
    .{ .source = "一些 \n \n 언문", .as = "一些 언문" },
    .{ .source = "一些 中文", .as = "一些&#32;中文" },
    .{ .source = "一些\t中文", .as = "一些 中文" },
    // rules-001 to -049: Fullwidth, Halfwidth and Wide beside one another, and none of them beside Hangul, Ambiguous, Narrow or Neutral ones.
    .{ .source = "Ａ\nｶ\n中\nＢ\nは", .as = "Ａｶ中Ｂは" },
    .{ .source = "中\nα\n中\nE\n中\nא\n中\nﾡ\n中", .as = "中 α 中 E 中 א 中 ﾡ 中" },
    .{ .source = "some\nwords", .as = "some words" },
    // ignorable-1: what shows nothing stands between no two characters.
    .{ .lang = "zh", .source = "社\u{FE00}\n葛\u{E0100}\n葛\u{AD}\n葛\u{200E}\n葛\n\u{200E}葛", .as = "社\u{FE00}葛\u{E0100}葛葛葛葛" },
    // punctuation-001 to -003: beside a wide mark, whatever is on the other side, in a language without spaces.
    .{ .lang = "ja", .source = "場合、\nEdge\n・\nChrome\n・\nFirefoxなど。\n(Edge)", .as = "場合、Edge・Chrome・Firefoxなど。(Edge)" },
    .{ .lang = "ja", .source = "ﾒｲ\n｢ｼﾞｮﾝ\n･\nｽﾐｽ｣\n､\nID\n｢smith｣\nﾉ", .as = "ﾒｲ｢ｼﾞｮﾝ･ｽﾐｽ｣､ID｢smith｣ﾉ" },
    .{ .lang = "ja", .source = "FF5E\n～\nFF5F\n・\n301C\n〜\n301D", .as = "FF5E～FF5F・301C〜301D" },
    .{ .lang = "ja", .source = "テキスト！　\nEnglish", .as = "テキスト！　English" },
    .{ .lang = "zh-Hant", .source = "段落。\nEdge", .as = "段落。Edge" },
    .{ .lang = "en", .source = "段落。\nEdge", .as = "段落。 Edge" },
    .{ .lang = "ko", .source = "段落。\nEdge", .as = "段落。 Edge" },
    // currency-001.
    .{ .lang = "ja", .source = "価格は\n$1\nです。\n価格は\n¥1\nです。\n価格は\n€1\nです。\n価格は\n₩1\nです", .as = "価格は $1 です。価格は ¥1 です。価格は €1 です。価格は ₩1 です" },
    // The two are in two texts: a link that begins a source line, one that ends it, and what has no place on the line between them.
    .{ .source = "中\n<a href=x>文</a>", .as = "中<a href=x>文</a>" },
    .{ .source = "<b>中\n</b>文", .as = "<b>中</b>文" },
    .{ .source = "中<b>\n</b>文", .as = "中<b></b>文" },
    .{ .source = "中 <b>\n<i>文</i></b>", .as = "中<b><i>文</i></b>" },
    .{ .source = "中\n<b> 文</b>", .as = "中<b>文</b>" },
    .{ .source = "中\n<!-- x -->\n文", .as = "中文" },
    .{ .source = "中\n<s style='position:absolute'>E</s>\n文", .as = "中<s style='position:absolute'>E</s>文" },
    .{ .lang = "ja", .source = "<b>。</b>\nE", .as = "<b>。</b>E" },
    .{ .source = "中\n<b>E</b>", .as = "中 <b>E</b>" },
    // The language is that of the text which has the line's end.
    .{ .source = "<b lang=ja>。</b>\nE", .as = "<b>。</b> E" },
    .{ .lang = "ja", .source = "<b lang=en>。</b>\nE", .as = "<b>。</b>E" },
    // Beside a box, and where a line's end is kept or no white space collapses.
    .{ .source = "中\n<s style='display:inline-block'>文</s>", .as = "中 <s style='display:inline-block'>文</s>" },
    .{ .source = "中\n<wbr>文<wbr>\n字", .as = "中<wbr>文<wbr>字" },
    .{ .source = "<b style='white-space:pre-line'>中\n文字</b>", .as = "<b>中<br>文字</b>" },
    .{ .source = "<b style='white-space:pre'>中 </b>\n文", .as = "<b style='white-space:pre'>中 </b> 文" },
    .{ .source = "中\n<b style='white-space:pre'> 文</b>", .as = "中 <b style='white-space:pre'> 文</b>" },
};

fn widths() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.places = (lang, source) => {
        \\  const box = document.createElement('div');
        \\  box.style = 'float: left; font: 20px sans-serif; word-spacing: 40px';
        \\  box.lang = lang;
        \\  box.innerHTML = source;
        \\  document.body.append(box);
        \\  // How wide it is, and where each of its letters stands.
        \\  const start = box.getBoundingClientRect(), said = [start.width], walk = document.createTreeWalker(box, NodeFilter.SHOW_TEXT), range = document.createRange();
        \\  while (walk.nextNode()) for (let i = 0; i < walk.currentNode.length; i++) {
        \\    range.setStart(walk.currentNode, i);
        \\    range.setEnd(walk.currentNode, i + 1);
        \\    const { left, width } = range.getBoundingClientRect(), letter = walk.currentNode.data[i];
        \\    if (letter.trim() && width) said.push(letter + (left - start.left));
        \\  }
        \\  box.remove();
        \\  return said.map((one) => typeof one == 'number' ? Math.round(one * 8) / 8 : one[0] + Math.round(one.slice(1) * 8) / 8).join();
        \\};
    );
    var failed: usize = 0;
    for (rows) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "`${{places({f}, {f})}} ${{places({f}, {f})}}`", .{ std.json.fmt(row.lang, .{}), std.json.fmt(row.source, .{}), std.json.fmt(row.lang, .{}), std.json.fmt(row.as, .{}) });
        defer testing.allocator.free(source);
        const answer = try page.evaluate(source);
        defer testing.allocator.free(answer);
        const is, const wanted = std.mem.cutScalar(u8, answer, ' ') orelse return error.TestUnexpectedResult;
        if (std.mem.eql(u8, is, wanted)) continue;
        failed += 1;
        std.debug.print("{f} in \"{s}\": {s}, not {s}\n", .{ std.json.fmt(row.source, .{}), row.lang, is, wanted });
    }
    try testing.expectEqual(0, failed);
}

test "the end of a source line between two ideographs is no space, and none beside a wide mark in Chinese and Japanese" {
    try helpers.onFreshThread(widths);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=d style="float: left; font: 20px sans-serif; word-spacing: 40px; line-height: 20px">。\n<b id=b>E</b></div><div id=n style="width: 65px; font: 20px/20px sans-serif">中文字\n。文</div>';
        \\globalThis.wide = () => d.getBoundingClientRect().width;
        \\globalThis.gap = wide();
    );
    // The language of the page moves, and so does what is behind the line's end, in another text.
    for ([_][2][]const u8{
        .{ "d.lang = 'ja'; gap - wide() > 39", "true" },
        .{ "d.lang = 'en'; wide() == gap", "true" },
        .{ "document.documentElement.lang = 'zh'; d.removeAttribute('lang'); gap - wide() > 39", "true" },
        .{ "document.documentElement.lang = ''; b.firstChild.data = '文'; const joined = wide(); b.firstChild.data = '한'; const apart = wide(); apart - joined > 39", "true" },
        // No line begins with a full stop, for want of a space before it.
        .{ "const r = document.createRange(); r.setStart(n.firstChild, 4); r.setEnd(n.firstChild, 5); const f = r.getBoundingClientRect(); r.setStart(n.firstChild, 2); r.setEnd(n.firstChild, 3); f.top == r.getBoundingClientRect().top", "true" },
    }) |step| {
        const answer = try page.evaluate(step[0]);
        defer testing.allocator.free(answer);
        testing.expectEqualStrings(step[1], answer) catch |err| {
            std.debug.print("{s}\n", .{step[0]});
            return err;
        };
    }
}

test "a language or a text that changes has the line's end asked again, and no line begins with a mark that ends one" {
    try helpers.onFreshThread(changes);
}

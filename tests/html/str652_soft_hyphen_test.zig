//! A soft hyphen (GitHub #1150): it has no width, and a word may break there, where a hyphen is seen then. It had the width of a hyphen
//! wherever it stood, and no line broke at it.
//!
//! CSS Text 3 5.3 `hyphens`; Unicode Standard Annex 14, 5.4. The rows are those of Chrome 160 and Firefox 162 on Linux but where one says so
//! (wpt-results/lanes/str652/1150-evidence/shy.txt); Chrome has the hyphen's rectangle beside that of the letters.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// shape(html, style): each letter, on its lines: a soft hyphen is "~" where it has no width and "-" where it has the hyphen's, and "/" is
/// the next line. Then how large the box is.
const script =
    \\document.head.innerHTML = '<style>* { margin: 0; padding: 0; border: 0 } body { font: 10px/20px Ahem } .c { position: absolute; top: 0; left: 0 } textarea { font: inherit; display: block; width: 40px; height: 20px }</style>';
    \\globalThis.box = (html, style) => {
    \\  document.body.innerHTML = '<div class=c></div>'; const d = document.body.firstChild; d.style.cssText = style; d.innerHTML = html; return d;
    \\};
    \\globalThis.shape = (html, style) => {
    \\  const d = box(html, style), walker = document.createTreeWalker(d, NodeFilter.SHOW_TEXT), range = document.createRange(); let out = '', y = null;
    \\  while (walker.nextNode()) for (let i = 0; i < walker.currentNode.length; i++) {
    \\    const text = walker.currentNode; range.setStart(text, i); range.setEnd(text, i + 1); const rect = range.getClientRects()[0];
    \\    if (y !== null && rect.top > y + 5) out += '/'; y = rect.top;
    \\    out += text.data[i] === '\u00ad' ? (rect.width === 10 ? '-' : rect.width === 0 ? '~' : `(${rect.width})`) : text.data[i];
    \\  }
    \\  return `${out} ${d.offsetWidth} by ${d.offsetHeight}`;
    \\};
    \\globalThis.rects = of => [...of.getClientRects()].map(r => [r.left, r.top, r.width].join(' ')).join(', ');
    \\globalThis.part = (from, to) => { const range = document.createRange(), text = document.querySelector('i').firstChild; range.setStart(text, from); range.setEnd(text, to); return rects(range); };
;

const Row = struct { []const u8, []const u8, []const u8 };

const rows = [_]Row{
    .{ "ab&shy;cd", "", "ab~cd 40 by 20" },
    .{ "ab&shy;cdef", "width: 40px", "ab-/cdef 40 by 40" },
    // The hyphen has no room, and there is no better place.
    .{ "abcd&shy;ef", "width: 40px", "abcd-/ef 40 by 40" },
    .{ "abcdef&shy;gh", "width: 40px", "abcdef-/gh 40 by 40" },
    .{ "a bcd&shy;ef", "width: 40px", "a /bcd-/ef 40 by 60" },
    .{ "ab cd&shy;ef", "width: 50px", "ab /cd~ef 50 by 40" },
    .{ "ab&shy;cd&shy;ef", "width: 50px", "ab~cd-/ef 50 by 40" },
    .{ "ab&shy;cd&shy;ef", "width: 30px", "ab-/cd-/ef 30 by 60" },
    .{ "ab&shy;&shy;cd", "width: 30px", "ab~-/cd 30 by 40" },
    // As what is around both sides has it, and the text of the soft hyphen. (Chrome shows no hyphen in the second.)
    .{ "ab&shy;<b style=\"white-space: nowrap\">cdef</b>", "width: 40px", "ab-/cdef 40 by 40" },
    .{ "<b style=\"white-space: nowrap\">ab&shy;</b>cdef", "width: 40px", "ab-/cdef 40 by 40" },
    .{ "<b style=\"hyphens: none\">ab&shy;</b>cdef", "width: 40px", "ab~cdef 40 by 20" },
    .{ "ab&shy;<b style=\"hyphens: none\">cdef</b>", "width: 40px", "ab-/cdef 40 by 40" },
    // Before an object. (Firefox shows no hyphen.)
    .{ "ab&shy;<u style=\"display: inline-block; width: 30px\"></u>", "width: 40px", "ab- 40 by 40" },
    // No line begins with a closing bracket. (In Firefox one does behind a soft hyphen.)
    .{ "ab&shy;)cd", "width: 30px", "ab~)cd 30 by 20" },
    .{ "ab&shy;(cd", "width: 30px", "ab-/(cd 30 by 40" },
    .{ "ab&shy;12", "width: 30px", "ab-/12 30 by 40" },
    // No word is broken here. (Chrome shows a hyphen before the space.)
    .{ "ab&shy; cd", "width: 30px", "ab~ /cd 30 by 40" },
    .{ "ab&shy;", "width: 30px", "ab~ 30 by 20" },
    .{ "ab&shy;<br>cd", "width: 30px", "ab~/cd 30 by 40" },
    .{ "&shy;abcd ef", "width: 40px", "~abcd /ef 40 by 40" },
    // (Chrome has a hyphen alone in the first line.)
    .{ "&shy;abcdef", "width: 40px", "~abcdef 40 by 20" },
    .{ "&shy;ab&shy;cdef", "width: 40px", "~ab-/cdef 40 by 40" },
    // (Chrome's is 10 wide, and Firefox has no line for it.)
    .{ "&shy;", "", "~ 0 by 20" },
    .{ "ab&shy;cdef", "width: 40px; hyphens: none", "ab~cdef 40 by 20" },
    .{ "ab cd&shy;ef", "width: 50px; hyphens: none", "ab /cd~ef 50 by 40" },
    .{ "ab&shy;cdef", "width: 40px; white-space: nowrap", "ab~cdef 40 by 20" },
    .{ "ab&shy;cdef", "width: 40px; hyphens: auto", "ab-/cdef 40 by 40" },
    .{ "ab&shy;cdef", "width: 40px; white-space: pre-wrap", "ab-/cdef 40 by 40" },
    .{ "ab&shy;cdef", "width: 40px; word-break: keep-all", "ab-/cdef 40 by 40" },
    // The hyphen has no spacing behind it.
    .{ "ab&shy;cdef", "width: 60px; letter-spacing: 5px", "ab-/cdef 60 by 40" },
    .{ "ab&shy;cdef", "width: min-content", "ab-/cdef 40 by 40" },
    .{ "abcd&shy;ef", "width: min-content", "abcd-/ef 50 by 40" },
    .{ "abcd&shy;ef", "width: min-content; hyphens: none", "abcd~ef 60 by 20" },
    .{ "abcd&shy;ef", "width: max-content", "abcd~ef 60 by 20" },
    .{ "ab&shy;cd ef&shy;gh", "width: min-content", "ab-/cd /ef-/gh 30 by 80" },
    // ("b" and a hyphen; Firefox has two letters on each line, and no hyphen.)
    .{ "ab&shy;cdef", "width: min-content; word-break: break-all", "a/b~c/de/f 20 by 80" },
    // A word goes on from one box into the next.
    .{ "<b>ab</b>&shy;cdef", "width: 40px", "ab-/cdef 40 by 40" },
    .{ "ab<b>&shy;</b>cdef", "width: 40px", "ab-/cdef 40 by 40" },
    .{ "ab&shy;<b>cdef</b>", "width: 40px", "ab-/cdef 40 by 40" },
    .{ "ab&shy;<b style=\"padding-left: 10px\">cdef</b>", "width: 40px", "ab-/cdef 40 by 40" },
    // Beside the places that a long word has everywhere: a letter goes with the soft hyphen behind it.
    .{ "abcdefgh&shy;ij", "width: 40px; overflow-wrap: anywhere", "abcd/efg/h~ij 40 by 60" },
    .{ "abcdefg&shy;hij", "width: 40px; overflow-wrap: anywhere", "abcd/efg-/hij 40 by 60" },
    .{ "ab&shy;cdefghij", "width: 40px; overflow-wrap: break-word", "ab-/cdef/ghij 40 by 60" },
    .{ "ab&shy;cdef", "width: 30px; word-break: break-all", "ab~c/def 30 by 40" },
    .{ "abc&shy;def", "width: 30px; overflow-wrap: anywhere", "ab/c-/def 30 by 60" },
    .{ "abcdef&shy;gh", "width: 40px; overflow-wrap: break-word", "abcd/ef~gh 40 by 40" },
    // It goes back to "ab", for want of room for a hyphen. (Firefox ends the line at the soft hyphen, and shows none.)
    .{ "abc&shy;def", "width: 30px; word-break: break-all", "ab/c~de/f 30 by 60" },
    .{ "ab&shy;cdef", "width: 20px; word-break: break-all", "a/b~c/de/f 20 by 80" },
    // No second hyphen. (Chrome has one.)
    .{ "ab-&shy;cdef", "width: 40px", "ab-~/cdef 40 by 40" },
};

fn breaks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var wrong: usize = 0;
    for (rows) |row| {
        const source = try std.fmt.allocPrint(testing.allocator, "shape(`{s}`, `{s}`)", .{ row[0], row[1] });
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, row[2])) continue;
        wrong += 1;
        std.debug.print("{s} with \"{s}\" is {s}, not {s}\n", .{ row[0], row[1], got, row[2] });
    }
    try testing.expectEqual(0, wrong);
}

test "a line breaks at a soft hyphen, where a hyphen is seen then, and elsewhere it has no width" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(breaks);
}

fn places() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("box('<i>ab&shy;cdef</i>', 'width: 40px')");
    for ([_]struct { []const u8, []const u8 }{
        .{ "rects(document.querySelector('i'))", "0 5 30, 0 25 40" },
        .{ "part(0, 2)", "0 5 20" },
        .{ "part(0, 3)", "0 5 30" },
        .{ "part(2, 3)", "20 5 10" },
        .{ "part(3, 4)", "0 25 10" },
        .{ "part(0, 7)", "0 5 30, 0 25 40" },
        .{ "part(2, 2)", "20 5 0" },
        // Behind it the next line begins.
        .{ "part(3, 3)", "0 25 0" },
        // Over the hyphen the place is behind it.
        .{ "[14, 22, 28, 35].map(x => document.caretPositionFromPoint(x, 5).offset).join()", "1,3,3,3" },
        .{ "getSelection().selectAllChildren(document.querySelector('i')), String(getSelection()).length + ' ' + document.querySelector('i').innerText.length", "7 7" },
        // At the right the hyphen is in the line.
        .{ "box('<i>ab&shy;cdef</i>', 'width: 45px; text-align: right'), rects(document.querySelector('i'))", "15 5 30, 5 25 40" },
        // What ends behind the hyphen ends after it.
        .{ "box('<i style=\"padding-right: 3px\">ab&shy;</i><b>cdef</b>', 'width: 45px'), rects(document.querySelector('i')) + ' ' + rects(document.querySelector('b'))", "0 5 33 0 25 40" },
        // In the text of a field too.
        .{ "box('<textarea>ab&shy;cdef ab&shy;cd</textarea>', ''), document.querySelector('textarea').scrollHeight + ' ' + document.querySelector('textarea').scrollWidth", "60 40" },
        .{ "box('<textarea style=\"overflow-wrap: normal\">ab&shy;cd ab&shy;cdef</textarea>', ''), document.querySelector('textarea').scrollHeight", "60" },
        .{ "box('<textarea style=\"overflow-wrap: normal; hyphens: none\">ab&shy;cd ab&shy;cdef</textarea>', ''), document.querySelector('textarea').scrollHeight", "40" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const got = try page.evaluate(row[0]);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(row[1], got);
    }
}

test "the letters around a soft hyphen are where they are seen" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(places);
}

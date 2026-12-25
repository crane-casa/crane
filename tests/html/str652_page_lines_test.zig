//! A caret goes over the lines of an editing host, and of a page (GitHub #1151): ArrowUp and ArrowDown did nothing there, Home and End
//! nothing in a text that wraps, and Selection.modify() nothing by lines.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux (wpt-results/lanes/str652/richtext-evidence/arrows3.txt)
//! for letters of 10 pixels, which agree but where a row says so. Firefox goes to the line that is under the caret, in its column of a
//! table and of a row of boxes; Chrome to the next one of the document, the first line of the cell beside. Crane goes to the one under it.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// at(): where the end of the selection that moves is, a Text node by its first ten letters. text(id, n): the nth Text node in an element.
const markup =
    \\document.head.innerHTML = '<style>* { margin: 0 } body { font: 10px/20px Ahem } div, p { width: 300px }</style>';
    \\document.body.innerHTML = `<div id=e contenteditable style="width: 120px">one two three four five six seven <b>eight nine</b> ten</div>
    \\<div id=p contenteditable><p>first line is long</p><p>mid</p><p><br></p><p>the last one is long</p></div>
    \\<div id=br contenteditable>ab cd<br>ef gh ij<br><br>kl</div>
    \\<pre id=pre contenteditable style="font: inherit; width: 120px; white-space: pre-wrap">a b
    \\  c d e f g h i j
    \\
    \\k</pre>
    \\<div id=table contenteditable>above it<table cellspacing=0 cellpadding=0 style="font: inherit"><tr><td>one a<br>two a</td><td>one b</td></tr><tr><td>three a</td><td>three b<br>four b</td></tr></table>below it all of it</div>
    \\<div id=flex contenteditable><p>over both of them</p><div style="display: flex"><div style="width: 100px">left one<br>left two</div><div style="width: 100px">right one<br>right two<br>right 3</div></div><p>under both of them</p></div>
    \\<div id=columns contenteditable><p>over both of them</p><div><span style="display: inline-block; width: 100px">left one<br>left two</span><span style="display: inline-block; width: 100px">right one<br>right two<br>right 3</span></div><p>under both of them</p></div>
    \\<div id=alone contenteditable><p>before it</p><p><img width=40 height=20 src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"></p><p>behind it</p></div>
    \\<div id=island contenteditable><p>before it</p><p contenteditable=false>an island</p><p>behind it</p></div>
    \\<div id=inisland contenteditable>one line<br>ab<span contenteditable=false>island</span>cd<br>three line</div>
    \\<div id=hidden contenteditable><p>before it</p><p style="display: none">not here</p><p style="visibility: hidden">not seen</p><p>behind it</p></div>
    \\<div id=ib contenteditable>ab<span style="display: inline-block; width: 60px">cd<br>ef</span>gh<br>kl mn op qr</div>
    \\<div id=out contenteditable><p>first one</p><div style="float: right; width: 60px">fl</div><p style="position: absolute; left: 200px">out</p><p>second one</p></div>
    \\<p id=around style="width: 120px">text <span id=host contenteditable>that one may edit</span> and more of it</p>
    \\<p id=text style="width: 120px">some words of a page that go on over lines</p>
    \\<div id=padded contenteditable><div style="padding: 30px">in a box<br>of its own</div><section><p></p><p>under it</p></section></div>`;
    \\globalThis.name_ = n => !n ? 'null' : n.nodeType === 3 ? '"' + n.data.slice(0, 10) + '"' : '<' + n.localName + (n.id ? ' ' + n.id : '') + '>';
    \\globalThis.at = () => { const s = getSelection(); return s.rangeCount ? name_(s.focusNode) + ' ' + s.focusOffset : 'nothing'; };
    \\globalThis.text = (id, n = 0) => { const w = document.createTreeWalker(document.getElementById(id), 4); let t = w.nextNode(); while (n-- > 0) t = w.nextNode(); return t; };
;

const Key = enum { up, down, home, end };

/// Where the caret is put, and where each key takes it then.
const Row = struct { []const u8, []const u8, []const struct { Key, []const u8 } };

const rows = [_]Row{
    // The column is kept over the lines that are shorter, and where there is no line more the caret goes to the end or the start.
    .{ "e", "text('e'), 5", &.{
        .{ .down, "\"one two th\" 13" }, .{ .down, "\"one two th\" 24" }, .{ .down, "\"one two th\" 33" }, .{ .down, "\" ten\" 1" },     .{ .down, "\" ten\" 4" },
        .{ .up, "\"one two th\" 33" },   .{ .up, "\"one two th\" 24" },   .{ .up, "\"one two th\" 13" },   .{ .up, "\"one two th\" 5" }, .{ .up, "\"one two th\" 0" },
    } },
    .{ "p", "text('p'), 9", &.{
        .{ .down, "\"mid\" 3" }, .{ .down, "<p> 0" },   .{ .down, "\"the last o\" 9" }, .{ .down, "\"the last o\" 20" },
        .{ .up, "<p> 0" },       .{ .up, "\"mid\" 3" }, .{ .up, "\"first line\" 9" },   .{ .up, "\"first line\" 0" },
    } },
    // Home and End, where a line wraps: behind the space there, which is before the first letter of the next line too, and still on this one.
    .{ "e", "text('e'), 10", &.{
        .{ .home, "\"one two th\" 8" }, .{ .end, "\"one two th\" 19" }, .{ .down, "\"one two th\" 27" }, .{ .home, "\"one two th\" 19" },
        .{ .up, "\"one two th\" 8" },   .{ .end, "\"one two th\" 19" }, .{ .end, "\"one two th\" 19" },  .{ .home, "\"one two th\" 8" },
    } },
    .{ "e", "text('e', 1), 7", &.{
        .{ .home, "\"eight nine\" 6" }, .{ .up, "\"one two th\" 28" }, .{ .end, "\"eight nine\" 6" }, .{ .end, "\"eight nine\" 6" }, .{ .down, "\" ten\" 4" }, .{ .up, "\"eight nine\" 5" },
    } },
    .{ "p", "text('p'), 9", &.{
        .{ .end, "\"first line\" 18" }, .{ .down, "\"mid\" 3" }, .{ .down, "<p> 0" }, .{ .down, "\"the last o\" 18" }, .{ .home, "\"the last o\" 0" }, .{ .up, "<p> 0" }, .{ .up, "\"mid\" 0" },
    } },
    // Line breaks. (After Home on an empty line the column is its start, as in Firefox; in Chrome the one from before.)
    .{ "br", "text('br'), 4", &.{
        .{ .down, "\"ef gh ij\" 4" }, .{ .down, "<div br> 4" }, .{ .down, "\"kl\" 2" }, .{ .up, "<div br> 4" }, .{ .end, "<div br> 4" }, .{ .home, "<div br> 4" }, .{ .up, "\"ef gh ij\" 0" },
    } },
    .{ "pre", "text('pre'), 2", &.{
        .{ .down, "\"a b\n  c d \" 6" }, .{ .down, "\"a b\n  c d \" 18" }, .{ .down, "\"a b\n  c d \" 22" }, .{ .down, "\"a b\n  c d \" 24" },
        .{ .up, "\"a b\n  c d \" 22" },  .{ .up, "\"a b\n  c d \" 18" },   .{ .home, "\"a b\n  c d \" 16" }, .{ .end, "\"a b\n  c d \" 21" },
    } },
    // In its own column (Firefox): of boxes that stand in a line, and of a table and a flex container once the layout has them
    // beside each other (`stand`).
    .{ "columns", "text('columns'), 4", &.{
        .{ .down, "\"left one\" 4" }, .{ .down, "\"left two\" 4" }, .{ .down, "\"under both\" 4" }, .{ .up, "\"left two\" 4" }, .{ .up, "\"left one\" 4" }, .{ .up, "\"over both \" 4" },
    } },
    .{ "columns", "text('columns'), 14", &.{
        .{ .down, "\"right one\" 4" }, .{ .down, "\"right two\" 4" }, .{ .down, "\"right 3\" 4" }, .{ .down, "\"under both\" 14" },
        .{ .up, "\"right 3\" 4" },     .{ .up, "\"right two\" 4" },   .{ .up, "\"right one\" 4" }, .{ .up, "\"over both \" 14" },
    } },
    .{ "table", "text('table'), 3", &.{
        .{ .down, "\"one a\" 3" }, .{ .down, "\"two a\" 3" }, .{ .down, "\"three a\" 3" }, .{ .down, "\"below it a\" 3" },
        .{ .up, "\"three a\" 3" }, .{ .up, "\"two a\" 3" },   .{ .up, "\"one a\" 3" },     .{ .up, "\"above it\" 3" },
    } },
    .{ "table", "text('table'), 8", &.{
        .{ .down, "\"one b\" 1" }, .{ .down, "\"three b\" 1" }, .{ .down, "\"four b\" 1" }, .{ .down, "\"below it a\" 8" },
        .{ .up, "\"four b\" 1" },  .{ .up, "\"three b\" 1" },   .{ .up, "\"one b\" 1" },    .{ .up, "\"above it\" 8" },
    } },
    .{ "flex", "text('flex'), 4", &.{
        .{ .down, "\"left one\" 4" }, .{ .down, "\"left two\" 4" }, .{ .down, "\"under both\" 4" }, .{ .up, "\"left two\" 4" }, .{ .up, "\"left one\" 4" }, .{ .up, "\"over both \" 4" },
    } },
    .{ "flex", "text('flex'), 14", &.{
        .{ .down, "\"right one\" 4" }, .{ .down, "\"right two\" 4" }, .{ .down, "\"right 3\" 4" }, .{ .down, "\"under both\" 14" },
        .{ .up, "\"right 3\" 4" },     .{ .up, "\"right two\" 4" },   .{ .up, "\"right one\" 4" }, .{ .up, "\"over both \" 14" },
    } },
    .{ "ib", "text('ib', 1), 1", &.{ .{ .down, "\"ef\" 1" }, .{ .down, "\"kl mn op q\" 3" }, .{ .up, "\"ef\" 1" }, .{ .up, "\"cd\" 1" } } },
    .{ "ib", "text('ib'), 1", &.{ .{ .down, "\"kl mn op q\" 1" }, .{ .up, "\"ab\" 1" }, .{ .end, "\"gh\" 2" } } },
    // Beside an image that is alone on its line, on the nearer side (Firefox; Chrome before it).
    .{ "alone", "text('alone'), 1", &.{ .{ .down, "<p> 0" }, .{ .down, "\"behind it\" 1" }, .{ .up, "<p> 0" }, .{ .up, "\"before it\" 1" } } },
    .{ "alone", "text('alone'), 8", &.{ .{ .down, "<p> 1" }, .{ .down, "\"behind it\" 8" }, .{ .up, "<p> 1" }, .{ .up, "\"before it\" 8" } } },
    // Not into what cannot be edited, nor what is not seen (Firefox stops there), nor what is out of the flow (Chrome stops there).
    .{ "island", "text('island'), 5", &.{ .{ .down, "\"behind it\" 5" }, .{ .up, "\"before it\" 5" } } },
    .{ "inisland", "text('inisland'), 3", &.{ .{ .down, "\"ab\" 2" }, .{ .down, "\"three line\" 3" }, .{ .up, "\"ab\" 2" } } },
    .{ "inisland", "text('inisland'), 7", &.{ .{ .down, "\"cd\" 0" }, .{ .down, "\"three line\" 7" }, .{ .up, "\"cd\" 0" } } },
    .{ "hidden", "text('hidden'), 5", &.{ .{ .down, "\"behind it\" 5" }, .{ .up, "\"before it\" 5" } } },
    .{ "out", "text('out'), 5", &.{ .{ .down, "\"second one\" 5" }, .{ .up, "\"first one\" 5" } } },
    // Not out of a host that is a part of a line.
    .{ "host", "text('host'), 6", &.{ .{ .home, "\"that one m\" 5" }, .{ .end, "\"that one m\" 17" }, .{ .down, "\"that one m\" 17" }, .{ .up, "\"that one m\" 4" }, .{ .up, "\"that one m\" 0" }, .{ .up, "\"that one m\" 0" } } },
    // Through the padding of a box and over one with nothing in it.
    .{ "padded", "text('padded'), 3", &.{ .{ .down, "\"of its own\" 3" }, .{ .down, "\"under it\" 6" }, .{ .up, "\"of its own\" 3" }, .{ .up, "\"in a box\" 3" }, .{ .up, "\"in a box\" 0" } } },
};

fn press(page: helpers.Page, key: Key, shift: bool) !void {
    var keyboard: user_input.Keyboard = .{};
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const name = switch (key) {
        .up => "ArrowUp",
        .down => "ArrowDown",
        .home => "Home",
        .end => "End",
    };
    const pressed: user_input.Key = .{ .key = name, .code = name };
    user_input.keyDown(&keyboard, document, pressed, .{ .shift = shift });
    user_input.keyUp(&keyboard, document, pressed, .{ .shift = shift });
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

const How = enum { keys, shift, script };

/// Whether the boxes that `source` lists stand beside each other: tables and flex containers have theirs under one another until
/// GitHub #512, and the rows of those wait for it.
fn stand(page: helpers.Page, source: []const u8) !bool {
    var buffer: [160]u8 = undefined;
    const got = try page.evaluate(try std.fmt.bufPrint(&buffer, "String((([a, b]) => a.getBoundingClientRect().top === b.getBoundingClientRect().top)({s}))", .{source}));
    defer testing.allocator.free(got);
    return std.mem.eql(u8, got, "true");
}

fn overLines() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    const has_tables = try stand(page, "table.querySelectorAll('td')");
    const has_flex = try stand(page, "flex.children[1].children");
    for (rows) |row| for ([_]How{ .keys, .shift, .script }) |how| {
        if ((!has_tables and std.mem.eql(u8, row[0], "table")) or (!has_flex and std.mem.eql(u8, row[0], "flex"))) continue;
        var buffer: [128]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "document.getElementById('{s}').focus(); getSelection().collapse({s});", .{ row[0], row[1] }));
        const from = try page.evaluate("at()");
        defer testing.allocator.free(from);
        for (row[2], 0..) |step, i| {
            errdefer std.debug.print("{s} from {s}, {t}: step {d}, {t}\n", .{ row[0], from, how, i, step[0] });
            switch (how) {
                .keys, .shift => try press(page, step[0], how == .shift),
                .script => try page.run(switch (step[0]) {
                    .up => "getSelection().modify('move', 'backward', 'line')",
                    .down => "getSelection().modify('move', 'forward', 'line')",
                    .home => "getSelection().modify('move', 'backward', 'lineboundary')",
                    .end => "getSelection().modify('move', 'forward', 'lineboundary')",
                }),
            }
            try expect(page, "at()", step[1]);
        }
        try expect(page, "String(getSelection().isCollapsed)", if (how != .shift or std.mem.eql(u8, from, row[2][row[2].len - 1][1])) "true" else "false");
        // (What began it is where it was.)
        if (how == .shift) {
            const anchor = try page.evaluate("name_(getSelection().anchorNode) + ' ' + getSelection().anchorOffset");
            defer testing.allocator.free(anchor);
            try testing.expectEqualStrings(from, anchor);
        }
    };
}

test "ArrowUp, ArrowDown, Home and End take the caret of an editing host over its lines" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(overLines);
}

fn inAPage() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup);
    for ([_][2][]const u8{
        .{ "'move', 'forward', 'line'", "\"some words\" 26" },
        .{ "'move', 'backward', 'line'", "\"some words\" 5" },
        // Behind the space that the line wraps at (Firefox; Chrome before it, but in an editing host).
        .{ "'move', 'forward', 'lineboundary'", "\"some words\" 21" },
        .{ "'move', 'backward', 'lineboundary'", "\"some words\" 11" },
        .{ "'extend', 'forward', 'line'", "\"some words\" 26" },
        .{ "'extend', 'backward', 'line'", "\"some words\" 5" },
        .{ "'extend', 'backward', 'lineboundary'", "\"some words\" 11" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var buffer: [128]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "getSelection().collapse(text('text'), 16); getSelection().modify({s});", .{row[0]}));
        try expect(page, "at()", row[1]);
        try expect(page, "getSelection().isCollapsed ? 0 : getSelection().anchorOffset", if (row[0][1] == 'e') "16" else "0");
    }
    // From what is selected the caret goes on from where the selection has come to (arrows4.txt).
    for ([_]struct { []const u8, [4]u32 }{ .{ "14, text('text'), 25", .{ 36, 15, 32, 21 } }, .{ "25, text('text'), 14", .{ 24, 3, 21, 11 } } }) |row| {
        for ([_][]const u8{ "'forward', 'line'", "'backward', 'line'", "'forward', 'lineboundary'", "'backward', 'lineboundary'" }, row[1]) |way, offset| {
            errdefer std.debug.print("from {s}: {s}\n", .{ row[0], way });
            var buffer: [160]u8 = undefined;
            try page.run(try std.fmt.bufPrint(&buffer, "getSelection().setBaseAndExtent(text('text'), {s}); getSelection().modify('move', {s});", .{ row[0], way }));
            try expect(page, "at()", try std.fmt.bufPrint(&buffer, "\"some words\" {d}", .{offset}));
            try expect(page, "String(getSelection().isCollapsed)", "true");
        }
    }
    // With Shift from where the caret has come to by the arrows its column is still the one that it came from.
    try page.run("p.focus(); getSelection().collapse(text('p'), 9)");
    try press(page, .down, false);
    try expect(page, "at()", "\"mid\" 3");
    for ([_][]const u8{ "<p> 0", "\"the last o\" 9" }) |expected| {
        try press(page, .down, true);
        try expect(page, "at()", expected);
    }
    try expect(page, "name_(getSelection().anchorNode) + ' ' + getSelection().anchorOffset", "\"mid\" 3");
    // A page that puts the caret elsewhere between two keys gives it another column.
    try page.run("p.focus(); getSelection().collapse(text('p'), 9)");
    try press(page, .down, false);
    try expect(page, "at()", "\"mid\" 3");
    try page.run("getSelection().collapse(text('p', 1), 1)");
    try press(page, .up, false);
    try expect(page, "at()", "\"first line\" 1");
}

test "Selection.modify() takes a selection over the lines of a page" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(inAPage);
}

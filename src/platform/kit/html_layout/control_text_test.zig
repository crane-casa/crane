//! The text of a text area and of a field (control_text.zig; GitHub #1067, #1107): how far it goes, where a caret stands in it, and
//! that nobody pays for it who does not ask; and the words that no line has room for (inline.zig `splitLongWords`).

const std = @import("std");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const TestTree = test_tree.TestTree;

/// A letter is 10 wide, and a line 20 high.
fn area(width: f64, height: f64) LayoutStyle {
    var style = test_tree.inlineBlock();
    style.width = LayoutLength.fixed(width);
    style.height = LayoutLength.fixed(height);
    style.line_height = .{ .kind = .length, .value = 20 };
    style.white_space_collapse = .preserve;
    style.overflow_wrap = .break_word;
    style.overflow_x = .auto;
    style.overflow_y = .auto;
    return style;
}

fn field(width: f64, height: f64) LayoutStyle {
    var style = area(width, height);
    style.overflow_x = .clip;
    style.overflow_y = .clip;
    return style;
}

/// `letter`, `count` times.
fn many(comptime letter: []const u8, comptime count: usize) []const u8 {
    const all = comptime all: {
        var out: [letter.len * count]u8 = undefined;
        for (0..count) |i| @memcpy(out[i * letter.len ..][0..letter.len], letter);
        const done = out;
        break :all done;
    };
    return &all;
}

fn control(f: *Fixture, name: []const u8, style: LayoutStyle, text: []const u8) !u64 {
    const id = try f.tree.element(3, name, style);
    f.tree.at(id).text = text;
    return id;
}

fn open() !Fixture {
    var f = try Fixture.init();
    errdefer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    try testing.expectEqual(3, body);
    return f;
}

/// `textPlace` of `id`.
fn ask(f: *Fixture, id: u64, at: platform.TextAt) !platform.TextPlace {
    return f.layout.textPlace(TestTree.document, .{ .id = id }, at) orelse error.NoPlace;
}

fn metrics(f: *Fixture, id: u64) platform.BoxMetrics {
    return f.layout.layoutBox(TestTree.document, .{ .id = id }).?;
}

const twenty = "line 01\nline 02\nline 03\nline 04\nline 05\nline 06\nline 07\nline 08\nline 09\nline 10\nline 11\nline 12\nline 13\nline 14\nline 15\nline 16\nline 17\nline 18\nline 19\nline 20";

test "the scroll sizes of a control are those of its text, with the padding before it and under it" {
    const Case = struct { name: []const u8 = "textarea", style: LayoutStyle = area(200, 60), text: []const u8, width: f64 = 200, height: f64 = 60 };
    var padded = area(200, 60);
    padded.padding = .{ LayoutLength.fixed(10), LayoutLength.fixed(20), LayoutLength.fixed(30), LayoutLength.fixed(40) };
    var pre = padded;
    pre.text_wrap_mode = .nowrap;
    var rtl = pre;
    rtl.direction = .rtl;
    var collapsing = area(200, 60);
    collapsing.white_space_collapse = .collapse;
    var on_one_line = collapsing;
    on_one_line.text_wrap_mode = .nowrap;
    var padded_field = field(300, 40);
    padded_field.padding = padded.padding;
    var f = try open();
    defer f.deinit();
    const cases = [_]Case{
        .{ .text = "" },
        .{ .text = "a" },
        .{ .text = twenty, .height = 400 },
        // The line after the last break is one.
        .{ .text = "a\nb\nc\n", .height = 80 },
        .{ .text = "\n\n\n\n", .height = 100 },
        .{ .text = "one two three four five six seven eight nine ten", .height = 60 },
        .{ .text = comptime many("x", 100), .height = 100 },
        .{ .text = "ab " ++ comptime many("x", 60), .height = 80 },
        .{ .text = "word word word word" ++ comptime many(" ", 40) },
        .{ .style = padded, .text = twenty, .width = 260, .height = 440 },
        .{ .style = pre, .text = comptime many("x", 60), .width = 640, .height = 100 },
        .{ .style = rtl, .text = comptime many("x", 60), .width = 620, .height = 100 },
        // White space never collapses in one, whatever its `white-space` says (WPT css-text/white-space/textarea-always-preserves-spaces-001.tentative.html).
        .{ .style = collapsing, .text = "a\nb\nc\nd\n", .height = 100 },
        .{ .style = on_one_line, .text = "a\nb\nc\nd    " ++ comptime many("x", 25), .width = 300, .height = 80 },
        .{ .name = "input", .style = field(300, 40), .text = comptime many("x", 60), .width = 600, .height = 40 },
        .{ .name = "input", .style = field(300, 40), .text = "x", .width = 300, .height = 40 },
        .{ .name = "input", .style = padded_field, .text = comptime many("x", 60), .width = 600, .height = 80 },
    };
    for (cases) |case| _ = try control(&f, case.name, case.style, case.text);
    try f.start();
    for (cases, 4..) |case, id| {
        errdefer std.debug.print("{s} of \"{s}\"\n", .{ case.name, case.text });
        const of = metrics(&f, id);
        try testing.expectEqual([2]f64{ case.width, case.height }, [2]f64{ of.scroll_width, of.scroll_height });
        try testing.expect(of.flags.scroll_container);
    }
    // A field's client box is between its left and right padding.
    try testing.expectEqual(platform.Rect{ .x = 40, .y = 0, .width = 300, .height = 80 }, metrics(&f, 4 + cases.len - 1).client);
}

test "a control's text is laid out when somebody asks for it, and again when it is another" {
    var f = try open();
    defer f.deinit();
    const id = try control(&f, "textarea", area(200, 60), twenty);
    const other = try f.tree.element(3, "div", test_tree.block());
    try f.start();
    // Sizes, places and changes of the page around it.
    _ = f.layout.boxSize(TestTree.document, .{ .id = id });
    _ = try f.rect(id);
    f.tree.at(other).style.height = LayoutLength.fixed(50);
    f.restyled(other);
    _ = try f.rect(other);
    try testing.expectEqual(0, f.doc().control.made);
    try testing.expectEqual(platform.Point{}, f.layout.scrollPosition(TestTree.document, .{ .id = id }));
    try testing.expectEqual(0, f.doc().control.made);
    try testing.expectEqual(400, metrics(&f, id).scroll_height);
    f.layout.setScrollPosition(TestTree.document, .{ .id = id }, .{ .y = 1000 }, .instant);
    try testing.expectEqual(340, f.layout.scrollPosition(TestTree.document, .{ .id = id }).y);
    _ = try ask(&f, id, .{ .kind = .offset, .offset = 100 });
    try testing.expectEqual(1, f.doc().control.made);
    // No report says that its text is another, and it is scrolled within what there is.
    f.tree.at(id).text = "one\ntwo\nthree\nfour";
    try testing.expectEqual(20, f.layout.scrollPosition(TestTree.document, .{ .id = id }).y);
    try testing.expectEqual(1, f.tree.scrolled_by_layout);
    try testing.expectEqual(80, metrics(&f, id).scroll_height);
    try testing.expectEqual(2, f.doc().control.made);
    // Another width breaks its lines elsewhere.
    f.tree.at(id).style.width = LayoutLength.fixed(30);
    f.restyled(id);
    try testing.expectEqual(120, metrics(&f, id).scroll_height);
    try testing.expectEqual(3, f.doc().control.made);
}

test "a caret stands at the edge of a letter, at either side of where a line wraps, and a point finds it" {
    var f = try open();
    defer f.deinit();
    // Lines of "one two ", "three four", "" and "five".
    const text = "one two three four\n\nfive";
    var style = area(100, 60);
    style.padding = @splat(LayoutLength.fixed(5));
    const id = try control(&f, "textarea", style, text);
    try f.start();
    const Row = struct { usize, enum { offset, upstream }, f64, f64, [2]usize, bool };
    for ([_]Row{
        // Offset, x and y of its line, the line's first and last byte, whether that wraps.
        .{ 0, .offset, 5, 5, .{ 0, 8 }, true },
        .{ 4, .offset, 45, 5, .{ 0, 8 }, true },
        .{ 8, .offset, 5, 25, .{ 8, 18 }, false },
        .{ 8, .upstream, 85, 5, .{ 0, 8 }, true },
        .{ 18, .offset, 105, 25, .{ 8, 18 }, false },
        // Where a line break is, both are the end of the line before it.
        .{ 18, .upstream, 105, 25, .{ 8, 18 }, false },
        .{ 19, .offset, 5, 45, .{ 19, 19 }, false },
        .{ 20, .offset, 5, 65, .{ 20, 24 }, false },
        .{ 24, .offset, 45, 65, .{ 20, 24 }, false },
        .{ 99, .offset, 45, 65, .{ 20, 24 }, false },
    }) |row| {
        errdefer std.debug.print("{t} {d}\n", .{ row[1], row[0] });
        const place = try ask(&f, id, .{ .kind = .offset, .offset = row[0], .upstream = row[1] == .upstream });
        try testing.expectEqual(@min(row[0], text.len), place.offset);
        try testing.expectEqual([2]f64{ row[2], row[3] }, [2]f64{ place.caret.x, place.line.y });
        try testing.expectEqual(row[4], [2]usize{ place.first, place.last });
        try testing.expectEqual(row[5], place.wraps);
        try testing.expectEqual(row[1] == .upstream and row[5], place.upstream);
        // As high as the font, in the middle of the line.
        try testing.expectEqual(platform.Rect{ .x = row[2], .y = row[3] + 5, .height = 10 }, place.caret);
        try testing.expectEqual(20, place.line.height);
    }
    const Point = struct { f64, f64, usize, bool };
    const points = [_]Point{
        .{ 5 + 23, 15, 2, false }, .{ 5 + 27, 15, 3, false }, .{ 0, 15, 0, false },
        // Right of a line that wraps is its end.
        .{ 104, 15, 8, true },     .{ 104, 35, 18, false },   .{ 60, 55, 19, false },
        // Above the first line and under the last one, whatever is under the point.
        .{ 60, 3, 0, false },      .{ 5, 90, 24, false },
    };
    for (points) |point| {
        errdefer std.debug.print("{d}, {d}\n", .{ point[0], point[1] });
        const place = try ask(&f, id, .{ .kind = .point, .point = .{ .x = point[0], .y = point[1] } });
        try testing.expectEqual(point[2], place.offset);
        try testing.expectEqual(point[3], place.upstream);
    }
    // Scrolled, all of it is higher by that.
    f.layout.setScrollPosition(TestTree.document, .{ .id = id }, .{ .y = 20 }, .instant);
    try testing.expectEqual(45, (try ask(&f, id, .{ .kind = .offset, .offset = 20 })).line.y);
    try testing.expectEqual(18, (try ask(&f, id, .{ .kind = .point, .point = .{ .x = 104, .y = 15 } })).offset);
}

test "the caret of a field is on its one line, which stands in its middle" {
    var f = try open();
    defer f.deinit();
    var style = field(100, 40);
    style.text_align = .right;
    const short = try control(&f, "input", style, "abc");
    const long = try control(&f, "input", field(100, 40), comptime many("\u{2022}", 20));
    const empty = try control(&f, "input", field(100, 40), "");
    const low = try control(&f, "input", field(100, 20), "abc");
    try f.start();
    const x = (try f.rect(short)).x;
    const place = try ask(&f, short, .{ .kind = .offset, .offset = 1 });
    // The line is as high as its letters where the field is higher than its line height.
    try testing.expectEqual([4]f64{ x + 80, 15, 15, 10 }, [4]f64{ place.caret.x, place.caret.y, place.line.y, place.line.height });
    const in_low = try ask(&f, low, .{ .kind = .offset, .offset = 1 });
    try testing.expectEqual([3]f64{ 5, 0, 20 }, [3]f64{ in_low.caret.y - (try f.rect(low)).y, in_low.line.y - (try f.rect(low)).y, in_low.line.height });
    try testing.expectEqual(2, (try ask(&f, short, .{ .kind = .point, .point = .{ .x = x + 89, .y = 20 } })).offset);
    try testing.expectEqual(0, (try ask(&f, short, .{ .kind = .point, .point = .{ .x = x + 99, .y = 5 } })).offset);
    try testing.expectEqual(3, (try ask(&f, short, .{ .kind = .point, .point = .{ .x = x, .y = 35 } })).offset);
    // Three bytes a dot, scrolled by three of them.
    f.layout.setScrollPosition(TestTree.document, .{ .id = long }, .{ .x = 30, .y = 7 }, .instant);
    try testing.expectEqual(platform.Point{ .x = 30 }, f.layout.scrollPosition(TestTree.document, .{ .id = long }));
    const left = (try f.rect(long)).x;
    try testing.expectEqual(15, (try ask(&f, long, .{ .kind = .point, .point = .{ .x = left + 21, .y = 20 } })).offset);
    try testing.expectEqual(left - 30, (try ask(&f, long, .{ .kind = .offset })).caret.x);
    try testing.expectEqual(0, (try ask(&f, empty, .{ .kind = .point, .point = .{ .x = 500, .y = 20 } })).offset);
    // No text of its own.
    const div = try f.tree.element(3, "div", test_tree.block());
    f.inserted(3, div);
    try testing.expectEqual(null, f.layout.textPlace(TestTree.document, .{ .id = div }, .{ .kind = .offset }));
}

test "a caret in a text that runs to the left, or both ways, stands beside its letter as it is seen, and a point finds that one" {
    const Case = struct {
        name: []const u8 = "input",
        direction: LayoutStyle.Direction = .ltr,
        by_letters: bool = false,
        text: []const u8,
        /// An offset, and how far from the left the caret is before the letter there.
        carets: []const [2]f64,
        /// How far from the left a point is on the first line, and the offset that it finds.
        points: []const [2]f64 = &.{},
    };
    const cases = [_]Case{
        .{ .direction = .rtl, .text = "\u{5D0}\u{5D1}\u{5D2}", .carets = &.{ .{ 0, 100 }, .{ 2, 90 }, .{ 4, 80 }, .{ 6, 70 } }, .points = &.{ .{ 97, 0 }, .{ 93, 2 }, .{ 83, 4 }, .{ 72, 6 }, .{ 5, 6 } } },
        .{ .text = "\u{5D0}\u{5D1}\u{5D2}", .carets = &.{ .{ 0, 30 }, .{ 2, 20 }, .{ 6, 0 } }, .points = &.{ .{ 2, 6 }, .{ 8, 4 }, .{ 28, 0 } } },
        .{ .direction = .rtl, .text = "abc", .carets = &.{ .{ 0, 70 }, .{ 1, 80 }, .{ 3, 100 } }, .points = &.{ .{ 72, 0 }, .{ 88, 2 }, .{ 98, 3 } } },
        // Between the two kinds of letters an offset is before the letter behind it.
        .{ .text = "a \u{5D0}\u{5D1}\u{5D2} d", .carets = &.{ .{ 0, 0 }, .{ 1, 10 }, .{ 2, 50 }, .{ 4, 40 }, .{ 6, 30 }, .{ 8, 50 }, .{ 9, 60 }, .{ 10, 70 } }, .points = &.{ .{ 2, 0 }, .{ 22, 8 }, .{ 28, 6 }, .{ 43, 4 }, .{ 48, 2 }, .{ 53, 8 }, .{ 68, 10 } } },
        // `dir=auto`: by the first letter of each paragraph.
        .{ .name = "textarea", .by_letters = true, .text = "\u{5D0}\u{5D1} c\nd \u{5D0}", .carets = &.{ .{ 0, 40 }, .{ 2, 30 }, .{ 5, 0 }, .{ 7, 0 }, .{ 9, 30 } }, .points = &.{ .{ 38, 0 }, .{ 2, 5 } } },
        // Lines that wrap.
        .{ .name = "textarea", .direction = .rtl, .text = "\u{5D0}\u{5D1}\u{5D2}\u{5D3} \u{5D4}\u{5D5}\u{5D6}\u{5D7}\u{5D8}\u{5D9}", .carets = &.{ .{ 0, 100 }, .{ 6, 70 }, .{ 9, 100 }, .{ 11, 90 }, .{ 21, 40 } }, .points = &.{.{ 93, 2 }} },
    };
    var f = try open();
    defer f.deinit();
    for (cases) |case| {
        var style = if (case.name.len == 5) field(100, 20) else area(100, 60);
        style.direction = case.direction;
        if (case.by_letters) style.unicode_bidi = .plaintext;
        _ = try control(&f, case.name, style, case.text);
    }
    try f.start();
    for (cases, 4..) |case, id| {
        errdefer std.debug.print("\"{s}\"\n", .{case.text});
        const rect = try f.rect(id);
        for (case.carets) |row| {
            errdefer std.debug.print("before byte {d}\n", .{row[0]});
            const place = try ask(&f, id, .{ .kind = .offset, .offset = @intFromFloat(row[0]) });
            try testing.expectEqual(row[1], place.caret.x - rect.x);
        }
        for (case.points) |row| {
            errdefer std.debug.print("at {d}\n", .{row[0]});
            const place = try ask(&f, id, .{ .kind = .point, .point = .{ .x = rect.x + row[0], .y = rect.y + 10 } });
            try testing.expectEqual(row[1], @as(f64, @floatFromInt(place.offset)));
            // The line is all of it.
            try testing.expectEqual(0, place.first);
        }
    }
    // ... or behind the one before it, for who asks for that: of "a " and three letters of Hebrew.
    try testing.expectEqual(20, (try ask(&f, 7, .{ .kind = .offset, .offset = 2, .upstream = true })).caret.x - (try f.rect(7)).x);
    try testing.expectEqual(20, (try ask(&f, 7, .{ .kind = .offset, .offset = 8, .upstream = true })).caret.x - (try f.rect(7)).x);
    // One that is wider than its field begins at the right.
    var style = field(100, 20);
    style.direction = .rtl;
    const long = try control(&f, "input", style, comptime many("\u{5D0}", 15));
    f.inserted(3, long);
    const rect = try f.rect(long);
    try testing.expectEqual(150, metrics(&f, long).scroll_width);
    try testing.expectEqual(100, (try ask(&f, long, .{ .kind = .offset })).caret.x - rect.x);
    try testing.expectEqual(20, (try ask(&f, long, .{ .kind = .point, .point = .{ .x = rect.x + 1, .y = rect.y + 10 } })).offset);
    f.layout.setScrollPosition(TestTree.document, .{ .id = long }, .{ .x = -1000 }, .instant);
    try testing.expectEqual(platform.Point{ .x = -50 }, f.layout.scrollPosition(TestTree.document, .{ .id = long }));
    try testing.expectEqual(30, (try ask(&f, long, .{ .kind = .point, .point = .{ .x = rect.x + 1, .y = rect.y + 10 } })).offset);
}

test "a caret among lines that go down lies across them, beside its letter" {
    const modes = [_]LayoutStyle.WritingMode{ .vertical_rl, .vertical_lr, .sideways_lr };
    // Of 24 pixels 7 are over a letter and 7 under it.
    const wanted = [_][2]f64{ .{ 83, 10 }, .{ 31, 10 }, .{ 31, 70 } };
    var f = try open();
    defer f.deinit();
    var ids: [modes.len]u64 = undefined;
    for (modes, &ids) |mode, *id| {
        var style = area(100, 80);
        style.line_height.value = 24;
        style.writing_mode = mode;
        id.* = try control(&f, "textarea", style, "abc\ndef");
    }
    try f.start();
    for (ids, wanted) |id, place| {
        const from = try f.rect(id);
        const first = (try ask(&f, id, .{ .kind = .offset, .offset = 1 })).caret;
        const second = (try ask(&f, id, .{ .kind = .offset, .offset = 5 })).caret;
        try testing.expectEqual([4]f64{ 10, 0, 10, 0 }, [4]f64{ first.width, first.height, second.width, second.height });
        try testing.expectEqual(place, [2]f64{ @max(first.x, second.x) - from.x, second.y - from.y });
        try testing.expectEqual(@as(f64, 24), @abs(second.x - first.x));
    }
}

test "of a text of very many lines only how far it goes is kept" {
    var f = try open();
    defer f.deinit();
    const text = try testing.allocator.alloc(u8, 40_000);
    defer testing.allocator.free(text);
    for (text, 0..) |*byte, i| byte.* = if (i % 2 == 0) 'x' else '\n';
    const id = try control(&f, "textarea", area(200, 60), text);
    try f.start();
    f.layout.setScrollPosition(TestTree.document, .{ .id = id }, .{ .y = 1e9 }, .instant);
    try testing.expectEqual(20_001 * 20 - 60, f.layout.scrollPosition(TestTree.document, .{ .id = id }).y);
    try testing.expectEqual(1, f.doc().control.made);
    try testing.expectEqual(0, f.doc().control.lines.capacity);
    try testing.expectEqual(20_000, (try ask(&f, id, .{ .kind = .offset, .offset = 20_000 })).first);
    try testing.expectEqual(2, f.doc().control.made);
    try testing.expectEqual(0, f.doc().control.lines.capacity);
}

test "the smallest width of a text is its widest word, and with overflow-wrap: anywhere its widest letter" {
    for ([_]LayoutStyle.OverflowWrap{ .normal, .break_word, .anywhere }, [_]f64{ 60, 60, 10 }) |wrap, width| {
        var f = try open();
        defer f.deinit();
        var style = test_tree.block();
        style.width = .{ .kind = .min_content };
        style.overflow_wrap = wrap;
        const box = try f.tree.element(3, "div", style);
        _ = try f.tree.text(box, "ab longer c");
        try f.start();
        try testing.expectEqual(width, (try f.rect(box)).width);
    }
}

test "a word that no line has room for is broken between letters where overflow-wrap says so, and nowhere else" {
    const Case = struct { wrap: LayoutStyle.OverflowWrap = .break_word, text: []const u8, height: f64, indent: f64 = 0, whole: bool = true };
    for ([_]Case{
        .{ .text = comptime many("x", 25), .height = 60 },
        .{ .text = comptime many("x", 25), .wrap = .anywhere, .height = 60 },
        .{ .text = comptime many("x", 25), .wrap = .normal, .height = 20 },
        // A line that has a better place breaks there, and the word begins on the next one.
        .{ .text = "ab " ++ comptime many("x", 25), .height = 80 },
        .{ .text = comptime many("x", 25) ++ " ab", .height = 60 },
        .{ .text = "ab cd", .height = 20 },
        // The first line has less room.
        .{ .text = comptime many("x", 9), .indent = 30, .height = 40 },
        .{ .text = "ab " ++ comptime many("x", 9), .indent = 30, .height = 40 },
        // Two pieces of one word, each of which has room.
        .{ .text = comptime many("x", 7), .whole = false, .height = 40 },
    }) |case| {
        errdefer std.debug.print("{t} \"{s}\"\n", .{ case.wrap, case.text });
        var f = try open();
        defer f.deinit();
        var style = test_tree.block();
        style.width = LayoutLength.fixed(100);
        style.line_height = .{ .kind = .length, .value = 20 };
        style.overflow_wrap = case.wrap;
        style.text_indent = LayoutLength.fixed(case.indent);
        const box = try f.tree.element(3, "div", style);
        _ = try f.tree.text(box, case.text);
        if (!case.whole) {
            var inner = style;
            inner.display = .{ .outer = .inline_ };
            inner.width = .{};
            const span = try f.tree.element(box, "b", inner);
            _ = try f.tree.text(span, case.text);
        }
        try f.start();
        try testing.expectEqual(case.height, (try f.rect(box)).height);
    }
}

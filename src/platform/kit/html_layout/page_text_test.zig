//! Which letter of a page a point is nearest to, and where a letter is (page_text.zig; GitHub #1143, #514).

const std = @import("std");
const platform = @import("platform");
const test_tree = @import("test_tree.zig");
const page_text = @import("page_text.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const TestTree = test_tree.TestTree;

/// A page of blocks as wide as `width`, letters of 10 by 10 in lines of 20.
fn open() !Fixture {
    var f = try Fixture.init();
    errdefer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    try testing.expectEqual(3, body);
    return f;
}

fn blockOf(width: ?f64) LayoutStyle {
    var style = test_tree.block();
    if (width) |px| style.width = LayoutLength.fixed(px);
    style.line_height = .{ .kind = .length, .value = 20 };
    return style;
}

fn spanOf(around: LayoutStyle) LayoutStyle {
    var style = around;
    style.display = .{ .outer = .inline_ };
    style.width = .{};
    style.height = .{};
    return style;
}

const Found = struct { u64, usize };

/// The node and the offset that a point in `id` is nearest to.
fn at(f: *Fixture, id: u64, x: f64, y: f64) !Found {
    const place = f.layout.textPlace(TestTree.document, .{ .id = id }, .{ .kind = .point, .point = .{ .x = x, .y = y } }) orelse return error.NoPlace;
    return .{ place.node.id, place.offset };
}

fn of(f: *Fixture, id: u64, offset: usize) !platform.TextPlace {
    return f.layout.textPlace(TestTree.document, .{ .id = id }, .{ .kind = .offset, .offset = offset }) orelse error.NoPlace;
}

test "a point is nearest to a letter of the line that it is level with, above the first one the text begins, and below the last one it ends" {
    var f = try open();
    defer f.deinit();
    const box = try f.tree.element(3, "div", blockOf(100));
    // Lines of "one two" and "three four".
    const text = try f.tree.text(box, "  one  two  three\nfour ");
    try f.start();
    for ([_]struct { f64, f64, usize }{
        .{ 0, 10, 2 },    .{ 23, 10, 4 },  .{ 27, 10, 5 },
        // The first of the two spaces is there, and the second one is not.
        .{ 34, 10, 5 },   .{ 36, 10, 6 },
        // The spaces that the line wraps at are on none.
         .{ 200, 10, 10 },
        .{ 0, 30, 12 },   .{ 52, 30, 17 }, .{ 58, 30, 18 },
        .{ 200, 30, 22 }, .{ 200, -5, 2 }, .{ 0, 45, 22 },
    }) |row| {
        errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
        // Of the block, of the page and of what the text's line is in.
        for ([_]u64{ box, 3 }) |id| try testing.expectEqual(Found{ text, row[2] }, try at(&f, id, row[0], row[1]));
    }
    for ([_]struct { usize, f64, f64, [2]usize }{
        .{ 0, 0, 5, .{ 2, 10 } },
        .{ 3, 10, 5, .{ 2, 10 } },
        .{ 10, 70, 5, .{ 2, 10 } },
        .{ 11, 70, 5, .{ 2, 10 } },
        .{ 12, 0, 25, .{ 12, 22 } },
        .{ 22, 100, 25, .{ 12, 22 } },
        .{ 99, 100, 25, .{ 12, 22 } },
    }) |row| {
        errdefer std.debug.print("{d}\n", .{row[0]});
        const place = try of(&f, text, row[0]);
        try testing.expectEqual(platform.Rect{ .x = row[1], .y = row[2], .height = 10 }, place.caret);
        try testing.expectEqual(row[3], [2]usize{ place.first, place.last });
        try testing.expectEqual(text, place.node.id);
    }
}

test "a point is in the text that is there, of several on a line" {
    var f = try open();
    defer f.deinit();
    const style = blockOf(300);
    const box = try f.tree.element(3, "div", style);
    const one = try f.tree.text(box, "one ");
    const bold = try f.tree.element(box, "b", spanOf(style));
    const two = try f.tree.text(bold, "two");
    const three = try f.tree.text(box, " three");
    try f.start();
    for ([_]struct { f64, Found }{ .{ 13, .{ one, 1 } }, .{ 53, .{ two, 1 } }, .{ 41, .{ two, 0 } }, .{ 69, .{ two, 3 } }, .{ 74, .{ three, 0 } }, .{ 93, .{ three, 2 } }, .{ 250, .{ three, 6 } } }) |row| {
        errdefer std.debug.print("{d}\n", .{row[0]});
        try testing.expectEqual(row[1], try at(&f, box, row[0], 10));
    }
    // Asked of the element that it is in.
    try testing.expectEqual(Found{ two, 3 }, try at(&f, bold, 250, 10));
    try testing.expectEqual(40, (try of(&f, two, 0)).caret.x);
    try testing.expectEqual(70, (try of(&f, three, 0)).caret.x);
}

test "a space that a text begins with stands on its line where a letter is before it, and nowhere where the line wraps there" {
    var f = try open();
    defer f.deinit();
    const style = blockOf(100);
    const Case = struct { []const u8, []const u8, usize, f64, f64 };
    for ([_]Case{
        // Before, after; the first letter of that, and where it is.
        .{ "ab", " cd", 0, 20, 5 },
        .{ "ab ", " cd", 1, 30, 5 },
        .{ "aaaa bbbb", " cccc", 1, 0, 25 },
        .{ "aaaa bbbbb", " cccc dd", 1, 0, 25 },
        .{ "", " cd", 1, 0, 5 },
        .{ "ab", "  \n cd ef gh", 0, 20, 5 },
    }) |case| {
        errdefer std.debug.print("\"{s}\" and \"{s}\"\n", .{ case[0], case[1] });
        const box = try f.tree.element(3, "div", style);
        const bold = try f.tree.element(box, "b", spanOf(style));
        _ = try f.tree.text(bold, case[0]);
        const text = try f.tree.text(box, case[1]);
        if (f.layout.source == null) try f.start() else f.inserted(3, box);
        const top = (try f.rect(box)).y;
        const place = try of(&f, text, 0);
        try testing.expectEqual(case[2], place.first);
        try testing.expectEqual([2]f64{ case[3], case[4] }, [2]f64{ place.caret.x, place.caret.y - top });
    }
}

test "the space that a text begins with is there behind an image that stands above all of its letters, by a margin below it or at the top of a high line (GitHub #2094)" {
    var f = try open();
    defer f.deinit();
    const style = blockOf(300);
    const Case = struct { margin: f64 = 0, align_to: platform.LayoutVerticalAlign.Kind = .baseline, line: f64 = 0 };
    for ([_]Case{ .{ .margin = 15 }, .{ .margin = 40 }, .{ .align_to = .top, .line = 80 }, .{ .align_to = .bottom, .line = 80 } }) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var own = style;
        if (case.line != 0) own.line_height = .{ .kind = .length, .value = case.line };
        const box = try f.tree.element(3, "div", own);
        var shown = spanOf(style);
        shown.margin[2] = LayoutLength.fixed(case.margin);
        shown.vertical_align = .{ .kind = case.align_to };
        const image = try f.tree.element(box, "img", shown);
        f.tree.setNatural(image, .{ .has_width = true, .width = 40, .has_height = true, .height = 10 });
        const behind = try f.tree.text(box, " cd");
        if (f.layout.source == null) try f.start() else f.inserted(3, box);
        for ([_]f64{ 40, 50, 60, 70 }, 0..) |x, letter| try testing.expectEqual(x, (try of(&f, behind, letter)).caret.x);
    }
}

test "the empty lines of a text that keeps its line breaks have a place each" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(100);
    style.white_space_collapse = .preserve;
    style.text_wrap_mode = .nowrap;
    const box = try f.tree.element(3, "pre", style);
    const text = try f.tree.text(box, "\n\nab\n\n  c\n\n\n");
    try f.start();
    // The lines: "", "", "ab", "", "  c", "", "".
    for ([_]struct { f64, f64, usize }{
        .{ 0, 10, 0 },   .{ 50, 30, 1 },  .{ 14, 50, 3 },  .{ 50, 50, 4 },
        .{ 50, 70, 5 },  .{ 4, 90, 6 },   .{ 16, 90, 8 },  .{ 90, 90, 9 },
        .{ 0, 110, 10 }, .{ 0, 130, 11 }, .{ 0, 500, 11 },
    }) |row| {
        errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
        try testing.expectEqual(Found{ text, row[2] }, try at(&f, box, row[0], row[1]));
    }
    for ([_]struct { usize, f64, f64 }{ .{ 0, 0, 5 }, .{ 1, 0, 25 }, .{ 2, 0, 45 }, .{ 4, 20, 45 }, .{ 5, 0, 65 }, .{ 7, 10, 85 }, .{ 10, 0, 105 }, .{ 11, 0, 125 } }) |row| {
        errdefer std.debug.print("{d}\n", .{row[0]});
        try testing.expectEqual(platform.Rect{ .x = row[1], .y = row[2], .height = 10 }, (try of(&f, text, row[0])).caret);
    }
}

test "the spaces that hang where a line wraps are on it, and a broken word is on both lines" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(100);
    style.white_space_collapse = .preserve;
    style.overflow_wrap = .break_word;
    const box = try f.tree.element(3, "div", style);
    const text = try f.tree.text(box, "aaaa bbbb    cc dddddddddddddd");
    try f.start();
    // Lines of "aaaa bbbb    ", "cc ", "dddddddddd" and "dddd".
    try testing.expectEqual([2]usize{ 0, 13 }, [2]usize{ (try of(&f, text, 5)).first, (try of(&f, text, 5)).last });
    try testing.expectEqual(100, (try of(&f, text, 12)).caret.x);
    try testing.expectEqual(Found{ text, 13 }, try at(&f, box, 300, 10));
    try testing.expectEqual(Found{ text, 13 }, try at(&f, box, 0, 30));
    const broken = f.layout.textPlace(TestTree.document, .{ .id = text }, .{ .kind = .offset, .offset = 26, .upstream = true }).?;
    try testing.expectEqual([3]f64{ 100, 45, 1 }, [3]f64{ broken.caret.x, broken.caret.y, @floatFromInt(@intFromBool(broken.upstream)) });
    try testing.expectEqual([2]f64{ 0, 65 }, [2]f64{ (try of(&f, text, 26)).caret.x, (try of(&f, text, 26)).caret.y });
    // The point says which end of the line it is.
    const end = f.layout.textPlace(TestTree.document, .{ .id = box }, .{ .kind = .point, .point = .{ .x = 300, .y = 50 } }).?;
    try testing.expectEqual(26, end.offset);
    try testing.expect(end.upstream);
}

test "down to the line it is the box that the point is level with, else the one below it, else the last one" {
    var f = try open();
    defer f.deinit();
    const outer = try f.tree.element(3, "div", blockOf(300));
    var paragraph = blockOf(null);
    paragraph.margin = .{ LayoutLength.fixed(10), .{}, LayoutLength.fixed(10), .{} };
    const first = try f.tree.element(outer, "p", paragraph);
    const first_text = try f.tree.text(first, "first line");
    const empty = try f.tree.element(outer, "p", paragraph);
    const line_break = try f.tree.element(empty, "br", spanOf(paragraph));
    // Nothing that a caret could be in.
    var bare = blockOf(null);
    bare.height = LayoutLength.fixed(30);
    _ = try f.tree.element(outer, "div", bare);
    const last = try f.tree.element(outer, "p", paragraph);
    const last_text = try f.tree.text(last, "third");
    try f.start();
    // first: 10 to 30, empty: 40 to 60, the bare one: 70 to 100, last: 110 to 130.
    for ([_]struct { f64, f64, Found }{
        .{ 23, 20, .{ first_text, 2 } },
        .{ 23, 5, .{ first_text, 0 } },
        .{ 23, 50, .{ line_break, 0 } },
        .{ 290, 35, .{ line_break, 0 } },
        .{ 23, 80, .{ last_text, 0 } },
        .{ 33, 120, .{ last_text, 3 } },
        .{ 23, 500, .{ last_text, 5 } },
    }) |row| {
        errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
        try testing.expectEqual(row[2], try at(&f, outer, row[0], row[1]));
    }
    // An element with nothing in it.
    try testing.expectError(error.NoPlace, at(&f, 9, 0, 0));
}

test "a caret is beside an image and before a line break, and in what an inline block holds" {
    var f = try open();
    defer f.deinit();
    const style = blockOf(300);
    const box = try f.tree.element(3, "div", style);
    const before = try f.tree.text(box, "ab");
    const image = try f.tree.element(box, "img", spanOf(style));
    f.tree.setNatural(image, .{ .has_width = true, .width = 40, .has_height = true, .height = 20 });
    const behind = try f.tree.text(box, "cd");
    const first_break = try f.tree.element(box, "br", spanOf(style));
    const second_break = try f.tree.element(box, "br", spanOf(style));
    var inner = style;
    inner.display = test_tree.inlineBlock().display;
    inner.width = LayoutLength.fixed(50);
    const inline_block = try f.tree.element(box, "span", inner);
    const held = try f.tree.text(inline_block, "ef gh ij");
    try f.start();
    const height = (try f.rect(image)).height;
    try testing.expectEqual(20, height);
    const second = (try f.rect(second_break)).y;
    const third = (try f.rect(inline_block)).y;
    for ([_]struct { f64, f64, Found }{
        .{ 13, 10, .{ before, 1 } },
        // The very middle of a letter is behind it, and of an image before it.
        .{ 14.9, 10, .{ before, 1 } },
        .{ 15, 10, .{ before, 2 } },
        .{ 30, 10, .{ image, 0 } },
        .{ 40, 10, .{ image, 0 } },
        .{ 40.1, 10, .{ image, 1 } },
        .{ 55, 10, .{ image, 1 } },
        .{ 72, 10, .{ behind, 1 } },
        .{ 200, 10, .{ behind, 2 } },
        .{ 200, second + 5, .{ second_break, 0 } },
        .{ 13, third + 10, .{ held, 1 } },
        .{ 13, third + 30, .{ held, 7 } },
        .{ 200, third + 10, .{ held, 5 } },
        .{ 200, 900, .{ held, 8 } },
    }) |row| {
        errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
        try testing.expectEqual(row[2], try at(&f, box, row[0], row[1]));
    }
    _ = first_break;
}

test "a line break that a text begins with ends the line of what stands before it" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(300);
    style.white_space_collapse = .preserve;
    const box = try f.tree.element(3, "div", style);
    const before = try f.tree.text(box, "ab");
    const behind = try f.tree.text(try f.tree.element(box, "b", spanOf(style)), "\ncd\n");
    const image = try f.tree.element(box, "img", spanOf(style));
    // (No higher than the letters, so that its line is not.)
    f.tree.setNatural(image, .{ .has_width = true, .width = 40, .has_height = true, .height = 8 });
    const last = try f.tree.text(box, "\n\nef");
    try f.start();
    const first_line = (try of(&f, before, 0)).caret.y;
    for ([_]struct { u64, usize, f64, f64 }{
        // The text, the offset, how far across the caret is, and how many lines down.
        .{ before, 2, 20, 0 }, .{ behind, 0, 20, 0 }, .{ behind, 1, 0, 1 }, .{ behind, 3, 20, 1 },
        .{ last, 0, 40, 2 },   .{ last, 1, 0, 3 },    .{ last, 2, 0, 4 },   .{ last, 4, 20, 4 },
    }) |row| {
        errdefer std.debug.print("{d} of {d}\n", .{ row[1], row[0] });
        const caret = (try of(&f, row[0], row[1])).caret;
        try testing.expectEqual([2]f64{ row[2], first_line + 20 * row[3] }, [2]f64{ caret.x, caret.y });
    }
}

test "a line break behind larger letters stands on their baseline, as high as its own" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(300);
    style.white_space_collapse = .preserve;
    const box = try f.tree.element(3, "div", style);
    var large = spanOf(style);
    large.font_size = 30;
    const before = try f.tree.text(try f.tree.element(box, "b", large), "ab");
    const behind = try f.tree.text(box, "\ncd");
    try f.start();
    // (Ahem: 24 px of the larger letters are over the baseline, and 8 of the others.)
    const caret = (try of(&f, behind, 0)).caret;
    try testing.expectEqual([3]f64{ 60, (try of(&f, before, 0)).caret.y + 16, 10 }, [3]f64{ caret.x, caret.y, caret.height });
}

test "a line break that comes behind spaces which collapse ends the line of what stands before it too" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(300);
    style.white_space_collapse = .preserve_breaks;
    const box = try f.tree.element(3, "div", style);
    const before = try f.tree.text(box, "ab");
    const behind = try f.tree.text(box, "  \n cd");
    try f.start();
    const end = (try of(&f, before, 2)).caret;
    const letter = (try of(&f, behind, 4)).caret;
    try testing.expectEqual([2]f64{ 20, 0 }, [2]f64{ end.x - letter.x, end.y - letter.y + 20 });
    // The line break is at the end of the first line, and no empty line is there beside its letters.
    try testing.expectEqual(end, (try of(&f, behind, 2)).caret);
    try testing.expectEqual(Found{ before, 0 }, try at(&f, box, 0, end.y + 5));
}

test "what comes behind a text that ends with a line break and spaces which collapse is on the next line" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(300);
    style.white_space_collapse = .preserve_breaks;
    const box = try f.tree.element(3, "div", style);
    // "ab", an empty line, and "cd".
    const upper = try f.tree.text(box, "ab \n \n ");
    const lower = try f.tree.text(box, "cd");
    try f.start();
    const top = (try of(&f, upper, 0)).caret.y;
    try testing.expectEqual(top + 40, (try of(&f, lower, 0)).caret.y);
    try testing.expectEqual(Found{ upper, 2 }, try at(&f, box, 200, top + 5));
    try testing.expectEqual(Found{ upper, 5 }, try at(&f, box, 200, top + 25));
    try testing.expectEqual(Found{ lower, 2 }, try at(&f, box, 200, top + 45));
}

test "the space before a letter that is not shown is one with the space that the next text begins with (GitHub #1512)" {
    var f = try open();
    defer f.deinit();
    // (Under `lowercase` this source shows nothing for an "\u{E9}": test_tree.zig `shownTextOf`.)
    var style = blockOf(300);
    style.text_transform = .lowercase;
    const box = try f.tree.element(3, "div", style);
    var lines: [3]u64 = undefined;
    var texts: [3]u64 = undefined;
    for (&lines, &texts, [_][]const u8{ "a \u{E9}", "a \u{E9}\u{E9}", "a\u{E9} " }) |*line, *text, before| {
        line.* = try f.tree.element(box, "p", style);
        _ = try f.tree.text(try f.tree.element(line.*, "b", spanOf(style)), before);
        text.* = try f.tree.text(line.*, " bc");
    }
    try f.start();
    // "a bc", of 10 px each.
    for (texts, lines) |text, line| for ([_]struct { usize, f64 }{ .{ 1, 20 }, .{ 2, 30 }, .{ 3, 40 } }) |row| {
        errdefer std.debug.print("{d} of {d}\n", .{ row[0], text });
        const place = try of(&f, text, row[0]);
        try testing.expectEqual(row[1], place.caret.x);
        try testing.expectEqual(Found{ text, row[0] }, try at(&f, line, row[1] + 1, place.caret.y + 5));
    };
}

test "a space that goes with the end of its source line takes no room, though a letter that is not shown is between the two (GitHub #2510)" {
    for ([_][]const u8{ "a \u{E9}\n\u{3002}i", "a \n\u{3002}i", "a\n\u{E9} \u{3002}i", "a\u{E9} \u{E9}\n\u{E9}\u{3002}i" }) |letters| {
        errdefer std.debug.print("{s}\n", .{letters});
        var f = try open();
        defer f.deinit();
        // (Under `lowercase` this source shows nothing for an "\u{E9}": test_tree.zig `shownTextOf`.)
        var style = blockOf(300);
        style.text_transform = .lowercase;
        const box = try f.tree.element(3, "div", style);
        try f.tree.setAttribute(box, "lang", "ja");
        const text = try f.tree.text(box, letters);
        try f.start();
        // "a\u{3002}i", in lines of Japanese: the "i" is the last letter of its line, and a point at its left edge finds it.
        const lines = try f.layout.clientRects(TestTree.document, .{ .id = text }, testing.allocator);
        defer testing.allocator.free(lines);
        const place = try of(&f, text, letters.len - 1);
        try testing.expectEqual(lines[0].x + lines[0].width, (try of(&f, text, letters.len)).caret.x);
        try testing.expectApproxEqAbs(lines[0].width - 10, place.caret.x - lines[0].x, 0.01);
        try testing.expectEqual(Found{ text, letters.len - 1 }, try at(&f, box, place.caret.x + 0.5, place.caret.y + 5));
    }
}

test "the space that a text begins with is there behind an image whose margin takes back some of its room" {
    var f = try open();
    defer f.deinit();
    const style = blockOf(300);
    const box = try f.tree.element(3, "div", style);
    var over = spanOf(style);
    over.margin[1] = LayoutLength.fixed(-10);
    const image = try f.tree.element(box, "img", over);
    f.tree.setNatural(image, .{ .has_width = true, .width = 40, .has_height = true, .height = 20 });
    const behind = try f.tree.text(box, " cd");
    try f.start();
    for ([_]f64{ 30, 40, 50, 60 }, 0..) |x, letter| try testing.expectEqual(x, (try of(&f, behind, letter)).caret.x);
}

test "the lines of a control are in the order that they are read in: a part for all that goes the same way" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Part = struct { u32, u32, f64, f64, u8 };
    const Row = struct { []const u8, platform.LayoutStyle.Direction, platform.LayoutStyle.UnicodeBidi, []const Part };
    for ([_]Row{
        .{ "ab cd", .ltr, .normal, &.{.{ 0, 5, 0, 50, 0 }} },
        // Digits and signs alone, from right to left: "@", "123" and "!".
        .{ "!123@", .rtl, .normal, &.{ .{ 4, 5, 0, 10, 1 }, .{ 1, 4, 10, 40, 2 }, .{ 0, 1, 40, 50, 1 } } },
        // By the first letter of each paragraph, and one of signs alone is from left to right.
        .{ "...!", .rtl, .plaintext, &.{.{ 0, 4, 0, 40, 0 }} },
        .{ "a \u{5D0}\u{5D1}", .ltr, .normal, &.{ .{ 0, 2, 0, 20, 0 }, .{ 2, 6, 20, 40, 1 } } },
        .{ "\u{5D0}\u{5D1} a", .ltr, .plaintext, &.{ .{ 5, 6, 0, 10, 2 }, .{ 0, 5, 10, 40, 1 } } },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var style = blockOf(300);
        style.direction = row[1];
        style.unicode_bidi = row[2];
        // utf-8: a literal of the test
        const letters: f64 = @floatFromInt(try std.unicode.utf8CountCodepoints(row[0]));
        const lines = [_]page_text.Line{.{ .first = 0, .last = @intCast(row[0].len), .left = 0, .right = 10 * letters, .top = 0, .height = 10, .baseline = 8 }};
        const parts = try page_text.bothWays(.same(row[0]), &style, &lines, arena.allocator());
        try testing.expectEqual(row[3].len, parts.len);
        for (row[3], parts) |want, part| try testing.expectEqual(want, Part{ part.first, part.last, part.left, part.right, part.level });
    }
}

test "a line that begins farther to the right than the one before it ends is a line of its own" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(100);
    style.text_align = .right;
    const box = try f.tree.element(3, "div", style);
    var float = blockOf(30);
    float.height = LayoutLength.fixed(10);
    float.float = .right;
    _ = try f.tree.element(box, "div", float);
    // The float leaves the first line 70 px, which the letters fill but for 10; the image under it has 100.
    const text = try f.tree.text(box, "xxx xx");
    const image = try f.tree.element(box, "img", spanOf(style));
    f.tree.setNatural(image, .{ .has_width = true, .width = 15, .has_height = true, .height = 15 });
    try f.start();
    const first = (try of(&f, text, 0)).caret;
    try testing.expectEqual(10, first.x);
    try testing.expectEqual(Found{ text, 6 }, try at(&f, box, 99, first.y + 5));
    try testing.expectEqual(Found{ image, 0 }, try at(&f, box, 86, first.y + 25));
    try testing.expectEqual(Found{ image, 0 }, try at(&f, box, 0, first.y + 25));
}

test "a justified line goes from side to side, but for the last one and one that a line break ends" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(100);
    style.text_align = .justify;
    const box = try f.tree.element(3, "div", style);
    // "aa bb cc", 80 px of 100: each space has 10 more.
    const text = try f.tree.text(box, "aa bb cc dd ee");
    // The same with an inline box in the middle, whose own space is one of them.
    const other = try f.tree.element(3, "div", style);
    const before = try f.tree.text(other, "aa ");
    const inner = try f.tree.element(other, "b", spanOf(style));
    const within = try f.tree.text(inner, "b b");
    const behind = try f.tree.text(other, " c dd ee");
    // The first line fills its box, the second one is before a line break, and one word alone stands where it does.
    style.white_space_collapse = .preserve;
    const broken = try f.tree.element(3, "div", style);
    const lines = try f.tree.text(broken, "aaaaa bbbb cc cc\ndddddddd eeeeee");
    try f.start();
    for ([_]struct { u64, usize, f64 }{
        .{ text, 0, 0 },    .{ text, 2, 20 },                     .{ text, 3, 40 },                                .{ text, 6, 80 },   .{ text, 7, 90 },  .{ text, 9, 0 },   .{ text, 12, 30 },
        // "aa b b c", with 20 for three spaces.
        .{ before, 1, 10 }, .{ within, 0, 20 + 10 + 20.0 / 3.0 }, .{ within, 2, 40 + 2 * (10 + 20.0 / 3.0) - 10 }, .{ behind, 1, 90 }, .{ behind, 3, 0 }, .{ lines, 6, 60 }, .{ lines, 11, 0 },
        .{ lines, 14, 30 }, .{ lines, 17, 0 },
    }) |row| {
        errdefer std.debug.print("{d} of {d}\n", .{ row[1], row[0] });
        const place = try of(&f, row[0], row[1]);
        try testing.expectApproxEqAbs(row[2], place.caret.x, 1e-3);
        try testing.expectEqual(row[1], (try at(&f, if (row[0] == text) box else if (row[0] == lines) broken else other, place.caret.x + 1, place.caret.y + 5))[1]);
    }
    const rects = try f.layout.textRects(TestTree.document, .{ .id = text }, 0, 8, testing.allocator);
    defer testing.allocator.free(rects);
    try testing.expectEqualSlices(platform.Rect, &.{.{ .x = 0, .y = 5, .width = 100, .height = 10 }}, rects);
}

test "text-wrap-style: with balance the lines are as long as one another, with pretty the last one is no word alone (CSS Text 4 5.3)" {
    const Row = struct { width: f64, text: []const u8, auto: []const u8, balance: []const u8, pretty: []const u8, indent: f64 = 0, float: f64 = 0 };
    for ([_]Row{
        // One line more is never made, and one that is alone stays as it is.
        .{ .width = 200, .text = "aaaa bbbb cccc dddd", .auto = "aaaa bbbb cccc dddd", .balance = "aaaa bbbb cccc dddd", .pretty = "aaaa bbbb cccc dddd" },
        // The last one is as long as a third of the room with `pretty`, and no longer than it needs to be.
        .{ .width = 200, .text = "aaaa bbbb cccc dddd ee", .auto = "aaaa bbbb cccc dddd|ee", .balance = "aaaa bbbb|cccc dddd ee", .pretty = "aaaa bbbb cccc|dddd ee" },
        .{ .width = 200, .text = "aaaa bbbb cccc dddd eeee ff", .auto = "aaaa bbbb cccc dddd|eeee ff", .balance = "aaaa bbbb cccc|dddd eeee ff", .pretty = "aaaa bbbb cccc dddd|eeee ff" },
        // What is gone from the last line but one is not missed two lines above.
        .{ .width = 100, .text = "aaaa bbbb cccc dddd eeee ffff g", .auto = "aaaa bbbb|cccc dddd|eeee ffff|g", .balance = "aaaa bbbb|cccc dddd|eeee ffff|g", .pretty = "aaaa bbbb|cccc dddd|eeee|ffff g" },
        // A word that has no room of its own is no reason for another line.
        .{ .width = 100, .text = "aaaaaaaaaaaaaa bb cc dd ee", .auto = "aaaaaaaaaaaaaa|bb cc dd|ee", .balance = "aaaaaaaaaaaaaa|bb cc|dd ee", .pretty = "aaaaaaaaaaaaaa|bb cc|dd ee" },
        // The first line begins behind its indent.
        .{ .width = 100, .indent = 40, .text = "aa bb cc dd ee ff", .auto = "aa bb|cc dd ee|ff", .balance = "aa|bb cc dd|ee ff", .pretty = "aa|bb cc dd|ee ff" },
        // The last paragraph is one line, which `pretty` leaves.
        .{ .width = 200, .text = "aaaa bbbb cccc dddd\nee", .auto = "aaaa bbbb cccc dddd|ee", .balance = "aaaa bbbb cccc dddd|ee", .pretty = "aaaa bbbb cccc dddd|ee" },
        .{ .width = 200, .text = "aaaa bbbb cccc dddd e\nff", .auto = "aaaa bbbb cccc dddd|e|ff", .balance = "aaaa bbbb|cccc dddd e|ff", .pretty = "aaaa bbbb cccc dddd|e|ff" },
        // Beside a float, two lines high, there is less room than below it: the lines are as much shorter as it takes (Chrome 160, Firefox 162).
        .{ .width = 235, .float = 70, .text = "abc de fg hij klm nop qrst uvw xyz!", .auto = "abc de fg hij|klm nop qrst uvw|xyz!", .balance = "abc de fg|hij klm|nop qrst uvw xyz!", .pretty = "abc de fg hij|klm nop qrst|uvw xyz!" },
    }) |row| inline for (.{ "auto", "balance", "pretty" }) |name| {
        errdefer std.debug.print("{s} of \"{s}\"\n", .{ name, row.text });
        var f = try open();
        defer f.deinit();
        var style = blockOf(row.width);
        style.text_wrap_style = @field(LayoutStyle.TextWrapStyle, name);
        style.white_space_collapse = .preserve_breaks;
        style.text_indent = LayoutLength.fixed(row.indent);
        style.text_align = .right;
        const box = try f.tree.element(3, "div", style);
        if (row.float != 0) {
            var beside = blockOf(row.float);
            beside.height = LayoutLength.fixed(40);
            beside.float = .left;
            _ = try f.tree.element(box, "div", beside);
        }
        const text = try f.tree.text(box, row.text);
        try f.start();
        var found: std.ArrayList(u8) = .empty;
        defer found.deinit(testing.allocator);
        try found.appendSlice(testing.allocator, row.text);
        // Where a letter begins a line, what is before it was the end of one.
        var above = (try of(&f, text, 0)).caret.y;
        for (row.text, 0..) |character, i| if (character != ' ' and character != '\n') {
            const caret = (try of(&f, text, i)).caret;
            if (caret.y != above) found.items[i - 1] = '|';
            above = caret.y;
        };
        try testing.expectEqualStrings(@field(row, name), found.items);
        // Every line ends at the side of the block, and not where its choice was made.
        try testing.expectEqual(row.width, (try of(&f, text, row.text.len)).caret.x);
    };
}

test "the last line of a block stands where text-align-last has it, and one that a line break ends" {
    const Last = LayoutStyle.TextAlignLast;
    // "aa bb" behind "cccccccc", in 100 px: where the first a is, and the first b, with `text-align: justify`; and where the first a is with `center`.
    for ([_]struct { Last, f64, f64, f64 }{
        .{ .auto, 0, 30, 25 }, .{ .start, 0, 30, 0 }, .{ .end, 50, 80, 50 }, .{ .left, 0, 30, 0 }, .{ .right, 50, 80, 50 }, .{ .center, 25, 55, 25 }, .{ .justify, 0, 80, 0 },
    }) |row| for ([_]LayoutStyle.TextAlign{ .justify, .center }) |all| {
        errdefer std.debug.print("{t} and {t}\n", .{ all, row[0] });
        var f = try open();
        defer f.deinit();
        var style = blockOf(100);
        style.text_align = all;
        style.text_align_last = row[0];
        style.white_space_collapse = .preserve_breaks;
        const box = try f.tree.element(3, "div", style);
        const text = try f.tree.text(box, "cccccccc aa bb\naa bb");
        // (Beside a block the lines are in a box without a node.)
        if (row[1] != 0) _ = try f.tree.element(box, "div", blockOf(10));
        try f.start();
        for ([_]usize{ 9, 15 }) |first| {
            try testing.expectEqual(if (all == .justify) row[1] else row[3], (try of(&f, text, first)).caret.x);
            if (all == .justify) try testing.expectEqual(row[2], (try of(&f, text, first + 3)).caret.x);
        }
        // The first line is as the others are.
        try testing.expectEqual(if (all == .justify) @as(f64, 0) else 10, (try of(&f, text, 0)).caret.x);
    };
}

test "a page that is scrolled has its letters where they are seen" {
    var f = try open();
    defer f.deinit();
    var tall = blockOf(100);
    tall.height = LayoutLength.fixed(2000);
    const box = try f.tree.element(3, "div", tall);
    const text = try f.tree.text(box, "one two three four");
    var scroller = blockOf(100);
    scroller.height = LayoutLength.fixed(20);
    scroller.overflow_y = .scroll;
    const inner = try f.tree.element(3, "div", scroller);
    const scrolled = try f.tree.text(inner, "one two three four");
    try f.start();
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .y = 20 }, .instant);
    try testing.expectEqual(5, (try of(&f, text, 8)).caret.y);
    try testing.expectEqual(Found{ text, 10 }, try at(&f, box, 23, 10));
    f.layout.setScrollPosition(TestTree.document, .{ .id = inner }, .{ .y = 20 }, .instant);
    const y = (try f.rect(inner)).y;
    try testing.expectEqual(y + 5, (try of(&f, scrolled, 8)).caret.y);
    try testing.expectEqual(Found{ scrolled, 10 }, try at(&f, inner, 23, y + 10));
}

test "some letters have a rectangle on each of their lines, and one place has one of no width" {
    var f = try open();
    defer f.deinit();
    var style = blockOf(100);
    style.white_space_collapse = .preserve;
    const box = try f.tree.element(3, "div", style);
    // Lines of "one two ", "three" and "" and "four".
    const text = try f.tree.text(box, "one two three\n\nfour");
    try f.start();
    const Row = struct { usize, usize, []const platform.Rect };
    for ([_]Row{
        .{ 1, 3, &.{.{ .x = 10, .y = 5, .width = 20, .height = 10 }} },
        .{ 2, 2, &.{.{ .x = 20, .y = 5, .height = 10 }} },
        .{ 4, 10, &.{ .{ .x = 40, .y = 5, .width = 40, .height = 10 }, .{ .x = 0, .y = 25, .width = 20, .height = 10 } } },
        .{ 8, 17, &.{ .{ .x = 0, .y = 25, .width = 50, .height = 10 }, .{ .x = 0, .y = 45, .height = 10 }, .{ .x = 0, .y = 65, .width = 20, .height = 10 } } },
        // A line break has the end of the line that it ends, and an empty line its start.
        .{ 13, 14, &.{.{ .x = 50, .y = 25, .height = 10 }} },
        .{ 14, 14, &.{.{ .x = 0, .y = 45, .height = 10 }} },
        .{ 99, 99, &.{.{ .x = 40, .y = 65, .height = 10 }} },
    }) |row| {
        errdefer std.debug.print("{d} to {d}\n", .{ row[0], row[1] });
        const rects = try f.layout.textRects(TestTree.document, .{ .id = text }, row[0], row[1], testing.allocator);
        defer testing.allocator.free(rects);
        try testing.expectEqualSlices(platform.Rect, row[2], rects);
    }
    // Nothing but a text has any.
    const none = try f.layout.textRects(TestTree.document, .{ .id = box }, 0, 5, testing.allocator);
    defer testing.allocator.free(none);
    try testing.expectEqual(0, none.len);
}

test "a line ends with what is in no text where it is cut off, where it is the last one that is shown, and within a word (GitHub #2370)" {
    const Box = struct { width: f64 = 50, height: ?f64 = null, padding: f64 = 0, hides: bool = true, wraps: bool = false, lines: u32 = 0, is_rtl: bool = false, vertical: bool = false };
    const In = enum { itself, a_span, a_block, itself_beside_a_block };
    const cut: platform.LineEnds, const last: platform.LineEnds, const hyphen: platform.LineEnds = .{ .{ .cut = true }, .{ .last = true }, .{ .hyphen = true } };
    // Letters of 10 by 10: eight of them, 80px long.
    for ([_]struct { []const u8, Box, In, []const u8, platform.LineEnds, platform.LineEnds }{
        .{ "a line that is too long", .{}, .itself, "abcdefgh", cut, .{} },
        .{ "one that has room", .{ .width = 80 }, .itself, "abcdefgh", .{}, .{} },
        .{ "one that has room beside a padding", .{ .width = 80, .padding = 7 }, .itself, "abcdefgh", .{}, .{} },
        .{ "one that goes over a padding", .{ .width = 75, .padding = 7 }, .itself, "abcdefgh", cut, .{} },
        .{ "a box that shows what is beside it", .{ .hides = false }, .itself, "abcdefgh", .{}, .{} },
        .{ "from right to left", .{ .is_rtl = true }, .itself, "abcdefgh", cut, .{} },
        .{ "from right to left with room", .{ .width = 90, .is_rtl = true }, .itself, "abcdefgh", .{}, .{} },
        .{ "downwards", .{ .width = 200, .height = 50, .vertical = true }, .itself, "abcdefgh", cut, .{} },
        .{ "downwards with room", .{ .width = 30, .height = 90, .vertical = true }, .itself, "abcdefgh", .{}, .{} },
        .{ "in an inline box", .{}, .a_span, "abcdefgh", cut, .{} },
        .{ "the line of a block in it", .{}, .a_block, "abcdefgh", .{}, .{} },
        .{ "its own beside a block", .{}, .itself_beside_a_block, "abcdefgh", cut, .{} },
        .{ "lines that wrap", .{ .wraps = true }, .itself, "abc def ghi", .{}, .{} },
        .{ "the last one of two", .{ .wraps = true, .lines = 2 }, .itself, "abc def ghi", last, .{} },
        .{ "the last one of three, and there are no more", .{ .wraps = true, .lines = 3 }, .itself, "abc def ghi", .{}, .{} },
        .{ "within a word", .{ .width = 60, .wraps = true }, .itself, "abcd\u{ad}efgh", .{}, hyphen },
        .{ "within no word", .{ .width = 100, .wraps = true }, .itself, "abcd\u{ad}efgh", .{}, .{} },
    }) |row| {
        const what, const box, const in, const letters, const of_box, const of_text = row;
        errdefer std.debug.print("{s}\n", .{what});
        var f = try open();
        defer f.deinit();
        var style = blockOf(box.width);
        if (box.height) |px| style.height = LayoutLength.fixed(px);
        style.padding = @splat(LayoutLength.fixed(box.padding));
        if (box.hides) style.overflow_x, style.overflow_y = .{ .hidden, .hidden };
        if (!box.wraps) style.text_wrap_mode = .nowrap;
        style.line_clamp = box.lines;
        if (box.is_rtl) style.direction = .rtl;
        if (box.vertical) style.writing_mode = .vertical_rl;
        const outer = try f.tree.element(3, "div", style);
        var inner = blockOf(null);
        inner.text_wrap_mode = style.text_wrap_mode;
        const holder = switch (in) {
            .itself, .itself_beside_a_block => outer,
            .a_span => try f.tree.element(outer, "span", spanOf(inner)),
            .a_block => try f.tree.element(outer, "div", inner),
        };
        const text = try f.tree.text(holder, letters);
        if (in == .itself_beside_a_block) _ = try f.tree.text(try f.tree.element(outer, "div", inner), "abc");
        try f.start();
        try testing.expectEqual(of_box, f.layout.lineEnds(TestTree.document, .{ .id = outer }));
        try testing.expectEqual(of_text, f.layout.lineEnds(TestTree.document, .{ .id = text }));
    }
}

/// Texts of the page that `round` makes: each of its letters is on a line, and a point at a letter's edge finds that edge.
fn round(random: std.Random) !void {
    var f = try open();
    defer f.deinit();
    var style = blockOf(@floatFromInt(40 + 10 * random.uintLessThan(u32, 20)));
    style.white_space_collapse = random.enumValue(LayoutStyle.WhiteSpaceCollapse);
    if (style.white_space_collapse == .discard) style.white_space_collapse = .collapse;
    if (random.uintLessThan(u32, 4) == 0) style.text_wrap_mode = .nowrap;
    if (random.boolean()) style.overflow_wrap = .break_word;
    if (random.uintLessThan(u32, 4) == 0) style.word_break = .break_all;
    style.text_align = random.enumValue(LayoutStyle.TextAlign);
    if (random.uintLessThan(u32, 3) == 0) style.text_align_last = random.enumValue(LayoutStyle.TextAlignLast);
    if (random.uintLessThan(u32, 3) == 0) style.text_wrap_style = random.enumValue(LayoutStyle.TextWrapStyle);
    if (random.uintLessThan(u32, 4) == 0) style.letter_spacing = 1.7;
    if (random.uintLessThan(u32, 4) == 0) style.font_size = 13.3;
    if (random.uintLessThan(u32, 4) == 0) style.text_transform = random.enumValue(LayoutStyle.TextTransform);
    if (random.uintLessThan(u32, 4) == 0) style.text_indent = LayoutLength.fixed(25);
    if (random.boolean()) style.font_family_len = 0;
    const box = try f.tree.element(3, "div", style);
    if (random.boolean()) try f.tree.setAttribute(box, "lang", "ja");
    if (random.uintLessThan(u32, 3) == 0) {
        var float = blockOf(30);
        float.height = LayoutLength.fixed(30);
        float.float = if (random.boolean()) .left else .right;
        _ = try f.tree.element(box, "div", float);
    }
    var texts: std.ArrayList(struct { id: u64, data: []const u8 }) = .empty;
    defer {
        for (texts.items) |text| testing.allocator.free(text.data);
        texts.deinit(testing.allocator);
    }
    for (0..1 + random.uintLessThan(usize, 5)) |_| {
        var parent = box;
        if (random.uintLessThan(u32, 3) == 0) {
            var span = spanOf(style);
            if (random.boolean()) span.padding = .{ .{}, LayoutLength.fixed(7), .{}, LayoutLength.fixed(3) };
            parent = try f.tree.element(box, "b", span);
        }
        switch (random.uintLessThan(u32, 8)) {
            0 => _ = try f.tree.element(parent, "br", spanOf(style)),
            1 => {
                const image = try f.tree.element(parent, "img", spanOf(style));
                f.tree.setNatural(image, .{ .has_width = true, .width = 15, .has_height = true, .height = 15 });
            },
            else => {
                var data: std.ArrayList(u8) = .empty;
                errdefer data.deinit(testing.allocator);
                for (0..1 + random.uintLessThan(usize, 30)) |_| try data.appendSlice(testing.allocator, switch (random.uintLessThan(u32, 12)) {
                    0, 1, 2 => " ",
                    3 => if (random.boolean()) "\n" else "  ",
                    // (Between two ideographs the end of a source line is none, and beside a wide mark where the language has it so.)
                    7 => if (random.uintLessThan(u32, 3) != 0) "x" else if (random.boolean()) "\u{4E00}\n" else "\u{3002}\n",
                    4 => "-",
                    5 => "\u{E9}",
                    6 => if (random.boolean()) "\u{4E00}" else "i",
                    else => "x",
                });
                const owned = try data.toOwnedSlice(testing.allocator);
                errdefer testing.allocator.free(owned);
                try texts.append(testing.allocator, .{ .id = try f.tree.text(parent, owned), .data = owned });
            },
        }
    }
    try f.start();
    errdefer {
        std.debug.print("{t} {t} {t} {t} in {d}\n", .{ style.white_space_collapse, style.text_wrap_mode, style.overflow_wrap, style.word_break, style.width.px });
        for (texts.items) |text| std.debug.print("{d}: \"{s}\"\n", .{ text.id, text.data });
        for (4..20) |id| if (f.layout.clientRects(TestTree.document, .{ .id = id }, testing.allocator)) |rects| {
            defer testing.allocator.free(rects);
            for (rects) |rect| std.debug.print("{d} is at {d}, {d}, {d} by {d}\n", .{ id, rect.x, rect.y, rect.width, rect.height });
        } else |_| {};
    }
    for (texts.items) |text| {
        // All of its letters are where the text is.
        const letters = try f.layout.textRects(TestTree.document, .{ .id = text.id }, 0, text.data.len, testing.allocator);
        defer testing.allocator.free(letters);
        const lines = try f.layout.clientRects(TestTree.document, .{ .id = text.id }, testing.allocator);
        defer testing.allocator.free(lines);
        var seen: usize = 0;
        for (letters) |rect| {
            if (rect.width == 0) continue;
            while (seen < lines.len and lines[seen].width == 0) seen += 1;
            try testing.expect(seen < lines.len);
            for ([_]f64{ rect.x, rect.y, rect.width, rect.height }, [_]f64{ lines[seen].x, lines[seen].y, lines[seen].width, lines[seen].height }) |a, b| try testing.expectApproxEqAbs(b, a, 0.02);
            seen += 1;
        }
        while (seen < lines.len) : (seen += 1) try testing.expectEqual(0, lines[seen].width);
        var offset: usize = 0;
        while (offset < text.data.len) : (offset += std.unicode.utf8ByteSequenceLength(text.data[offset]) catch 1) {
            const byte = text.data[offset];
            // (Or a letter that is not shown: test_tree.zig `shownTextOf`.)
            const is_space = byte == ' ' or byte == '\n' or byte == 0xC3 and style.text_transform == .lowercase;
            errdefer std.debug.print("at {d} of {d}\n", .{ offset, text.id });
            const place = f.layout.textPlace(TestTree.document, .{ .id = text.id }, .{ .kind = .offset, .offset = offset }) orelse {
                // Spaces alone, and letters that are not shown, which stand nowhere.
                for (text.data) |other| try testing.expect(other == ' ' or other == '\n' or style.text_transform == .lowercase and (other == 0xC3 or other == 0xA9));
                break;
            };
            // The line is full of its letters, to its right end.
            const end = f.layout.textPlace(TestTree.document, .{ .id = text.id }, .{ .kind = .offset, .offset = place.last, .upstream = true }).?;
            try testing.expectApproxEqAbs(place.line.x + place.line.width, end.caret.x, 0.02);
            if (is_space) continue;
            // A letter is on a line.
            try testing.expectEqual(offset, place.offset);
            try testing.expect(offset >= place.first and offset < place.last);
            const found = f.layout.textPlace(TestTree.document, .{ .id = box }, .{ .kind = .point, .point = .{ .x = place.caret.x + 0.5, .y = place.caret.y + 1 } }) orelse return error.NoPlace;
            try testing.expectEqual(text.id, found.node.id);
            try testing.expectEqual(offset, found.offset);
            // On the next line is what a point finds there, and from that line back what one finds here.
            const column = place.caret.x + 0.5;
            for ([_]platform.TextAt.Kind{ .below, .above }, [_]platform.TextAt.Kind{ .above, .below }) |way, back| {
                errdefer std.debug.print("{t}\n", .{way});
                const next = f.layout.textPlace(TestTree.document, .{ .id = text.id }, .{ .kind = way, .offset = offset, .point = .{ .x = column } }) orelse {
                    // There is none: what a point beyond finds is on this one.
                    const outside = try at(&f, box, column, if (way == .below) place.line.y + place.line.height + 20 else -1e6);
                    try testing.expectApproxEqAbs(place.caret.y, (try of(&f, outside[0], outside[1])).caret.y, 10);
                    continue;
                };
                try testing.expect(if (way == .below) next.caret.y > place.caret.y else next.caret.y < place.caret.y);
                try testing.expectEqual(Found{ next.node.id, next.offset }, try at(&f, box, column, next.caret.y + next.caret.height / 2));
                const again = f.layout.textPlace(TestTree.document, next.node, .{ .kind = back, .offset = next.offset, .upstream = next.upstream, .point = .{ .x = column } }).?;
                try testing.expectEqual(Found{ text.id, offset }, Found{ again.node.id, again.offset });
            }
            // Its line begins and ends on it.
            const first = f.layout.textPlace(TestTree.document, .{ .id = text.id }, .{ .kind = .line_start, .offset = offset }).?;
            const last = f.layout.textPlace(TestTree.document, .{ .id = text.id }, .{ .kind = .line_end, .offset = offset }).?;
            for ([_]platform.TextPlace{ first, last }) |edge| try testing.expectApproxEqAbs(place.caret.y, edge.caret.y, 10);
            try testing.expect(first.caret.x <= place.caret.x + 0.01 and last.caret.x >= place.caret.x);
            const far = try at(&f, box, -1e6, place.caret.y + place.caret.height / 2);
            try testing.expectEqual(Found{ first.node.id, first.offset }, far);
        }
    }
}

fn beyond(f: *Fixture, from: Found, way: platform.TextAt.Kind, x: f64, within: u64) ?Found {
    const place = f.layout.textPlace(TestTree.document, .{ .id = from[0] }, .{ .kind = way, .offset = from[1], .point = .{ .x = x }, .within = .{ .id = within } }) orelse return null;
    return .{ place.node.id, place.offset };
}

test "the next line is the one under a place, in its own column, over what is out of the flow and what shows nothing" {
    var f = try open();
    defer f.deinit();
    const outer = try f.tree.element(3, "div", blockOf(300));
    const above = try f.tree.text(try f.tree.element(outer, "p", blockOf(300)), "over both of them");
    // Two boxes beside each other, as the cells of a table and the items of a flex container are (GitHub #512):
    // the second one is moved up from under the first.
    const row = try f.tree.element(outer, "div", blockOf(300));
    const left = try f.tree.text(try f.tree.element(row, "div", blockOf(100)), "left one left two");
    var beside = blockOf(100);
    beside.position = .relative;
    beside.inset[0] = LayoutLength.fixed(-40);
    beside.inset[3] = LayoutLength.fixed(100);
    const right = try f.tree.text(try f.tree.element(row, "div", beside), "right one right two right 3");
    var float = blockOf(50);
    float.float = .right;
    _ = try f.tree.text(try f.tree.element(outer, "div", float), "fl");
    var positioned = blockOf(50);
    positioned.position = .absolute;
    const out = try f.tree.text(try f.tree.element(outer, "div", positioned), "out");
    _ = try f.tree.element(outer, "p", blockOf(300));
    var padded_style = blockOf(100);
    padded_style.padding = @splat(LayoutLength.fixed(30));
    const padded = try f.tree.element(outer, "div", padded_style);
    const inside = try f.tree.text(padded, "in a box of its");
    const last = try f.tree.element(outer, "p", blockOf(120));
    const before = try f.tree.text(last, "text ");
    const host = try f.tree.element(last, "span", spanOf(blockOf(120)));
    const held = try f.tree.text(host, "that one may edit");
    const behind = try f.tree.text(last, " and more of it");
    try f.start();
    const Row = struct { Found, f64, ?Found, ?Found };
    for ([_]Row{
        // From where, in which column, the place under it and the one over it.
        .{ .{ above, 4 }, 40, .{ left, 4 }, null },
        .{ .{ above, 14 }, 140, .{ right, 4 }, null },
        .{ .{ left, 4 }, 40, .{ left, 13 }, .{ above, 4 } },
        .{ .{ left, 13 }, 40, .{ inside, 1 }, .{ left, 4 } },
        .{ .{ right, 4 }, 140, .{ right, 14 }, .{ above, 14 } },
        .{ .{ right, 14 }, 140, .{ right, 24 }, .{ right, 4 } },
        .{ .{ right, 24 }, 140, .{ inside, 8 }, .{ right, 14 } },
        .{ .{ inside, 1 }, 40, .{ inside, 10 }, .{ left, 13 } },
        .{ .{ inside, 10 }, 40, .{ before, 4 }, .{ inside, 1 } },
        .{ .{ before, 4 }, 40, .{ held, 9 }, .{ inside, 10 } },
        .{ .{ held, 9 }, 40, .{ behind, 5 }, .{ before, 4 } },
    }) |r| {
        errdefer std.debug.print("{d} of {d}\n", .{ r[0][1], r[0][0] });
        for ([_]u64{ 0, outer }) |within| {
            try testing.expectEqual(r[2], beyond(&f, r[0], .below, r[1], within));
            try testing.expectEqual(r[3], beyond(&f, r[0], .above, r[1], within));
        }
    }
    // No farther than what is asked in, a part of the lines too.
    try testing.expectEqual(null, beyond(&f, .{ inside, 10 }, .below, 40, padded));
    try testing.expectEqual(null, beyond(&f, .{ inside, 1 }, .above, 40, padded));
    try testing.expectEqual(Found{ held, 9 }, beyond(&f, .{ held, 2 }, .below, 40, host).?);
    try testing.expectEqual(Found{ held, 0 }, beyond(&f, .{ held, 9 }, .above, 40, host).?);
    try testing.expectEqual(null, beyond(&f, .{ held, 9 }, .below, 40, host));
    try testing.expectEqual(null, beyond(&f, .{ held, 2 }, .above, 40, host));
    // The ends of a line, and of the part of one. Where it wraps the end is behind the space.
    try testing.expectEqual(Found{ before, 0 }, beyond(&f, .{ held, 2 }, .line_start, 0, outer).?);
    try testing.expectEqual(Found{ held, 0 }, beyond(&f, .{ held, 2 }, .line_start, 0, host).?);
    try testing.expectEqual(Found{ held, 5 }, beyond(&f, .{ held, 2 }, .line_end, 0, host).?);
    try testing.expectEqual(Found{ held, 5 }, beyond(&f, .{ held, 9 }, .line_start, 0, outer).?);
    try testing.expectEqual(Found{ held, 17 }, beyond(&f, .{ held, 9 }, .line_end, 0, outer).?);
    const wrapped = f.layout.textPlace(TestTree.document, .{ .id = held }, .{ .kind = .line_end, .offset = 2 }).?;
    try testing.expect(wrapped.upstream);
    // From there the line that it ends is the one that it is on.
    const under = f.layout.textPlace(TestTree.document, .{ .id = held }, .{ .kind = .below, .offset = 5, .upstream = true, .point = .{ .x = 40 } }).?;
    try testing.expectEqual(Found{ held, 9 }, Found{ under.node.id, under.offset });
    // What is out of the flow goes on to what is under it there.
    try testing.expect(beyond(&f, .{ out, 1 }, .below, 10, outer) != null or beyond(&f, .{ out, 1 }, .above, 10, outer) != null);
}

/// Two columns of 100 and 20 between them, `height` high and filled one after the other.
fn columnsOf(height: f64) LayoutStyle {
    var style = blockOf(220);
    style.column_count = 2;
    style.column_gap = LayoutLength.fixed(20);
    style.column_fill_auto = true;
    style.height = LayoutLength.fixed(height);
    style.orphans = 1;
    style.widows = 1;
    return style;
}

fn inColumns() LayoutStyle {
    var style = blockOf(null);
    style.orphans = 1;
    style.widows = 1;
    return style;
}

test "a point is in the column that it is nearest to, whatever is level with it in another one (GitHub #1372)" {
    // (Chrome 160, Firefox 162 and Safari 27.3 have the same at such points of these pages. Behind the last column Safari has the text of the first one, and beside
    // a letter with a gap behind it Firefox the end of its word.)
    {
        // The second text is in both columns: one line, and two.
        var f = try open();
        defer f.deinit();
        const box = try f.tree.element(3, "div", columnsOf(80));
        const first = try f.tree.text(try f.tree.element(box, "div", inColumns()), "aaaa bbbb cccc dddd eeee");
        const second = try f.tree.text(try f.tree.element(box, "div", inColumns()), "ffff gggg hhhh iiii jjjj");
        try f.start();
        for ([_]struct { f64, f64, Found }{
            .{ 4, 10, .{ first, 0 } },     .{ 95, 10, .{ first, 9 } },    .{ 95, 70, .{ second, 9 } },   .{ 108, 10, .{ first, 9 } },
            .{ 112, 10, .{ second, 10 } }, .{ 124, 10, .{ second, 10 } }, .{ 163, 10, .{ second, 14 } }, .{ 200, 10, .{ second, 18 } },
            .{ 124, 30, .{ second, 20 } }, .{ 165, 30, .{ second, 24 } }, .{ 124, 70, .{ second, 24 } }, .{ 215, 70, .{ second, 24 } },
            .{ 4, 70, .{ second, 0 } },    .{ 300, 10, .{ second, 19 } },
        }) |row| {
            errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
            try testing.expectEqual(row[2], try at(&f, box, row[0], row[1]));
        }
        try testing.expectEqual(platform.Rect{ .x = 130, .y = 25, .height = 10 }, (try of(&f, second, 21)).caret);
        // Its next line is in the next column.
        try testing.expectEqual(Found{ second, 10 }, beyond(&f, .{ second, 2 }, .below, 20, box).?);
        try testing.expectEqual(Found{ first, 22 }, beyond(&f, .{ second, 2 }, .above, 20, box).?);
        try testing.expectEqual(Found{ second, 9 }, beyond(&f, .{ second, 12 }, .above, 140, box).?);
    }
    {
        // Blocks, which are in one of them each.
        var f = try open();
        defer f.deinit();
        const box = try f.tree.element(3, "div", columnsOf(60));
        var texts: [5]u64 = undefined;
        for (&texts, [_][]const u8{ "aaaa bbbb", "cc", "dd", "ee", "ff" }) |*text, letters| text.* = try f.tree.text(try f.tree.element(box, "div", inColumns()), letters);
        try f.start();
        for ([_]struct { f64, f64, usize, usize }{
            .{ 4, 30, 1, 0 },   .{ 4, 50, 2, 0 },   .{ 124, 10, 3, 0 }, .{ 124, 30, 4, 0 },
            .{ 124, 50, 4, 2 }, .{ 200, 50, 4, 2 }, .{ 108, 30, 1, 2 }, .{ 112, 30, 4, 0 },
        }) |row| {
            errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
            try testing.expectEqual(Found{ texts[row[2]], row[3] }, try at(&f, box, row[0], row[1]));
        }
        // From the end of one column to the start of the next, and back.
        try testing.expectEqual(Found{ texts[3], 0 }, beyond(&f, .{ texts[2], 1 }, .below, 10, box).?);
        try testing.expectEqual(Found{ texts[2], 2 }, beyond(&f, .{ texts[3], 1 }, .above, 130, box).?);
        try testing.expectEqual(null, beyond(&f, .{ texts[4], 1 }, .below, 130, box));
    }
    {
        // Three texts on three lines.
        var f = try open();
        defer f.deinit();
        const style = columnsOf(40);
        const box = try f.tree.element(3, "div", style);
        const before = try f.tree.text(box, "aaaa ");
        const bold = try f.tree.text(try f.tree.element(box, "b", spanOf(inColumns())), "bbbb cccc dddd");
        const behind = try f.tree.text(box, " eeee ffff");
        try f.start();
        for ([_]struct { f64, f64, Found }{
            .{ 4, 10, .{ before, 0 } },   .{ 54, 10, .{ bold, 0 } },    .{ 95, 10, .{ bold, 4 } },     .{ 4, 30, .{ bold, 5 } },      .{ 95, 30, .{ bold, 14 } },
            .{ 124, 10, .{ behind, 1 } }, .{ 164, 10, .{ behind, 5 } }, .{ 124, 30, .{ behind, 10 } }, .{ 175, 30, .{ behind, 10 } },
        }) |row| {
            errdefer std.debug.print("{d}, {d}\n", .{ row[0], row[1] });
            try testing.expectEqual(row[2], try at(&f, box, row[0], row[1]));
        }
        try testing.expectEqual(Found{ behind, 10 }, beyond(&f, .{ behind, 2 }, .line_end, 0, box).?);
        try testing.expectEqual(Found{ bold, 5 }, beyond(&f, .{ behind, 2 }, .above, 0, box).?);
    }
}

test "fuzz: each letter of a text is on one of its lines, whose width its letters make up, a point at a letter finds it, and so do the lines beside its own" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    for (0..300) |i| {
        errdefer std.debug.print("round {d}\n", .{i});
        try round(prng.random());
    }
}

test "a text on one line of its own: what says which way it goes is no part of the letter before it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const style: LayoutStyle = .{};
    // Overridden digits stand from right to left (UAX #9, RLO and PDF), Hebrew letters too, and a mark on a letter goes with it.
    const cases = [_]struct { []const u8, []const []const u8 }{
        .{ "abc \u{202E}123\u{202C} def", &.{ "abc \u{202E}", "123\u{202C}", " def" } },
        .{ "abc \u{5D0}\u{5D1}\u{5D2} def", &.{ "abc ", "\u{5D0}\u{5D1}\u{5D2}", " def" } },
        .{ "\u{5D0}\u{5B0}\u{5D1} a", &.{ "\u{5D0}\u{5B0}\u{5D1}", " a" } },
    };
    for (cases) |case| {
        const line: page_text.Drawn = try .writtenBothWays(case[0], &style, 0, 0, false, arena.allocator());
        try testing.expectEqual(case[1].len, line.lines.len);
        for (case[1], line.lines) |expected, part| try testing.expectEqualStrings(expected, case[0][part.first..part.last]);
    }
}

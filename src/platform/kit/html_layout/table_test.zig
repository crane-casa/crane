//! What a layout after a change does with tables (GitHub #512): each is laid out as the
//! whole layout has it, and no more of it than hears of the change. (Where a table's
//! parts are is a page's to say: tests/html/sel667_tables_test.zig.)

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const table_columns = @import("table_columns.zig");
const test_grid = @import("test_grid.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;

fn table() LayoutStyle {
    var style = test_tree.block();
    style.display = .{ .outer = .block, .inner = .table };
    return style;
}

fn part(internal: platform.LayoutDisplay.Internal) LayoutStyle {
    var style = test_tree.block();
    style.display = .{ .box = .internal, .internal = internal };
    return style;
}

fn high(style: LayoutStyle, height: f64) LayoutStyle {
    var out = style;
    out.height = LayoutLength.fixed(height);
    return out;
}

/// Tells of `node`, reads the layout, and has it be the whole one's: how many boxes that laid out.
fn laidOutBy(f: *Fixture, node: u64, reason: platform.InvalidationReason) !u64 {
    const before = f.doc().tree.layouts;
    if (reason == .style) f.restyled(node) else f.mutated(node, reason);
    try f.expectWhole();
    return f.doc().tree.layouts - before;
}

test "the columns of a table in fixed mode that say that they have no width share all of it where there is no other, and have none beside one that says nothing (CSS 2 17.5.2.1)" {
    const none: table_columns.Column = .of(null, 0, null, false, true);
    const automatic: table_columns.Column = .of(null, null, null, false, true);
    for ([_][2]table_columns.Column{ .{ none, none }, .{ none, automatic } }, [_][2]f64{ .{ 69, 69 }, .{ 0, 138 } }) |asked, wanted| {
        var list = asked;
        const columns: table_columns.Columns = .{ .list = &list, .fixed = true, .spacing = 0 };
        var scratch: std.heap.ArenaAllocator = .init(testing.allocator);
        defer scratch.deinit();
        try columns.hear(&.{}, scratch.allocator());
        var sizes: [2]f64 = undefined;
        columns.divide(138, &sizes);
        try testing.expectEqual(wanted, sizes);
    }
}

test "a cell that comes to be in a table whose borders do not collapse has its own borders again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var collapsing = table();
    collapsing.border_collapse = true;
    const outer = try f.tree.element(body, "div", collapsing);
    const between = try f.tree.element(outer, "div", test_tree.contents());
    var bordered = part(.table_cell);
    bordered.border = @splat(4);
    const cell = try f.tree.element(between, "div", bordered);
    _ = try f.tree.text(cell, "XX");
    try f.start();
    // Half of each border is the cell's.
    try testing.expectEqual(@as(f64, 24), (try f.rect(cell)).width);
    f.tree.at(between).style = test_tree.block();
    _ = try laidOutBy(&f, between, .style);
    try testing.expectEqual(@as(f64, 28), (try f.rect(cell)).width);
    // And in one whose borders do.
    f.tree.at(between).style = test_tree.contents();
    _ = try laidOutBy(&f, between, .style);
    try testing.expectEqual(@as(f64, 24), (try f.rect(cell)).width);
    f.tree.at(outer).style = table();
    _ = try laidOutBy(&f, outer, .style);
    try testing.expectEqual(@as(f64, 28), (try f.rect(cell)).width);
}

test "where the baseline of a row is another one, what is positioned in a cell that is laid out no more stays where its insets have it" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", table());
    const row = try f.tree.element(outer, "div", part(.table_row));
    const first = try f.tree.element(row, "div", part(.table_cell));
    const above = try f.tree.element(first, "p", high(test_tree.block(), 20));
    _ = try f.tree.text(first, "XX");
    var held = high(part(.table_cell), 60);
    held.position = .relative;
    const second = try f.tree.element(row, "div", held);
    const beside = try f.tree.text(second, "XX");
    var pinned = high(test_tree.block(), 5);
    pinned.position = .absolute;
    pinned.inset = .{ LayoutLength.fixed(3), .{}, .{}, LayoutLength.fixed(0) };
    pinned.width = LayoutLength.fixed(7);
    const box = try f.tree.element(second, "i", pinned);
    try f.start();
    try testing.expectEqual(@as(f64, 20), (try f.rect(beside)).y);
    try testing.expectEqual(@as(f64, 3), (try f.rect(box)).y);
    f.tree.at(above).style = high(test_tree.block(), 35);
    _ = try laidOutBy(&f, above, .style);
    try testing.expectEqual(@as(f64, 35), (try f.rect(beside)).y);
    try testing.expectEqual(@as(f64, 3), (try f.rect(box)).y);
}

test "a table that its container measured at another width than it has is asked again where a cell is higher at that width alone" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    // It is measured as wide as its contents, which is nothing, and then stretched.
    var column = high(test_tree.block(), 400);
    column.display.inner = .flex;
    column.flex_direction = .column;
    column.flex_wrap = .wrap;
    column.align_items = .{ .position = .stretch };
    const around = try f.tree.element(body, "div", column);
    var item = table();
    item.min_width = .{};
    item.min_height = .{};
    const outer = try f.tree.element(around, "div", item);
    const cell = try f.tree.element(outer, "div", part(.table_cell));
    var held = test_tree.block();
    held.size_containment = .inline_size;
    held.contained = true;
    const text = try f.tree.text(try f.tree.element(cell, "p", held), "XX XX XX");
    try f.start();
    try testing.expectEqual(@as(f64, 30), (try f.rect(outer)).height);
    f.tree.at(text).text = "XX XX XX XX";
    _ = try laidOutBy(&f, text, .text);
    try testing.expectEqual(@as(f64, 40), (try f.rect(outer)).height);
}

test "a table's columns are shared out again where something around it has asked how wide its contents are, before it hears of a cell that is wider" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var fitted = test_tree.block();
    fitted.width.kind = .fit_content;
    const around = try f.tree.element(body, "div", fitted);
    var fixed = table();
    fixed.width = LayoutLength.fixed(300);
    const row = try f.tree.element(try f.tree.element(around, "div", fixed), "div", part(.table_row));
    const cell = try f.tree.element(row, "div", part(.table_cell));
    const text = try f.tree.text(cell, "X");
    _ = try f.tree.text(try f.tree.element(row, "div", part(.table_cell)), "X");
    // Deeper than the cell: this one is laid out first, and the box around both after it.
    var deep = around;
    for (0..6) |_| deep = try f.tree.element(deep, "p", test_tree.block());
    const other = try f.tree.text(deep, "X");
    try f.start();
    try testing.expectEqual(@as(f64, 150), (try f.rect(cell)).width);
    f.tree.at(text).text = "XXX";
    // On two lines where it was: the box around both is laid out for that, and is wider.
    f.tree.at(other).text = "XXXXXXXXXXXXXXXXXXXX XXXXXXXXXXXXXXXXXXXX";
    f.mutated(text, .text);
    _ = try laidOutBy(&f, other, .text);
    try testing.expectEqual(@as(f64, 225), (try f.rect(cell)).width);
}

test "a cell that the page puts in no table is as high as what is in it, where that has one more child, the table made for it is another one, and something deeper changed too" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var wide = part(.table_cell);
    wide.width = LayoutLength.fixed(100);
    // Lower than what is in it, and still a height that a percentage may be of.
    wide.height = LayoutLength.fixed(5);
    const cell = try f.tree.element(body, "div", wide);
    const inner = try f.tree.element(try f.tree.element(cell, "div", table()), "div", part(.table_cell));
    _ = try f.tree.element(inner, "p", high(test_tree.block(), 10));
    // This one is laid out first, and the page after it.
    var deep = body;
    for (0..12) |_| deep = try f.tree.element(deep, "p", test_tree.block());
    try f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(cell)).height);
    f.tree.at(deep).style = high(test_tree.block(), 20);
    f.restyled(deep);
    // The text wants a box around it, so that the boxes in the page are made again, and the one around
    // the cell with them. (Nobody knows then whether what is in the cell goes by its height: it is
    // asked a second time, with the height that it said.)
    f.inserted(body, try f.tree.text(body, "X"));
    f.inserted(inner, try f.tree.element(inner, "p", high(test_tree.block(), 20)));
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(inner)).height);
    try testing.expectEqual(@as(f64, 30), (try f.rect(cell)).height);
}

test "a change in a cell that answers as before lays out that cell alone; a longer word, its table, and no other cell (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", table());
    var texts: [40]u64 = undefined;
    for (0..20) |r| {
        const row = try f.tree.element(outer, "div", part(.table_row));
        for (0..2) |c| texts[2 * r + c] = try f.tree.text(try f.tree.element(row, "div", part(.table_cell)), "XXXX");
    }
    try f.start();
    f.tree.at(texts[7]).text = "ABCD";
    try testing.expect(try laidOutBy(&f, texts[7], .text) <= 3);
    // It says that it is less wide than the others: the columns are as they were.
    f.tree.at(texts[7]).text = "AB";
    try testing.expect(try laidOutBy(&f, texts[7], .text) <= 8);
    // Two lines: the rows below go down, and none of their cells is laid out.
    f.tree.at(texts[7]).text = "ABCD EFG";
    f.tree.at(outer).style.width = LayoutLength.fixed(80);
    f.restyled(outer);
    try testing.expect(try laidOutBy(&f, texts[7], .text) <= 12);
    try testing.expectEqual(@as(f64, 20), (try f.rect(texts[7])).height);
    try testing.expectEqual(@as(f64, 50), (try f.rect(texts[8])).y);
}

test "cells over a thousand columns each stand beside one another, with one border between two" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var collapsing = table();
    collapsing.border_collapse = true;
    const outer = try f.tree.element(body, "table", collapsing);
    var bordered = part(.table_cell);
    bordered.border = @splat(2);
    const row = try f.tree.element(outer, "tr", part(.table_row));
    var cells: [80]u64 = undefined;
    for (&cells) |*cell| {
        cell.* = try f.tree.element(row, "td", bordered);
        try f.tree.setAttribute(cell.*, "colspan", "1000");
        _ = try f.tree.text(cell.*, "X");
    }
    const below = try f.tree.element(try f.tree.element(outer, "tr", part(.table_row)), "td", bordered);
    _ = try f.tree.text(below, "X");
    try f.start();
    // (A table has 65,536 columns at the most: those after them are in the last one.)
    for (cells[0..65], 0..) |cell, i| try testing.expectEqual(1 + 12 * @as(f64, @floatFromInt(i)), (try f.rect(cell)).x);
    try testing.expectEqual(@as(f64, 12), (try f.rect(cells[3])).width);
    try testing.expectEqual(@as(f64, 12), (try f.rect(below)).width);
}

test "what scrolls in a cell and is as high as a part of it takes no room when the cell is measured again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", high(table(), 10));
    const cell = try f.tree.element(outer, "div", part(.table_cell));
    const text = try f.tree.text(try f.tree.element(cell, "p", test_tree.block()), "XX");
    var scroller = test_tree.block();
    scroller.overflow_y = .auto;
    scroller.overflow_x = .auto;
    scroller.height = .{ .kind = .length, .percent = 100, .has_percent = true };
    _ = try f.tree.text(try f.tree.element(cell, "div", scroller), "XX XX");
    try f.start();
    const before = (try f.rect(cell)).height;
    try testing.expectEqual(@as(f64, 10), before);
    f.tree.at(text).text = "AB";
    _ = try laidOutBy(&f, text, .text);
    try testing.expectEqual(before, (try f.rect(cell)).height);
}

test "a caption in a table of nobody's stands where the inline box around them has it begin, when that is another side" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "span", test_tree.inlineBox());
    var style = high(part(.table_caption), 10);
    style.width = LayoutLength.fixed(20);
    const narrow = try f.tree.element(around, "div", style);
    style.width = LayoutLength.fixed(100);
    _ = try f.tree.element(around, "div", style);
    try f.start();
    try testing.expectEqual(@as(f64, 0), (try f.rect(narrow)).x);
    // Its own style and the room it is offered are as they were.
    f.tree.at(around).style.direction = .rtl;
    _ = try laidOutBy(&f, around, .style);
    try testing.expectEqual(@as(f64, 80), (try f.rect(narrow)).x);
    f.tree.at(around).style.direction = .ltr;
    _ = try laidOutBy(&f, around, .style);
    try testing.expectEqual(@as(f64, 0), (try f.rect(narrow)).x);
}

test "a block in a cell of nobody's stands where the row around it has it begin, when that is another side" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var wide = table();
    wide.width = LayoutLength.fixed(100);
    const outer = try f.tree.element(body, "div", wide);
    const row = try f.tree.element(outer, "div", part(.table_row));
    var narrow = high(test_tree.block(), 10);
    narrow.width = LayoutLength.fixed(20);
    const box = try f.tree.element(row, "div", narrow);
    try f.start();
    try testing.expectEqual(@as(f64, 0), (try f.rect(box)).x);
    f.tree.at(row).style.direction = .rtl;
    _ = try laidOutBy(&f, row, .style);
    try testing.expectEqual(@as(f64, 80), (try f.rect(box)).x);
    f.tree.at(row).style.direction = .ltr;
    f.tree.at(row).style.text_align = .center;
    f.tree.at(row).style.aligns_blocks = true;
    _ = try laidOutBy(&f, row, .style);
    try testing.expectEqual(@as(f64, 40), (try f.rect(box)).x);
}

test "white space that comes beside a text in a group of rows has its place there when the group was moved into a new element with its box" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const holder = try f.tree.element(body, "div", test_tree.block());
    const group = try f.tree.element(holder, "div", part(.table_row_group));
    const word = try f.tree.text(group, "XX");
    try f.start();
    const around = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
    f.tree.remove(group);
    try f.tree.insertBefore(holder, around, 0);
    try f.tree.insertBefore(around, group, 0);
    f.mutated(holder, .tree);
    try f.expectWhole();
    const space = try f.tree.create(.{ .kind = .text, .text = " " });
    try f.tree.insertBefore(group, space, word);
    f.inserted(group, space);
    try f.expectWhole();
}

test "what a details element with `display: contents` holds is in a group of columns as if it had `display: none` (CSS Tables 3 2.2.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const columns = try f.tree.element(try f.tree.element(body, "div", table()), "div", part(.table_column_group));
    var open = test_tree.contents();
    open.details = true;
    open.details_open = true;
    const details = try f.tree.element(columns, "details", open);
    var container = high(test_tree.block(), 10);
    container.size_container = true;
    container.size_containment = .size;
    const box = try f.tree.element(details, "div", container);
    const word = try f.tree.text(box, "XX");
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(?u32, null), f.doc().tree.of(.{ .id = box }));
    f.tree.at(box).style.height = LayoutLength.fixed(20);
    f.restyled(box);
    f.mutated(word, .text);
    try f.expectWhole();
    // And a column in it is none of the group's.
    f.inserted(details, try f.tree.element(details, "div", part(.table_column)));
    try f.expectWhole();
}

test "in quirks mode the pictures of a cell stay on one line, but where the cell has a width (Quirks Mode 3.8)" {
    for ([_]?f64{ null, 50 }, [_]f64{ 150, 50 }) |width, expected| for ([_]platform.QuirksMode{ .quirks, .no_quirks }) |mode| {
        var f = try Fixture.init();
        defer f.deinit();
        f.tree.quirks = mode;
        _, const body = try test_tree.page(&f.tree);
        var narrow = table();
        narrow.width = LayoutLength.fixed(20);
        var style = part(.table_cell);
        if (width) |own| style.width = LayoutLength.fixed(own);
        const cell = try f.tree.element(try f.tree.element(body, "table", narrow), "td", style);
        for (0..3) |_| f.tree.setNatural(try f.tree.element(cell, "img", test_tree.inlineBox()), .{ .has_width = true, .has_height = true, .width = 50, .height = 20 });
        try f.start();
        try testing.expectEqual(if (mode == .quirks) expected else 50, (try f.rect(cell)).width);
    };
}

test "a table in a grid is as wide as it was when something beside it is laid out again, where its caption is as wide as a part of its height makes it (GitHub #512)" {
    // The grid asks the table how wide it is, and then how high. Where that is not known from before, the table is laid out for it, and says of itself how wide it
    // is with no height.
    var f = try Fixture.init();
    defer f.deinit();
    var grids: std.heap.ArenaAllocator = .init(testing.allocator);
    defer grids.deinit();
    _, const body = try test_tree.page(&f.tree);
    var grid = test_tree.block();
    grid.display.inner = .grid;
    try testing.expect(try test_grid.declare(grids.allocator(), &grid, "grid-template-columns", "20px"));
    const around = try f.tree.element(body, "div", grid);
    const outer = try f.tree.element(around, "div", table());
    var caption = part(.table_caption);
    caption.height = LayoutLength.percentage(10);
    caption.aspect_ratio = 10;
    _ = try f.tree.element(outer, "div", caption);
    _ = try f.tree.text(try f.tree.element(outer, "div", part(.table_cell)), "XX XX XX XX XX XX XX");
    const text = try f.tree.text(try f.tree.element(around, "div", test_tree.block()), "X");
    try f.start();
    const before = try f.rect(outer);
    // Wider than its column, and no wider than its last height makes it.
    try testing.expect(before.width > 20 and before.width < before.height + 1);
    // (With more lines, so that the grid hears of it.)
    f.tree.at(text).text = "XX XX XX";
    _ = try laidOutBy(&f, text, .text);
    try testing.expectEqual(before, try f.rect(outer));
}

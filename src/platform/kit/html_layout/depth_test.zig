//! A box is in at most `box_tree.max_depth` - 1 others (GitHub #830): a node deeper than that has none, nor has anything under
//! it, whatever kind of boxes are in one another, however the page came to be so deep, and whether it was laid out whole or
//! from the reports of what changed. A page of any depth ended the process here: a box's functions call themselves for its
//! children.

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;

const max_depth: usize = if (@hasDecl(root.box_tree, "max_depth")) root.box_tree.max_depth else 1024;
/// How many boxes the body's child is in: the root element's and the body's.
const above = 2;

/// `count` elements under `parent`, each the only child of the one before. Their ids follow one another: the first one's.
fn chain(f: *Fixture, parent: u64, count: usize, style: LayoutStyle) !u64 {
    var at = parent;
    var first: u64 = 0;
    for (0..count) |i| {
        at = try f.tree.element(at, "div", style);
        if (i == 0) first = at;
    }
    return first;
}

fn expectNoBox(f: *Fixture, node: u64) !void {
    try testing.expectError(error.NoBox, f.rect(node));
    try testing.expectEqual(@as(?platform.BoxMetrics, null), f.layout.layoutBox(test_tree.TestTree.document, .{ .id = node }));
}

fn flex() LayoutStyle {
    var style = test_tree.block();
    style.display = .{ .outer = .block, .inner = .flex };
    return style;
}

fn flexed(direction: LayoutStyle.FlexDirection, wrap: LayoutStyle.FlexWrap) LayoutStyle {
    var style = flex();
    style.flex_direction = direction;
    style.flex_wrap = wrap;
    if (wrap != .nowrap) style.height = LayoutLength.fixed(5000);
    return style;
}

fn grid(outer: platform.LayoutDisplay.Outer) LayoutStyle {
    var style = test_tree.block();
    style.display = .{ .outer = outer, .inner = .grid };
    return style;
}

fn floated() LayoutStyle {
    var style = test_tree.block();
    style.float = .left;
    return style;
}

fn absolute() LayoutStyle {
    var style = test_tree.block();
    style.position = .absolute;
    return style;
}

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

fn fitted() LayoutStyle {
    var style = test_tree.block();
    style.width.kind = .fit_content;
    return style;
}

test "an element in more boxes than a box can be in has none, nor has anything under it, whatever kind they are" {
    const kinds = [_]LayoutStyle{ test_tree.block(), test_tree.inlineBox(), test_tree.inlineBlock(), flex(), flexed(.column, .nowrap), flexed(.column, .wrap), grid(.block), floated(), absolute(), fitted() };
    for (kinds, 0..) |style, kind| {
        errdefer std.debug.print("kind {d}\n", .{kind});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const first = try chain(&f, body, max_depth + 60, style);
        const last_box = first + max_depth - 1 - above;
        // A text in the last box there is, and one in the first there is not.
        const seen = try f.tree.text(last_box, "XX");
        const unseen = try f.tree.text(last_box + 1, "XX");
        try f.start();
        try testing.expectEqual(@as(f64, 20), (try f.rect(seen)).width);
        try testing.expectEqual(@as(f64, 10), (try f.rect(seen)).height);
        _ = try f.rect(last_box);
        try expectNoBox(&f, last_box + 1);
        try expectNoBox(&f, unseen);
        try expectNoBox(&f, first + max_depth + 59);
    }
}

test "a details element's contents are in a box that counts too, and so is a cell that is in no table: a chain of them is as many boxes deep as any other" {
    var details = test_tree.block();
    details.details = true;
    details.details_open = true;
    for ([_]LayoutStyle{ details, part(.table_cell) }) |style| try expectTwiceAsDeep(style);
}

fn expectTwiceAsDeep(style: LayoutStyle) !void {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const first = try chain(&f, body, max_depth, style);
    // Each is in two boxes for each one above it.
    const last_box = first + (max_depth - 1 - above) / 2;
    try f.start();
    _ = try f.rect(last_box);
    try expectNoBox(&f, last_box + 1);
    try expectNoBox(&f, first + max_depth - 1);
    // The same from a report: one more in the middle, and none.
    const full = f.layout.full_passes;
    const more = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
    const middle = first + 100;
    f.tree.remove(middle);
    f.removed(middle - 1, middle);
    try f.tree.insertBefore(more, middle, 0);
    try f.tree.insertBefore(middle - 1, more, 0);
    f.inserted(middle - 1, more);
    try f.expectWhole();
    try expectNoBox(&f, last_box + 1);
    f.tree.remove(more);
    f.removed(middle - 1, more);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "details elements with display: contents in one another are a list, and their contents' boxes a chain with an end" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = test_tree.contents();
    style.details = true;
    style.details_open = true;
    const first = try chain(&f, body, 50_000, style);
    const near = try f.tree.element(first + 4, "p", test_tree.block());
    const far = try f.tree.element(first + 49_999, "p", test_tree.block());
    try f.start();
    _ = try f.rect(near);
    try expectNoBox(&f, far);
}

test "a page that grows past the bound loses its deepest boxes, and has them again when it shrinks" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const first = try chain(&f, body, max_depth - 10, test_tree.block());
    const last = first + max_depth - 11;
    const text = try f.tree.text(last, "XX");
    const beside = try f.tree.element(body, "div", test_tree.block());
    try f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(beside)).y);
    const full = f.layout.full_passes;
    // Thirty more elements in the middle, one insertion: what was in the deepest twenty has no box.
    const middle = first + 100;
    f.tree.remove(middle + 1);
    f.removed(middle, middle + 1);
    const wrapper = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
    const inner = (try chain(&f, wrapper, 29, test_tree.block())) + 28;
    try f.tree.insertBefore(inner, middle + 1, 0);
    try f.tree.insertBefore(middle, wrapper, 0);
    f.inserted(middle, wrapper);
    try f.expectWhole();
    try expectNoBox(&f, last);
    try expectNoBox(&f, text);
    try testing.expectEqual(@as(f64, 0), (try f.rect(beside)).y);
    // A change under what has no box says nothing.
    f.tree.at(text).text = "XXXX";
    f.mutated(text, .text);
    f.restyled(last);
    try f.expectWhole();
    try expectNoBox(&f, text);
    // And out again.
    f.tree.remove(wrapper);
    f.removed(middle, wrapper);
    f.tree.remove(middle + 1);
    try f.tree.insertBefore(middle, middle + 1, 0);
    f.inserted(middle, middle + 1);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(text)).width);
    try testing.expectEqual(@as(f64, 10), (try f.rect(beside)).y);
    // One child more in the last box there is, and one in it, reported one by one.
    var at = last;
    for (0..12) |_| {
        const child = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
        try f.tree.insertBefore(at, child, 0);
        f.inserted(at, child);
        try f.expectWhole();
        at = child;
    }
    try expectNoBox(&f, at);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "an element whose display is contents counts for no box: made a box, what it holds is one deeper" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", test_tree.contents());
    // The last element is in as many boxes as a box can be in, and one more would be too many.
    const first = try chain(&f, around, max_depth - above, test_tree.block());
    const last = first + max_depth - above - 1;
    const text = try f.tree.text(last, "XX");
    try f.start();
    try testing.expectEqual(@as(f64, 20), (try f.rect(text)).width);
    const full = f.layout.full_passes;
    for (0..2) |_| {
        f.tree.at(around).style = test_tree.block();
        f.restyled(around);
        try f.expectWhole();
        try expectNoBox(&f, last);
        _ = try f.rect(last - 1);
        f.tree.at(around).style = test_tree.contents();
        f.restyled(around);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 20), (try f.rect(text)).width);
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

test "what an element held keeps its boxes when the element gets one of its own, far from the bound" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", test_tree.contents());
    const first = try chain(&f, around, 40, test_tree.block());
    // More boxes than a box can be in: their number alone does not say how deep any of them is.
    const list = try f.tree.element(body, "div", test_tree.block());
    for (0..max_depth + 100) |_| _ = try f.tree.element(list, "div", test_tree.block());
    try f.start();
    const kept = f.doc().tree.of(.{ .id = first + 39 }).?;
    const visits = f.visits();
    f.tree.at(around).style = test_tree.block();
    f.restyled(around);
    // The element, its child and the list: not the forty under the child, nor the list's rows.
    _ = f.layout.ensure(test_tree.TestTree.document) orelse return error.NoLayout;
    try testing.expect(f.visits() - visits <= 6);
    try testing.expectEqual(kept, f.doc().tree.of(.{ .id = first + 39 }).?);
    try f.expectWhole();
}

test "elements with display: contents in one another make no box and take no stack, however many" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const count = 30_000;
    const first = try chain(&f, body, count, test_tree.contents());
    // Text before, in and after the innermost takes each one's own place in the body's level.
    const after = try f.tree.text(first, "XX");
    const inside = try f.tree.text(first + count - 1, "XXXX");
    try f.start();
    try expectNoBox(&f, first + count / 2);
    try testing.expectEqual(@as(f64, 0), (try f.rect(inside)).x);
    try testing.expectEqual(@as(f64, 40), (try f.rect(after)).x);
}

/// How much of the stack a layout takes for each of the elements of `styles` in one
/// another, over and over, each after a text if `beside`: the difference between two
/// depths, where it reads the text in the last one.
fn stackOfALevel(styles: []const LayoutStyle, beside: bool) !usize {
    var lowest: [2]usize = undefined;
    const depths = [_]usize{ 60, 180 };
    for (depths, &lowest) |depth, *at| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var inside = body;
        for (0..depth) |i| {
            if (beside) _ = try f.tree.text(inside, "X");
            inside = try f.tree.element(inside, "div", styles[i % styles.len]);
        }
        const text = try f.tree.text(inside, "XX");
        try f.start();
        _ = try f.rect(text);
        at.* = f.tree.lowest_frame;
    }
    return (lowest[0] - lowest[1]) / (depths[1] - depths[0]);
}

/// What a box around another may take of the stack. Debug information costs 48 to 96 bytes
/// of each: Zig's own code generator then keeps what a debugger may ask for (GitHub #1963).
const most_bytes: usize = if (builtin.mode != .debug) 2048 else if (builtin.strip_debug_info) 3072 else 3200;

test "a page as deep as a box can be takes 3 MB of the stack at the most, and 2 MB in an optimized build" {
    // For each box around, that is; a main thread has 8 MB. The frames are the same
    // whatever the page is, so a function that takes more for each is seen here, and
    // not by the page that ends there (GitHub #830; block.Midway). In December 2026
    // the most were 2,800 bytes in a Debug build and 1,728 in an optimized one, of
    // the floats and the inline-blocks; the blocks took 2,656 and 1,472.
    const most = most_bytes;
    // How many boxes each of the elements of `styles` is for, too: a cell that is in no table is in one of nobody.
    const Kind = struct { what: []const u8, styles: []const LayoutStyle, beside: bool = false, boxes: usize = 1 };
    const kinds = [_]Kind{
        .{ .what = "blocks", .styles = &.{test_tree.block()} },
        .{ .what = "blocks after a text", .styles = &.{test_tree.block()}, .beside = true },
        .{ .what = "inline boxes", .styles = &.{test_tree.inlineBox()} },
        .{ .what = "inline-blocks", .styles = &.{test_tree.inlineBlock()} },
        .{ .what = "blocks in inline boxes", .styles = &.{ test_tree.inlineBox(), test_tree.block() } },
        .{ .what = "blocks in inline boxes, each after a text", .styles = &.{ test_tree.inlineBox(), test_tree.block() }, .beside = true },
        .{ .what = "flex containers", .styles = &.{flex()} },
        .{ .what = "flex columns", .styles = &.{flexed(.column, .nowrap)} },
        .{ .what = "flex columns that wrap", .styles = &.{flexed(.column, .wrap)} },
        .{ .what = "flex rows and columns", .styles = &.{ flex(), flexed(.column, .nowrap) } },
        .{ .what = "flex containers after a text", .styles = &.{flex()}, .beside = true },
        .{ .what = "blocks in flex containers", .styles = &.{ flex(), test_tree.block() } },
        .{ .what = "flex columns that wrap, each in a float", .styles = &.{ floated(), flexed(.column, .wrap) } },
        .{ .what = "grid containers", .styles = &.{grid(.block)} },
        .{ .what = "inline grid containers", .styles = &.{ grid(.inline_), test_tree.block() } },
        .{ .what = "grid containers after a text", .styles = &.{grid(.block)}, .beside = true },
        .{ .what = "blocks in grid containers", .styles = &.{ grid(.block), test_tree.block() } },
        .{ .what = "grid and flex containers", .styles = &.{ grid(.block), flex() } },
        .{ .what = "flex columns that wrap, each in a grid container", .styles = &.{ grid(.block), flexed(.column, .wrap) } },
        .{ .what = "floats", .styles = &.{floated()} },
        .{ .what = "floats after a text", .styles = &.{floated()}, .beside = true },
        .{ .what = "floats and blocks", .styles = &.{ floated(), test_tree.block() } },
        .{ .what = "absolutely positioned boxes", .styles = &.{absolute()} },
        .{ .what = "tables", .styles = &.{ table(), part(.table_row), part(.table_cell) } },
        .{ .what = "tables of one row and nothing else", .styles = &.{ table(), part(.table_cell) } },
        .{ .what = "cells without a table", .styles = &.{part(.table_cell)}, .boxes = 2 },
        .{ .what = "captions", .styles = &.{ table(), part(.table_caption) } },
        .{ .what = "widths by content", .styles = &.{fitted()} },
        .{ .what = "widths by content, each after a text", .styles = &.{fitted()}, .beside = true },
    };
    var over: usize = 0;
    for (kinds) |kind| {
        const bytes = try stackOfALevel(kind.styles, kind.beside) / kind.boxes;
        if (bytes <= most) continue;
        over += 1;
        std.debug.print("{s} in one another take {d} bytes of the stack each, and {d} are for them\n", .{ kind.what, bytes, most });
    }
    try testing.expectEqual(@as(usize, 0), over);
}

/// How far down the stack a call goes: what is below the frame is written over before it, and
/// looked at after it.
const Painted = struct {
    /// (A test's thread has 8 MB of it.)
    const size = 6 << 20;
    /// What the functions here take themselves.
    const own = 4096;
    const paint = 0xa5;

    from: usize,

    noinline fn begin() Painted {
        const out: Painted = .{ .from = @frameAddress() - own };
        var at = out.from - size;
        while (at < out.from) : (at += 1) @as(*volatile u8, @ptrFromInt(at)).* = paint;
        return out;
    }

    noinline fn used(self: Painted) usize {
        var at = self.from - size;
        while (at < self.from and @as(*volatile u8, @ptrFromInt(at)).* == paint) at += 1;
        return self.from - at;
    }
};

/// `stackOfALevel`, of all that a layout does, with the elements in a container of columns that
/// are as high as all of them: for each of them in one another.
fn stackInColumns(styles: []const LayoutStyle, beside: bool) !usize {
    var most: [2]usize = undefined;
    const depths = [_]usize{ 60, 180 };
    for (depths, &most) |depth, *out| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var container = test_tree.block();
        container.column_count = 2;
        container.column_fill_auto = true;
        container.height = LayoutLength.fixed(30);
        var inside = try f.tree.element(body, "div", container);
        for (0..depth) |i| {
            if (beside) _ = try f.tree.element(inside, "div", styles[i % styles.len]);
            inside = try f.tree.element(inside, "div", styles[i % styles.len]);
        }
        const text = try f.tree.text(inside, "XX XX XX XX XX");
        try f.start();
        const painted: Painted = .begin();
        _ = try f.rect(text);
        out.* = painted.used();
    }
    // (What the deepest call takes may have nothing to do with how many there are.)
    return (most[1] -| most[0]) / (depths[1] - depths[0]);
}

test "what is in columns takes no more of the stack for each box around it than a layout does (GitHub #1372, #830)" {
    // (A layout has given back what it took for them when it is shared out: columns.zig.)
    const most = most_bytes;
    var high = test_tree.block();
    high.height = LayoutLength.fixed(5000);
    const Kind = struct { what: []const u8, styles: []const LayoutStyle, beside: bool = false };
    const kinds = [_]Kind{
        .{ .what = "blocks", .styles = &.{test_tree.block()} },
        .{ .what = "blocks with a height", .styles = &.{high} },
        .{ .what = "floats", .styles = &.{floated()} },
        .{ .what = "flex containers of two items", .styles = &.{flex()}, .beside = true },
        .{ .what = "grid containers", .styles = &.{grid(.block)}, .beside = true },
        .{ .what = "flex columns", .styles = &.{flexed(.column, .nowrap)}, .beside = true },
    };
    var over: usize = 0;
    for (kinds) |kind| {
        const bytes = try stackInColumns(kind.styles, kind.beside);
        std.debug.print("{s} in columns take {d} bytes of the stack each, and {d} are for them\n", .{ kind.what, bytes, most });
        if (bytes <= most) continue;
        over += 1;
    }
    try testing.expectEqual(@as(usize, 0), over);
}

test "as many boxes in one another as there can be, all in columns (GitHub #1372, #830)" {
    var high = test_tree.block();
    high.height = LayoutLength.fixed(5000);
    var columns = test_tree.block();
    columns.column_count = 2;
    for ([_]LayoutStyle{ test_tree.block(), high, flex(), flexed(.column, .wrap), grid(.block), floated(), test_tree.inlineBlock(), columns }) |style| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const container = try f.tree.element(body, "div", columns);
        const first = try chain(&f, container, max_depth + 60, style);
        const last_box = first + max_depth - 2 - above;
        _ = try f.tree.text(last_box, "XX");
        try f.start();
        _ = try f.rect(last_box);
        try expectNoBox(&f, last_box + 1);
    }
}

//! What the walk of a page's picture asks its source, in which order, and what each of it is under (paint.zig; GitHub #717): over in-memory trees, with no styles, no colours
//! and no pixels. The source answers every question with a rectangle whose colour is the node's number, so the lines of the list (display_list/text.zig) say who was painted, where,
//! and in which clips, transforms and groups.

const std = @import("std");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");

const testing = std.testing;
const TestTree = test_tree.TestTree;
const LayoutNode = platform.LayoutNode;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;

/// A source that writes a mark for each part it is asked for.
const Painted = struct {
    tree: TestTree,
    layout: root.Layout,

    fn init() !Painted {
        return .{ .tree = try TestTree.init(testing.allocator), .layout = .init(testing.allocator) };
    }

    fn deinit(self: *Painted) void {
        self.layout.deinit();
        self.tree.deinit();
    }

    fn paint(_: ?*anyopaque, node: LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) callconv(.c) i32 {
        mark(node, what, to) catch return -1;
        return 0;
    }

    fn mark(node: LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) !void {
        // (The canvas, a group and an outline are asked for of every box: here they would be a line too many for each.)
        if (what.part != .box and what.part != .contents and what.part != .marker and what.part != .edge) return;
        try to.add(.fill_rect, .{
            .rect = .of(@floatCast(what.box.x), @floatCast(what.box.y), @floatCast(what.box.width), @floatCast(what.box.height)),
            .paint = .of(.hex(@as(u24, @as(u8, @truncate(node.id))) << 16 | @as(u24, switch (what.part) {
                .contents => 1,
                .edge => 3,
                else => 0,
            }))),
        });
        if (what.gap.width > 0) try to.add(.fill_rect, .{
            .rect = .of(@floatCast(what.gap.x), @floatCast(what.gap.y), @floatCast(what.gap.width), @floatCast(what.gap.height)),
            .paint = .of(.hex(@as(u24, @as(u8, @truncate(node.id))) << 16 | 2)),
        });
    }

    fn markerOf(context: ?*anyopaque, node: LayoutNode) callconv(.c) LayoutNode {
        const tree: *TestTree = @ptrCast(@alignCast(context));
        for (tree.nodes.items[node.id - 1].children.items) |child| if (tree.nodes.items[child - 1].kind == .marker) return .{ .id = child };
        return .{ .id = 0 };
    }

    /// The list of the page as it is now, in lines.
    fn lines(self: *Painted) ![]const u8 {
        var source = self.tree.source();
        source.paint = paint;
        source.markerOf = markerOf;
        self.layout.setSource(source);
        var builder: platform.display_list.Builder = .init(testing.allocator);
        defer builder.deinit();
        try testing.expect(try self.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder));
        var list = try builder.finish(.{ .x = 800, .y = 600 });
        defer list.deinit();
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        errdefer out.deinit();
        try platform.display_list.write(&list.list, &out.writer);
        return out.toOwnedSlice();
    }

    /// Whether the nodes `wanted` are painted in that order, one after another or with others between them.
    fn expectOrder(self: *Painted, wanted: []const u64) !void {
        const said = try self.lines();
        defer testing.allocator.free(said);
        var from: usize = 0;
        for (wanted) |node| {
            var buffer: [16]u8 = undefined;
            const color = try std.fmt.bufPrint(&buffer, "#{x:0>2}0000", .{node});
            from = std.mem.indexOfPos(u8, said, from, color) orelse {
                std.debug.print("node {d} is not painted behind the ones before it:\n{s}", .{ node, said });
                return error.WrongOrder;
            };
        }
    }

    /// What `node`'s mark is in, from the outermost on: the first word of each line above it that is further out.
    fn around(self: *Painted, node: u64, out: []u8) ![]const u8 {
        return self.aroundMark(node, 0, out);
    }

    fn aroundMark(self: *Painted, node: u64, kind: u8, out: []u8) ![]const u8 {
        const said = try self.lines();
        defer testing.allocator.free(said);
        var buffer: [16]u8 = undefined;
        const color = try std.fmt.bufPrint(&buffer, "#{x:0>2}00{x:0>2}", .{ node, kind });
        var open: [8][]const u8 = undefined;
        var it = std.mem.splitScalar(u8, said, '\n');
        while (it.next()) |line| {
            const deep = (line.len - std.mem.trimStart(u8, line, " ").len) / 2;
            const word = std.mem.sliceTo(line[2 * deep ..], ' ');
            if (deep < open.len) open[deep] = word;
            if (std.mem.indexOf(u8, line, color) == null) continue;
            var writer: std.Io.Writer = .fixed(out);
            for (open[0..deep], 0..) |outer, i| try writer.print("{s}{s}", .{ if (i == 0) "" else " ", outer });
            return writer.buffered();
        }
        return error.NotPainted;
    }
};

fn sized(style: LayoutStyle, width: f64, height: f64) LayoutStyle {
    var out = style;
    out.width = .fixed(width);
    out.height = .fixed(height);
    return out;
}

fn placed(style: LayoutStyle, z: ?i32) LayoutStyle {
    var out = style;
    out.position = .absolute;
    out.z_index_auto = z == null;
    out.z_index = z orelse 0;
    out.stacks = z != null;
    return out;
}

test "boxes are painted in the order of CSS 2 Appendix E" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    // In the document's order: above, in no order, below, a float, a block, and what is on a line.
    const over = try tree.element(body, "div", placed(sized(test_tree.block(), 10, 10), 1));
    const auto = try tree.element(body, "div", placed(sized(test_tree.block(), 10, 10), null));
    const under = try tree.element(body, "div", placed(sized(test_tree.block(), 10, 10), -1));
    var beside = sized(test_tree.block(), 10, 10);
    beside.float = .left;
    const float = try tree.element(body, "div", beside);
    const block = try tree.element(body, "div", sized(test_tree.block(), 10, 10));
    const line = try tree.element(body, "span", sized(test_tree.inlineBlock(), 10, 10));
    try p.expectOrder(&.{ under, body, block, float, line, auto, over });
}

test "what is animated on an element makes a stacking context of its box, and no layout hears of it" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    const held = try tree.element(body, "div", sized(test_tree.block(), 10, 10));
    const inside = try tree.element(held, "div", placed(sized(test_tree.block(), 10, 10), 1));
    const after = try tree.element(body, "div", placed(sized(test_tree.block(), 10, 10), 0));
    try p.expectOrder(&.{ held, after, inside });
    try tree.animated.append(tree.allocator, held);
    try p.expectOrder(&.{ held, inside, after });
    // (More of them than there is room for at first, some twice, and one without a box.)
    for (0..20) |_| try tree.animated.append(tree.allocator, after);
    try tree.animated.append(tree.allocator, 9999);
    try p.expectOrder(&.{ held, inside, after });
    tree.animated.clearRetainingCapacity();
    try p.expectOrder(&.{ held, after, inside });
}

test "nothing is seen of an inline box around a block in it, however high the line of that is (CSS 2 9.2.1.1)" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    const span = try tree.element(body, "span", test_tree.inlineBox());
    _ = try tree.text(span, "X");
    // Its line is as high as the margins have it: 30 and 10, and less than nothing.
    for ([_][2]f64{ .{ 20, 10 }, .{ 10, -30 } }) |own| {
        var style = sized(test_tree.block(), 20, own[0]);
        style.margin[0] = .fixed(own[1]);
        _ = try tree.element(span, "div", style);
        _ = try tree.text(span, "X");
    }
    const said = try p.lines();
    defer testing.allocator.free(said);
    var buffer: [16]u8 = undefined;
    try testing.expectEqual(3, std.mem.count(u8, said, try std.fmt.bufPrint(&buffer, "#{x:0>2}0000", .{span})));
}

test "a marker is painted with the texts, right before those of its item" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var item = test_tree.block();
    item.display.list_item = true;
    var beside = sized(item, 20, 20);
    beside.float = .left;
    // One in a float first, whose flow is painted between the blocks around it and their lines; the last one has nothing on a line.
    const Item = struct {
        box: u64,
        marker: u64,
        line: u64 = 0,

        fn of(to: *TestTree, parent: u64, style: LayoutStyle, has_line: bool) !@This() {
            const box = try to.element(parent, "li", style);
            const marker = try to.pseudo(box, .marker, "", test_tree.block());
            return .{ .box = box, .marker = marker, .line = if (has_line) try to.element(box, "span", sized(test_tree.inlineBlock(), 10, 10)) else 0 };
        }
    };
    const first: Item = try .of(tree, body, item, true);
    const float: Item = try .of(tree, first.box, beside, true);
    const second: Item = try .of(tree, body, item, true);
    const last: Item = try .of(tree, body, sized(item, 10, 10), false);
    const behind = try tree.element(body, "div", sized(test_tree.block(), 10, 10));
    const over = try tree.element(body, "div", placed(sized(test_tree.block(), 10, 10), 1));
    try p.expectOrder(&.{ first.box, second.box, last.box, behind, float.box, float.marker, float.line, first.marker, first.line, second.marker, second.line, last.marker, over });
}

test "a stacking context is a sheet of its own where something in it is mixed with what is under it" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var blends = sized(test_tree.block(), 10, 10);
    blends.stacks = true;
    blends.blends = true;
    const context = try tree.element(body, "div", placed(sized(test_tree.block(), 50, 50), 1));
    // (One that is no context holds nothing apart.)
    const between = try tree.element(context, "div", placed(sized(test_tree.block(), 50, 50), null));
    const mixed = try tree.element(between, "div", blends);
    const beside = try tree.element(body, "div", placed(sized(test_tree.block(), 50, 50), 1));
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("layer", try p.around(context, &buffer));
    try testing.expectEqualStrings("layer", try p.around(mixed, &buffer));
    try testing.expectEqualStrings("", try p.around(beside, &buffer));
    // One right in the page is mixed with what is on that, and not with what a sheet of paper or a window has under it.
    var q: Painted = try .init();
    defer q.deinit();
    _, const its_body = try test_tree.page(&q.tree);
    const alone = try q.tree.element(its_body, "div", sized(test_tree.block(), 10, 10));
    const outer = try q.tree.element(its_body, "div", blends);
    try testing.expectEqualStrings("layer", try q.around(alone, &buffer));
    try testing.expectEqualStrings("layer", try q.around(outer, &buffer));
}

test "what overflows a box that clips is under its clip, and what the box does not hold is not" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var clips = sized(test_tree.block(), 50, 50);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    const outer = try tree.element(body, "div", clips);
    const held = try tree.element(outer, "div", sized(test_tree.block(), 100, 100));
    // The clip is of the boxes whose containing block it is in: this one's is the page.
    const free = try tree.element(outer, "div", placed(sized(test_tree.block(), 100, 100), null));
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("", try p.around(outer, &buffer));
    try testing.expectEqualStrings("clip_rect", try p.around(held, &buffer));
    try testing.expectEqualStrings("", try p.around(free, &buffer));
}

test "the borders of a table that collapse are under the clip of what the table is in, and not of what is in the table" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var clips = sized(test_tree.block(), 300, 300);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    const outer = try tree.element(body, "div", clips);
    var table = test_tree.block();
    table.display = .{ .outer = .block, .inner = .table };
    table.border_collapse = true;
    var row = test_tree.block();
    row.display = .{ .box = .internal, .internal = .table_row };
    var cell = test_tree.block();
    cell.display = .{ .box = .internal, .internal = .table_cell };
    cell.border = @splat(2);
    const its_cell = try tree.element(try tree.element(try tree.element(outer, "table", table), "tr", row), "td", cell);
    const inner = try tree.element(its_cell, "div", sized(clips, 50, 10));
    // (The last block of the table.)
    const last = try tree.element(inner, "p", sized(test_tree.block(), 50, 50));
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("clip_rect", try p.around(its_cell, &buffer));
    try testing.expectEqualStrings("clip_rect clip_rect", try p.around(last, &buffer));
    try testing.expectEqualStrings("clip_rect", try p.aroundMark(its_cell, 3, &buffer));
}

test "what an inline box has behind a block in it is over what is in the block" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    _ = try tree.text(body, " before ");
    const span = try tree.element(body, "span", test_tree.inlineBox());
    _ = try tree.text(span, "A");
    const block = try tree.element(span, "div", test_tree.block());
    const inner = try tree.element(block, "span", test_tree.inlineBox());
    _ = try tree.text(inner, "B");
    const later = try tree.element(span, "span", test_tree.inlineBox());
    _ = try tree.text(later, "C");
    const after = try tree.element(body, "div", test_tree.block());
    _ = try tree.text(after, "D");
    // (The boxes of the blocks are under all that is on lines, E.2 step 4.)
    try p.expectOrder(&.{ block, after, span, inner, span, later });
}

test "a document that is a drawing is painted" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    // (The box of a root `<svg>` is no replaced one: nothing around it has a place for it.)
    const drawing = try tree.element(TestTree.document.id, "svg", sized(test_tree.block(), 300, 150));
    tree.at(drawing).namespace = .svg;
    const said = try p.lines();
    defer testing.allocator.free(said);
    var buffer: [16]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, said, try std.fmt.bufPrint(&buffer, "#{x:0>2}0001", .{drawing})) != null);
}

test "nothing of the border of a fieldset is seen above or below its legend, where the flow has that (HTML 15.3.12)" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var framed = sized(test_tree.block(), 200, 40);
    framed.border = .{ 100, 0, 0, 0 };
    const fieldset = try tree.element(body, "fieldset", framed);
    var moved = sized(test_tree.block(), 60, 50);
    moved.position = .relative;
    moved.inset[3] = .fixed(30);
    _ = try tree.element(fieldset, "legend", moved);
    const said = try p.lines();
    defer testing.allocator.free(said);
    var buffer: [16]u8 = undefined;
    const at = std.mem.indexOf(u8, said, try std.fmt.bufPrint(&buffer, "#{x:0>2}0002", .{fieldset})) orelse return error.NoGap;
    const line = said[if (std.mem.lastIndexOfScalar(u8, said[0..at], '\n')) |before| before + 1 else 0..at];
    try testing.expectStringStartsWith(std.mem.trimStart(u8, line, " "), "fill_rect 0 0 60 100 ");
}

test "a box among vertical lines clips what is in it where it is" {
    // (From the right side of a box of 200 on 100 whose lines go down; `edges` had its left side twice.)
    for ([_]LayoutStyle.WritingMode{ .vertical_rl, .vertical_lr, .sideways_lr }, [_][]const u8{ "150 0 50 40", "0 0 50 40", "0 60 50 40" }) |mode, wanted| {
        var p: Painted = try .init();
        defer p.deinit();
        const tree = &p.tree;
        _, const body = try test_tree.page(tree);
        var lines = sized(test_tree.block(), 200, 100);
        lines.writing_mode = mode;
        const around = try tree.element(body, "div", lines);
        var clips = sized(test_tree.block(), 50, 40);
        clips.overflow_x = .hidden;
        clips.overflow_y = .hidden;
        const outer = try tree.element(around, "div", clips);
        _ = try tree.element(outer, "div", sized(test_tree.block(), 100, 100));
        const said = try p.lines();
        defer testing.allocator.free(said);
        const at = std.mem.indexOf(u8, said, "clip_rect ") orelse return error.NoClip;
        const own = std.mem.sliceTo(said[at + "clip_rect ".len ..], '\n');
        if (!std.mem.startsWith(u8, own, wanted)) {
            std.debug.print("{t}: clip_rect {s}, not {s}\n", .{ mode, own, wanted });
            return error.AnotherClip;
        }
    }
}

test "a clip goes on beyond the canvas, from where a transform or a filter around it may bring what is there" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var clips = sized(test_tree.block(), 200, 50);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    clips.margin[3] = .fixed(-300);
    _ = try tree.element(try tree.element(body, "div", clips), "div", sized(test_tree.block(), 300, 300));
    const said = try p.lines();
    defer testing.allocator.free(said);
    try testing.expect(std.mem.indexOf(u8, said, "clip_rect -300 0 200 50") != null);
}

test "nothing is seen of a box that is not visible, and what is in it may be" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var hidden = sized(test_tree.block(), 50, 50);
    hidden.visibility = .hidden;
    const outer = try tree.element(body, "div", hidden);
    const seen = try tree.element(outer, "div", sized(test_tree.block(), 10, 10));
    var buffer: [64]u8 = undefined;
    try testing.expectError(error.NotPainted, p.around(outer, &buffer));
    try testing.expectEqualStrings("", try p.around(seen, &buffer));
}

test "a page that is scrolled has what is above the window above 0" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    const first = try tree.element(body, "div", sized(test_tree.block(), 100, 2000));
    const said = try p.lines();
    defer testing.allocator.free(said);
    var buffer: [64]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, said, try std.fmt.bufPrint(&buffer, "fill_rect 0 0 100 2000 #{x:0>2}0000", .{first})) != null);
}

test "the list of a page is a good one wherever the memory ends" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var clips = sized(test_tree.block(), 50, 50);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    const outer = try tree.element(body, "div", clips);
    _ = try tree.element(outer, "div", sized(test_tree.block(), 100, 100));
    _ = try tree.text(outer, "XX");
    const said = try p.lines();
    testing.allocator.free(said);
    // (Laid out by now: what is asked for from here on is the picture's.)
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn ask(allocator: std.mem.Allocator, layout: *root.Layout) !void {
            var builder: platform.display_list.Builder = .init(allocator);
            defer builder.deinit();
            _ = try layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder);
            var list = try builder.finish(.{ .x = 800, .y = 600 });
            defer list.deinit();
            try platform.display_list.check(&list.list);
        }
    }.ask, .{&p.layout});
}

test "the text of a control goes along its own lines, from where the first of these begins (GitHub #1431)" {
    // The two letters, 10 wide and high, of a text area and of a field, whose one line is in its middle.
    const Case = struct { LayoutStyle.WritingMode, []const u8, []const u8 };
    for ([_]Case{
        .{ .horizontal_tb, "  fill_rect 0 0 10 10 #000000\n  fill_rect 10 0 10 10 ", "  fill_rect 0 35 10 10 #000000\n  fill_rect 10 35 10 10 " },
        // Down from the corner on the right, and in the middle of 60.
        .{ .vertical_rl, "  transform -0 1 -1 0 0 0\n    fill_rect 0 -60 10 10 #000000\n    fill_rect 10 -60 10 10 ", "  transform -0 1 -1 0 0 0\n    fill_rect 0 -35 10 10 #000000\n    fill_rect 10 -35 10 10 " },
        .{ .vertical_lr, "  transform -0 1 -1 0 0 0\n    fill_rect 0 -10 10 10 #000000\n    fill_rect 10 -10 10 10 ", "  transform -0 1 -1 0 0 0\n    fill_rect 0 -35 10 10 #000000\n    fill_rect 10 -35 10 10 " },
        // Up from the corner at the bottom.
        .{ .sideways_lr, "  transform 0 -1 1 -0 0 0\n    fill_rect -80 0 10 10 #000000\n    fill_rect -70 0 10 10 ", "  transform 0 -1 1 -0 0 0\n    fill_rect -80 25 10 10 #000000\n    fill_rect -70 25 10 10 " },
    }) |case| for ([_][]const u8{ "textarea", "input" }, [_][]const u8{ case[1], case[2] }) |name, wanted| {
        var p: Painted = try .init();
        defer p.deinit();
        _, const body = try test_tree.page(&p.tree);
        var style = sized(test_tree.block(), 60, 80);
        style.writing_mode = case[0];
        const control = try p.tree.element(body, name, style);
        p.tree.at(control).text = "XX";
        const said = try p.lines();
        defer testing.allocator.free(said);
        if (std.mem.indexOf(u8, said, wanted) != null) continue;
        std.debug.print("{t} {s}\n{s}\n", .{ case[0], name, said });
        return error.TestUnexpectedResult;
    };
}

/// A frame in the page is painted, whose own page is as large as the frame is: that is asked of the page around it, which something has been reported of since.
fn asksAround(context: ?*anyopaque, node: LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) callconv(.c) i32 {
    const p: *Painted = @alignCast(@fieldParentPtr("tree", @as(*TestTree, @ptrCast(@alignCast(context)))));
    p.tree.touch();
    _ = p.layout.invalidate(TestTree.document, TestTree.document, .tree, .none);
    if (p.layout.boxSize(TestTree.document, node) == null) return -1;
    return Painted.paint(context, node, what, to);
}

test "a page is laid out by nobody while it is painted" {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    for (0..3) |_| _ = try tree.element(body, "div", sized(test_tree.block(), 10, 10));
    var source = tree.source();
    source.paint = asksAround;
    p.layout.setSource(source);
    for (0..2) |_| {
        var builder: platform.display_list.Builder = .init(testing.allocator);
        defer builder.deinit();
        try testing.expect(try p.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder));
        var list = try builder.finish(.{ .x = 800, .y = 600 });
        defer list.deinit();
        try testing.expectEqual(5, list.list.commandsOf(list.list.main).len);
    }
}

/// A page whose source has room for one text alone, as it has for what it makes itself: each is written over the one before it.
const Lent = struct {
    p: Painted,
    room: [8]u8 = undefined,

    fn text(context: ?*anyopaque, node: LayoutNode) callconv(.c) platform.Str {
        const p: *Painted = @alignCast(@fieldParentPtr("tree", @as(*TestTree, @ptrCast(@alignCast(context)))));
        const self: *Lent = @alignCast(@fieldParentPtr("p", p));
        const own = p.tree.at(node.id).text;
        @memset(&self.room, 0xFF);
        @memcpy(self.room[0..own.len], own);
        return .from(self.room[0..own.len]);
    }

    fn look(_: ?*anyopaque, _: LayoutNode, out: *platform.TextLook) callconv(.c) bool {
        out.cut_end = .from("\u{2026}");
        return true;
    }
};

test "the letters of a text are its own, where all the texts of its line are asked for how much of them is seen" {
    var lent: Lent = .{ .p = try .init() };
    const p = &lent.p;
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var clips = sized(test_tree.block(), 400, 20);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    clips.text_wrap_mode = .nowrap;
    // (Ahem's squares are no letters of the list.)
    clips.font_family_len = 0;
    var inside = test_tree.inlineBox();
    inside.font_family_len = 0;
    inside.text_wrap_mode = .nowrap;
    const box = try tree.element(body, "div", clips);
    _ = try tree.text(box, "\u{201C}ab");
    _ = try tree.text(try tree.element(box, "span", inside), "cdefg");
    var source = tree.source();
    source.paint = Painted.paint;
    source.text = Lent.text;
    source.textLook = Lent.look;
    p.layout.setSource(source);
    var builder: platform.display_list.Builder = .init(testing.allocator);
    defer builder.deinit();
    try testing.expect(try p.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &builder));
    var list = try builder.finish(.{ .x = 800, .y = 600 });
    defer list.deinit();
    const wanted = [_][]const u8{ "\u{201C}ab", "cdefg" };
    try testing.expectEqual(wanted.len, list.list.tables.glyphs.len);
    for (wanted, list.list.tables.glyphs) |want, *run| try testing.expectEqualStrings(want, list.list.textOf(run.text));
}

/// `count` blocks of 10 px in a box that is moved and stands in columns of 10 px, 50 px from one to the next: how often one of them is painted, and how often a matrix is set.
fn paintedInColumns(count: usize) !struct { marks: usize, matrices: usize } {
    var p: Painted = try .init();
    defer p.deinit();
    const tree = &p.tree;
    _, const body = try test_tree.page(tree);
    var columns = sized(test_tree.block(), 100, 10);
    columns.column_count = 2;
    columns.column_gap = .fixed(0);
    columns.column_fill_auto = true;
    var moves = test_tree.block();
    moves.transformed = true;
    moves.holds = .transformable;
    const moved = try tree.element(try tree.element(body, "div", columns), "div", moves);
    tree.at(moved).moves.own[13] = 3;
    var last: u64 = 0;
    for (0..count) |_| last = try tree.element(moved, "div", sized(test_tree.block(), 50, 10));
    const said = try p.lines();
    defer testing.allocator.free(said);
    // (Every one of them, the last one too.)
    var buffer: [16]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, said, try std.fmt.bufPrint(&buffer, "#{x:0>2}0000", .{@as(u8, @truncate(last))})) != null);
    return .{ .marks = std.mem.count(u8, said, "fill_rect"), .matrices = std.mem.count(u8, said, "transform ") };
}

test "a box that is moved in many columns has in each what stands near that, and in very many is moved as one" {
    // Within 200 px of a column are four others on either side and a fifth begins: eleven blocks, and as many pieces of the box that is moved.
    const some = try paintedInColumns(100);
    try testing.expectEqual(100, some.matrices);
    try testing.expect(some.marks <= 100 * 22 + 2);
    const many = try paintedInColumns(1000);
    try testing.expectEqual(1, many.matrices);
    try testing.expect(many.marks <= 1000 * 3);
}

test "a box that is moved in each of its columns by itself is drawn once in each, and so is what is in it (GitHub #2311)" {
    var p: Painted = try .init();
    defer p.deinit();
    _, const body = try test_tree.page(&p.tree);
    // Forty columns of 800 px, each with a row of 10 px in it.
    const rows = 40;
    var style = test_tree.block();
    style.width = LayoutLength.fixed(800);
    style.height = LayoutLength.fixed(10);
    style.column_count = 1;
    const columns = try p.tree.element(body, "div", style);
    style = test_tree.block();
    style.holds = .transformable;
    style.stacks = true;
    style.transformed = true;
    const box = try p.tree.element(columns, "div", style);
    p.tree.at(box).moves = .{ .own = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 3, 0, 1 } };
    style = test_tree.block();
    style.height = LayoutLength.fixed(10);
    const first = try p.tree.element(box, "div", style);
    for (1..rows) |_| _ = try p.tree.element(box, "div", style);
    const said = try p.lines();
    defer testing.allocator.free(said);
    var drawn: usize = 0;
    for (box..first + rows) |node| {
        var buffer: [16]u8 = undefined;
        drawn += std.mem.count(u8, said, try std.fmt.bufPrint(&buffer, "#{x:0>2}0000", .{node}));
    }
    errdefer std.debug.print("{d} rectangles for {d} pieces\n", .{ drawn, 2 * rows });
    // (And in the columns beside it, for what may stand out of its own.)
    try testing.expect(drawn >= 2 * rows and drawn <= 3 * 2 * rows);
}

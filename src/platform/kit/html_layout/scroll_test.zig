//! The scroll positions of elements (scroll.zig; GitHub #640): what one moves, how far one goes, and when it is forgotten.

const std = @import("std");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const TestTree = test_tree.TestTree;

fn sized(width: f64, height: f64) LayoutStyle {
    var style = test_tree.block();
    style.width = LayoutLength.fixed(width);
    style.height = LayoutLength.fixed(height);
    return style;
}

fn scroller(width: f64, height: f64) LayoutStyle {
    var style = sized(width, height);
    style.overflow_x = .auto;
    style.overflow_y = .auto;
    return style;
}

fn placed(position: LayoutStyle.Position, x: f64, y: f64) LayoutStyle {
    var style = sized(5, 5);
    style.position = position;
    style.inset = .{ LayoutLength.fixed(y), .{}, .{}, LayoutLength.fixed(x) };
    return style;
}

fn scroll(f: *Fixture, node: u64, x: f64, y: f64) void {
    f.layout.setScrollPosition(TestTree.document, .{ .id = node }, .{ .x = x, .y = y }, .instant);
}

fn expectAt(f: *Fixture, node: u64, x: f64, y: f64) !void {
    try testing.expectEqual(platform.Point{ .x = x, .y = y }, f.layout.scrollPosition(TestTree.document, .{ .id = node }));
}

fn expectPlace(f: *Fixture, node: u64, x: f64, y: f64) !void {
    const rect = try f.rect(node);
    try testing.expectEqual([2]f64{ x, y }, [2]f64{ rect.x, rect.y });
}

fn clipOf(f: *Fixture, node: u64, within: u64) ?platform.Clip {
    return f.layout.clipAround(TestTree.document, .{ .id = node }, .{ .id = within });
}

test "a scroll position is asked for with no layout, set within what there is to scroll, and moves the box's contents" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", scroller(200, 100));
    const inner = try f.tree.element(outer, "div", scroller(50, 40));
    const contents = try f.tree.element(inner, "div", sized(80, 300));
    _ = try f.tree.element(outer, "div", sized(500, 500));
    f.layout.setSource(f.tree.source());
    // Nothing is scrolled before anything was laid out.
    try expectAt(&f, inner, 0, 0);
    try testing.expectEqual(@as(u64, 0), f.layout.passes);
    scroll(&f, inner, 1000, 60);
    try expectAt(&f, inner, 30, 60);
    try expectPlace(&f, contents, -30, -60);
    try expectPlace(&f, inner, 0, 0);
    scroll(&f, outer, 10, 1000);
    try expectAt(&f, outer, 10, 440);
    try expectPlace(&f, inner, -10, -440);
    try expectPlace(&f, contents, -40, -500);
    // The page moves them all, and where a box is in its offsetParent stays.
    f.tree.viewport = .{ .width = 800, .height = 50 };
    f.tree.touchDocument();
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 20 }, .instant);
    try expectPlace(&f, contents, -40, -520);
    try testing.expectEqual(@as(f64, 0), f.layout.layoutBox(TestTree.document, .{ .id = contents }).?.offset.y);
    // Back, and a box that does not scroll.
    scroll(&f, inner, -5, 0);
    try expectAt(&f, inner, 0, 0);
    scroll(&f, contents, 5, 5);
    try expectAt(&f, contents, 0, 0);
    try testing.expectEqual(@as(usize, 1), f.doc().positions.count());
}

test "a box moves with the scroll containers in its containing block chain, and a point finds it where it is" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", scroller(100, 100));
    const first = try f.tree.element(outer, "div", sized(100, 100));
    const second = try f.tree.element(outer, "div", sized(100, 300));
    const absolute = try f.tree.element(second, "div", placed(.absolute, 60, 50));
    const fixed = try f.tree.element(second, "div", placed(.fixed, 70, 80));
    try f.start();
    scroll(&f, outer, 0, 90);
    try expectPlace(&f, second, 0, 10);
    try expectPlace(&f, absolute, 60, 50);
    try expectPlace(&f, fixed, 70, 80);
    const cases = [_]struct { f64, f64, u64 }{ .{ 5, 5, first }, .{ 5, 15, second }, .{ 62, 52, absolute }, .{ 72, 82, fixed } };
    for (cases) |case| {
        const hits = try f.layout.hitTest(TestTree.document, .{ .x = case[0], .y = case[1] }, .pointer, testing.allocator);
        defer testing.allocator.free(hits);
        try testing.expectEqual(case[2], hits[0].id);
    }
    // What the box does not show is not there: its contents go on to 310.
    const outside = try f.layout.hitTest(TestTree.document, .{ .x = 5, .y = 105 }, .pointer, testing.allocator);
    defer testing.allocator.free(outside);
    for (outside) |hit| try testing.expect(hit.id != second);
    // With the box positioned, it holds the absolutely positioned one.
    f.tree.at(outer).style.position = .relative;
    f.restyled(outer);
    try expectPlace(&f, absolute, 60, -40);
    try expectPlace(&f, fixed, 70, 80);
}

test "clipAround gives the boxes that show only a part of a node, the nearest first" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const spacer = try f.tree.element(body, "div", sized(10, 30));
    var style = scroller(200, 100);
    style.border = .{ 1, 2, 3, 4 };
    style.position = .relative;
    const outer = try f.tree.element(body, "div", style);
    const plain = try f.tree.element(outer, "div", sized(100, 400));
    var clip = sized(50, 60);
    clip.overflow_x = .clip;
    const middle = try f.tree.element(plain, "div", clip);
    const node = try f.tree.element(middle, "div", sized(500, 500));
    const absolute = try f.tree.element(middle, "div", placed(.absolute, 60, 50));
    const fixed = try f.tree.element(middle, "div", placed(.fixed, 70, 80));
    try f.start();
    scroll(&f, outer, 0, 20);
    const near = clipOf(&f, node, 0) orelse return error.NoClip;
    // It is 4 right of the border's place, and 1 below, 20 up; down it lets all out.
    try testing.expectEqual(platform.Clip{ .node = .{ .id = middle }, .left = 4, .top = -std.math.inf(f64), .right = 54, .bottom = std.math.inf(f64), .scroll_container = false }, near);
    const around = clipOf(&f, middle, 0) orelse return error.NoClip;
    try testing.expectEqual(platform.Clip{ .node = .{ .id = outer }, .left = 4, .top = 31, .right = 204, .bottom = 131, .scroll_container = true }, around);
    try testing.expectEqual(around, clipOf(&f, absolute, 0).?);
    // The viewport ends it, and so does the box that is asked to.
    const none: ?platform.Clip = null;
    try testing.expectEqual(none, clipOf(&f, outer, 0));
    try testing.expectEqual(none, clipOf(&f, fixed, 0));
    try testing.expectEqual(none, clipOf(&f, middle, outer));
    try testing.expectEqual(none, clipOf(&f, node, middle));
    try testing.expectEqual(none, clipOf(&f, spacer, 0));
}

test "a position is kept while its element is in the document, and moved by a layout that leaves less to scroll" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const wrapper = try f.tree.element(body, "div", test_tree.block());
    const box = try f.tree.element(wrapper, "div", scroller(100, 100));
    const contents = try f.tree.element(box, "div", sized(100, 400));
    try f.start();
    scroll(&f, box, 0, 250);
    // It has no box, and one that does not scroll, for a while.
    for ([_]LayoutStyle{ test_tree.none(), sized(100, 100) }) |style| {
        f.tree.at(box).style = style;
        f.restyled(box);
        try expectAt(&f, box, 0, 0);
        f.tree.at(box).style = scroller(100, 100);
        f.restyled(box);
        try expectAt(&f, box, 0, 250);
    }
    // Less to scroll: once a layout has seen it, it is so, and it is told.
    try testing.expectEqual(@as(u64, 0), f.tree.scrolled_by_layout);
    f.tree.at(contents).style = sized(100, 120);
    f.restyled(contents);
    try expectAt(&f, box, 0, 20);
    try testing.expectEqual(@as(u64, 1), f.tree.scrolled_by_layout);
    f.tree.at(contents).style = sized(100, 400);
    f.restyled(contents);
    try expectAt(&f, box, 0, 20);
    try testing.expectEqual(@as(u64, 1), f.tree.scrolled_by_layout);
    // What leaves the document begins again; what goes with another does too, and a neighbour's leaving is nothing to it.
    const other = try f.tree.element(body, "div", test_tree.block());
    f.inserted(body, other);
    f.tree.remove(other);
    f.removed(body, other);
    try expectAt(&f, box, 0, 20);
    f.tree.remove(wrapper);
    f.removed(body, wrapper);
    try f.tree.insertBefore(body, wrapper, 0);
    f.inserted(body, wrapper);
    try expectAt(&f, box, 0, 0);
    try testing.expectEqual(@as(usize, 0), f.doc().positions.count());
}

test "nothing is kept of a node that is no more, though nobody told of its removal" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const box = try f.tree.element(body, "div", scroller(100, 100));
    _ = try f.tree.element(box, "div", sized(100, 400));
    try f.start();
    scroll(&f, box, 0, 250);
    f.tree.remove(box);
    f.tree.free(box);
    f.mutated(body, .tree);
    _ = f.layout.layoutBox(TestTree.document, .{ .id = body });
    try testing.expectEqual(@as(usize, 0), f.doc().positions.count());
}

test "a sticky box is where it sticks with nothing laid out for the scroll, what is fixed in it stays, and none of it is more to scroll (GitHub #513)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", scroller(200, 100));
    _ = try f.tree.element(outer, "div", sized(100, 40));
    const part = try f.tree.element(outer, "div", sized(100, 200));
    var sticks = sized(50, 20);
    sticks.position = .sticky;
    sticks.inset[0] = LayoutLength.fixed(10);
    const box = try f.tree.element(part, "div", sticks);
    const inner = try f.tree.element(box, "div", sized(5, 5));
    const fixed = try f.tree.element(inner, "div", placed(.fixed, 7, 9));
    const absolute = try f.tree.element(inner, "div", placed(.absolute, 1, 2));
    _ = try f.tree.element(outer, "div", sized(100, 400));
    try f.start();
    try expectPlace(&f, box, 0, 40);
    const passes = f.layout.passes;
    const height = f.layout.layoutBox(TestTree.document, .{ .id = outer }).?.scroll_height;
    try testing.expectEqual(@as(f64, 640), height);
    // Not yet at its edge, at it, and pushed out by the end of what it is in.
    for ([_][2]f64{ .{ 20, 20 }, .{ 30, 10 }, .{ 100, 10 }, .{ 215, 5 }, .{ 300, -80 } }) |at| {
        scroll(&f, outer, 0, at[0]);
        try expectPlace(&f, box, 0, at[1]);
        try expectPlace(&f, inner, 0, at[1]);
        try expectPlace(&f, absolute, 1, at[1] + 2);
        try expectPlace(&f, fixed, 7, 9);
        try testing.expectEqual(at[0] + at[1], f.layout.layoutBox(TestTree.document, .{ .id = box }).?.offset.y);
        try testing.expectEqual(height, f.layout.layoutBox(TestTree.document, .{ .id = outer }).?.scroll_height);
    }
    try testing.expectEqual(passes, f.layout.passes);
    // A layout knows nothing of it.
    f.tree.at(inner).style = sized(5, 6);
    f.restyled(inner);
    try f.expectWhole();
    try expectPlace(&f, box, 0, -80);
    try expectPlace(&f, fixed, 7, 9);
}

test "a flex container is scrolled from where its axes begin: to the left, up, or both (CSS Overflow 3 2.3; GitHub #512)" {
    // What Chrome 160 and Firefox 162 have, for `nowrap`, `wrap` and `wrap-reverse`.
    const Origin = enum { left_top, right_top, left_bottom, right_bottom };
    const Axes = struct { direction: LayoutStyle.Direction, along: LayoutStyle.FlexDirection, from: [3]Origin };
    // One item larger than the container, and two beside or below one another: how far
    // it can be scrolled across and down.
    const Contents = struct { sizes: []const [2]f64, margin: bool, row: [2]f64, column: [2]f64, wraps_row: [2]f64, wraps_column: [2]f64 };
    const contents = [_]Contents{
        .{ .sizes = &.{.{ 80, 70 }}, .margin = true, .row = .{ 36, 34 }, .column = .{ 36, 34 }, .wraps_row = .{ 36, 34 }, .wraps_column = .{ 36, 34 } },
        .{ .sizes = &.{ .{ 60, 20 }, .{ 60, 45 } }, .margin = false, .row = .{ 70, 5 }, .column = .{ 10, 25 }, .wraps_row = .{ 10, 25 }, .wraps_column = .{ 70, 5 } },
    };
    for ([_]Axes{
        .{ .direction = .ltr, .along = .row, .from = .{ .left_top, .left_top, .left_bottom } },
        .{ .direction = .ltr, .along = .row_reverse, .from = .{ .right_top, .right_top, .right_bottom } },
        .{ .direction = .ltr, .along = .column, .from = .{ .left_top, .left_top, .right_top } },
        .{ .direction = .ltr, .along = .column_reverse, .from = .{ .left_bottom, .left_bottom, .right_bottom } },
        .{ .direction = .rtl, .along = .row, .from = .{ .right_top, .right_top, .right_bottom } },
        .{ .direction = .rtl, .along = .row_reverse, .from = .{ .left_top, .left_top, .left_bottom } },
        .{ .direction = .rtl, .along = .column, .from = .{ .right_top, .right_top, .left_top } },
        .{ .direction = .rtl, .along = .column_reverse, .from = .{ .right_bottom, .right_bottom, .left_bottom } },
    }) |axes| for ([_]LayoutStyle.FlexWrap{ .nowrap, .wrap, .wrap_reverse }, axes.from) |wrap, from| for (contents) |has| {
        errdefer std.debug.print("{t} {t} {t}, {d} items\n", .{ axes.direction, axes.along, wrap, has.sizes.len });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = scroller(50, 40);
        style.display.inner = .flex;
        style.direction = axes.direction;
        style.flex_direction = axes.along;
        style.flex_wrap = wrap;
        for (&style.padding, [_]f64{ 5, 6, 7, 8 }) |*side, px| side.* = LayoutLength.fixed(px);
        style.border = @splat(1);
        const box = try f.tree.element(body, "div", style);
        for (has.sizes) |size| {
            var item = sized(size[0], size[1]);
            item.flex_shrink = 0;
            if (has.margin) for (&item.margin, [_]f64{ 1, 2, 3, 4 }) |*side, px| {
                side.* = LayoutLength.fixed(px);
            };
            _ = try f.tree.element(box, "div", item);
        }
        try f.start();
        const row = axes.along == .row or axes.along == .row_reverse;
        const across, const down = if (wrap == .nowrap) (if (row) has.row else has.column) else if (row) has.wraps_row else has.wraps_column;
        const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
        try testing.expectEqual([2]f64{ 64 + across, 52 + down }, [2]f64{ metrics.scroll_width, metrics.scroll_height });
        const from_right = from == .right_top or from == .right_bottom;
        const from_bottom = from == .left_bottom or from == .right_bottom;
        try expectAt(&f, box, 0, 0);
        scroll(&f, box, -999, -999);
        try expectAt(&f, box, if (from_right) -across else 0, if (from_bottom) -down else 0);
        scroll(&f, box, 999, 999);
        try expectAt(&f, box, if (from_right) 0 else across, if (from_bottom) 0 else down);
    };
}

test "what ends where a scroll container begins, or a hair beyond, is out of reach on both sides, as what ends before that is (CSS Overflow 3 3.3)" {
    // Firefox 162 scrolls to its right side; in Chrome 160, whose boxes are counted in 64ths of
    // a px, there is nothing to scroll. The hair is what a sum of the places around it leaves.
    for ([_]f64{ -23, -22.999999999999986, -23.000000000000014 }) |y| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = scroller(50, 10);
        style.position = .relative;
        const box = try f.tree.element(body, "div", style);
        var above = placed(.absolute, 100, y);
        above.width = LayoutLength.fixed(70);
        above.height = LayoutLength.fixed(23);
        _ = try f.tree.element(box, "div", above);
        try f.start();
        const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
        try testing.expectEqual([2]f64{ 50, 10 }, [2]f64{ metrics.scroll_width, metrics.scroll_height });
    }
}

test "what stands left of a moved box with no size, or above it, is more to scroll for the boxes around it (CSS Overflow 3 3.3; GitHub #513)" {
    // Chrome 160, Firefox 162 and Safari 27.3 but where a row says more. (The places are ones whose sums end a hair beside the box's edge, or on it.)
    const Row = struct { x: f64, y: f64, width: f64, height: f64, visible: [2]f64, scrolls: [2]f64 };
    for ([_]Row{
        // (Firefox has as much to scroll in the scroller too.)
        .{ .x = -5, .y = 62, .width = 5, .height = 2, .visible = .{ 40, 64 }, .scrolls = .{ 40, 50 } },
        .{ .x = 10, .y = -2, .width = 80, .height = 2, .visible = .{ 90, 50 }, .scrolls = .{ 40, 50 } },
        .{ .x = -2, .y = 62, .width = 5, .height = 2, .visible = .{ 40, 64 }, .scrolls = .{ 40, 64 } },
        .{ .x = 10, .y = 62, .width = 5, .height = 2, .visible = .{ 40, 64 }, .scrolls = .{ 40, 64 } },
    }) |row| for ([_]f64{ 0, 3.02, 20.67, 0.7 }) |from| for ([_]bool{ false, true }) |scrolls| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = if (scrolls) scroller(40, 50) else sized(40, 50);
        style.position = .relative;
        style.margin = @splat(LayoutLength.fixed(from));
        const box = try f.tree.element(body, "div", style);
        var own = sized(0, 0);
        own.position = .relative;
        own.holds = .transformable;
        own.stacks = true;
        own.transformed = true;
        const moved = try f.tree.element(box, "div", own);
        var inner = placed(.absolute, row.x, row.y);
        inner.width = LayoutLength.fixed(row.width);
        inner.height = LayoutLength.fixed(row.height);
        _ = try f.tree.element(moved, "div", inner);
        try f.start();
        const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
        const wanted = if (scrolls) row.scrolls else row.visible;
        try testing.expectApproxEqAbs(wanted[0], metrics.scroll_width, 1e-9);
        try testing.expectApproxEqAbs(wanted[1], metrics.scroll_height, 1e-9);
    };
}

test "what stands above a moved box with no size is reached to the left of a box that is scrolled there (CSS Overflow 3 2.3; GitHub #513)" {
    // 60x50 in Chrome 160, Firefox 162 and Safari 27.3.
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = scroller(40, 50);
    style.position = .relative;
    style.direction = .rtl;
    const box = try f.tree.element(body, "div", style);
    var lower = test_tree.block();
    lower.direction = .rtl;
    lower.padding[0] = LayoutLength.fixed(20);
    const between = try f.tree.element(box, "div", lower);
    var own = sized(0, 0);
    own.direction = .rtl;
    own.position = .relative;
    own.holds = .transformable;
    own.stacks = true;
    own.transformed = true;
    const moved = try f.tree.element(between, "div", own);
    var above = placed(.absolute, -60, -2);
    above.width = LayoutLength.fixed(5);
    above.height = LayoutLength.fixed(2);
    _ = try f.tree.element(moved, "div", above);
    try f.start();
    const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
    try testing.expectEqual([2]f64{ 60, 50 }, [2]f64{ metrics.scroll_width, metrics.scroll_height });
}

test "a box counts for how far the one around it is scrolled from a 64th of a px on, in either direction: a narrower one is what adding up has left (GitHub #2312)" {
    // An absolutely positioned one, whose own area says it. Chrome 159 and Safari 27.3 have this very width; in Firefox 162 half a 60th is the least.
    const least = 1.0 / 64.0;
    for ([_][3]f64{ .{ 0, 200, 50 }, .{ 2.8e-14, 200, 50 }, .{ 0.0156, 200, 50 }, .{ least, 200, 200 }, .{ 0.1, 200, 200 }, .{ 200, 2.8e-14, 50 }, .{ 200, 0.0156, 50 } }) |row| {
        const width, const height, const scrolls = row;
        errdefer std.debug.print("{d} by {d}\n", .{ width, height });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = scroller(50, 50);
        style.position = .relative;
        const box = try f.tree.element(body, "div", style);
        var own = placed(.absolute, 0, 0);
        own.width = LayoutLength.fixed(width);
        own.height = LayoutLength.fixed(height);
        _ = try f.tree.element(box, "div", own);
        try f.start();
        const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
        try testing.expectEqual(scrolls, metrics.scroll_height);
        if (height < 1) try testing.expectEqual(50, metrics.scroll_width);
    }
}

test "a box goes with its default anchor when that is scrolled, and one that asks for an anchor by its name alone stays where it was placed (CSS Anchor Positioning 1 3.3; GitHub #1749)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", scroller(200, 100));
    _ = try f.tree.element(outer, "div", sized(10, 40));
    const name = [1]platform.LayoutAnchors.Name{.{ .name = 7 }};
    const named: platform.LayoutAnchors = .{ .names = &name, .name_count = 1 };
    var its = sized(50, 20);
    its.margin[3] = .fixed(30);
    its.anchors = &named;
    const anchor = try f.tree.element(outer, "div", its);
    _ = try f.tree.element(outer, "div", sized(10, 500));
    _ = try f.tree.element(body, "div", sized(10, 2000));
    // `top: anchor(bottom); left: anchor(center)`, of the default anchor and of one by its name.
    const steps = [2]platform.LayoutStep{ .{ .kind = .question, .px = 0 }, .{ .kind = .question, .px = 1 } };
    const asked = [2][2]platform.LayoutAnchors.Question{ .{ .{ .part = 1 }, .{ .part = 0.5 } }, .{ .{ .name = name[0], .part = 1 }, .{ .name = name[0], .part = 0.5 } } };
    const says = [2]platform.LayoutAnchors{ .{ .default = .named, .default_name = name[0], .questions = &asked[0], .question_count = 2 }, .{ .questions = &asked[1], .question_count = 2 } };
    var styles: [2]LayoutStyle = undefined;
    for (&styles, &says) |*style, *own| {
        style.* = placed(.fixed, 0, 0);
        style.anchors = own;
        style.steps = &steps;
        style.step_count = 2;
        style.inset[0] = .{ .kind = .length, .has_percent = true, .first_step = 0, .step_count = 1 };
        style.inset[3] = .{ .kind = .length, .has_percent = true, .first_step = 1, .step_count = 1 };
    }
    const follows = try f.tree.element(body, "div", styles[0]);
    const stays = try f.tree.element(body, "div", styles[1]);
    try f.start();
    for ([_]u64{ follows, stays }) |box| try expectPlace(&f, box, 55, 60);
    scroll(&f, outer, 0, 20);
    try expectPlace(&f, anchor, 30, 20);
    try expectPlace(&f, follows, 55, 40);
    try expectPlace(&f, stays, 55, 60);
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 10 }, .instant);
    try expectPlace(&f, follows, 55, 30);
    try expectPlace(&f, stays, 55, 60);
    const passes = f.layout.passes;
    const hits = try f.layout.hitTest(TestTree.document, .{ .x = 57, .y = 32 }, .pointer, testing.allocator);
    defer testing.allocator.free(hits);
    try testing.expectEqual(follows, hits[0].id);
    try testing.expectEqual(passes, f.layout.passes);
    // The next layout has them where they are, and one that comes now is placed by where the anchor is seen.
    const late = try f.tree.element(body, "div", styles[1]);
    f.inserted(body, late);
    try expectPlace(&f, follows, 55, 30);
    try expectPlace(&f, stays, 55, 60);
    try expectPlace(&f, late, 55, 30);
}

//! Where transformed boxes are seen (moved.zig; GitHub #513): how matrices come together, what a layout is asked for by one that changes, and what it is
//! not. What a browser has for the same pages: tests/html/sel667_moved.js.

const std = @import("std");
const platform = @import("platform");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const Rect = platform.Rect;
const TestTree = test_tree.TestTree;

fn sized(width: f64, height: f64) LayoutStyle {
    var style = test_tree.block();
    style.width = LayoutLength.fixed(width);
    style.height = LayoutLength.fixed(height);
    return style;
}

fn transformed(style: LayoutStyle) LayoutStyle {
    var out = style;
    out.holds = .transformable;
    out.stacks = true;
    out.transformed = true;
    return out;
}

/// Column by column.
fn matrix(a: f64, b: f64, c: f64, d: f64, x: f64, y: f64) platform.BoxTransforms {
    return .{ .own = .{ a, b, 0, 0, c, d, 0, 0, 0, 0, 1, 0, x, y, 0, 1 } };
}

fn expectRect(f: *Fixture, node: u64, x: f64, y: f64, width: f64, height: f64) !void {
    const found = try f.rect(node);
    for ([_]f64{ found.x, found.y, found.width, found.height }, [_]f64{ x, y, width, height }) |is, should| {
        testing.expectApproxEqAbs(should, is, 1e-9) catch |err| {
            std.debug.print("{any}\n", .{found});
            return err;
        };
    }
}

fn expectHit(f: *Fixture, x: f64, y: f64, node: u64) !void {
    const hits = try f.layout.hitTest(TestTree.document, .{ .x = x, .y = y }, .all, testing.allocator);
    defer testing.allocator.free(hits);
    try testing.expectEqual(node, if (hits.len == 0) 0 else hits[0].id);
}

fn move(f: *Fixture, node: u64, to: platform.BoxTransforms) void {
    f.tree.at(node).moves = to;
    _ = f.layout.invalidate(TestTree.document, .{ .id = node }, .transform, .none);
}

test "what a transformed box holds beside its place counts for a scroll size as far as it is in the scroller, wherever that is (CSS Overflow 3 3.3; GitHub #513)" {
    // The box in it ends where it begins, and a sum of tenths may say a hair behind that. Chrome 160 and Safari 27.3: at the scroller's left side nothing of it is in that.
    // (Firefox 162 counts it there too.)
    var heights: [4]f64 = undefined;
    for (&heights, [_]f64{ 0, 66.1, 45.2, 12.3 }) |*height, from| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var scrolls = sized(200, 20);
        scrolls.overflow_x, scrolls.overflow_y = .{ .auto, .auto };
        const around = try f.tree.element(body, "div", scrolls);
        var place = sized(0, 0);
        place.margin[3] = LayoutLength.fixed(from);
        const box = try f.tree.element(around, "div", transformed(place));
        var beside = sized(9.9, 39);
        beside.position = .absolute;
        beside.inset[3] = LayoutLength.fixed(-9.9);
        _ = try f.tree.element(box, "i", beside);
        try f.start();
        height.* = f.layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_height;
    }
    try testing.expectEqual([4]f64{ 20, 39, 39, 39 }, heights);
}

test "a transform moves a box and what is in it, lays nothing out, and is asked for once until it changes" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", sized(200, 100));
    const box = try f.tree.element(around, "div", transformed(sized(50, 40)));
    const inner = try f.tree.element(box, "div", sized(10, 10));
    f.tree.at(box).moves = matrix(2, 0, 0, 2, 5, 7);
    try f.start();
    try expectRect(&f, box, 5, 7, 100, 80);
    try expectRect(&f, inner, 5, 7, 20, 20);
    try testing.expectEqual(@as(u64, 1), f.tree.transforms_asked);
    const layout = &f.layout;
    const passes = layout.passes;
    const number = layout.currentNumber(TestTree.document);
    try testing.expect(number != 0);
    // What is around it reaches as far as the box is seen, and an offset is the layout's.
    try testing.expectEqual(@as(f64, 200), layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_width);
    move(&f, box, matrix(0, 1, -1, 0, 300, 20));
    try expectRect(&f, box, 260, 20, 40, 50);
    try expectRect(&f, inner, 290, 20, 10, 10);
    const outer = layout.layoutBox(TestTree.document, .{ .id = around }).?;
    try testing.expectEqual(@as(f64, 300), outer.scroll_width);
    try testing.expectEqual(@as(f64, 100), outer.scroll_height);
    const own = layout.layoutBox(TestTree.document, .{ .id = box }).?;
    try testing.expectEqual([4]f64{ 0, 0, 50, 40 }, [4]f64{ own.offset.x, own.offset.y, own.offset.width, own.offset.height });
    try testing.expectEqual(passes, layout.passes);
    try testing.expectEqual(@as(u64, 2), f.tree.transforms_asked);
    // Whoever keeps what it read of the boxes finds another layout (Layout.currentNumber).
    const next = layout.currentNumber(TestTree.document);
    try testing.expect(next != 0 and next != number);
}

test "a box that is told of another style, and is the same to the layout, is scrolled to where its transform has it by now (GitHub #513)" {
    // `list-style` of what is no list item, for one, changed together with the transform.
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var scrolls = sized(100, 50);
    scrolls.overflow_x = .auto;
    scrolls.overflow_y = .auto;
    const around = try f.tree.element(body, "div", scrolls);
    const box = try f.tree.element(around, "div", transformed(sized(20, 60)));
    const before = try f.tree.create(.{ .kind = .before, .style = transformed(sized(5, 5)) });
    try f.tree.insertBefore(box, before, 0);
    f.tree.at(box).moves = matrix(1, 0, 0, 1, 0, 100);
    try f.start();
    try testing.expectEqual(@as(f64, 160), f.layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_height);
    f.tree.movedBeside(box, matrix(1, 0, 0, 1, 0, 10));
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 70), f.layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_height);
    // And a pseudo-element, of which its element's report says it.
    f.tree.movedBeside(before, matrix(1, 0, 0, 1, 0, 200));
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 215), f.layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_height);
}

test "a point goes through the transforms, to the box that is seen there" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const box = try f.tree.element(body, "div", transformed(sized(100, 100)));
    var clips = sized(50, 50);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    const clip = try f.tree.element(box, "div", clips);
    const inner = try f.tree.element(clip, "div", sized(80, 80));
    // An eighth of a turn about the middle.
    const s = @sqrt(0.5);
    f.tree.at(box).moves = matrix(s, s, -s, s, 50, 50 - 100 * s);
    try f.start();
    try expectHit(&f, 50, 54, box);
    try expectHit(&f, 50, 0, inner);
    try expectHit(&f, 5, 5, body);
    try expectHit(&f, 95, 5, body);
    try expectHit(&f, 90, 50, box);
    // A part of the viewport in the box, and back.
    const document = TestTree.document;
    const middle = f.layout.mapRect(document, .{ .id = box }, .{ .x = 50, .y = 50 }, .into).?;
    try testing.expectApproxEqAbs(@as(f64, 50), middle.x, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 50), middle.y, 1e-9);
    const back = f.layout.mapRect(document, .{ .id = inner }, .{ .x = 10, .y = 20, .width = 0, .height = 0 }, .out_of).?;
    const there = f.layout.mapRect(document, .{ .id = inner }, back, .into).?;
    try testing.expectApproxEqAbs(@as(f64, 10), there.x, 1e-9);
    try testing.expectApproxEqAbs(@as(f64, 20), there.y, 1e-9);
    // Scaled to nothing it is nowhere, and what is in it too.
    move(&f, box, matrix(0, 0, 0, 0, 50, 50));
    try expectHit(&f, 50, 50, body);
    try testing.expectEqual(@as(?Rect, null), f.layout.mapRect(document, .{ .id = inner }, .{}, .into));
    try expectRect(&f, inner, 50, 50, 0, 0);
}

test "what is in space is flat on the first box that does not say so, and a back is not seen where it is hidden" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", transformed(sized(100, 100)));
    const inner = try f.tree.element(outer, "div", transformed(sized(100, 100)));
    // A turn about the vertical through the middle, by 60 degrees and back.
    const turned = struct {
        fn by(c: f64, sine: f64) platform.BoxTransforms {
            return .{ .own = .{ c, 0, -sine, 0, 0, 1, 0, 0, sine, 0, c, 0, 50 - 50 * c, 0, 50 * sine, 1 } };
        }
    }.by;
    const sine = @sqrt(0.75);
    f.tree.at(outer).moves = turned(0.5, sine);
    f.tree.at(inner).moves = turned(0.5, -sine);
    try f.start();
    // Flat on the outer one, which is seen half as wide: a quarter.
    try expectRect(&f, inner, 37.5, 0, 25, 100);
    f.tree.at(outer).style.preserves_3d = true;
    f.restyled(outer);
    try expectRect(&f, inner, 0, 0, 100, 100);
    // Half a turn: its back.
    f.tree.at(inner).style.hides_back = true;
    f.restyled(inner);
    try expectHit(&f, 50, 50, inner);
    move(&f, inner, turned(-1, 0));
    try expectHit(&f, 50, 50, outer);
    // Its perspective: what stands 50 px nearer is seen from 200 px, about the middle.
    move(&f, outer, .{ .contents = .{ 1, 0, 0, 0, 0, 1, 0, 0, -0.25, -0.25, 1, -1.0 / 200.0, 0, 0, 0, 1 } });
    move(&f, inner, .{ .own = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 50, 1 } });
    try expectRect(&f, inner, -50.0 / 3.0, -50.0 / 3.0, 400.0 / 3.0, 400.0 / 3.0);
}

test "a box that begins to hold and to stack is laid out again for what is positioned in it alone" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const box = try f.tree.element(body, "div", sized(50, 40));
    const inner = try f.tree.element(box, "div", sized(10, 10));
    var after = sized(50, 40);
    after.margin[0] = LayoutLength.fixed(-30);
    const next = try f.tree.element(body, "div", after);
    try f.start();
    try expectHit(&f, 30, 20, next);
    const layouts = f.doc().tree.layouts;
    f.tree.at(box).moves = matrix(1, 0, 0, 1, 1, 0);
    f.tree.at(box).style = transformed(sized(50, 40));
    f.restyled(box);
    try expectRect(&f, inner, 1, 0, 10, 10);
    try expectHit(&f, 30, 20, box);
    try testing.expectEqual(layouts, f.doc().tree.layouts);
    // A fixed box in it, and one that is not in its flow.
    var fixed = sized(5, 5);
    fixed.position = .fixed;
    fixed.inset[0] = LayoutLength.fixed(3);
    fixed.inset[3] = LayoutLength.fixed(4);
    const held = try f.tree.element(inner, "div", fixed);
    f.inserted(inner, held);
    try f.expectWhole();
    try expectRect(&f, held, 5, 3, 5, 5);
    f.tree.at(box).style = sized(50, 40);
    f.restyled(box);
    try f.expectWhole();
    try expectRect(&f, held, 4, 3, 5, 5);
}

test "a transform moves a box in several columns as one, about where the first of these has it, whatever was read of how far it is scrolled before (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(600, 100);
    columns.column_count = 3;
    columns.column_gap = LayoutLength.fixed(0);
    columns.column_fill_auto = true;
    const container = try f.tree.element(body, "div", columns);
    _ = try f.tree.element(container, "div", sized(200, 60));
    const parted = try f.tree.element(container, "div", transformed(test_tree.block()));
    const above = try f.tree.element(parted, "div", sized(200, 70));
    var whole = sized(200, 50);
    whole.avoids_break = true;
    const below = try f.tree.element(parted, "div", whole);
    try f.start();
    // Half as large, from its corner: that is 60 down in the first column, and none of the page's. (The rectangles are those of Chrome 160. Firefox 162 has each
    // piece at a corner of its own, and Safari 27.3 the box in one column, as large as it is then, and parted: docs/deviations.md.)
    move(&f, parted, matrix(0.5, 0, 0, 0.5, 0, 0));
    try expectRect(&f, below, 100, 45, 100, 25);
    try expectRect(&f, above, 0, 30, 200, 50);
    try expectHit(&f, 50, 70, above);
    try expectHit(&f, 150, 40, above);
    try expectHit(&f, 150, 65, below);
    try expectHit(&f, 50, 90, container);
    // What it is moved by is asked for with the size of all of it: 200 by the 40 and the 80 that it has in the two.
    try testing.expectEqual(platform.Size{ .width = 200, .height = 120 }, f.tree.transform_size);
    // How far it is scrolled is of the one column that it was laid out in, and leaves nothing of that behind.
    try testing.expectEqual(@as(f64, 120), f.layout.layoutBox(TestTree.document, .{ .id = parted }).?.scroll_height);
    try expectRect(&f, below, 100, 45, 100, 25);
    try testing.expectEqual(platform.Size{ .width = 200, .height = 120 }, f.tree.transform_size);
}

test "a transform is asked for with the size that a box has in its column, whatever was read before, though it is in that one alone (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(200, 50);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    columns.column_fill_auto = true;
    const container = try f.tree.element(body, "div", columns);
    const around = try f.tree.element(container, "div", test_tree.block());
    var holds = transformed(test_tree.block());
    holds.display.inner = .flow_root;
    const box = try f.tree.element(around, "div", holds);
    var inner = sized(100, 40);
    inner.margin[2] = LayoutLength.fixed(30);
    _ = try f.tree.element(box, "div", inner);
    _ = try f.tree.element(around, "div", sized(100, 20));
    try f.start();
    move(&f, box, matrix(0.5, 0, 0, 0.5, 0, 0));
    // How far the box around it is scrolled is asked in the one column, where it is 70 high.
    _ = f.layout.layoutBox(TestTree.document, .{ .id = around }).?.scroll_height;
    try testing.expectEqual(platform.Size{ .width = 100, .height = 70 }, f.tree.transform_size);
    // The margin in it ends with its own column: it is 50 of these there.
    try expectRect(&f, box, 0, 0, 50, 25);
    try testing.expectEqual(platform.Size{ .width = 100, .height = 50 }, f.tree.transform_size);
}

test "what a transform moves in a box that columns part counts for how far that one is scrolled, and nothing is laid out for it (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(300, 50);
    columns.column_count = 3;
    columns.column_gap = LayoutLength.fixed(0);
    columns.column_fill_auto = true;
    const container = try f.tree.element(body, "div", columns);
    _ = try f.tree.element(container, "div", sized(100, 20));
    const parted = try f.tree.element(container, "div", sized(100, 50));
    const box = try f.tree.element(parted, "div", transformed(sized(40, 20)));
    try f.start();
    try expectRect(&f, parted, 0, 0, 200, 50);
    const height = struct {
        fn of(in: *Fixture, node: u64) f64 {
            return in.layout.layoutBox(TestTree.document, .{ .id = node }).?.scroll_height;
        }
    }.of;
    try testing.expectEqual(@as(f64, 50), height(&f, parted));
    const passes = f.layout.passes;
    // (Chrome 160, Firefox 162 and Safari 27.3 say 80 too.)
    move(&f, box, matrix(1, 0, 0, 1, 30, 60));
    try testing.expectEqual(@as(f64, 80), height(&f, parted));
    move(&f, box, matrix(1, 0, 0, 1, 0, 0));
    try testing.expectEqual(@as(f64, 50), height(&f, parted));
    try testing.expectEqual(passes, f.layout.passes);
}

test "what a box in several columns adds to how far a box around it is scrolled: each piece turns about its own middle (CSS Fragmentation 3 5.5; GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var scrolls = sized(100, 100);
    scrolls.overflow_x = .auto;
    scrolls.overflow_y = .auto;
    const around = try f.tree.element(body, "div", scrolls);
    var columns = sized(100, 100);
    columns.column_count = 5;
    columns.column_gap = LayoutLength.fixed(0);
    columns.column_fill_auto = true;
    const container = try f.tree.element(around, "div", columns);
    const box = try f.tree.element(container, "div", transformed(sized(20, 500)));
    f.tree.at(box).half_turn = true;
    try f.start();
    const expectSize = struct {
        fn of(in: *Fixture, node: u64, width: f64, height: f64) !void {
            const found = in.layout.layoutBox(TestTree.document, .{ .id = node }).?;
            try testing.expectEqual([2]f64{ width, height }, [2]f64{ found.scroll_width, found.scroll_height });
        }
    }.of;
    // (Chrome 160, Firefox 162 and WebKit 27.2; WPT css/css-break/transform-011.html.)
    try expectSize(&f, around, 100, 100);
    f.tree.at(box).half_turn = false;
    // All pieces go the same way.
    move(&f, box, matrix(1, 0, 0, 1, 10, 20));
    try expectSize(&f, around, 110, 120);
    // Each is as large again, from its own corner.
    move(&f, box, matrix(2, 0, 0, 2, 0, 0));
    try expectSize(&f, around, 120, 200);
    // What sticks out of the box at its end does so of its last piece.
    _ = try f.tree.element(box, "div", sized(20, 530));
    f.inserted(box, f.tree.at(box).children.items[0]);
    try f.expectWhole();
}

/// What the source does for an answer, as Crane's may (GitHub #1646): a style that it reads makes the layout an old one, and wants to know then how large a
/// size container is (dom.style.engine `readUnsized`).
const Reads = struct {
    f: *Fixture,
    other: u64,
    count: usize = 0,

    fn first(context: *anyopaque) void {
        const self: *Reads = @ptrCast(@alignCast(context));
        const layout = &self.f.layout;
        if (self.f.doc().in_pass) return;
        self.count += 1;
        const style = &self.f.tree.at(self.other).style;
        style.height = LayoutLength.fixed(style.height.px + 1);
        self.f.restyled(self.other);
        // Nobody says what else may be another one: the document is laid out whole.
        self.f.tree.touchDocument();
        layout.makeCurrent(TestTree.document);
        _ = layout.layoutBox(TestTree.document, .{ .id = self.other });
    }
};

const Asks = enum { transform, corners, clip_path, foreign_object };

/// A box that the source is asked about, with one in it, and one behind them whose style is the one that changes.
fn asked(f: *Fixture, asks: Asks) !struct { box: u64, inner: u64, reads: Reads } {
    _, const body = try test_tree.page(&f.tree);
    var style = sized(100, 60);
    if (asks == .transform) style = transformed(style);
    style.clip_path = asks == .clip_path;
    const box = if (asks == .foreign_object) drawing: {
        f.tree.draws = true;
        const svg = try f.tree.element(body, "svg", style);
        f.tree.at(svg).namespace = .svg;
        const shown = try f.tree.element(svg, "foreignObject", test_tree.block());
        f.tree.at(shown).foreign = .{ .width = 100, .height = 60, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
        break :drawing shown;
    } else try f.tree.element(body, "div", style);
    f.tree.at(box).clip = .{ .width = 100, .height = 60 };
    if (asks == .corners) f.tree.at(box).corners = .{ .radii = @splat(.{ 10, 10 }) };
    const inner = try f.tree.element(box, "div", sized(100, 60));
    const other = try f.tree.element(body, "div", sized(10, 10));
    try f.start();
    return .{ .box = box, .inner = inner, .reads = .{ .f = f, .other = other } };
}

/// Nothing was laid out for the answers, and the next read has what they changed.
fn expectStood(f: *Fixture, reads: *const Reads, passes: u64) !void {
    f.tree.answers = null;
    try testing.expect(reads.count > 0);
    try testing.expectEqual(passes, f.layout.passes);
    try testing.expectEqual(@as(f64, @floatFromInt(10 + reads.count)), (try f.rect(reads.other)).height);
    try testing.expectEqual(passes + 1, f.layout.passes);
}

fn expectHitStands(asks: Asks) !void {
    var f = try Fixture.init();
    defer f.deinit();
    var page = try asked(&f, asks);
    f.tree.answers = .{ .context = &page.reads, .reads = Reads.first };
    const passes = f.layout.passes;
    try expectHit(&f, 50, 30, page.inner);
    try expectStood(&f, &page.reads, passes);
}

test "a question looks at a few boxes and groups of boxes, on a page ten times as long at no more than twice as many (GitHub #2278)" {
    var each: [2]usize = undefined;
    for ([_]usize{ 600, 6000 }, &each) |count, *looked_at| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const first = try f.tree.element(body, "div", sized(100, 20));
        for (1..count - 1) |_| _ = try f.tree.element(body, "div", sized(100, 20));
        const last = try f.tree.element(body, "div", sized(100, 20));
        try f.start();
        try expectHit(&f, 50, 10, first);
        const map = f.doc().tree.hit_map.?;
        // (A Debug build compares each question with all boxes, where these are not more than 4,096: that is none of the walk's.)
        var most: usize = 0;
        for ([_]f64{ 0, @floatFromInt(count * 10), @floatFromInt(count * 20) }, 0..) |at, i| {
            f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = at }, .auto);
            map.looked_at = 0;
            const hits = try f.layout.hitTest(TestTree.document, .{ .x = 50, .y = 590 }, .topmost, testing.allocator);
            defer testing.allocator.free(hits);
            if (i == 2) try testing.expectEqual(last, hits[0].id);
            most = @max(most, map.looked_at);
        }
        looked_at.* = most;
    }
    errdefer std.debug.print("{any}\n", .{each});
    try testing.expect(each[0] > 0 and each[0] < 120 and each[1] < 2 * each[0]);
}

test "where the boxes are is found out for a point once, and again when one is elsewhere: not for a transform, for what sticks, nor for a style that lays nothing out (GitHub #2278)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var bar_style = sized(100, 20);
    bar_style.position = .sticky;
    bar_style.inset[0] = LayoutLength.fixed(0);
    const bar = try f.tree.element(body, "div", bar_style);
    const in_bar = try f.tree.element(bar, "div", sized(10, 10));
    const box = try f.tree.element(body, "div", transformed(sized(100, 60)));
    const inner = try f.tree.element(box, "div", sized(100, 60));
    const long = try f.tree.element(body, "div", sized(50, 5000));
    f.tree.at(box).moves = matrix(1, 0, 0, 1, 200, 0);
    try f.start();
    try expectHit(&f, 250, 50, inner);
    try expectHit(&f, 5, 5, in_bar);
    const map = f.doc().tree.hit_map.?;
    const epoch = map.epoch;
    move(&f, box, matrix(1, 0, 0, 1, 400, 0));
    try expectHit(&f, 250, 50, body);
    try expectHit(&f, 450, 50, inner);
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 1000 }, .auto);
    try expectHit(&f, 5, 5, in_bar);
    try expectHit(&f, 80, 15, bar);
    try expectHit(&f, 5, 25, long);
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 30 }, .auto);
    try expectHit(&f, 450, 20, inner);
    try expectHit(&f, 5, 5, in_bar);
    f.restyled(long);
    try expectHit(&f, 5, 60, long);
    try testing.expectEqual(epoch, f.doc().tree.hit_map.?.epoch);
    // The bar is higher, and what is behind it is further down. (At the top of the page: in a scrolled one what is looked at stays, anchoring.zig.)
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 0 }, .auto);
    try expectHit(&f, 450, 30, inner);
    f.tree.at(bar).style.height = LayoutLength.fixed(40);
    f.restyled(bar);
    try expectHit(&f, 450, 30, body);
    try expectHit(&f, 450, 90, inner);
    try testing.expect(epoch != f.doc().tree.hit_map.?.epoch);
    _ = html;
}

test "a hit test has the boxes that it began with, whatever the source reads to say what moves one" {
    try expectHitStands(.transform);
}

test "a hit test has the boxes that it began with, whatever the source reads to say how round one is" {
    try expectHitStands(.corners);
}

test "a hit test has the boxes that it began with, whatever the source reads to say what a clip path leaves" {
    try expectHitStands(.clip_path);
}

test "a hit test has the boxes that it began with, whatever the source reads to say where a drawing has one" {
    try expectHitStands(.foreign_object);
}

test "a read of a moved box has the boxes that it began with, whatever the source reads to say what moves it" {
    const Read = enum { rects, extent, into, out_of };
    for ([_]Asks{ .transform, .foreign_object }) |asks| for (std.enums.values(Read)) |read| {
        // (Nothing scrolls in a drawing, wherever what it holds is.)
        if (asks == .foreign_object and read == .extent) continue;
        errdefer std.debug.print("{t} {t}\n", .{ asks, read });
        var f = try Fixture.init();
        defer f.deinit();
        var page = try asked(&f, asks);
        f.tree.answers = .{ .context = &page.reads, .reads = Reads.first };
        const passes = f.layout.passes;
        const document = TestTree.document;
        const inner: platform.LayoutNode = .{ .id = page.inner };
        const place: Rect = .{ .x = 1, .y = 2 };
        switch (read) {
            .rects => try expectRect(&f, page.inner, 0, 0, 100, 60),
            .extent => _ = f.layout.layoutBox(document, .{ .id = f.tree.at(page.box).parent }).?,
            .into => try testing.expectEqual(place, f.layout.mapRect(document, inner, place, .into).?),
            .out_of => try testing.expectEqual(place, f.layout.mapRect(document, inner, place, .out_of).?),
        }
        try expectStood(&f, &page.reads, passes);
    };
}

/// How far `node` is scrolled down, now and as the page is laid out anew.
fn expectScrolls(f: *Fixture, node: u64, height: f64) !void {
    try testing.expectEqual(height, f.layout.layoutBox(TestTree.document, .{ .id = node }).?.scroll_height);
    try f.expectWhole();
}

test "a box on a path in its container is where that has it in its column, whatever was read of it before it stood there (Motion Path 1; GitHub #2332)" {
    for ([_]bool{ false, true }) |on_line| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var columns = sized(200, 0);
        columns.height = .{};
        columns.column_count = 2;
        columns.column_gap = LayoutLength.fixed(0);
        columns.overflow_x, columns.overflow_y = .{ .hidden, .hidden };
        const container = try f.tree.element(body, "div", columns);
        var first = sized(50, 20);
        first.avoids_break = true;
        const before = try f.tree.element(container, "div", first);
        var whole = transformed(sized(50, 100));
        whole.avoids_break = true;
        if (on_line) whole.display = .{ .outer = .inline_, .inner = .flow_root };
        const box = try f.tree.element(container, "div", whole);
        f.tree.at(box).on_path = true;
        try f.start();
        for ([_]f64{ 20, 21, 22, 25, 20 }) |height| {
            f.tree.at(before).style.height = LayoutLength.fixed(height);
            f.mutated(before, .style);
            // The box is alone in the second column, and begins in the middle of the container.
            const own = f.layout.layoutBox(TestTree.document, .{ .id = container }).?;
            const at = try f.rect(box);
            try testing.expectEqual([2]f64{ 100, own.offset.height / 2 }, [2]f64{ at.x, at.y });
            try testing.expectEqual(at.y + at.height, own.scroll_height);
            try f.expectWhole();
        }
    }
}

test "a box on a path in what contains it, farther out than its parent, reaches out of that one as far as the path has it, when the parent alone goes elsewhere (Motion Path 1; GitHub #2332)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var holds = sized(200, 200);
    holds.position = .relative;
    const container = try f.tree.element(body, "div", holds);
    const before = try f.tree.element(container, "div", sized(50, 10));
    var scroller = sized(100, 100);
    scroller.overflow_x, scroller.overflow_y = .{ .hidden, .hidden };
    const parent = try f.tree.element(container, "div", scroller);
    const box = try f.tree.element(parent, "div", transformed(sized(50, 60)));
    f.tree.at(box).on_path = true;
    var placed = transformed(sized(50, 60));
    placed.position = .absolute;
    const out = try f.tree.element(parent, "div", placed);
    f.tree.at(out).on_path = true;
    try f.start();
    try expectRect(&f, box, 50, 60, 50, 60);
    try expectRect(&f, out, 100, 100, 50, 60);
    try expectScrolls(&f, parent, 110);
    for ([_]f64{ 30, 0, 45 }) |height| {
        f.tree.at(before).style.height = LayoutLength.fixed(height);
        f.mutated(before, .style);
        try expectRect(&f, box, 50, 50 + height, 50, 60);
        try expectRect(&f, out, 100, 100, 50, 60);
        try expectScrolls(&f, parent, 110);
        try expectScrolls(&f, container, 200);
    }
    // The container is another size, and nothing in it is.
    f.tree.at(container).style.height = LayoutLength.fixed(300);
    f.mutated(container, .style);
    try expectRect(&f, out, 100, 150, 50, 60);
    try expectScrolls(&f, container, 300);
}

test "a box on a path stands on a line among blocks: how far the unnamed block around it reaches hangs on the container's height, though neither is laid out for that (Motion Path 1; GitHub #2332)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var holds = sized(200, 0);
    holds.height = .{};
    holds.overflow_x, holds.overflow_y = .{ .hidden, .hidden };
    const container = try f.tree.element(body, "div", holds);
    var own = transformed(sized(50, 100));
    own.display = .{ .outer = .inline_, .inner = .flow_root };
    const box = try f.tree.element(container, "div", own);
    f.tree.at(box).on_path = true;
    const after = try f.tree.element(container, "div", sized(50, 20));
    try f.start();
    for ([_]f64{ 20, 40, 10, 90, 20 }) |height| {
        f.tree.at(after).style.height = LayoutLength.fixed(height);
        f.mutated(after, .style);
        const around = f.layout.layoutBox(TestTree.document, .{ .id = container }).?;
        try testing.expectEqual(around.offset.height / 2 + 100, around.scroll_height);
        try expectRect(&f, box, 100, around.offset.height / 2, 50, 100);
        try f.expectWhole();
    }
}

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

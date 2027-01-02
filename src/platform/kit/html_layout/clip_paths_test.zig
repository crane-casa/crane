//! Clip paths at a point (clip_paths.zig; GitHub #1339): which boxes the source is asked about, with which rectangles, and how often. What a browser has for
//! the same pages: tests/html/sel667_clip_path.js.

const std = @import("std");
const platform = @import("platform");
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

/// The nodes at a point, from the topmost.
fn expectAt(f: *Fixture, x: f64, y: f64, nodes: []const u64) !void {
    const hits = try f.layout.hitTest(TestTree.document, .{ .x = x, .y = y }, .all, testing.allocator);
    defer testing.allocator.free(hits);
    errdefer std.debug.print("at {d}, {d}: {any}\n", .{ x, y, hits });
    try testing.expectEqual(nodes.len, hits.len);
    for (nodes, hits) |node, hit| try testing.expectEqual(node, hit.id);
}

test "what a clip path cuts off of a box is not there, nor of what is in the box whatever holds that, and nothing is laid out for a path" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var clips = sized(100, 100);
    clips.clip_path = true;
    clips.stacks = true;
    const around = try f.tree.element(body, "div", clips);
    var out = sized(300, 300);
    out.position = .fixed;
    out.inset = @splat(LayoutLength.fixed(0));
    const fixed = try f.tree.element(around, "div", out);
    f.tree.at(around).clip = .{ .x = 10, .y = 20, .width = 30, .height = 40 };
    try f.start();
    const layout = &f.layout;
    const passes = layout.passes;
    try expectAt(&f, 15, 25, &.{ fixed, around, body, html });
    try expectAt(&f, 5, 25, &.{ body, html });
    try expectAt(&f, 15, 65, &.{ body, html });
    try expectAt(&f, 200, 200, &.{html});
    // Another path is told by nobody.
    f.tree.at(around).clip = .{ .x = 0, .y = 60, .width = 300, .height = 300 };
    try expectAt(&f, 15, 65, &.{ fixed, around, body, html });
    try expectAt(&f, 200, 200, &.{ fixed, html });
    try testing.expectEqual(passes, layout.passes);
    // None any more.
    f.tree.at(around).style.clip_path = false;
    f.restyled(around);
    try expectAt(&f, 5, 25, &.{ fixed, around, body, html });
}

test "the source has the boxes of the element that a path may be about, and is asked of a box with a path once in a hit" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var clips = sized(100, 60);
    clips.clip_path = true;
    clips.margin = .{ LayoutLength.fixed(1), LayoutLength.fixed(2), LayoutLength.fixed(3), LayoutLength.fixed(4) };
    clips.border = .{ 5, 6, 7, 8 };
    clips.padding = .{ LayoutLength.fixed(9), LayoutLength.fixed(10), LayoutLength.fixed(11), LayoutLength.fixed(12) };
    const around = try f.tree.element(body, "div", clips);
    const first = try f.tree.element(around, "div", sized(100, 30));
    const last = try f.tree.element(first, "div", sized(100, 30));
    for (0..20) |_| _ = try f.tree.element(body, "div", sized(100, 100));
    f.tree.at(around).clip = .{ .width = 300, .height = 300 };
    try f.start();
    try testing.expectEqual(@as(u64, 0), f.tree.clips_asked);
    try expectAt(&f, 50, 30, &.{ last, first, around, body, html });
    try testing.expectEqual(@as(u64, 1), f.tree.clips_asked);
    try testing.expectEqual(platform.ClipBoxes{
        .width = 136,
        .height = 92,
        .margin = .{ .x = -4, .y = -1, .width = 142, .height = 96 },
        .padding = .{ .x = 8, .y = 5, .width = 122, .height = 80 },
        .content = .{ .x = 20, .y = 14, .width = 100, .height = 60 },
    }, f.tree.clip_boxes);
    // Where nothing of it is, nobody is asked.
    try expectAt(&f, 50, 130, &.{ around + 3, body, html });
    try testing.expectEqual(@as(u64, 1), f.tree.clips_asked);
}

test "a path is about the whole of a box in several columns, and the point is as far down it as its column says (GitHub #2701)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var columns = sized(200, 60);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(20);
    columns.column_fill_auto = true;
    const around = try f.tree.element(body, "div", columns);
    var clips = test_tree.block();
    clips.height = LayoutLength.fixed(100);
    clips.clip_path = true;
    clips.stacks = true;
    const box = try f.tree.element(around, "div", clips);
    // 50 px at the end of the first column, and 20 px at the top of the second one.
    f.tree.at(box).clip = .{ .x = 0, .y = 10, .width = 90, .height = 70 };
    try f.start();
    try expectAt(&f, 50, 5, &.{ around, body, html });
    try expectAt(&f, 50, 55, &.{ box, around, body, html });
    try expectAt(&f, 160, 5, &.{ box, around, body, html });
    try expectAt(&f, 160, 15, &.{ box, around, body, html });
    try expectAt(&f, 160, 25, &.{ around, body, html });
}

//! Round corners at a point (corners.zig; GitHub #1199): which boxes the source is asked about, and how often. What a browser has for the same pages:
//! tests/html/sel667_corners.js.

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

fn round(radius: f64) platform.BoxCorners {
    return .{ .radii = @splat(.{ radius, radius }) };
}

/// The nodes at a point, from the topmost.
fn expectAt(f: *Fixture, x: f64, y: f64, nodes: []const u64) !void {
    const hits = try f.layout.hitTest(TestTree.document, .{ .x = x, .y = y }, .all, testing.allocator);
    defer testing.allocator.free(hits);
    errdefer std.debug.print("at {d}, {d}: {any}\n", .{ x, y, hits });
    try testing.expectEqual(nodes.len, hits.len);
    for (nodes, hits) |node, hit| try testing.expectEqual(node, hit.id);
}

test "a box is not there outside of its round corners, nor is what it clips, and nothing is laid out for a corner" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", sized(100, 100));
    const inner = try f.tree.element(around, "div", sized(100, 100));
    try f.start();
    try expectAt(&f, 5, 5, &.{ inner, around, body, html });
    const layout = &f.layout;
    const passes = layout.passes;
    // What is in a box that clips nothing is there.
    f.tree.at(around).corners = round(50);
    try expectAt(&f, 5, 5, &.{ inner, body, html });
    try expectAt(&f, 50, 50, &.{ inner, around, body, html });
    try testing.expectEqual(passes, layout.passes);
    f.tree.at(around).style.overflow_x = .hidden;
    f.tree.at(around).style.overflow_y = .hidden;
    f.restyled(around);
    try expectAt(&f, 5, 5, &.{ body, html });
    try expectAt(&f, 50, 50, &.{ inner, around, body, html });
    f.tree.at(around).corners = null;
    try expectAt(&f, 5, 5, &.{ inner, around, body, html });
}

test "each box at the point is asked for its corners once, and no other one" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var clips = sized(100, 100);
    clips.overflow_x = .hidden;
    clips.overflow_y = .hidden;
    const around = try f.tree.element(body, "div", clips);
    f.tree.at(around).corners = round(10);
    const first = try f.tree.element(around, "div", sized(100, 50));
    const last = try f.tree.element(first, "div", sized(100, 50));
    _ = try f.tree.text(last, "text");
    for (0..20) |_| _ = try f.tree.element(body, "div", sized(100, 100));
    try f.start();
    try testing.expectEqual(@as(u64, 0), f.tree.corners_asked);
    // The outer one in it, it - for itself, and for each of the three that it clips -, the body and the root. The inner one is there by its text, which
    // has no corner.
    try expectAt(&f, 5, 5, &.{ last, first, around, body, html });
    try testing.expectEqual(@as(u64, 4), f.tree.corners_asked);
}

test "the first piece of an inline box has the corners where the element begins, and the last one those where it ends" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var lines = sized(200, 100);
    lines.line_height = .{ .kind = .length, .value = 40 };
    const block = try f.tree.element(body, "div", lines);
    var style = test_tree.inlineBox();
    style.line_height = lines.line_height;
    style.padding = @splat(LayoutLength.fixed(10));
    const span = try f.tree.element(block, "span", style);
    f.tree.at(span).corners = round(8);
    _ = try f.tree.text(span, "one");
    _ = try f.tree.element(span, "br", test_tree.inlineBox());
    _ = try f.tree.text(span, "two");
    try f.start();
    // Two lines of 40 px, and 10 px letters: a piece is 10 px more on each side of its letters, and has room at the element's beginning and its end alone.
    for ([_]struct { f64, f64, bool }{
        .{ 0.5, 5.5, false },
        .{ 0.5, 34.5, false },
        .{ 39.5, 5.5, true },
        .{ 39.5, 34.5, true },
        .{ 0.5, 45.5, true },
        .{ 0.5, 74.5, true },
        .{ 39.5, 45.5, false },
        .{ 39.5, 74.5, false },
        // Where a curve ends the edge is straight.
        .{ 9, 5.5, true },
    }) |case| {
        const x, const y, const there = case;
        try expectAt(&f, x, y, if (there) &.{ span, block, body, html } else &.{ block, body, html });
    }
}

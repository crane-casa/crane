//! A layout pass whose source ran out of memory keeps no boxes (protocol 6.9
//! LayoutSource.passRanOutOfMemory; GitHub #635, [ruling lazy635-20]).
//!
//! Crane's source answers a read it could not make for lack of memory as if
//! the node had nothing: a style read that ran out answers "no style", and
//! the renderer gives that node no box. A pass made from such a read is not
//! the document's layout: kept, it answered every later read with the boxes
//! missing until the input moved again, because nothing it read had changed.
//! So a renderer asks the source before the pass ends and keeps none of a
//! pass that ran out: the document reads as having no boxes, and the next
//! read lays it out again whole. The Debug verification of an incremental
//! pass compares against a whole layout made in the same pass; when that
//! whole layout ran out, it is not the document's either, and the
//! comparison is skipped (it used to panic: an incremental tree with its
//! root box against a whole one whose root's style read ran out).

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");

const testing = std.testing;
const TestTree = test_tree.TestTree;
const LayoutNode = platform.LayoutNode;
const LayoutStyle = platform.LayoutStyle;

/// The test tree's source with the pass hooks, whose style read of `fail`
/// runs out of memory: it answers "no style" and marks the open pass, as
/// Crane's source does (dom.layout_source).
const Failing = struct {
    tree: TestTree,
    inner: platform.LayoutSource = undefined,
    /// The node whose style read runs out of memory; none when null.
    fail: ?u64 = null,
    /// Whether a read of the open pass ran out.
    ran_out: bool = false,
    /// Answer every reported node's style unchanged (LayoutSource.
    /// styleChanged false, GitHub #637): Debug re-reads it in full.
    unchanged: bool = false,
    depth: u32 = 0,

    fn source(self: *Failing) platform.LayoutSource {
        self.inner = self.tree.source();
        var s = self.inner;
        s.style = style;
        s.beginPass = begin;
        s.endPass = end;
        s.passRanOutOfMemory = ranOut;
        if (self.unchanged) s.styleChanged = styleUnchanged;
        return s;
    }

    fn styleUnchanged(context: ?*anyopaque, node: LayoutNode) callconv(.c) bool {
        _ = .{ context, node };
        return false;
    }

    fn of(context: ?*anyopaque) *Failing {
        const tree: *TestTree = @ptrCast(@alignCast(context.?));
        return @fieldParentPtr("tree", tree);
    }

    fn style(context: ?*anyopaque, node: LayoutNode, out: *LayoutStyle) callconv(.c) bool {
        const self = of(context);
        if (self.fail) |id| if (node.id == id) {
            self.ran_out = true;
            return false;
        };
        return self.inner.style(context, node, out);
    }

    fn begin(context: ?*anyopaque, document: LayoutNode) callconv(.c) void {
        _ = document;
        const self = of(context);
        self.depth += 1;
        self.ran_out = false;
    }

    fn end(context: ?*anyopaque, document: LayoutNode) callconv(.c) void {
        _ = document;
        const self = of(context);
        if (self.depth == 0) @panic("endPass with no pass begun");
        self.depth -= 1;
    }

    fn ranOut(context: ?*anyopaque, document: LayoutNode) callconv(.c) bool {
        _ = document;
        const self = of(context);
        if (self.depth == 0) @panic("passRanOutOfMemory asked outside a pass");
        return self.ran_out;
    }
};

fn box(layout: *root.Layout, node: u64) ?platform.BoxMetrics {
    return layout.layoutBox(TestTree.document, .{ .id = node });
}

test "a whole layout whose source ran out of memory in a style read keeps no boxes, and the next read lays the document out again" {
    var c: Failing = .{ .tree = try TestTree.init(testing.allocator) };
    defer c.tree.deinit();
    var layout: root.Layout = .init(testing.allocator);
    defer layout.deinit();
    const html, const body = try test_tree.page(&c.tree);
    const row = try c.tree.element(body, "div", test_tree.block());
    _ = try c.tree.text(row, "XX");
    layout.setSource(c.source());
    // The body's style read runs out: the pass is not the document's layout,
    // so none of it is kept - not even the root's box, whose read succeeded.
    c.fail = body;
    try testing.expect(box(&layout, html) == null);
    try testing.expect(box(&layout, row) == null);
    // Memory again, and nothing in the document moved: the next read lays it
    // out again rather than answering from the pass that ran out.
    c.fail = null;
    try testing.expect(box(&layout, html) != null);
    try testing.expect(box(&layout, body) != null);
    try testing.expect(box(&layout, row) != null);
}

test "an incremental layout whose source ran out of memory keeps no boxes, and the next read lays the document out again" {
    var c: Failing = .{ .tree = try TestTree.init(testing.allocator) };
    defer c.tree.deinit();
    var layout: root.Layout = .init(testing.allocator);
    defer layout.deinit();
    layout.verify_incremental = true;
    const html, const body = try test_tree.page(&c.tree);
    var rows: [12]u64 = undefined;
    for (&rows) |*row| {
        row.* = try c.tree.element(body, "div", test_tree.block());
        _ = try c.tree.text(row.*, "XX");
    }
    layout.setSource(c.source());
    try testing.expect(box(&layout, rows[5]) != null);
    // A reported restyle of row 5, whose style read then runs out: the
    // incremental pass keeps none of what it laid out.
    c.tree.touch();
    _ = layout.invalidate(TestTree.document, .{ .id = rows[5] }, .style, .none);
    c.fail = rows[5];
    try testing.expect(box(&layout, rows[5]) == null);
    try testing.expect(box(&layout, html) == null);
    // Memory again: laid out again, row 5 with its box.
    c.fail = null;
    try testing.expect(box(&layout, rows[5]) != null);
    try testing.expect(box(&layout, rows[11]) != null);
}

test "the Debug verification of an incremental layout skips its comparison when its own whole layout ran out of memory" {
    var c: Failing = .{ .tree = try TestTree.init(testing.allocator) };
    defer c.tree.deinit();
    var layout: root.Layout = .init(testing.allocator);
    defer layout.deinit();
    layout.verify_incremental = true;
    _, const body = try test_tree.page(&c.tree);
    var rows: [12]u64 = undefined;
    for (&rows) |*row| {
        row.* = try c.tree.element(body, "div", test_tree.block());
        _ = try c.tree.text(row.*, "XX");
    }
    layout.setSource(c.source());
    try testing.expect(box(&layout, rows[11]) != null);
    // A reported restyle of row 2; row 11's style read runs out. The
    // incremental pass reads row 2 alone; its verification's whole layout
    // reads every row, and row 11's read runs out there: that layout is not
    // the document's, so it is compared with nothing (it used to panic as a
    // difference), and the incremental tree - every read of which was made -
    // is kept.
    c.tree.touch();
    _ = layout.invalidate(TestTree.document, .{ .id = rows[2] }, .style, .none);
    c.fail = rows[11];
    const verifications = layout.verifications;
    try testing.expect(box(&layout, rows[2]) != null);
    try testing.expectEqual(verifications, layout.verifications);
    try testing.expect(box(&layout, rows[11]) != null);
    c.fail = null;
}

test "a node the source answers unchanged whose Debug re-read runs out of memory: no panic, no boxes kept, and the next read lays the document out again" {
    // The check is Debug's (incremental.zig verifyUnchanged).
    if (builtin.mode != .debug) return error.SkipZigTest;
    var c: Failing = .{ .tree = try TestTree.init(testing.allocator), .unchanged = true };
    defer c.tree.deinit();
    var layout: root.Layout = .init(testing.allocator);
    defer layout.deinit();
    layout.verify_incremental = true;
    const html, const body = try test_tree.page(&c.tree);
    var rows: [6]u64 = undefined;
    for (&rows) |*row| {
        row.* = try c.tree.element(body, "div", test_tree.block());
        _ = try c.tree.text(row.*, "XX");
    }
    layout.setSource(c.source());
    try testing.expect(box(&layout, rows[3]) != null);
    // A reported restyle the source answers unchanged: Debug's check reads
    // row 3 in full ([ruling lazy635-26]), and that read runs out of memory.
    // An empty re-read under out of memory proves nothing - no panic - and
    // the pass is failed whole.
    c.tree.touch();
    _ = layout.invalidate(TestTree.document, .{ .id = rows[3] }, .style, .none);
    c.fail = rows[3];
    try testing.expect(box(&layout, html) == null);
    try testing.expect(box(&layout, rows[3]) == null);
    // Memory again: laid out again, whole.
    c.fail = null;
    try testing.expect(box(&layout, rows[3]) != null);
    try testing.expect(box(&layout, rows[5]) != null);
}

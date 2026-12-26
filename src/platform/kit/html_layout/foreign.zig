//! What is in the foreignObject elements of a drawing (SVG 2 12.1; GitHub #1117): the content of each is laid out as in any block container, in the units of
//! the drawing, as wide and as high as the element says; and it is seen where the drawing has the element.
//!
//! A drawing is one box for the layout, an svg element's, and nothing in it has one but these: they are the svg element's own boxes here, whatever elements of
//! the drawing they are in (`Builder.foreignIn`). Each stands in the corner of the svg element's content box, and what takes it to its place is a matrix, as a
//! transform is (moved.zig). The drawing is the source's: which there are, how large and where (LayoutSource.foreignObjects). No report names a box of ours when
//! that changes, so each pass asks again (incremental.zig `readDrawings`), of a document that has any.
//!
//! Blink has a block in its layout tree for each (LayoutSVGForeignObject, a LayoutBlockFlow in the tree of SVG boxes, whose transforms are the drawing's), Gecko
//! a frame with a block frame in it (SVGForeignObjectFrame), WebKit a block as well (RenderSVGForeignObject). There the elements between it and the svg
//! element have boxes too.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const fragments = @import("fragments.zig");
const source_mod = @import("source.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const ForeignBox = platform.ForeignBox;

/// The boxes in drawing `index`, whose content box is `width` by `height`.
pub noinline fn layout(ctx: *block.Context, index: Index, width: f64, height: f64) Allocator.Error!void {
    const tree = ctx.tree;
    var list: List = .{ .found = try ctx.reader.foreignObjects(tree.get(index).node, .{ .width = width, .height = height }) };
    var it = tree.children(index);
    while (it.next()) |child| {
        // (One that is gone since the boxes were made is as large as nothing.)
        const size: [2]f64 = if (list.of(tree.get(child).node)) |found| .{ found.width, found.height } else .{ 0, 0 };
        (try tree.keepItem(ctx.allocator, child)).offered = .{ .width = size[0], .height = size[1], .definite = true };
        _ = try block.layoutBlockLevel(ctx, child, .{ .width = size[0], .height = size[1] }, .normal);
        const box = tree.get(child);
        box.x = 0;
        box.y = 0;
        box.margin = @splat(0);
    }
}

/// The foreignObject elements of one drawing, asked for in the order that they are in.
const List = struct {
    found: []const ForeignBox,
    next: usize = 0,

    fn of(self: *List, node: platform.LayoutNode) ?*const ForeignBox {
        for (0..self.found.len) |i| {
            const at = (self.next + i) % self.found.len;
            if (self.found[at].node.id != node.id) continue;
            self.next = at + 1;
            return &self.found[at];
        }
        return null;
    }
};

/// What a drawing's boxes are now, against what the source says.
pub const State = enum {
    /// The same elements, and as large.
    same,
    /// Another size of one.
    resized,
    /// Others, or in another order.
    others,
};

/// Whether nothing between svg element `svg` and foreignObject `node` of its drawing has a box.
/// An element that came from elsewhere has one where it was until the report of its leaving
/// is read, and what is in it would have a second box there: it comes to the drawing after
/// that, since every round of a pass asks the drawings.
pub fn isReached(tree: *const Tree, reader: source_mod.Reader, svg: platform.LayoutNode, node: platform.LayoutNode) bool {
    var at = reader.parent(node);
    while (at.id != 0 and at.id != svg.id) : (at = reader.parent(at)) if (tree.of(at) != null) return false;
    return true;
}

/// `State` of drawing `index`, as large as it was laid out last. `unreached`, where something
/// went elsewhere: whether one of its foreignObjects is in no drawing yet (`isReached`).
pub fn stateOf(tree: *const Tree, reader: source_mod.Reader, index: Index, unreached: ?*bool) Allocator.Error!State {
    const node = tree.get(index).node;
    const found = try reader.foreignObjects(node, sizeOf(tree, index));
    var out: State = .same;
    var it = tree.children(index);
    for (found) |*one| {
        if (unreached) |missed| if (!isReached(tree, reader, node, one.node)) {
            missed.* = true;
            continue;
        };
        const child = it.next() orelse return .others;
        if (tree.get(child).node.id != one.node.id) return .others;
        const item = tree.itemOf(child) orelse {
            out = .resized;
            continue;
        };
        if (item.offered.width != one.width or item.offered.height != one.height) out = .resized;
    }
    return if (it.next() == null) out else .others;
}

/// The content box of drawing `index`.
fn sizeOf(tree: *const Tree, index: Index) platform.Size {
    const content = fragments.contentOf(tree, index).content;
    return .{ .width = content.width, .height = content.height };
}

/// What takes each box in drawing `index` to its place in the content box of the drawing, to `keep`. Without memory for a long list it is asked for again.
pub noinline fn eachMatrix(tree: *const Tree, src: platform.LayoutSource, allocator: Allocator, index: Index, context: anytype, comptime keep: fn (@TypeOf(context), Index, platform.BoxTransforms) void) void {
    const ask = src.foreignObjects orelse return;
    const node = tree.get(index).node;
    const size = sizeOf(tree, index);
    var buffer: [32]ForeignBox = undefined;
    const count = ask(src.context, node, size, &buffer, buffer.len);
    const more = if (count > buffer.len) allocator.alloc(ForeignBox, count) catch return else null;
    defer if (more) |all| allocator.free(all);
    if (more) |all| _ = ask(src.context, node, size, all.ptr, count);
    var list: List = .{ .found = more orelse buffer[0..count] };
    var it = tree.children(index);
    while (it.next()) |child| {
        const found = list.of(tree.get(child).node) orelse continue;
        const m = &found.matrix;
        keep(context, child, .{ .own = .{ m.a, m.b, 0, 0, m.c, m.d, 0, 0, 0, 0, 1, 0, m.e, m.f, 0, 1 } });
    }
}

//! The scroll positions of the elements that are scroll containers (CSSOM
//! View 1; CSS Overflow 3 3.1; GitHub #640): what a position moves, and the
//! boxes that clip what is in them.
//!
//! A layout does not know them: a box is where it is with nothing scrolled,
//! and a read takes off what the scroll containers around it are scrolled by.
//! A scroll lays nothing out so, as in the three browsers (Blink's paint
//! property tree, Gecko's ScrollContainerFrame, WebKit's
//! ScrollableArea), and a page with nothing scrolled asks for no more than it
//! did.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");

const Index = box_tree.Index;
const Tree = box_tree.Tree;
pub const Edges = fragments.Edges;

/// By node: those that are not at their origin.
pub const Positions = std.AutoArrayHashMapUnmanaged(u64, platform.Point);

/// How far `index`'s box is from its place in the layout: what the scroll
/// containers in its containing block chain are scrolled by.
pub fn moved(tree: *const Tree, positions: *const Positions, index: Index) platform.Point {
    var sum: platform.Point = .{};
    var at = tree.scrolledIn(index);
    while (at != box_tree.none) : (at = tree.scrolledIn(at)) {
        const own = positionOf(tree, positions, at);
        sum.x += own.x;
        sum.y += own.y;
    }
    return sum;
}

/// The scroll position of `index`'s box: the origin for one that is no scroll
/// container, though its node may have had another while it was one.
pub fn positionOf(tree: *const Tree, positions: *const Positions, index: Index) platform.Point {
    if (!fragments.hasScrollPosition(tree, index)) return .{};
    return positions.get(tree.get(index).node.id) orelse .{};
}

/// `point` within the scrolling area of `index`'s box, a scroll container
/// (CSSOM View 1 "scroll an element" steps 2-3): to the left of the origin where
/// it is right-to-left, and up from it where it is a flex container that begins at
/// its bottom (`fragments.scrollsTo`).
pub fn clamped(tree: *Tree, index: Index, point: platform.Point) platform.Point {
    const width, const height, const client = fragments.scrollingArea(tree, index);
    const max_x = @max(0, width - client.width);
    const max_y = @max(0, height - client.height);
    const from_right, const from_below = if (tree.has_turned) fragments.beginsAtEnd(tree, index, .{}) else [2]bool{ fragments.scrollsTo(.left, tree, index), fragments.scrollsTo(.up, tree, index) };
    const min_x = if (from_right) 0 - max_x else 0;
    const min_y = if (from_below) 0 - max_y else 0;
    return .{ .x = std.math.clamp(point.x, min_x, min_x + max_x), .y = std.math.clamp(point.y, min_y, min_y + max_y) };
}

/// Where a box shows what is in it, from its border box's origin: without end
/// on an axis on which it clips nothing.
pub const Shows = struct { edges: Edges, scroll_container: bool };

/// What `index`'s box, as large as `size`, shows of the boxes it is around: a scroll
/// container what is in its padding box, one with `overflow: clip` or paint
/// containment what is within its overflow clip edge. Null for a box that clips
/// nothing. Its used overflow decides: the root's and a body's that is the
/// viewport's (CSS Overflow 3 3.1.4) are visible, and clip nothing (GitHub #788).
pub fn shows(tree: *const Tree, index: Index, size: platform.Size) ?Shows {
    const box = tree.get(index);
    if (fragments.letsAllOut(box.style) or !fragments.takesOverflow(box)) return null;
    const end = std.math.inf(f64);
    var out: Shows = .{ .edges = .{ .left = -end, .top = -end, .right = end, .bottom = end }, .scroll_container = fragments.isScrollContainer(tree, index) };
    if (out.scroll_container) {
        const top, const right, const bottom, const left = box.border();
        out.edges = .{ .left = left, .top = top + tree.legendRoom(index), .right = size.width - right, .bottom = size.height - bottom };
    }
    const clips_x, const clips_y = fragments.clipsAt(tree, index);
    if (!out.scroll_container and !clips_x and !clips_y) return null;
    if (clips_x or clips_y) {
        const edge = fragments.clipEdge(tree, index, size);
        if (clips_x) out.edges = .{ .left = @max(out.edges.left, edge.left), .top = out.edges.top, .right = @min(out.edges.right, edge.right), .bottom = out.edges.bottom };
        if (clips_y) out.edges = .{ .left = out.edges.left, .top = @max(out.edges.top, edge.top), .right = out.edges.right, .bottom = @min(out.edges.bottom, edge.bottom) };
    }
    return out;
}

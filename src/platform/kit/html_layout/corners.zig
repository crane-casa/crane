//! What the round corners of a box leave of it at a point (CSS Borders 4 3; GitHub #1199).
//!
//! 3.1: what clips "painting or event handling to the border, padding, or content edge must clip to their respective curves": a box is where its border's
//! edge is, and what it clips is seen as far as the curve of its padding's edge, or of its overflow clip edge. A layout knows no corner. A hit asks the
//! source (LayoutSource.corners) for those of each box that is at the point, and of each that clips one, once.
//!
//! Blink tests the pixel at a point against such a curve (BoxFragmentPainter::HitTestClippedOutByBorder), Gecko the point (RoundedBorderIntersectsRect),
//! as here.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const scroll_mod = @import("scroll.zig");
const Turn = @import("turn.zig").Turn;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const BoxCorners = platform.BoxCorners;

/// The corners of a tree's boxes, for the reads of one moment.
pub const Corners = struct {
    tree: *const Tree,
    allocator: Allocator,
    /// By box, what the source said of those that were asked for: null of one that has none.
    known: std.AutoArrayHashMapUnmanaged(Index, ?BoxCorners) = .empty,

    pub fn deinit(self: *Corners) void {
        self.known.deinit(self.allocator);
    }

    /// Whether the point `x` and `y` from the corner of `index`'s border box is outside of the box's curve.
    pub fn cutOff(self: *Corners, index: Index, x: f64, y: f64) bool {
        // (One in several columns has its corners where the first of its pieces begins and the last one ends, and is as high as all of them there: CSS
        // Fragmentation 3 5.4, `box-decoration-break: slice`.)
        const size = self.tree.sizeOf(index);
        const own = self.of(index, size.width, size.height) orelse return false;
        return isOutside(&own, size.width, size.height, x, y);
    }

    /// `cutOff` of piece `piece` of an inline box, from the corner of that: the first one has the corners where the element begins and the last one those
    /// where it ends, of a box as long as all of them (CSS Fragmentation 3 5.4, `box-decoration-break: slice`).
    pub fn cutOffPiece(self: *Corners, index: Index, piece: usize, x: f64, y: f64) bool {
        const pieces = self.tree.fragmentsOf(self.tree.get(index));
        const rect = pieces[piece];
        var length: f64 = 0;
        for (pieces) |other| length += other.width;
        var own = self.of(index, length, rect.height) orelse return false;
        if (piece != 0) own.radii[top_left], own.radii[bottom_left] = .{ .{ 0, 0 }, .{ 0, 0 } };
        if (piece + 1 != pieces.len) own.radii[top_right], own.radii[bottom_right] = .{ .{ 0, 0 }, .{ 0, 0 } };
        return isOutside(&own, rect.width, rect.height, x, y);
    }

    /// Whether what box `index` shows of the boxes in it, `shown`, is cut off by a curve at the point `x` and `y` from the corner of its border box. A box
    /// that clips on one axis alone has no curve there ("when overflow on both axes is not visible", 3.1).
    pub fn cutOffInside(self: *Corners, index: Index, shown: scroll_mod.Shows, x: f64, y: f64) bool {
        const edges = shown.edges;
        if (!std.math.isFinite(edges.right - edges.left) or !std.math.isFinite(edges.bottom - edges.top)) return false;
        return self.cutOffAt(index, edges, x, y);
    }

    /// The corners of what box `index` shows of the boxes in it; null where they are right angles.
    pub fn inside(self: *Corners, index: Index, shown: scroll_mod.Shows) ?BoxCorners {
        const edges = shown.edges;
        if (!std.math.isFinite(edges.right - edges.left) or !std.math.isFinite(edges.bottom - edges.top)) return null;
        return self.insideOf(index, edges);
    }

    fn insideOf(self: *Corners, index: Index, edges: scroll_mod.Edges) ?BoxCorners {
        const size = self.tree.sizeOf(index);
        var own = self.of(index, size.width, size.height) orelse return null;
        const sides = [2]f64{ edges.left, size.width - edges.right };
        const ends = [2]f64{ edges.top, size.height - edges.bottom };
        for (&own.radii, 0..) |*radius, corner| {
            const across = sides[@intFromBool(corner == top_right or corner == bottom_right)];
            const down = ends[@intFromBool(corner == bottom_right or corner == bottom_left)];
            radius.* = insetBy(radius.*, .{ size.width, size.height }, .{ across, down });
        }
        return own;
    }

    /// Whether the point, which is within `edges` of box `index`, all of them from the corner of its border box, is outside of their curve.
    pub fn cutOffAt(self: *Corners, index: Index, edges: scroll_mod.Edges, x: f64, y: f64) bool {
        const own = self.insideOf(index, edges) orelse return false;
        return isOutside(&own, edges.right - edges.left, edges.bottom - edges.top, x - edges.left, y - edges.top);
    }

    /// Those of its border box, which is so large.
    pub fn ofBox(self: *Corners, index: Index, width: f64, height: f64) ?BoxCorners {
        return self.of(index, width, height);
    }

    fn of(self: *Corners, index: Index, width: f64, height: f64) ?BoxCorners {
        if (self.known.get(index)) |known| return known;
        const answer: ?BoxCorners = answer: {
            const node = self.tree.get(index).node;
            const moves = self.tree.moves orelse break :answer null;
            const source = moves.source orelse break :answer null;
            const ask = source.corners orelse break :answer null;
            // (An anonymous box is no element, and has none.)
            if (node.id == 0) break :answer null;
            var out: BoxCorners = .{};
            const outer = moves.ask();
            defer moves.asking = outer;
            const space = self.tree.spaceOf(index);
            const size = space.size(.{ .width = width, .height = height });
            if (!ask(source.context, node, size.width, size.height, &out)) break :answer null;
            break :answer if (space.isNone()) out else turned(&out, space);
        };
        // (Out of memory: it is asked for again.)
        self.known.put(self.allocator, index, answer) catch {};
        return answer;
    }
};

/// The corners of a box that has `on_page` there, as its space sees them that lies so.
pub fn turned(on_page: *const BoxCorners, space: Turn) BoxCorners {
    var out = on_page.*;
    // Each is between two sides, the one before it around the box and the one after it: the first between the left and the top one.
    for (&out.radii, &out.shapes, 0..) |*radius, *shape, corner| {
        const one = space.side((corner + 3) % 4);
        const other = space.side(corner);
        const there: usize = if ((one + 1) % 4 == other) other else one;
        const own = on_page.radii[there];
        radius.* = if (space.crosses) .{ own[1], own[0] } else own;
        shape.* = on_page.shapes[there];
    }
    return out;
}

const top_left = 0;
const top_right = 1;
const bottom_right = 2;
const bottom_left = 3;

/// The radius of an edge that is `inset` from the border's, one of a box of `size`: as much less, or none; and as much more farther out, but a small one
/// less than that, or it "appears to be disproportionally round" ("outset-adjusted border radius", 3).
///
/// APPROXIMATION: of a corner that is no ellipse the inner edge is one of the same shape (3.9.4.2 has a border of one thickness there).
fn insetBy(radius: [2]f64, size: [2]f64, inset: [2]f64) [2]f64 {
    // "If startRadius or endRadius is zero, then return an empty path."
    if (radius[0] <= 0 or radius[1] <= 0) return .{ 0, 0 };
    // 1. "Let coverage be 2 * min(radius's width / edge's width, radius's height / edge's height)."
    const coverage = 2 * @min(radius[0] / size[0], radius[1] / size[1]);
    var out: [2]f64 = undefined;
    for (radius, inset, &out) |r, in, *adjusted| {
        // "Adjusted radius dimension": 1. "If radius is greater than outset, or if coverage is greater than 1, then return radius + outset."
        // 2. "Let ratio be radius / outset." 3. "Return radius + outset * (1 - (1 - ratio)^3 * (1 - coverage^3))."
        const less = 1 - r / -in;
        adjusted.* = if (r > -in or coverage > 1) @max(0, r - in) else r - in * (1 - less * less * less * (1 - coverage * coverage * coverage));
    }
    return out;
}

/// Whether the point `x` and `y` from the corner of an edge that is `width` by `height`, and that it is in, is outside of the edge's curve.
fn isOutside(corners: *const BoxCorners, width: f64, height: f64, x: f64, y: f64) bool {
    for (corners.radii, corners.shapes, 0..) |radius, shape, corner| {
        if (radius[0] <= 0 or radius[1] <= 0) continue;
        const across = if (corner == top_left or corner == bottom_left) x else width - x;
        const down = if (corner == top_left or corner == top_right) y else height - y;
        if (across < radius[0] and down < radius[1] and !isWithin(shape, 1 - across / radius[0], 1 - down / radius[1])) return true;
    }
    return false;
}

/// Whether a point of a corner is within its curve: `u` and `v` are 0 where the curve ends and 1 at the edges that it goes between.
fn isWithin(shape: f64, u: f64, v: f64) bool {
    if (shape == 1) return u * u + v * v <= 1;
    if (std.math.isInf(shape)) return shape > 0;
    // 3.9.4.2: "Let n be 2^abs(K)": x^n + y^n = 1 around the center of the corner, or around the corner itself below zero. (Between -1 and 0 the text
    // has a parabola that goes through the same ends.)
    const n = std.math.pow(f64, 2, @abs(shape));
    return if (shape >= 0) std.math.pow(f64, u, n) + std.math.pow(f64, v, n) <= 1 else std.math.pow(f64, 1 - u, n) + std.math.pow(f64, 1 - v, n) >= 1;
}

const testing = std.testing;

test "a point in a corner of each shape" {
    // Half a quarter of an ellipse is at 0.707 of it.
    for ([_]struct { f64, f64, f64 }{
        // The superellipse parameter, the last place on the diagonal that is within, and the first that is not.
        .{ 1, 0.70, 0.71 },
        .{ 2, 0.84, 0.85 },
        .{ 0, 0.50, 0.51 },
        .{ -1, 0.29, 0.30 },
        .{ std.math.inf(f64), 1, 2 },
        .{ -std.math.inf(f64), -1, 0 },
    }) |case| {
        const shape, const within, const outside = case;
        errdefer std.debug.print("{d}\n", .{shape});
        if (within >= 0) try testing.expect(isWithin(shape, within, within));
        if (outside <= 1) try testing.expect(!isWithin(shape, outside, outside));
    }
}

test "the radius of an edge in the border's edge and of one around it" {
    try testing.expectEqual([2]f64{ 20, 25 }, insetBy(.{ 30, 30 }, .{ 100, 100 }, .{ 10, 5 }));
    try testing.expectEqual([2]f64{ 0, 25 }, insetBy(.{ 30, 30 }, .{ 100, 100 }, .{ 40, 5 }));
    try testing.expectEqual([2]f64{ 0, 0 }, insetBy(.{ 0, 30 }, .{ 100, 100 }, .{ -40, -40 }));
    // Farther out than it is itself: by less than that. Of a circle by all of it.
    try testing.expectEqual([2]f64{ 40, 40 }, insetBy(.{ 30, 30 }, .{ 100, 100 }, .{ -10, -10 }));
    const small = insetBy(.{ 10, 10 }, .{ 100, 100 }, .{ -30, -30 });
    try testing.expectApproxEqAbs(31.182, small[0], 0.001);
    try testing.expectEqual([2]f64{ 100, 100 }, insetBy(.{ 40, 40 }, .{ 70, 70 }, .{ -60, -60 }));
    // Both edges are the border's.
    try testing.expectEqual([2]f64{ 30, 30 }, insetBy(.{ 30, 30 }, .{ 100, 100 }, .{ 0, 0 }));
}

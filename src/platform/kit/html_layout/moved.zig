//! Where boxes are seen (CSS Transforms 1 and 2; GitHub #513).
//!
//! A layout has every box where the flow puts it: a transform moves what is
//! seen of a box, with all that is in it, and nothing that is laid out (CSS
//! Transforms 1 3). So the layout knows no matrix. Who asks where a box is
//! seen - for a client rectangle, for what is at a point, for how far a box is
//! scrolled - asks here, and the matrices are the source's (LayoutSource.
//! transform), kept until a box has another size or the source says that one is
//! another (`Moves`).
//!
//! THE PLANE. All that a layout says is in one plane, the viewport's with
//! nothing transformed: a box's place less what is scrolled (`Frame.
//! scrolledBy`). A box's own matrix is about the corner that it has in that
//! plane, and what is in the box is seen through its matrix and those of the
//! boxes around it, whatever is scrolled between them (`Matrices.of`). So
//! nothing here asks what holds what: a transformed box holds all that is in it
//! (`Box.holdsFixed`), but for one in the top layer.
//!
//! IN SPACE. A box is drawn flat on the one it is in, unless that one says that
//! what is in it is in its space (`preserve-3d`; CSS Transforms 2 4). What is
//! nearer there is above what is farther, whatever is painted last (`Place`).
//!
//! Blink keeps such matrices in its property trees and maps rectangles through
//! them (GeometryMapper); Gecko and WebKit walk the frames or renderers, one
//! matrix after another, as here (nsLayoutUtils::GetTransformToAncestor,
//! RenderGeometryMap). A page of Crane's asks for the rectangle of one box at a
//! time and has few transformed ones around it.

const std = @import("std");
const dropping = @import("dropping");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const hot = @import("invariant").hot;
const foreign = @import("foreign.zig");
const fragments = @import("fragments.zig");
const style_mod = @import("style.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Point = platform.Point;
const Rect = platform.Rect;

/// Column by column (platform.BoxTransforms).
const Matrix = [16]f64;
const in_place = platform.BoxTransforms.in_place;

/// The matrices of a tree's transformed boxes, as they are asked for.
pub const Moves = struct {
    /// Who says them, and what keeps them; null in a tree that was not laid out.
    source: ?platform.LayoutSource = null,
    allocator: ?Allocator = null,
    /// By box: what the source said of it. One that is not here is asked for
    /// again - out of memory, each time.
    kept: std.AutoArrayHashMapUnmanaged(Index, platform.BoxTransforms) = .empty,
    /// Those of them whose matrix hangs on what contains them (`BoxTransforms.of_holder`), kept or not: some box around has an extent that was made with it.
    placed: std.AutoArrayHashMapUnmanaged(Index, void) = .empty,
    /// One of these could not be noted.
    lost_placed: bool = false,
    /// The source is asked something about one of the boxes right now (`ask`).
    asking: bool = false,
    /// How large the viewport is that the boxes were laid out in.
    viewport: platform.Size = .{},
    /// It said then that a transform is another one, or of an element with no box
    /// of its own: nothing here and no extent stands, and the next read begins
    /// anew (Layout.frameOf).
    stale: bool = false,
    /// A pass is running: what is asked now is not kept, for the box may have another size when that is through (a box is placed by where its anchor is seen
    /// while others are to be laid out still; anchors.zig).
    in_pass: bool = false,

    pub fn deinit(self: *Moves, allocator: Allocator) void {
        self.kept.deinit(allocator);
        self.placed.deinit(allocator);
    }

    /// From here until `asking` is what this answers, the source is asked something about a box that somebody is reading or that a point is looked for in: what
    /// moves it, how round its corners are, what its clip path leaves. Crane's reads a style for that, which a page may have made stale, and one that depends
    /// on how large a size container is wants a layout first (dom.style.engine `readUnsized`). It has this one as it stands: another pass would free the boxes
    /// and the painting order under the read that asks (`Layout.ensure`; GitHub #1646). What the read found changed is laid out by the next one.
    ///
    /// The engines read no style there: each has the styles and the layout made current first, and then reads what its boxes have (Blink's LayoutView::HitTest,
    /// whose own comment names the danger; Gecko's QueryNodesFromRect, DocumentOrShadowRoot.cpp; WebKit's nodesFromPoint, TreeScope.cpp).
    pub fn ask(self: *Moves) bool {
        defer self.asking = true;
        return self.asking;
    }

    /// The boxes were laid out again: they may be larger, and others.
    pub fn clear(self: *Moves) void {
        self.kept.clearRetainingCapacity();
        self.stale = false;
    }

    /// The source says that `index`'s are others now, or the box has another size: in the columns that it stands in (columns.zig).
    pub fn forget(self: *Moves, index: Index) void {
        _ = self.kept.swapRemove(index);
    }

    /// Boxes of `tree` stand elsewhere, or are to, or another size is one of theirs. Where a path has a box is of its container (Motion Path 1), which may be farther out than its parent: nothing in the
    /// parent is another then, nor is the box laid out. So the matrices of these are asked for again, and how far the boxes around them reach is looked at again (GitHub #2332).
    pub fn forgetPlaced(self: *Moves, tree: *Tree) void {
        if (self.lost_placed) {
            @branchHint(.cold);
            self.lost_placed = false;
            dropping.all(&self.kept);
            tree.outdateOverflow();
        }
        if (self.placed.count() == 0) return;
        for (self.placed.keys()) |index| {
            self.forget(index);
            // (One that is gone took the extents of those around it along.)
            if (!tree.get(index).flags.free) tree.invalidateOverflow(index);
        }
        dropping.all(&self.placed);
    }

    fn notePlaced(self: *Moves, index: Index) void {
        const allocator = self.allocator orelse return;
        self.placed.put(allocator, index, {}) catch {
            self.lost_placed = true;
        };
    }

    fn keep(self: *Moves, index: Index, both: platform.BoxTransforms) void {
        if (self.in_pass) return;
        const allocator = self.allocator orelse return;
        self.kept.put(allocator, index, both) catch {};
    }
};

/// What a box is seen through, for the reads of one moment.
pub const Matrices = struct {
    tree: *const Tree,
    frame: fragments.Frame,
    /// For who paints a page with captured elements: what is captured is flat, and in nobody's space (CSS View Transitions 1 4), for its picture is shown somewhere else. (Where a box is, for a script, is
    /// what the page says.) One bit, for all boxes of all other pages: this is asked of each box and of each one around it.
    has_apart: bool = false,

    /// Whether what is in box `index` is in one space with it.
    pub fn joins(self: Matrices, index: Index) callconv(hot) bool {
        return self.tree.get(index).style.preserves_3d and !self.isApart(index);
    }

    fn isApart(self: Matrices, index: Index) callconv(hot) bool {
        return self.has_apart and self.tree.captured_boxes.contains(index);
    }

    /// The matrix that takes the plane of `index`'s box to the viewport; null
    /// where neither it nor a box around it is transformed.
    fn of(self: Matrices, index: Index) ?Matrix {
        return self.upTo(index, .viewport);
    }

    /// `of`, or as far as the box that what `index` is in the space of is drawn
    /// flat on.
    pub fn upTo(self: Matrices, index: Index, end: enum { viewport, flat }) ?Matrix {
        var sum: ?Matrix = null;
        var at = index;
        while (true) {
            const box = self.tree.get(at);
            if (self.around(at, .own)) |own| sum = if (sum) |inner| multiply(&own, &inner) else own;
            // What is in the top layer is seen from the viewport alone.
            if (box.isTopLayer() or box.parent == box_tree.none) return sum;
            at = box.parent;
            const outer = self.tree.get(at);
            // An anonymous box is no element: what is in it is in the space that
            // it is in itself.
            if (outer.node.id == 0) continue;
            if (sum) |inner| if (self.around(at, .contents)) |seen_through| {
                sum = multiply(&seen_through, &inner);
            };
            if (self.joins(at)) continue;
            if (end == .flat) return sum;
            if (sum) |*inner| flatten(inner);
        }
    }

    /// What piece `n` of box `index` is seen through, which is in several columns: a matrix about that piece, as large as that is (`reachOfPieces`), with the perspective of the box around
    /// it. (What is in one space with those around it is so in one piece alone.)
    pub fn ofPiece(self: Matrices, index: Index, n: usize) ?Matrix {
        if (!self.tree.get(index).isTransformed()) return null;
        const pieces = self.tree.piecesOf(index) orelse return null;
        const piece = pieces[n];
        const size: platform.Size = .{ .width = piece.width, .height = piece.height };
        const both = ask(self.tree, index, size) orelse return null;
        const at = self.tree.cornerOf(index).at(piece.x, piece.y).scrolled(self.frame.scrolledBy(self.tree, index)).rect(.{ .width = size.width, .height = size.height });
        const own = about(&both.own, at.x, at.y);
        var outer = self.tree.get(index).parent;
        while (outer != box_tree.none and self.tree.get(outer).node.id == 0) outer = self.tree.get(outer).parent;
        if (outer == box_tree.none) return own;
        return if (self.around(outer, .contents)) |seen_through| multiply(&seen_through, &own) else own;
    }

    pub const Which = enum { own, contents };

    /// One of the two matrices of `index`'s box, about its corner in the plane;
    /// null where the box has none.
    pub fn around(self: Matrices, index: Index, which: Which) ?Matrix {
        const both = transformsOf(self.tree, index) orelse return null;
        const matrix = switch (which) {
            .own => &both.own,
            .contents => &both.contents,
        };
        if (std.mem.eql(f64, matrix, &in_place)) return null;
        const first = beginning(self.tree, index);
        const box = self.tree.get(index);
        const at = self.tree.cornerOf(index).at(first.x, first.y).scrolled(self.frame.scrolledBy(self.tree, index)).rect(.{ .width = box.width, .height = box.height });
        return about(matrix, at.x, at.y);
    }

    /// Whether box `index` shows its back, with `backface-visibility: hidden`
    /// (CSS Transforms 2 5): the plane that it is drawn flat on sees it from
    /// behind.
    pub fn isTurnedAway(self: Matrices, index: Index) bool {
        const box = self.tree.get(index);
        if (!box.style.hides_back or !box.isTransformable()) return false;
        const matrix = self.upTo(index, .flat) orelse return false;
        // Its front's direction after the matrix, by the one entry of the
        // inverse that says it (Blink: gfx::Transform::IsBackFaceVisible).
        return determinantOf3(&seenOf(&matrix)) * determinantOf4(&matrix) < 0;
    }

    /// Whether the matrix of box `index` itself has no inverse, as that of `scale(0)`.
    pub fn isFlattened(self: Matrices, index: Index) bool {
        if (!self.tree.get(index).style.transformed) return false;
        const matrix = self.around(index, .own) orelse return false;
        return @abs(determinantOf4(&matrix)) < 1e-20;
    }

    /// `rect`, in the plane of `index`'s box, where it is seen: the smallest
    /// rectangle around its four corners.
    pub fn seen(self: Matrices, index: Index, rect: Rect) Rect {
        if (!self.tree.any_moved) return rect;
        const matrix = self.of(index) orelse return rect;
        return boundsOf(&matrix, rect);
    }

    /// `seen` of what `index`'s box shows of what is in it (scroll.shows), which has
    /// no end on an axis that it clips nothing on: past `farthest`, none has.
    pub fn seenEdges(self: Matrices, index: Index, edges: fragments.Edges) fragments.Edges {
        if (!self.tree.any_moved) return edges;
        const matrix = self.of(index) orelse return edges;
        const left = @max(edges.left, -farthest);
        const top = @max(edges.top, -farthest);
        const rect = boundsOf(&matrix, .{ .x = left, .y = top, .width = @min(edges.right, farthest) - left, .height = @min(edges.bottom, farthest) - top });
        const end = std.math.inf(f64);
        var out: fragments.Edges = .{ .left = rect.x, .top = rect.y, .right = rect.x + rect.width, .bottom = rect.y + rect.height };
        for ([_]*f64{ &out.left, &out.top }) |side| {
            if (side.* <= -farthest / 16) side.* = -end;
        }
        for ([_]*f64{ &out.right, &out.bottom }) |side| {
            if (side.* >= farthest / 16) side.* = end;
        }
        return out;
    }

    /// `point` of the viewport in the plane of `index`'s box; null for a box that
    /// no point of the viewport is on: it is seen from its edge, or has no size
    /// left.
    pub fn under(self: Matrices, index: Index, point: Point) ?Point {
        if (!self.tree.any_moved) return point;
        const matrix = self.of(index) orelse return point;
        return pointUnder(&matrix, point);
    }

    /// `under` of the corners of `rect`: the smallest rectangle around them.
    pub fn rectUnder(self: Matrices, index: Index, rect: Rect) ?Rect {
        if (!self.tree.any_moved) return rect;
        const matrix = self.of(index) orelse return rect;
        return boundsUnder(&matrix, rect);
    }

    fn boundsUnder(matrix: *const Matrix, rect: Rect) ?Rect {
        const from = pointUnder(matrix, .{ .x = rect.x, .y = rect.y }) orelse return null;
        var all: [4]f64 = .{ from.x, from.y, from.x, from.y };
        for ([_][2]f64{ .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |at| {
            const corner = pointUnder(matrix, .{ .x = rect.x + at[0] * rect.width, .y = rect.y + at[1] * rect.height }) orelse return null;
            all = .{ @min(all[0], corner.x), @min(all[1], corner.y), @max(all[2], corner.x), @max(all[3], corner.y) };
        }
        return .{ .x = all[0], .y = all[1], .width = all[2] - all[0], .height = all[3] - all[1] };
    }

    /// Where a point of the viewport is, for one box.
    pub const Place = struct {
        /// In the box's plane. NaN, which is in no rectangle, for one that the point
        /// is not on, or that shows its back.
        point: Point,
        /// The pixel that begins at the point, there: the smallest rectangle around it.
        pixel: Rect,
        /// The box whose space it is in: a box with `preserve-3d` that is in no other's
        /// is in its own, and so is what is in it, each on its plane; `none` for any
        /// other.
        space: Index = box_tree.none,
        /// How near that plane is there.
        depth: f64 = 0,
        /// What its space is drawn flat on shows nothing at the point.
        gone: bool = false,

        /// Whether it is nearer than `other` in one space with it. (Two that are on
        /// one plane but for the last digits are painted as they come.)
        pub fn isAbove(self: *const Place, other: *const Place) bool {
            return self.space != box_tree.none and self.space == other.space and self.depth > other.depth + 1e-6;
        }
    };

    /// Where a point of the viewport is for box `index`, which is in one for which it is at `outer`.
    pub fn placeIn(self: Matrices, index: Index, point: Point, outer: *const Place) Place {
        const box = self.tree.get(index);
        const top_layer = box.isTopLayer();
        const in_space = !top_layer and self.isInSpace(index);
        // A box goes with the one that it is drawn flat on.
        const gone = if (top_layer) false else if (in_space) outer.gone else std.math.isNan(outer.point.x);
        const own: ?Seen = if (gone or self.isTurnedAway(index)) null else if (top_layer or in_space or box.isTransformed()) self.placeUnder(index, point) else .{ outer.point, outer.pixel };
        const seen_at, const pixel = own orelse Seen{ nowhere, .{ .x = nowhere.x, .y = nowhere.y } };
        var place: Place = .{ .point = seen_at, .pixel = pixel, .gone = gone };
        if (in_space or (box.style.preserves_3d and box.isTransformable())) {
            place.space = if (in_space) outer.space else index;
            place.depth = self.depthOf(index, place.point);
        } else if (!top_layer) {
            // What is drawn flat on a box is where that is.
            place.space = outer.space;
            place.depth = outer.depth;
        }
        return place;
    }

    /// Whether `placeIn` may have another answer for `index` than for the box that it is in, whatever the point is.
    pub fn hasPlaceOfItsOwn(self: Matrices, index: Index) bool {
        const box = self.tree.get(index);
        return box.isTopLayer() or box.isTransformed() or (box.isTransformable() and (box.style.preserves_3d or box.style.hides_back)) or self.isInSpace(index);
    }

    const nowhere: Point = .{ .x = std.math.nan(f64), .y = std.math.nan(f64) };

    const Seen = struct { Point, Rect };

    fn placeUnder(self: Matrices, index: Index, point: Point) ?Seen {
        const matrix = self.of(index) orelse return .{ point, pixelAt(point) };
        const at = pointUnder(&matrix, point) orelse return null;
        // (A corner of it may be behind the eye.)
        return .{ at, boundsUnder(&matrix, pixelAt(point)) orelse .{ .x = at.x, .y = at.y } };
    }

    /// Whether `index`'s box is one of its own in the space of the box around it.
    pub fn isInSpace(self: Matrices, index: Index) callconv(hot) bool {
        if (!self.tree.get(index).isTransformable()) return false;
        var parent = self.tree.get(index).parent;
        while (parent != box_tree.none and self.tree.get(parent).node.id == 0) parent = self.tree.get(parent).parent;
        return parent != box_tree.none and self.joins(parent) and !self.isApart(index);
    }

    /// How near `point` of the plane of `index`'s box is, seen from the plane that
    /// the space it is in is drawn flat on.
    pub fn depthOf(self: Matrices, index: Index, point: Point) f64 {
        const m = self.upTo(index, .flat) orelse return 0;
        const w = m[3] * point.x + m[7] * point.y + m[15];
        return (m[2] * point.x + m[6] * point.y + m[14]) / w;
    }
};

/// The pixel of the viewport that a point says (hit_test.zig).
pub fn pixelAt(point: Point) Rect {
    return .{ .x = point.x, .y = point.y, .width = 1, .height = 1 };
}

/// Where `rect` is seen on the box around `index`'s, a transformed one: from the
/// corner of `index`'s border box, as `rect` is, which is at `x`, `y` from its
/// parent's corner. For how far that one is scrolled: "accounting for transforms
/// by projecting each box onto the plane of the element establishing its 3D
/// rendering context" (CSS Overflow 3 3.3) - here onto its parent's, which it may
/// be in the space of.
pub noinline fn reachOf(tree: *const Tree, index: Index, x: f64, y: f64, rect: Rect) Rect {
    const space = tree.spaceOf(index);
    if (space.isNone()) return reachOn(tree, index, x, y, rect);
    // (A matrix is of the page's sides.)
    const box = tree.get(index);
    const own: platform.Size = .{ .width = box.width, .height = box.height };
    const parent = tree.get(index).parent;
    const outside: platform.Size = if (parent == box_tree.none) .{} else .{ .width = tree.get(parent).width, .height = tree.get(parent).height };
    const at = space.rectIn(.{ .x = x, .y = y, .width = own.width, .height = own.height }, outside);
    return space.back().rectIn(reachOn(tree, index, at.x, at.y, space.rectIn(rect, own)), space.size(own));
}

fn reachOn(tree: *const Tree, index: Index, x: f64, y: f64, rect: Rect) Rect {
    if (tree.piecesOf(index)) |pieces| return reachOfPieces(tree, index, pieces, x, y, rect);
    const matrix = onParent(tree, index, x, y, if (transformsOf(tree, index)) |both| both.own else in_place);
    return boundsOf(&matrix, rect);
}

/// Whether what `index`'s box, a transformed one, has at one of its sides is seen at another one of it. One that is moved, or larger, has each side where it was.
pub noinline fn turns(tree: *const Tree, index: Index) bool {
    const m = seenOf(&onParent(tree, index, 0, 0, if (transformsOf(tree, index)) |both| both.own else in_place));
    return m[0] < 0 or m[4] < 0 or m[1] != 0 or m[3] != 0 or m[6] != 0 or m[7] != 0;
}

/// The same of one in several columns, of which each piece is moved by itself: "such effects are applied per fragment: for example, rotation applied to a
/// fragmented box will calculate a rotation origin for each fragment and independently rotate that fragment around its origin" (CSS Fragmentation 3 5.5). So
/// Chrome 160 and Firefox 162 have it, and with it most of what WebKit 27.2 says. What sticks out of the box on a side does so of the pieces there.
noinline fn reachOfPieces(tree: *const Tree, index: Index, pieces: []const Rect, x: f64, y: f64, rect: Rect) Rect {
    const box = tree.get(index);
    var bounds: ?Rect = null;
    for (pieces) |*piece| {
        const from_x = if (piece.x <= 0) @min(rect.x, piece.x) else piece.x;
        const from_y = if (piece.y <= 0) @min(rect.y, piece.y) else piece.y;
        const to_x = if (piece.x + piece.width >= box.width) @max(rect.x + rect.width, piece.x + piece.width) else piece.x + piece.width;
        const to_y = if (piece.y + piece.height >= box.height) @max(rect.y + rect.height, piece.y + piece.height) else piece.y + piece.height;
        const matrix = onParent(tree, index, x, y, if (ask(tree, index, .{ .width = piece.width, .height = piece.height })) |both| about(&both.own, piece.x, piece.y) else in_place);
        const own = boundsOf(&matrix, .{ .x = from_x, .y = from_y, .width = to_x - from_x, .height = to_y - from_y });
        const all = bounds orelse {
            bounds = own;
            continue;
        };
        const left = @min(all.x, own.x);
        const top = @min(all.y, own.y);
        bounds = .{ .x = left, .y = top, .width = @max(all.x + all.width, own.x + own.width) - left, .height = @max(all.y + all.height, own.y + own.height) - top };
    }
    return bounds orelse .{};
}

/// `own`, which moves box `index`, at `x`, `y` in its parent's: with what that one does to all that is in it.
fn onParent(tree: *const Tree, index: Index, x: f64, y: f64, own: Matrix) Matrix {
    const parent = tree.get(index).parent;
    if (parent == box_tree.none) return own;
    const both = transformsOf(tree, parent) orelse return own;
    const outer = beginning(tree, parent);
    return multiply(&about(&both.contents, outer.x - x, outer.y - y), &own);
}

/// What a matrix of `index`'s box is about, from the corner of its border box: another point for one in several columns alone, where the first of these has it.
///
/// APPROXIMATION (docs/deviations.md): such a box is moved as one, by a matrix that is made of all of it (`Tree.sizeOf`), where the text moves each piece by
/// itself (`reachOfPieces`). So does Firefox 162, and Chrome 160 where it paints and looks for what is at a point; its client rectangles are as here. Safari
/// 27.3 moves the box in one column, and parts what comes of that. Whoever asks for what is in the box would have to say in which of its pieces that is, for
/// each such box around it.
/// (Where it is painted each piece is moved by itself: `Matrices.ofPiece`, sheets.zig `Copies`.)
fn beginning(tree: *const Tree, index: Index) Point {
    const pieces = tree.piecesOf(index) orelse return .{};
    return .{ .x = pieces[0].x, .y = pieces[0].y };
}

/// What the source says of `index`'s box; null for one that is not transformed.
fn transformsOf(tree: *const Tree, index: Index) ?platform.BoxTransforms {
    const box = tree.get(index);
    if (!box.isTransformed()) return null;
    const moves = tree.moves orelse return null;
    if (moves.kept.get(index)) |known| return known;
    // Where a drawing has it.
    if (box.html_role == .foreign_object) return foreignIn(tree, moves, moves.source orelse return null, index);
    const out = ask(tree, index, tree.sizeOf(index)) orelse return null;
    moves.keep(index, out);
    return out;
}

/// The same for a border box of `size`: all of `index`'s, or a piece of it.
fn ask(tree: *const Tree, index: Index, size: platform.Size) ?platform.BoxTransforms {
    const moves = tree.moves orelse return null;
    const src = moves.source orelse return null;
    const transform = src.transform orelse return null;
    const box = tree.get(index);
    const space = tree.spaceOf(index);
    const border = space.sidesOut(f64, tree.borderOf(index));
    const whole = space.size(size);
    var content = fragments.contentOf(tree, index).content;
    content.x += border[style_mod.left];
    content.y += border[style_mod.top];
    content.height = @max(0, content.height - (space.size(tree.sizeOf(index)).height - whole.height));
    var asked: platform.TransformBox = .{ .width = whole.width, .height = whole.height, .content = content };
    // What a path of its own is in (Motion Path 1).
    var holder = tree.containingBlock(index);
    while (holder != box_tree.none and tree.get(holder).kind == .anonymous_block) holder = tree.containingBlock(holder);
    const own = tree.cornerOf(index).rect(.{ .width = size.width, .height = size.height });
    if (holder == box_tree.none) {
        const view: platform.Rect = .{ .x = -own.x, .y = -own.y, .width = moves.viewport.width, .height = moves.viewport.height };
        asked.holder_border = view;
        asked.holder_padding = view;
        asked.holder_content = view;
    } else {
        const its = tree.get(holder);
        const all = tree.sizeOf(holder);
        const around = tree.cornerOf(holder).rect(.{ .width = all.width, .height = all.height });
        const its_space = tree.spaceOf(holder);
        asked.holder = its.node;
        asked.holder_border = .{ .x = around.x - own.x, .y = around.y - own.y, .width = around.width, .height = around.height };
        asked.holder_padding = inside(asked.holder_border, its_space.sidesOut(f64, its.border()));
        asked.holder_content = inside(asked.holder_padding, its_space.sidesOut(f64, its.padding));
    }
    var out: platform.BoxTransforms = .{};
    const outer = moves.ask();
    _ = transform(src.context, box.node, &asked, &out);
    moves.asking = outer;
    if (out.of_holder) moves.notePlaced(index);
    return out;
}

fn inside(rect: platform.Rect, by: [4]f64) platform.Rect {
    return .{ .x = rect.x + by[style_mod.left], .y = rect.y + by[style_mod.top], .width = @max(0, rect.width - by[style_mod.left] - by[style_mod.right]), .height = @max(0, rect.height - by[style_mod.top] - by[style_mod.bottom]) };
}

/// What moves the box of foreignObject `index`, and with it those of the others in
/// its drawing, which are asked for together.
noinline fn foreignIn(tree: *const Tree, moves: *Moves, src: platform.LayoutSource, index: Index) ?platform.BoxTransforms {
    const allocator = moves.allocator orelse return null;
    const Found = struct {
        moves: *Moves,
        index: Index,
        out: ?platform.BoxTransforms = null,

        fn keep(self: *@This(), child: Index, both: platform.BoxTransforms) void {
            if (child == self.index) self.out = both;
            self.moves.keep(child, both);
        }
    };
    var found: Found = .{ .moves = moves, .index = index };
    const outer = moves.ask();
    foreign.eachMatrix(tree, src, allocator, tree.get(index).parent, &found, Found.keep);
    moves.asking = outer;
    return found.out;
}

// ---------------------------------------------------------------------------
// Matrices
// ---------------------------------------------------------------------------

/// `a` after `b`.
fn multiply(a: *const Matrix, b: *const Matrix) Matrix {
    var out: Matrix = undefined;
    for (0..4) |column| for (0..4) |row| {
        var sum: f64 = 0;
        for (0..4) |i| sum += a[i * 4 + row] * b[column * 4 + i];
        out[column * 4 + row] = sum;
    };
    return out;
}

/// `matrix`, which is about a corner, about the origin of the plane that has the
/// corner at `x`, `y`.
fn about(matrix: *const Matrix, x: f64, y: f64) Matrix {
    var out = matrix.*;
    for (0..4) |column| {
        out[column * 4 + 0] += x * out[column * 4 + 3];
        out[column * 4 + 1] += y * out[column * 4 + 3];
    }
    for (0..4) |row| out[3 * 4 + row] -= x * out[0 * 4 + row] + y * out[1 * 4 + row];
    return out;
}

/// What `matrix` gives is drawn flat: nothing is left of its depth.
fn flatten(matrix: *Matrix) void {
    for (0..4) |i| {
        matrix[i * 4 + 2] = 0;
        matrix[2 * 4 + i] = 0;
    }
    matrix[2 * 4 + 2] = 1;
}

/// The part of `matrix` that takes a point of a plane to where it is seen, row
/// by row: of x, y and w, from x, y and 1.
pub fn seenOf(matrix: *const Matrix) [9]f64 {
    return .{ matrix[0], matrix[4], matrix[12], matrix[1], matrix[5], matrix[13], matrix[3], matrix[7], matrix[15] };
}

fn determinantOf3(m: *const [9]f64) f64 {
    return m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);
}

fn determinantOf4(m: *const Matrix) f64 {
    var sum: f64 = 0;
    for (0..4) |column| {
        var minor: [9]f64 = undefined;
        var at: usize = 0;
        for (1..4) |row| for (0..4) |other| {
            if (other == column) continue;
            minor[at] = m[other * 4 + row];
            at += 1;
        };
        const part = m[column * 4] * determinantOf3(&minor);
        sum += if (column % 2 == 0) part else -part;
    }
    return sum;
}

/// Nearer than this to the eye, or behind it, nothing is seen.
const nearest = 1.0 / 4096.0;

/// How far from the viewport anything is said to be.
const farthest = 1 << 25;

/// The smallest rectangle around what is seen of `rect` through `matrix`:
/// empty where it is all behind the eye.
pub fn boundsOf(matrix: *const Matrix, rect: Rect) Rect {
    const m = seenOf(matrix);
    var corners: [4][3]f64 = undefined;
    for (&corners, [_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*corner, at| {
        const x = rect.x + at[0] * rect.width;
        const y = rect.y + at[1] * rect.height;
        corner.* = .{ m[0] * x + m[1] * y + m[2], m[3] * x + m[4] * y + m[5], m[6] * x + m[7] * y + m[8] };
    }
    var bounds: ?[4]f64 = null;
    for (corners, 0..) |corner, i| {
        const next = corners[(i + 1) % 4];
        if (corner[2] >= nearest) add(&bounds, corner);
        // Where an edge goes past the eye.
        if ((corner[2] >= nearest) != (next[2] >= nearest)) {
            const part = (nearest - corner[2]) / (next[2] - corner[2]);
            add(&bounds, .{ corner[0] + part * (next[0] - corner[0]), corner[1] + part * (next[1] - corner[1]), nearest });
        }
    }
    const all = bounds orelse return .{};
    return .{ .x = exact(all[0]), .y = exact(all[1]), .width = exact(all[2] - all[0]), .height = exact(all[3] - all[1]) };
}

/// `n` without the hair that the sines and the sums leave on it: 100 for 99.99999999999997, which a box has that is turned and turned back. The browsers have their numbers of 32 bits
/// for it; here one is taken where it is no further away than that.
fn exact(n: f64) f64 {
    const near: f64 = @as(f32, @floatCast(n));
    return if (@abs(near - n) <= 1e-12 * @max(1, @abs(n))) near else n;
}

fn add(bounds: *?[4]f64, corner: [3]f64) void {
    const x = std.math.clamp(corner[0] / corner[2], -farthest, farthest);
    const y = std.math.clamp(corner[1] / corner[2], -farthest, farthest);
    const all = bounds.* orelse [4]f64{ x, y, x, y };
    bounds.* = .{ @min(all[0], x), @min(all[1], y), @max(all[2], x), @max(all[3], y) };
}

/// The point of the plane that `point` is seen at, through `matrix`.
fn pointUnder(matrix: *const Matrix, point: Point) ?Point {
    const m = seenOf(matrix);
    const determinant = determinantOf3(&m);
    if (determinant == 0 or !std.math.isFinite(determinant)) return null;
    // The inverse, but for the determinant, which goes out with w.
    const x = (m[4] * m[8] - m[5] * m[7]) * point.x + (m[2] * m[7] - m[1] * m[8]) * point.y + (m[1] * m[5] - m[2] * m[4]);
    const y = (m[5] * m[6] - m[3] * m[8]) * point.x + (m[0] * m[8] - m[2] * m[6]) * point.y + (m[2] * m[3] - m[0] * m[5]);
    const w = (m[3] * m[7] - m[4] * m[6]) * point.x + (m[1] * m[6] - m[0] * m[7]) * point.y + (m[0] * m[4] - m[1] * m[3]);
    if (w == 0) return null;
    const found: Point = .{ .x = x / w, .y = y / w };
    // Behind the eye it is seen by nobody.
    return if (m[6] * found.x + m[7] * found.y + m[8] >= nearest) found else null;
}

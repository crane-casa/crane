//! Hit testing (CSSOM View 5 "elements from point"): the boxes at a point,
//! topmost first - reverse painting order (CSS 2 Appendix E, CSS Position 3
//! 2.2): each stacking context paints its own box, then its negative z-index
//! layers, then its flow (`Flow`), then its positioned descendants with z-index
//! auto or 0 in tree order, and those that make a stacking context by anything
//! else (`layerOf`), then its positive layers. A transformed box is hit where
//! it is seen (moved.zig), and a round corner is no part of it (corners.zig), nor
//! what a clip path cuts off of it and of what is in it (clip_paths.zig). A
//! box with visibility other than visible or pointer-events: none is not hit (its
//! descendants still may be), but for an svg element; a point outside an ancestor
//! scroll container's padding box does not hit what that container clips, and what
//! a line-clamp container cuts off is not there (`Tree.suppressed`). A hit
//! on text or a pseudo-element's box answers the element that it is in the
//! box of, and on a text of an element without a box (`display: contents`)
//! before that the text itself.
//!
//! A point is that of a pixel, which begins there, and a box is at it that has any part of the pixel (`isIn`; GitHub #1742): `event.clientX` is a whole number, and what is painted at that pixel
//! may begin after it, as an element of one pixel does that stands between two. So Chrome 160 and Safari 27.3 have it; in Firefox 162 a box is where the point itself is, and one of a pixel
//! or less may be found at no whole one. The specification leaves "hit testing" open (CSSOM View 5). The root element
//! answers any point in the viewport no box covers (Blink's hit test ends
//! at the LayoutView, which answers the document element).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const style_mod = @import("style.zig");
const scroll_mod = @import("scroll.zig");
const markers = @import("markers.zig");
const moved_mod = @import("moved.zig");
const ClipPaths = @import("clip_paths.zig").ClipPaths;
const Corners = @import("corners.zig").Corners;
const Map = @import("hit_map.zig").Map;
const Reader = @import("source.zig").Reader;

const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Origin = box_tree.Origin;
const Turn = box_tree.Turn;
const Allocator = std.mem.Allocator;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// The boxes of `tree` in painting order (back to front), in `allocator`
/// (the caller owns it). Those of the top layer come after the page's, in the
/// order that `top_layer` has their elements in.
pub fn paintOrder(tree: *const Tree, top_layer: []const platform.LayoutNode, allocator: Allocator) Allocator.Error![]Index {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var out: std.ArrayList(Index) = .empty;
    if (tree.root != box_tree.none) {
        try stackingContext(tree, arena, tree.root, &out);
        for (try inTopLayer(tree, top_layer, arena)) |box| try stackingContext(tree, arena, box, &out);
    }
    return allocator.dupe(Index, out.items);
}

/// The boxes in the top layer, the lowest first: by the place of their element
/// in `top_layer` - those of one that is not there below the others, as the tree
/// has them - and a ::backdrop right below its element (CSS Position 4 3.2).
fn inTopLayer(tree: *const Tree, top_layer: []const platform.LayoutNode, arena: Allocator) Allocator.Error![]const Index {
    if (!tree.has_top_layer) return &.{};
    var tops: std.ArrayList(Top) = .empty;
    try findTops(tree, tree.root, top_layer, arena, &tops);
    sorting.stable(Top, tops.items, {}, struct {
        fn lessThan(_: void, a: Top, b: Top) bool {
            if (a.place != b.place) return a.place < b.place;
            // The unnamed ones have no element in common.
            return a.place != 0 and !a.element and b.element;
        }
    }.lessThan);
    const out = try arena.alloc(Index, tops.items.len);
    for (out, tops.items) |*box, item| box.* = item.box;
    return out;
}

const Top = struct { place: usize, box: Index, element: bool };

fn findTops(tree: *const Tree, index: Index, top_layer: []const platform.LayoutNode, arena: Allocator, tops: *std.ArrayList(Top)) Allocator.Error!void {
    const box = tree.get(index);
    if (box.style.top_layer) {
        const element = tree.elementOf(index);
        const place = for (top_layer, 1..) |node, at| (if (node.id == element.id) break at) else 0;
        // (A backdrop is in its element's box, and so after it.)
        const at = if (place == 0 and box.node_kind == .backdrop) for (tops.items, 0..) |found, i| (if (found.box == box.parent) break i) else tops.items.len else tops.items.len;
        try tops.insert(arena, at, .{ .place = place, .box = index, .element = box.node_kind == .element });
    }
    // What a box skips is not painted, nor hit (CSS Contain 2 4).
    if (box.style.content_visibility_hidden) return;
    var it = tree.children(index);
    while (it.next()) |child| try findTops(tree, child, top_layer, arena, tops);
}

const Layer = struct {
    z: i32,
    order: usize,
    box: Index,
    /// Of a box that is positioned and is no stacking context (`isContext`): what is
    /// in it, itself first, but for its own layers, which are the context's around
    /// it.
    own: ?[]const Index = null,

    fn appendTo(self: *const Layer, tree: *const Tree, arena: Allocator, out: *std.ArrayList(Index)) Allocator.Error!void {
        if (self.own) |own| return out.appendSlice(arena, own);
        return stackingContext(tree, arena, self.box, out);
    }
};

/// Whether `box`, which has a layer, has those of what is in it too: with a
/// `z-index`, or fixed, or sticky, holding what is in it or seen as one picture
/// with it (CSS 2 9.9.1, CSS Position 3 2.2, CSS Contain 2 3.3, CSS Transforms 1
/// 3, CSS Color 4 3.2). For one that is positioned and no more "any positioned
/// descendants and descendants which actually create a new stacking context should
/// be considered part of the parent stacking context" (Appendix E.2, step 8): a
/// menu is above what comes after the box that it hangs in. (A layer that is not
/// positioned at all is an item with a `z-index`, or stacks for another reason.)
fn isContext(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    return switch (box.style.position) {
        .static, .fixed, .sticky => true,
        .relative, .absolute => !box.style.z_index_auto or box.holdsFixed() or tree.isLayered(index),
    };
}

/// Which layer of the stacking context around it box `index` is painted in, by its `z-index`; null for one that is painted in its place there.
///
/// A box that holds its contents is a stacking context, `z-index` or not (CSS Contain 2 3.3, 3.4), and so is one with a transform, an opacity and the like, which are seen as one picture (CSS
/// Transforms 1 3, Color 4 3.2). "z-index values other than auto create a stacking context even if position is static" for an item (CSS Flexbox 1 5.4).
pub fn layerOf(tree: *const Tree, index: Index) ?i32 {
    const box = tree.get(index);
    if (box.kind == .text) return null;
    const item = isItem(tree, box);
    if (!box.holdsPositioned() and !tree.isLayered(index) and (!item or box.style.z_index_auto)) return null;
    return if (box.style.z_index_auto or (box.style.position == .static and !item)) 0 else box.style.z_index;
}

/// Whether box `index` makes a stacking context.
pub fn isStackingContext(tree: *const Tree, index: Index) bool {
    return layerOf(tree, index) != null and isContext(tree, index);
}

/// What is in the flow of a stacking context, in the order that it is painted in
/// (CSS 2 Appendix E.2): the boxes of the blocks (step 4), the floats (5) and what
/// stands on the lines (7). So a float is above the block whose lines it is beside,
/// and a text above the box of the block after it. A float, an atomic inline and an
/// item of a flex or a grid container are painted "as if it created a new stacking
/// context", all that is in one at its place (`inOnePlace`), but for the positioned
/// boxes, which are among those of the context around it.
const Flow = struct {
    blocks: std.ArrayList(Index) = .empty,
    floats: std.ArrayList(Index) = .empty,
    lines: std.ArrayList(Index) = .empty,

    fn appendTo(self: *const Flow, arena: Allocator, out: *std.ArrayList(Index)) Allocator.Error!void {
        for ([_][]const Index{ self.blocks.items, self.floats.items, self.lines.items }) |part| try out.appendSlice(arena, part);
    }
};

fn stackingContext(tree: *const Tree, arena: Allocator, root: Index, out: *std.ArrayList(Index)) Allocator.Error!void {
    var layers: std.ArrayList(Layer) = .empty;
    var flow: Flow = .{};
    try collectIn(tree, arena, root, &flow, &layers);
    sorting.stable(Layer, layers.items, {}, struct {
        fn lessThan(_: void, a: Layer, b: Layer) bool {
            if (a.z != b.z) return a.z < b.z;
            return a.order < b.order;
        }
    }.lessThan);
    try out.append(arena, root);
    for (layers.items) |*layer| if (layer.z < 0) try layer.appendTo(tree, arena, out);
    try flow.appendTo(arena, out);
    for (layers.items) |*layer| if (layer.z >= 0) try layer.appendTo(tree, arena, out);
}

/// The boxes of box `index`'s flow as if it were a stacking context, itself
/// first; those in it that have a layer go to `layers`.
fn inOnePlace(tree: *const Tree, arena: Allocator, index: Index, layers: *std.ArrayList(Layer)) Allocator.Error![]const Index {
    var own: Flow = .{};
    try own.blocks.append(arena, index);
    try collectIn(tree, arena, index, &own, layers);
    var out: std.ArrayList(Index) = .empty;
    try own.appendTo(arena, &out);
    return out.items;
}

fn collect(tree: *const Tree, arena: Allocator, index: Index, flow: *Flow, layers: *std.ArrayList(Layer)) Allocator.Error!void {
    const box = tree.get(index);
    // (A text has its element's style, and is of the element's lines.)
    if (box.kind == .text) return flow.lines.append(arena, index);
    // One in the top layer is no part of what is around it.
    if (box.style.top_layer) return;
    if (layerOf(tree, index)) |z| {
        const place = layers.items.len;
        try layers.append(arena, .{ .z = z, .order = place, .box = index });
        if (isContext(tree, index)) return;
        const own = try inOnePlace(tree, arena, index, layers);
        layers.items[place].own = own;
        return;
    }
    const floats = box.out_of_flow == .float_left or box.out_of_flow == .float_right;
    if (floats or box.kind == .atomic_inline or isItem(tree, box)) return (if (floats) &flow.floats else &flow.lines).appendSlice(arena, try inOnePlace(tree, arena, index, layers));
    // An inline box is around the blocks in it too, and under them.
    const on_lines = box.isInlineLevel() and !box.flags.block_line;
    try (if (on_lines) &flow.lines else &flow.blocks).append(arena, index);
    try collectIn(tree, arena, index, flow, layers);
}

fn collectIn(tree: *const Tree, arena: Allocator, index: Index, flow: *Flow, layers: *std.ArrayList(Layer)) Allocator.Error!void {
    const box = tree.get(index);
    // What a box skips is not painted, nor hit (CSS Contain 2 4).
    if (box.style.content_visibility_hidden) return;
    if (holdsItems(box)) {
        for (try inOrder(tree, arena, index)) |child| try collect(tree, arena, child, flow, layers);
        return;
    }
    var it = tree.children(index);
    // What a drawing holds is seen in it, each as one picture: the drawing is no more of
    // the context around it than an image is.
    if (box.isDrawing()) {
        while (it.next()) |child| try stackingContext(tree, arena, child, &flow.lines);
        return;
    }
    while (it.next()) |child| try collect(tree, arena, child, flow, layers);
}

/// Whether the boxes in `container` are items of a flex or a grid container.
fn holdsItems(container: *const Box) bool {
    return container.isFlexContainer() or (container.style.display.inner == .grid and container.isFrame() and container.replaced == .no and container.html_role != .input_button);
}

/// Whether all of the flow in box `index` is painted at the place of that (`inOnePlace`).
pub fn isInOnePlace(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    return box.out_of_flow.isFloat() or box.kind == .atomic_inline or isItem(tree, box);
}

/// Whether `box` is one: painted as an inline-block is, and by its `z-index` though it
/// is not positioned (CSS Flexbox 1 5.4, CSS Grid 1 17). (An absolutely positioned one
/// is none.)
pub fn isItem(tree: *const Tree, box: *const Box) bool {
    return box.parent != box_tree.none and box.out_of_flow == .no and holdsItems(tree.get(box.parent));
}

/// The boxes in `container` in "order-modified document order" (CSS Display 4 4.1), in
/// which they are painted. The absolutely positioned ones are "treated as having order:
/// 0 for the purpose of determining their painting order" (CSS Flexbox 1 5.4).
fn inOrder(tree: *const Tree, arena: Allocator, container: Index) Allocator.Error![]const Index {
    const Item = struct {
        order: i32,
        box: Index,

        fn lessThan(_: void, a: @This(), b: @This()) bool {
            return a.order < b.order;
        }
    };
    var items: std.ArrayList(Item) = .empty;
    var it = tree.children(container);
    while (it.next()) |child| {
        const box = tree.get(child);
        try items.append(arena, .{ .order = if (box.out_of_flow == .no) box.style.order else 0, .box = child });
    }
    sorting.stable(Item, items.items, {}, Item.lessThan);
    const out = try arena.alloc(Index, items.items.len);
    for (out, items.items) |*box, item| box.* = item.box;
    return out;
}

/// What of box `index` a pixel is in: its border box, or those of its pieces, or of
/// the fragments that it shows, that have a part of the pixel.
const Parts = struct {
    all: [1]platform.Rect,
    /// Of a box in several columns or on lines, from `corner`.
    each: ?[]const platform.Rect,
    corner: platform.Point,
    pixel: platform.Rect,
    at: usize = 0,

    /// Null where the border box has not got it, which is all that most boxes have.
    fn of(tree: *const Tree, index: Index, origin: platform.Point, pixel: platform.Rect) callconv(hot) ?Parts {
        const box = tree.get(index);
        const all: platform.Rect = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
        if (tree.piecesOf(index)) |pieces| return .{ .all = .{all}, .each = pieces, .corner = .{ .x = origin.x + box.x, .y = origin.y + box.y }, .pixel = pixel };
        const each = if (box.kind == .inline_box or box.kind == .text) tree.shownFragments(index) else if (isIn(all, origin, pixel)) null else return null;
        return .{ .all = .{all}, .each = each, .corner = origin, .pixel = pixel };
    }

    /// The next one, from where the pixel begins.
    fn next(self: *Parts) ?platform.Rect {
        const rects = self.each orelse &self.all;
        while (self.at < rects.len) {
            const rect = &rects[self.at];
            self.at += 1;
            if (!isIn(rect.*, self.corner, self.pixel)) continue;
            return .{ .x = self.corner.x + rect.x - self.pixel.x, .y = self.corner.y + rect.y - self.pixel.y, .width = rect.width, .height = rect.height };
        }
        return null;
    }
};

/// Debug: no box that the walk leaves out with its group has a part of the pixel, but where a scroll container that it is in does not show it there
/// (hit_map.zig `Maker.lift`). (Of a page of so many boxes that the tests would wait for it, nothing is asked.)
fn checkLeftOut(tree: *const Tree, map: *const Map, asked: *const Map.Seen) void {
    if (map.order.items.len > 4096) return;
    if (map.order.items.len <= 512 and !map.isRight(tree)) invariant.fail(@src(), "a box is elsewhere than the map of the boxes has it");
    for (map.order.items, 0..) |index, i| if (asked.leavesOut(i)) {
        var parts = Parts.of(tree, index, map.points.items[index], asked.of(index).pixel) orelse continue;
        while (parts.next()) |part| if (!clipped(tree, null, asked, index, part)) invariant.fail(@src(), "a box at the point was left out with the boxes beside it");
    };
}

/// Less of a pixel than this is what the places of the boxes around a box leave when they are added. (Blink and WebKit count in 64ths of a px.)
const hair = 1.0 / 128.0;

/// The marker that stands beside list item `index`, where `pixel` may be on it: beside the item as far down as this goes, and on the side on which its lines begin.
///
/// False: it is not. Else `out` is the marker.
///
/// (The source says what the marker shows, while the boxes are looked at: as of a corner, what it reads for that lays nothing out: `Moves.ask`.)
noinline fn besideItem(tree: *const Tree, frame: fragments.Frame, reader: Reader, index: Index, origin: platform.Point, pixel: *const platform.Rect, out: *Parts) Allocator.Error!bool {
    const box = tree.get(index);
    const x = origin.x + box.x;
    const y = origin.y + box.y;
    if (box.style.writing_mode == .horizontal_tb and box.style.space == 0) {
        if (pixel.y + pixel.height <= y or pixel.y >= y + box.height) return false;
        if (if (box.style.direction == .rtl) pixel.x + pixel.width <= x + box.width else pixel.x >= x) return false;
    }
    const moves = tree.moves orelse return false;
    const outer = moves.ask();
    defer moves.asking = outer;
    const rect = try markers.reachOf(.{ .tree = tree, .frame = frame, .reader = reader }, index) orelse return false;
    out.* = .{ .all = .{.{ .x = box.x + rect.x, .y = box.y + rect.y, .width = rect.width, .height = rect.height }}, .each = null, .corner = origin, .pixel = pixel.* };
    return true;
}

/// Whether a part of `pixel` is in `rect`, which is from `origin`. Nothing is in one of no size, nor in one whose size is too little to add to where it is, which ends where it begins (as
/// hit_map.zig `Area.isEmpty` has it).
///
/// (How far down first: nearly all boxes of a page are above the pixel or below it, and each is asked.)
fn isIn(rect: platform.Rect, origin: platform.Point, pixel: platform.Rect) bool {
    const y = origin.y + rect.y;
    if (pixel.y >= y + rect.height or endOf(pixel.y, pixel.height) < y) return false;
    const x = origin.x + rect.x;
    return pixel.x < x + rect.width and endOf(pixel.x, pixel.width) >= x and x + rect.width > x and y + rect.height > y;
}

/// The last place on one axis that is in a pixel which is `size` large and begins at `from`.
fn endOf(from: f64, size: f64) f64 {
    return @max(from, from + size - hair);
}

/// The point of `pixel` that is the nearest to the middle of a box of `size` at `corner`, from that corner: it is within the box's curve where any of the pixel is.
fn innermost(pixel: platform.Rect, corner: platform.Point, size: platform.Size) platform.Point {
    const x = pixel.x - corner.x;
    const y = pixel.y - corner.y;
    return .{ .x = @min(@max(size.width / 2, x), x + pixel.width), .y = @min(@max(size.height / 2, y), y + pixel.height) };
}

/// Whether all of `pixel`, which has a part in box `index`, is outside of a round
/// corner of it. (A text has its element's style, and no corner.)
fn isCutOff(tree: *const Tree, corners: *Corners, index: Index, origin: platform.Point, pixel: platform.Rect) bool {
    const box = tree.get(index);
    if (box.kind == .text) return false;
    const corner: platform.Point = .{ .x = origin.x + box.x, .y = origin.y + box.y };
    if (tree.piecesOf(index)) |pieces| {
        if (box.kind == .inline_box) return false;
        var above: f64 = 0;
        for (pieces) |r| {
            if (isIn(r, corner, pixel)) {
                const near = innermost(pixel, .{ .x = corner.x + r.x, .y = corner.y + r.y - above }, tree.sizeOf(index));
                return corners.cutOff(index, near.x, near.y);
            }
            above += r.height;
        }
        return false;
    }
    if (box.kind != .inline_box) {
        const near = innermost(pixel, corner, .{ .width = box.width, .height = box.height });
        return corners.cutOff(index, near.x, near.y);
    }
    for (tree.shownFragments(index), 0..) |r, piece| {
        if (!isIn(r, origin, pixel)) continue;
        const near = innermost(pixel, .{ .x = origin.x + r.x, .y = origin.y + r.y }, .{ .width = r.width, .height = r.height });
        if (!corners.cutOffPiece(index, piece, near.x, near.y)) return false;
    }
    return true;
}

/// Whether an ancestor of `index` clips what is at the pixel away (`scroll.
/// shows`), which is `part` of the box (`Parts`): each in the plane that it is in
/// itself, and with its round corners, where these are asked for.
fn clipped(tree: *const Tree, corners: ?*Corners, asked: *const Map.Seen, index: Index, part: platform.Rect) bool {
    var at = tree.scrolledIn(index);
    while (at != box_tree.none) : (at = tree.scrolledIn(at)) {
        const a = tree.get(at);
        if (a.parent == box_tree.none and !a.style.paint_containment) break;
        const shown = scroll_mod.shows(tree, at, tree.sizeOf(at)) orelse continue;
        const seen = asked.of(at).pixel;
        const from = asked.map.points.items[at];
        var x = seen.x - from.x - a.x;
        var y = seen.y - from.y - a.y;
        if (tree.piecesOf(at)) |pieces| {
            // One in several columns clips in each what of it is there, and has no edge where one of these ends (CSS Fragmentation 3 5.4).
            const n = pieceAround(pieces, .{ .x = x + part.x, .y = y + part.y, .width = part.width, .height = part.height }, a.style.direction == .rtl);
            x -= pieces[n].x;
            y -= pieces[n].y;
            if (std.math.isFinite(shown.edges.bottom) and (n != 0 and y + seen.height <= hair or n + 1 != pieces.len and y >= pieces[n].height)) return true;
            for (pieces[0..n]) |*above| y += above.height;
        }
        const edges = &shown.edges;
        if (endOf(x, seen.width) < edges.left or x >= edges.right or endOf(y, seen.height) < edges.top or y >= edges.bottom) return true;
        if (edges.right <= edges.left or edges.bottom <= edges.top) return true;
        const near = innermost(.{ .x = x, .y = y, .width = seen.width, .height = seen.height }, .{}, tree.sizeOf(at));
        if (corners) |own| if (own.cutOffInside(at, shown, near.x, near.y)) return true;
    }
    return false;
}

/// In the column of which of `pieces` of a box `part` of one in it is: of the nearest to its middle, or to that of as much of it as is no larger than the
/// piece, for what sticks out does so at its end.
fn pieceAround(pieces: []const platform.Rect, part: platform.Rect, from_right: bool) usize {
    var out: usize = 0;
    var least: [2]f64 = @splat(std.math.inf(f64));
    for (pieces, 0..) |*piece, n| {
        const half = @min(part.width, piece.width) / 2;
        const x = if (from_right) part.x + part.width - half else part.x + half;
        const y = part.y + @min(part.height, piece.height) / 2;
        const far = [2]f64{ outside(x, piece.x, piece.x + piece.width), outside(y, piece.y, piece.y + piece.height) };
        if (far[0] > least[0] or far[0] == least[0] and far[1] >= least[1]) continue;
        least = far;
        out = n;
    }
    return out;
}

fn outside(at: f64, from: f64, to: f64) f64 {
    return @max(0, from - at, at - to);
}

/// Whether a clip path, of box `index` or of one that it is in, leaves the point out:
/// each in the plane that its box is in, and all of them whatever holds the box.
fn isClippedOut(tree: *const Tree, paths: *ClipPaths, asked: *const Map.Seen, index: Index) bool {
    if (!tree.has_clip_paths) return false;
    var at = index;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const a = tree.get(at);
        // (A text has its element's style, whose box is around it.)
        if (a.style.clip_path and a.kind != .text) {
            // (A path has the point itself or not, in the three browsers.)
            const seen = asked.of(at).point;
            const from = asked.map.points.items[at];
            if (paths.leaveOut(at, seen.x - from.x, seen.y - from.y)) return true;
        }
        // Nothing around what is in the top layer clips it.
        if (a.style.top_layer) return false;
    }
    return false;
}

/// The elements at `point` (in the initial containing block's coordinates),
/// topmost first: those of `targets`. One comes again where another is between two of
/// its boxes, its pseudo-elements' among them (Chrome, Firefox). A text comes before
/// its box's element where that is not the one around it, which has no box then.
pub fn hit(tree: *const Tree, reader: Reader, map: *Map, point: platform.Point, targets: platform.HitTargets, frame: fragments.Frame, allocator: Allocator, out: *std.ArrayList(platform.LayoutNode)) Allocator.Error!void {
    // (A page without a list item has a walk of its own: the question whether one is beside the point costs each box that it goes over, and a page asks for many points.)
    return if (map.has_items) hitIn(true, tree, reader, map, point, targets, frame, allocator, out) else hitIn(false, tree, reader, map, point, targets, frame, allocator, out);
}

noinline fn hitIn(comptime has_items: bool, tree: *const Tree, reader: Reader, map: *Map, point: platform.Point, targets: platform.HitTargets, frame: fragments.Frame, allocator: Allocator, out: *std.ArrayList(platform.LayoutNode)) Allocator.Error!void {
    const asked = map.see(tree, frame, point);
    if (builtin.mode == .debug) checkLeftOut(tree, map, &asked);
    var corners: Corners = .{ .tree = tree, .allocator = allocator };
    defer corners.deinit();
    var paths: ClipPaths = .{ .tree = tree, .frame = frame, .allocator = allocator, .corners = &corners };
    defer paths.deinit();
    // Where those of `out` are, while something is transformed.
    var places: std.ArrayList(moved_mod.Matrices.Place) = .empty;
    defer places.deinit(allocator);
    var walk = asked.walk();
    boxes: while (walk.next()) |index| {
        const box = tree.get(index);
        if (box.style.pointer_events_none and targets != .all and box.replaced != .svg) continue;
        if (targets != .all and tree.isCaptured(index)) continue;
        const seen = asked.of(index);
        var parts = Parts.of(tree, index, map.points.items[index], seen.pixel) orelse beside: {
            if (has_items) if (box.style.display.list_item) {
                @branchHint(.cold);
                var own: Parts = undefined;
                if (try besideItem(tree, frame, reader, index, map.points.items[index], &seen.pixel, &own)) break :beside own;
            };
            continue;
        };
        var part = parts.next() orelse continue;
        if (tree.isSuppressed(index)) continue;
        const element = tree.elementOf(index);
        if (element.id == 0) continue;
        const boxless = if (tree.contents.count() != 0) boxlessOf(tree, reader, index, element) else null;
        // (Of the element whose box is right above nothing more is to be said.)
        if (!tree.any_moved and boxless == null and isAt(out.items, out.items.len, element)) continue;
        if (isCutOff(tree, &corners, index, map.points.items[index], seen.pixel)) continue;
        while (clipped(tree, &corners, &asked, index, part)) part = parts.next() orelse continue :boxes;
        if (isClippedOut(tree, &paths, &asked, index)) continue;
        // In one space the nearest is the topmost.
        var at = out.items.len;
        if (tree.any_moved) while (at > 0 and seen.place.isAbove(&places.items[at - 1])) : (at -= 1) {};
        // (A pseudo-element's box and its text are of one element.)
        if (boxless) |own| if (at >= 2 and isAt(out.items, at - 1, own) and isAt(out.items, at, element)) continue;
        for ([_]?platform.LayoutNode{ boxless, element }) |named| {
            const node = named orelse continue;
            if (isAt(out.items, at, node) or isAt(out.items, at + 1, node)) continue;
            if (tree.any_moved) try places.insert(allocator, at, seen.place);
            try out.insert(allocator, at, node);
            at += 1;
        }
        // (Where something is transformed another may be nearer.)
        if (targets == .topmost and !tree.any_moved) return;
    }
    if (tree.root != box_tree.none) {
        const root = tree.elementOf(tree.root);
        if (!isAt(out.items, out.items.len, root)) try out.append(allocator, root);
    }
}

/// What box `index` is named for before `element`, the nearest one with a box: where it is in an element with none there (`display: contents`), the Text node of that, whoever asks knows
/// its element, or the element whose pseudo-element it is, or is in.
noinline fn boxlessOf(tree: *const Tree, reader: Reader, index: Index, element: platform.LayoutNode) ?platform.LayoutNode {
    var at = index;
    while (tree.get(at).node_kind == .none or tree.get(at).node.id == 0) {
        at = tree.get(at).parent;
        if (at == box_tree.none) return null;
    }
    const box = tree.get(at);
    if (box.node_kind == .element or box.node_kind == .document) return null;
    const around = reader.parent(box.node);
    if (around.id == element.id) return null;
    if (box.node_kind == .text) return if (at == index) box.node else null;
    return if (tree.contents.contains(around.id)) around else null;
}

/// Whether `node` is the last one of the first `count` in `list`.
fn isAt(list: []const platform.LayoutNode, count: usize, node: platform.LayoutNode) bool {
    return count != 0 and count <= list.len and list[count - 1].id == node.id;
}

//! What the clip paths of a page leave of its boxes at a point (CSS Masking 1 5; GitHub #1339).
//!
//! What a path cuts off is there for no pointer (5: events are not "dispatched on the clipped-out regions of a shape"), and it cuts "the element and its
//! children": all that is in the box in the tree, a fixed box too, whatever holds it. A layout knows no path. A hit asks the source (LayoutSource.clipPathAt)
//! about each box that has one, once, in the plane that the box is in.
//!
//! Blink clips what is under a box by its path as it walks the layers (PaintLayer::HitTestClippedOutByClipPath), WebKit so too (RenderLayer::
//! hitTestLayer), and Gecko as it walks its display list (nsDisplayMasksAndClipPaths::HitTest): each asks its path at the point, as here.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const scroll_mod = @import("scroll.zig");
const style_mod = @import("style.zig");
const Corners = @import("corners.zig").Corners;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Rect = platform.Rect;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// The clip paths of a tree's boxes at the point of one hit.
pub const ClipPaths = struct {
    tree: *const Tree,
    frame: fragments.Frame,
    allocator: Allocator,
    corners: *Corners,
    /// By box, whether its path leaves the point out, of those that were asked.
    known: std.AutoArrayHashMapUnmanaged(Index, bool) = .empty,

    pub fn deinit(self: *ClipPaths) void {
        self.known.deinit(self.allocator);
    }

    /// Whether the path of `index`, which has one, leaves out the point `x` and `y` from what its place is from (`Tree.flowOrigin`).
    pub fn leaveOut(self: *ClipPaths, index: Index, x: f64, y: f64) bool {
        if (self.known.get(index)) |known| return known;
        const answer = self.ask(index, x, y);
        // (Out of memory: it is asked again.)
        self.known.put(self.allocator, index, answer) catch {};
        return answer;
    }

    /// Of a box in several columns: where the whole of it would be, as the piece has it that the point is in (paint.zig `placeInGroup`).
    fn sliced(self: *const ClipPaths, index: Index, from_x: f64, from_y: f64) ?Rect {
        const box = self.tree.get(index);
        const pieces = self.tree.piecesOf(index) orelse return null;
        const x = from_x - box.x;
        const y = from_y - box.y;
        var before: f64 = 0;
        var out: ?Rect = null;
        for (pieces) |*piece| {
            // (In none of them it is as far from the first one as it is.)
            const is_here = x >= piece.x and x < piece.x + piece.width and y >= piece.y and y < piece.y + piece.height;
            if (is_here or out == null) out = .{ .x = box.x + piece.x, .y = box.y + piece.y - before, .width = piece.width, .height = 0 };
            before += piece.height;
        }
        if (out) |*own| own.height = before;
        return out;
    }

    fn ask(self: *ClipPaths, index: Index, from_x: f64, from_y: f64) bool {
        const box = self.tree.get(index);
        const moves = self.tree.moves orelse return false;
        const source = moves.source orelse return false;
        const clipPathAt = source.clipPathAt orelse return false;
        // Of an inline box its first piece ("Gecko uses the first fragment in that case, so we'll do the same here", Blink has it).
        const piece: Rect = if (box.kind == .inline_box) first: {
            const pieces = self.tree.fragmentsOf(box);
            break :first if (pieces.len == 0) return false else pieces[0];
        } else self.sliced(index, from_x, from_y) orelse .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
        const x = from_x - piece.x;
        const y = from_y - piece.y;
        const whole: Rect = .{ .width = piece.width, .height = piece.height };
        // (As the style has them: a block's that is not as wide as what it is in goes no further than it says.)
        const space = self.tree.spaceOf(index);
        const margin = space.sidesIn(f64, fragments.usedBox(self.tree, self.frame, index).margin);
        const padding_box = within(whole, box.border());
        const boxes: platform.ClipBoxes = .{
            .width = piece.width,
            .height = piece.height,
            .margin = within(whole, .{ -margin[top], -margin[right], -margin[bottom], -margin[left] }),
            .padding = padding_box,
            .content = within(padding_box, box.padding),
        };
        const answer = answer: {
            const outer = moves.ask();
            defer moves.asking = outer;
            if (space.isNone()) break :answer clipPathAt(source.context, box.node, &boxes, x, y);
            const size: platform.Size = .{ .width = piece.width, .height = piece.height };
            const there = space.size(size);
            const point = space.rectIn(.{ .x = x, .y = y }, size);
            const on_page: platform.ClipBoxes = .{
                .width = there.width,
                .height = there.height,
                .margin = space.rectIn(boxes.margin, size),
                .padding = space.rectIn(boxes.padding, size),
                .content = space.rectIn(boxes.content, size),
            };
            break :answer clipPathAt(source.context, box.node, &on_page, point.x, point.y);
        };
        const edge = switch (answer) {
            .shown => return false,
            .cut_off => return true,
            .border_box => whole,
            .padding_box => boxes.padding,
            .content_box => boxes.content,
            .margin_box => boxes.margin,
        };
        const edges: scroll_mod.Edges = .{ .left = edge.x, .top = edge.y, .right = edge.x + edge.width, .bottom = edge.y + edge.height };
        if (x < edges.left or x >= edges.right or y < edges.top or y >= edges.bottom) return true;
        return self.corners.cutOffAt(index, edges, x, y);
    }
};

/// `rect` without so much at each of its sides.
fn within(rect: Rect, sides: [4]f64) Rect {
    return .{
        .x = rect.x + sides[left],
        .y = rect.y + sides[top],
        .width = @max(0, rect.width - sides[left] - sides[right]),
        .height = @max(0, rect.height - sides[top] - sides[bottom]),
    };
}

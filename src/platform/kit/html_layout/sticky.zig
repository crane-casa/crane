//! Sticky positioning (CSS Position 3 3.4; GitHub #513): how far a sticky box is
//! from where the flow puts it, by how far the box that it sticks in is
//! scrolled.
//!
//! Nothing is laid out for a scroll, so no layout knows of these. The first read
//! after a layout or a scroll finds them all (`stick`; Layout.frameOf), and they
//! are offsets of the boxes then, as those of relative positioning are
//! (Tree.offsets): all that is in a box goes with it, and offsetTop says it, as in
//! every browser. The next layout begins with them taken back (`unstick`). What
//! can be scrolled does not depend on them (Tree.relativeOffsetOf): a sticky box
//! stays in what it is in, and the box that it sticks in would have another
//! height with every scroll.
//!
//! Blink finds the shift as its scroller scrolls (StickyPositionScrolling
//! Constraints::ComputeStickyOffset), Gecko too (StickyScrollContainer::
//! UpdatePositions), WebKit where a box is painted or asked for
//! (RenderBoxModelObject::stickyPositionOffset). A page that is read here and
//! painted nowhere is asked for less often than it is scrolled.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const scroll = @import("scroll.zig");
const style_mod = @import("style.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Point = platform.Point;
const Tree = box_tree.Tree;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// Every sticky box of `tree` is where it sticks, as `frame` is scrolled. Out of
/// memory some are where the flow puts them.
pub fn stick(tree: *Tree, frame: fragments.Frame, allocator: Allocator) Allocator.Error!void {
    unstick(tree);
    const Entry = struct { depth: u32, box: Index };
    var few: [16]Entry = undefined;
    const count = tree.sticky.count();
    const entries = if (count <= few.len) few[0..count] else try allocator.alloc(Entry, count);
    defer if (count > few.len) allocator.free(entries);
    for (entries, tree.sticky.keys()) |*entry, box| {
        var depth: u32 = 0;
        var at = tree.get(box).parent;
        while (at != box_tree.none) : (at = tree.get(at).parent) depth += 1;
        entry.* = .{ .depth = depth, .box = box };
    }
    // One in another is where that one moves it, and sticks from there.
    sorting.unstable(Entry, entries, {}, struct {
        fn lessThan(_: void, a: Entry, b: Entry) bool {
            return if (a.depth != b.depth) a.depth < b.depth else a.box < b.box;
        }
    }.lessThan);
    var any = false;
    for (entries) |entry| {
        const by = shiftOf(tree, frame, entry.box);
        if (by.x == 0 and by.y == 0) continue;
        any = true;
        try move(tree, allocator, entry.box, by);
    }
    if (any) for (tree.positioned.keys()) |box| try stay(tree, allocator, box);
}

/// Every box is where the flow puts it.
pub fn unstick(tree: *Tree) void {
    if (tree.sticky.count() == 0) return;
    var i = tree.offsets.count();
    while (i > 0) {
        i -= 1;
        const box = tree.get(tree.offsets.keys()[i]);
        if (box.style.position == .relative) continue;
        box.flags.offset = false;
        tree.offsets.swapRemoveAt(i);
    }
}

fn move(tree: *Tree, allocator: Allocator, index: Index, by: Point) Allocator.Error!void {
    try tree.offsets.put(allocator, index, by);
    tree.get(index).flags.offset = true;
}

/// A fixed box in a sticky one that does not hold it is in the box's flow and
/// nowhere else: it stays where it is placed.
fn stay(tree: *Tree, allocator: Allocator, index: Index) Allocator.Error!void {
    const box = tree.get(index);
    if (box.out_of_flow == .absolute or !box.out_of_flow.isPositioned()) return;
    const holder = tree.containingBlock(index);
    var by: Point = .{};
    var at = box.parent;
    while (at != box_tree.none and at != holder) : (at = tree.get(at).parent) {
        if (tree.get(at).style.position != .sticky) continue;
        const own = tree.offsetOf(at);
        by.x -= own.x;
        by.y -= own.y;
    }
    if (by.x != 0 or by.y != 0) try move(tree, allocator, index, by);
}

/// From an edge to the other, where the layout has it.
const Span = struct {
    from: f64,
    to: f64,

    fn of(from: f64, size: f64) Span {
        return .{ .from = from, .to = from + size };
    }

    /// "The box must be visually shifted to be inward of that sticky view edge,
    /// insofar as it can while its position box remains contained within its
    /// containing block." `view`: what the box that it sticks in shows, less the
    /// insets, where there are any. Where they leave less than the box is long, the
    /// one at the start counts.
    fn shift(self: Span, view: Span, inset: [2]?f64, around: Span, margin: [2]f64) f64 {
        var by: f64 = 0;
        if (inset[1]) |end| {
            const over = self.to - (view.to - end);
            if (over > 0) by = -@min(over, @max(0, self.from - margin[0] - around.from));
        }
        if (inset[0]) |start| {
            const under = view.from + start - (self.from + by);
            if (under > 0) by += @min(under, @max(0, around.to - (self.to + by + margin[1])));
        }
        return by;
    }
};

fn shiftOf(tree: *Tree, frame: fragments.Frame, index: Index) Point {
    const box = tree.get(index);
    const style = box.style;
    var sticks = false;
    for (style.inset) |inset| sticks = sticks or inset.kind != .auto;
    if (!sticks) return .{};
    var scroller = tree.scrolledIn(index);
    while (scroller != box_tree.none and !fragments.isScrollContainer(tree, scroller)) scroller = tree.scrolledIn(scroller);
    const view = viewOf(tree, frame, index, scroller);
    const holder = holderOf(tree, index);
    if (holder == box_tree.none) return .{};
    const around = if (holder == scroller) scrolledArea(tree, scroller) else contentArea(tree, holder);
    // (All of it is on the page, whichever way the lines there run; and how far it goes is of the space that it is in.)
    const space = tree.spaceOf(index);
    const own = tree.onPage(index);
    var margin: [4]f64 = undefined;
    // (The one that is asked for: a block's used one takes what is left of the
    // width of what it is in.)
    for (&margin, space.sidesOut(platform.LayoutLength, style.margin)) |*side, asked| side.* = style_mod.resolveOr(style, asked, around[0].to - around[0].from, 0);
    var inset: [4]?f64 = undefined;
    for (&inset, space.sidesOut(platform.LayoutLength, style.inset), 0..) |*side, asked, i| {
        const along = view[if (i % 2 == 0) 1 else 0];
        side.* = style_mod.resolve(style, asked, along.to - along.from);
    }
    return space.back().point(.{
        .x = Span.of(own.x, own.width).shift(view[0], .{ inset[left], inset[right] }, around[0], .{ margin[left], margin[right] }),
        .y = Span.of(own.y, own.height).shift(view[1], .{ inset[top], inset[bottom] }, around[1], .{ margin[top], margin[bottom] }),
    });
}

/// "The sticky view rectangle" but for the insets: what `scroller`, or the viewport
/// where there is none, shows of its content box, across and down.
fn viewOf(tree: *const Tree, frame: fragments.Frame, index: Index, scroller: Index) [2]Span {
    if (scroller == box_tree.none) {
        const by: Point = if (fragments.inFixedSubtree(tree, index)) .{} else frame.scroll;
        return .{ .of(by.x, frame.viewport.width), .of(by.y, frame.viewport.height) };
    }
    const content = contentArea(tree, scroller);
    const by = if (frame.positions) |positions| scroll.positionOf(tree, positions, scroller) else Point{};
    return .{
        .{ .from = content[0].from + by.x, .to = content[0].to + by.x },
        .{ .from = content[1].from + by.y, .to = content[1].to + by.y },
    };
}

/// The box that box `index` stays in, its containing block (CSS 2 10.1): not an
/// inline or an anonymous box, and of the parts of a table the table.
fn holderOf(tree: *const Tree, index: Index) Index {
    var at = tree.containingBlock(index);
    while (at != box_tree.none) : (at = tree.containingBlock(at)) {
        const box = tree.get(at);
        if (!box.isFrame() or box.kind == .anonymous_block) continue;
        if (tree.get(index).style.display.box == .internal and box.style.display.box == .internal) continue;
        break;
    }
    return at;
}

fn contentArea(tree: *const Tree, index: Index) [2]Span {
    const box = tree.get(index);
    const border = tree.borderOf(index);
    const content = if (box.isFrame()) fragments.contentBox(tree, index) else platform.Rect{};
    const own = tree.cornerOf(index).at(border[left], border[top]).rect(content);
    return .{ .of(own.x, own.width), .of(own.y, own.height) };
}

/// All that is in scroll container `index`, less its paddings: what a box right in
/// it stays in.
fn scrolledArea(tree: *Tree, index: Index) [2]Span {
    const width, const height, _ = fragments.scrollingArea(tree, index);
    const padding = tree.spaceOf(index).sidesOut(f64, tree.ownPaddings(index));
    const content = contentArea(tree, index);
    return .{
        .{ .from = content[0].from, .to = content[0].from + @max(content[0].to - content[0].from, width - padding[left] - padding[right]) },
        .{ .from = content[1].from, .to = content[1].from + @max(content[1].to - content[1].from, height - padding[top] - padding[bottom]) },
    };
}

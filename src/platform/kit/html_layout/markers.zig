//! The marker that stands beside a list item (`list-style-position: outside`), which has no box of its own (box_tree.zig `Builder.meet`): where it is, and how large, for whoever asks what is at a
//! point, how large it is, or paints it. "The marker box is outside the principal block box" (CSS 2 12.5.1), on the side on which the item's lines begin and on the baseline of its first one.
//!
//! A click on it is one on the item (CSS Pseudo-Elements 4; GitHub #1750): from its outer end to the item, with what is between the two, as in Firefox 162. In Chrome 160 and Safari 27.3 the seven
//! pixels between a symbol and its item are nobody's.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const fragments = @import("fragments.zig");
const page_text = @import("page_text.zig");
const replaced = @import("replaced.zig");
const scroll = @import("scroll.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const turn = @import("turn.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Rect = platform.Rect;

/// A marker beside its item.
pub const Beside = struct {
    /// How wide what it shows is, and how far that is from the item.
    width: f64,
    gap: f64,
    /// How far it goes above the baseline of the item's first line and below it.
    above: f64,
    below: f64,
};

/// That of list item `index`; null where none is beside it.
pub fn of(asked: page_text.Asked, index: Index) ?Beside {
    const tree = asked.tree;
    const reader = asked.reader;
    const box = tree.get(index);
    if (!box.style.display.list_item) return null;
    const node = (reader.source.markerOf orelse return null)(reader.source.context, box.node);
    if (node.id == 0) return null;
    var style: platform.LayoutStyle = .{};
    if (!reader.style(node, &style) or style.list_style_position != .outside or style.display.box == .none) return null;
    const space = tree.spaceOf(tree.insideOf(index));
    const lines = box_tree.Marker.of(&style, space) orelse return null;
    const font: text_metrics.Font = .of(&style);
    var width: f64 = 0;
    // (The style, and its pictures, are the source's until it is asked again.)
    const pictures = style_mod.picturesOf(&style);
    for (pictures) |*picture| width += replaced.ownWidth(&turn.pictureIn(picture.size, space), space);
    const has_picture = pictures.len != 0;
    const text = if (style.text_transform == .none) reader.text(node) else reader.shownText(node, .none).shown;
    width += font.width(text);
    if (text.len != 0) return .{ .width = width, .gap = 0, .above = lines.above, .below = lines.below };
    // (That of a `list-style-image` has a margin towards the item, one of a `content` none: dom.layout_source `markerRoom`.)
    if (has_picture) return .{ .width = width, .gap = @max(style.margin[style_mod.left].px, style.margin[style_mod.right].px, 0), .above = lines.above, .below = lines.below };
    // A symbol: as large as it is painted (src/picture/box/controls.zig `bullet`), with the pixel that it has on each side.
    const two_thirds = @floor(font.wholeAscent() * 2 / 3);
    const side = @floor((two_thirds + 1) / 2) + 2;
    return .{ .width = side, .gap = @max(0, two_thirds + 8 - side), .above = lines.above, .below = lines.below };
}

/// Where the marker of list item `index` is, with what is between the two, from the corner of the item's border box, as the space has it that the item is in; null where a point on it is not on
/// the item.
pub fn reachOf(asked: page_text.Asked, index: Index) Allocator.Error!?Rect {
    const tree = asked.tree;
    // (What the item clips is all that stands beside it.)
    if (scroll.shows(tree, index, tree.sizeOf(index)) != null and tree.get(index).parent != box_tree.none) return null;
    const own = of(asked, index) orelse return null;
    const space = tree.spaceOf(tree.insideOf(index));
    const page_place = fragments.placeOf(tree, asked.frame, index);
    const place = seenFrom(space, page_place);
    const box = tree.get(index);
    const border = space.sidesIn(f64, tree.spaceOf(index).sidesOut(f64, tree.borderOf(index)));
    const padding = space.sidesIn(f64, tree.spaceOf(index).sidesOut(f64, box.padding));
    const baseline = try firstBaseline(asked, index) orelse place.y + border[0] + padding[0] + block.loneLine(tree, index).above;
    const width = own.width + own.gap;
    const rect: Rect = .{ .x = if (box.style.direction == .rtl) place.x + place.width else place.x - width, .y = baseline - own.above, .width = width, .height = own.above + own.below };
    const on_page = if (space.isNone()) rect else space.rect(rect);
    const there = seenFrom(tree.spaceOf(index), on_page);
    const corner = seenFrom(tree.spaceOf(index), page_place);
    return .{ .x = there.x - corner.x, .y = there.y - corner.y, .width = there.width, .height = there.height };
}

fn seenFrom(space: turn.Turn, rect: Rect) Rect {
    return if (space.isNone()) rect else space.back().rect(rect);
}

/// The baseline of the first line that is in box `index`, as its lines have it; null where it has none.
pub fn firstBaseline(asked: page_text.Asked, index: Index) Allocator.Error!?f64 {
    const tree = asked.tree;
    var at = tree.get(index).first_child;
    while (at != box_tree.none) {
        const box = tree.get(at);
        const is_in_flow = box.out_of_flow == .no;
        if (is_in_flow and box.kind == .text) {
            const lines = try asked.linesOf(at);
            if (lines.len != 0) return lines[0].top + lines[0].baseline;
        } else if (is_in_flow and box.kind == .atomic_inline) {
            // (It is on the line somewhere, not always on the baseline: that is what the block has whose line it is.)
            var holder = box.parent;
            while (holder != index and tree.get(holder).kind == .inline_box) holder = tree.get(holder).parent;
            if (tree.get(holder).baselineOrNull()) |down| return seenFrom(tree.spaceOf(holder), fragments.placeOf(tree, asked.frame, holder)).y + down;
            const place = seenFrom(tree.spaceOf(at), fragments.placeOf(tree, asked.frame, at));
            return place.y + (box.baselineOrNull() orelse place.height);
        } else if (is_in_flow and box.first_child != box_tree.none and (at == tree.turnedIn(index) or tree.turnedIn(at) == box_tree.none)) {
            at = box.first_child;
            continue;
        }
        while (tree.get(at).next_sibling == box_tree.none) {
            at = tree.get(at).parent;
            if (at == index or at == box_tree.none) return null;
        }
        at = tree.get(at).next_sibling;
    }
    return null;
}

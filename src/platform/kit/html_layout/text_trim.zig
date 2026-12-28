//! `text-box-trim` (CSS Inline 3 6): the first line of a block container, or its last one, begins or ends at an edge of its letters - the top of its capitals, the
//! baseline - and what is above or below that, the leading and the room for accents, is over the edge of its content box.
//!
//! Which boxes have that done to their first or last line is asked from the top down, as they are laid out: of the box itself, and of the block that it begins or ends,
//! "if there is intervening non-zero padding or borders, there is no effect" (6.2). Each box keeps what it was laid out with (`Tree.trims`), and is laid out again where
//! that is another. The edge is by the block that the line is in. (Blink has it in the constraint space of each block, ConstraintSpace::ShouldTextBoxTrimNodeStart, and
//! lays a block out twice whose last child turns out to have no line; WebKit in the state of the block formatting context, BlockLayoutState::TextBoxTrim, and
//! takes it off afterwards at the end; Gecko in ReflowInput's flags. Read for the design; no code taken.)

const std = @import("std");
const platform = @import("platform");
const block = @import("block.zig");
const box_tree = @import("box_tree.zig");
const text_metrics = @import("text_metrics.zig");

const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const none = box_tree.none;
const top = 0;
const bottom = 2;

/// Which ends of a box's contents are trimmed.
pub const Sides = packed struct(u2) { start: bool = false, end: bool = false };

/// What of box `index`, whose paddings are known, is trimmed.
pub fn sidesOf(ctx: *const block.Context, index: Index) Sides {
    const tree = ctx.tree;
    const box = tree.get(index);
    if (!isBlockContainer(box)) return .{};
    var sides: Sides = .{ .start = box.style.text_box.trims_start, .end = box.style.text_box.trims_end };
    if ((sides.start and sides.end) or !box.isBlockLevel() or !box.inFlow() or box.parent == none or box.part() == .cell) return sides;
    const around = tree.frameOf(index);
    if (around == none) return sides;
    const given = tree.trims.get(around) orelse return sides;
    const border = box.border();
    if (given.start and !sides.start and border[top] == 0 and box.padding[top] == 0) sides.start = isAtEnd(ctx, around, index, .start);
    if (given.end and !sides.end and border[bottom] == 0 and box.padding[bottom] == 0) sides.end = isAtEnd(ctx, around, index, .end);
    return sides;
}

/// "This property does not apply to, or propagate through, flex, grid, or table formatting contexts" (6.2).
fn isBlockContainer(box: *const box_tree.Box) bool {
    if (box.replaced != .no or box.isItemContainer() or !box.isFrame()) return false;
    return switch (box.part()) {
        .none, .caption, .cell => true,
        else => false,
    };
}

/// Whether no line of `around` comes before box `index` in it, or behind it.
fn isAtEnd(ctx: *const block.Context, around: Index, index: Index, side: enum { start, end }) bool {
    const tree = ctx.tree;
    var at = index;
    // counted walk: `frameOf` goes up the same way.
    while (at != around) {
        const parent = tree.get(at).parent;
        if (side == .start) {
            var it = tree.children(parent);
            while (it.next()) |child| {
                if (child == at) break;
                if (mayHaveLine(ctx, child)) return false;
            }
        } else {
            var next = tree.get(at).next_sibling;
            while (next != none) : (next = tree.get(next).next_sibling) if (mayHaveLine(ctx, next)) return false;
        }
        at = parent;
    }
    return true;
}

/// Whether some line of the block container around box `index`, or of a block in that, is there for what is in this box.
fn mayHaveLine(ctx: *const block.Context, index: Index) bool {
    const tree = ctx.tree;
    var at = index;
    while (true) {
        const box = tree.get(at);
        const is_in_flow = box.inFlow();
        if (is_in_flow) switch (box.kind) {
            .atomic_inline, .line_break => return true,
            .text => {
                const text = box_tree.shownOf(tree, ctx.reader, at).shown;
                const collapses = box.style.white_space_collapse == .collapse or box.style.white_space_collapse == .preserve_breaks;
                if (if (collapses) std.mem.indexOfNone(u8, text, " \t\n\r") != null else text.len != 0) return true;
            },
            else => {
                if (box.replaced != .no or block.isTable(box.style)) return true;
            },
        };
        if (is_in_flow and box.first_child != none) {
            at = box.first_child;
            continue;
        }
        // counted walk: up to where it began.
        while (at != index and tree.get(at).next_sibling == none) at = tree.get(at).parent;
        if (at == index) return false;
        at = tree.get(at).next_sibling;
    }
}

/// How much of a line that goes `above` its baseline and `below` it is before the edge at which its block begins, and how much behind the one at which it ends. `over_is_last`: the over side of its
/// lines is that where the next one is (`Turn.overIsLast`), so that the first of the two has the edge under its letters.
pub fn cutsOf(style: *const LayoutStyle, font: text_metrics.Font, above: f64, below: f64, over_is_last: bool) [2]f64 {
    const edges = edgesOf(style, font);
    const over = above - edges[0];
    const under = below - edges[1];
    return if (over_is_last) .{ under, over } else .{ over, under };
}

/// How far the edge that `style` names at the start of its lines is above the baseline of `font`, and the one at the end below it (5.1, `<text-edge>`).
pub fn edgesOf(style: *const LayoutStyle, font: text_metrics.Font) [2]f64 {
    const ascent = font.ascent();
    const descent = font.descent();
    // (The em box: what a font says of it as a part of its own height, in which Blink has it too, SimpleFontData::NormalizedTypoAscent.)
    const em = if (ascent + descent > 0) style.font_size / (ascent + descent) else 1;
    // (On a line that goes by its middle both are from there.)
    const middle = if (font.central) font.centre() else 0;
    return .{
        switch (style.text_box.over) {
            .text, .alphabetic => ascent,
            .ideographic, .ideographic_ink => ascent * em,
            .cap => font.capHeight() - middle,
            .ex => font.xHeight() - middle,
        },
        switch (style.text_box.under) {
            .text, .cap, .ex => descent,
            .ideographic, .ideographic_ink => descent * em,
            .alphabetic => middle,
        },
    };
}

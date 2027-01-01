//! `field-sizing: content` (CSS Forms 1 7.1; GitHub #1769): "The UA must determine the element's intrinsic size based on its content, and must ignore any default preferred size defined by the host
//! language", which `size`, `cols` and `rows` are. A field is as wide as the text that it shows, or as its hint where it has none; a text area as wide as its longest line where there is room, as a
//! block that shrinks to its contents, and as high as the lines are that it has in the width that it comes to.
//!
//! The text is no box of the page (control_text.zig), so it is laid out here to be measured, when the control is laid out and once more in the width that it gets. What it came to is kept with the
//! box until its text or its font is another (`Tree.relabel`).
//!
//! Chrome 160, Firefox 162 and Safari 27.3 have all of this alike but for a pixel: an empty control has room for its caret (a pixel in Chrome, two in Safari, none in Firefox); a hint in a larger
//! font makes a field as high as a line of that font.

const std = @import("std");
const platform = @import("platform");
const block = @import("block.zig");
const box_tree = @import("box_tree.zig");
const control_text = @import("control_text.zig");
const inline_layout = @import("inline.zig");
const replaced = @import("replaced.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Text = text_metrics.Text;

/// What the text of one came to.
pub const Fitted = struct {
    /// How wide its longest line is, and the widest part of it that no line may end in.
    most: f64,
    least: f64,
    /// In a content box so wide it was so high last. (Of a field, which has one line: how high that is at the least.)
    width: f64 = std.math.nan(f64),
    height: f64 = 0,
};

/// Room for the caret of an empty one.
const caret = 1;
/// A number has room for its two arrows behind it, whatever its font: 11px in Chrome 160, 12px in Safari 27.3 and 18px in Firefox 162. (Where it shows its hint Chrome has none, and the field grows by them
/// with the first digit: here they have their room then too, as in Firefox.)
const arrows = 11;

/// Whether `box` is as large as the text that it shows. (A drop-down box is as wide as its label: `Tree.naturalOf`.)
pub fn isFitted(box: *const Box) bool {
    return box.style.fits_contents and control_text.isControl(box);
}

/// Whether how high it is, is of how wide it is.
pub fn wraps(box: *const Box) bool {
    return box.style.fits_contents and box.replaced == .textarea;
}

/// The natural size of control `index` in a content box that has room for `room`; null: as much as it needs.
pub fn naturalOf(ctx: *block.Context, index: Index, room: ?f64) Allocator.Error!platform.NaturalSize {
    const own = try fittedOf(ctx, index);
    const box = ctx.tree.get(index);
    const width = if (!wraps(box)) own.most else switch (box.style.width.kind) {
        .min_content => own.least,
        .max_content => own.most,
        else => if (room) |most| @min(own.most, @max(own.least, most)) else own.most,
    };
    return naturalIn(ctx, index, width);
}

/// The same in a content box `width` wide.
pub fn naturalIn(ctx: *block.Context, index: Index, width: f64) Allocator.Error!platform.NaturalSize {
    const own = try fittedOf(ctx, index);
    const box = ctx.tree.get(index);
    if (wraps(box) and own.width != width) {
        const height = if (style_mod.holdsHeight(box.style)) @max(0, box.style.contain_intrinsic_height) else (try measured(ctx, index, width)).height;
        const again = ctx.tree.fitted.getPtr(index).?;
        again.width = width;
        again.height = height;
        return .{ .has_width = true, .has_height = true, .width = width, .height = height };
    }
    return .{ .has_width = true, .has_height = true, .width = width, .height = own.height };
}

/// How wide its contents are, at the least and at the most.
pub fn widthsOf(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const own = try fittedOf(ctx, index);
    return .{ .min = own.least, .max = own.most };
}

/// The size of what it shows as it was measured last; null where it was not yet.
pub fn known(tree: *const box_tree.Tree, index: Index) ?platform.NaturalSize {
    const own = tree.fitted.get(index) orelse return null;
    return .{ .has_width = true, .has_height = true, .width = if (std.math.isNan(own.width)) own.most else own.width, .height = own.height };
}

fn fittedOf(ctx: *block.Context, index: Index) Allocator.Error!*Fitted {
    if (ctx.tree.fitted.getPtr(index)) |own| return own;
    var out: Fitted = undefined;
    const box = ctx.tree.get(index);
    const style = box.style;
    const most = try measured(ctx, index, platform.max_layout_length);
    const room: f64 = if (box.replaced == .text_input and std.ascii.eqlIgnoreCase((try ctx.reader.attribute(box.node, "type")) orelse "", "number")) arrows else 0;
    out = .{ .most = @max(caret, most.width) + room, .least = @max(caret, most.width) + room };
    if (wraps(box)) out.least = @max(caret, (try measured(ctx, index, null)).width) else out.height = most.height;
    // (With size containment it is as if it showed nothing, and had no room for a caret either: CSS Contain 2 3.1; Chrome 159 and Firefox 161. A number keeps the room of its arrows in Firefox.)
    if (style_mod.holdsWidth(style)) out.most, out.least = .{ @max(0, style.contain_intrinsic_width), @max(0, style.contain_intrinsic_width) };
    if (style_mod.holdsHeight(style)) out.height = @max(0, style.contain_intrinsic_height);
    try ctx.tree.fitted.put(ctx.allocator, index, out);
    return ctx.tree.fitted.getPtr(index).?;
}

/// How wide and how high the lines are that the text of control `index` has in `width`; null: where each ends as soon as it may.
fn measured(ctx: *block.Context, index: Index, room: ?f64) Allocator.Error!platform.Size {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const allocator = scratch.allocator();
    const box = ctx.tree.get(index);
    // (Asked before its text, which is that hint in an empty text area, and nothing more is said of it there. The source has either until it is asked again.)
    var hint: LayoutStyle = .{};
    const shown = if (ctx.reader.source.fieldHint) |ask| ask(ctx.reader.source.context, box.node, &hint).slice() else "";
    const width = room orelse 0;
    var values = control_text.styleOf(box);
    // What `break-word` lets a line end in is not counted there, as what `anywhere` does is (CSS Text 3 5.5).
    if (room == null and values.overflow_wrap == .break_word) values.overflow_wrap = .normal;
    values.fonts = box.style.fonts;
    if (shown.len == 0) {
        const text: Text = if (box.style.text_transform == .none) .same(ctx.reader.text(box.node)) else ctx.reader.shownText(box.node, .none);
        return linesOf(ctx, allocator, &text, &values, width);
    }
    const own = try allocator.dupe(u8, shown);
    var its = control_text.hintStyleOf(box, &hint);
    its.fonts = hint.fonts;
    if (room == null and its.overflow_wrap == .break_word) its.overflow_wrap = .normal;
    var size = try linesOf(ctx, allocator, &.same(own), &its, width);
    if (box.replaced == .text_input) {
        if (hint.font_size != box.style.font_size) size.height = text_metrics.Font.of(&hint).normalLineHeight();
        return size;
    }
    // (A text area has a line of its own font too, for what is typed.)
    size.height = @max(size.height, (try linesOf(ctx, allocator, &.same(""), &values, width)).height);
    return size;
}

fn linesOf(ctx: *block.Context, allocator: Allocator, text: *const Text, values: *const LayoutStyle, width: f64) Allocator.Error!platform.Size {
    var lines: std.ArrayList(inline_layout.TextLine) = .empty;
    defer lines.deinit(ctx.allocator);
    var contexts: block.Scratch = .init(ctx.allocator);
    defer contexts.deinit();
    const height = try control_text.layLines(.{ .reader = .{ .source = ctx.reader.source, .scratch = allocator }, .scratch = allocator, .contexts = &contexts, .viewport = ctx.viewport, .quirks = ctx.quirks }, text, values, width, .{ .allocator = ctx.allocator, .list = &lines });
    var out: platform.Size = .{ .width = 0, .height = height };
    for (lines.items) |*line| out.width = @max(out.width, line.right - line.left);
    return out;
}

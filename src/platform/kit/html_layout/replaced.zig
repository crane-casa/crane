//! Replaced elements and form controls (HTML 15.4 and 15.5; CSS 2 10.3.2
//! and 10.6.2; CSS Sizing 4 aspect-ratio): the content box's size from the
//! computed width and height, the natural size and ratio, and HTML's
//! defaults where there is neither.
//!
//! The form controls' default sizes are Chrome 160's on Linux, whose fonts
//! text_metrics.zig has; the rules for them are Blink's (read, no code taken).
//! A text field is as wide as `size` average characters, and what its widest
//! one is wider than that (LayoutTextControlSingleLine::
//! PreferredContentLogicalWidth), a textarea as `cols` characters and a 15 px
//! scrollbar, `rows` lines high. A field for a date or a time is as wide as
//! what it says in English and the button of its picker. A drop-down box is as
//! wide as its widest option's label, 4 px before it and 16 for the arrow, and
//! a list box as its widest row and a scrollbar (GitHub #1050).

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");

const Box = box_tree.Box;

/// The used content size of replaced `box`, given its containing block and
/// its own natural size (Tree.naturals; null: none). `border_extra_h`/`_v`:
/// what box-sizing: border-box takes off a size.
pub fn contentSize(box: *const Box, own: ?platform.NaturalSize, cb_width: f64, cb_height: ?f64, extra_h: f64, extra_v: f64, block_level: bool) struct { f64, f64 } {
    const style = box.style;
    const natural = naturalOf(box, own);
    var ratio: ?f64 = if (natural.ratio > 0) natural.ratio else if (natural.has_width and natural.has_height and natural.height > 0) natural.width / natural.height else null;
    if (style.aspect_ratio > 0 and !(style.aspect_ratio_auto and ratio != null)) ratio = style.aspect_ratio;
    const specified_w = style_mod.contentSize(style, style.width, cb_width, extra_h);
    const specified_h = style_mod.contentSize(style, style.height, cb_height, extra_v);
    var w: f64 = undefined;
    var h: f64 = undefined;
    if (specified_w) |sw| {
        w = sw;
        h = specified_h orelse if (ratio) |r| sw / r else if (natural.has_height) natural.height else 150;
    } else if (specified_h) |sh| {
        h = sh;
        w = if (ratio) |r| sh * r else if (natural.has_width) natural.width else 300;
    } else if (natural.has_width and natural.has_height) {
        w = natural.width;
        h = natural.height;
    } else if (natural.has_width) {
        w = natural.width;
        h = if (ratio) |r| natural.width / r else 150;
    } else if (natural.has_height) {
        h = natural.height;
        w = if (ratio) |r| natural.height * r else 300;
    } else if (ratio) |r| {
        // CSS 2 10.3.2's suggestion: the containing block's width.
        w = if (block_level) cb_width - extra_h else 300;
        h = w / r;
    } else {
        w = 300;
        h = 150;
    }
    // A ratio, and a natural size, has no end.
    w = style_mod.clamp(style, style_mod.bounded(w), style.min_width, style.max_width, cb_width, extra_h);
    h = style_mod.clamp(style, style_mod.bounded(h), style.min_height, style.max_height, cb_height, extra_v);
    return .{ @max(0, w), @max(0, h) };
}

/// How far below the top of its border box a form control's baseline is, by
/// which it stands on a line (HTML 15.5 leaves it to the user agent); null for
/// one that stands on its bottom margin edge as an image does (CSS 2 10.8.1).
///
/// A field and a drop-down box: their one line's, which is in the middle of the
/// content box, higher than it or lower. A file's: its line's, at the top. A
/// colour's: the content box's bottom edge. A box to tick stands on its own edge,
/// whatever its margins are, unless the page draws it (`appearance: none`). Chrome 159, Firefox 161 and Safari 27.3 have all of
/// these, but for a pixel or two of a box to tick in the last two; a textarea
/// has its margin edge in Chrome and Safari.
pub fn baseline(box: *const Box, own: ?platform.NaturalSize, content_height: f64) ?f64 {
    const border = box.border();
    const start = border[style_mod.top] + box.padding[style_mod.top];
    const font = text_metrics.Font.of(box.style);
    const in_the_middle = start + (content_height - font.ascent() - font.descent()) / 2 + font.ascent();
    return switch (box.replaced) {
        .text_input, .date_input, .file => in_the_middle,
        .select => if (own != null and isListBox(own.?)) null else in_the_middle,
        .color => start + content_height,
        .checkbox, .radio => if (box.style.appearance_none) null else start + content_height + box.padding[style_mod.bottom] + border[style_mod.bottom],
        else => null,
    };
}

/// The natural size a replaced element is sized from: its own (an image's
/// decoded size, a canvas's bitmap) or HTML's and Chrome's defaults for the
/// kind.
pub fn naturalOf(box: *const Box, own: ?platform.NaturalSize) platform.NaturalSize {
    const font = text_metrics.Font.of(box.style);
    const line = style_mod.lineHeight(box.style, font);
    // HTML 15.5.3: a field's line is "no smaller than what the used value would
    // be for 'line-height: normal'".
    const field_line = @max(line, font.normalLineHeight());
    const natural: platform.NaturalSize = own orelse .{};
    return switch (box.replaced) {
        .no => .{},
        .image, .image_input => if (natural.has_width or natural.has_height or natural.ratio > 0) natural else .{ .has_width = true, .has_height = true },
        .svg => if (natural.has_width or natural.has_height or natural.ratio > 0) natural else .{},
        .video => if (natural.has_width and natural.has_height) natural else sized(300, 150),
        .canvas => natural,
        .iframe, .embed, .object => sized(300, 150),
        .audio => sized(300, 54),
        // HTML 15.5.3, "converting a character width to pixels".
        .text_input => sized(natural.width * font.averageAdvance() + @max(0, font.widestAdvance() - font.averageAdvance()), field_line),
        .date_input => blk: {
            const field = date_fields.all[@trunc(natural.width)];
            break :blk sized(field.characters * font.advance('0') + field.beside, @max(field_line + 2, field.least_height));
        },
        // Room for 34 characters, its button's among them (LayoutFileUploadControl).
        .file => sized(@ceil(34 * font.advance('0')), @max(line, font.normalLineHeight() + 2 * file_button_edge)),
        .textarea => sized(@ceil(natural.width * font.advance('0')) + scrollbar, natural.height * line),
        // (`labels` has its width.)
        .select => if (isListBox(natural)) blk: {
            // CSS Sizing of a row: Blink's `option { min-block-size: 1.2em; padding: 0 2px 1px }`.
            // (An option's own line, whatever the select's is.)
            const least = 1.2 * box.style.font_size;
            break :blk sized(natural.width + scrollbar, natural.height * if (natural.width > 0) @max(font.normalLineHeight(), least) + 1 else least);
        } else blk: {
            // (Without the font's line gap, which `line-height: normal` has.)
            const label = if (box.style.line_height.kind == .normal) font.ascent() + font.descent() else line;
            break :blk if (box.style.appearance_none) sized(natural.width, label) else sized(natural.width + drop_down_start + drop_down_end, label + 2);
        },
        .checkbox, .radio => sized(13, 13),
        .range => sized(129, 16),
        .color => sized(44, 23),
        .meter => sized(80, 16),
        .progress => sized(160, 16),
    };
}

/// The fields for a date or a time: the characters that one says in English
/// ("mm/dd/yyyy", "--:-- --"), how many px its picker's button and what is around
/// its parts take beside them, and how high that button is where it is higher than
/// a line: Chrome's fields less those.
pub const date_fields = struct {
    const Field = struct { kind: []const u8, characters: f64, beside: f64, least_height: f64 = 0 };
    const all = [_]Field{
        .{ .kind = "date", .characters = 10, .beside = 40 },
        .{ .kind = "month", .characters = 14, .beside = 38 },
        .{ .kind = "week", .characters = 13, .beside = 38 },
        .{ .kind = "time", .characters = 8, .beside = 35, .least_height = 20 },
        .{ .kind = "datetime-local", .characters = 19, .beside = 54 },
    };

    /// Which of them an input of type `kind` is.
    pub fn indexOf(kind: []const u8) ?usize {
        return for (all, 0..) |field, i| (if (std.ascii.eqlIgnoreCase(kind, field.kind)) break i) else null;
    }
};

const scrollbar = 15;
/// The padding and the border of a file field's button, above its line.
const file_button_edge = 3;
/// What a drop-down box has before its label, and after it with the arrow.
const drop_down_start = 4;
const drop_down_end = 16;

/// Whether a select is a list box, of `natural.height` rows; a drop-down box has
/// 0 (HTML 15.5.16).
fn isListBox(natural: platform.NaturalSize) bool {
    return natural.height > 0;
}

/// How wide the widest of `labels` is, those of the options and groups of the
/// select `box` as the source says them (LayoutSource.text), in its own font:
/// in a drop-down box the options' alone, whichever is shown, and no group's,
/// which only the list shows that it opens (Chrome, Firefox and Safari; HTML
/// 15.5.16 names both).
pub fn widthOfLabels(box: *const Box, own: platform.NaturalSize, labels: []const u8, scratch: std.mem.Allocator) std.mem.Allocator.Error!f64 {
    const style = box.style;
    const font = text_metrics.Font.of(style);
    var widest: f64 = 0;
    var lines = std.mem.splitScalar(u8, labels, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const kind = line[0];
        const label = try text_metrics.transformed(scratch, line[1..], style.text_transform);
        if (!isListBox(own)) {
            if (kind == platform.LayoutLabel.group) continue;
            // One in a group stands to the right of the group's label.
            const indent: f64 = if (kind == platform.LayoutLabel.option_in_group) font.width("    ") else 0;
            widest = @max(widest, @ceil(indent + font.width(label)));
            continue;
        }
        // The rows' own padding; a group's label is bold.
        widest = @max(widest, switch (kind) {
            platform.LayoutLabel.group => bold: {
                var heavier = style.*;
                heavier.font_weight = 700;
                break :bold text_metrics.Font.of(&heavier).width(label);
            },
            platform.LayoutLabel.option_in_group => 20 + font.width(label) + 2,
            else => 2 + font.width(label) + 2,
        });
    }
    return widest;
}

fn sized(width: f64, height: f64) platform.NaturalSize {
    return .{ .has_width = true, .has_height = true, .width = width, .height = height };
}

const testing = std.testing;

test "an image with only a natural size is that size; with a width, the ratio sets the height" {
    var style: platform.LayoutStyle = .{};
    const natural: platform.NaturalSize = .{ .has_width = true, .has_height = true, .width = 200, .height = 100 };
    var box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .image };
    try testing.expectEqual(@as(f64, 200), contentSize(&box, natural, 800, null, 0, 0, false)[0]);
    try testing.expectEqual(@as(f64, 100), contentSize(&box, natural, 800, null, 0, 0, false)[1]);
    style.width = platform.LayoutLength.fixed(50);
    try testing.expectEqual(@as(f64, 25), contentSize(&box, natural, 800, null, 0, 0, false)[1]);
    style.width = platform.LayoutLength.percentage(50);
    try testing.expectEqual(@as(f64, 400), contentSize(&box, natural, 800, null, 0, 0, false)[0]);
    box.replaced = .iframe;
    style.width = .{};
    try testing.expectEqual(@as(f64, 300), contentSize(&box, natural, 800, null, 0, 0, false)[0]);
    try testing.expectEqual(@as(f64, 150), contentSize(&box, natural, 800, null, 0, 0, false)[1]);
}

test "a text field of size 20 at 13.33px is Chrome's 177px of content" {
    var style: platform.LayoutStyle = .{};
    @memcpy(style.font_family[0..5], "arial");
    style.font_family_len = 5;
    style.font_size = 13.333333;
    const natural: platform.NaturalSize = .{ .width = 20 };
    const box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .text_input };
    try testing.expectEqual(@as(f64, 177), contentSize(&box, natural, 800, null, 0, 0, false)[0]);
}

//! Replaced elements and form controls (HTML 15.4 and 15.5; CSS 2 10.3.2
//! and 10.6.2; CSS Sizing 4 aspect-ratio): the content box's size from the
//! computed width and height, the natural size and ratio, and HTML's
//! defaults where there is neither.
//!
//! The form controls' default sizes are Chrome's on Linux (the harness's
//! reference), measured from its own boxes in the geo_compare baseline
//! (wpt-results/lanes/geo1/baseline/chrome-1.jsonl): a text field of
//! size=20 is 177 px of content at 13.33 px (Blink's
//! LayoutTextControlSingleLine::PreferredContentLogicalWidth: size times
//! the average character width, plus the maximum character width less the
//! average - read for the rule, no code taken), a textarea of cols=20
//! rows=2 182 x 36 with its border and padding (cols times the average
//! character width of its monospace face, plus a 15 px scrollbar; rows
//! times its line height), a checkbox and a radio 13 x 13.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");

const Box = box_tree.Box;

/// The used content size of replaced `box`, given its containing block and
/// its own natural size (Tree.naturals; null: none). `cb_width`: null where no
/// percentage of it counts, in the size that its contents take. `border_extra_h`/
/// `_v`: what box-sizing: border-box takes off a size.
pub fn contentSize(box: *const Box, own: ?platform.NaturalSize, cb_width: ?f64, cb_height: ?f64, extra_h: f64, extra_v: f64, block_level: bool) struct { f64, f64 } {
    const style = box.style;
    const natural = naturalOf(box, own);
    var ratio: ?f64 = if (natural.ratio > 0) natural.ratio else if (keepsRatio(box.replaced) and natural.has_width and natural.has_height and natural.width > 0 and natural.height > 0) natural.width / natural.height else null;
    if (style.aspect_ratio > 0 and !(style.aspect_ratio_auto and ratio != null)) ratio = style.aspect_ratio;
    // CSS 2 10.4 and 10.7: the least and the largest of each, the least winning.
    const least: [2]f64 = .{ style_mod.clamp(style, 0, style.min_width, .{ .kind = .none }, cb_width, extra_h), style_mod.clamp(style, 0, style.min_height, .{ .kind = .none }, cb_height, extra_v) };
    const most: [2]f64 = .{
        @max(least[0], style_mod.clamp(style, platform.max_layout_length, .{}, style.max_width, cb_width, extra_h)),
        @max(least[1], style_mod.clamp(style, platform.max_layout_length, .{}, style.max_height, cb_height, extra_v)),
    };
    const held = struct {
        fn at(value: f64, low: f64, high: f64) f64 {
            return @max(low, @min(high, style_mod.bounded(value)));
        }
    }.at;
    const specified_w = style_mod.contentSize(style, style.width, cb_width, extra_h);
    const specified_h = style_mod.contentSize(style, style.height, cb_height, extra_v);
    if (specified_w) |sw| {
        const w = held(sw, least[0], most[0]);
        const h = specified_h orelse if (ratio) |r| w / r else if (natural.has_height) natural.height else 150;
        return .{ w, held(h, least[1], most[1]) };
    }
    if (specified_h) |sh| {
        const h = held(sh, least[1], most[1]);
        const w = if (ratio) |r| h * r else if (natural.has_width) natural.width else 300;
        return .{ held(w, least[0], most[0]), h };
    }
    const r = ratio orelse return .{
        held(if (natural.has_width) natural.width else 300, least[0], most[0]),
        held(if (natural.has_height) natural.height else 150, least[1], most[1]),
    };
    const w: f64, const h: f64 = if (natural.has_width) .{ natural.width, natural.width / r } else if (natural.has_height) .{ natural.height * r, natural.height } else around: {
        // CSS 2 10.3.2's suggestion: the containing block's width.
        const all = if (block_level and cb_width != null) @max(0, cb_width.? - extra_h) else 300;
        break :around .{ all, all / r };
    };
    return withinLimits(style_mod.bounded(w), style_mod.bounded(h), least, most);
}

/// Whether the ratio of its natural size is one that it has (HTML 15.4.1): a
/// picture's is. A control, a frame and an audio's controls have a default size
/// and no ratio.
fn keepsRatio(kind: box_tree.Replaced) bool {
    return switch (kind) {
        .image, .image_input, .video, .canvas => true,
        // (An svg element that has one says so: `NaturalSize.ratio`.)
        else => false,
    };
}

/// The table of CSS 2 10.4: `w` by `h`, neither of which the page says, held to
/// the least and the largest of each with their ratio kept as far as those let
/// it be.
fn withinLimits(w: f64, h: f64, least: [2]f64, most: [2]f64) struct { f64, f64 } {
    const wide = w > most[0];
    const narrow = w < least[0];
    const high = h > most[1];
    const low = h < least[1];
    if (wide and high) return if (most[0] / w <= most[1] / h) .{ most[0], @max(least[1], most[0] * h / w) } else .{ @max(least[0], most[1] * w / h), most[1] };
    if (narrow and low) return if (least[0] / w <= least[1] / h) .{ @min(most[0], least[1] * w / h), least[1] } else .{ least[0], @min(most[1], least[0] * h / w) };
    if (narrow and high) return .{ least[0], most[1] };
    if (wide and low) return .{ most[0], least[1] };
    if (wide) return .{ most[0], @max(most[0] * h / w, least[1]) };
    if (narrow) return .{ least[0], @min(least[0] * h / w, most[1]) };
    if (high) return .{ @max(most[1] * w / h, least[0]), most[1] };
    if (low) return .{ @min(least[1] * w / h, most[0]), least[1] };
    return .{ w, h };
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
    const line = style_mod.lineHeight(box.style, font);
    const from_line_top = (line - font.ascent() - font.descent()) / 2 + font.ascent();
    return switch (box.replaced) {
        .text_input => start + (content_height - line) / 2 + from_line_top,
        .select => if (own != null and own.?.height > 1) null else start + (content_height - line) / 2 + from_line_top,
        .file => start + from_line_top,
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
    const natural: platform.NaturalSize = own orelse .{};
    return switch (box.replaced) {
        .no => .{},
        .image, .image_input => if (natural.has_width or natural.has_height or natural.ratio > 0) natural else .{ .has_width = true, .has_height = true },
        .svg => if (natural.has_width or natural.has_height or natural.ratio > 0) natural else .{},
        .video => if (natural.has_width and natural.has_height) natural else sized(300, 150),
        .canvas => natural,
        .iframe, .embed, .object => sized(300, 150),
        .audio => sized(300, 54),
        .text_input => sized(natural.width * 0.507 * box.style.font_size + 3.135 * box.style.font_size, line),
        .file => sized(253, line),
        .textarea => blk: {
            const mono = text_metrics.Font{ .face = &text_metrics.dejavu_sans_mono, .size = box.style.font_size };
            break :blk sized(natural.width * mono.advance('0') + 15, natural.height * line);
        },
        .select => blk: {
            // The selected option's label is not measured (APPROXIMATION):
            // the button's room alone.
            const label: f64 = 0;
            const rows = natural.height;
            break :blk sized(label + 24, if (rows > 1) rows * line else line);
        },
        .checkbox, .radio => sized(13, 13),
        .range => sized(129, 16),
        .color => sized(44, 23),
        .meter => sized(80, 16),
        .progress => sized(160, 16),
    };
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

test "each row of the table of CSS 2 10.4 for a picture of 300 by 150; a frame has no ratio to keep" {
    const fixed = platform.LayoutLength.fixed;
    const natural: platform.NaturalSize = .{ .has_width = true, .has_height = true, .width = 300, .height = 150 };
    const Row = struct { least_w: ?f64 = null, most_w: ?f64 = null, least_h: ?f64 = null, most_h: ?f64 = null, picture: [2]f64, frame: [2]f64 };
    for ([_]Row{
        .{ .picture = .{ 300, 150 }, .frame = .{ 300, 150 } },
        .{ .most_w = 90, .picture = .{ 90, 45 }, .frame = .{ 90, 150 } },
        .{ .least_w = 400, .picture = .{ 400, 200 }, .frame = .{ 400, 150 } },
        .{ .most_h = 60, .picture = .{ 120, 60 }, .frame = .{ 300, 60 } },
        .{ .least_h = 300, .picture = .{ 600, 300 }, .frame = .{ 300, 300 } },
        .{ .most_w = 60, .most_h = 90, .picture = .{ 60, 30 }, .frame = .{ 60, 90 } },
        .{ .most_w = 200, .most_h = 60, .picture = .{ 120, 60 }, .frame = .{ 200, 60 } },
        .{ .least_w = 330, .least_h = 300, .picture = .{ 600, 300 }, .frame = .{ 330, 300 } },
        .{ .least_w = 600, .least_h = 160, .picture = .{ 600, 300 }, .frame = .{ 600, 160 } },
        .{ .least_w = 400, .most_h = 60, .picture = .{ 400, 60 }, .frame = .{ 400, 60 } },
        .{ .most_w = 60, .least_h = 200, .picture = .{ 60, 200 }, .frame = .{ 60, 200 } },
        // What the rows hold their second size to.
        .{ .most_w = 90, .least_h = 50, .picture = .{ 90, 50 }, .frame = .{ 90, 150 } },
        .{ .least_h = 300, .most_w = 500, .picture = .{ 500, 300 }, .frame = .{ 300, 300 } },
    }) |row| for ([_]box_tree.Replaced{ .canvas, .iframe }, [_][2]f64{ row.picture, row.frame }) |kind, expected| {
        var style: platform.LayoutStyle = .{};
        if (row.least_w) |v| style.min_width = fixed(v);
        if (row.most_w) |v| style.max_width = fixed(v);
        if (row.least_h) |v| style.min_height = fixed(v);
        if (row.most_h) |v| style.max_height = fixed(v);
        const box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = kind };
        const got = contentSize(&box, natural, 800, null, 0, 0, false);
        try testing.expectEqual(expected, [2]f64{ got[0], got[1] });
    };
}

test "a text field of size 20 at 13.33px is Chrome's 177px of content" {
    var style: platform.LayoutStyle = .{};
    style.font_size = 13.333333;
    const natural: platform.NaturalSize = .{ .width = 20 };
    const box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .text_input };
    try testing.expectApproxEqAbs(@as(f64, 177), contentSize(&box, natural, 800, null, 0, 0, false)[0], 0.5);
}

//! Replaced elements and form controls (HTML 15.4 and 15.5; CSS 2 10.3.2
//! and 10.6.2; CSS Sizing 4 aspect-ratio): the content box's size from the
//! computed width and height, the natural size and ratio, and HTML's
//! defaults where there is neither.
//!
//! The form controls' default sizes are Chrome 160's on Linux, whose fonts
//! text_metrics.zig has; the rules for them are Blink's (read, no code taken).
//! A text field is as wide as `size` average characters, and what its widest
//! one is wider than that (LayoutTextControlSingleLine::
//! PreferredContentLogicalWidth), a textarea as `cols` of them and a 15 px
//! scrollbar, `rows` lines high. A field for a date or a time is as wide as
//! what it says in English and the button of its picker. A drop-down box is as
//! wide as its widest option's label, 4 px before it and 16 for the arrow
//! (GitHub #1050); a list box has boxes of its own in it (list_box.zig).

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const turn = @import("turn.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const block = @import("block.zig");

const Box = box_tree.Box;

/// The used content size of replaced `box`, given its containing block and
/// its own natural size (Tree.naturals; null: none). `cb_width`: null where no
/// percentage of it counts, in the size that its contents take. `border_extra_h`/
/// `_v`: what box-sizing: border-box takes off a size. `room`: how wide its
/// content box is where it fills its place, which one that has a ratio and no
/// size does, in a line as well as in a block; null where the place is as wide as
/// what is in it.
pub fn contentSize(box: *const Box, own: ?platform.NaturalSize, cb_width: ?f64, cb_height: ?f64, extra_h: f64, extra_v: f64, room: ?f64) struct { f64, f64 } {
    const style = box.style;
    const natural = naturalOf(box, own);
    const usual_w: f64, const usual_h: f64 = usualSize(&natural, @bitCast(style.space));
    // (One with size containment has none of its own: `containedSize`.)
    const has_ratio = keepsRatio(box.replaced) and style.size_containment == .none;
    var ratio: ?f64 = if (natural.ratio > 0) natural.ratio else if (has_ratio and natural.has_width and natural.has_height and natural.width > 0 and natural.height > 0) natural.width / natural.height else null;
    // (The controls of a sound have none that a page says: Chrome 160, Firefox 162 and Safari 27.3.)
    if (style.aspect_ratio > 0 and box.replaced != .audio and !(style.aspect_ratio_auto and ratio != null and !natural.stands_in)) ratio = style.aspect_ratio;
    // No two lengths are as far from one another as this, and a number between them is one still: a page may say the least that there is, or a `viewBox` whose sides are infinitely many times one another.
    if (ratio) |*own_ratio| own_ratio.* = std.math.clamp(own_ratio.*, 1e-30, 1e30);
    // What the ratio relates is the box that box-sizing names where the style says a
    // ratio alone, and else the content box "always" (CSS Sizing 4 4).
    const alone = style.aspect_ratio > 0 and !style.aspect_ratio_auto;
    const edge_h = if (alone) extra_h else 0;
    const edge_v = if (alone) extra_v else 0;
    // CSS 2 10.4 and 10.7: the least and the largest of each, the least winning.
    var least: [2]f64 = .{ style_mod.clamp(style, 0, style.min_width, .{ .kind = .none }, cb_width, extra_h), style_mod.clamp(style, 0, style.min_height, .{ .kind = .none }, cb_height, extra_v) };
    var most: [2]f64 = .{
        style_mod.clamp(style, platform.max_layout_length, .{}, style.max_width, cb_width, extra_h),
        style_mod.clamp(style, platform.max_layout_length, .{}, style.max_height, cb_height, extra_v),
    };
    for ([_]platform.LayoutLength{ style.min_width, style.min_height, style.max_width, style.max_height }, [_]*f64{ &least[0], &least[1], &most[0], &most[1] }, 0..) |limit, held, i| {
        if (block.isNamed(limit)) held.* = ofItself(box, own, cb_width, cb_height, extra_h, extra_v, room, i % 2);
    }
    for (&most, least) |*held, low| held.* = @max(held.*, low);
    const held = struct {
        fn at(value: f64, low: f64, high: f64) f64 {
            return @max(low, @min(high, style_mod.bounded(value)));
        }
    }.at;
    const specified_w = style_mod.contentSize(style, style.width, cb_width, extra_h);
    const specified_h = style_mod.contentSize(style, style.height, cb_height, extra_v);
    if (specified_w) |sw| {
        const w = held(sw, least[0], most[0]);
        const h = specified_h orelse if (ratio) |r| (w + edge_h) / r - edge_v else if (natural.has_height) natural.height else usual_h;
        return .{ w, held(h, least[1], most[1]) };
    }
    if (specified_h) |sh| {
        const h = held(sh, least[1], most[1]);
        var w = if (ratio) |r| (h + edge_v) * r - edge_h else if (natural.has_width) natural.width else usual_w;
        // CSS Sizing 4 5.1.1: "the automatic minimum size in the ratio-dependent axis ... is its min-content size", of what is no replaced element by the text, which has none of these controls for one.
        if (ratio != null and style.min_width.kind == .auto) switch (box.replaced) {
            .text_input, .date_input, .file, .select, .range => w = @max(w, natural.width),
            else => {},
        };
        return .{ held(w, least[0], most[0]), h };
    }
    const r = ratio orelse return .{
        held(if (natural.has_width) natural.width else usual_w, least[0], most[0]),
        held(if (natural.has_height) natural.height else usual_h, least[1], most[1]),
    };
    const w: f64, const h: f64 = if (natural.has_width) .{ natural.width + edge_h, if (natural.has_height and natural.height > 0 and natural.width <= 0) natural.height + edge_v else (natural.width + edge_h) / r } else if (natural.has_height) .{ (natural.height + edge_v) * r, natural.height + edge_v } else around: {
        // CSS 2 10.3.2's suggestion: as wide as a block that is not replaced, if
        // that does not depend on it. Where it does it asks for nothing, but a
        // percentage of it for the default width (Chrome 160 and Firefox 162:
        // GitHub #1277).
        const all: f64 = room orelse if (style.width.has_percent) usual_w else 0;
        break :around .{ all + edge_h, (all + edge_h) / r };
    };
    const size = withinLimits(style_mod.bounded(w), style_mod.bounded(h), r, .{ least[0] + edge_h, least[1] + edge_v }, .{ most[0] + edge_h, most[1] + edge_v });
    // (A limit of the one by the ratio may be longer than any length.)
    return .{ @max(0, style_mod.bounded(size[0]) - edge_h), @max(0, style_mod.bounded(size[1]) - edge_v) };
}

/// How high a picture is that nothing says a size of, where its place is as wide as what is in it (`contentSize`).
pub fn ownHeight(natural: *const platform.NaturalSize, space: turn.Turn) f64 {
    if (natural.has_height) return natural.height;
    if (natural.ratio > 0) return if (natural.has_width) style_mod.bounded(natural.width / natural.ratio) else 0;
    return usualSize(natural, space)[1];
}

/// How large a picture is that has no size of its own where nothing says any: as it says itself (`NaturalSize.width`), or the "default object size of 300px×150px", which "does not
/// re-orient" (CSS Writing Modes 4 3.2): it is of the page, here as `space` has it.
fn usualSize(natural: *const platform.NaturalSize, space: turn.Turn) [2]f64 {
    const default: [2]f64 = if (space.crosses) .{ 150, 300 } else .{ 300, 150 };
    return .{ if (!natural.has_width and natural.width > 0) natural.width else default[0], if (!natural.has_height and natural.height > 0) natural.height else default[1] };
}

/// ... and how wide.
pub fn ownWidth(natural: *const platform.NaturalSize, space: turn.Turn) f64 {
    if (natural.has_width) return natural.width;
    if (natural.ratio > 0) return if (natural.has_height) natural.height * natural.ratio else 0;
    return usualSize(natural, space)[0];
}

/// What `min-content`, `max-content` and `fit-content` say of the least or the largest
/// width (`axis` 0) or height (1) of a replaced box: the size that it has there with
/// nothing said of that, by its other one and the limits of that (CSS Sizing 3 5.1: "its
/// natural size"; Chrome. Firefox takes no limit of the other one into account, and lets a
/// height have none of these: WPT css-sizing/replaced-max-height-min-content.html).
noinline fn ofItself(box: *const Box, own: ?platform.NaturalSize, cb_width: ?f64, cb_height: ?f64, extra_h: f64, extra_v: f64, room: ?f64, axis: usize) f64 {
    // ("Compressible replaced elements", CSS Sizing 3 5.2.2: one of a part of its place's width, or held to one, needs none of its own. Chrome 160 has it so for other controls too, and Firefox 162 and Safari 27.3 for this
    // one alone.)
    if (axis == 0 and box.replaced == .range and (box.style.width.has_percent or box.style.max_width.has_percent)) return 0;
    var style = box.style.*;
    if (axis == 0) {
        style.width = .{};
        style.min_width = .{};
        style.max_width = .{ .kind = .none };
    } else {
        style.height = .{};
        style.min_height = .{};
        style.max_height = .{ .kind = .none };
    }
    var other = box.*;
    other.style = &style;
    // (Once more at the most: that has one of the two axes left to ask for.)
    const size = contentSize(&other, own, cb_width, cb_height, extra_h, extra_v, room);
    return if (axis == 0) size[0] else size[1];
}

/// `contentSize` of an item whose container has made its width, its height, or
/// both (`width` and `height`, of its content box): the other one is its own, or
/// follows by its ratio.
pub noinline fn sizeOfItem(box: *const Box, own: ?platform.NaturalSize, cb_width: ?f64, cb_height: ?f64, extra_h: f64, extra_v: f64, width: ?f64, height: ?f64, room: ?f64) struct { f64, f64 } {
    if (width == null and height == null) return contentSize(box, own, cb_width, cb_height, extra_h, extra_v, room);
    var style = box.style.*;
    if (width) |w| {
        style.width = platform.LayoutLength.fixed(w + extra_h);
        style.min_width = .{};
        style.max_width = .{ .kind = .none };
    }
    if (height) |h| {
        style.height = platform.LayoutLength.fixed(h + extra_v);
        style.min_height = .{};
        style.max_height = .{ .kind = .none };
    }
    var given = box.*;
    given.style = &style;
    const size = contentSize(&given, own, cb_width, cb_height, extra_h, extra_v, room);
    return .{ size[0], size[1] };
}

/// How wide (`across`) or how high the content box of an item is by its other
/// size, whatever its own properties say of this one (CSS Flexbox 1 9.2 step 3):
/// what its contents take in the main axis. `cross`: the other size where its
/// container makes it.
pub noinline fn mainSizeOfItem(box: *const Box, own: ?platform.NaturalSize, cb_width: ?f64, cb_height: ?f64, extra_h: f64, extra_v: f64, across: bool, cross: ?f64, room: ?f64) f64 {
    var style = box.style.*;
    if (across) {
        style.width = .{};
        style.min_width = .{};
        style.max_width = .{ .kind = .none };
        if (cross) |h| {
            style.height = platform.LayoutLength.fixed(h + extra_v);
            style.min_height = .{};
            style.max_height = .{ .kind = .none };
        }
    } else {
        style.height = .{};
        style.min_height = .{};
        style.max_height = .{ .kind = .none };
        if (cross) |w| {
            style.width = platform.LayoutLength.fixed(w + extra_h);
            style.min_width = .{};
            style.max_width = .{ .kind = .none };
        }
    }
    var given = box.*;
    given.style = &style;
    const size = contentSize(&given, own, cb_width, cb_height, extra_h, extra_v, room);
    return if (across) size[0] else size[1];
}

/// Whether it is a control of a form.
pub fn isControl(kind: box_tree.Replaced) bool {
    return switch (kind) {
        .no, .image, .image_input, .svg, .video, .canvas, .iframe, .frame, .embed, .object, .audio => false,
        .text_input, .date_input, .file, .textarea, .select, .checkbox, .radio, .range, .color, .meter, .progress => true,
    };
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

/// The table of CSS 2 10.4: `w` by `h`, neither of which the page says and whose
/// `ratio` is that of the two, held to the least and the largest of each with their
/// ratio kept as far as those let it be. (Both are 0 where a picture that has a ratio
/// alone asks for no width, so that the limits alone make them.)
fn withinLimits(w: f64, h: f64, ratio: f64, least: [2]f64, most: [2]f64) struct { f64, f64 } {
    const wide = w > most[0];
    const narrow = w < least[0];
    const high = h > most[1];
    const low = h < least[1];
    if (wide and high) return if (most[0] <= most[1] * ratio) .{ most[0], @max(least[1], most[0] / ratio) } else .{ @max(least[0], most[1] * ratio), most[1] };
    if (narrow and low) return if (least[0] <= least[1] * ratio) .{ @min(most[0], least[1] * ratio), least[1] } else .{ least[0], @min(most[1], least[0] / ratio) };
    if (narrow and high) return .{ least[0], most[1] };
    if (wide and low) return .{ most[0], least[1] };
    if (wide) return .{ most[0], @max(most[0] / ratio, least[1]) };
    if (narrow) return .{ least[0], @min(least[0] / ratio, most[1]) };
    if (high) return .{ @max(most[1] * ratio, least[0]), most[1] };
    if (low) return .{ @min(least[1] * ratio, most[0]), least[1] };
    return .{ w, h };
}

/// How far below the top of its border box a form control's baseline is (HTML 15.5
/// leaves it to the user agent); null for one that has none, as an image (CSS 2
/// 10.8.1).
///
/// A field and a drop-down box: their one line's, which is in the middle of the
/// content box, higher than it or lower, but for a drop-down box's, which is
/// never above its top. A file's: its line's, at the top but for `align-content`. A
/// colour's: the content box's bottom edge. A box to tick has none, and stands on a
/// line on its own edge (inline.zig `atomicBaseline`). Chrome 159, Firefox 161 and
/// Safari 27.3 have all of these, but for a pixel or two of a box to tick in the last
/// two. A text area: its first line's, which is not where it stands on a line
/// (block.zig `endsOnEdge`).
/// One whose lines do not run as those around it has none here.
pub fn baseline(box: *const Box, content_height: f64) ?f64 {
    if (!turn.liesAlike(box.style)) return null;
    return baselineInLines(box, content_height);
}

/// The same whichever way its lines run, as they have it.
pub fn baselineInLines(box: *const Box, content_height: f64) ?f64 {
    const border = box.border();
    const start = border[style_mod.top] + box.padding[style_mod.top];
    const font = text_metrics.Font.of(box.style);
    return switch (box.replaced) {
        .text_input => start + inTheMiddle(content_height, textLine(box.style, &box.style.height, content_height, font), font),
        .date_input => start + inTheMiddle(content_height, fieldLine(box.style, font), font),
        // (A block with that line in it, which `align-content` moves: Chrome and Firefox.)
        .file => blk: {
            const over, const under = fileLine(box.style, font);
            break :blk start + block.belowTop(box.style, content_height - over - under) + over;
        },
        .textarea => start + style_mod.leadingAbove(style_mod.lineHeight(box.style, font) - font.ascent() - font.descent()) + font.ascent(),
        .select => start + inTheMiddle(@max(content_height, dropDownHeight(box.style, font)), labelHeight(box.style, font), font),
        .color => start + content_height,
        else => null,
    };
}

/// The baseline of a line `line` px high in the middle of `height` px.
fn inTheMiddle(height: f64, line: f64, font: text_metrics.Font) f64 {
    return (height - line) / 2 + style_mod.leadingAbove(line - font.ascent() - font.descent()) + font.ascent();
}

/// How high the line of a field is: "no smaller than what the used value would
/// be for 'line-height: normal'" (HTML 15.5.3).
fn fieldLine(style: *const platform.LayoutStyle, font: text_metrics.Font) f64 {
    return @max(style_mod.lineHeight(style, font), font.normalLineHeight());
}

/// How high the line of a text field's text is, in a content box `height` px high.
/// Where the page says that the field is higher than its line, the line is as high
/// as its letters ask for, so that these are in the middle whatever its line height
/// is; where it is not, or only has a `min-height`, the line is in the middle and
/// the letters where they stand on it (`style_mod.leadingAbove`), which is the same
/// but for the font's line gap. Blink's TextControlInnerEditorElement::
/// CreateInnerEditorStyle, which asks the declared height, whatever it is a
/// percentage of; Gecko and WebKit have the letters in the middle of both.
///
/// `said` is what the page says of that height: its `height`, or its `width` where its line goes down.
pub fn textLine(style: *const platform.LayoutStyle, said: *const platform.LayoutLength, height: f64, font: text_metrics.Font) f64 {
    const line = fieldLine(style, font);
    const is_higher = said.kind == .length and if (said.has_percent) height != line else said.px > line;
    return if (is_higher) font.normalLineHeight() else line;
}

/// How far the line of a file's control goes above its baseline and below it: its
/// button's box and its letters are on it.
fn fileLine(style: *const platform.LayoutStyle, font: text_metrics.Font) [2]f64 {
    const its_button = &style.file_button;
    const button = fileButtonFont(style, font);
    const letters = button.normalLineHeight();
    // (Its letters stand in the middle of a content box that is higher, or lower.)
    const beyond = (its_button.contentHeight(letters) - letters) / 2;
    var line: [2]f64 = .{ 0, 0 };
    for ([_]text_metrics.Font{ button, font }, [_]f64{ letters, style_mod.lineHeight(style, font) }, [_][2]f64{ .{ its_button.above + beyond, its_button.below + beyond }, .{ 0, 0 } }) |its, height, edges| {
        const over = style_mod.leadingAbove(height - its.ascent() - its.descent()) + its.ascent();
        line = .{ @max(line[0], over + edges[0]), @max(line[1], height - over + edges[1]) };
    }
    return line;
}

fn fileButtonFont(style: *const platform.LayoutStyle, font: text_metrics.Font) text_metrics.Font {
    var button = font;
    if (style.file_button.letters > 0) button.size = style.file_button.letters;
    return button;
}

/// How wide a file's control is that nothing says the width of: 34 characters, its button's among them, as in Chrome 160; and as wide as its button and what is said beside
/// that while there is no file, where these are wider. (Firefox 162 has only the second. Chrome counts no width that the page gives the button and no margin of it, and
/// Safari 27.3 no margin: the label is cut off then.)
fn fileWidth(style: *const platform.LayoutStyle, font: text_metrics.Font) f64 {
    const its_button = &style.file_button;
    const wide = its_button.beside + its_button.contentWidth(fileButtonFont(style, font).width(platform.FileButton.text));
    return @ceil(@max(34 * font.advance('0'), wide + platform.FileButton.gap + font.width(platform.FileButton.no_file)));
}

/// How high what a drop-down box says is. (Without the font's line gap, which
/// `line-height: normal` has: in whole px, as Chrome 160 and Safari 27.3 have the box.)
fn labelHeight(style: *const platform.LayoutStyle, font: text_metrics.Font) f64 {
    return if (style.line_height.kind == .normal) font.wholeAscent() + font.wholeDescent() else style_mod.lineHeight(style, font);
}

/// How high a drop-down box is that nothing says the height of.
fn dropDownHeight(style: *const platform.LayoutStyle, font: text_metrics.Font) f64 {
    return labelHeight(style, font) + @as(f64, if (style.appearance_none) 0 else 2);
}

/// The natural size a replaced element is sized from: its own (an image's
/// decoded size, a canvas's bitmap) or HTML's and Chrome's defaults for the
/// kind, and what size containment leaves of it.
pub fn naturalOf(box: *const Box, own: ?platform.NaturalSize) platform.NaturalSize {
    var natural = uncontained(box, own);
    if (natural.is_sideways and box.style.pictures_as_stored) std.mem.swap(f64, &natural.width, &natural.height);
    if (box.style.space != 0 or box.style.writing_mode != .horizontal_tb) natural = turn.turnNatural(natural, box.style, box.replaced.isControl());
    return if (box.style.size_containment == .none) natural else containedSize(box, own orelse .{}, natural);
}

/// CSS Contain 2 3.1 and 3.2: a replaced element with size containment has a natural
/// size along its lines (and with `contain: size` one across them) of 0 and no natural ratio, or what
/// `contain-intrinsic-size` says (CSS Sizing 4 5.1). A control of a form keeps the size
/// that it is drawn in, for the browsers differ for each kind of those (Chrome 160 and
/// Firefox 162), but a drop-down box, which is as wide as one without an option, and
/// has nothing in it where it is as wide as what it shows (Chrome 160).
noinline fn containedSize(box: *const Box, own: platform.NaturalSize, natural: platform.NaturalSize) platform.NaturalSize {
    const style = box.style;
    if (box.replaced == .select and !style.fits_contents) {
        var out = natural;
        // (`own` has in the place of a height how wide the words are that the button says without an option: `Tree.naturalOf`.)
        out.width = if (style.contain_intrinsic_width >= 0) style.contain_intrinsic_width else own.height + @as(f64, if (style.appearance_none) 0 else drop_down_start + drop_down_end);
        if (style.size_containment == .size and style.contain_intrinsic_height >= 0) out.height = style.contain_intrinsic_height;
        return out;
    }
    if (isControl(box.replaced) and box.replaced != .select) return natural;
    // (`inline-size` holds its height where its lines go down.)
    const across = style_mod.holdsWidth(style);
    const down = style_mod.holdsHeight(style);
    return .{
        .has_width = across or natural.has_width,
        .width = if (across) @max(0, style.contain_intrinsic_width) else natural.width,
        .has_height = down or natural.has_height,
        .height = if (down) @max(0, style.contain_intrinsic_height) else natural.height,
    };
}

/// In whole px and no less than `width`, which is a number of 32 bits as in Blink: twenty zeros of 11.1 px are 222 px.
fn whole(width: f64) f64 {
    return @ceil(@as(f32, @floatCast(width)));
}

fn uncontained(box: *const Box, own: ?platform.NaturalSize) platform.NaturalSize {
    const font = text_metrics.Font.of(box.style);
    const line = style_mod.lineHeight(box.style, font);
    const field_line = fieldLine(box.style, font);
    const natural: platform.NaturalSize = own orelse .{};
    return switch (box.replaced) {
        .no => .{},
        .image, .image_input => if (natural.has_width or natural.has_height or natural.ratio > 0 or natural.width > 0) natural else .{ .has_width = true, .has_height = true },
        .svg => if (natural.has_width or natural.has_height or natural.ratio > 0) natural else .{},
        // With nothing to show it has no natural size, and the default one has no ratio (csswg-drafts#12053; Chrome 160, but not Firefox 162).
        .video => if (natural.has_width and natural.has_height) natural else .{},
        .canvas => natural,
        .iframe => sized(300, 150),
        // One that shows a picture is as large as that (HTML 15.4.1).
        .embed, .object => its: {
            if (!natural.has_width and !natural.has_height and natural.ratio <= 0 and natural.width <= 0) break :its sized(300, 150);
            var picture = natural;
            if (picture.has_width and picture.has_height and picture.height > 0) picture.ratio = picture.width / picture.height;
            break :its picture;
        },
        // Its set says how large it is (frames.zig).
        .frame => sized(0, 0),
        .audio => sized(300, 54),
        // HTML 15.5.3, "converting a character width to pixels".
        .text_input => blk: {
            // (As large as its text: fitted.zig.)
            if (natural.has_width) break :blk sized(natural.width, if (style_mod.holdsHeight(box.style)) natural.height else @max(field_line, natural.height));
            const average, const widest = font.characterWidths(box.style);
            break :blk sized(whole(natural.width * average + @max(0, widest - average)), field_line);
        },
        .date_input => blk: {
            const field = date_fields.all[@trunc(natural.width)];
            break :blk sized(field.characters * font.advance('0') + field.beside, @max(field_line + 2, field.least_height));
        },
        .file => blk: {
            const over, const under = fileLine(box.style, font);
            break :blk sized(fileWidth(box.style, font), over + under);
        },
        .textarea => if (natural.has_width) sized(natural.width, natural.height) else sized(whole(natural.width * font.characterWidths(box.style)[0]) + scrollbar, natural.height * line),
        // (`labels` has its width.)
        .select => sized(natural.width + @as(f64, if (box.style.appearance_none) 0 else drop_down_start + drop_down_end), dropDownHeight(box.style, font)),
        // (The mark is as large as that where there is one: with `appearance: none` there is nothing of it, in Chrome 160, Firefox 162 and Safari 27.3.)
        .checkbox, .radio => if (box.style.appearance_none) sized(0, 0) else sized(13, 13),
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
/// What a drop-down box has before its label, and after it with the arrow.
pub const drop_down_start = 4;
pub const drop_down_end = 16;

/// How wide the widest of `labels` is, those of the options and groups of the
/// drop-down box `box` as the source says them (LayoutSource.text, shownText), in its own font:
/// the options' alone, whichever is shown, and no group's, which only the list shows
/// that it opens (Chrome, Firefox and Safari; HTML 15.5.16 names both). And how wide that is which it says without an option.
pub fn widthOfLabels(box: *const Box, labels: []const u8) [2]f64 {
    const style = box.style;
    const font = text_metrics.Font.of(style);
    var widest: f64 = 0;
    var of_count: f64 = 0;
    var lines = std.mem.splitScalar(u8, labels, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const kind = line[0];
        if (kind == platform.LayoutLabel.group) continue;
        const label = line[1..];
        // One in a group stands to the right of the group's label.
        const indent: f64 = if (kind == platform.LayoutLabel.option_in_group) font.width("    ") else 0;
        const wide = indent + font.widthInWords(label);
        // (Whole px, but for one that is as large as its label: Chrome 160.)
        const width = if (style.fits_contents) wide else @ceil(wide);
        if (kind == platform.LayoutLabel.count) of_count = width;
        widest = @max(widest, width);
    }
    return .{ widest, of_count };
}

fn sized(width: f64, height: f64) platform.NaturalSize {
    return .{ .has_width = true, .has_height = true, .width = width, .height = height };
}

const testing = std.testing;

test "an image with only a natural size is that size; with a width, the ratio sets the height" {
    var style: platform.LayoutStyle = .{};
    const natural: platform.NaturalSize = .{ .has_width = true, .has_height = true, .width = 200, .height = 100 };
    var box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .image };
    try testing.expectEqual(@as(f64, 200), contentSize(&box, natural, 800, null, 0, 0, null)[0]);
    try testing.expectEqual(@as(f64, 100), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
    style.width = platform.LayoutLength.fixed(50);
    try testing.expectEqual(@as(f64, 25), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
    style.width = platform.LayoutLength.percentage(50);
    try testing.expectEqual(@as(f64, 400), contentSize(&box, natural, 800, null, 0, 0, null)[0]);
    box.replaced = .iframe;
    style.width = .{};
    try testing.expectEqual(@as(f64, 300), contentSize(&box, natural, 800, null, 0, 0, null)[0]);
    try testing.expectEqual(@as(f64, 150), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
}

test "a picture's own ratio counts before one with `auto`, that of a sign for a missing one after it (GitHub #1505)" {
    var style: platform.LayoutStyle = .{ .aspect_ratio = 4, .aspect_ratio_auto = true, .width = .fixed(100) };
    const box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .image };
    var natural = sized(16, 16);
    try testing.expectEqual(@as(f64, 100), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
    natural.stands_in = true;
    try testing.expectEqual(@as(f64, 25), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
    style.aspect_ratio = 0;
    try testing.expectEqual(@as(f64, 100), contentSize(&box, natural, 800, null, 0, 0, null)[1]);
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
        const got = contentSize(&box, natural, 800, null, 0, 0, null);
        try testing.expectEqual(expected, [2]f64{ got[0], got[1] });
    };
}

test "a text field of size 20 at 13.33px is Chrome's 177px of content" {
    var style: platform.LayoutStyle = .{};
    @memcpy(style.font_family[0..5], "arial");
    style.font_family_len = 5;
    style.font_size = 13.333333;
    const natural: platform.NaturalSize = .{ .width = 20 };
    const box: Box = .{ .node = .none, .node_kind = .element, .kind = .atomic_inline, .style = &style, .replaced = .text_input };
    try testing.expectEqual(@as(f64, 177), contentSize(&box, natural, 800, null, 0, 0, null)[0]);
}

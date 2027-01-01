//! `background` and `border-image` (CSS Backgrounds 3 2 and 6, Backgrounds 4 2).

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const border_lines = @import("borders.zig");
const colors = @import("colors.zig");
const gradients = @import("gradients.zig");
const images = @import("images.zig");
const lengths = @import("lengths.zig");
const root = @import("root.zig");
const shapes = @import("shapes.zig");

const Asked = root.Asked;
const Error = root.Error;
const Image = images.Image;
const Keyword = css.image_keywords.Keyword;
const Longhand = css.properties.Longhand;
const Shapes = shapes.Shapes;
const Value = css.style_values.Value;
const layers = css.image_layers;

/// Under the border, but for what is seen through the letters alone (`throughLetters`).
pub fn box(asked: *const Asked, own: *const Shapes) Error!void {
    return paint(asked, own, asked.box.cells);
}

/// Whether a layer is seen through the letters of the box alone (Backgrounds 4 2.8, `background-clip: text`).
pub fn hasLetters(asked: *const Asked) bool {
    return cutsBackground(asked.style);
}

pub fn cutsBackground(style: *const css.computed_style.ComputedStyle) bool {
    const given = style.get(.background_clip);
    for (0..layers.count(given)) |i| if (isText(layers.at(given, i))) return true;
    return false;
}

fn isText(value: Value) bool {
    return value == .image_keyword and (value.image_keyword == .text or value.image_keyword == .border_area_text);
}

/// Those layers: on a sheet that the letters cut out, which the caller draws on another one in it.
pub fn throughLetters(asked: *const Asked) Error!void {
    const own = try Shapes.of(asked);
    const style = asked.style;
    const given = style.get(.background_image);
    const clips = style.get(.background_clip);
    const count = layers.count(given);
    const color = colors.used(style, .background_color);
    if (color.alpha > 0 and isText(layers.atUsed(clips, count - 1))) try shapes.fill(asked.to, own.border, .of(color));
    if (given == .keyword) return;
    var i = count;
    while (i != 0) {
        i -= 1;
        if (!isText(layers.atUsed(clips, i))) continue;
        const image = try Image.of(asked, layers.at(given, i)) orelse continue;
        try layer(asked, &own, &image, i, null, own.border, &background);
    }
}

/// 2.11.1: the root's "is used for the canvas": over all of it, and its images placed by the root's box.
pub fn canvas(asked: *const Asked, all: dl.Rect) Error!void {
    const own = try Shapes.of(asked);
    return paint(asked, &own, all);
}

/// Compositing 1 4.4.1: "Background layers must not blend with the content that is behind the element, instead they must act as if they are rendered into an isolated group."
fn paint(asked: *const Asked, own: *const Shapes, all: ?dl.Rect) Error!void {
    const modes = asked.style.get(.background_blend_mode);
    const blends = for (0..layers.count(modes)) |i| {
        if (effectModeOf(layers.at(modes, i)) != .normal) break true;
    } else false;
    if (blends) try asked.to.add(.layer, .{ .bounds = all orelse own.border.rect });
    try paintLayers(asked, own, all);
    if (blends) try asked.to.pop();
}

fn paintLayers(asked: *const Asked, own: *const Shapes, all: ?dl.Rect) Error!void {
    const style = asked.style;
    const given = style.get(.background_image);
    const count = layers.count(given);
    // 2.10: "The background color ... is painted below any background images", and is seen where the last layer is.
    const color = colors.used(style, .background_color);
    if (color.alpha > 0) {
        const clip = layers.atUsed(style.get(.background_clip), count - 1);
        const by_borders = all == null and isBorderArea(clip);
        if (by_borders) try asked.to.add(.layer, .{ .bounds = own.border.rect });
        if (clipOfLocal(asked, own, count - 1, clip, clipOf(asked, own, clip, all))) |shape| try shapes.fill(asked.to, shape, .of(color));
        if (by_borders) try cutByBorders(asked, own);
    }
    if (given == .keyword) return;
    // Compositing 1 4.4.1: "Each background layer must blend with the element's background layer that is below it and the element's background color", and with nothing else.
    var i = count;
    while (i != 0) {
        i -= 1;
        const image = try Image.of(asked, layers.at(given, i)) orelse continue;
        const mode = effectModeOf(layers.atUsed(style.get(.background_blend_mode), i));
        if (mode != .normal) try asked.to.add(.layer, .{ .bounds = all orelse own.border.rect, .mode = mode });
        const clip = layers.atUsed(style.get(.background_clip), i);
        const by_borders = all == null and isBorderArea(clip);
        if (by_borders) try asked.to.add(.layer, .{ .bounds = own.border.rect });
        if (clipOfLocal(asked, own, i, clip, clipOf(asked, own, clip, all))) |shape| try layer(asked, own, &image, i, all, shape, &background);
        if (by_borders) try cutByBorders(asked, own);
        if (mode != .normal) try asked.to.pop();
    }
}

/// Backgrounds 4 2.7: "The background is painted within (clipped to) the area painted by the border, taking border-width and border-style into account but ignoring any transparency introduced by
/// border-color."
fn isBorderArea(value: Value) bool {
    return value == .image_keyword and value.image_keyword == .border_area;
}

/// What is on the sheet that is open stays where the borders are, and the sheet is done.
fn cutByBorders(asked: *const Asked, own: *const Shapes) Error!void {
    try asked.to.add(.layer, .{ .bounds = own.border.rect, .mode = .destination_in });
    try border_lines.stencil(asked, own);
    try asked.to.pop();
    try asked.to.pop();
}

fn effectModeOf(value: Value) dl.Mode {
    return if (value == .keyword) @import("effects.zig").modeOf(value.keyword) else .normal;
}

/// Where a layer is seen; null: nowhere.
fn clipOf(asked: *const Asked, own: *const Shapes, value: Value, all: ?dl.Rect) ?shapes.Edge {
    if (all) |rect| return .{ .rect = rect };
    // (The borders cut it, at their own outer edge.)
    if (isBorderArea(value)) return .{ .rect = own.border.rect };
    if (value != .image_keyword) return under(asked, own);
    return switch (value.image_keyword) {
        .padding_box => own.padding,
        .content_box => own.content,
        // (Seen through the letters alone, which is to come: nothing is better than a box that hides them.)
        .text => null,
        else => under(asked, own),
    };
}

/// The border box, for what is painted under the borders. Its round corners end within the borders where these hide it: a pixel that is half in the corner would show the background beside the border's color
/// otherwise, as a thin line around the box. (As far inside as in Blink, a fact of its core/paint/box_decoration_data.cc, BSD-3-Clause.)
fn under(asked: *const Asked, own: *const Shapes) shapes.Edge {
    if (!own.border.isRound()) return own.border;
    var by: [4]f64 = @splat(0);
    for (&by, border_lines.hiddenEdges(asked)) |*side, is_hidden| if (is_hidden) {
        side.* = 1 / asked.zoom;
    };
    return shapes.within(own.border, by);
}

/// The longhands that say where a layer is: a background's, or a mask's.
const Where = struct { size: Longhand, repeat: Longhand, origin: Longhand, x: Longhand, y: ?Longhand, attachment: ?Longhand };
const background: Where = .{ .size = .background_size, .repeat = .background_repeat, .origin = .background_origin, .x = .background_position_x, .y = .background_position_y, .attachment = .background_attachment };
const mask_layer: Where = .{ .size = .mask_size, .repeat = .mask_repeat, .origin = .mask_origin, .x = .mask_position, .y = null, .attachment = null };

fn layer(asked: *const Asked, own: *const Shapes, image: *const Image, i: usize, all: ?dl.Rect, shape: shapes.Edge, where: *const Where) Error!void {
    _ = all;
    const style = asked.style;
    if (shape.rect.width <= 0 or shape.rect.height <= 0) return;
    // 2.5, 2.6: what it is placed in.
    const attachment: Value = if (where.attachment) |longhand| layers.atUsed(style.get(longhand), i) else .{ .image_keyword = .scroll };
    // (Without a window: under a transform.)
    const is_fixed = attachment == .image_keyword and attachment.image_keyword == .fixed and asked.box.window.width > 0;
    const origin = layers.atUsed(style.get(where.origin), i);
    const scrolled = if (isLocal(attachment)) asked.box.scrolled else null;
    const exact = if (is_fixed) asked.box.window else switch (if (origin == .image_keyword) origin.image_keyword else .padding_box) {
        .view_box => asked.view_box orelse own.border.rect,
        .border_box, .stroke_box => if (scrolled) |all_of_it| shapes.inset(all_of_it, shapes.negative(asked.box.borders)) else own.border.rect,
        .content_box, .fill_box => if (scrolled) |all_of_it| shapes.inset(all_of_it, asked.box.paddings) else own.content.rect,
        else => scrolled orelse own.padding.rect,
    };
    const placed = try Placed.of(asked, image, .{
        .size = layers.atUsed(style.get(where.size), i),
        .repeat = layers.atUsed(style.get(where.repeat), i),
        .position = if (where.y) |y| .{ layers.atUsed(style.get(where.x), i), layers.atUsed(style.get(y), i) } else @splat(layers.atUsed(style.get(where.x), i)),
    }, shapes.onPixels(exact, asked.zoom), exact) orelse return;
    return placed.paint(asked, image, shape);
}

/// "The background is fixed with regard to the element's contents: if the element has a scrolling mechanism, the background scrolls with the element's contents, and the background painting area and
/// background positioning area are relative to the scrollable area of the element rather than to the border framing them" (2.5).
fn isLocal(attachment: Value) bool {
    return attachment == .image_keyword and attachment.image_keyword == .local;
}

/// Where a layer is seen that scrolls with what is in the box: `shape`, its painting area with nothing scrolled, or null.
fn clipOfLocal(asked: *const Asked, own: *const Shapes, i: usize, clip: Value, shape: ?shapes.Edge) ?shapes.Edge {
    const scrolled = asked.box.scrolled orelse return shape;
    if (shape == null or !isLocal(layers.atUsed(asked.style.get(.background_attachment), i))) return shape;
    if (clip != .image_keyword or clip.image_keyword != .content_box) return own.padding;
    const inside = shapes.inset(scrolled, asked.box.paddings);
    const x = @max(inside.x, own.padding.rect.x);
    const y = @max(inside.y, own.padding.rect.y);
    return .{ .rect = .{
        .x = x,
        .y = y,
        .width = @max(0, @min(inside.x + inside.width, own.padding.rect.x + own.padding.rect.width) - x),
        .height = @max(0, @min(inside.y + inside.height, own.padding.rect.y + own.padding.rect.height) - y),
    } };
}

/// Whether the box has a mask (Masking 1 7) that this can draw.
pub fn hasMask(asked: *const Asked) bool {
    const given = asked.style.get(.mask_image);
    if (given == .keyword) return false;
    // Of an element in a drawing a reference to nothing is no mask, where it is the one there is (SVG 2 14.5; Chrome 160, Firefox 162 and Safari 27.3).
    if (!asked.is_drawn or layers.count(given) != 1) return true;
    const value = layers.at(given, 0);
    return elementOf(asked, value) != null or (Image.of(asked, value) catch return true) != null;
}

/// The layers of its mask, each where it is, on the sheet that is open: what is on it then is what stays of the box.
///
/// Each is put on those below it as `mask-composite` says (CSS Masking 1 7.8), of which the lowest one has no use. A layer that shows nothing is one all the same: "a mask reference that is an empty
/// image ..., that fails to download, ... or that cannot be displayed still counts as an image layer of transparent black" (7.1).
pub fn mask(asked: *const Asked) Error!void {
    const own = try Shapes.of(asked);
    const style = asked.style;
    const given = style.get(.mask_image);
    const all = layers.count(given);
    var i = all;
    while (i != 0) {
        i -= 1;
        const value = layers.at(given, i);
        const element = elementOf(asked, value);
        const image = if (element == null) try Image.of(asked, value) else null;
        const how = layers.atUsed(style.get(.mask_composite), i);
        const mode: dl.Mode = if (i + 1 == all or how != .image_keyword) .normal else switch (how.image_keyword) {
            .subtract => .source_out,
            .intersect => .source_in,
            .exclude => .xor,
            else => .normal,
        };
        // 7.2: of a `mask` element it says itself what of it counts, and of a picture it is the alpha.
        const says = layers.atUsed(style.get(.mask_mode), i);
        const by_alpha = switch (if (says == .image_keyword) says.image_keyword else .match_source) {
            .alpha => true,
            .luminance => false,
            else => if (element) |its| its.by_alpha else true,
        };
        // (All of the sheet, for what this one has not got goes from those below too.)
        const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);
        const is_apart = mode != .normal or !by_alpha;
        if (is_apart) try asked.to.add(.layer, .{ .bounds = everywhere, .mode = mode, .filters = if (by_alpha) .{} else try asked.to.filtersOf(&.{.{ .kind = .color_matrix, .numbers = luminance }}) });
        // (On black, so that what is not there is as dark as black is: the matrix has only the colours then.)
        if (!by_alpha) try asked.to.add(.fill_rect, .{ .rect = everywhere, .paint = .of(.black) });
        if (element) |its| {
            // "mask-position", "mask-size" and "mask-repeat" are not for an element, which says where it is itself (9).
            try asked.masks.draw(asked.masks.context, its.element, asked.to);
        } else if (image) |*picture| {
            const clip = layers.atUsed(style.get(.mask_clip), i);
            const shape: shapes.Edge = if (clip == .image_keyword) switch (clip.image_keyword) {
                .padding_box => own.padding,
                .content_box, .fill_box => own.content,
                .view_box => if (asked.view_box) |rect| .{ .rect = rect } else own.border,
                .no_clip => .{ .rect = everywhere },
                else => own.border,
            } else own.border;
            try layer(asked, &own, picture, i, null, shape, &mask_layer);
        }
        if (is_apart) try asked.to.pop();
    }
}

/// How light a color is, as alpha (Filter Effects 1 9.6, `luminanceToAlpha`).
const luminance = [20]f32{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.2125, 0.7154, 0.0721, 0, 0 };

fn elementOf(asked: *const Asked, value: Value) ?root.Masks.Mask {
    const seen = css.image_values.view(value) orelse return null;
    return if (seen == .url) asked.masks.find(asked.masks.context, &seen.url) else null;
}

pub const Placed = struct {
    /// One of them.
    tile: dl.Rect,
    /// From one to the next, across and down; 0: there is one alone.
    step: [2]f64,

    const Says = struct { size: Value, repeat: Value, position: [2]Value };

    /// 2.4 to 2.9: how large an image is in `area`, where, and how often. Null: it has no size. `exact`: the area before it was on whole pixels, which an image goes by that is there once: two boxes with
    /// one middle have such an image in one place (Chrome, Firefox and Safari: WPT css/css-backgrounds/background-position/subpixel-position-center.tentative.html).
    pub fn of(asked: *const Asked, image: *const Image, says: Says, area: dl.Rect, exact: dl.Rect) Error!?Placed {
        const own = [2]f64{ area.width, area.height };
        const natural = image.natural();
        var size: [2]f64 = undefined;
        var is_auto = [2]bool{ false, false };
        if (says.size == .image_keyword) {
            const ratio = images.ratioOf(natural);
            size = if (ratio) |r| images.fitted(r, own, if (says.size.image_keyword == .cover) .cover else .contain) else own;
        } else {
            var wanted: [2]?f64 = .{ null, null };
            if (says.size == .image_size) for (&wanted, says.size.image_size.axes, own) |*to, value, whole| {
                to.* = try lengths.of(asked.scratch, value, whole);
                if (to.*) |*n| n.* = @max(0, n.*);
            };
            is_auto = .{ wanted[0] == null, wanted[1] == null };
            size = images.sizeOf(natural, wanted[0], wanted[1], own);
            // (One that is as large as its area is on the pixels of that, whichever way its size is written.)
            for (&size, own, [2]f64{ exact.width, exact.height }) |*n, whole, its| if (@abs(n.* - its) < 1.0 / 64.0) {
                n.* = whole;
            };
        }
        // "A value of zero ... results in the image not being displayed."
        if (size[0] <= 0 or size[1] <= 0) return null;
        // (Smaller than a pixel it is a pixel: thousands of them would be a mist of the picture's color, and are the color itself in the three browsers.)
        for (&size) |*n| n.* = @max(1, n.*);
        const repeat: css.image_keywords.Repeat = if (says.repeat == .image_repeat) says.repeat.image_repeat else .{ .x = .repeat, .y = .repeat };
        const repeats = [2]Keyword{ repeat.x, repeat.y };
        // "round: ... it is rescaled so that it does"; the other side follows where that is auto (2.4).
        for (repeats, 0..) |how, axis| if (how == .round and own[axis] > 0) {
            const before = size[axis];
            size[axis] = own[axis] / @max(1, @round(own[axis] / before));
            const other = 1 - axis;
            if (is_auto[other] and repeats[other] != .round) size[other] *= size[axis] / before;
        };
        var at: [2]f64 = undefined;
        var step: [2]f64 = undefined;
        const from = [2]f64{ area.x, area.y };
        for (&at, &step, repeats, says.position, 0..) |*to, *between, how, position, axis| {
            // (One that fills its area is on the pixels of that.)
            const goes_by_exact = how == .no_repeat and size[axis] < own[axis] - 1;
            const rest = (if (goes_by_exact) @as(f64, if (axis == 0) exact.width else exact.height) else own[axis]) - size[axis];
            to.* = if (position == .image_axis) switch (position.image_axis.data) {
                .computed => |*offset| try gradients.offsetOf(asked, offset, rest),
                .specified => 0,
            } else if (position == .image_position) switch (position.image_position.data) {
                .computed => |*both| try gradients.offsetOf(asked, &both[axis], rest),
                .specified => 0,
            } else try lengths.of(asked.scratch, position, rest) orelse 0;
            if (goes_by_exact) {
                to.* += @as(f64, if (axis == 0) exact.x else exact.y) - from[axis];
                // (Then a picture begins on a whole pixel itself; a drawing is put there as a whole: `paint`.)
                if (image.* == .picture and image.picture.what != .drawing) to.* = @floor((from[axis] + to.*) * asked.zoom + 0.5) / asked.zoom - from[axis];
            }
            between.* = if (how == .no_repeat) 0 else size[axis];
            if (how == .space) {
                // "The image is repeated as often as will fit within the background positioning area without being clipped and then the images are spaced out to fill the area."
                const count = @floor(own[axis] / size[axis] + 1e-6);
                if (count >= 2) {
                    to.* = 0;
                    between.* = size[axis] + (own[axis] - count * size[axis]) / (count - 1);
                } else between.* = 0;
            }
        }
        return .{ .tile = .{ .x = @floatCast(area.x + at[0]), .y = @floatCast(area.y + at[1]), .width = @floatCast(size[0]), .height = @floatCast(size[1]) }, .step = step };
    }

    fn isOver(t: *const dl.Rect, s: *const dl.Rect) bool {
        return t.x <= s.x and t.y <= s.y and t.x + t.width >= s.x + s.width and t.y + t.height >= s.y + s.height;
    }

    /// `image`, so placed, where `shape` is.
    pub fn paint(self: *const Placed, asked: *const Asked, image: *const Image, shape: shapes.Edge) Error!void {
        const to = asked.to;
        // (A drawing that is there once is on whole pixels, as that of an `<img>` in the same place is.)
        const is_one_drawing = self.step[0] == 0 and self.step[1] == 0 and image.* == .picture and image.picture.what == .drawing;
        var tile = if (is_one_drawing) shapes.onPixels(self.tile, asked.zoom) else self.tile;
        const t = &tile;
        const s = &shape.rect;
        // (It was placed in an area on whole pixels. Under a transform, and on paper, its box is where it is, and the last part of a pixel of it would show the next one.)
        const covers = isOver(t, s) or !is_one_drawing and isOver(t, &shapes.onPixels(s.*, asked.zoom));
        // (One that covers all is there once, however often it would be repeated; one colour is the same everywhere.)
        const repeats = !covers and (self.step[0] != 0 or self.step[1] != 0) and (image.* != .color or self.step[0] == 0 or self.step[1] == 0);
        if (repeats) {
            try to.beginPattern();
            try image.draw(asked, t.*);
            const pattern = try to.endPattern(.{ .tile = t.*, .step = .{ .x = @floatCast(self.step[0]), .y = @floatCast(self.step[1]) } }, 1);
            return shapes.fill(to, shape, pattern);
        }
        if (covers or (image.* == .color and self.step[0] != 0 and self.step[1] != 0)) {
            if (try image.paint(asked, t.*)) |own| return shapes.fill(to, shape, own);
            if (image.* != .picture) return;
            if (!is_one_drawing) {
                const end: [2]f32 = .{ @max(t.x + t.width, s.x + s.width), @max(t.y + t.height, s.y + s.height) };
                t.x, t.y = .{ @min(t.x, s.x), @min(t.y, s.y) };
                t.width, t.height = .{ end[0] - t.x, end[1] - t.y };
            }
        }
        const is_in = t.x >= s.x and t.y >= s.y and t.x + t.width <= s.x + s.width and t.y + t.height <= s.y + s.height and !shape.isRound();
        if (!is_in) try shape.clip(to);
        const snap = if (is_one_drawing) shapes.toPixels(self.tile, asked.zoom) else null;
        if (snap) |matrix| try to.add(.transform, matrix);
        try image.draw(asked, if (is_one_drawing) self.tile else t.*);
        if (snap != null) try to.pop();
        if (!is_in) try to.pop();
    }
};

/// 6: whether the box has an image for its border, which is painted then, and its style's borders are not.
pub fn borderImage(asked: *const Asked, own: *const Shapes) Error!bool {
    const style = asked.style;
    const source = style.get(.border_image_source);
    if (source == .keyword) return false;
    const image = try Image.of(asked, source) orelse return false;
    const borders = asked.box.borders;
    // 6.4: how far it is beyond the border box; a number is of the border's width.
    const outsets = try quadOf(asked, style.get(.border_image_outset), borders, .{ 0, 0 });
    const area = shapes.onPixels(shapes.inset(own.border.rect, .{ -outsets[0], -outsets[1], -outsets[2], -outsets[3] }), asked.zoom);
    if (area.width <= 0 or area.height <= 0) return true;
    const size = images.sizeOf(image.natural(), null, null, .{ area.width, area.height });
    if (size[0] <= 0 or size[1] <= 0) return true;
    // 6.2: where it is cut, in the image; a number is a pixel of a picture, and a unit of a drawing.
    const cut = style.get(.border_image_slice);
    const units = pixelsPerUnit(&image, size);
    var slices: shapes.Sides = undefined;
    for (&slices, 0..) |*slice, i| {
        const axis = 1 - i % 2;
        const value = sideOf(cut, i);
        const n = if (value == .number) value.number / units[axis] else try lengths.of(asked.scratch, value, size[axis]) orelse 0;
        slice.* = std.math.clamp(n, 0, size[axis]);
    }
    const fills = cut == .image_quad and cut.image_quad.fill;
    // 6.3: how thick the border it paints is.
    var widths = try quadOf(asked, style.get(.border_image_width), borders, .{ area.width, area.height });
    for (&widths, 0..) |*width, i| {
        const value = sideOf(style.get(.border_image_width), i);
        // "auto: the border image width is the intrinsic width or height of the corresponding image slice".
        if (value == .keyword) width.* = slices[i];
    }
    const least = @min(1, @min(area.width / @max(1e-9, widths[1] + widths[3]), area.height / @max(1e-9, widths[0] + widths[2])));
    for (&widths) |*width| width.* *= least;
    const how = style.get(.border_image_repeat);
    const repeat: css.image_keywords.Repeat = if (how == .image_repeat) how.image_repeat else .{ .x = .stretch, .y = .stretch };
    // The nine parts: three columns by three rows, in the image and in the area.
    const from_x = [4]f64{ 0, slices[3], @max(slices[3], size[0] - slices[1]), size[0] };
    const from_y = [4]f64{ 0, slices[0], @max(slices[0], size[1] - slices[2]), size[1] };
    const to_x = [4]f64{ area.x, area.x + widths[3], area.x + area.width - widths[1], area.x + area.width };
    const to_y = [4]f64{ area.y, area.y + widths[0], area.y + area.height - widths[2], area.y + area.height };
    for (0..3) |row| for (0..3) |column| {
        if (row == 1 and column == 1 and !fills) continue;
        const from = rectOf(from_x[column], from_y[row], from_x[column + 1], from_y[row + 1]);
        const at = rectOf(to_x[column], to_y[row], to_x[column + 1], to_y[row + 1]);
        // "right" and "bottom" begin where the slice does, also where both slices are more than there is.
        var part = from;
        if (column == 2) part = rectOf(size[0] - slices[1], part.y, size[0], part.y + part.height);
        if (row == 2) part = .{ .x = part.x, .y = @floatCast(size[1] - slices[2]), .width = part.width, .height = @floatCast(slices[2]) };
        if (part.width <= 0 or part.height <= 0 or at.width <= 0 or at.height <= 0) continue;
        // 6.5: the edges are scaled to the border's thickness, and the middle by what the edges are.
        var tile = [2]f64{ at.width, at.height };
        const across = if (row == 0) widths[0] / slices[0] else if (row == 2) widths[2] / slices[2] else if (slices[0] > 0 and widths[0] > 0) widths[0] / slices[0] else if (slices[2] > 0 and widths[2] > 0) widths[2] / slices[2] else 1;
        const down = if (column == 0) widths[3] / slices[3] else if (column == 2) widths[1] / slices[1] else if (slices[3] > 0 and widths[3] > 0) widths[3] / slices[3] else if (slices[1] > 0 and widths[1] > 0) widths[1] / slices[1] else 1;
        const ways = [2]Keyword{ if (column == 1) repeat.x else .stretch, if (row == 1) repeat.y else .stretch };
        if (ways[0] != .stretch) tile[0] = part.width * across;
        if (ways[1] != .stretch) tile[1] = part.height * down;
        try tiled(asked, &image, size, part, at, tile, ways);
    };
    return true;
}

fn tiled(asked: *const Asked, image: *const Image, size: [2]f64, part: dl.Rect, at: dl.Rect, given: [2]f64, ways: [2]Keyword) Error!void {
    var tile = given;
    var first = [2]f64{ at.x, at.y };
    var step = [2]f64{ 0, 0 };
    for (ways, [2]f64{ at.width, at.height }, 0..) |way, long, axis| {
        if (tile[axis] <= 0) return;
        switch (way) {
            // (A picture of many tiles of a pixel's part is no picture.)
            .round => {
                tile[axis] = long / @max(1, @round(long / tile[axis]));
                step[axis] = tile[axis];
            },
            .space => {
                const count = @floor(long / tile[axis] + 1e-6);
                if (count < 1) return;
                const gap = (long - count * tile[axis]) / (count + 1);
                first[axis] += gap;
                step[axis] = tile[axis] + gap;
            },
            .repeat => {
                // "If centered ... the tile is in the middle of the area".
                first[axis] += (long - tile[axis]) / 2;
                step[axis] = tile[axis];
            },
            else => {},
        }
    }
    const target = rectOf(first[0], first[1], first[0] + tile[0], first[1] + tile[1]);
    const to = asked.to;
    if (step[0] == 0 and step[1] == 0) return partOf(asked, image, size, part, target);
    try to.beginPattern();
    try partOf(asked, image, size, part, target);
    const pattern = try to.endPattern(.{ .tile = target, .step = .{ .x = @floatCast(step[0]), .y = @floatCast(step[1]) } }, 1);
    try to.add(.fill_rect, .{ .rect = at, .paint = pattern });
}

/// `part` of an image that is as large as `size`, stretched to `target`.
fn partOf(asked: *const Asked, image: *const Image, size: [2]f64, part: dl.Rect, target: dl.Rect) Error!void {
    const to = asked.to;
    if (image.* == .picture and image.picture.what == .pixels) {
        const own = image.picture.what.pixels;
        const x = @as(f64, @floatFromInt(own.width)) / size[0];
        const y = @as(f64, @floatFromInt(own.height)) / size[1];
        return to.add(.image, .{
            .image = own.image,
            .source = .of(@floatCast(part.x * x), @floatCast(part.y * y), @floatCast(part.width * x), @floatCast(part.height * y)),
            .target = target,
            .sampling = images.samplingOf(asked.style),
        });
    }
    const x = @as(f64, target.width) / part.width;
    const y = @as(f64, target.height) / part.height;
    const all: dl.Rect = .{ .x = @floatCast(target.x - part.x * x), .y = @floatCast(target.y - part.y * y), .width = @floatCast(size[0] * x), .height = @floatCast(size[1] * y) };
    if (image.* == .gradient) {
        // Its angles are those of the image as it is before it is stretched.
        try to.add(.clip_rect, .{ .shape = .{ .rect = target } });
        try to.add(.transform, .{ .a = @floatCast(x), .d = @floatCast(y), .e = all.x, .f = all.y });
        if (try gradients.paint(asked, image.gradient, .of(0, 0, @floatCast(size[0]), @floatCast(size[1])))) |own| {
            // (A pixel more on each side, so that the clip alone says where it ends.)
            try to.add(.fill_rect, .{ .rect = .of(@floatCast(part.x - 2 / x), @floatCast(part.y - 2 / y), @floatCast(part.width + 4 / x), @floatCast(part.height + 4 / y)), .paint = own });
        }
        try to.pop();
        return to.pop();
    }
    if (image.* == .color) return to.add(.fill_rect, .{ .rect = target, .paint = .of(image.color) });
    try to.add(.clip_rect, .{ .shape = .{ .rect = target } });
    try image.draw(asked, all);
    try to.pop();
}

/// How many of a picture's own pixels are a px of it.
fn pixelsPerUnit(image: *const Image, size: [2]f64) [2]f64 {
    if (image.* == .picture and image.picture.what == .pixels) {
        const own = image.picture.what.pixels;
        return .{ @as(f64, @floatFromInt(own.width)) / size[0], @as(f64, @floatFromInt(own.height)) / size[1] };
    }
    return .{ 1, 1 };
}

fn sideOf(value: Value, i: usize) Value {
    return if (value == .image_quad) value.image_quad.sides[i] else value;
}

/// The four sides of `value` in px: a number is so many times the one of `units`, a percentage of `whole`, which is a width and a height.
fn quadOf(asked: *const Asked, value: Value, units: shapes.Sides, whole: [2]f64) Error!shapes.Sides {
    var out: shapes.Sides = undefined;
    for (&out, units, 0..) |*side, own, i| {
        const given = sideOf(value, i);
        side.* = @max(0, if (given == .number) given.number * own else try lengths.of(asked.scratch, given, whole[1 - i % 2]) orelse 0);
    }
    return out;
}

fn rectOf(x0: f64, y0: f64, x1: f64, y1: f64) dl.Rect {
    return .{ .x = @floatCast(x0), .y = @floatCast(y0), .width = @floatCast(@max(0, x1 - x0)), .height = @floatCast(@max(0, y1 - y0)) };
}

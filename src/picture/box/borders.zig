//! `border` and `outline` (CSS Backgrounds 3 4, Borders 4 3; UI 4 3).
//!
//! A side is one or two stripes along the edge, each of one colour (`Stripe`): a solid one is one of them, a double one two with a gap, and a groove two halves with light on
//! the one and shadow on the other. All stripes of one colour are one ring that is seen where those sides are (`wedge`), so no seam is where two sides of one colour meet. Dots and
//! dashes are strokes in the middle of the side.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const colors = @import("colors.zig");
const lengths = @import("lengths.zig");
const lines = @import("lines.zig");
const root = @import("root.zig");
const shapes = @import("shapes.zig");
const backgrounds = @import("backgrounds.zig");

const Asked = root.Asked;
const Error = root.Error;
const Keyword = css.style_values.Keyword;
const Longhand = css.properties.Longhand;
const Sides = shapes.Sides;
const top = shapes.top;
const right = shapes.right;
const bottom = shapes.bottom;
const left = shapes.left;

const Side = struct {
    width: f64 = 0,
    style: Keyword = .none,
    color: dl.Color = .black,

    fn isSeen(self: *const Side) bool {
        return self.width > 0 and self.style != .none and self.style != .hidden and self.color.alpha > 0;
    }

    fn isLike(self: *const Side, other: *const Side) bool {
        return self.style == other.style and std.meta.eql(self.color, other.color);
    }

    fn gaps(self: *const Side) ?lines.Gaps {
        return switch (self.style) {
            .dotted => .dotted,
            .dashed => .dashed,
            else => null,
        };
    }
};

const styles = [4]Longhand{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style };
const border_colors = [4]Longhand{ .border_top_color, .border_right_color, .border_bottom_color, .border_left_color };

pub fn box(asked: *const Asked, own: *const shapes.Shapes) Error!void {
    if (try backgrounds.borderImage(asked, own)) return;
    var sides: [4]Side = @splat(.{});
    var any = false;
    inline for (&sides, styles, border_colors, asked.box.borders) |*side, style, color, width| {
        if (width > 0) {
            side.* = .{ .width = width, .style = asked.style.keyword(style), .color = colors.used(asked.style, color) };
            any = any or side.isSeen();
        }
    }
    if (any) try paint(asked, own.border, &sides);
}

/// On which sides nothing can be seen through the outermost px of the box: those with a border of 2px or more, all of one colour. (Blink asks for all four, and a box that is parted by the end of a column has
/// thin lines there that the same box has not in one piece.)
pub fn hiddenEdges(asked: *const Asked) [4]bool {
    var out: [4]bool = @splat(false);
    if (asked.style.get(.border_image_source) != .keyword) return out;
    inline for (&out, styles, border_colors, asked.box.borders) |*hidden, style, color, width| {
        const is_whole = switch (asked.style.keyword(style)) {
            .solid, .inset, .outset, .groove, .ridge => true,
            else => false,
        };
        hidden.* = is_whole and width * asked.zoom >= 2 and colors.used(asked.style, color).alpha == 1;
    }
    return out;
}

/// Where its borders are, in black, whatever colour they have (`background-clip: border-area`).
pub fn stencil(asked: *const Asked, own: *const shapes.Shapes) Error!void {
    var sides: [4]Side = @splat(.{});
    inline for (&sides, styles, asked.box.borders) |*side, style, width| {
        if (width > 0) side.* = .{ .width = width, .style = asked.style.keyword(style), .color = .black };
    }
    return paint(asked, own.border, &sides);
}

/// Side `which` of the borders in the strip `asked.box`, as long as that is: one that two cells of a table share (Backgrounds 3 3.2: there `inset` is as `ridge`, and `outset` as
/// `groove`).
pub fn strip(asked: *const Asked, which: u8) Error!void {
    var side: Side = .{};
    inline for (styles, border_colors, 0..) |style, color, i| if (i == which) {
        side.style = asked.style.keyword(style);
        side.color = colors.used(asked.style, color);
    };
    return drawAlong(asked, &side, if (which % 2 == 0) top else left);
}

/// A line of `style` and `color` in the strip `asked.box`: as long as that is, and as thick. (Where a level one has two halves of an odd number of pixels the upper one has more, as at the bottom of a box:
/// Chrome 160, the only one that has such lines.)
pub fn drawLine(asked: *const Asked, style: Keyword, color: dl.Color, is_level: bool) Error!void {
    return drawAlong(asked, &.{ .style = style, .color = color }, if (is_level) bottom else left);
}

fn drawAlong(asked: *const Asked, given: *const Side, which: usize) Error!void {
    const is_level = which % 2 == 0;
    const at = asked.box.border;
    var side = given.*;
    side.width = if (is_level) at.height else at.width;
    if (!side.isSeen()) return;
    side.style = switch (side.style) {
        .inset => .ridge,
        .outset => .groove,
        else => |own| own,
    };
    if (side.gaps()) |gaps| {
        const x: f64 = @round(at.x);
        const y: f64 = @round(at.y);
        const half = side.width / 2;
        return if (is_level) lines.straight(asked.to, .{ x, y + half }, .{ x + at.width, y + half }, side.width, gaps, side.color) else lines.straight(asked.to, .{ x + half, y }, .{ x + half, y + at.height }, side.width, gaps, side.color);
    }
    for (stripesOf(&side, which)) |stripe| {
        const own = stripe orelse continue;
        const far: f32 = @floatCast(if (which == bottom) side.width - own.to else own.from);
        const thick: f32 = @floatCast(own.to - own.from);
        try asked.to.add(.fill_rect, .{ .rect = if (is_level) .of(at.x, at.y + far, at.width, thick) else .of(at.x + far, at.y, thick, at.height), .paint = .of(own.color) });
    }
}

/// `outline`, around the border box and `outline-offset` away from it; its corners are round where the box's are (UI 4 3: "should be follow the border-radius").
pub fn outline(of_piece: *const Asked) Error!void {
    // Each piece of a box on several lines has all of its sides: "outlines should be fully connected rather than open on some sides (as opposed to borders)" (UI 4 3; Chrome 160, Firefox 162, Safari 27.3).
    var whole = of_piece.*;
    whole.box.whole = whole.box.border;
    whole.box.is_cut = @splat(false);
    const asked = &whole;
    const style = asked.style.keyword(.outline_style);
    if (style == .none) return;
    const width = try lengths.of(asked.scratch, asked.style.get(.outline_width), 0) orelse 0;
    const offset = try lengths.of(asked.scratch, asked.style.get(.outline_offset), 0) orelse 0;
    const color = colors.used(asked.style, .outline_color);
    const own = try shapes.Shapes.of(asked);
    // (Whatever width the page says, none too: Chrome 160 and Firefox 162.)
    if (style == .auto) return if (color.alpha == 0) {} else ring(asked, outlineOf(own.border, offset, 0), asked.style.get(.outline_color));
    const side: Side = .{ .width = width, .style = style, .color = color };
    if (!side.isSeen()) return;
    try paint(asked, outlineOf(own.border, offset, width), &@splat(side));
}

/// The outer edge of an outline `width` wide that is `offset` away from `border`. "Negative values must cause the outline to shrink into the border box. Both the height and width of the outside of the shape
/// drawn by the outline should not become smaller than twice the computed value of the outline-width [...]. User agents should apply this constraint independently in each dimension" (UI 4 3.4).
fn outlineOf(border: shapes.Edge, offset: f64, width: f64) shapes.Edge {
    const across = @max(offset + width, width - @as(f64, border.rect.width) / 2);
    const down = @max(offset + width, width - @as(f64, border.rect.height) / 2);
    const by = @max(across, down);
    var out = shapes.around(border, by);
    if (across == down) return out;
    const less = [2]f32{ @floatCast(by - across), @floatCast(by - down) };
    out.rect = .of(out.rect.x + less[0], out.rect.y + less[1], @max(0, out.rect.width - 2 * less[0]), @max(0, out.rect.height - 2 * less[1]));
    return out;
}

/// `outline-style: auto`, which is the browser's to draw (UI 4 3.3): two lines that are seen on any ground, a dark one of 2 px on the edge `edge`, half of it outside, and a light one of
/// 1 px around it; the other way round on a dark page. A colour that the page gives is the first one's. (Chrome 160's is such; Firefox 162 has a blue one of 2 px outside of the edge
/// and Safari 27.3 a light blue one of 4 px, whatever colour the page gives.)
fn ring(asked: *const Asked, edge: shapes.Edge, given: css.style_values.Value) Error!void {
    const is_dark = asked.style.flags.used_color_scheme == .dark;
    var inner: dl.Color = if (is_dark) .white else .hex(0x101010);
    if (given != .color or given.color != .current) inner = colors.used(asked.style, .outline_color);
    const outer: dl.Color = if (is_dark) .hex(0x101010) else .white;
    var shape = edge;
    // (A corner is never sharp.)
    const least: f32 = @min(3, @min(edge.rect.width, edge.rect.height) / 2);
    for (&shape.radii) |*radius| radius.* = .{ .x = @max(radius.x, least), .y = @max(radius.y, least) };
    const is_cut = try asked.box.cut(asked.to);
    try paint(asked, shapes.around(shape, 2), &@splat(.{ .width = 1, .style = .solid, .color = outer }));
    try paint(asked, shapes.around(shape, 1), &@splat(.{ .width = 2, .style = .solid, .color = inner }));
    if (is_cut) try asked.to.pop();
}

const Stripe = struct { from: f64, to: f64, color: dl.Color, width: f64 };

/// What side `which` is made of, from the outside in.
fn stripesOf(side: *const Side, which: usize) [2]?Stripe {
    const w = side.width;
    const near = which == top or which == left;
    return switch (side.style) {
        .double => double: {
            // (Under 3 px it has no room for a gap.)
            if (w < 3) break :double .{ .{ .from = 0, .to = w, .color = side.color, .width = w }, null };
            // The gap is as wide as a line, and where 3 does not divide the width the lines have what is left.
            const line = @round(w / 3);
            break :double .{ .{ .from = 0, .to = line, .color = side.color, .width = w }, .{ .from = w - line, .to = w, .color = side.color, .width = w } };
        },
        .inset, .outset => shade: {
            const shades = colors.reliefOf(side.color);
            break :shade .{ .{ .from = 0, .to = w, .color = if (near == (side.style == .inset)) shades.dark else shades.light, .width = w }, null };
        },
        .groove, .ridge => shade: {
            const shades = colors.reliefOf(side.color);
            const is_dark = near == (side.style == .groove);
            const half = if (w < 2) w / 2 else @floor(w / 2);
            break :shade .{
                .{ .from = 0, .to = half, .color = if (is_dark) shades.dark else shades.light, .width = w },
                .{ .from = half, .to = w, .color = if (is_dark) shades.light else shades.dark, .width = w },
            };
        },
        else => .{ .{ .from = 0, .to = w, .color = side.color, .width = w }, null },
    };
}

/// The sides of a box whose outer edge is `outer`.
fn paint(asked: *const Asked, outer: shapes.Edge, sides: *const [4]Side) Error!void {
    if (outer.rect.width <= 0 or outer.rect.height <= 0) return;
    const to = asked.to;
    var widths: Sides = undefined;
    for (&widths, sides) |*width, *side| width.* = side.width;
    for (0..2) |k| {
        var all: [4]?Stripe = @splat(null);
        var left_over: [4]?Stripe = @splat(null);
        for (&all, &left_over, sides, 0..) |*stripe, *seen, *side, i| {
            if (side.width > 0) stripe.* = stripesOf(side, i)[k];
            if (side.isSeen() and side.gaps() == null) seen.* = stripe.*;
        }
        while (for (left_over) |stripe| {
            if (stripe) |first| break first;
        } else null) |first| {
            // All that have its colour. Up to the line to another side the stripe is as deep in that as the other's own is, or as it is in its own.
            var these: [4]bool = @splat(false);
            var from: Sides = undefined;
            var until: Sides = undefined;
            for (&from, &until, all, widths) |*begins, *ends, stripe, width| {
                begins.* = if (stripe) |own| own.from else first.from / first.width * width;
                ends.* = if (stripe) |own| own.to else first.to / first.width * width;
            }
            for (&left_over, 0..) |*stripe, i| if (stripe.*) |own| if (std.meta.eql(own.color, first.color)) {
                these[i] = true;
                from[i] = own.from;
                until[i] = own.to;
                stripe.* = null;
            };
            // Of a side with none of its own there is nothing to be seen: where it has no width, there is no need to cut it off.
            const is_all = for (these, widths) |is, width| {
                if (!is and width > 0) break false;
            } else true;
            if (!is_all) {
                // (Those that are still to come are painted over the edge of these.)
                var later: [4]bool = undefined;
                for (&later, left_over) |*is, stripe| is.* = if (stripe) |own| own.color.alpha == 1 else false;
                try to.add(.clip_path, .{ .path = try wedges(to, outer.rect, &widths, &these, &later) });
            }
            try shapes.ring(to, &shapes.within(outer, from), &shapes.within(outer, until), .of(first.color));
            if (!is_all) try to.pop();
        }
    }
    try gapped(to, asked.zoom, outer, sides, &widths);
}

/// Dotted and dashed sides.
fn gapped(to: *dl.Builder, zoom: f32, given: shapes.Edge, sides: *const [4]Side, widths: *const Sides) Error!void {
    var any = false;
    var same = true;
    for (sides) |*side| {
        if (side.isSeen() and side.gaps() != null) any = true;
        if (!side.isLike(&sides[0]) or side.width != sides[0].width) same = false;
    }
    if (!any) return;
    // A stroke is where it is, and the edges of a box are on whole pixels.
    var outer = given;
    outer.rect = shapes.onPixels(given.rect, zoom);
    if (outer.isRound()) {
        var half: Sides = undefined;
        for (&half, widths) |*to_, width| to_.* = width / 2;
        const middle = shapes.within(outer, half);
        const length = perimeterOf(&middle.round());
        const path = if (middle.contour == null) try roundPath(to, &middle.round()) else around: {
            try to.beginPath();
            try middle.addTo(to);
            break :around try to.endPath();
        };
        if (same) return lines.Stroke.add(.of(sides[0].gaps().?, length, sides[0].width, true), to, path, sides[0].width, sides[0].color);
        for (sides, 0..) |*side, i| {
            const gaps = (if (side.isSeen()) side.gaps() else null) orelse continue;
            var this: [4]bool = @splat(false);
            this[i] = true;
            try to.add(.clip_path, .{ .path = try wedges(to, outer.rect, widths, &this, &@splat(false)) });
            try lines.Stroke.add(.of(gaps, length, side.width, true), to, path, side.width, side.color);
            try to.pop();
        }
        return;
    }
    const x0: f64 = outer.rect.x;
    const y0: f64 = outer.rect.y;
    const x1 = x0 + outer.rect.width;
    const y1 = y0 + outer.rect.height;
    for (sides, 0..) |*side, i| {
        const gaps = (if (side.isSeen()) side.gaps() else null) orelse continue;
        const half = side.width / 2;
        // Up to the corners, where the next side has a dash, or a dot, of its own on the same place, or is another one.
        var is_cut = false;
        for ([2]usize{ (i + 3) % 4, (i + 1) % 4 }) |beside| {
            const other = &sides[beside];
            if (other.width > 0 and !(other.isLike(side) and other.width == side.width)) is_cut = true;
        }
        if (is_cut) {
            var this: [4]bool = @splat(false);
            this[i] = true;
            try to.add(.clip_path, .{ .path = try wedges(to, outer.rect, widths, &this, &@splat(false)) });
        }
        const from: [2]f64, const end: [2]f64 = switch (i) {
            top => .{ .{ x0, y0 + half }, .{ x1, y0 + half } },
            right => .{ .{ x1 - half, y0 }, .{ x1 - half, y1 } },
            bottom => .{ .{ x0, y1 - half }, .{ x1, y1 - half } },
            else => .{ .{ x0 + half, y0 }, .{ x0 + half, y1 } },
        };
        try lines.straight(to, from, end, side.width, gaps, side.color);
        if (is_cut) try to.pop();
    }
}

/// A path around where `these` sides are of a box with borders so wide: each is cut off from the one beside it by the line through the outer and the inner corner
/// (Backgrounds 3 5.3: "the center of the color and style transitions ... at the point ... along the curve"; for a square corner a line is what every browser has), up to where it
/// meets another. Beside one that is painted `later` it goes a pixel farther, so that nothing of what is below is seen between the two.
fn wedges(to: *dl.Builder, rect: dl.Rect, widths: *const Sides, these: *const [4]bool, later: *const [4]bool) Error!u32 {
    const corners = [4][2]f64{
        .{ rect.x, rect.y },
        .{ @as(f64, rect.x) + rect.width, rect.y },
        .{ @as(f64, rect.x) + rect.width, @as(f64, rect.y) + rect.height },
        .{ rect.x, @as(f64, rect.y) + rect.height },
    };
    // Which way each side goes, and which way is inside.
    const along = [4][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
    const inside = [4][2]f64{ .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 }, .{ 1, 0 } };
    try to.beginPath();
    for (these, 0..) |is, i| {
        if (!is) continue;
        const own = widths[i];
        const before = widths[(i + 3) % 4];
        const after = widths[(i + 1) % 4];
        const long: f64 = if (i % 2 == 0) rect.width else rect.height;
        const deep: f64 = if (i % 2 == 0) rect.height else rect.width;
        const opposite = widths[(i + 2) % 4];
        // As deep as the half that is its own, or to where its two lines meet.
        const depth = @min(deep * own / (own + opposite), if (before + after > 0) long / (before + after) * own else std.math.inf(f64));
        const wide = [2]f64{
            if (these[(i + 3) % 4]) 0 else if (before == 0) 2 else if (later[(i + 3) % 4]) 1 else 0,
            if (these[(i + 1) % 4]) 0 else if (after == 0) 2 else if (later[(i + 1) % 4]) 1 else 0,
        };
        // Two points on the line at its beginning, one a little outside and one inside, and two at its end.
        const outside = 2.0;
        const a = corners[i];
        const b = corners[(i + 1) % 4];
        const points = [4][2]f64{
            place(a, along[i], -before / own * outside - wide[0], inside[i], -outside),
            place(b, along[i], after / own * outside + wide[1], inside[i], -outside),
            place(b, along[i], -after / own * depth + wide[1], inside[i], depth),
            place(a, along[i], before / own * depth - wide[0], inside[i], depth),
        };
        for (points, 0..) |p, k| if (k == 0) try to.moveTo(@floatCast(p[0]), @floatCast(p[1])) else try to.lineTo(@floatCast(p[0]), @floatCast(p[1]));
        try to.close();
    }
    return to.endPath();
}

fn place(from: [2]f64, along: [2]f64, far: f64, inside: [2]f64, deep: f64) [2]f64 {
    return .{ from[0] + along[0] * far + inside[0] * deep, from[1] + along[1] * far + inside[1] * deep };
}

/// How a quarter of an ellipse is a cubic curve: how far its control points are from the ends, of the radius.
pub const quarter = 0.5522847498;

/// The path around `shape`, from the end of the top left corner with the clock.
pub fn roundPath(to: *dl.Builder, shape: *const dl.RoundRect) Error!u32 {
    try to.beginPath();
    try addRound(to, shape);
    return to.endPath();
}

pub fn addRound(to: *dl.Builder, shape: *const dl.RoundRect) Error!void {
    const x0 = shape.rect.x;
    const y0 = shape.rect.y;
    const x1 = x0 + shape.rect.width;
    const y1 = y0 + shape.rect.height;
    const r = &shape.radii;
    const k = 1 - quarter;
    try to.moveTo(x0 + r[0].x, y0);
    try to.lineTo(x1 - r[1].x, y0);
    if (r[1].x > 0) try to.cubicTo(.{ .x = x1 - r[1].x * k, .y = y0 }, .{ .x = x1, .y = y0 + r[1].y * k }, .{ .x = x1, .y = y0 + r[1].y });
    try to.lineTo(x1, y1 - r[2].y);
    if (r[2].x > 0) try to.cubicTo(.{ .x = x1, .y = y1 - r[2].y * k }, .{ .x = x1 - r[2].x * k, .y = y1 }, .{ .x = x1 - r[2].x, .y = y1 });
    try to.lineTo(x0 + r[3].x, y1);
    if (r[3].x > 0) try to.cubicTo(.{ .x = x0 + r[3].x * k, .y = y1 }, .{ .x = x0, .y = y1 - r[3].y * k }, .{ .x = x0, .y = y1 - r[3].y });
    try to.lineTo(x0, y0 + r[0].y);
    if (r[0].x > 0) try to.cubicTo(.{ .x = x0, .y = y0 + r[0].y * k }, .{ .x = x0 + r[0].x * k, .y = y0 }, .{ .x = x0 + r[0].x, .y = y0 });
    try to.close();
}

fn perimeterOf(shape: *const dl.RoundRect) f64 {
    var all: f64 = 2 * (@as(f64, shape.rect.width) + shape.rect.height);
    for (shape.radii) |r| {
        if (r.x <= 0 or r.y <= 0) continue;
        const a: f64 = r.x;
        const b: f64 = r.y;
        // (A quarter of an ellipse, by Ramanujan.)
        all += std.math.pi / 4.0 * (3 * (a + b) - @sqrt((3 * a + b) * (a + 3 * b))) - a - b;
    }
    return all;
}

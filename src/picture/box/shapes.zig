//! The edges of a box, with its round corners (CSS Backgrounds 3 5, Borders 4 3), and what of them a piece of it shows.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const root = @import("root.zig");

const Asked = root.Asked;
const Error = root.Error;

/// From the top one round.
pub const Sides = [4]f64;

pub const top = 0;
pub const right = 1;
pub const bottom = 2;
pub const left = 3;

/// Where a box is, in px.
pub const Box = struct {
    /// The border box of what is painted: all of it, or the piece of it that is on one line or in one column.
    border: dl.Rect,
    /// How thick its borders and its paddings are.
    borders: Sides = @splat(0),
    paddings: Sides = @splat(0),
    /// All pieces beside one another, or below one another: what `box-decoration-break: slice` paints, and then cuts.
    whole: dl.Rect,
    /// Which sides of this piece are no edge of the box, but where it was cut.
    is_cut: [4]bool = @splat(false),
    /// The window: what `background-attachment: fixed` goes by.
    window: dl.Rect = .{},
    /// What a scroll container scrolls, where that is now: what `background-attachment: local` goes by.
    scrolled: ?dl.Rect = null,

    pub fn of(border: dl.Rect) Box {
        return .{ .border = border, .whole = border };
    }

    /// What comes is seen on this piece alone, up to a `pop`, where the answer is yes. (A shadow is seen beyond the edges that are the box's own.)
    pub fn cut(self: *const Box, to: *dl.Builder) Error!bool {
        var beyond: Sides = @splat(-far);
        var any = false;
        for (&beyond, self.is_cut) |*side, is| if (is) {
            side.* = 0;
            any = true;
        };
        if (any) try to.add(.clip_rect, .{ .shape = .{ .rect = inset(self.border, beyond) } });
        return any;
    }
};

/// Farther than a shadow goes.
const far = 1e6;

/// The three edges of a whole box.
pub const Shapes = struct {
    border: dl.RoundRect,
    padding: dl.RoundRect,
    content: dl.RoundRect,

    pub fn of(asked: *const Asked) Error!Shapes {
        const box = &asked.box;
        var border: dl.RoundRect = .{ .rect = box.whole };
        if (try css.used_corners.of(asked.scratch, asked.style, box.whole.width, box.whole.height)) |corners| {
            for (&border.radii, corners.radii) |*radius, own| radius.* = .{ .x = @floatCast(own[0]), .y = @floatCast(own[1]) };
        }
        const padding = within(border, box.borders);
        return .{ .border = border, .padding = padding, .content = within(padding, box.paddings) };
    }
};

pub fn negative(sides: Sides) Sides {
    var out = sides;
    for (&out) |*side| side.* = -side.*;
    return out;
}

/// `rect` without so much on each side.
pub fn inset(rect: dl.Rect, by: Sides) dl.Rect {
    const x = @as(f64, rect.x) + by[left];
    const y = @as(f64, rect.y) + by[top];
    return .{ .x = @floatCast(x), .y = @floatCast(y), .width = @floatCast(@max(0, rect.width - by[left] - by[right])), .height = @floatCast(@max(0, rect.height - by[top] - by[bottom])) };
}

/// The edge inside of `shape` that is so far from it on each side (Backgrounds 3 5.2: "the outer border radius minus the corresponding border thickness", and none
/// below 0).
pub fn within(shape: dl.RoundRect, by: Sides) dl.RoundRect {
    var out: dl.RoundRect = .{ .rect = inset(shape.rect, by) };
    if (!shape.isRound()) return out;
    for (&out.radii, shape.radii, 0..) |*radius, own, i| {
        const across: f32 = @floatCast(by[if (i == 0 or i == 3) left else right]);
        const down: f32 = @floatCast(by[if (i < 2) top else bottom]);
        if (own.x > across and own.y > down) radius.* = .{ .x = own.x - across, .y = own.y - down };
    }
    return out;
}

/// The edge outside of `shape`, `by` from it (for a shadow's spread, an outline and a margin): the corners get rounder by as much, and one that is hardly round by less, so that a sharp corner stays
/// one. (Borders 4 3.3.1, "outset-adjusted border radius", which counts how much of the box is round too: a circle's shadow is a circle, however small the circle is.)
pub fn around(shape: dl.RoundRect, by: f64) dl.RoundRect {
    if (by == 0) return shape;
    if (by < 0) return within(shape, @splat(-by));
    var out: dl.RoundRect = .{ .rect = inset(shape.rect, @splat(-by)) };
    if (!shape.isRound()) return out;
    for (&out.radii, shape.radii) |*radius, own| {
        if (own.x <= 0 or own.y <= 0) continue;
        // "Let coverage be 2 * min(corner radius's width / edge's width, corner radius's height / edge's height)."
        const coverage = 2 * @min(@as(f64, own.x) / shape.rect.width, @as(f64, own.y) / shape.rect.height);
        radius.* = .{ .x = grown(own.x, by, coverage), .y = grown(own.y, by, coverage) };
    }
    return fitted(out);
}

/// "If radius is greater than outset, or coverage is greater than 1, then return radius + outset. Let ratio be radius / outset. Return radius + outset * (1 - (1 - ratio)^3 * (1 - coverage^3))."
fn grown(radius: f32, by: f64, coverage: f64) f32 {
    const own: f64 = radius;
    if (own > by or coverage > 1) return @floatCast(own + by);
    const rest = 1 - own / by;
    return @floatCast(own + by * (1 - rest * rest * rest * (1 - coverage * coverage * coverage)));
}

/// `shape` with its corners made smaller where two have no room beside one another (Backgrounds 3 5.5).
pub fn fitted(shape: dl.RoundRect) dl.RoundRect {
    const r = &shape.radii;
    var least: f32 = 1;
    for ([4][2]f32{
        .{ shape.rect.width, r[0].x + r[1].x },
        .{ shape.rect.height, r[1].y + r[2].y },
        .{ shape.rect.width, r[2].x + r[3].x },
        .{ shape.rect.height, r[3].y + r[0].y },
    }) |side| {
        if (side[1] > side[0]) least = @min(least, side[0] / side[1]);
    }
    if (least == 1) return shape;
    var out = shape;
    for (&out.radii) |*radius| radius.* = .{ .x = radius.x * least, .y = radius.y * least };
    return out;
}

/// Fills `shape`, whose sides are those of a box.
pub fn fill(to: *dl.Builder, shape: dl.RoundRect, paint: dl.Paint) Error!void {
    if (shape.rect.width <= 0 or shape.rect.height <= 0) return;
    return if (shape.isRound()) to.add(.fill_round_rect, .{ .shape = shape, .paint = paint }) else to.add(.fill_rect, .{ .rect = shape.rect, .paint = paint });
}

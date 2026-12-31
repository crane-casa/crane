//! The edges of a box, with its round corners (CSS Backgrounds 3 5, Borders 4 3), and what of them a piece of it shows.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const root = @import("root.zig");
const borders = @import("borders.zig");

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
    /// Of a row of a table, a column or a group: how far its background goes where a cell of it goes on beyond it. (Its images are placed in `whole`.)
    cells: ?dl.Rect = null,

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

/// An edge of a box: a rectangle with round corners, or with others (Borders 4 3.7), which a list has as a path alone.
pub const Edge = struct {
    rect: dl.Rect = .{},
    radii: [4]dl.Point = @splat(.{}),
    contour: ?dl.Contour = null,

    pub fn isRound(self: *const Edge) bool {
        for (self.radii) |r| if (r.x > 0 and r.y > 0) return true;
        return self.contour != null;
    }

    /// (With its corners as round ones.)
    pub fn round(self: *const Edge) dl.RoundRect {
        return .{ .rect = self.rect, .radii = self.radii };
    }

    pub fn move(self: *Edge, x: f64, y: f64) void {
        const across: f32 = @floatCast(x);
        const down: f32 = @floatCast(y);
        self.rect.x += across;
        self.rect.y += down;
        if (self.contour) |*own| {
            own.outer.rect.x += across;
            own.outer.rect.y += down;
        }
    }

    /// Added to the path that is being made.
    pub fn addTo(self: *const Edge, to: *dl.Builder) Error!void {
        return if (self.contour) |*own| own.addTo(to) else borders.addRound(to, &self.round());
    }

    fn path(self: *const Edge, to: *dl.Builder) Error!u32 {
        try to.beginPath();
        try self.addTo(to);
        return to.endPath();
    }

    /// Nothing outside of it is seen, up to a `pop`.
    pub fn clip(self: *const Edge, to: *dl.Builder) Error!void {
        return if (self.contour != null) to.add(.clip_path, .{ .path = try self.path(to) }) else to.add(.clip_rect, .{ .shape = self.round() });
    }

    /// Nothing inside of it is seen.
    pub fn clipOut(self: *const Edge, to: *dl.Builder) Error!void {
        try to.beginPath();
        try borders.addRound(to, &.{ .rect = everywhere });
        try self.addTo(to);
        return to.add(.clip_path, .{ .path = try to.endPath(), .rule = .evenodd });
    }
};

pub const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);

/// Fills what is between two edges of a box.
pub fn ring(to: *dl.Builder, outer: *const Edge, inner: *const Edge, paint: dl.Paint) Error!void {
    if (outer.contour == null and inner.contour == null) return to.add(.fill_ring, .{ .outer = outer.round(), .inner = inner.round(), .paint = paint });
    try to.beginPath();
    try outer.addTo(to);
    try inner.addTo(to);
    return to.add(.fill_path, .{ .path = try to.endPath(), .rule = .evenodd, .paint = paint });
}

/// The three edges of a whole box.
pub const Shapes = struct {
    border: Edge,
    padding: Edge,
    content: Edge,

    pub fn of(asked: *const Asked) Error!Shapes {
        const box = &asked.box;
        var border: Edge = .{ .rect = box.whole };
        if (try css.used_corners.of(asked.scratch, asked.style, box.whole.width, box.whole.height)) |corners| {
            for (&border.radii, corners.radii) |*radius, own| radius.* = .{ .x = @floatCast(own[0]), .y = @floatCast(own[1]) };
            if (!std.mem.allEqual(f64, &corners.shapes, 1)) border.contour = .{ .outer = border.round(), .shapes = corners.shapes };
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

/// The sides of a box are on whole pixels, and what is placed in it is with them. `zoom`: how many px of the page one is here.
pub fn onPixels(rect: dl.Rect, zoom: f32) dl.Rect {
    const x = @floor(rect.x * zoom + 0.5);
    const y = @floor(rect.y * zoom + 0.5);
    return .{ .x = x / zoom, .y = y / zoom, .width = (@floor((rect.x + rect.width) * zoom + 0.5) - x) / zoom, .height = (@floor((rect.y + rect.height) * zoom + 0.5) - y) / zoom };
}

/// What moves `rect` to where `onPixels` has it; null where it is there. A drawing is stretched so, and not made for another size, for which it might have another shape.
pub fn toPixels(rect: dl.Rect, zoom: f32) ?dl.Matrix {
    if (!(rect.width > 0 and rect.height > 0)) return null;
    const whole = onPixels(rect, zoom);
    if (!(whole.width > 0 and whole.height > 0) or std.meta.eql(whole, rect)) return null;
    const across = whole.width / rect.width;
    const down = whole.height / rect.height;
    return .{ .a = across, .b = 0, .c = 0, .d = down, .e = whole.x - rect.x * across, .f = whole.y - rect.y * down };
}

/// `rect` without so much on each side.
pub fn inset(rect: dl.Rect, by: Sides) dl.Rect {
    const x = @as(f64, rect.x) + by[left];
    const y = @as(f64, rect.y) + by[top];
    return .{ .x = @floatCast(x), .y = @floatCast(y), .width = @floatCast(@max(0, rect.width - by[left] - by[right])), .height = @floatCast(@max(0, rect.height - by[top] - by[bottom])) };
}

/// The edge inside of `shape` that is so far from it on each side (Backgrounds 3 5.2: "the outer border radius minus the corresponding border thickness", and none
/// below 0).
pub fn within(shape: Edge, by: Sides) Edge {
    var out: Edge = .{ .rect = inset(shape.rect, by), .contour = if (shape.contour) |*own| own.within(by) else null };
    if (!shape.isRound()) return out;
    for (&out.radii, shape.radii, 0..) |*radius, own, i| {
        const across: f32 = @floatCast(by[if (i == 0 or i == 3) left else right]);
        const down: f32 = @floatCast(by[if (i < 2) top else bottom]);
        if (own.x > across and own.y > down) radius.* = .{ .x = own.x - across, .y = own.y - down };
    }
    // (A corner that is larger than the edge is goes out of it on the sides across from it: a list has no such rectangle.)
    if (out.contour == null and out.rect.width > 0 and out.rect.height > 0 and isCrowded(&out)) out.contour = .{ .outer = shape.round(), .shapes = @splat(1), .insets = by };
    return out;
}

fn isCrowded(edge: *const Edge) bool {
    const r = &edge.radii;
    const slack = 1e-3;
    return r[0].x + r[1].x > edge.rect.width + slack or r[3].x + r[2].x > edge.rect.width + slack or r[0].y + r[3].y > edge.rect.height + slack or r[1].y + r[2].y > edge.rect.height + slack;
}

/// The edge outside of `shape`, `by` from it (for a shadow's spread, an outline and a margin): the corners get rounder by as much, and one that is hardly round by less, so that a sharp corner stays
/// one. (Borders 4 3.3.1, "outset-adjusted border radius", which counts how much of the box is round too: a circle's shadow is a circle, however small the circle is.)
pub fn around(shape: Edge, by: f64) Edge {
    if (by == 0) return shape;
    if (by < 0) return within(shape, @splat(-by));
    var out: Edge = .{ .rect = inset(shape.rect, @splat(-by)), .contour = if (shape.contour) |*own| own.within(@splat(-by)) else null };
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
pub fn fitted(shape: Edge) Edge {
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
pub fn fill(to: *dl.Builder, shape: Edge, paint: dl.Paint) Error!void {
    if (shape.rect.width <= 0 or shape.rect.height <= 0) return;
    if (shape.contour != null) return to.add(.fill_path, .{ .path = try shape.path(to), .paint = paint });
    return if (shape.isRound()) to.add(.fill_round_rect, .{ .shape = shape.round(), .paint = paint }) else to.add(.fill_rect, .{ .rect = shape.rect, .paint = paint });
}

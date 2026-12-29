//! A letter that is a drawing of others (`COLR` version 1, OpenType 1.9.1): the font's letters filled with colours and gradients, moved, turned and mixed, as a tree of small tables (`Paint`). It is written
//! into a display list as what it is: paths, gradients, transforms and layers, so that it is as sharp at any size, on paper too.
//!
//! The tree comes from a file of a page, and may be damaged: each number is looked at (`bytes`), and it may be so deep and have so many nodes (`most_depth`, `most_nodes`), whatever it says.
//!
//! TODO: what an axis of a variable font makes of a colour, a gradient or a transform (the formats with `Var`): it is as the axis has it at its default.
//!
//! The specification has all of it; how Skia (SkScalerContext_FreeType_common.cpp) and FreeType (ttcolr.c) walk it was read, and nothing taken.

const std = @import("std");
const list = @import("display_list");
const invariant = @import("invariant");
const sorting = @import("sorting");
const bytes = @import("bytes.zig");
const coloured = @import("coloured.zig");
const Font = @import("font.zig").Font;
const Outline = @import("outline.zig").Outline;
const Allocator = std.mem.Allocator;
const Matrix = list.Matrix;
const Point = list.Point;
const u8At = bytes.u8At;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;
const u24At = bytes.u24At;
const f2dot14At = bytes.f2dot14At;

const most_depth = 32;
const most_nodes = 4096;
const most_stops = 256;

/// The colours that a letter is drawn in: number `n` of the font's palette, and `coloured.Layer.of_text` that of the text; null for one that there is none of.
pub const Colours = struct {
    context: *const anyopaque,
    of: *const fn (context: *const anyopaque, number: u16) ?list.Color,
};

/// Where the tree of a letter begins in the table.
const Tree = struct { colr: []const u8, paint: usize };

/// Whether `font` has such a drawing for `glyph`.
pub fn has(font: *const Font, glyph: u16) bool {
    if (!font.has_colours) return false;
    const colr = font.table("COLR") catch return false;
    return (treeOf(colr, glyph) catch null) != null;
}

fn treeOf(colr: []const u8, glyph: u16) bytes.Error!?Tree {
    if (try u16At(colr, 0) < 1) return null;
    const start: usize = try u32At(colr, 14);
    if (start == 0) return null;
    const all = try bytes.from(colr, start);
    var least: usize = 0;
    var most: usize = try u32At(all, 0);
    while (least < most) {
        const middle = least + (most - least) / 2;
        const own = try u16At(all, 4 +| 6 *| middle);
        if (own == glyph) return .{ .colr = colr, .paint = start +| @as(usize, try u32At(all, 6 +| 6 *| middle)) };
        if (own < glyph) least = middle + 1 else most = middle;
    }
    return null;
}

/// Writes the drawing of `glyph`, `size` high, with its origin at `at`, into `to`. False: there is none, or it is damaged, and nothing was written. `arena`: for the time of the call.
pub fn write(arena: Allocator, font: *const Font, glyph: u16, size: f32, at: Point, colours: Colours, to: *list.Builder) list.BuildError!bool {
    if (!font.has_colours) return false;
    const tree = (treeOf(font.table("COLR") catch return false, glyph) catch return false) orelse return false;
    var checker: Walk = .{ .arena = arena, .font = font, .colr = tree.colr, .size = size, .colours = colours, .to = null };
    // (Once without a word of it, so that nothing is left open where the tree ends in the middle.)
    checker.letter(glyph, tree.paint) catch |err| switch (err) {
        error.BadFont => return false,
        else => |other| return other,
    };
    var walk: Walk = .{ .arena = arena, .font = font, .colr = tree.colr, .size = size, .colours = colours, .to = to };
    try to.add(.transform, .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = at.x, .f = at.y });
    walk.letter(glyph, tree.paint) catch |err| switch (err) {
        error.BadFont => invariant.fail(@src(), "the same drawing was read to its end just now"),
        else => |other| return other,
    };
    try to.pop();
    return true;
}

const Error = list.BuildError || bytes.Error;

const Walk = struct {
    arena: Allocator,
    font: *const Font,
    colr: []const u8,
    size: f32,
    colours: Colours,
    /// Null: the tree is only looked at.
    to: ?*list.Builder,
    depth: usize = 0,
    nodes: usize = 0,
    outline: Outline = .{},

    /// The drawing of `glyph`, cut off at the box that the font says for it.
    fn letter(self: *Walk, glyph: u16, at: usize) Error!void {
        const box = try self.boxOf(glyph);
        if (box) |own| if (self.to) |to| try to.add(.clip_rect, .{ .shape = .{ .rect = own }, .edges = .exact });
        try self.paint(at);
        if (box != null) try self.pop();
    }

    fn pop(self: *Walk) Error!void {
        if (self.to) |to| try to.pop();
    }

    fn scale(self: *const Walk) f32 {
        return self.size / self.font.units_per_em;
    }

    fn boxOf(self: *Walk, glyph: u16) Error!?list.Rect {
        const start: usize = try u32At(self.colr, 22);
        if (start == 0) return null;
        const all = try bytes.from(self.colr, start);
        var least: usize = 0;
        var most: usize = try u32At(all, 1);
        while (least < most) {
            const middle = least + (most - least) / 2;
            const clip = try bytes.some(all, 5 +| 7 *| middle, 7);
            if (glyph > try u16At(clip, 2)) {
                least = middle + 1;
            } else if (glyph < try u16At(clip, 0)) {
                most = middle;
            } else {
                const box = try bytes.from(all, try u24At(clip, 4));
                const s = self.scale();
                var sides: [4]f32 = undefined;
                for (&sides, 0..) |*side, i| side.* = s * @as(f32, @floatFromInt(try i16At(box, 1 + 2 * i)));
                return .{ .x = sides[0], .y = -sides[3], .width = @max(0, sides[2] - sides[0]), .height = @max(0, sides[3] - sides[1]) };
            }
        }
        return null;
    }

    fn number(node: []const u8, at: usize) bytes.Error!f32 {
        return @floatFromInt(try i16At(node, at));
    }

    /// Of the paint at `at` in the table: what it draws, within the clips around it.
    fn paint(self: *Walk, at: usize) Error!void {
        self.depth += 1;
        defer self.depth -= 1;
        self.nodes += 1;
        if (self.depth > most_depth or self.nodes > most_nodes) return error.BadFont;
        const node = try bytes.from(self.colr, at);
        const format = try u8At(node, 0);
        switch (format) {
            1 => {
                const start: usize = try u32At(self.colr, 18);
                const layers = try bytes.from(self.colr, start);
                const first = try u32At(node, 2);
                for (0..try u8At(node, 1)) |i| {
                    const which = @as(usize, first) + i;
                    if (which >= try u32At(layers, 0)) return error.BadFont;
                    try self.paint(start +| try u32At(layers, 4 +| 4 *| which));
                }
            },
            2...9 => {
                const own = (try self.leaf(node)) orelse return;
                if (self.to) |to| try to.add(.fill_rect, .{ .rect = .of(-1e5, -1e5, 2e5, 2e5), .paint = own, .edges = .exact });
            },
            10 => {
                const glyph = try u16At(node, 4);
                if (glyph >= self.font.glyph_count) return error.BadFont;
                const inner = at +| try u24At(node, 1);
                const child = try bytes.from(self.colr, inner);
                const kind = try u8At(child, 0);
                if (kind >= 2 and kind <= 9) {
                    self.nodes += 1;
                    const own = (try self.leaf(child)) orelse return;
                    if (self.to) |to| try to.add(.fill_path, .{ .path = (try self.path(glyph)) orelse return, .paint = own });
                    return;
                }
                if (self.to) |to| {
                    // (Nothing is within a letter that has nothing.)
                    const own = (try self.path(glyph)) orelse return;
                    try to.add(.clip_path, .{ .path = own });
                }
                try self.paint(inner);
                try self.pop();
            },
            11 => {
                const glyph = try u16At(node, 1);
                const own = (try treeOf(self.colr, glyph)) orelse return error.BadFont;
                try self.letter(glyph, own.paint);
            },
            12...31 => {
                const m = try self.matrixOf(node, format, at);
                if (self.to) |to| try to.add(.transform, m);
                try self.paint(at +| try u24At(node, 1));
                try self.pop();
            },
            32 => {
                const said = try u8At(node, 4);
                const mode = modeOf(said) orelse return error.BadFont;
                const everywhere: list.Rect = .of(-1e5, -1e5, 2e5, 2e5);
                if (self.to) |to| try to.add(.layer, .{ .bounds = everywhere });
                try self.paint(at +| try u24At(node, 5));
                // (`COMPOSITE_DEST` is what is there alone.)
                if (said != 2) {
                    if (self.to) |to| try to.add(.layer, .{ .bounds = everywhere, .mode = mode });
                    try self.paint(at +| try u24At(node, 1));
                    try self.pop();
                }
                try self.pop();
            },
            else => return error.BadFont,
        }
    }

    /// Letter `glyph` of the font as a path of the list; null for one with nothing in it.
    fn path(self: *Walk, glyph: u16) Error!?u32 {
        const to = self.to.?;
        self.outline.clear();
        try self.font.outline(self.arena, glyph, self.size, .{}, &self.outline);
        if (self.outline.isEmpty()) return null;
        try to.beginPath();
        var points = self.outline.points.items;
        var is_open = false;
        for (self.outline.verbs.items) |verb| switch (verb) {
            .move => {
                if (is_open) try to.close();
                try to.moveTo(points[0].x, points[0].y);
                points = points[1..];
                is_open = true;
            },
            .line => {
                try to.lineTo(points[0].x, points[0].y);
                points = points[1..];
            },
            .quad => {
                try to.quadTo(points[0], points[1]);
                points = points[2..];
            },
            .cubic => {
                try to.cubicTo(points[0], points[1], points[2]);
                points = points[3..];
            },
            .close => {
                try to.close();
                is_open = false;
            },
            _ => {},
        };
        if (is_open) try to.close();
        return try to.endPath();
    }

    /// A matrix of the font's units, whose y goes up, as one of the list.
    fn turned(self: *const Walk, m: [6]f32) Matrix {
        const s = self.scale();
        return .{ .a = m[0], .b = -m[1], .c = -m[2], .d = m[3], .e = m[4] * s, .f = -m[5] * s };
    }

    fn matrixOf(self: *const Walk, node: []const u8, format: u8, at: usize) Error!Matrix {
        // (Each format has another one behind it, which says how an axis moves it.)
        const kind = format & ~@as(u8, 1);
        const tan = std.math.tan;
        const pi = std.math.pi;
        var m: [6]f32 = .{ 1, 0, 0, 1, 0, 0 };
        var center: ?usize = null;
        switch (kind) {
            12 => {
                const own = try bytes.from(self.colr, at +| try u24At(node, 4));
                for (&m, 0..) |*to, i| to.* = try bytes.fixedAt(own, 4 * i);
            },
            14 => {
                m[4], m[5] = .{ try number(node, 4), try number(node, 6) };
            },
            16, 18 => {
                m[0], m[3] = .{ try f2dot14At(node, 4), try f2dot14At(node, 6) };
                if (kind == 18) center = 8;
            },
            20, 22 => {
                m[0] = try f2dot14At(node, 4);
                m[3] = m[0];
                if (kind == 22) center = 6;
            },
            24, 26 => {
                const angle = try f2dot14At(node, 4) * pi;
                m = .{ @cos(angle), @sin(angle), -@sin(angle), @cos(angle), 0, 0 };
                if (kind == 26) center = 6;
            },
            28, 30 => {
                // ("The sign of the x skew is the other way round": to the left for a positive one.)
                m[2] = -tan(try f2dot14At(node, 4) * pi);
                m[1] = tan(try f2dot14At(node, 6) * pi);
                if (kind == 30) center = 8;
            },
            else => return error.BadFont,
        }
        if (center) |place| {
            const x, const y = .{ try number(node, place), try number(node, place + 2) };
            m[4] = x - m[0] * x - m[2] * y;
            m[5] = y - m[1] * x - m[3] * y;
        }
        for (m) |one| if (!(@abs(one) < 1e6)) return error.BadFont;
        return self.turned(m);
    }

    /// What a node of one colour or of a gradient fills with; null for a colour that there is not, or a gradient that is none.
    fn leaf(self: *Walk, node: []const u8) Error!?list.Paint {
        const format = try u8At(node, 0);
        switch (format & ~@as(u8, 1)) {
            2 => {
                const own = self.colours.of(self.colours.context, try u16At(node, 1)) orelse return null;
                return .of(own.withAlpha(own.alpha * std.math.clamp(try f2dot14At(node, 3), 0, 1)));
            },
            4, 6, 8 => {},
            else => return error.BadFont,
        }
        const line = try bytes.from(node, try u24At(node, 1));
        const is_varied = format & 1 != 0;
        const spread: list.Spread = switch (try u8At(line, 0)) {
            1 => .repeat,
            2 => .reflect,
            else => .pad,
        };
        const count: usize = try u16At(line, 1);
        if (count == 0) return null;
        if (count > most_stops) return error.BadFont;
        const stops = try self.arena.alloc(list.Stop, count);
        for (stops, 0..) |*stop, i| {
            const record = try bytes.from(line, 3 + (if (is_varied) @as(usize, 10) else 6) * i);
            const color = self.colours.of(self.colours.context, try u16At(record, 2)) orelse list.Color.black.withAlpha(0);
            stop.* = .{ .offset = try f2dot14At(record, 0), .color = color.withAlpha(color.alpha * std.math.clamp(try f2dot14At(record, 4), 0, 1)) };
        }
        sorting.stable(list.Stop, stops, {}, struct {
            fn before(_: void, a: list.Stop, b: list.Stop) bool {
                return a.offset < b.offset;
            }
        }.before);
        const first = stops[0].offset;
        const wide = stops[count - 1].offset - first;
        // "If a color line is defined with only one stop", or all of them are at one place: "pad" has two colours there, and the others the last one.
        if (wide <= 0 and spread != .pad) return .of(stops[count - 1].color);
        const s = self.scale();
        const matrix: Matrix = .{ .a = s, .b = 0, .c = 0, .d = -s, .e = 0, .f = 0 };
        var own: Gradient = .{ .spread = spread, .matrix = matrix };
        const kind = format & ~@as(u8, 1);
        if (kind == 8) return self.sweep(node, stops, own);
        // The stops go from 0 to 1 here: the line is as long as they need.
        const from = first;
        const to_ = if (wide > 0) first + wide else first + 1;
        for (stops) |*stop| stop.offset = if (wide > 0) std.math.clamp((stop.offset - first) / wide, 0, 1) else 0;
        const p0: Point = .{ .x = try number(node, 4), .y = try number(node, 6) };
        if (kind == 4) {
            const p1: Point = .{ .x = try number(node, 8), .y = try number(node, 10) };
            const p2: Point = .{ .x = try number(node, 12), .y = try number(node, 14) };
            // The colours are along the line from p0 at a right angle to the one from p0 to p2, as far as p1 goes in that way.
            const along: Point = .{ .x = p1.x - p0.x, .y = p1.y - p0.y };
            const across: Point = .{ .x = p2.x - p0.x, .y = p2.y - p0.y };
            const long = across.x * across.x + across.y * across.y;
            if (along.x == 0 and along.y == 0 or long == 0) return null;
            const dot = (along.x * across.y - along.y * across.x) / long;
            const way: Point = .{ .x = across.y * dot, .y = -across.x * dot };
            if (way.x == 0 and way.y == 0) return null;
            own.kind = .linear;
            own.from = .{ .x = p0.x + way.x * from, .y = p0.y + way.y * from };
            own.to = .{ .x = p0.x + way.x * to_, .y = p0.y + way.y * to_ };
        } else {
            const r0: f32 = @floatFromInt(try u16At(node, 8));
            const p1: Point = .{ .x = try number(node, 10), .y = try number(node, 12) };
            const r1: f32 = @floatFromInt(try u16At(node, 14));
            own.kind = .radial;
            own.from = .{ .x = p0.x + (p1.x - p0.x) * from, .y = p0.y + (p1.y - p0.y) * from };
            own.to = .{ .x = p0.x + (p1.x - p0.x) * to_, .y = p0.y + (p1.y - p0.y) * to_ };
            own.from_radius = @max(0, r0 + (r1 - r0) * from);
            own.to_radius = @max(0, r0 + (r1 - r0) * to_);
        }
        return try self.gradient(own, stops);
    }

    const Gradient = struct {
        kind: list.GradientKind = .linear,
        spread: list.Spread,
        from: Point = .{},
        to: Point = .{},
        from_radius: f32 = 0,
        to_radius: f32 = 0,
        angle: f32 = 0,
        matrix: Matrix,
    };

    fn gradient(self: *Walk, own: Gradient, stops: []const list.Stop) Error!list.Paint {
        const to = self.to orelse return .of(.black);
        // (OpenType mixes the colours as they are multiplied with their alpha: "Interpolation is done in premultiplied RGBA".)
        return to.gradient(.{ .kind = own.kind, .spread = own.spread, .from = own.from, .to = own.to, .from_radius = own.from_radius, .to_radius = own.to_radius, .angle = own.angle, .matrix = own.matrix }, stops, 1);
    }

    /// The colours go around a point, against the clock, from one angle to another: "add 1.0 and multiply by 180 degrees". The list has them all around once: before the first and after the last as `spread` says.
    fn sweep(self: *Walk, node: []const u8, stops: []const list.Stop, like: Gradient) Error!?list.Paint {
        const begins = (try f2dot14At(node, 8) + 1) / 2;
        const ends = (try f2dot14At(node, 10) + 1) / 2;
        const long = ends - begins;
        const count = stops.len;
        const first = stops[0].offset;
        const wide = stops[count - 1].offset - first;
        var all: std.ArrayList(list.Stop) = .empty;
        const Put = struct {
            fn put(arena: Allocator, out: *std.ArrayList(list.Stop), of: []const list.Stop, start: f32, by: f32, is_back: bool) Allocator.Error!void {
                for (0..of.len) |i| {
                    const stop = of[if (is_back) of.len - 1 - i else i];
                    try out.append(arena, .{ .offset = start + by * (if (is_back) of[of.len - 1].offset - stop.offset else stop.offset - of[0].offset), .color = stop.color });
                }
            }
        };
        // (The other way round it is the same colours from the other end.)
        const is_back = long < 0;
        const by = @abs(long);
        const start = if (is_back) begins + long * (first + wide) else begins + long * first;
        if (by * wide <= 1.0 / 4096.0) {
            if (like.spread != .pad) return .of(stops[count - 1].color);
            const before, const after = if (is_back) .{ stops[count - 1].color, stops[0].color } else .{ stops[0].color, stops[count - 1].color };
            const place = std.math.clamp(start, 0, 1);
            try all.appendSlice(self.arena, &.{ .{ .offset = place, .color = before }, .{ .offset = place, .color = after } });
        } else if (like.spread == .pad) {
            try Put.put(self.arena, &all, stops, start, by, is_back);
        } else {
            const each = by * wide;
            var k: i32 = @intFromFloat(@floor(-start / each));
            for (0..most_stops) |_| {
                const from = start + @as(f32, @floatFromInt(k)) * each;
                if (from >= 1) break;
                try Put.put(self.arena, &all, stops, from, by, is_back != (like.spread == .reflect and @mod(k, 2) != 0));
                k += 1;
            }
        }
        const cut = try within(self.arena, all.items);
        var own = like;
        own.kind = .conic;
        own.spread = .pad;
        own.from = .{ .x = try number(node, 4), .y = try number(node, 6) };
        return try self.gradient(own, cut);
    }

    /// `stops`, in their order, as far as they are from 0 to 1: with the colours that there are at both ends.
    fn within(arena: Allocator, stops: []const list.Stop) Allocator.Error![]const list.Stop {
        var out: std.ArrayList(list.Stop) = .empty;
        for (stops, 0..) |stop, i| {
            if (i != 0) for ([_]f32{ 0, 1 }) |edge| {
                const before = stops[i - 1];
                if (before.offset < edge and stop.offset > edge) try out.append(arena, .{ .offset = edge, .color = mixed(before.color, stop.color, (edge - before.offset) / (stop.offset - before.offset)) });
            };
            if (stop.offset >= 0 and stop.offset <= 1) try out.append(arena, stop);
        }
        // (All of them are on one side.)
        if (out.items.len == 0) try out.append(arena, .{ .offset = 0, .color = if (stops[0].offset > 1) stops[0].color else stops[stops.len - 1].color });
        return out.items;
    }

    fn mixed(a: list.Color, b: list.Color, t: f32) list.Color {
        const alpha = a.alpha + (b.alpha - a.alpha) * t;
        if (alpha <= 0) return b.withAlpha(0);
        var out: list.Color = .{ .alpha = alpha };
        inline for (.{ "red", "green", "blue" }) |name| @field(out, name) = (@field(a, name) * a.alpha * (1 - t) + @field(b, name) * b.alpha * t) / alpha;
        return out;
    }

    fn modeOf(number_: u8) ?list.Mode {
        const all = [_]list.Mode{ .clear, .copy, .normal, .normal, .destination_over, .source_in, .destination_in, .source_out, .destination_out, .source_atop, .destination_atop, .xor, .plus_lighter, .screen, .overlay, .darken, .lighten, .color_dodge, .color_burn, .hard_light, .soft_light, .difference, .exclusion, .multiply, .hue, .saturation, .color, .luminosity };
        return if (number_ < all.len) all[number_] else null;
    }
};

const testing = std.testing;
const made = @import("made_fonts.zig");

test "a letter that is a drawing of others is written as paths with gradients, and what holds them" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const font: Font = try .open(arena, try made.emoji(arena, &try made.painted(arena)), 0, &.{});
    const palettes = coloured.Palettes.of(&font).?;
    const Own = struct {
        fn of(context: *const anyopaque, number: u16) ?list.Color {
            const own: *const coloured.Palettes = @ptrCast(@alignCast(context));
            return own.colourOf(0, number);
        }
    };
    const colours: Colours = .{ .context = &palettes, .of = Own.of };
    const s = 10 / font.units_per_em;
    for ([_]u16{ 8, 9, 10 }, [_][]const list.Op{
        &.{ .transform, .fill_path, .transform, .transform, .fill_path, .pop, .pop, .pop },
        &.{ .transform, .layer, .fill_path, .transform, .transform, .fill_path, .pop, .pop, .layer, .fill_path, .pop, .pop, .pop },
        &.{ .transform, .clip_rect, .fill_path, .pop, .pop },
    }) |glyph, wanted| {
        errdefer std.debug.print("letter {d}\n", .{glyph});
        try testing.expect(has(&font, glyph) and coloured.has(&font, glyph));
        var to: list.Builder = .init(arena);
        try testing.expect(try write(arena, &font, glyph, 10, .{ .x = 3, .y = 20 }, colours, &to));
        const own = &(try to.finish(.{ .x = 100, .y = 100 })).list;
        var ops: std.ArrayList(list.Op) = .empty;
        for (own.commandsOf(own.main)) |command| try ops.append(arena, command.op);
        try testing.expectEqualSlices(list.Op, wanted, ops.items);
        const t = &own.tables;
        try testing.expectEqual(list.Matrix{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 3, .f = 20 }, t.transform[0]);
        const gradient = &t.gradients[0];
        const stops = list.some(t.stops, gradient.stops);
        switch (glyph) {
            8 => {
                try testing.expectEqual(list.GradientKind.linear, gradient.kind);
                try testing.expectEqual([2]Point{ .{}, .{ .x = 1000 } }, [2]Point{ gradient.from, gradient.to });
                try testing.expectEqual([2]f32{ s, -s }, [2]f32{ gradient.matrix.a, gradient.matrix.d });
                try testing.expectEqual([2]list.Color{ .hex(0xFF0000), list.Color.hex(0x00FF00).withAlpha(128.0 / 255.0) }, [2]list.Color{ stops[0].color, stops[1].color });
                try testing.expectApproxEqAbs(100 * s, t.transform[1].e, 1e-5);
                // Up is what was to the right.
                try testing.expectApproxEqAbs(-1, t.transform[2].b, 1e-5);
                try testing.expectApproxEqAbs(0, t.transform[2].a, 1e-5);
                try testing.expectEqual(list.Color.hex(0xFF0000).withAlpha(0.5), t.fill_path[1].paint.color);
            },
            9 => {
                // The stops end in the middle of the line, and go on from there: so long is it here.
                const last = &t.gradients[1];
                try testing.expectEqual(list.GradientKind.radial, last.kind);
                try testing.expectEqual(list.Spread.repeat, last.spread);
                try testing.expectEqual([2]f32{ 0, 200 }, [2]f32{ last.from_radius, last.to_radius });
                try testing.expectEqual(list.Mode.source_in, t.layer[1].mode);
            },
            else => {
                try testing.expectEqual(list.GradientKind.conic, gradient.kind);
                try testing.expectEqual([2]f32{ 0, 1 }, [2]f32{ stops[0].offset, stops[1].offset });
                const box = &t.clip_rect[0].shape.rect;
                for ([_]f32{ 0, -700 * s, 500 * s, 800 * s }, [_]f32{ box.x, box.y, box.width, box.height }) |own_, is| try testing.expectApproxEqAbs(own_, is, 1e-4);
            },
        }
    }
    // One that is itself has no end, and nothing of it is written.
    var to: list.Builder = .init(arena);
    try testing.expect(has(&font, 11) and !try write(arena, &font, 11, 10, .{}, colours, &to));
    try testing.expectEqual(0, to.commands.items.len);
    try testing.expect(!has(&font, 7));
}

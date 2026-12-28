//! Lists that nobody would write, for a test: a few commands of every kind, in one another, on a picture of 24 by 24 pixels.

const std = @import("std");
const dl = @import("display_list");
const Builder = dl.Builder;
const Random = std.Random;

pub const size = 24;

/// The list of `seed`.
pub fn make(allocator: std.mem.Allocator, seed: u64) !dl.Owned {
    var prng: Random.DefaultPrng = .init(seed);
    var b: Builder = .init(allocator);
    defer b.deinit();
    var maker: Maker = .{ .b = &b, .r = prng.random() };
    try maker.sources();
    try maker.some(1 + maker.r.uintLessThan(usize, 7), .identity, 0);
    return b.finish(.{ .x = size, .y = size });
}

const Maker = struct {
    b: *Builder,
    r: Random,
    /// The number of each picture: noise, a slope of colours, a see-through one.
    images: [3]u32 = undefined,
    font: u32 = 0,
    level: u32 = 0,
    /// (One in another may have its horizon in the picture, where the plain drawer looks at tiles without end.)
    has_depth: bool = false,

    fn sources(self: *Maker) !void {
        for (&self.images, 0..) |*image, i| image.* = try self.b.picture(.{ .width = made_width[i], .height = made_height[i], .pixels = made[i][0 .. made_width[i] * made_height[i] * 4], .is_opaque = i != 2 });
        self.font = try self.b.font(.{ .data = dl.samples.font.data, .key = 1 }, &.{});
    }

    fn chance(self: *Maker, of: u32) bool {
        return self.r.uintLessThan(u32, of) == 0;
    }

    /// A number between the two, often one on a quarter.
    fn number(self: *Maker, from: f32, to: f32) f32 {
        const n = from + (to - from) * self.r.float(f32);
        return switch (self.r.uintLessThan(u8, 4)) {
            0 => @round(n),
            1 => @round(n * 4) / 4,
            else => n,
        };
    }

    fn place(self: *Maker) dl.Point {
        return .{ .x = self.number(-6, size + 6), .y = self.number(-6, size + 6) };
    }

    fn rect(self: *Maker) dl.Rect {
        const at = self.place();
        return .of(at.x, at.y, self.number(0, 26), self.number(0, 26));
    }

    fn round(self: *Maker) dl.RoundRect {
        return self.roundOf(self.rect());
    }

    fn roundOf(self: *Maker, of: dl.Rect) dl.RoundRect {
        var out: dl.RoundRect = .{ .rect = of };
        const most = @min(of.width, of.height) / 2;
        const same: dl.Point = .{ .x = self.r.float(f32) * most, .y = self.r.float(f32) * most };
        const is_same = self.r.boolean();
        for (&out.radii) |*radius| radius.* = if (is_same) same else if (self.chance(4)) .{} else .{ .x = self.r.float(f32) * most, .y = self.r.float(f32) * most };
        return out;
    }

    fn color(self: *Maker) dl.Color {
        const part = struct {
            fn part(r: Random) f32 {
                return switch (r.uintLessThan(u8, 3)) {
                    0 => 0,
                    1 => 1,
                    else => r.float(f32),
                };
            }
        }.part;
        return .{ .red = part(self.r), .green = part(self.r), .blue = part(self.r), .alpha = if (self.r.boolean()) 1 else 0.1 + 0.9 * self.r.float(f32) };
    }

    fn matrix(self: *Maker) dl.Matrix {
        const at = self.place();
        const s = 0.5 + 1.5 * self.r.float(f32);
        return switch (self.r.uintLessThan(u8, 8)) {
            0 => .translation(@round(at.x / 3), @round(at.y / 3)),
            1 => .translation(at.x / 3, at.y / 3),
            2 => .{ .a = s, .d = s, .e = at.x / 3, .f = at.y / 3 },
            3 => .{ .a = s, .d = 0.5 + self.r.float(f32), .e = at.x / 3, .f = at.y / 3 },
            4 => .{ .a = -s, .d = s, .e = 20, .f = at.y / 3 },
            5 => .{ .a = 0, .b = s, .c = -s, .d = 0, .e = 20, .f = at.y / 3 },
            6 => blk: {
                const angle = self.r.float(f32) * 6.3;
                break :blk (dl.Matrix{ .a = s * @cos(angle), .b = s * @sin(angle), .c = -s * @sin(angle), .d = s * @cos(angle), .e = 12, .f = 12 }).multiply(.translation(-12, -12));
            },
            else => .{ .a = 1, .b = self.number(-0.7, 0.7), .c = self.number(-0.7, 0.7), .d = 1, .e = at.x / 4, .f = at.y / 4 },
        };
    }

    fn some(self: *Maker, count: usize, under: dl.Matrix, depth: u32) anyerror!void {
        for (0..count) |_| {
            if (depth < 3 and self.chance(3)) try self.holding(under, depth) else try self.drawing(under);
        }
    }

    fn holding(self: *Maker, under: dl.Matrix, depth: u32) !void {
        const b = self.b;
        var now = under;
        const had_depth = self.has_depth;
        defer self.has_depth = had_depth;
        const which = self.r.uintLessThan(u8, 9);
        switch (if (which == 2 and had_depth) 0 else which) {
            0, 1 => {
                const m = self.matrix();
                now = under.multiply(m);
                try b.add(.transform, m);
            },
            2 => {
                // Around the middle, seen from the side a little.
                const x = (self.r.float(f32) - 0.5) / 60;
                const y = (self.r.float(f32) - 0.5) / 60;
                now = .{ .b = 1, .c = 0.1 };
                self.has_depth = true;
                try b.add(.projection, .{ .m = .{ 1 + 12 * x, 12 * y, -144 * (x + y), 12 * x, 1 + 12 * y, -144 * (x + y), x, y, 1 - 12 * (x + y) } });
            },
            3 => try b.add(.clip_rect, .{ .shape = .{ .rect = self.rect() }, .edges = if (self.r.boolean()) .snapped else .exact }),
            4 => try b.add(.clip_rect, .{ .shape = self.round(), .edges = if (self.r.boolean()) .snapped else .exact }),
            5 => try b.add(.clip_path, .{ .path = try self.path(under), .rule = if (self.r.boolean()) .nonzero else .evenodd }),
            else => try b.add(.layer, .{
                .bounds = .of(-1000, -1000, 2000, 2000),
                .opacity = if (self.r.boolean()) 1 else self.r.float(f32),
                .mode = if (self.r.boolean()) .normal else self.mode(),
                // (How large a blur is where the depth changes nobody says.)
                .filters = if (!had_depth and self.chance(2)) try self.filters() else .{},
                .backdrop_filters = if (!had_depth and self.chance(6)) try self.filters() else .{},
                .behind = if (self.r.boolean()) self.round() else .{ .rect = self.rect() },
            }),
        }
        try self.some(1 + self.r.uintLessThan(usize, 4), now, depth + 1);
        try b.pop();
    }

    /// Any that makes no large steps of small ones: of colours that are rounded to 255 steps these make something else each time (modes.zig has them in a test of their own).
    fn mode(self: *Maker) dl.Mode {
        while (true) {
            const one = self.r.enumValue(dl.Mode);
            switch (one) {
                .hue, .saturation, .color, .luminosity, .color_dodge, .color_burn => {},
                else => return one,
            }
        }
    }

    fn filters(self: *Maker) !dl.Range {
        var out: [2]dl.Filter = undefined;
        const n = 1 + self.r.uintLessThan(usize, 2);
        for (out[0..n]) |*one| {
            var numbers: [20]f32 = @splat(0);
            const kind: dl.FilterKind = @fromBackingInt(@intCast(self.r.uintLessThan(u32, 3)));
            switch (kind) {
                .blur => numbers[0..2].* = .{ self.r.float(f32) * 1.5, self.r.float(f32) * 1.5 },
                .drop_shadow => {
                    const c = self.color();
                    numbers[0..8].* = .{ self.number(-3, 3), self.number(-3, 3), if (self.chance(3)) 0 else self.r.float(f32) * 1.5, 0, c.red, c.green, c.blue, c.alpha };
                },
                else => {
                    // What `brightness`, `invert`, `opacity` and the like are: numbers that make no large ones of small ones.
                    for (0..3) |row| {
                        for (0..3) |k| numbers[5 * row + k] = self.r.float(f32) * 0.8 - if (self.chance(4)) @as(f32, 0.4) else 0;
                        if (self.chance(4)) numbers[5 * row + 4] = self.r.float(f32);
                    }
                    numbers[18] = if (self.r.boolean()) 1 else self.r.float(f32);
                },
            }
            one.* = .{ .kind = kind, .numbers = numbers };
        }
        return self.b.filtersOf(out[0..n]);
    }

    fn path(self: *Maker, under: dl.Matrix) !u32 {
        const b = self.b;
        try b.beginPath();
        for (0..1 + self.r.uintLessThan(usize, 2)) |_| {
            const from = self.place();
            try b.moveTo(from.x, from.y);
            for (0..1 + self.r.uintLessThan(usize, 5)) |_| {
                const p = self.place();
                // (The plain one cuts every curve in 24, which is seen where it is a large one.)
                const is_large = @max(std.math.hypot(under.a, under.b), std.math.hypot(under.c, under.d)) > 1.3;
                switch (if (is_large) 4 else self.r.uintLessThan(u8, 5)) {
                    0 => try b.quadTo(self.place(), p),
                    1 => try b.cubicTo(self.place(), self.place(), p),
                    else => try b.lineTo(p.x, p.y),
                }
            }
            if (self.r.boolean()) try b.close();
        }
        return b.endPath();
    }

    /// One whose curves bend no more than a right angle: how a line goes around a point where a curve turns back is each drawer's own.
    fn linePath(self: *Maker, has_curves: bool) !u32 {
        const b = self.b;
        try b.beginPath();
        for (0..1 + self.r.uintLessThan(usize, 2)) |_| {
            var at = self.place();
            try b.moveTo(at.x, at.y);
            for (0..1 + self.r.uintLessThan(usize, 5)) |_| {
                const p = self.place();
                const middle: dl.Point = .{ .x = (at.x + p.x) / 2, .y = (at.y + p.y) / 2 };
                if (!has_curves) {
                    try b.lineTo(p.x, p.y);
                    continue;
                }
                const side = (self.r.float(f32) - 0.5) * 0.7;
                const bend: dl.Point = .{ .x = middle.x - (p.y - at.y) * side, .y = middle.y + (p.x - at.x) * side };
                switch (self.r.uintLessThan(u8, 5)) {
                    0 => try b.quadTo(bend, p),
                    1 => try b.cubicTo(.{ .x = (at.x + 2 * bend.x) / 3, .y = (at.y + 2 * bend.y) / 3 }, .{ .x = (p.x + 2 * bend.x) / 3, .y = (p.y + 2 * bend.y) / 3 }, p),
                    else => try b.lineTo(p.x, p.y),
                }
                at = p;
            }
            if (self.r.boolean()) try b.close();
        }
        return b.endPath();
    }

    fn paint(self: *Maker) !dl.Paint {
        return switch (self.r.uintLessThan(u8, 8)) {
            0, 1 => self.gradient(),
            2 => if (self.level < 2) self.pattern() else .of(self.color()),
            else => .of(self.color()),
        };
    }

    fn gradient(self: *Maker) !dl.Paint {
        var stops: [5]dl.Stop = undefined;
        const n = 1 + self.r.uintLessThan(usize, 5);
        var offset: f32 = if (self.chance(3)) self.r.float(f32) / 2 else 0;
        for (stops[0..n]) |*stop| {
            stop.* = .{ .offset = offset, .color = self.color() };
            if (!self.chance(4)) offset = @min(1, offset + self.r.float(f32) * 0.6);
        }
        // (Beside every pixel's middle, where one offset would be right on a stop.)
        var from = self.place();
        from.x += 0.0137;
        const to = self.place();
        const spread: dl.Spread = @fromBackingInt(@intCast(self.r.uintLessThan(u32, 4)));
        const premultiplied: dl.Truth = if (self.chance(3)) .no else .yes;
        const own: dl.Matrix = if (self.chance(3)) self.matrix() else .identity;
        const alpha: f32 = if (self.chance(3)) self.r.float(f32) else 1;
        return switch (self.r.uintLessThan(u8, 3)) {
            0 => self.b.gradient(.{ .kind = .linear, .spread = spread, .from = from, .to = to, .premultiplied = premultiplied, .matrix = own }, stops[0..n], alpha),
            1 => self.b.gradient(.{
                .kind = .radial,
                .spread = spread,
                .from = from,
                .to = if (self.chance(3)) to else from,
                .from_radius = if (self.chance(3)) self.number(0, 6) else 0,
                .to_radius = self.number(3, 20),
                .premultiplied = premultiplied,
                .matrix = own,
            }, stops[0..n], alpha),
            else => self.b.gradient(.{ .kind = .conic, .from = from, .angle = self.r.float(f32) * 7, .premultiplied = premultiplied, .matrix = own }, stops[0..n], alpha),
        };
    }

    fn pattern(self: *Maker) anyerror!dl.Paint {
        try self.b.beginPattern();
        self.level += 1;
        for (0..1 + self.r.uintLessThan(usize, 2)) |_| try self.drawing(.{ .b = 1, .c = 0.1 });
        self.level -= 1;
        const tile: dl.Rect = .of(self.number(-4, 4), self.number(-4, 4), self.number(3, 14), self.number(3, 14));
        const more: dl.Point = switch (self.r.uintLessThan(u8, 3)) {
            0 => .{ .x = @ceil(tile.width), .y = @ceil(tile.height) },
            1 => .{ .x = tile.width + self.number(0, 4), .y = tile.height + self.number(0, 4) },
            else => .{},
        };
        return self.b.endPattern(.{ .tile = tile, .step = more, .matrix = if (self.chance(3)) self.matrix() else .translation(self.number(-4, 4), self.number(-4, 4)) }, if (self.chance(3)) self.r.float(f32) else 1);
    }

    fn drawing(self: *Maker, under: dl.Matrix) !void {
        const b = self.b;
        switch (self.r.uintLessThan(u8, 12)) {
            0, 1 => try b.add(.fill_rect, .{ .rect = self.rect(), .paint = try self.paint(), .edges = if (self.r.boolean()) .snapped else .exact }),
            2 => try b.add(.fill_round_rect, .{ .shape = self.round(), .paint = try self.paint() }),
            3 => {
                const outer = self.round();
                const wide = self.number(0, 5);
                const r = outer.rect;
                const inner = self.roundOf(.of(r.x + wide, r.y + wide, @max(0, r.width - 2 * wide), @max(0, r.height - 2 * wide)));
                try b.add(.fill_ring, .{ .outer = outer, .inner = inner, .paint = try self.paint() });
            },
            4, 5 => try b.add(.fill_path, .{ .path = try self.path(under), .rule = if (self.r.boolean()) .nonzero else .evenodd, .paint = try self.paint() }),
            6, 7 => {
                // The plain one has a disc at every point of a curve and at a round corner, beyond a blunt end too, and the way of a curve's end is that of its last piece: so curves are not
                // wide and have no tips, and dashes no round corners.
                const has_curves = self.r.boolean();
                const has_dashes = self.chance(3);
                const join: dl.Join = if (has_curves) .bevel else if (has_dashes and self.r.boolean()) .miter else if (has_dashes) .bevel else self.r.enumValue(dl.Join);
                const dashes: dl.Range = if (has_dashes) try b.numbersOf(&.{ self.number(1, 6), self.number(1, 6) }) else .{};
                const cap = self.r.enumValue(dl.Cap);
                try b.add(.stroke_path, .{
                    .path = try self.linePath(has_curves),
                    .paint = try self.paint(),
                    .width = self.number(0.3, if (has_curves) 3 else 6),
                    .cap = cap,
                    .join = if (join == .round and cap == .butt) .bevel else join,
                    .miter_limit = self.number(1, 10),
                    .dashes = dashes,
                    .dash_offset = self.number(-5, 5),
                });
            },
            8, 9 => {
                // (Of noise that is turned each drawer makes another one: there a picture is a slope.)
                const is_straight = under.b == 0 and under.c == 0;
                const which = if (is_straight) self.r.uintLessThan(usize, 3) else 1;
                const w: f32 = @floatFromInt(made_width[which]);
                const h: f32 = @floatFromInt(made_height[which]);
                const source: dl.Rect = if (self.r.boolean()) .of(0, 0, w, h) else .of(self.number(0, w / 2), self.number(0, h / 2), self.number(3, w / 2), self.number(2.5, h / 2));
                // As much larger or smaller both ways: the plain one looks at 16 by 16 places as soon as it is smaller one way.
                // (And by so much that whole pixels change nothing of it: those that are as large as they are have whole ones.)
                const as_large = if (self.r.boolean()) 1 else if (self.r.boolean()) 0.3 + 0.3 * self.r.float(f32) else 1.5 + 1.5 * self.r.float(f32);
                const across = if (is_straight) as_large / @abs(under.a) else as_large;
                const down = if (is_straight) as_large / @abs(under.d) else as_large;
                // The nearest pixel is each drawer's own where a place is right between two, as it is where so many whole pixels are made of others.
                const is_nearest = self.chance(3);
                const is_plain = is_nearest and under.a == 1 and under.d == 1 and is_straight;
                const large = if (is_plain) @as(f32, @floatFromInt(1 + self.r.uintLessThan(u32, 3))) else as_large;
                const at: dl.Point = if (self.chance(3)) .{ .x = @round(self.number(-4, 10)), .y = @round(self.number(-4, 10)) } else self.place();
                try b.add(.image, .{
                    .image = self.images[which],
                    .source = if (is_nearest or as_large == 1) .of(@round(source.x), @round(source.y), @ceil(source.width), @ceil(source.height)) else source,
                    .target = .of(at.x, at.y, if (is_nearest) @ceil(source.width) * large else if (as_large == 1) @ceil(source.width) * across else source.width * across, if (is_nearest) @ceil(source.height) * large else if (as_large == 1) @ceil(source.height) * down else source.height * down),
                    .sampling = if (is_nearest) .nearest else .smooth,
                    .edges = if (is_nearest and !is_plain) .exact else if (self.chance(3)) .exact else .snapped,
                    .opacity = if (self.chance(3)) self.r.float(f32) else 1,
                });
            },
            10 => {
                // Where letters have masks, these stand on quarters of a pixel, as those do.
                const is_upright = under.b == 0 and under.c == 0 and under.a == under.d and under.a > 0;
                var letters: [3]Builder.Glyph = undefined;
                const baseline = self.number(4, size);
                for (&letters) |*letter| {
                    const x = self.place().x;
                    letter.* = .{ .id = @intCast(self.r.uintLessThan(u16, 6)), .x = if (is_upright) (@round(x * 4) / 4 - under.e) / under.a else x, .y = baseline };
                }
                try b.add(.glyphs, .{
                    .font = self.font,
                    .size = self.number(3, 20),
                    .glyphs = try b.glyphsOf(letters[0 .. 1 + self.r.uintLessThan(usize, 3)]),
                    .paint = try self.paint(),
                    .embolden = if (self.chance(4)) self.r.float(f32) / 16 else 0,
                    .slant = if (self.chance(4)) self.r.float(f32) / 3 else 0,
                    // (On a tile nobody knows where the quarters are: a line around a letter has no mask.)
                    .outline = if (self.level != 0 or self.chance(5)) self.number(0.5, 2) else 0,
                });
            },
            else => {
                const box = self.round();
                var thrown = box;
                const by = self.place();
                const wide = self.number(-2, 3);
                thrown.rect = .of(box.rect.x + by.x / 5 - wide, box.rect.y + by.y / 5 - wide, @max(0, box.rect.width + 2 * wide), @max(0, box.rect.height + 2 * wide));
                for (&thrown.radii) |*radius| radius.* = .{ .x = @min(radius.x, thrown.rect.width / 2), .y = @min(radius.y, thrown.rect.height / 2) };
                try b.add(.shadow, .{ .shape = thrown, .box = box, .color = self.color(), .sigma = if (self.chance(4) or self.has_depth) 0 else self.r.float(f32) * 2.5, .inset = if (self.chance(3)) .yes else .no });
            },
        }
    }
};

const made_width = [3]u32{ 7, 32, 9 };
const made_height = [3]u32{ 5, 32, 12 };
const made: [3][32 * 32 * 4]u8 = blk: {
    @setEvalBranchQuota(200_000);
    var out: [3][32 * 32 * 4]u8 = @splat(@splat(0));
    var state: u32 = 1;
    for (&out, made_width, made_height, 0..) |*bytes, width, height, which| {
        for (0..height) |y| for (0..width) |x| {
            state = state *% 1664525 +% 1013904223;
            const at = (y * width + x) * 4;
            bytes[at..][0..4].* = switch (which) {
                1 => .{ @intCast(x * 8), @intCast(y * 8), 128, 255 },
                else => .{ @truncate(state >> 24), @truncate(state >> 16), @truncate(state >> 8), if (which == 2) @truncate(state >> 13) else 255 },
            };
        };
    }
    break :blk out;
};

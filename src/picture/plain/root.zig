//! A display list as pixels, the plainest way there is: for tests alone. What the raster (src/picture/raster) makes of a list is held to this, and it is what a new list is
//! looked at with. Nothing here is quick: every shape is a list of straight lines, every row of pixels is forty lines on which it is asked how much of each pixel lies
//! inside, every sheet is as large as the picture, and every colour is four numbers. (It is asked of the pixels around a shape alone, so that a page takes seconds and not hours.)
//!
//! What it says of the format is meant: snapped edges, what a tile is, in which order a sheet's filters, its opacity and its mode are done. Where two right renderers may
//! differ - how a small picture is made smaller, how a curve is cut into lines - a test allows for that.

const std = @import("std");
const sorting = @import("sorting");
const dl = @import("display_list");
const glyphs = @import("glyphs");
pub const modes = @import("modes.zig");
const Allocator = std.mem.Allocator;
const List = dl.List;

/// A colour that is multiplied with its alpha, or how much is there of one.
const Rgba = @Vector(4, f64);
const nothing: Rgba = @splat(0);
const P = struct { x: f64, y: f64 };

pub const Options = struct {
    /// How many pixels a CSS pixel has.
    scale: f64 = 1,
    /// Where the picture begins in the list.
    x: f64 = 0,
    y: f64 = 0,
    /// What is under everything.
    background: dl.Color = .white,
    /// How many the device has, where the picture is one of a page that is shown there: the sides of boxes are on whole ones of those, and a pixel of a smaller picture that
    /// is covered in part is painted in part. Null, or no more than `scale`: they are on whole pixels of the picture.
    device_scale: ?f64 = null,
};

/// The picture of `list`, `width` by `height` pixels: red, green, blue, alpha, not multiplied with it. The caller owns it.
pub fn draw(allocator: Allocator, list: *const List, width: u32, height: u32, options: Options) Allocator.Error![]u8 {
    var painter: Painter = .{ .gpa = allocator, .arena = allocator, .list = list, .width = width, .height = height };
    if (options.device_scale) |device| if (options.scale < device) {
        painter.grain = options.scale / device;
    };
    const sheet = try allocator.alloc(Rgba, @as(usize, width) * height);
    defer allocator.free(sheet);
    @memset(sheet, multiplied(options.background));
    try painter.commands(list.main, .{
        .sheet = sheet,
        .matrix = .{ options.scale, 0, -options.x * options.scale, 0, options.scale, -options.y * options.scale, 0, 0, 1 },
        .clip = null,
    });
    const out = try allocator.alloc(u8, sheet.len * 4);
    for (sheet, 0..) |color, i| {
        const alpha = color[3];
        inline for (0..3) |k| out[4 * i + k] = byteOf(if (alpha > 0) color[k] / alpha else 0);
        out[4 * i + 3] = byteOf(alpha);
    }
    return out;
}

fn byteOf(part: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(part, 0, 1) * 255));
}

fn multiplied(color: dl.Color) Rgba {
    const alpha: f64 = std.math.clamp(color.alpha, 0, 1);
    return .{ std.math.clamp(color.red, 0, 1) * alpha, std.math.clamp(color.green, 0, 1) * alpha, std.math.clamp(color.blue, 0, 1) * alpha, alpha };
}

/// Nine numbers, row by row.
const Matrix = [9]f64;

fn multiply(a: Matrix, b: Matrix) Matrix {
    var out: Matrix = undefined;
    for (0..3) |row| for (0..3) |column| {
        out[3 * row + column] = a[3 * row] * b[column] + a[3 * row + 1] * b[3 + column] + a[3 * row + 2] * b[6 + column];
    };
    return out;
}

fn nine(m: dl.Matrix) Matrix {
    return .{ m.a, m.c, m.e, m.b, m.d, m.f, 0, 0, 1 };
}

fn inverse(m: Matrix) ?Matrix {
    const determinant = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);
    if (determinant == 0 or !std.math.isFinite(determinant)) return null;
    var out: Matrix = .{
        m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
        m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
        m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3],
    };
    for (&out) |*n| n.* /= determinant;
    return out;
}

fn mapped(m: Matrix, p: P) P {
    const w = m[6] * p.x + m[7] * p.y + m[8];
    return .{ .x = (m[0] * p.x + m[1] * p.y + m[2]) / w, .y = (m[3] * p.x + m[4] * p.y + m[5]) / w };
}

fn keepsRectangles(m: Matrix) bool {
    return m[6] == 0 and m[7] == 0 and ((m[1] == 0 and m[3] == 0) or (m[0] == 0 and m[4] == 0));
}

/// A shape: parts of straight lines, each closed.
const Shape = struct {
    points: std.ArrayList(P) = .empty,
    /// Where each part ends.
    ends: std.ArrayList(usize) = .empty,

    fn add(self: *Shape, arena: Allocator, x: f64, y: f64) Allocator.Error!void {
        try self.points.append(arena, .{ .x = x, .y = y });
    }

    fn end(self: *Shape, arena: Allocator) Allocator.Error!void {
        const from = if (self.ends.getLastOrNull()) |last| last else 0;
        if (self.points.items.len > from) try self.ends.append(arena, self.points.items.len);
    }

    fn part(self: *const Shape, i: usize) []P {
        return self.points.items[if (i == 0) 0 else self.ends.items[i - 1]..self.ends.items[i]];
    }

    fn rect(arena: Allocator, x0: f64, y0: f64, x1: f64, y1: f64) Allocator.Error!Shape {
        var out: Shape = .{};
        for ([_]P{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } }) |p| try out.add(arena, p.x, p.y);
        try out.end(arena);
        return out;
    }

    /// Where a matrix has it. What is behind who looks is cut off.
    fn under(self: *const Shape, arena: Allocator, m: Matrix) Allocator.Error!Shape {
        var out: Shape = .{};
        const near = 1e-6;
        for (0..self.ends.items.len) |i| {
            const points = self.part(i);
            for (points, 0..) |p, k| {
                const q = points[(k + 1) % points.len];
                const wp = m[6] * p.x + m[7] * p.y + m[8];
                const wq = m[6] * q.x + m[7] * q.y + m[8];
                if (wp >= near) {
                    const seen = mapped(m, p);
                    try out.add(arena, seen.x, seen.y);
                }
                if ((wp >= near) != (wq >= near)) {
                    const t = (near - wp) / (wq - wp);
                    const seen = mapped(m, .{ .x = p.x + t * (q.x - p.x), .y = p.y + t * (q.y - p.y) });
                    try out.add(arena, seen.x, seen.y);
                }
            }
            try out.end(arena);
        }
        return out;
    }

    /// How much of each pixel is inside, of a picture of this size.
    fn coverage(self: *const Shape, arena: Allocator, width: u32, height: u32, rule: dl.FillRule) Allocator.Error!Cover {
        var least: P = .{ .x = std.math.inf(f64), .y = std.math.inf(f64) };
        var most: P = .{ .x = -std.math.inf(f64), .y = -std.math.inf(f64) };
        for (self.points.items) |p| {
            least = .{ .x = @min(least.x, p.x), .y = @min(least.y, p.y) };
            most = .{ .x = @max(most.x, p.x), .y = @max(most.y, p.y) };
        }
        const right: usize = pixelUnder(@ceil(most.x), width);
        const bottom: usize = pixelUnder(@ceil(most.y), height);
        var out: Cover = .{ .left = @min(pixelUnder(@floor(least.x), width), right), .top = @min(pixelUnder(@floor(least.y), height), bottom) };
        out.width = right - out.left;
        out.height = bottom - out.top;
        out.amounts = try arena.alloc(f64, out.width * out.height);
        @memset(out.amounts, 0);
        if (out.amounts.len == 0) return out;
        const Crossing = struct {
            x: f64,
            down: i32,
            fn before(_: void, a: @This(), b: @This()) bool {
                return a.x < b.x;
            }
        };
        var crossings: std.ArrayList(Crossing) = .empty;
        const lines = 40;
        for (0..out.height * lines) |l| {
            const y = @as(f64, @floatFromInt(out.top)) + (@as(f64, @floatFromInt(l)) + 0.5) / lines;
            crossings.clearRetainingCapacity();
            for (0..self.ends.items.len) |i| {
                const points = self.part(i);
                for (points, 0..) |p, k| {
                    const q = points[(k + 1) % points.len];
                    if ((p.y <= y) == (q.y <= y)) continue;
                    try crossings.append(arena, .{ .x = p.x + (y - p.y) / (q.y - p.y) * (q.x - p.x), .down = if (q.y > p.y) 1 else -1 });
                }
            }
            sorting.stable(Crossing, crossings.items, {}, Crossing.before);
            const row = out.amounts[l / lines * out.width ..][0..out.width];
            var winding: i32 = 0;
            for (crossings.items, 0..) |crossing, i| {
                winding += crossing.down;
                const inside = if (rule == .evenodd) (i + 1) % 2 == 1 else winding != 0;
                if (!inside or i + 1 == crossings.items.len) continue;
                const begin: f64 = @floatFromInt(out.left);
                const from = std.math.clamp(crossing.x - begin, 0, @as(f64, @floatFromInt(out.width)));
                const to = std.math.clamp(crossings.items[i + 1].x - begin, 0, @as(f64, @floatFromInt(out.width)));
                var x: usize = @intFromFloat(from);
                while (x < out.width and @as(f64, @floatFromInt(x)) < to) : (x += 1) {
                    const left: f64 = @floatFromInt(x);
                    row[x] += (@min(to, left + 1) - @max(from, left)) / lines;
                }
            }
        }
        for (out.amounts) |*c| c.* = @min(1, c.*);
        return out;
    }
};

fn pixelUnder(at: f64, most: u32) usize {
    return @intFromFloat(std.math.clamp(if (std.math.isNan(at)) 0 else at, 0, @as(f64, @floatFromInt(most))));
}

/// How much of each pixel is inside, 0 to 1, for a part of the picture. There is nothing beside that.
const Cover = struct {
    left: usize,
    top: usize,
    width: usize = 0,
    height: usize = 0,
    amounts: []f64 = &.{},

    fn at(self: *const Cover, x: usize, y: usize) f64 {
        if (x < self.left or y < self.top or x >= self.left + self.width or y >= self.top + self.height) return 0;
        return self.amounts[(y - self.top) * self.width + x - self.left];
    }

    /// Each of its pixels with something in it: `x`, `y` and how much.
    const Pixel = struct { x: usize, y: usize, amount: f64 };
    const Pixels = struct {
        of: *const Cover,
        i: usize = 0,

        fn next(self: *Pixels) ?Pixel {
            while (self.i < self.of.amounts.len) {
                const i = self.i;
                self.i += 1;
                if (self.of.amounts[i] != 0) return .{ .x = self.of.left + i % self.of.width, .y = self.of.top + i / self.of.width, .amount = self.of.amounts[i] };
            }
            return null;
        }
    };

    fn pixels(self: *const Cover) Pixels {
        return .{ .of = self };
    }
};

const Painter = struct {
    /// What a level of the list needs is its own (`commands`), and what a command does goes with it: `arena` is that of the one or of the other.
    gpa: Allocator,
    arena: Allocator,
    list: *const List,
    width: u32,
    height: u32,
    /// How long one of the pixels is that sides are on (`Options.device_scale`), and where one of them begins.
    grain: f64 = 1,
    from: P = .{ .x = 0, .y = 0 },

    const State = struct {
        sheet: []Rgba,
        matrix: Matrix,
        /// How much of each pixel the clips let through. Null: all of it.
        clip: ?*const Cover,
        /// The layer that ends with it.
        layer: ?struct { of: *const dl.Layer, under: []Rgba, clip: ?*const Cover } = null,
        /// What this level made, and goes with it.
        own: ?*std.heap.ArenaAllocator = null,
    };

    fn begin(self: *Painter) Allocator.Error!*std.heap.ArenaAllocator {
        const own = try self.gpa.create(std.heap.ArenaAllocator);
        own.* = .init(self.gpa);
        return own;
    }

    fn end(self: *Painter, own: *std.heap.ArenaAllocator) void {
        own.deinit();
        self.gpa.destroy(own);
    }

    fn commands(self: *Painter, range: dl.Range, from: State) Allocator.Error!void {
        const before = self.arena;
        defer self.arena = before;
        const scratch = try self.begin();
        defer self.end(scratch);
        var stack: std.ArrayList(State) = .empty;
        defer stack.deinit(self.gpa);
        var now = from;
        now.own = null;
        defer {
            if (now.own) |own| self.end(own);
            for (stack.items) |*level| if (level.own) |own| self.end(own);
        }
        for (self.list.commandsOf(range)) |command| {
            const item = self.list.item(command);
            if (command.op.holds()) {
                try stack.append(self.gpa, now);
                now.layer = null;
                now.own = null;
                now.own = try self.begin();
                self.arena = now.own.?.allocator();
            } else {
                _ = scratch.reset(.retain_capacity);
                self.arena = scratch.allocator();
            }
            const arena = self.arena;
            switch (item) {
                .transform => |m| now.matrix = multiply(now.matrix, nine(m.*)),
                .projection => |p| {
                    var m: Matrix = undefined;
                    for (&m, p.m) |*to, n| to.* = n;
                    now.matrix = multiply(now.matrix, m);
                },
                .clip_rect => |clip| now.clip = try self.clipped(now.clip, try (try self.clipBox(&clip.shape, clip.edges, now.matrix)).coverage(arena, self.width, self.height, .nonzero)),
                .clip_path => |clip| now.clip = try self.clipped(now.clip, try (try (try self.path(clip.path)).under(arena, now.matrix)).coverage(arena, self.width, self.height, clip.rule)),
                .layer => |layer| {
                    const sheet = try arena.alloc(Rgba, now.sheet.len);
                    @memset(sheet, nothing);
                    if (layer.backdrop_filters.len != 0) {
                        const behind = try self.backdrop(stack.items, now.sheet);
                        const all: dl.RoundRect = .{ .rect = layer.behind.rect };
                        try self.filterInside(behind, try (try self.box(&all, .snapped, now.matrix)).coverage(arena, self.width, self.height, .nonzero), layer.backdrop_filters, now.matrix);
                        const inside = try (try self.box(&layer.behind, .snapped, now.matrix)).coverage(arena, self.width, self.height, .nonzero);
                        var pixels = inside.pixels();
                        while (pixels.next()) |p| {
                            const i = p.y * self.width + p.x;
                            sheet[i] = behind[i] * @as(Rgba, @splat(p.amount));
                        }
                    }
                    now.layer = .{ .of = layer, .under = now.sheet, .clip = now.clip };
                    now.sheet = sheet;
                    now.clip = null;
                },
                .pop => {
                    if (now.layer) |done| {
                        try self.filter(now.sheet, done.of.filters, now.matrix);
                        for (done.under, now.sheet, 0..) |*under, color, i| under.* = mix(under.*, modes.put(done.of.mode, under.*, color * @as(Rgba, @splat(done.of.opacity))), at(done.clip, i % self.width, i / self.width));
                    }
                    if (now.own) |own| self.end(own);
                    now = stack.pop().?;
                },
                .fill_rect => |fill| {
                    const shape: dl.RoundRect = .{ .rect = fill.rect };
                    try self.fillShape(&now, try self.box(&shape, fill.edges, now.matrix), .nonzero, &fill.paint);
                },
                .fill_round_rect => |fill| try self.fillShape(&now, try self.box(&fill.shape, .snapped, now.matrix), .nonzero, &fill.paint),
                .fill_ring => |fill| {
                    var shape = try self.box(&fill.outer, .snapped, now.matrix);
                    const hole = try self.holeOf(&fill.outer.rect, &fill.inner, now.matrix);
                    try shape.points.appendSlice(arena, hole.points.items);
                    try shape.end(arena);
                    try self.fillShape(&now, shape, .evenodd, &fill.paint);
                },
                .fill_path => |fill| try self.fillShape(&now, try (try self.path(fill.path)).under(arena, now.matrix), fill.rule, &fill.paint),
                .stroke_path => |stroke| {
                    const dashes = dl.some(self.list.tables.numbers, stroke.dashes);
                    const line = try self.stroked(try self.openPath(stroke.path, if (dashes.len != 0) 600 else 24), .{ .width = stroke.width, .cap = stroke.cap, .join = stroke.join, .miter = stroke.miter_limit, .dashes = dashes, .from = stroke.dash_offset });
                    try self.fillShape(&now, try line.under(arena, now.matrix), .nonzero, &stroke.paint);
                },
                .image => |image| try self.drawImage(&now, image),
                .glyphs => |run| try self.drawGlyphs(&now, run),
                .shadow => |shadow| try self.drawShadow(&now, shadow),
                .link, .frame => {},
            }
        }
    }

    /// What a sheet to come is before: `sheet`, on which it lies, and those under it up to the last backdrop root's.
    fn backdrop(self: *Painter, around: []const State, sheet: []const Rgba) Allocator.Error![]Rgba {
        const out = try self.arena.dupe(Rgba, sheet);
        var i = around.len;
        while (i != 0) {
            i -= 1;
            const layer = around[i].layer orelse continue;
            if (layer.of.root != .passes) break;
            for (out, layer.under) |*to, under| to.* = modes.put(.normal, under, to.*);
        }
        return out;
    }

    /// `range` done to what of `sheet` is `inside`, which goes on beyond its edges as in a mirror.
    fn filterInside(self: *Painter, sheet: []Rgba, inside: Cover, range: dl.Range, m: Matrix) Allocator.Error!void {
        if (inside.width == 0 or inside.height == 0) return;
        var more: usize = 2;
        for (dl.some(self.list.tables.filters, range)) |*one| {
            const n = &one.numbers;
            const scale = @max(std.math.hypot(m[0], m[3]), std.math.hypot(m[1], m[4]));
            more += @intFromFloat(@ceil(@min(2000, scale * switch (one.kind) {
                .blur => 4 * @max(n[0], n[1]),
                .drop_shadow => 4 * n[2] + @abs(n[0]) + @abs(n[1]),
                else => 0,
            })));
        }
        var large = self.*;
        large.width = @intCast(inside.width + 2 * more);
        large.height = @intCast(inside.height + 2 * more);
        const all = try self.arena.alloc(Rgba, @as(usize, large.width) * large.height);
        for (all, 0..) |*to, i| to.* = sheet[(inside.top + mirrored(i / large.width, more, inside.height)) * self.width + inside.left + mirrored(i % large.width, more, inside.width)];
        try large.filter(all, range, m);
        for (0..inside.height) |y| @memcpy(sheet[(inside.top + y) * self.width + inside.left ..][0..inside.width], all[(y + more) * large.width + more ..][0..inside.width]);
    }

    /// Which of `count` is seen at `place`, where so many are before the first.
    fn mirrored(place: usize, before: usize, count: usize) usize {
        const at_ = (place + 2 * count * (before / (2 * count) + 1) - before) % (2 * count);
        return if (at_ < count) at_ else 2 * count - 1 - at_;
    }

    fn at(clip: ?*const Cover, x: usize, y: usize) f64 {
        return if (clip) |some| some.at(x, y) else 1;
    }

    fn mix(a: Rgba, b: Rgba, t: f64) Rgba {
        return a + (b - a) * @as(Rgba, @splat(t));
    }

    fn clipped(self: *Painter, clip: ?*const Cover, by: Cover) Allocator.Error!*const Cover {
        const out = try self.arena.create(Cover);
        out.* = by;
        if (clip) |before| for (out.amounts, 0..) |*c, i| {
            c.* *= before.at(out.left + i % out.width, out.top + i / out.width);
        };
        return out;
    }

    /// A rectangle where the matrix has it, on whole pixels where it is to be.
    fn box(self: *Painter, shape: *const dl.RoundRect, edges: dl.Edges, m: Matrix) Allocator.Error!Shape {
        const r = shape.rect;
        const x0: f64 = r.x;
        const y0: f64 = r.y;
        const x1 = x0 + r.width;
        const y1 = y0 + r.height;
        if (edges == .exact or !keepsRectangles(m)) return (try self.roundRect(x0, y0, x1, y1, &shape.radii, 1, 1)).under(self.arena, m);
        const a = mapped(m, .{ .x = x0, .y = y0 });
        const b = mapped(m, .{ .x = x1, .y = y1 });
        const left, const right = self.whole(@min(a.x, b.x), @max(a.x, b.x), self.from.x);
        const top, const bottom = self.whole(@min(a.y, b.y), @max(a.y, b.y), self.from.y);
        return self.onWhole(shape, left, top, right, bottom, m);
    }

    /// What a clip lets through: on whole pixels of the picture, where the device's are finer. (Two beside one another share a side, and nothing is to shine through between them.) One
    /// with round corners is where such a box is.
    fn clipBox(self: *Painter, shape: *const dl.RoundRect, edges: dl.Edges, m: Matrix) Allocator.Error!Shape {
        const on = try self.box(shape, edges, m);
        if (self.grain == 1 or edges == .exact or shape.isRound() or !keepsRectangles(m) or on.points.items.len != 4) return on;
        const p = on.points.items[0];
        const q = on.points.items[2];
        const left, const right = wholeOf(p.x, q.x);
        const top, const bottom = wholeOf(p.y, q.y);
        return .rect(self.arena, left, top, right, bottom);
    }

    /// `shape` in what is `outer`, of which each side is at the nearest whole pixel, no pixel between two of them at the least; where it has one of `outer` it is that.
    fn holeOf(self: *Painter, outer: *const dl.Rect, shape: *const dl.RoundRect, m: Matrix) Allocator.Error!Shape {
        if (!keepsRectangles(m)) return self.box(shape, .snapped, m);
        const r = &shape.rect;
        const a, const b, const c, const d = .{
            mapped(m, .{ .x = outer.x, .y = outer.y }),
            mapped(m, .{ .x = @as(f64, outer.x) + outer.width, .y = @as(f64, outer.y) + outer.height }),
            mapped(m, .{ .x = r.x, .y = r.y }),
            mapped(m, .{ .x = @as(f64, r.x) + r.width, .y = @as(f64, r.y) + r.height }),
        };
        const left, const right = self.wholeIn(@min(a.x, b.x), @max(a.x, b.x), @min(c.x, d.x), @max(c.x, d.x), self.from.x);
        const top, const bottom = self.wholeIn(@min(a.y, b.y), @max(a.y, b.y), @min(c.y, d.y), @max(c.y, d.y), self.from.y);
        return self.onWhole(shape, left, top, right, bottom, m);
    }

    fn wholeIn(self: *const Painter, outer_from: f64, outer_to: f64, from: f64, to: f64, at_: f64) struct { f64, f64 } {
        const g = self.grain;
        const least, const most = wholeOf(self.toDevice(outer_from, at_), self.toDevice(outer_to, at_));
        const first = if (@abs(from - outer_from) < g / 1024.0) least else @min(@max(@floor(self.toDevice(from, at_) + 0.5), least), most);
        const last = if (@abs(to - outer_to) < g / 1024.0) most else @min(@max(@floor(self.toDevice(to, at_) + 0.5), least), most);
        return .{ first * g + at_, @max(first, last) * g + at_ };
    }

    /// `shape` with its sides on these pixels.
    fn onWhole(self: *Painter, shape: *const dl.RoundRect, left: f64, top: f64, right: f64, bottom: f64, m: Matrix) Allocator.Error!Shape {
        if (!shape.isRound() or right == left or bottom == top) return .rect(self.arena, left, top, right, bottom);
        // The same corners, on the box as it now is: seen back through the matrix, whose scale the radii have.
        const back = inverse(m) orelse return .{};
        const p = mapped(back, .{ .x = left, .y = top });
        const q = mapped(back, .{ .x = right, .y = bottom });
        return (try self.roundRect(@min(p.x, q.x), @min(p.y, q.y), @max(p.x, q.x), @max(p.y, q.y), &shape.radii, 1, 1)).under(self.arena, m);
    }

    /// Two sides at the nearest whole pixels of the device, one of which is at `at_`.
    fn whole(self: *const Painter, from: f64, to: f64, at_: f64) struct { f64, f64 } {
        const first, const last = wholeOf(self.toDevice(from, at_), self.toDevice(to, at_));
        return .{ first * self.grain + at_, last * self.grain + at_ };
    }

    /// (A side in the middle between two pixels is not off by its last digit.)
    fn toDevice(self: *const Painter, place: f64, at_: f64) f64 {
        return if (self.grain == 1) place - at_ else (place - at_) / self.grain + 1.0 / @as(f64, 1 << 20);
    }

    /// Two sides at the nearest whole numbers, and one between them where there is more than a sixteenth.
    fn wholeOf(from: f64, to: f64) struct { f64, f64 } {
        const first = @floor(from + 0.5);
        const last = @floor(to + 0.5);
        return .{ first, if (last == first and to - from > 1.0 / 16.0) first + 1 else last };
    }

    fn roundRect(self: *Painter, x0: f64, y0: f64, x1: f64, y1: f64, radii: *const [4]dl.Point, across: f64, down: f64) Allocator.Error!Shape {
        var out: Shape = .{};
        const corners = [4]struct { P, f64 }{
            .{ .{ .x = x0, .y = y0 }, 2 },
            .{ .{ .x = x1, .y = y0 }, 3 },
            .{ .{ .x = x1, .y = y1 }, 0 },
            .{ .{ .x = x0, .y = y1 }, 1 },
        };
        const signs = [4]P{ .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 }, .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 } };
        for (corners, signs, radii) |corner, sign, r| {
            const rx = @as(f64, r.x) * across;
            const ry = @as(f64, r.y) * down;
            if (rx <= 0 or ry <= 0) {
                try out.add(self.arena, corner[0].x, corner[0].y);
                continue;
            }
            const pieces = 32;
            for (0..pieces + 1) |i| {
                const angle = (corner[1] + @as(f64, @floatFromInt(i)) / pieces) * std.math.pi / 2.0;
                try out.add(self.arena, corner[0].x + sign.x * rx + rx * @cos(angle), corner[0].y + sign.y * ry + ry * @sin(angle));
            }
        }
        try out.end(self.arena);
        return out;
    }

    fn path(self: *Painter, index: u32) Allocator.Error!Shape {
        const open = try self.openPath(index, 24);
        var out: Shape = .{};
        for (open) |part| {
            try out.points.appendSlice(self.arena, part.points);
            try out.end(self.arena);
        }
        return out;
    }

    const Part = struct { points: []const P, closed: bool, in_curve: []const bool };

    /// A place on a line, and whether it is between two pieces of one curve.
    const Stop = struct { p: P, in_curve: bool = false };

    /// Its curves in so many `pieces`: more of them where it matters how long they are, to where a dash begins.
    fn openPath(self: *Painter, index: u32, pieces: usize) Allocator.Error![]const Part {
        const t = &self.list.tables;
        const of = t.paths[index];
        var outline: Outline = .{ .arena = self.arena, .pieces = pieces };
        var points = dl.some(t.points, of.points);
        for (dl.some(t.verbs, of.verbs)) |verb| {
            const own = points[0..verb.points()];
            points = points[own.len..];
            switch (verb) {
                .move => try outline.move(.{ .x = own[0].x, .y = own[0].y }),
                .line => try outline.line(.{ .x = own[0].x, .y = own[0].y }),
                .quad => try outline.quad(.{ .x = own[0].x, .y = own[0].y }, .{ .x = own[1].x, .y = own[1].y }),
                .cubic => try outline.cubic(.{ .x = own[0].x, .y = own[0].y }, .{ .x = own[1].x, .y = own[1].y }, .{ .x = own[2].x, .y = own[2].y }),
                .close => try outline.close(),
                _ => {},
            }
        }
        try outline.end(false);
        return outline.parts.items;
    }

    pub const Outline = struct {
        arena: Allocator,
        /// Of each curve.
        pieces: usize = 24,
        parts: std.ArrayList(Part) = .empty,
        points: std.ArrayList(P) = .empty,
        in_curve: std.ArrayList(bool) = .empty,

        fn end(self: *Outline, closed: bool) Allocator.Error!void {
            if (self.points.items.len != 0) try self.parts.append(self.arena, .{ .points = try self.points.toOwnedSlice(self.arena), .closed = closed, .in_curve = try self.in_curve.toOwnedSlice(self.arena) });
        }
        fn put(self: *Outline, p: P, in_curve: bool) Allocator.Error!void {
            try self.points.append(self.arena, p);
            try self.in_curve.append(self.arena, in_curve);
        }
        pub fn move(self: *Outline, p: P) Allocator.Error!void {
            try self.end(false);
            try self.put(p, false);
        }
        pub fn line(self: *Outline, p: P) Allocator.Error!void {
            try self.put(p, false);
        }
        pub fn quad(self: *Outline, c: P, e: P) Allocator.Error!void {
            const s = self.points.getLast();
            return self.cubic(.{ .x = s.x + 2 * (c.x - s.x) / 3, .y = s.y + 2 * (c.y - s.y) / 3 }, .{ .x = e.x + 2 * (c.x - e.x) / 3, .y = e.y + 2 * (c.y - e.y) / 3 }, e);
        }
        pub fn cubic(self: *Outline, a: P, b: P, e: P) Allocator.Error!void {
            const s = self.points.getLast();
            for (1..self.pieces + 1) |i| {
                const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(self.pieces));
                const u = 1 - t;
                try self.put(.{
                    .x = u * u * u * s.x + 3 * u * u * t * a.x + 3 * u * t * t * b.x + t * t * t * e.x,
                    .y = u * u * u * s.y + 3 * u * u * t * a.y + 3 * u * t * t * b.y + t * t * t * e.y,
                }, i != self.pieces);
            }
        }
        pub fn close(self: *Outline) Allocator.Error!void {
            return self.end(true);
        }
    };

    fn fillShape(self: *Painter, now: *const State, shape: Shape, rule: dl.FillRule, with: *const dl.Paint) Allocator.Error!void {
        return self.paint(now, &try shape.coverage(self.arena, self.width, self.height, rule), with);
    }

    /// `with` where `covered` says, under the matrix and the clips.
    fn paint(self: *Painter, now: *const State, covered: *const Cover, with: *const dl.Paint) Allocator.Error!void {
        const back = inverse(now.matrix);
        const tiles: ?[]const Rgba = if (with.kind == .pattern) try self.tiled(&self.list.tables.patterns[with.index], now.matrix, covered) else null;
        var pixels = covered.pixels();
        while (pixels.next()) |pixel| {
            const i = pixel.y * self.width + pixel.x;
            const color: Rgba = switch (with.kind) {
                .color => multiplied(with.color),
                .gradient => blk: {
                    const p = mapped(back orelse return, self.middleOf(i));
                    break :blk gradientAt(self.list, &self.list.tables.gradients[with.index], p) * @as(Rgba, @splat(with.color.alpha));
                },
                .pattern => tiles.?[i] * @as(Rgba, @splat(with.color.alpha)),
                _ => nothing,
            };
            now.sheet[i] = modes.put(.normal, now.sheet[i], color * @as(Rgba, @splat(pixel.amount * at(now.clip, pixel.x, pixel.y))));
        }
    }

    fn middleOf(self: *const Painter, i: usize) P {
        return .{ .x = @as(f64, @floatFromInt(i % self.width)) + 0.5, .y = @as(f64, @floatFromInt(i / self.width)) + 0.5 };
    }

    /// Every tile that a covered pixel is on, drawn one after the other on a sheet.
    fn tiled(self: *Painter, pattern: *const dl.Pattern, around: Matrix, covered: *const Cover) Allocator.Error![]const Rgba {
        const sheet = try self.arena.alloc(Rgba, @as(usize, self.width) * self.height);
        @memset(sheet, nothing);
        const matrix = multiply(around, nine(pattern.matrix));
        const back = inverse(matrix) orelse return sheet;
        const step: P = .{ .x = pattern.step.x, .y = pattern.step.y };
        var least: P = .{ .x = std.math.inf(f64), .y = std.math.inf(f64) };
        var most: P = .{ .x = -std.math.inf(f64), .y = -std.math.inf(f64) };
        var pixels = covered.pixels();
        while (pixels.next()) |pixel| {
            // (The pixel's corners, not its middle alone.)
            for ([_]f64{ -0.5, 0.5 }) |dx| for ([_]f64{ -0.5, 0.5 }) |dy| {
                const middle = self.middleOf(pixel.y * self.width + pixel.x);
                const p = mapped(back, .{ .x = middle.x + dx, .y = middle.y + dy });
                least = .{ .x = @min(least.x, p.x), .y = @min(least.y, p.y) };
                most = .{ .x = @max(most.x, p.x), .y = @max(most.y, p.y) };
            };
        }
        if (least.x > most.x) return sheet;
        const first_x, const last_x = tilesIn(least.x - pattern.tile.x - pattern.tile.width, most.x - pattern.tile.x, step.x);
        const first_y, const last_y = tilesIn(least.y - pattern.tile.y - pattern.tile.height, most.y - pattern.tile.y, step.y);
        const bounds: dl.RoundRect = .{ .rect = pattern.tile };
        var row = first_y;
        while (row <= last_y) : (row += 1) {
            var column = first_x;
            while (column <= last_x) : (column += 1) {
                var arena_state: std.heap.ArenaAllocator = .init(self.arena);
                defer arena_state.deinit();
                var inner = self.*;
                inner.arena = arena_state.allocator();
                const own = multiply(matrix, .{ 1, 0, column * step.x, 0, 1, row * step.y, 0, 0, 1 });
                const clip = try (try inner.box(&bounds, .exact, own)).coverage(inner.arena, self.width, self.height, .nonzero);
                try inner.commands(pattern.commands, .{ .sheet = sheet, .matrix = own, .clip = &clip });
            }
        }
        return sheet;
    }

    fn tilesIn(from: f64, to: f64, step: f64) struct { f64, f64 } {
        if (step == 0) return .{ 0, 0 };
        return .{ @ceil(from / step), @floor(to / step) };
    }

    fn drawImage(self: *Painter, now: *const State, image: *const dl.DrawImage) Allocator.Error!void {
        const of = &self.list.images[image.image];
        const shape: dl.RoundRect = .{ .rect = image.target };
        const area = try self.box(&shape, image.edges, now.matrix);
        const covered = try area.coverage(self.arena, self.width, self.height, .nonzero);
        // Where it is on whole pixels, the picture is as large as they are.
        const target: [4]f64, const m: Matrix = if (image.edges == .snapped and keepsRectangles(now.matrix) and area.points.items.len == 4) blk: {
            const back = inverse(now.matrix) orelse return;
            const a = mapped(back, area.points.items[0]);
            const b = mapped(back, area.points.items[2]);
            break :blk .{ .{ @min(a.x, b.x), @min(a.y, b.y), @max(a.x, b.x), @max(a.y, b.y) }, now.matrix };
        } else .{ .{ image.target.x, image.target.y, @as(f64, image.target.x) + image.target.width, @as(f64, image.target.y) + image.target.height }, now.matrix };
        const back = inverse(m) orelse return;
        var pixels = covered.pixels();
        while (pixels.next()) |pixel| {
            const i = pixel.y * self.width + pixel.x;
            const middle = self.middleOf(i);
            const color = if (image.sampling == .nearest) sample(of, image, target, mapped(back, middle), .nearest) else blk: {
                // As many of its pixels as a pixel here has in it: one, and between its neighbours, where it is made larger.
                const p = inPicture(image, target, mapped(back, .{ .x = middle.x - 0.5, .y = middle.y - 0.5 }));
                const q = inPicture(image, target, mapped(back, .{ .x = middle.x + 0.5, .y = middle.y + 0.5 }));
                if (@max(@abs(p.x - q.x), @abs(p.y - q.y)) <= 1.0001) break :blk sample(of, image, target, mapped(back, middle), .smooth);
                const n = 16;
                var sum = nothing;
                for (0..n) |k| for (0..n) |l| {
                    sum += sample(of, image, target, mapped(back, .{ .x = middle.x - 0.5 + (@as(f64, @floatFromInt(k)) + 0.5) / n, .y = middle.y - 0.5 + (@as(f64, @floatFromInt(l)) + 0.5) / n }), .nearest);
                };
                break :blk sum / @as(Rgba, @splat(n * n));
            };
            now.sheet[i] = modes.put(.normal, now.sheet[i], color * @as(Rgba, @splat(pixel.amount * at(now.clip, pixel.x, pixel.y) * image.opacity)));
        }
    }

    fn inPicture(image: *const dl.DrawImage, target: [4]f64, p: P) P {
        return .{
            .x = image.source.x + (p.x - target[0]) / (target[2] - target[0]) * image.source.width,
            .y = image.source.y + (p.y - target[1]) / (target[3] - target[1]) * image.source.height,
        };
    }

    /// The picture's colour at `p`; past the edge of `source`, that edge's.
    fn sample(of: *const dl.Image, image: *const dl.DrawImage, target: [4]f64, p: P, how: dl.Sampling) Rgba {
        const q = inPicture(image, target, p);
        const s = image.source;
        const left: f64 = @max(0, @floor(s.x));
        const top: f64 = @max(0, @floor(s.y));
        const right: f64 = @max(left, @min(@as(f64, @floatFromInt(of.width)), @ceil(@as(f64, s.x) + s.width)) - 1);
        const bottom: f64 = @max(top, @min(@as(f64, @floatFromInt(of.height)), @ceil(@as(f64, s.y) + s.height)) - 1);
        const pixel = struct {
            fn pixel(picture: *const dl.Image, x: f64, y: f64) Rgba {
                const k = (@as(usize, @intFromFloat(y)) * picture.width + @as(usize, @intFromFloat(x))) * 4;
                const b = picture.pixels[k..][0..4];
                const alpha = @as(f64, @floatFromInt(b[3])) / 255;
                return .{ @as(f64, @floatFromInt(b[0])) / 255 * alpha, @as(f64, @floatFromInt(b[1])) / 255 * alpha, @as(f64, @floatFromInt(b[2])) / 255 * alpha, alpha };
            }
        }.pixel;
        // (Right between two of them the one before, and the last digits of a number do not say which.)
        if (how == .nearest) return pixel(of, std.math.clamp(@ceil(q.x - 1e-6) - 1, left, right), std.math.clamp(@ceil(q.y - 1e-6) - 1, top, bottom));
        const x = @floor(q.x - 0.5);
        const y = @floor(q.y - 0.5);
        const x0 = std.math.clamp(x, left, right);
        const x1 = std.math.clamp(x + 1, left, right);
        const y0 = std.math.clamp(y, top, bottom);
        const y1 = std.math.clamp(y + 1, top, bottom);
        const tx = q.x - 0.5 - x;
        const ty = q.y - 0.5 - y;
        return mix(mix(pixel(of, x0, y0), pixel(of, x1, y0), tx), mix(pixel(of, x0, y1), pixel(of, x1, y1), tx), ty);
    }

    fn drawGlyphs(self: *Painter, now: *const State, run: *const dl.GlyphRun) Allocator.Error!void {
        const t = &self.list.tables;
        const font = &self.list.fonts[run.font];
        const face = glyphs.Font.open(self.arena, font.data, font.face, dl.some(t.axes, font.axes)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return,
        };
        const m = &now.matrix;
        const is_level = m[1] == 0 and m[3] == 0 and m[6] == 0 and m[7] == 0 and m[4] != 0;
        const is_upright = m[0] == 0 and m[4] == 0 and m[6] == 0 and m[7] == 0 and m[1] != 0;
        for (dl.some(t.glyph_ids, run.glyphs), dl.some(t.glyph_places, run.glyphs)) |id, given| {
            // A line of text that is level stands on a whole pixel, and one that goes straight down or up (`GlyphRun`).
            const place: P = .{ .x = given.x, .y = if (is_level) (@floor(m[4] * given.y + m[5] + 0.5) - m[5]) / m[4] else if (is_upright) (@floor(m[1] * given.y + m[2] + 0.5) - m[2]) / m[1] else given.y };
            var letter: glyphs.Outline = .{};
            try face.outline(self.arena, id, run.size, .{ .slant = run.slant, .embolden = if (run.outline > 0) 0 else run.embolden }, &letter);
            // One that is a block has its sides on whole pixels as any box has.
            if ((is_level or is_upright) and run.outline == 0) if (face.blockOf(id, run.size, &letter)) |own| {
                try self.fillShape(now, try self.box(&.{ .rect = .of(@floatCast(place.x + own.x), @floatCast(place.y + own.y), own.width, own.height) }, .snapped, now.matrix), .nonzero, &run.paint);
                continue;
            };
            var outline: Outline = .{ .arena = self.arena };
            var points = letter.points.items;
            for (letter.verbs.items) |verb| {
                const own = points[0..verb.points()];
                points = points[own.len..];
                var at_: [3]P = undefined;
                for (own, at_[0..own.len]) |p, *to| to.* = .{ .x = p.x + place.x, .y = p.y + place.y };
                switch (verb) {
                    .move => try outline.move(at_[0]),
                    .line => try outline.line(at_[0]),
                    .quad => try outline.quad(at_[0], at_[1]),
                    .cubic => try outline.cubic(at_[0], at_[1], at_[2]),
                    .close => try outline.close(),
                    _ => {},
                }
            }
            try outline.end(true);
            var shape: Shape = .{};
            const wide: f64 = run.outline;
            if (run.outline == 0) for (outline.parts.items) |part| {
                try shape.points.appendSlice(self.arena, part.points);
                try shape.end(self.arena);
            };
            var covered = try (try shape.under(self.arena, now.matrix)).coverage(self.arena, self.width, self.height, .nonzero);
            if (wide > 0) {
                for (outline.parts.items) |*part| part.closed = true;
                const edge = try (try (try self.stroked(outline.parts.items, .{ .width = wide, .cap = .butt, .join = .miter, .miter = 4, .dashes = &.{}, .from = 0 })).under(self.arena, now.matrix)).coverage(self.arena, self.width, self.height, .nonzero);
                // (The line is around the letter, and has all of it in its box.)
                for (edge.amounts, 0..) |*e, i| e.* = @max(e.*, covered.at(edge.left + i % edge.width, edge.top + i / edge.width));
                covered = edge;
            }
            try self.paint(now, &covered, &run.paint);
        }
    }

    fn drawShadow(self: *Painter, now: *const State, shadow: *const dl.Shadow) Allocator.Error!void {
        // On a larger sheet, so that what is outside of the picture throws its shadow into it.
        const scale = @sqrt(@abs(now.matrix[0] * now.matrix[4] - now.matrix[1] * now.matrix[3]));
        const sigma = shadow.sigma * scale;
        const around: u32 = @intFromFloat(@min(2000, @ceil(3 * sigma) + 1));
        const width = self.width + 2 * around;
        const height = self.height + 2 * around;
        const moved = multiply(.{ 1, 0, @floatFromInt(around), 0, 1, @floatFromInt(around), 0, 0, 1 }, now.matrix);
        self.from = .{ .x = @floatFromInt(around), .y = @floatFromInt(around) };
        const thrown_on = try self.box(&shadow.shape, .snapped, moved);
        self.from = .{ .x = 0, .y = 0 };
        const thrown = try thrown_on.coverage(self.arena, width, height, .nonzero);
        const sheet = try self.arena.alloc(Rgba, @as(usize, width) * height);
        @memset(sheet, nothing);
        var pixels = thrown.pixels();
        while (pixels.next()) |p| sheet[p.y * width + p.x] = @splat(p.amount);
        try blurred(self.arena, sheet, width, height, sigma, sigma);
        const own = try (try self.box(&shadow.box, .snapped, now.matrix)).coverage(self.arena, self.width, self.height, .nonzero);
        const covered: Cover = .{ .left = 0, .top = 0, .width = self.width, .height = self.height, .amounts = try self.arena.alloc(f64, @as(usize, self.width) * self.height) };
        for (covered.amounts, 0..) |*c, i| {
            const x = i % self.width;
            const y = i / self.width;
            const dark = sheet[(y + around) * width + x + around][0];
            c.* = if (shadow.inset == .yes) own.at(x, y) * (1 - dark) else (1 - own.at(x, y)) * dark;
        }
        return self.paint(now, &covered, &.{ .color = shadow.color });
    }

    fn filter(self: *Painter, sheet: []Rgba, range: dl.Range, m: Matrix) Allocator.Error!void {
        const across = std.math.hypot(m[0], m[3]);
        const down = std.math.hypot(m[1], m[4]);
        for (dl.some(self.list.tables.filters, range)) |*one| switch (one.kind) {
            .blur => try blurred(self.arena, sheet, self.width, self.height, one.numbers[0] * across, one.numbers[1] * down),
            .color_matrix => for (sheet) |*color| {
                const alpha = color[3];
                const plain: [4]f64 = if (alpha > 0) .{ color[0] / alpha, color[1] / alpha, color[2] / alpha, alpha } else @splat(0);
                var out: [4]f64 = undefined;
                for (0..4) |row| {
                    var sum: f64 = one.numbers[5 * row + 4];
                    for (0..4) |k| sum += one.numbers[5 * row + k] * plain[k];
                    out[row] = std.math.clamp(sum, 0, 1);
                }
                color.* = .{ out[0] * out[3], out[1] * out[3], out[2] * out[3], out[3] };
            },
            .drop_shadow => {
                const n = &one.numbers;
                const dark = multiplied(.{ .red = n[4], .green = n[5], .blue = n[6], .alpha = n[7] });
                const under = try self.arena.alloc(Rgba, sheet.len);
                const dx = m[0] * n[0] + m[1] * n[1];
                const dy = m[3] * n[0] + m[4] * n[1];
                for (under, 0..) |*to, i| {
                    const x = @as(f64, @floatFromInt(i % self.width)) - @round(dx);
                    const y = @as(f64, @floatFromInt(i / self.width)) - @round(dy);
                    const there = x >= 0 and y >= 0 and x < @as(f64, @floatFromInt(self.width)) and y < @as(f64, @floatFromInt(self.height));
                    to.* = if (there) dark * @as(Rgba, @splat(sheet[@as(usize, @intFromFloat(y)) * self.width + @as(usize, @intFromFloat(x))][3])) else nothing;
                }
                try blurred(self.arena, under, self.width, self.height, n[2] * across, n[2] * down);
                for (sheet, under) |*to, u| to.* = modes.put(.normal, u, to.*);
            },
            // (The raster alone makes those: its own tests say what of each.)
            .steps => {},
            _ => {},
        };
    }

    const Line = struct { width: f64, cap: dl.Cap, join: dl.Join, miter: f64, dashes: []const f32, from: f64 };

    /// What a line covers: a piece for each segment, each end and each corner, all turned the same way, so that where two are is inside once.
    fn stroked(self: *Painter, parts: []const Part, line: Line) Allocator.Error!Shape {
        const arena = self.arena;
        var out: Shape = .{};
        const half = line.width / 2;
        if (half <= 0) return out;
        for (parts) |part| {
            var points: std.ArrayList(Stop) = .empty;
            for (part.points, part.in_curve) |p, in_curve| if (points.getLastOrNull()) |last| {
                if (last.p.x != p.x or last.p.y != p.y) try points.append(arena, .{ .p = p, .in_curve = in_curve });
            } else try points.append(arena, .{ .p = p, .in_curve = in_curve });
            if (part.closed and points.items.len > 1 and std.meta.eql(points.items[0].p, points.getLast().p)) _ = points.pop();
            if (line.dashes.len == 0) {
                try self.strokePart(&out, points.items, part.closed, half, line);
                continue;
            }
            if (part.closed) try points.append(arena, points.items[0]);
            // Along the line, dash after dash.
            var k: usize = 0;
            var left: f64 = 0;
            var sum: f64 = 0;
            for (line.dashes) |d| sum += d;
            var into = @mod(line.from, sum);
            while (into >= line.dashes[k]) : (k = (k + 1) % line.dashes.len) {
                if (into == 0) break;
                into -= line.dashes[k];
            }
            left = line.dashes[k] - into;
            var dash: std.ArrayList(Stop) = .empty;
            if (k % 2 == 0 and points.items.len != 0) try dash.append(arena, points.items[0]);
            for (points.items[0 .. points.items.len - 1], points.items[1..]) |from, to| {
                const a = from.p;
                const b = to.p;
                const length = std.math.hypot(b.x - a.x, b.y - a.y);
                var done: f64 = 0;
                while (length - done > left) {
                    done += left;
                    const p: Stop = .{ .p = .{ .x = a.x + (b.x - a.x) * done / length, .y = a.y + (b.y - a.y) * done / length } };
                    if (k % 2 == 0) {
                        try dash.append(arena, p);
                        try self.strokePart(&out, dash.items, false, half, line);
                        dash = .empty;
                    } else {
                        dash = .empty;
                        try dash.append(arena, p);
                    }
                    k = (k + 1) % line.dashes.len;
                    left = line.dashes[k];
                }
                left -= length - done;
                if (k % 2 == 0) try dash.append(arena, to);
            }
            if (k % 2 == 0 and dash.items.len > 1) try self.strokePart(&out, dash.items, false, half, line);
        }
        return out;
    }

    fn strokePart(self: *Painter, out: *Shape, points: []const Stop, closed: bool, half: f64, line: Line) Allocator.Error!void {
        const n = points.len;
        if (n == 0) return;
        const dot = n == 1 or (n == 2 and std.meta.eql(points[0].p, points[1].p));
        if (dot) {
            if (line.cap == .round) try self.disc(out, points[0].p, half);
            if (line.cap == .square) try self.piece(out, &.{ .{ .x = points[0].p.x - half, .y = points[0].p.y - half }, .{ .x = points[0].p.x + half, .y = points[0].p.y - half }, .{ .x = points[0].p.x + half, .y = points[0].p.y + half }, .{ .x = points[0].p.x - half, .y = points[0].p.y + half } });
            return;
        }
        const segments = if (closed) n else n - 1;
        for (0..segments) |i| {
            var a = points[i].p;
            var b = points[(i + 1) % n].p;
            const way = direction(a, b) orelse continue;
            if (!closed and line.cap == .square) {
                if (i == 0) a = .{ .x = a.x - way.x * half, .y = a.y - way.y * half };
                if (i + 1 == segments) b = .{ .x = b.x + way.x * half, .y = b.y + way.y * half };
            }
            const nx = -way.y * half;
            const ny = way.x * half;
            try self.piece(out, &.{ .{ .x = a.x + nx, .y = a.y + ny }, .{ .x = b.x + nx, .y = b.y + ny }, .{ .x = b.x - nx, .y = b.y - ny }, .{ .x = a.x - nx, .y = a.y - ny } });
        }
        if (!closed and line.cap == .round) {
            try self.disc(out, points[0].p, half);
            try self.disc(out, points[n - 1].p, half);
        }
        for (if (closed) 0 else 1..if (closed) n else n - 1) |i| {
            const at_ = points[i].p;
            const in = direction(points[(i + n - 1) % n].p, at_) orelse continue;
            const on = direction(at_, points[(i + 1) % n].p) orelse continue;
            const turn = in.x * on.y - in.y * on.x;
            const cosine = in.x * on.x + in.y * on.y;
            if (line.join == .round) {
                try self.disc(out, at_, half);
                continue;
            }
            if (@abs(turn) < 1e-12) continue;
            // The outer side is the one that the line does not turn to.
            const side: f64 = if (turn > 0) -1 else 1;
            const a: P = .{ .x = at_.x - in.y * half * side, .y = at_.y + in.x * half * side };
            const b: P = .{ .x = at_.x - on.y * half * side, .y = at_.y + on.x * half * side };
            // On the other side what comes and what goes lie on one another. But along a curve that turns around less than half the width each piece of it would leave a gap to the next one there.
            if (points[i].in_curve) try self.piece(out, &.{ at_, .{ .x = 2 * at_.x - a.x, .y = 2 * at_.y - a.y }, .{ .x = 2 * at_.x - b.x, .y = 2 * at_.y - b.y } });
            // 1 / sin(half the angle between the two) is how far the tip is, against half the width.
            const sine = @sqrt(@max(0, (1 + cosine) / 2));
            if (line.join == .miter and sine > 0 and 1 / sine <= line.miter) {
                const mx = (a.x - at_.x) + (b.x - at_.x);
                const my = (a.y - at_.y) + (b.y - at_.y);
                const long = std.math.hypot(mx, my);
                const tip = half / sine;
                try self.piece(out, &.{ at_, a, .{ .x = at_.x + mx / long * tip, .y = at_.y + my / long * tip }, b });
            } else try self.piece(out, &.{ at_, a, b });
        }
    }

    fn direction(a: P, b: P) ?P {
        const length = std.math.hypot(b.x - a.x, b.y - a.y);
        return if (length == 0) null else .{ .x = (b.x - a.x) / length, .y = (b.y - a.y) / length };
    }

    fn disc(self: *Painter, out: *Shape, p: P, r: f64) Allocator.Error!void {
        const n = 64;
        var points: [n]P = undefined;
        for (&points, 0..) |*to, i| {
            const angle = @as(f64, @floatFromInt(i)) * 2 * std.math.pi / n;
            to.* = .{ .x = p.x + r * @cos(angle), .y = p.y + r * @sin(angle) };
        }
        return self.piece(out, &points);
    }

    fn piece(self: *Painter, out: *Shape, points: []const P) Allocator.Error!void {
        var area: f64 = 0;
        for (points, 0..) |p, i| {
            const q = points[(i + 1) % points.len];
            area += p.x * q.y - p.y * q.x;
        }
        for (0..points.len) |i| {
            const p = points[if (area >= 0) i else points.len - 1 - i];
            try out.add(self.arena, p.x, p.y);
        }
        try out.end(self.arena);
    }
};

/// The colour of a gradient at a place in its own space.
fn gradientAt(list: *const List, g: *const dl.Gradient, seen: P) Rgba {
    const p = mapped(inverse(nine(g.matrix)) orelse return nothing, seen);
    const from: P = .{ .x = g.from.x, .y = g.from.y };
    const to: P = .{ .x = g.to.x, .y = g.to.y };
    var t: f64 = switch (g.kind) {
        .linear => blk: {
            const dx = to.x - from.x;
            const dy = to.y - from.y;
            const long = dx * dx + dy * dy;
            // (One of no length is all its last colour.)
            break :blk if (long == 0) 1 else ((p.x - from.x) * dx + (p.y - from.y) * dy) / long;
        },
        .conic => blk: {
            const turn = (std.math.atan2(p.y - from.y, p.x - from.x) - g.angle) / (2 * std.math.pi);
            break :blk turn - @floor(turn);
        },
        .radial => blk: {
            // The largest t whose circle goes through p, and has a radius: |p - c(t)| = r(t).
            const dx = to.x - from.x;
            const dy = to.y - from.y;
            const r0: f64 = g.from_radius;
            const dr = @as(f64, g.to_radius) - r0;
            const px = p.x - from.x;
            const py = p.y - from.y;
            const a = dx * dx + dy * dy - dr * dr;
            const b = px * dx + py * dy + r0 * dr;
            const c = px * px + py * py - r0 * r0;
            var found: ?f64 = null;
            if (@abs(a) < 1e-12) {
                if (b != 0) found = c / (2 * b);
                if (found) |one| if (r0 + one * dr < 0) return nothing;
            } else {
                const d = b * b - a * c;
                if (d < 0) return nothing;
                const root = @sqrt(d);
                for ([_]f64{ (b + root) / a, (b - root) / a }) |one| if (r0 + one * dr >= 0 and (found == null or one > found.?)) {
                    found = one;
                };
            }
            break :blk found orelse return nothing;
        },
        _ => return nothing,
    };
    switch (g.spread) {
        .repeat => t -= @floor(t),
        .reflect => {
            t = @mod(t, 2);
            if (t > 1) t = 2 - t;
        },
        .none => if (t < 0 or t > 1) return nothing,
        else => {},
    }
    const stops = dl.some(list.tables.stops, g.stops);
    if (t < stops[0].offset) return multiplied(stops[0].color);
    var i = stops.len - 1;
    while (t < stops[i].offset) i -= 1;
    if (i + 1 == stops.len) return multiplied(stops[i].color);
    const a = stops[i];
    const b = stops[i + 1];
    const part = (t - a.offset) / (@as(f64, b.offset) - a.offset);
    if (g.premultiplied == .yes) return Painter.mix(multiplied(a.color), multiplied(b.color), part);
    const plain = struct {
        fn plain(c: dl.Color) Rgba {
            return .{ c.red, c.green, c.blue, c.alpha };
        }
    }.plain;
    const c = Painter.mix(plain(a.color), plain(b.color), part);
    return multiplied(.{ .red = @floatCast(c[0]), .green = @floatCast(c[1]), .blue = @floatCast(c[2]), .alpha = @floatCast(c[3]) });
}

/// Each number with its neighbours, as a bell of this width weighs them.
fn blurred(arena: Allocator, sheet: []Rgba, width: u32, height: u32, across: f64, down: f64) Allocator.Error!void {
    const line = try arena.alloc(Rgba, @max(width, height));
    for ([_]struct { f64, usize, usize, usize, usize }{ .{ across, width, 1, height, width }, .{ down, height, width, width, 1 } }) |way| {
        const sigma, const long, const step, const lines, const next = way;
        if (sigma <= 0) continue;
        const reach: usize = @intFromFloat(@ceil(3 * sigma));
        const weights = try arena.alloc(f64, reach + 1);
        var sum: f64 = 0;
        for (weights, 0..) |*w, i| {
            const x: f64 = @floatFromInt(i);
            w.* = @exp(-x * x / (2 * sigma * sigma));
            sum += if (i == 0) w.* else 2 * w.*;
        }
        for (0..lines) |l| {
            for (0..long) |i| line[i] = sheet[l * next + i * step];
            for (0..long) |i| {
                var out = line[i] * @as(Rgba, @splat(weights[0]));
                for (1..reach + 1) |k| {
                    if (i >= k) out += line[i - k] * @as(Rgba, @splat(weights[k]));
                    if (i + k < long) out += line[i + k] * @as(Rgba, @splat(weights[k]));
                }
                sheet[l * next + i * step] = out / @as(Rgba, @splat(sum));
            }
        }
    }
}

test {
    _ = modes;
}

test "the lists made by hand have the pixels that they are said to have" {
    const testing = std.testing;
    var wrong: usize = 0;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        const width: u32 = @intFromFloat(sample.size.x);
        const picture = try draw(testing.allocator, &owned.list, width, @intFromFloat(sample.size.y), .{});
        defer testing.allocator.free(picture);
        for (sample.pixels) |pixel| {
            const got = picture[(pixel.y * width + pixel.x) * 4 ..][0..4];
            const want = [3]u8{ @intCast(pixel.rgb >> 16), @intCast(pixel.rgb >> 8 & 0xFF), @intCast(pixel.rgb & 0xFF) };
            for (want, got[0..3]) |w, g| if (@max(w, g) - @min(w, g) > pixel.within) {
                std.debug.print("{s} at {d}, {d}: {x:0>2}{x:0>2}{x:0>2}, not {x:0>6}\n", .{ sample.name, pixel.x, pixel.y, got[0], got[1], got[2], pixel.rgb });
                wrong += 1;
                break;
            };
            try testing.expectEqual(@as(u8, 255), got[3]);
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

// As `<name>.ppm`, in the folder that `CRANE_PICTURES` names.
test "the lists made by hand are written down for a person to look at" {
    const testing = std.testing;
    const folder = std.testing.environ.getPosix("CRANE_PICTURES") orelse return error.SkipZigTest;
    const io = testing.io;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        const scale = 3;
        const width: u32 = @intFromFloat(sample.size.x * scale);
        const height: u32 = @intFromFloat(sample.size.y * scale);
        const picture = try draw(testing.allocator, &owned.list, width, height, .{ .scale = scale });
        defer testing.allocator.free(picture);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(testing.allocator);
        try out.print(testing.allocator, "P6\n{d} {d}\n255\n", .{ width, height });
        for (0..width * height) |i| try out.appendSlice(testing.allocator, picture[4 * i ..][0..3]);
        const name = try std.fmt.allocPrint(testing.allocator, "{s}/{s}.ppm", .{ folder, sample.name });
        defer testing.allocator.free(name);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = name, .data = out.items });
    }
}

test "no memory at any moment: nothing is left of what was drawn" {
    var owned = try dl.samples.all[8].make(std.testing.allocator);
    defer owned.deinit();
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn drawn(allocator: Allocator, list: *const List) !void {
            allocator.free(try draw(allocator, list, 40, 20, .{ .scale = 0.2 }));
        }
    }.drawn, .{&owned.list});
}

test "what is behind a sheet is filtered as far as the sheet is seen" {
    const allocator = std.testing.allocator;
    for ([_]struct { f32, [3]u8 }{ .{ 1, .{ 0, 255, 255 } }, .{ 0, .{ 255, 0, 0 } }, .{ 0.5, .{ 128, 128, 128 } } }) |row| {
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 40, 40), .paint = .of(.hex(0xFF0000)) });
        const inverts = try b.filtersOf(&.{.{ .kind = .color_matrix, .numbers = .{ -1, 0, 0, 0, 1, 0, -1, 0, 0, 1, 0, 0, -1, 0, 1, 0, 0, 0, 1, 0 } }});
        try b.add(.layer, .{ .bounds = .of(10, 10, 20, 20), .behind = .{ .rect = .of(10, 10, 20, 20) }, .opacity = row[0], .backdrop_filters = inverts });
        try b.pop();
        var list = try b.finish(.{ .x = 40, .y = 40 });
        defer list.deinit();
        const pixels = try draw(allocator, &list.list, 40, 40, .{ .background = .white });
        defer allocator.free(pixels);
        for (pixels[(20 * 40 + 20) * 4 ..][0..3], row[1]) |own, want| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(want)), @as(f32, @floatFromInt(own)), 1);
        try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, pixels[(5 * 40 + 5) * 4 ..][0..4]);
    }
}

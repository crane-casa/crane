//! How dark the shadow of a box is at each pixel (CSS Backgrounds 3 7.1).
//!
//! That of a rectangle is one bell's sum across times one down, and needs no picture. One with round corners is drawn small: only its corners, as far as the blur reaches, differ from its sides, and what is between
//! them is the same all along (Skia's nine patches in `SkBlurMF.cpp` have it so). A very soft one is drawn smaller still, and read between its pixels.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const blurs = @import("blur.zig");
const pixels = @import("pixels.zig");
const Canvas = @import("canvas.zig").Canvas;
const Pen = @import("shapes.zig").Pen;
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const Matrix = geometry.Matrix;

pub const Dark = union(enum) {
    /// How much of a bell's sum lies in the box, for each column and each row of the area.
    straight: struct { across: []const f32, down: []const f32, left: i32, top: i32 },
    picture: Picture,

    /// Of `shape`, on `area`. `thrown` is the whole pixels that it is on, if it is on such. What it needs is the canvas's scratch, which nobody resets while this is used.
    pub fn init(canvas: *Canvas, shape: *const dl.RoundRect, thrown: ?Box, sigma: f64, area: Box) Allocator.Error!Dark {
        const scratch = canvas.scratch.allocator();
        const m = &canvas.now.matrix.m;
        if (thrown) |box| {
            var most: f64 = 0;
            for (shape.radii) |r| if (r.x > 0 and r.y > 0) {
                most = @max(most, r.x * @abs(m[0] + m[1]), r.y * @abs(m[3] + m[4]));
            };
            // Corners that are small against the blur are nothing to it: less than 1 of 255.
            if (most <= 0.3 * sigma or most == 0 or box.isEmpty()) return .{ .straight = .{
                .across = try sums(scratch, box.left, box.right, area.left, area.width(), sigma),
                .down = try sums(scratch, box.top, box.bottom, area.top, area.height(), sigma),
                .left = area.left,
                .top = area.top,
            } };
            // (Corners larger than what is seen of them are drawn as they lie.)
            const wide = 2 * (most + 2 * @as(f64, @floatFromInt(blurs.reachOf(sigma))));
            const is_less = @min(wide, @as(f64, @floatFromInt(box.right - box.left))) * @min(wide, @as(f64, @floatFromInt(box.bottom - box.top))) <= 4 * @as(f64, @floatFromInt(area.width())) * @as(f64, @floatFromInt(area.height()));
            if (canvas.now.matrix.isUpright() and is_less) return .{ .picture = try .ofCorners(canvas, shape, box, most, sigma) };
        }
        return .{ .picture = try .ofAll(canvas, shape, sigma, area) };
    }

    /// Of each of `count` pixels from `from` on, how much of a bell around it lies between `begin` and `end`.
    fn sums(scratch: Allocator, begin: i32, end: i32, from: i32, count: usize, sigma: f64) Allocator.Error![]const f32 {
        const reach = blurs.reachOf(sigma);
        const weights = try scratch.alloc(f32, @intCast(reach + 1));
        if (reach == 0) weights[0] = 1 else blurs.weigh(sigma, weights);
        // All that is as far to the left as `reach`, and so on.
        const until = try scratch.alloc(f32, 2 * weights.len);
        until[0] = 0;
        for (until[1..], until[0 .. until.len - 1], 0..) |*to, before, i| to.* = before + weights[@abs(@as(i32, @intCast(i)) - reach)];
        const out = try scratch.alloc(f32, count);
        for (out, 0..) |*to, i| {
            const at = @as(i64, from) + @as(i64, @intCast(i));
            const high = std.math.clamp(@as(i64, end) - at + reach, 0, 2 * @as(i64, reach) + 1);
            const low = std.math.clamp(@as(i64, begin) - at + reach, 0, 2 * @as(i64, reach) + 1);
            to.* = until[@intCast(high)] - until[@intCast(@min(low, high))];
        }
        return out;
    }

    pub fn row(self: *const Dark, y: i32, x: i32, out: []u8) void {
        switch (self.*) {
            .straight => |*s| {
                const down = s.down[@intCast(y - s.top)];
                for (out, s.across[@intCast(x - s.left)..][0..out.len]) |*to, across| to.* = pixels.byteOf(across * down);
            },
            .picture => |*p| p.row(y, x, out),
        }
    }
};

const Picture = struct {
    /// Of a small one that is read between its pixels; of one as large as it is they are `bytes`.
    amounts: []const f32,
    bytes: []const u8 = &.{},
    width: usize,
    height: usize,
    /// Where its corner is, and how many pixels one of its own is wide and high.
    left: i32,
    top: i32,
    times: i32,
    /// Which of its columns stands for so many of the box's, and which row.
    column: Middle = .{},
    line: Middle = .{},

    const Middle = struct {
        at: i32 = std.math.maxInt(i32),
        /// How many more there are of it.
        more: i32 = 0,

        fn of(self: Middle, at: i32) i32 {
            return if (at <= self.at) at else @max(self.at, at -| self.more);
        }
    };

    /// Its four corners, with one column and one row between them.
    fn ofCorners(canvas: *Canvas, shape: *const dl.RoundRect, box: Box, most: f64, sigma: f64) Allocator.Error!Picture {
        const reach = blurs.reachOf(sigma);
        const times = timesOf(sigma);
        // (On its own pixels, so that the middle is one of them.)
        // (No corner is larger than its box, whatever a stranger's list says.)
        const longest: f64 = @floatFromInt(@max(box.right - box.left, box.bottom - box.top));
        const half = @as(i32, @intFromFloat(@ceil(@min(most, longest)))) + reach + 2 * times;
        const m = &canvas.now.matrix.m;
        var radii = shape.radii;
        for (&radii) |*r| r.* = .{ .x = @floatCast(r.x * m[0]), .y = @floatCast(r.y * m[4]) };
        const short: Box = .{ .right = @min(box.right - box.left, 2 * half + 1), .bottom = @min(box.bottom - box.top, 2 * half + 1) };
        const area = short.wider(reach + times, reach + times);
        var out: Picture = try .drawn(canvas, &.{ .rect = .of(0, 0, @floatFromInt(short.right), @floatFromInt(short.bottom)), .radii = radii }, &.identity, sigma, area, times);
        out.column = .{ .at = half - area.left, .more = box.right - box.left - short.right };
        out.line = .{ .at = half - area.top, .more = box.bottom - box.top - short.bottom };
        out.left += box.left;
        out.top += box.top;
        return out;
    }

    /// As it lies, as much of it as `area` needs.
    fn ofAll(canvas: *Canvas, shape: *const dl.RoundRect, sigma: f64, area: Box) Allocator.Error!Picture {
        const reach = blurs.reachOf(sigma);
        const times = timesOf(sigma);
        const all = Box.ofRect(&shape.rect, &canvas.now.matrix).wider(1, 1).within(area.wider(reach, reach)).wider(reach + times, reach + times).within(area.wider(reach + times, reach + times));
        if (all.isEmpty()) return .{ .amounts = &.{}, .width = 0, .height = 0, .left = 0, .top = 0, .times = 1 };
        return .drawn(canvas, shape, &canvas.now.matrix, sigma, all, times);
    }

    /// How many times smaller it is drawn: so that the bell is eight pixels wide at least.
    fn timesOf(sigma: f64) i32 {
        var out: i32 = 1;
        while (sigma >= @as(f64, @floatFromInt(out)) * 16) out *= 2;
        return out;
    }

    fn drawn(canvas: *Canvas, shape: *const dl.RoundRect, matrix: *const Matrix, sigma: f64, area: Box, times: i32) Allocator.Error!Picture {
        const scratch = canvas.scratch.allocator();
        const small: Box = .{ .right = @divFloor(area.right - area.left + times - 1, times) + 1, .bottom = @divFloor(area.bottom - area.top + times - 1, times) + 1 };
        const width = small.width();
        const height = small.height();
        const amounts = try scratch.alloc(f32, width * height);
        @memset(amounts, 0);
        const each = 1 / @as(f64, @floatFromInt(times));
        const own = (Matrix{ .m = .{ each, 0, -each * @as(f64, @floatFromInt(area.left)), 0, each, -each * @as(f64, @floatFromInt(area.top)), 0, 0, 1 } }).multiply(matrix);
        const before = canvas.now.matrix;
        canvas.now.matrix = own;
        defer canvas.now.matrix = before;
        const grid = canvas.grid;
        defer canvas.grid = grid;
        if (canvas.grid) |*its| {
            its.x -= @floatFromInt(area.left);
            its.y -= @floatFromInt(area.top);
        }
        canvas.scan.begin(small);
        // (On whole pixels it is already, where it should be.)
        const edges: dl.Edges = if (times == 1) .snapped else .exact;
        try canvas.addRoundRect(shape, edges);
        var sink: Sink = .{ .amounts = amounts, .width = width };
        try canvas.scan.finish(.nonzero, &sink);
        // What is drawn small and read between its pixels is softer by that already.
        const t: f64 = @floatFromInt(times);
        const rest = if (times == 1) sigma else @sqrt(sigma * sigma / (t * t) - 1.0 / 12.0 - 1.0 / 6.0);
        try blurs.blur(f32, canvas.allocator, amounts, width, height, rest, rest);
        var bytes: []u8 = &.{};
        if (times == 1) {
            bytes = try scratch.alloc(u8, amounts.len);
            for (bytes, amounts) |*to, amount| to.* = pixels.byteOf(amount);
        }
        return .{ .amounts = amounts, .bytes = bytes, .width = width, .height = height, .left = area.left, .top = area.top, .times = times };
    }

    const Sink = struct {
        amounts: []f32,
        width: usize,

        pub fn run(self: *Sink, y: i32, rows: usize, from: i32, to: i32, amount: u8) void {
            for (0..rows) |i| @memset(self.amounts[(@as(usize, @intCast(y)) + i) * self.width ..][@intCast(from)..@intCast(to)], @as(f32, @floatFromInt(amount)) / 255);
        }

        pub fn mask(self: *Sink, y: i32, rows: usize, from: i32, amounts: []const u8) void {
            for (0..rows) |i| for (self.amounts[(@as(usize, @intCast(y)) + i) * self.width ..][@intCast(from)..][0..amounts.len], amounts) |*to, amount| {
                to.* = @as(f32, @floatFromInt(amount)) / 255;
            };
        }
    };

    fn row(self: *const Picture, y: i32, x: i32, out: []u8) void {
        const line = self.line.of(y - self.top);
        if (self.times == 1) {
            if (line < 0 or line >= self.height) return @memset(out, 0);
            const own = self.bytes[@as(usize, @intCast(line)) * self.width ..][0..self.width];
            // What is left of its middle, the middle again and again, and what is right of that.
            const first = x - self.left;
            const count: i32 = @intCast(out.len);
            const middle = @max(0, @min(count, self.column.at -| first));
            const right = @max(middle, @min(count, self.column.at +| self.column.more -| first));
            copy(out[0..@intCast(middle)], own, first);
            if (right > middle) @memset(out[@intCast(middle)..@intCast(right)], own[@intCast(self.column.at)]);
            copy(out[@intCast(right)..], own, first + right - self.column.more);
            return;
        }
        const t: f32 = @floatFromInt(self.times);
        const down = (@as(f32, @floatFromInt(self.nearTo(line, self.height))) + 0.5) / t - 0.5;
        const above = @floor(down);
        for (out, 0..) |*to, i| {
            const at = self.nearTo(self.column.of(x + @as(i32, @intCast(i)) - self.left), self.width);
            const across = (@as(f32, @floatFromInt(at)) + 0.5) / t - 0.5;
            const before = @floor(across);
            const j: i32 = @intFromFloat(above);
            const k: i32 = @intFromFloat(before);
            const one = self.pick(k, j) + (self.pick(k + 1, j) - self.pick(k, j)) * (across - before);
            const two = self.pick(k, j + 1) + (self.pick(k + 1, j + 1) - self.pick(k, j + 1)) * (across - before);
            to.* = pixels.byteOf(one + (two - one) * (down - above));
        }
    }

    /// `at`, or a pixel beside the picture where it is far from that: there is nothing there either.
    fn nearTo(self: *const Picture, at: i32, size: usize) i32 {
        return std.math.clamp(at, -2 * self.times, (@as(i32, @intCast(size)) + 2) * self.times);
    }

    /// The amounts from `from` on, which may be before the first one or past the last: there is nothing there.
    fn copy(out: []u8, own: []const u8, from: i32) void {
        const count: i32 = @intCast(out.len);
        const first = @max(0, @min(count, -from));
        const last = @max(first, @min(count, @as(i32, @intCast(own.len)) - from));
        @memset(out[0..@intCast(first)], 0);
        if (last > first) @memcpy(out[@intCast(first)..@intCast(last)], own[@intCast(from + first)..@intCast(from + last)]);
        @memset(out[@intCast(last)..], 0);
    }

    fn pick(self: *const Picture, x: i32, y: i32) f32 {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return 0;
        return self.amounts[@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))];
    }
};

//! How much of each pixel lies inside a shape, exactly, without samples: the beginning of the raster (GitHub #717).
//!
//! Every edge says on each row that it crosses what it adds to the pixels that it is in, and to all that are right of them: a pixel's number is the change, and the sum of a row up to a pixel is
//! how much of that is inside. So an edge costs what it is long, a shape its edges and one sum over its rows, and two shapes that touch have together what one would (FreeType's and AGG's cells;
//! font-rs, whose arithmetic this is, written anew; Blend2D). The sum is the winding: `nonzero` where all parts go one way, which a font's do.
//!
//! Measured in the trial of 2026-12-27 on x86-64: 376 letters of 16 px 3.5 million instructions, 4,000 letters put on a page 11.6 million, a page with boxes and pictures 25 million.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Point = struct { x: f32, y: f32 };

/// The changes of a mask of `width` by `height` pixels. What an outline has left of 0 counts at the left edge, what it has right of the mask is nothing to it, and what is over or under it is not in it.
pub const Coverage = struct {
    width: usize,
    height: usize,
    /// `width + 2` a row.
    changes: []f32,
    first: Point = .{ .x = 0, .y = 0 },
    last: Point = .{ .x = 0, .y = 0 },

    pub fn init(allocator: Allocator, width: usize, height: usize) Allocator.Error!Coverage {
        const changes = try allocator.alloc(f32, (width + 2) * height);
        @memset(changes, 0);
        return .{ .width = width, .height = height, .changes = changes };
    }

    pub fn deinit(self: *Coverage, allocator: Allocator) void {
        allocator.free(self.changes);
        self.* = undefined;
    }

    pub fn move(self: *Coverage, p: Point) void {
        self.close();
        self.first = p;
        self.last = p;
    }

    pub fn close(self: *Coverage) void {
        self.line(self.first);
    }

    pub fn line(self: *Coverage, to: Point) void {
        const from = self.last;
        self.last = to;
        if (from.y == to.y) return;
        // Downwards adds, upwards takes away.
        const way: f32, const a, const b = if (from.y < to.y) .{ 1, from, to } else .{ -1, to, from };
        const height: f32 = @floatFromInt(self.height);
        const top = @max(a.y, 0);
        const bottom = @min(b.y, height);
        if (!(top < bottom)) return;
        const slope = (b.x - a.x) / (b.y - a.y);
        var y: usize = @intFromFloat(top);
        const end: usize = @min(self.height, @as(usize, @intFromFloat(@ceil(bottom))));
        while (y < end) : (y += 1) {
            const row: f32 = @floatFromInt(y);
            const from_y = @max(row, top);
            const to_y = @min(row + 1, bottom);
            // (From the edge's own beginning each time: a long one keeps its place.)
            self.across(y, a.x + (from_y - a.y) * slope, a.x + (to_y - a.y) * slope, way * (to_y - from_y));
        }
    }

    /// A piece of an edge within row `y`, from `from` to `to` across, which is `high` high.
    fn across(self: *Coverage, y: usize, from: f32, to: f32, whole: f32) void {
        const row = self.changes[y * (self.width + 2) ..][0 .. self.width + 2];
        const most: f32 = @floatFromInt(self.width);
        var left = @min(from, to);
        var right = @max(from, to);
        var high = whole;
        // What is left of the mask has all of the row right of it, and what is right of it nothing.
        if (left >= most) return;
        if (right <= 0) {
            row[0] += high;
            return;
        }
        if (left < 0) {
            const outside = high * -left / (right - left);
            row[0] += outside;
            high -= outside;
            left = 0;
        }
        if (right > most) {
            high *= (most - left) / (right - left);
            right = most;
        }
        const left_whole = @floor(left);
        const first: usize = @intFromFloat(left_whole);
        const last: usize = @intFromFloat(@ceil(right));
        if (last <= first + 1) {
            // In one pixel: what is right of the middle of the piece is inside.
            const middle = (left + right) / 2 - left_whole;
            row[first] += high * (1 - middle);
            row[first + 1] += high * middle;
            return;
        }
        // Over several: of the first and the last one a triangle, and the same more in each between them.
        const each = high / (right - left);
        const in_first = 1 - (left - left_whole);
        const in_last = right - @as(f32, @floatFromInt(last - 1));
        var covered = each * in_first * in_first / 2;
        row[first] += covered;
        for (first + 1..last - 1) |x| {
            const here = each * (in_first + @as(f32, @floatFromInt(x - first - 1)) + 0.5);
            row[x] += here - covered;
            covered = here;
        }
        const here = high - each * in_last * in_last / 2;
        row[last - 1] += here - covered;
        row[last] += high - here;
    }

    /// A curve in as many lines as keep within a tenth of a pixel of it.
    pub fn quad(self: *Coverage, control: Point, to: Point) void {
        const from = self.last;
        const bend = std.math.hypot(from.x - 2 * control.x + to.x, from.y - 2 * control.y + to.y);
        // A piece of a parabola is off its chord by an eighth of its second difference, which goes with the square of how many there are.
        const n: usize = @intFromFloat(std.math.clamp(@ceil(@sqrt(bend * 1.25)), 1, 256));
        for (1..n + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const u = 1 - t;
            self.line(if (i == n) to else .{ .x = u * u * from.x + 2 * u * t * control.x + t * t * to.x, .y = u * u * from.y + 2 * u * t * control.y + t * t * to.y });
        }
    }

    /// The mask, a byte for each pixel, in `out`: `width * height`. The outline is closed.
    pub fn finish(self: *Coverage, out: []u8) void {
        self.close();
        for (0..self.height) |y| {
            var sum: f32 = 0;
            const row = self.changes[y * (self.width + 2) ..];
            for (row[0..self.width], out[y * self.width ..][0..self.width]) |change, *to| {
                sum += change;
                to.* = @intFromFloat(@min(@abs(sum), 1) * 255 + 0.5);
            }
        }
    }
};

const testing = std.testing;

fn maskOf(points: []const Point, comptime width: usize, comptime height: usize) ![width * height]u8 {
    var coverage: Coverage = try .init(testing.allocator, width, height);
    defer coverage.deinit(testing.allocator);
    coverage.move(points[0]);
    for (points[1..]) |p| coverage.line(p);
    var out: [width * height]u8 = undefined;
    coverage.finish(&out);
    return out;
}

test "a box that begins and ends within pixels, and one that reaches out of the mask" {
    const box = try maskOf(&.{ .{ .x = 0.5, .y = 0.25 }, .{ .x = 2.5, .y = 0.25 }, .{ .x = 2.5, .y = 2 }, .{ .x = 0.5, .y = 2 } }, 4, 3);
    try testing.expectEqualSlices(u8, &.{ 96, 191, 96, 0, 128, 255, 128, 0, 0, 0, 0, 0 }, &box);
    const outside = try maskOf(&.{ .{ .x = -5, .y = -5 }, .{ .x = 2, .y = -5 }, .{ .x = 2, .y = 50 }, .{ .x = -5, .y = 50 } }, 3, 2);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 0, 255, 255, 0 }, &outside);
}

test "a triangle: half of every pixel on its long side, and its area in all" {
    const mask = try maskOf(&.{ .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 4 }, .{ .x = 0, .y = 4 } }, 4, 4);
    for (0..4) |y| for (0..4) |x| try testing.expectEqual(@as(u8, if (x < y) 255 else if (x == y) 128 else 0), mask[y * 4 + x]);
}

test "random polygons are as much covered as the plain drawer's" {
    const dl = @import("display_list");
    const plain = @import("plain");
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..200) |_| {
        // (Three corners: the sum is a winding, and is cut off at one all around, not where two parts of a shape that crosses itself lie.)
        var points: [3]Point = undefined;
        for (&points) |*p| p.* = .{ .x = random.float(f32) * 30 - 5, .y = random.float(f32) * 30 - 5 };
        const mask = try maskOf(&points, 20, 20);
        var b: dl.Builder = .init(allocator);
        defer b.deinit();
        try b.beginPath();
        for (points, 0..) |p, i| if (i == 0) try b.moveTo(p.x, p.y) else try b.lineTo(p.x, p.y);
        try b.close();
        try b.add(.fill_path, .{ .path = try b.endPath(), .paint = .of(.black) });
        var owned = try b.finish(.{ .x = 20, .y = 20 });
        defer owned.deinit();
        const picture = try plain.draw(allocator, &owned.list, 20, 20, .{});
        defer allocator.free(picture);
        for (mask, 0..) |covered, i| {
            const theirs = 255 - picture[4 * i];
            if (@max(covered, theirs) - @min(covered, theirs) > 5) {
                std.debug.print("{any} at {d}, {d}: {d}, and {d}\n", .{ points, i % 20, i / 20, covered, theirs });
                return error.TestUnexpectedResult;
            }
        }
    }
}

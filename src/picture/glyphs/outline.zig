//! The outline of a letter: a path as the display list has them, `verbs` and `points` side by side, in the unit that who asked for it named, y down.

const std = @import("std");
const list = @import("display_list");
const Allocator = std.mem.Allocator;

const Point = list.Point;

/// How the letters of a run are other than the font has them (`GlyphRun`).
pub const Look = struct {
    /// By how much of its height a letter leans to the right.
    slant: f32 = 0,
    /// How much bolder it is on each side, in em.
    embolden: f32 = 0,
};

/// From the units of a font to where the letter is drawn: `size` pixels to the em, its origin at `x` and `y`.
pub const Placing = struct {
    scale: f32,
    slant: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,

    pub fn at(self: *const Placing, x: f32, y: f32) Point {
        return .{ .x = self.x + (x + self.slant * y) * self.scale, .y = self.y - y * self.scale };
    }
};

pub const Outline = struct {
    pub const Verb = list.Verb;

    verbs: std.ArrayList(Verb) = .empty,
    points: std.ArrayList(Point) = .empty,

    pub fn deinit(self: *Outline, allocator: Allocator) void {
        self.verbs.deinit(allocator);
        self.points.deinit(allocator);
        self.* = undefined;
    }

    pub fn clear(self: *Outline) void {
        self.verbs.clearRetainingCapacity();
        self.points.clearRetainingCapacity();
    }

    pub fn isEmpty(self: *const Outline) bool {
        return self.verbs.items.len == 0;
    }

    pub fn add(self: *Outline, allocator: Allocator, verb: Verb, points: []const Point) Allocator.Error!void {
        try self.verbs.append(allocator, verb);
        try self.points.appendSlice(allocator, points);
    }

    /// The least and the most of what is in it, the points that curves bend to with it; null for one with nothing in it, or with a number that is none.
    pub fn bounds(self: *const Outline) ?struct { least: Point, most: Point } {
        if (self.points.items.len == 0) return null;
        const inf = std.math.inf(f32);
        var least: Point = .{ .x = inf, .y = inf };
        var most: Point = .{ .x = -inf, .y = -inf };
        for (self.points.items) |p| {
            if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return null;
            least = .{ .x = @min(least.x, p.x), .y = @min(least.y, p.y) };
            most = .{ .x = @max(most.x, p.x), .y = @max(most.y, p.y) };
        }
        return .{ .least = least, .most = most };
    }

    /// Every part of it is `by` wider on each side: each point goes out by that along the middle of the two directions that meet in it, as FreeType's
    /// FT_Outline_EmboldenXY has it (read for the way; no code taken). An inner contour, which runs the other way, gets smaller.
    pub fn embolden(self: *Outline, by: f32) void {
        if (by == 0) return;
        const outward: f32 = if (self.area() < 0) -1 else 1;
        var first: usize = 0;
        var at: usize = 0;
        for (self.verbs.items) |verb| {
            if (verb == .move) first = at;
            at += verb.points();
            if (verb == .close) wider(self.points.items[first..at], by * outward);
        }
    }

    fn wider(points: []Point, by: f32) void {
        // (The end of a contour is often its beginning said again.)
        var count = points.len;
        while (count > 1 and same(points[count - 1], points[0])) count -= 1;
        if (count < 3) return;
        const contour = points[0..count];
        const began = contour[0];
        var before = contour[count - 1];
        for (contour, 0..) |*p, i| {
            const own = p.*;
            var j = i + 1;
            const after = while (j < count) : (j += 1) {
                if (!same(contour[j], own)) break contour[j];
            } else began;
            const in = direction(before, own);
            const out = direction(own, after);
            before = own;
            // How far out along the middle of the two, that each side is moved by `by`; and no farther than twice that where they meet in a point.
            const turn = 1 + in.x * out.x + in.y * out.y;
            const far = by / @max(turn, 0.5);
            p.* = .{ .x = own.x + (in.y + out.y) * far, .y = own.y - (in.x + out.x) * far };
        }
        for (points[count..]) |*p| p.* = contour[0];
    }

    fn same(a: Point, b: Point) bool {
        return a.x == b.x and a.y == b.y;
    }

    fn direction(a: Point, b: Point) Point {
        const x = b.x - a.x;
        const y = b.y - a.y;
        const length = @sqrt(x * x + y * y);
        return if (length > 0) .{ .x = x / length, .y = y / length } else .{};
    }

    /// Twice the area of the polygon of its points, with the sign that says which way round it goes.
    fn area(self: *const Outline) f32 {
        var sum: f32 = 0;
        var first: usize = 0;
        var at: usize = 0;
        for (self.verbs.items) |verb| {
            if (verb == .move) first = at;
            at += verb.points();
            if (verb != .close or at == first) continue;
            const contour = self.points.items[first..at];
            var before = contour[contour.len - 1];
            for (contour) |p| {
                sum += before.x * p.y - p.x * before.y;
                before = p;
            }
        }
        return sum;
    }
};

test "an outline is as much wider on each side, and a hole in it smaller" {
    const testing = std.testing;
    var outline: Outline = .{};
    defer outline.deinit(testing.allocator);
    // A square of 10 with a hole of 4 that goes the other way.
    for ([_][4]Point{ .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } }, .{ .{ .x = 3, .y = 3 }, .{ .x = 3, .y = 7 }, .{ .x = 7, .y = 7 }, .{ .x = 7, .y = 3 } } }) |square| {
        try outline.add(testing.allocator, .move, square[0..1]);
        for (square[1..]) |p| try outline.add(testing.allocator, .line, &.{p});
        try outline.add(testing.allocator, .close, &.{});
    }
    outline.embolden(1);
    try testing.expectEqualSlices(Point, &.{ .{ .x = -1, .y = -1 }, .{ .x = 11, .y = -1 }, .{ .x = 11, .y = 11 }, .{ .x = -1, .y = 11 }, .{ .x = 4, .y = 4 }, .{ .x = 4, .y = 6 }, .{ .x = 6, .y = 6 }, .{ .x = 6, .y = 4 } }, outline.points.items);
}

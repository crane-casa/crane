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

    /// `bounds` without the points that a curve only bends to: as far as the curves themselves go.
    pub fn extent(self: *const Outline) ?Extent {
        // (Nearly every outline has its extremes where a curve ends.)
        const outer = self.bounds() orelse return null;
        var own: Extent = .{ .least = outer.most, .most = outer.least };
        var at: usize = 0;
        var here: Point = .{};
        for (self.verbs.items) |verb| {
            const points = self.points.items[at..][0..verb.points()];
            at += points.len;
            if (points.len == 0) continue;
            const end = points[points.len - 1];
            own.take(end);
            if (verb == .quad or verb == .cubic) inline for (.{ "x", "y" }) |axis| {
                const last = @field(points[points.len - 2], axis);
                takeTurns(verb, .{ @field(here, axis), @field(points[0], axis), last, @field(end, axis) }, &@field(own.least, axis), &@field(own.most, axis));
            };
            here = end;
        }
        return own;
    }

    pub const Extent = struct {
        least: Point,
        most: Point,

        fn take(self: *Extent, p: Point) void {
            self.least = .{ .x = @min(self.least.x, p.x), .y = @min(self.least.y, p.y) };
            self.most = .{ .x = @max(self.most.x, p.x), .y = @max(self.most.y, p.y) };
        }
    };

    /// The least and the most of a curve in one direction, between its ends. (A `quad` has one point that it bends to.)
    fn takeTurns(verb: Verb, p: [4]f32, least: *f32, most: *f32) void {
        const low, const high = .{ @min(p[0], p[3]), @max(p[0], p[3]) };
        if (@min(p[1], p[2]) >= low and @max(p[1], p[2]) <= high) return;
        var turns: [2]f32 = undefined;
        const count = if (verb == .quad) turnOfQuad(p[0], p[1], p[3], &turns) else turnsOfCubic(p[0], p[1], p[2], p[3], &turns);
        for (turns[0..count]) |t| {
            if (!(t > 0 and t < 1)) continue;
            const u = 1 - t;
            const to = if (verb == .quad) u * u * p[0] + 2 * u * t * p[1] + t * t * p[3] else u * u * u * p[0] + 3 * u * u * t * p[1] + 3 * u * t * t * p[2] + t * t * t * p[3];
            least.* = @min(least.*, to);
            most.* = @max(most.*, to);
        }
    }

    /// Where a curve turns back in one direction: how many times, and where in `turns`.
    fn turnOfQuad(a: f32, b: f32, c: f32, turns: *[2]f32) usize {
        turns[0] = (a - b) / (a - 2 * b + c);
        return 1;
    }

    fn turnsOfCubic(a: f32, b: f32, c: f32, d: f32, turns: *[2]f32) usize {
        // The derivative over three, as `p t² + 2 q t + r`.
        const p = d - a + 3 * (b - c);
        const q = a - 2 * b + c;
        const r = b - a;
        if (p == 0) {
            turns[0] = -r / (2 * q);
            return 1;
        }
        const under = q * q - p * r;
        if (!(under >= 0)) return 0;
        turns.* = .{ (-q + @sqrt(under)) / p, (-q - @sqrt(under)) / p };
        return 2;
    }

    /// The rectangle that it is and nothing else, with sides across and down. Null for any other.
    pub fn box(self: *const Outline) ?list.Rect {
        const points = self.points.items;
        if (points.len < 4 or points.len > 5) return null;
        for (self.verbs.items, 0..) |verb, i| switch (verb) {
            .move => if (i != 0) return null,
            .line => {},
            .close => if (i + 1 != self.verbs.items.len) return null,
            else => return null,
        };
        if (points.len == 5 and !std.meta.eql(points[0], points[4])) return null;
        const own = self.bounds() orelse return null;
        if (own.least.x == own.most.x or own.least.y == own.most.y) return null;
        for (points[0..4], 0..) |p, i| {
            if ((p.x != own.least.x and p.x != own.most.x) or (p.y != own.least.y and p.y != own.most.y)) return null;
            // (From each corner to the next one along a side, and not across.)
            const next = points[(i + 1) % 4];
            if ((p.x == next.x) == (p.y == next.y)) return null;
        }
        return .of(own.least.x, own.least.y, own.most.x - own.least.x, own.most.y - own.least.y);
    }

    /// From where to where it reaches across between `top` and `bottom`, curves taken as eight lines each; null where it is not there at all.
    pub fn between(self: *const Outline, top: f32, bottom: f32) ?[2]f32 {
        var found: [2]f32 = .{ std.math.inf(f32), -std.math.inf(f32) };
        var at: usize = 0;
        var here: Point = .{};
        var began: Point = .{};
        for (self.verbs.items) |verb| {
            const own = self.points.items[at..][0..verb.points()];
            at += own.len;
            switch (verb) {
                .move => {
                    here = own[0];
                    began = here;
                    continue;
                },
                .line => lineWithin(here, own[0], top, bottom, &found),
                .quad, .cubic => {
                    var before = here;
                    for (1..9) |i| {
                        const t = @as(f32, @floatFromInt(i)) / 8;
                        const u = 1 - t;
                        const to: Point = if (verb == .quad) .{
                            .x = u * u * here.x + 2 * u * t * own[0].x + t * t * own[1].x,
                            .y = u * u * here.y + 2 * u * t * own[0].y + t * t * own[1].y,
                        } else .{
                            .x = u * u * u * here.x + 3 * u * u * t * own[0].x + 3 * u * t * t * own[1].x + t * t * t * own[2].x,
                            .y = u * u * u * here.y + 3 * u * u * t * own[0].y + 3 * u * t * t * own[1].y + t * t * t * own[2].y,
                        };
                        lineWithin(before, to, top, bottom, &found);
                        before = to;
                    }
                },
                .close => {
                    lineWithin(here, began, top, bottom, &found);
                    here = began;
                    continue;
                },
                _ => continue,
            }
            here = own[own.len - 1];
        }
        return if (found[0] > found[1]) null else found;
    }

    fn lineWithin(a: Point, b: Point, top: f32, bottom: f32, found: *[2]f32) void {
        if (@max(a.y, b.y) <= top or @min(a.y, b.y) >= bottom) return;
        for ([_]f32{ std.math.clamp(a.y, top, bottom), std.math.clamp(b.y, top, bottom) }) |y| {
            const x = if (a.y == b.y) a.x else a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y);
            found.* = .{ @min(found[0], x), @max(found[1], x) };
        }
        if (a.y == b.y) found.* = .{ @min(found[0], b.x), @max(found[1], b.x) };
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

test "an outline that is a box says which" {
    const testing = std.testing;
    var outline: Outline = .{};
    defer outline.deinit(testing.allocator);
    const Case = struct { []const Point, ?list.Rect };
    const cases = [_]Case{
        .{ &.{ .{ .x = 0, .y = -8 }, .{ .x = 10, .y = -8 }, .{ .x = 10, .y = 2 }, .{ .x = 0, .y = 2 } }, .of(0, -8, 10, 10) },
        // The other way round, and back to where it began.
        .{ &.{ .{ .x = 1, .y = 2 }, .{ .x = 10, .y = 2 }, .{ .x = 10, .y = -8 }, .{ .x = 1, .y = -8 }, .{ .x = 1, .y = 2 } }, .of(1, -8, 9, 10) },
        // One that leans, one whose sides cross, one of five corners, and a line.
        .{ &.{ .{ .x = 2, .y = -8 }, .{ .x = 12, .y = -8 }, .{ .x = 10, .y = 2 }, .{ .x = 0, .y = 2 } }, null },
        .{ &.{ .{ .x = 0, .y = -8 }, .{ .x = 10, .y = 2 }, .{ .x = 10, .y = -8 }, .{ .x = 0, .y = 2 } }, null },
        .{ &.{ .{ .x = 0, .y = -8 }, .{ .x = 10, .y = -8 }, .{ .x = 10, .y = 2 }, .{ .x = 5, .y = 2 }, .{ .x = 0, .y = 2 } }, null },
        .{ &.{ .{ .x = 0, .y = 2 }, .{ .x = 10, .y = 2 }, .{ .x = 10, .y = 2 }, .{ .x = 0, .y = 2 } }, null },
    };
    for (&cases) |*case| {
        outline.clear();
        try outline.add(testing.allocator, .move, case[0][0..1]);
        for (case[0][1..]) |p| try outline.add(testing.allocator, .line, &.{p});
        try outline.add(testing.allocator, .close, &.{});
        try testing.expectEqualDeep(case[1], outline.box());
    }
}

test "where an outline is between two heights" {
    const testing = std.testing;
    var outline: Outline = .{};
    defer outline.deinit(testing.allocator);
    // A triangle that stands on its point, and an arch beside it.
    try outline.add(testing.allocator, .move, &.{.{ .x = 0, .y = 0 }});
    for ([_]Point{ .{ .x = 10, .y = 0 }, .{ .x = 5, .y = 10 } }) |p| try outline.add(testing.allocator, .line, &.{p});
    try outline.add(testing.allocator, .close, &.{});
    try testing.expectEqual([2]f32{ 1, 9 }, outline.between(2, 4).?);
    try testing.expectEqual([2]f32{ 0, 10 }, outline.between(-5, 4).?);
    try testing.expectEqual(null, outline.between(10, 12));
    try testing.expectEqual(null, outline.between(-3, 0));
    outline.clear();
    try outline.add(testing.allocator, .move, &.{.{ .x = 20, .y = 0 }});
    try outline.add(testing.allocator, .quad, &.{ .{ .x = 24, .y = 8 }, .{ .x = 28, .y = 0 } });
    try outline.add(testing.allocator, .close, &.{});
    // (It is no higher than halfway to the point that it bends to.)
    try testing.expectEqual(null, outline.between(4, 9));
    const top = outline.between(3, 9).?;
    try testing.expectApproxEqAbs(22, top[0], 0.1);
    try testing.expectApproxEqAbs(26, top[1], 0.1);
}

test "an outline's extent is where its curves go, not where they bend to" {
    const allocator = std.testing.allocator;
    var outline: Outline = .{};
    defer outline.deinit(allocator);
    try std.testing.expectEqual(null, outline.extent());
    try outline.add(allocator, .move, &.{.{ .x = 0, .y = 0 }});
    try outline.add(allocator, .quad, &.{ .{ .x = 5, .y = 8 }, .{ .x = 10, .y = 0 } });
    try outline.add(allocator, .cubic, &.{ .{ .x = 14, .y = -4 }, .{ .x = 14, .y = -8 }, .{ .x = 10, .y = -12 } });
    try outline.add(allocator, .line, &.{.{ .x = -1, .y = -3 }});
    try outline.add(allocator, .close, &.{});
    const of = outline.extent().?;
    try std.testing.expectEqual(Point{ .x = -1, .y = -12 }, of.least);
    // Half of the way to the point it bends to, and three quarters.
    try std.testing.expectEqual(Point{ .x = 13, .y = 4 }, of.most);
}

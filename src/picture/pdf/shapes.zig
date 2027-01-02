//! Rectangles, round corners and paths as PDF's own drawing has them (8.5.2), each point where the list's matrix puts it on the paper; and what is on whole pixels.

const std = @import("std");
const dl = @import("display_list");
const Text = @import("file.zig").Text;
const Allocator = std.mem.Allocator;

pub const Point = struct { x: f64, y: f64 };

/// `dl.Matrix` in more digits.
pub const Matrix = struct {
    a: f64 = 1,
    b: f64 = 0,
    c: f64 = 0,
    d: f64 = 1,
    e: f64 = 0,
    f: f64 = 0,

    pub const identity: Matrix = .{};

    pub fn of(m: *const dl.Matrix) Matrix {
        return .{ .a = m.a, .b = m.b, .c = m.c, .d = m.d, .e = m.e, .f = m.f };
    }

    /// The one that does `inner` first and then `self`.
    pub fn multiply(self: Matrix, inner: Matrix) Matrix {
        return .{
            .a = self.a * inner.a + self.c * inner.b,
            .b = self.b * inner.a + self.d * inner.b,
            .c = self.a * inner.c + self.c * inner.d,
            .d = self.b * inner.c + self.d * inner.d,
            .e = self.a * inner.e + self.c * inner.f + self.e,
            .f = self.b * inner.e + self.d * inner.f + self.f,
        };
    }

    pub fn apply(self: Matrix, x: f64, y: f64) Point {
        return .{ .x = self.a * x + self.c * y + self.e, .y = self.b * x + self.d * y + self.f };
    }

    pub fn determinant(self: Matrix) f64 {
        return self.a * self.d - self.b * self.c;
    }

    /// Null for one that leaves nothing to be seen.
    pub fn inverse(self: Matrix) ?Matrix {
        const by = self.determinant();
        if (by == 0 or !std.math.isFinite(1 / by) or !std.math.isFinite(self.e) or !std.math.isFinite(self.f)) return null;
        return .{ .a = self.d / by, .b = -self.b / by, .c = -self.c / by, .d = self.a / by, .e = (self.c * self.f - self.d * self.e) / by, .f = (self.b * self.e - self.a * self.f) / by };
    }

    pub fn keepsRectangles(self: Matrix) bool {
        return (self.b == 0 and self.c == 0) or (self.a == 0 and self.d == 0);
    }

    /// How many times larger, where it is the same in every direction; else null.
    pub fn evenScale(self: Matrix) ?f64 {
        const across = std.math.hypot(self.a, self.b);
        const down = std.math.hypot(self.c, self.d);
        const near = 1e-5 * @max(across, down);
        return if (@abs(across - down) <= near and @abs(self.a * self.c + self.b * self.d) <= near * across) across else null;
    }

    /// The six numbers, with a space after each.
    pub fn write(self: Matrix, out: *Text) Allocator.Error!void {
        for ([_]f64{ self.a, self.b, self.c, self.d }) |n| try out.factor(n);
        try out.point(self.e, self.f);
    }
};

/// From where to where something is, on the paper.
pub const Box = struct {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,

    pub const nothing: Box = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };

    /// Around a rectangle as the matrix has it.
    pub fn around(m: Matrix, rect: dl.Rect) Box {
        var out: Box = .{ .left = std.math.inf(f64), .top = std.math.inf(f64), .right = -std.math.inf(f64), .bottom = -std.math.inf(f64) };
        for ([_]f64{ rect.x, @as(f64, rect.x) + rect.width }) |x| for ([_]f64{ rect.y, @as(f64, rect.y) + rect.height }) |y| out.take(m.apply(x, y));
        return out;
    }

    pub fn take(self: *Box, p: Point) void {
        self.* = .{ .left = @min(self.left, p.x), .top = @min(self.top, p.y), .right = @max(self.right, p.x), .bottom = @max(self.bottom, p.y) };
    }

    pub fn takeBox(self: *Box, other: Box) void {
        self.take(.{ .x = other.left, .y = other.top });
        self.take(.{ .x = other.right, .y = other.bottom });
    }

    pub fn with(self: Box, other: Box) Box {
        const out: Box = .{ .left = @max(self.left, other.left), .top = @max(self.top, other.top), .right = @min(self.right, other.right), .bottom = @min(self.bottom, other.bottom) };
        return if (out.isEmpty()) nothing else out;
    }

    pub fn larger(self: Box, by: f64) Box {
        return .{ .left = self.left - by, .top = self.top - by, .right = self.right + by, .bottom = self.bottom + by };
    }

    /// (One with a number that is none is empty too.)
    pub fn isEmpty(self: Box) bool {
        return !(self.right > self.left and self.bottom > self.top);
    }

    pub fn meets(self: Box, other: Box) bool {
        return !self.with(other).isEmpty();
    }

    pub fn has(self: Box, other: Box) bool {
        return other.left >= self.left and other.top >= self.top and other.right <= self.right and other.bottom <= self.bottom;
    }

    pub fn width(self: Box) f64 {
        return self.right - self.left;
    }

    pub fn height(self: Box) f64 {
        return self.bottom - self.top;
    }

    /// As a path.
    pub fn write(self: Box, out: *Text) Allocator.Error!void {
        try out.point(self.left, self.top);
        try out.point(self.width(), self.height());
        try out.add("re\n");
    }

    /// `[left top right bottom]`
    pub fn array(self: Box, out: *Text) Allocator.Error!void {
        try out.add("[");
        try out.point(self.left, self.top);
        try out.point(self.right, self.bottom);
        out.bytes.items[out.bytes.items.len - 1] = ']';
    }
};

/// The whole pixels of a paper that has `grid` of them to a CSS pixel.
pub const Grid = struct {
    per: f64,

    pub fn near(self: Grid, at: f64) f64 {
        return @floor(at * self.per + 0.5) / self.per;
    }

    /// Two sides, and a pixel between them where there is more than a sixteenth of one.
    fn sides(self: Grid, from: f64, to: f64) [2]f64 {
        const first = self.near(from);
        const last = self.near(to);
        return .{ first, if (last == first and (to - from) * self.per > 1.0 / 16.0) first + 1 / self.per else last };
    }

    /// Where a box is that has whole pixels. Of a matrix that keeps rectangles.
    pub fn box(self: Grid, m: Matrix, rect: dl.Rect) Box {
        const is = Box.around(m, rect);
        const x = self.sides(is.left, is.right);
        const y = self.sides(is.top, is.bottom);
        return .{ .left = x[0], .top = y[0], .right = x[1], .bottom = y[1] };
    }
};

/// How far beyond what is seen a turned shape goes in a file.
const beyond = 1000;

/// A rectangle as a path, where `seen` is all that is seen: `shape`, but that a turned one goes only so far beyond that. Some readers put a line that begins a million pixels away beside its place
/// (those that draw with Cairo; GitHub #2647). Answers where it is.
pub fn rectangle(out: *Text, grid: Grid, m: Matrix, rect: dl.Rect, edges: dl.Edges, seen: Box) Allocator.Error!Box {
    const room = seen.larger(beyond);
    const is: Box = .around(m, rect);
    if (m.keepsRectangles() or room.has(is) or !std.math.isFinite(is.width() + is.height())) return shape(out, grid, m, &.{ .rect = rect }, edges);
    const right = @as(f64, rect.x) + rect.width;
    const bottom = @as(f64, rect.y) + rect.height;
    // (Each of the four sides of the room makes one corner more at the most; and were it half as many more, by what rounding does to a thin one, there would be nineteen.)
    var some: [2][32]Point = undefined;
    some[0][0..4].* = .{ m.apply(rect.x, rect.y), m.apply(right, rect.y), m.apply(right, bottom), m.apply(rect.x, bottom) };
    var count: usize = 4;
    for ([4]Point{ .{ .x = 1, .y = 0 }, .{ .x = -1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 0, .y = -1 } }, [4]f64{ room.left, -room.right, room.top, -room.bottom }, 0..) |side, least, n| {
        const from, const to = .{ some[n % 2][0..count], &some[1 - n % 2] };
        count = 0;
        for (from, 0..) |p, k| {
            const next = from[(k + 1) % from.len];
            const here = p.x * side.x + p.y * side.y - least;
            const there = next.x * side.x + next.y * side.y - least;
            if (here >= 0) {
                to[count] = p;
                count += 1;
            }
            if ((here >= 0) == (there >= 0)) continue;
            const part = here / (here - there);
            to[count] = .{ .x = p.x + part * (next.x - p.x), .y = p.y + part * (next.y - p.y) };
            count += 1;
        }
    }
    if (count < 3) return .nothing;
    for (some[0][0..count], 0..) |p, k| {
        try out.point(p.x, p.y);
        try out.add(if (k == 0) "m\n" else "l\n");
    }
    try out.add("h\n");
    return is;
}

/// A rectangle, which may have round corners, as a path. Answers where it is.
pub fn shape(out: *Text, grid: Grid, m: Matrix, of: *const dl.RoundRect, edges: dl.Edges) Allocator.Error!Box {
    const r = of.rect;
    if (!m.keepsRectangles()) {
        if (of.isRound()) try corners(out, m, .{ .left = r.x, .top = r.y, .right = @as(f64, r.x) + r.width, .bottom = @as(f64, r.y) + r.height }, &of.radii) else {
            const right = @as(f64, r.x) + r.width;
            const bottom = @as(f64, r.y) + r.height;
            for ([_]Point{ m.apply(r.x, r.y), m.apply(right, r.y), m.apply(right, bottom), m.apply(r.x, bottom) }, 0..) |p, i| {
                try out.point(p.x, p.y);
                try out.add(if (i == 0) "m\n" else "l\n");
            }
            try out.add("h\n");
        }
        return .around(m, r);
    }
    const is: Box = if (edges == .exact) .around(m, r) else grid.box(m, r);
    if (!of.isRound() or is.isEmpty()) {
        if (is.isEmpty()) return .nothing;
        try is.write(out);
        return is;
    }
    // The same corners on the box as it now is, seen back through the matrix, whose scale the radii have.
    const back = m.inverse() orelse return .nothing;
    var own: Box = .{ .left = std.math.inf(f64), .top = std.math.inf(f64), .right = -std.math.inf(f64), .bottom = -std.math.inf(f64) };
    own.take(back.apply(is.left, is.top));
    own.take(back.apply(is.right, is.bottom));
    try corners(out, m, own, &of.radii);
    return is;
}

/// What is between two of them, to be filled by the even-odd rule: borders of one colour. Where the box has none on one of its sides, two lines would run there one on the other, for which some readers
/// show a hair: the others are a rectangle each then.
pub fn ring(out: *Text, grid: Grid, m: Matrix, outer: *const dl.RoundRect, inner: *const dl.RoundRect) Allocator.Error!Box {
    if (m.keepsRectangles() and !outer.isRound() and !inner.isRound()) {
        const all = grid.box(m, outer.rect);
        const hole = grid.box(m, inner.rect);
        if (!hole.isEmpty() and all.has(hole) and (hole.left == all.left or hole.top == all.top or hole.right == all.right or hole.bottom == all.bottom)) {
            const sides = [4]Box{
                .{ .left = all.left, .top = all.top, .right = all.right, .bottom = hole.top },
                .{ .left = hole.right, .top = hole.top, .right = all.right, .bottom = hole.bottom },
                .{ .left = all.left, .top = hole.bottom, .right = all.right, .bottom = all.bottom },
                .{ .left = all.left, .top = hole.top, .right = hole.left, .bottom = hole.bottom },
            };
            for (&sides) |*side| if (!side.isEmpty()) try side.write(out);
            return all;
        }
    }
    const is = try shape(out, grid, m, outer, .snapped);
    _ = try shape(out, grid, m, inner, .snapped);
    return is;
}

/// How far from its ends the points are that a quarter of a circle bends to, as a cubic curve.
const bend = 0.5522847498;

fn corners(out: *Text, m: Matrix, is: Box, radii: *const [4]dl.Point) Allocator.Error!void {
    // With the clock, from the end of the top left corner on. Each corner: the point that it would have, and the ways to it and from it.
    const Corner = struct { at: Point, in: Point, on: Point };
    const all = [4]Corner{
        .{ .at = .{ .x = is.right, .y = is.top }, .in = .{ .x = 1, .y = 0 }, .on = .{ .x = 0, .y = 1 } },
        .{ .at = .{ .x = is.right, .y = is.bottom }, .in = .{ .x = 0, .y = 1 }, .on = .{ .x = -1, .y = 0 } },
        .{ .at = .{ .x = is.left, .y = is.bottom }, .in = .{ .x = -1, .y = 0 }, .on = .{ .x = 0, .y = -1 } },
        .{ .at = .{ .x = is.left, .y = is.top }, .in = .{ .x = 0, .y = -1 }, .on = .{ .x = 1, .y = 0 } },
    };
    const own = [4]dl.Point{ radii[1], radii[2], radii[3], radii[0] };
    const first = own[3];
    const start = if (first.x > 0 and first.y > 0) m.apply(is.left + first.x, is.top) else m.apply(is.left, is.top);
    try out.point(start.x, start.y);
    try out.add("m\n");
    for (all, own) |corner, radius| {
        const r: Point = if (radius.x > 0 and radius.y > 0) .{ .x = radius.x, .y = radius.y } else .{ .x = 0, .y = 0 };
        const from: Point = .{ .x = corner.at.x - corner.in.x * r.x, .y = corner.at.y - corner.in.y * r.y };
        const p = m.apply(from.x, from.y);
        try out.point(p.x, p.y);
        try out.add("l\n");
        if (r.x == 0) continue;
        const to: Point = .{ .x = corner.at.x + corner.on.x * r.x, .y = corner.at.y + corner.on.y * r.y };
        const a = m.apply(from.x + corner.in.x * r.x * bend, from.y + corner.in.y * r.y * bend);
        const b = m.apply(to.x - corner.on.x * r.x * bend, to.y - corner.on.y * r.y * bend);
        const q = m.apply(to.x, to.y);
        try out.point(a.x, a.y);
        try out.point(b.x, b.y);
        try out.point(q.x, q.y);
        try out.add("c\n");
    }
    try out.add("h\n");
}

/// A path of the list. Answers where it and the points that it bends to are.
pub fn path(out: *Text, m: Matrix, verbs: []const dl.Verb, points: []const dl.Point) Allocator.Error!Box {
    var is: Box = .{ .left = std.math.inf(f64), .top = std.math.inf(f64), .right = -std.math.inf(f64), .bottom = -std.math.inf(f64) };
    var rest = points;
    var now: Point = .{ .x = 0, .y = 0 };
    var began = now;
    for (verbs) |verb| {
        const own = rest[0..verb.points()];
        rest = rest[own.len..];
        var at: [3]Point = undefined;
        for (own, at[0..own.len]) |p, *to| {
            to.* = m.apply(p.x, p.y);
            is.take(to.*);
        }
        switch (verb) {
            .move, .line => {
                try out.point(at[0].x, at[0].y);
                try out.add(if (verb == .move) "m\n" else "l\n");
                now = at[0];
                if (verb == .move) began = now;
            },
            // (PDF bends to two points alone.)
            .quad => {
                try out.point(now.x + (at[0].x - now.x) * 2 / 3, now.y + (at[0].y - now.y) * 2 / 3);
                try out.point(at[1].x + (at[0].x - at[1].x) * 2 / 3, at[1].y + (at[0].y - at[1].y) * 2 / 3);
                try out.point(at[1].x, at[1].y);
                try out.add("c\n");
                now = at[1];
            },
            .cubic => {
                for (at) |p| try out.point(p.x, p.y);
                try out.add("c\n");
                now = at[2];
            },
            .close => {
                try out.add("h\n");
                now = began;
            },
            _ => {},
        }
    }
    return if (is.left > is.right) .nothing else is;
}

const testing = std.testing;

test "boxes are on whole pixels, and those that touch still do" {
    var out: Text = .init(testing.allocator);
    defer out.deinit();
    const grid: Grid = .{ .per = 1 };
    _ = try shape(&out, grid, .identity, &.{ .rect = .of(110.375, 20, 10.125, 10) }, .snapped);
    _ = try shape(&out, grid, .identity, &.{ .rect = .of(120.5, 20, 10.125, 10) }, .snapped);
    _ = try shape(&out, grid, .identity, &.{ .rect = .of(140, 60.25, 40, 0.125) }, .snapped);
    _ = try shape(&out, grid, .identity, &.{ .rect = .of(140, 70.25, 40, 0.2) }, .exact);
    try testing.expectEqualStrings("110 20 11 10 re\n121 20 10 10 re\n140 60 40 1 re\n140 70.25 40 0.2 re\n", out.bytes.items);
    out.clear();
    _ = try shape(&out, .{ .per = 4 }, .identity, &.{ .rect = .of(110.375, 20, 10.125, 10) }, .snapped);
    try testing.expectEqualStrings("110.5 20 10 10 re\n", out.bytes.items);
}

test "borders are a ring, and a rectangle each where the box has none on one side" {
    var out: Text = .init(testing.allocator);
    defer out.deinit();
    const grid: Grid = .{ .per = 1 };
    _ = try ring(&out, grid, .identity, &.{ .rect = .of(10, 20, 100, 50) }, &.{ .rect = .of(11, 21, 98, 48) });
    try testing.expectEqualStrings("10 20 100 50 re\n11 21 98 48 re\n", out.bytes.items);
    out.clear();
    _ = try ring(&out, grid, .identity, &.{ .rect = .of(10, 20, 100, 50) }, &.{ .rect = .of(15, 20, 95, 50) });
    try testing.expectEqualStrings("10 20 5 50 re\n", out.bytes.items);
    out.clear();
    _ = try ring(&out, grid, .identity, &.{ .rect = .of(10, 20, 100, 50) }, &.{ .rect = .of(15, 22, 95, 47) });
    try testing.expectEqualStrings("10 20 100 2 re\n10 69 100 1 re\n10 22 5 47 re\n", out.bytes.items);
}

test "a matrix and its inverse" {
    const m: Matrix = .{ .a = 2, .b = 1, .c = -1, .d = 3, .e = 5, .f = -7 };
    const p = m.inverse().?.apply(m.apply(3, 4).x, m.apply(3, 4).y);
    try testing.expectApproxEqAbs(3, p.x, 1e-12);
    try testing.expectApproxEqAbs(4, p.y, 1e-12);
    try testing.expectEqual(null, (Matrix{ .a = 0, .d = 0 }).inverse());
    try testing.expectApproxEqAbs(@sqrt(2.0), (Matrix{ .a = 1, .b = 1, .c = -1, .d = 1 }).evenScale().?, 1e-12);
    try testing.expectEqual(null, (Matrix{ .a = 1, .d = 2 }).evenScale());
}

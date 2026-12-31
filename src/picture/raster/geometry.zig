//! Points, matrices and whole pixels, as the raster counts with them: `f64`, so that a page a million pixels long has its edges where they are.

const std = @import("std");
const dl = @import("display_list");

/// How long a way is. (`std.math.hypot` keeps it from overflowing, with a software `fma` on most processors that this is made for: no way here is that long.)
pub fn long(x: f64, y: f64) f64 {
    return @sqrt(x * x + y * y);
}

/// The next whole number up, of one that is not less than 0 and far from the largest. (`@ceil` is a call where the processor may have no instruction for it.)
pub fn up(x: f64) usize {
    const under: usize = @intFromFloat(x);
    return under + @intFromBool(@as(f64, @floatFromInt(under)) < x);
}

pub const P = struct {
    x: f64 = 0,
    y: f64 = 0,

    pub fn of(p: dl.Point) P {
        return .{ .x = p.x, .y = p.y };
    }

    pub fn eql(a: P, b: P) bool {
        return a.x == b.x and a.y == b.y;
    }
};

/// Nine numbers, row by row, for x, y and 1; the third of the answer divides the others.
pub const Matrix = struct {
    m: [9]f64,

    pub const identity: Matrix = .{ .m = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 } };

    pub fn of(m: dl.Matrix) Matrix {
        return .{ .m = .{ m.a, m.c, m.e, m.b, m.d, m.f, 0, 0, 1 } };
    }

    pub fn projection(p: *const dl.Projection) Matrix {
        var out: Matrix = undefined;
        for (&out.m, p.m) |*to, n| to.* = n;
        return out;
    }

    /// The one that does `inner` first and then `self`.
    pub fn multiply(self: *const Matrix, inner: *const Matrix) Matrix {
        const a = &self.m;
        const b = &inner.m;
        var out: Matrix = undefined;
        inline for (0..3) |row| inline for (0..3) |column| {
            out.m[3 * row + column] = a[3 * row] * b[column] + a[3 * row + 1] * b[3 + column] + a[3 * row + 2] * b[6 + column];
        };
        return out;
    }

    pub fn moved(self: *const Matrix, x: f64, y: f64) Matrix {
        return self.multiply(&.{ .m = .{ 1, 0, x, 0, 1, y, 0, 0, 1 } });
    }

    pub fn inverse(self: *const Matrix) ?Matrix {
        const m = &self.m;
        const determinant = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);
        if (determinant == 0 or !std.math.isFinite(determinant)) return null;
        var out: Matrix = .{ .m = .{
            m[4] * m[8] - m[5] * m[7], m[2] * m[7] - m[1] * m[8], m[1] * m[5] - m[2] * m[4],
            m[5] * m[6] - m[3] * m[8], m[0] * m[8] - m[2] * m[6], m[2] * m[3] - m[0] * m[5],
            m[3] * m[7] - m[4] * m[6], m[1] * m[6] - m[0] * m[7], m[0] * m[4] - m[1] * m[3],
        } };
        for (&out.m) |*n| {
            n.* /= determinant;
            if (!std.math.isFinite(n.*)) return null;
        }
        return out;
    }

    pub fn isAffine(self: *const Matrix) bool {
        return self.m[6] == 0 and self.m[7] == 0 and self.m[8] == 1;
    }

    /// Whether a rectangle is one still, with sides across and down.
    pub fn keepsRectangles(self: *const Matrix) bool {
        const m = &self.m;
        return self.isAffine() and ((m[1] == 0 and m[3] == 0) or (m[0] == 0 and m[4] == 0));
    }

    /// Whether it does no more than move, and make larger or smaller without turning anything over.
    pub fn isUpright(self: *const Matrix) bool {
        const m = &self.m;
        return self.isAffine() and m[1] == 0 and m[3] == 0 and m[0] > 0 and m[4] > 0;
    }

    pub fn depthOf(self: *const Matrix, p: P) f64 {
        return self.m[6] * p.x + self.m[7] * p.y + self.m[8];
    }

    pub fn apply(self: *const Matrix, p: P) P {
        const m = &self.m;
        const x = m[0] * p.x + m[1] * p.y + m[2];
        const y = m[3] * p.x + m[4] * p.y + m[5];
        if (self.isAffine()) return .{ .x = x, .y = y };
        const w = self.depthOf(p);
        return .{ .x = x / w, .y = y / w };
    }

    /// What it does near `p`, without the depth: a step from there goes so. (Of one without a depth that is the same everywhere.)
    pub fn near(self: *const Matrix, p: P) Matrix {
        const m = &self.m;
        const w = self.depthOf(p);
        if (self.isAffine() or !(w > nearest)) return self.*;
        const at = self.apply(p);
        return .{ .m = .{ (m[0] - at.x * m[6]) / w, (m[1] - at.x * m[7]) / w, 0, (m[3] - at.y * m[6]) / w, (m[4] - at.y * m[7]) / w, 0, 0, 0, 1 } };
    }

    /// How long a step of 1 across and one down are. (Of one with a depth: ask what it is `near` somewhere.)
    pub fn scales(self: *const Matrix) P {
        const m = &self.m;
        return .{ .x = long(m[0], m[3]), .y = long(m[1], m[4]) };
    }
};

/// Whole pixels: from `left` to before `right`, from `top` to before `bottom`. One whose end is not after its beginning has none.
pub const Box = struct {
    left: i32 = 0,
    top: i32 = 0,
    right: i32 = 0,
    bottom: i32 = 0,

    /// Farther than that is nothing drawn: the numbers stay good to count with.
    pub const most = 1 << 28;

    pub fn width(self: Box) usize {
        return if (self.right > self.left) @intCast(self.right - self.left) else 0;
    }

    pub fn height(self: Box) usize {
        return if (self.bottom > self.top) @intCast(self.bottom - self.top) else 0;
    }

    pub fn isEmpty(self: Box) bool {
        return self.right <= self.left or self.bottom <= self.top;
    }

    pub fn within(self: Box, other: Box) Box {
        const out: Box = .{
            .left = @max(self.left, other.left),
            .top = @max(self.top, other.top),
            .right = @min(self.right, other.right),
            .bottom = @min(self.bottom, other.bottom),
        };
        return if (out.isEmpty()) .{} else out;
    }

    /// The least one that has both.
    pub fn with(self: Box, other: Box) Box {
        if (self.isEmpty()) return other;
        if (other.isEmpty()) return self;
        return .{ .left = @min(self.left, other.left), .top = @min(self.top, other.top), .right = @max(self.right, other.right), .bottom = @max(self.bottom, other.bottom) };
    }

    pub fn wider(self: Box, across: i32, down: i32) Box {
        if (self.isEmpty()) return .{};
        return .{ .left = self.left -| across, .top = self.top -| down, .right = self.right +| across, .bottom = self.bottom +| down };
    }

    /// What a filter asks for that makes what is in `out`, but no more pixels than one can have: of what is so far away that all between is larger than any page nothing is taken.
    pub fn near(self: Box, out: Box) Box {
        var by: i32 = 4096;
        var box = self;
        while (box.width() * box.height() > @max(most_at_once, 2 * out.width() * out.height()) and by > 0) : (by = @divFloor(by, 2)) box = self.within(out.wider(by, by));
        return box;
    }

    /// (As a filter counts with them, 16 bytes each.)
    const most_at_once = 1 << 23;

    pub fn moved(self: Box, across: i32, down: i32) Box {
        return .{ .left = self.left +| across, .top = self.top +| down, .right = self.right +| across, .bottom = self.bottom +| down };
    }

    /// All the pixels that are touched between two corners.
    pub fn around(least: P, last: P) Box {
        if (!(least.x <= last.x and least.y <= last.y)) return .{};
        return .{ .left = whole(@floor(least.x)), .top = whole(@floor(least.y)), .right = whole(@ceil(last.x)), .bottom = whole(@ceil(last.y)) };
    }

    /// All the pixels that `rect` touches where `matrix` has it; everything where a part of it is behind who looks.
    pub fn ofRect(rect: *const dl.Rect, matrix: *const Matrix) Box {
        const x0: f64 = rect.x;
        const y0: f64 = rect.y;
        const x1 = x0 + rect.width;
        const y1 = y0 + rect.height;
        if (matrix.keepsRectangles()) {
            // Two corners have all four sides.
            const a = matrix.apply(.{ .x = x0, .y = y0 });
            const b = matrix.apply(.{ .x = x1, .y = y1 });
            return around(.{ .x = @min(a.x, b.x), .y = @min(a.y, b.y) }, .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y) });
        }
        var least: P = .{ .x = std.math.inf(f64), .y = std.math.inf(f64) };
        var last: P = .{ .x = -std.math.inf(f64), .y = -std.math.inf(f64) };
        for ([_]P{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } }) |corner| {
            if (matrix.depthOf(corner) < nearest) return .{ .left = -most, .top = -most, .right = most, .bottom = most };
            const p = matrix.apply(corner);
            least = .{ .x = @min(least.x, p.x), .y = @min(least.y, p.y) };
            last = .{ .x = @max(last.x, p.x), .y = @max(last.y, p.y) };
        }
        return around(least, last);
    }
};

/// What is nearer to who looks than that is not seen.
pub const nearest = 1e-6;

/// `at`, a whole number, as one that can be counted with.
pub fn whole(at: f64) i32 {
    if (std.math.isNan(at)) return 0;
    return @intFromFloat(std.math.clamp(at, -Box.most, Box.most));
}

/// Where the whole pixels of the device are in a picture that is smaller than what the device shows: one of them is `grain` of the picture's wide, less than one, and
/// one begins at `x`, `y`. A side of a box goes to a whole one of them, and what of a pixel of the picture is covered then is painted, so that a line of one pixel is a
/// third of one in a picture a third as large, wherever it falls: on whole pixels of the picture one such line would be missing, and the next one three times too heavy.
/// (Chrome 160 and WebKit draw a page so that a phone shows smaller than it is; GitHub #2428.)
pub const Grid = struct {
    grain: f64,
    x: f64 = 0,
    y: f64 = 0,

    /// What `place` of the device's pixels, from `at`, is of the picture's.
    fn back(self: Grid, place: f64, at: f64) f64 {
        return place * self.grain + at;
    }

    /// And of the picture's, of the device's. (A side in the middle between two of those is not off by its last digit: both sides of a line of one pixel go the same way.)
    fn to(self: Grid, place: f64, at: f64) f64 {
        return (place - at) / self.grain + 1.0 / @as(f64, 1 << 20);
    }

    /// `snapped`, on the device's pixels, in the picture's.
    pub fn snappedFrom(self: Grid, from: f64, until: f64, at: f64) struct { f64, f64 } {
        const first, const last = snapped(self.to(from, at), self.to(until, at));
        return .{ self.back(first, at), self.back(last, at) };
    }

    /// `holeSnapped`, on the device's pixels, in the picture's.
    pub fn holeSnappedFrom(self: Grid, outer: [2]f64, inner: [2]f64, at: f64) struct { f64, f64 } {
        const first, const last = holeSnapped(.{ self.to(outer[0], at), self.to(outer[1], at) }, .{ self.to(inner[0], at), self.to(inner[1], at) });
        return .{ self.back(first, at), self.back(last, at) };
    }
};

/// Two sides at the nearest whole pixels, and a pixel between them where there is more than a sixteenth of one (`dl.Edges.snapped`).
pub fn snapped(from: f64, to: f64) struct { f64, f64 } {
    const first = @floor(from + 0.5);
    const last = @floor(to + 0.5);
    return .{ first, if (last == first and to - from > 1.0 / 16.0) first + 1 else last };
}

/// The two sides of a hole in what has its own at `outer`, at the nearest whole pixels too. One less than a pixel wide closes, as whatever is around it has whole pixels already, and
/// one that has a side of what it is in has that wherever it went.
pub fn holeSnapped(outer: [2]f64, inner: [2]f64) struct { f64, f64 } {
    const from, const to = snapped(outer[0], outer[1]);
    const first = if (@abs(inner[0] - outer[0]) < 1.0 / 1024.0) from else std.math.clamp(@floor(inner[0] + 0.5), from, to);
    const last = if (@abs(inner[1] - outer[1]) < 1.0 / 1024.0) to else std.math.clamp(@floor(inner[1] + 0.5), from, to);
    return .{ first, @max(first, last) };
}

test "a hole on whole pixels is inside of what it is in" {
    const testing = std.testing;
    for ([_]struct { [2]f64, [2]f64, [2]f64 }{
        // A box 1/4 px high below a line of 1 px, and between two of them.
        .{ .{ 0, 1.25 }, .{ 1, 1.25 }, .{ 1, 1 } },
        .{ .{ 0, 2.25 }, .{ 1, 1.25 }, .{ 1, 1 } },
        .{ .{ 0.4, 2.65 }, .{ 1.4, 1.65 }, .{ 1, 2 } },
        // One that has no line above it nor below it.
        .{ .{ 7, 7.25 }, .{ 7, 7.25 }, .{ 7, 8 } },
        .{ .{ 0.5, 10.5 }, .{ 2.5, 8.5 }, .{ 3, 9 } },
    }) |row| {
        const from, const to = holeSnapped(row[0], row[1]);
        try testing.expectEqual(row[2], [2]f64{ from, to });
    }
}

test "boxes and matrices" {
    const testing = std.testing;
    const m = Matrix.of(.{ .a = 0, .b = 2, .c = -2, .d = 0, .e = 10, .f = 4 });
    try testing.expect(m.keepsRectangles() and !m.isUpright());
    try testing.expectEqual(P{ .x = 4, .y = 6 }, m.apply(.{ .x = 1, .y = 3 }));
    const back = m.inverse().?;
    try testing.expectEqual(P{ .x = 1, .y = 3 }, back.apply(.{ .x = 4, .y = 6 }));
    try testing.expectEqual(Box{ .left = 3, .top = 4, .right = 10, .bottom = 7 }, Box.ofRect(&.of(0, 0, 1.25, 3.125), &m));
    try testing.expectEqual(Box{}, (Box{ .left = 0, .top = 0, .right = 4, .bottom = 4 }).within(.{ .left = 4, .top = 0, .right = 8, .bottom = 4 }));
    // One with a depth: a small step from a place goes where `near` says.
    const deep: Matrix = .{ .m = .{ 1.1, 0.2, 3, -0.1, 0.9, 4, 0.01, 0.02, 1.2 } };
    const p: P = .{ .x = 7, .y = -5 };
    const one = deep.apply(p);
    const next = deep.apply(.{ .x = p.x + 1e-5, .y = p.y });
    try testing.expectApproxEqAbs((next.x - one.x) / 1e-5, deep.near(p).m[0], 1e-4);
    try testing.expectApproxEqAbs((next.y - one.y) / 1e-5, deep.near(p).m[3], 1e-4);
    try testing.expectEqual(struct { f64, f64 }{ 60, 61 }, snapped(60.25, 60.375));
    try testing.expectEqual(struct { f64, f64 }{ 60, 60 }, snapped(60.25, 60.3));
}

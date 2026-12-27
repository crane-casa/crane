//! What a rectangle, one with round corners, a path and a line are as edges (scan.zig), under a matrix: curves as straight pieces short enough that nobody sees them, and a line as a piece for each
//! part, each corner and each end of it, all turned the same way.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const Scan = @import("scan.zig").Scan;
const Allocator = std.mem.Allocator;
const Matrix = geometry.Matrix;
const Box = geometry.Box;
const P = geometry.P;

/// A path as the display list has one, wherever it stands.
pub const Path = struct {
    verbs: []const dl.Verb,
    points: []const dl.Point,

    /// All the points of it, those that curves bend to with them. Null: there is none.
    pub fn bounds(self: Path) ?dl.Rect {
        if (self.points.len == 0) return null;
        var least = self.points[0];
        var most = least;
        for (self.points[1..]) |p| {
            least = .{ .x = @min(least.x, p.x), .y = @min(least.y, p.y) };
            most = .{ .x = @max(most.x, p.x), .y = @max(most.y, p.y) };
        }
        return .of(least.x, least.y, most.x - least.x, most.y - least.y);
    }
};

/// How a line is drawn along a path (`dl.StrokePath`).
pub const Line = struct {
    width: f64 = 1,
    cap: dl.Cap = .butt,
    join: dl.Join = .miter,
    miter_limit: f64 = 10,
    /// A dash, a gap and so on, an even count, some of it more than 0; and from how far into them the line begins.
    dashes: []const f32 = &.{},
    dash_offset: f64 = 0,

    /// How far from the path something of it may be, at most.
    pub fn reach(self: *const Line) f64 {
        const half = self.width / 2;
        return half * @max(if (self.cap == .square) @as(f64, @sqrt(2.0)) else 1, if (self.join == .miter) self.miter_limit else 1);
    }
};

/// How far a curve may be from the pieces that are drawn for it, in pixels.
const flat = 1.0 / 40.0;
/// And in how many it is cut at most.
const most_pieces = 512;

/// Draws parts, each a polygon, on a scan, under a matrix.
pub const Pen = struct {
    scan: *Scan,
    matrix: Matrix,
    is_affine: bool,
    /// How many pixels a unit is, for how fine a curve is cut.
    size: f64,
    /// The part that is drawn: its first point and the last one, under the matrix.
    first: ?P = null,
    last: P = .{},
    /// The last one before the matrix, and the first, for one with a depth.
    own_first: P = .{},
    own_last: P = .{},

    pub fn init(scan: *Scan, matrix: *const Matrix) Pen {
        const scales = matrix.scales();
        // (Of one with a depth as large as it is where the depth is least known: four times.)
        return .{ .scan = scan, .matrix = matrix.*, .is_affine = matrix.isAffine(), .size = @max(scales.x, scales.y) * @as(f64, if (matrix.isAffine()) 1 else 4) };
    }

    pub fn move(self: *Pen, p: P) Allocator.Error!void {
        try self.close();
        self.own_first = p;
        self.own_last = p;
        if (self.is_affine or self.matrix.depthOf(p) >= geometry.near) {
            self.last = self.matrix.apply(p);
            self.first = self.last;
        }
    }

    pub fn line(self: *Pen, to: P) Allocator.Error!void {
        if (self.is_affine) {
            const next = self.matrix.apply(to);
            try self.scan.line(self.last, next);
            self.last = next;
            return;
        }
        // What is behind who looks is cut off: where the edge goes there, and where it comes back.
        const from = self.own_last;
        self.own_last = to;
        const before = self.matrix.depthOf(from);
        const after = self.matrix.depthOf(to);
        if ((before >= geometry.near) != (after >= geometry.near)) {
            const t = (geometry.near - before) / (after - before);
            const at = self.matrix.apply(.{ .x = from.x + t * (to.x - from.x), .y = from.y + t * (to.y - from.y) });
            try self.seen(at);
        }
        if (after >= geometry.near) try self.seen(self.matrix.apply(to));
    }

    fn seen(self: *Pen, p: P) Allocator.Error!void {
        if (self.first != null) try self.scan.line(self.last, p) else self.first = p;
        self.last = p;
    }

    /// Back to where the part began.
    pub fn close(self: *Pen) Allocator.Error!void {
        if (!self.is_affine and !self.own_last.eql(self.own_first)) try self.line(self.own_first);
        if (self.first) |first| try self.scan.line(self.last, first);
        self.first = null;
        self.own_first = .{};
        self.own_last = .{};
    }

    pub fn polygon(self: *Pen, points: []const P) Allocator.Error!void {
        try self.move(points[0]);
        for (points[1..]) |p| try self.line(p);
        try self.close();
    }

    pub fn rect(self: *Pen, x0: f64, y0: f64, x1: f64, y1: f64) Allocator.Error!void {
        return self.polygon(&.{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } });
    }

    /// A rectangle with the corners of `radii`.
    pub fn roundRect(self: *Pen, x0: f64, y0: f64, x1: f64, y1: f64, radii: *const [4]dl.Point) Allocator.Error!void {
        const corners = [4]P{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
        // From a corner to its ellipse's middle, and from there to where the quarter begins and to where it ends.
        const inward = [4]P{ .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 }, .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 } };
        const begins = [4]P{ .{ .x = -1, .y = 0 }, .{ .x = 0, .y = -1 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 } };
        for (corners, inward, begins, radii, 0..) |corner, in, from, r, i| {
            const rx: f64 = r.x;
            const ry: f64 = r.y;
            if (!(rx > 0 and ry > 0)) {
                if (i == 0) try self.move(corner) else try self.line(corner);
                continue;
            }
            const middle: P = .{ .x = corner.x + in.x * rx, .y = corner.y + in.y * ry };
            const n = self.piecesOfTurn(@max(rx, ry), 0.25);
            // Turned from one place to the next by the same angle.
            const angle = std.math.pi / 2.0 / @as(f64, @floatFromInt(n));
            const cosine = @cos(angle);
            const sine = @sin(angle);
            var way = from;
            for (0..n + 1) |k| {
                const p: P = .{ .x = middle.x + rx * way.x, .y = middle.y + ry * way.y };
                if (i == 0 and k == 0) try self.move(p) else try self.line(p);
                const next: P = .{ .x = way.x * cosine - way.y * sine, .y = way.x * sine + way.y * cosine };
                way = next;
            }
        }
        try self.close();
    }

    /// How many pieces a part of a circle is cut in: one of a turn by a is off its chord by r (1 - cos(a / 2)).
    fn piecesOfTurn(self: *const Pen, radius: f64, part: f64) usize {
        const r = radius * self.size;
        const n = @ceil(part * 2 * std.math.pi / (2 * @sqrt(2 * flat / @max(r, 2 * flat))));
        return @intFromFloat(std.math.clamp(n, 1, most_pieces));
    }

    /// A curve in as many pieces as `off` at one, in units, asks for: how far it is from its pieces goes with the square of how many there are.
    fn piecesOf(self: *const Pen, off: f64) usize {
        const n = @ceil(@sqrt(off * self.size / flat));
        return if (n >= 1) @intFromFloat(@min(n, most_pieces)) else 1;
    }

    /// A path, each part of it closed.
    pub fn path(self: *Pen, of: Path) Allocator.Error!void {
        var flattener: Flattener = .{ .path = of, .pen = self };
        while (flattener.next()) |step| switch (step) {
            .move => |p| try self.move(p),
            .line => |p| try self.line(p),
            .close => {},
        };
        try self.close();
    }

    /// A line along a path.
    pub fn stroke(self: *Pen, of: Path, with: *const Line, scratch: Allocator) Allocator.Error!void {
        if (!(with.width > 0) or !std.math.isFinite(with.width)) return;
        var stroker: Stroker = .{ .pen = self, .line = with, .half = with.width / 2, .points = .empty, .scratch = scratch };
        defer stroker.points.deinit(scratch);
        defer stroker.dash.deinit(scratch);
        var flattener: Flattener = .{ .path = of, .pen = self };
        while (flattener.next()) |step| switch (step) {
            .move => |p| {
                try stroker.end(false);
                try stroker.points.append(scratch, p);
            },
            .line => |p| {
                const last = stroker.points.items[stroker.points.items.len - 1];
                if (!last.eql(p)) try stroker.points.append(scratch, p);
            },
            .close => try stroker.end(true),
        };
        try stroker.end(false);
    }
};

/// The straight pieces of a path, one after the other.
const Flattener = struct {
    path: Path,
    pen: *const Pen,
    verb: usize = 0,
    point: usize = 0,
    here: P = .{},
    /// The curve that is being cut: its points, in how many pieces, and how many of them are done.
    curve: [4]P = undefined,
    count: usize = 0,
    done: usize = 0,
    is_cubic: bool = false,

    const Step = union(enum) { move: P, line: P, close };

    fn next(self: *Flattener) ?Step {
        if (self.done < self.count) return .{ .line = self.ofCurve() };
        while (self.verb < self.path.verbs.len) {
            const verb = self.path.verbs[self.verb];
            self.verb += 1;
            const own = self.path.points[self.point..][0..verb.points()];
            self.point += own.len;
            switch (verb) {
                .move => {
                    self.here = .of(own[0]);
                    return .{ .move = self.here };
                },
                .line => {
                    self.here = .of(own[0]);
                    return .{ .line = self.here };
                },
                .close => return .close,
                .quad => {
                    self.curve[0..3].* = .{ self.here, .of(own[0]), .of(own[1]) };
                    const c = &self.curve;
                    self.is_cubic = false;
                    // A piece of a parabola is off its chord by a quarter of how far its bend is off the middle.
                    self.count = self.pen.piecesOf(std.math.hypot(c[0].x - 2 * c[1].x + c[2].x, c[0].y - 2 * c[1].y + c[2].y) / 4);
                    self.here = c[2];
                },
                .cubic => {
                    self.curve = .{ self.here, .of(own[0]), .of(own[1]), .of(own[2]) };
                    const c = &self.curve;
                    self.is_cubic = true;
                    // By an eighth of its second derivative at most, which is six times the larger one of the two second differences.
                    const one = std.math.hypot(c[0].x - 2 * c[1].x + c[2].x, c[0].y - 2 * c[1].y + c[2].y);
                    const two = std.math.hypot(c[1].x - 2 * c[2].x + c[3].x, c[1].y - 2 * c[2].y + c[3].y);
                    self.count = self.pen.piecesOf(@max(one, two) * 0.75);
                    self.here = c[3];
                },
                _ => continue,
            }
            self.done = 0;
            return .{ .line = self.ofCurve() };
        }
        return null;
    }

    fn ofCurve(self: *Flattener) P {
        self.done += 1;
        const c = &self.curve;
        if (self.done == self.count) return if (self.is_cubic) c[3] else c[2];
        const t = @as(f64, @floatFromInt(self.done)) / @as(f64, @floatFromInt(self.count));
        const u = 1 - t;
        if (!self.is_cubic) return .{ .x = u * u * c[0].x + 2 * u * t * c[1].x + t * t * c[2].x, .y = u * u * c[0].y + 2 * u * t * c[1].y + t * t * c[2].y };
        return .{
            .x = u * u * u * c[0].x + 3 * u * u * t * c[1].x + 3 * u * t * t * c[2].x + t * t * t * c[3].x,
            .y = u * u * u * c[0].y + 3 * u * u * t * c[1].y + 3 * u * t * t * c[2].y + t * t * t * c[3].y,
        };
    }
};

const Stroker = struct {
    pen: *Pen,
    line: *const Line,
    half: f64,
    /// The part that is being read, no two of them the same one after the other.
    points: std.ArrayList(P),
    dash: std.ArrayList(P) = .empty,
    scratch: Allocator,

    /// A line with more dashes than that is one without: they would be smaller than a pixel by far, and must not cost more than a page.
    const most_dashes = 100_000;

    fn end(self: *Stroker, is_closed: bool) Allocator.Error!void {
        defer self.points.clearRetainingCapacity();
        if (self.points.items.len == 0) return;
        if (is_closed and self.points.items.len > 1 and self.points.items[0].eql(self.points.items[self.points.items.len - 1])) _ = self.points.pop();
        if (self.line.dashes.len != 0 and try self.dashed(is_closed)) return;
        try self.part(self.points.items, is_closed);
    }

    /// Along the line, dash after dash. False where that would be too many.
    fn dashed(self: *Stroker, is_closed: bool) Allocator.Error!bool {
        const dashes = self.line.dashes;
        var sum: f64 = 0;
        for (dashes) |d| sum += d;
        if (is_closed) try self.points.append(self.scratch, self.points.items[0]);
        const points = self.points.items;
        var length: f64 = 0;
        for (points[0 .. points.len - 1], points[1..]) |a, b| length += std.math.hypot(b.x - a.x, b.y - a.y);
        if (!(sum > 0) or !(length / sum * @as(f64, @floatFromInt(dashes.len)) < most_dashes)) {
            if (is_closed) _ = self.points.pop();
            return false;
        }
        var k: usize = 0;
        var into = @mod(self.line.dash_offset, sum);
        while (into >= dashes[k] and into > 0) : (k = (k + 1) % dashes.len) into -= dashes[k];
        var left = dashes[k] - into;
        self.dash.clearRetainingCapacity();
        if (k % 2 == 0) try self.dash.append(self.scratch, points[0]);
        for (points[0 .. points.len - 1], points[1..]) |a, b| {
            const long = std.math.hypot(b.x - a.x, b.y - a.y);
            var done: f64 = 0;
            while (long - done > left) {
                done += left;
                const p: P = .{ .x = a.x + (b.x - a.x) * done / long, .y = a.y + (b.y - a.y) * done / long };
                if (k % 2 == 0) {
                    try self.further(p);
                    // (A dash of no length is a dot with the direction of the line.)
                    if (self.dash.items.len == 1) try self.dot(p, .{ .x = (b.x - a.x) / long, .y = (b.y - a.y) / long }) else try self.part(self.dash.items, false);
                    self.dash.clearRetainingCapacity();
                } else {
                    self.dash.clearRetainingCapacity();
                    try self.dash.append(self.scratch, p);
                }
                k = (k + 1) % dashes.len;
                left = dashes[k];
            }
            left -= long - done;
            if (k % 2 == 0) try self.further(b);
        }
        if (k % 2 == 0 and self.dash.items.len > 1) try self.part(self.dash.items, false);
        return true;
    }

    fn further(self: *Stroker, p: P) Allocator.Error!void {
        const items = self.dash.items;
        if (items.len == 0 or !items[items.len - 1].eql(p)) try self.dash.append(self.scratch, p);
    }

    /// The line through `points`: a piece for each segment, each corner and each end.
    fn part(self: *Stroker, points: []const P, is_closed: bool) Allocator.Error!void {
        const n = points.len;
        const half = self.half;
        if (n == 0) return;
        if (n == 1 or (n == 2 and points[0].eql(points[1]))) return self.dot(points[0], .{ .x = 1, .y = 0 });
        const segments = if (is_closed) n else n - 1;
        var before: ?P = if (is_closed) direction(points[n - 1], points[0]) else null;
        for (0..segments) |i| {
            const a = points[i];
            const b = points[(i + 1) % n];
            const way = direction(a, b) orelse continue;
            if (before) |in| try self.corner(a, in, way);
            before = way;
            const square = !is_closed and self.line.cap == .square;
            const from: P = if (square and i == 0) .{ .x = a.x - way.x * half, .y = a.y - way.y * half } else a;
            const to: P = if (square and i + 1 == segments) .{ .x = b.x + way.x * half, .y = b.y + way.y * half } else b;
            const nx = -way.y * half;
            const ny = way.x * half;
            try self.piece(&.{ .{ .x = from.x + nx, .y = from.y + ny }, .{ .x = from.x - nx, .y = from.y - ny }, .{ .x = to.x - nx, .y = to.y - ny }, .{ .x = to.x + nx, .y = to.y + ny } });
        }
        if (!is_closed and self.line.cap == .round) {
            try self.disc(points[0]);
            try self.disc(points[n - 1]);
        }
    }

    /// A line of no length, which has a direction all the same.
    fn dot(self: *Stroker, at: P, way: P) Allocator.Error!void {
        const h = self.half;
        switch (self.line.cap) {
            .round => try self.disc(at),
            .square => {
                const x: P = .{ .x = way.x * h, .y = way.y * h };
                try self.piece(&.{ .{ .x = at.x - x.x + x.y, .y = at.y - x.y - x.x }, .{ .x = at.x + x.x + x.y, .y = at.y + x.y - x.x }, .{ .x = at.x + x.x - x.y, .y = at.y + x.y + x.x }, .{ .x = at.x - x.x - x.y, .y = at.y - x.y + x.x } });
            },
            else => {},
        }
    }

    /// What is between two segments that meet in `at`, the one coming along `in` and the other going along `on`.
    fn corner(self: *Stroker, at: P, in: P, on: P) Allocator.Error!void {
        const half = self.half;
        const turn = in.x * on.y - in.y * on.x;
        const cosine = in.x * on.x + in.y * on.y;
        if (@abs(turn) < 1e-9 and cosine > 0) return;
        if (self.line.join == .round) {
            // (Between the pieces of a curve a triangle is as good.)
            if (cosine < 0.995) return self.disc(at);
        } else if (@abs(turn) < 1e-12) return;
        // The outer side is the one that the line does not turn to.
        const side: f64 = if (turn > 0) -half else half;
        const a: P = .{ .x = at.x - in.y * side, .y = at.y + in.x * side };
        const b: P = .{ .x = at.x - on.y * side, .y = at.y + on.x * side };
        // 1 / sin(half the angle between the two) is how far the tip is, against half the width.
        const sine = @sqrt(@max(0, (1 + cosine) / 2));
        if (self.line.join == .miter and sine > 0 and 1 <= self.line.miter_limit * sine) {
            const mx = a.x + b.x - 2 * at.x;
            const my = a.y + b.y - 2 * at.y;
            const far = half / sine / std.math.hypot(mx, my);
            return self.piece(&.{ at, a, .{ .x = at.x + mx * far, .y = at.y + my * far }, b });
        }
        return self.piece(&.{ at, a, b });
    }

    fn direction(a: P, b: P) ?P {
        const length = std.math.hypot(b.x - a.x, b.y - a.y);
        return if (length > 0) .{ .x = (b.x - a.x) / length, .y = (b.y - a.y) / length } else null;
    }

    fn disc(self: *Stroker, at: P) Allocator.Error!void {
        const n = @max(8, self.pen.piecesOfTurn(self.half, 1));
        const angle = 2 * std.math.pi / @as(f64, @floatFromInt(n));
        const cosine = @cos(angle);
        const sine = @sin(angle);
        var x = self.half;
        var y: f64 = 0;
        try self.pen.move(.{ .x = at.x + x, .y = at.y });
        for (1..n) |_| {
            const next = x * cosine - y * sine;
            y = x * sine + y * cosine;
            x = next;
            try self.pen.line(.{ .x = at.x + x, .y = at.y + y });
        }
        try self.pen.close();
    }

    /// One piece, turned as all of them are.
    fn piece(self: *Stroker, points: []const P) Allocator.Error!void {
        var area: f64 = 0;
        for (points, 0..) |p, i| {
            const q = points[(i + 1) % points.len];
            area += p.x * q.y - p.y * q.x;
        }
        const n = points.len;
        try self.pen.move(points[0]);
        for (1..n) |i| try self.pen.line(points[if (area >= 0) i else n - i]);
        try self.pen.close();
    }
};

test "what is behind who looks is cut off, and a part that is there is closed" {
    const testing = std.testing;
    var scan: Scan = .{ .allocator = testing.allocator };
    defer scan.deinit();
    // The depth is x: of 0 to 2 across only what is over 0 is there.
    var pen: Pen = .init(&scan, &.{ .m = .{ 1, 0, 0, 0, 1, 0, 1, 0, 0 } });
    scan.begin(.{ .right = 10, .bottom = 10 });
    try pen.rect(-1, 1, 2, 3);
    var down: f64 = 0;
    for (scan.edges.items) |edge| down += (edge.bottom - edge.top) * @as(f64, @floatFromInt(edge.way));
    try testing.expectApproxEqAbs(0, down, 1e-9);
    try testing.expect(scan.edges.items.len != 0);
}

test "a dash of nothing ends, and very many are none" {
    const testing = std.testing;
    var scan: Scan = .{ .allocator = testing.allocator };
    defer scan.deinit();
    var pen: Pen = .init(&scan, &.identity);
    scan.begin(.{ .right = 100, .bottom = 10 });
    const path: Path = .{ .verbs = &.{ .move, .line }, .points = &.{ .{ .x = 0, .y = 5 }, .{ .x = 100, .y = 5 } } };
    try pen.stroke(path, &.{ .width = 2, .dashes = &.{ 1e-7, 1e-7 } }, testing.allocator);
    try testing.expectEqual(1, scan.edges.items.len);
    scan.begin(.{ .right = 100, .bottom = 10 });
    try pen.stroke(path, &.{ .width = 2, .dashes = &.{ 0, 10 }, .dash_offset = -3 }, testing.allocator);
    try testing.expectEqual(0, scan.edges.items.len);
    try pen.stroke(path, &.{ .width = 2, .dashes = &.{ 0, 10 }, .cap = .square }, testing.allocator);
    try testing.expectEqual(20, scan.edges.items.len);
}

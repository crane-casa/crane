//! What a rectangle, one with round corners, a path and a line are as edges (scan.zig), under a matrix: curves as straight pieces short enough that nobody sees them, and a line as a ribbon for each
//! segment or curve of it and a piece for each corner and each end, all turned the same way, so that they may lie on one another.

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

/// Whether a way around turns to one side alone, and comes around once: what is inside of it is inside once.
const Round = struct {
    is_so: bool = true,
    /// Which way it goes, and to which side it turned last.
    before: P = .{},
    side: f64 = 0,
    /// Whether it went down or up last, and how often that changed.
    down: f64 = 0,
    changes: u32 = 0,

    /// A step of it. The first one is said again at the end.
    fn go(self: *Round, x: f64, y: f64) void {
        if (!self.is_so) return;
        const turn = self.before.x * y - self.before.y * x;
        // (What is no more than a rounding is no turn. One right back is.)
        if (@abs(turn) > 1e-9) {
            if (turn * self.side < 0) self.is_so = false;
            self.side = turn;
        } else if (self.before.x * x + self.before.y * y < 0) self.is_so = false;
        if (y != 0) {
            if (y * self.down < 0) self.changes += 1;
            self.down = y;
        }
        if (self.changes > 2) self.is_so = false;
        self.before = .{ .x = x, .y = y };
    }
};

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
    /// How many parts were drawn, and whether the only one is round, or a line around such a one that nowhere lies on itself.
    parts: u32 = 0,
    round: Round = .{},
    first_way: ?P = null,
    is_ring: bool = false,

    pub fn init(scan: *Scan, matrix: *const Matrix) Pen {
        const scales = matrix.scales();
        return .{ .scan = scan, .matrix = matrix.*, .is_affine = matrix.isAffine(), .size = @max(scales.x, scales.y) };
    }

    /// All is drawn: whether no place is inside of it twice (`Scan.is_simple`).
    pub fn isSimple(self: *const Pen) bool {
        return self.is_affine and self.parts == 1 and (self.round.is_so or self.is_ring);
    }

    fn edge(self: *Pen, from: P, to: P) Allocator.Error!void {
        const way: P = .{ .x = to.x - from.x, .y = to.y - from.y };
        if (way.x != 0 or way.y != 0) {
            if (self.first_way == null) {
                self.first_way = way;
                self.parts += 1;
            }
            self.round.go(way.x, way.y);
        }
        return self.scan.line(from, to);
    }

    /// Something is drawn that begins at `p`: under a matrix with a depth it is as large as it is there, and four times that where the depth is less.
    fn lookAt(self: *Pen, p: P) void {
        if (self.is_affine) return;
        const scales = self.matrix.near(p).scales();
        self.size = 4 * @max(scales.x, scales.y);
    }

    pub fn move(self: *Pen, p: P) Allocator.Error!void {
        try self.close();
        self.own_first = p;
        self.own_last = p;
        if (self.is_affine or self.matrix.depthOf(p) >= geometry.nearest) {
            self.last = self.matrix.apply(p);
            self.first = self.last;
        }
    }

    pub fn line(self: *Pen, to: P) Allocator.Error!void {
        if (self.is_affine) {
            const next = self.matrix.apply(to);
            try self.edge(self.last, next);
            self.last = next;
            return;
        }
        // What is behind who looks is cut off: where the edge goes there, and where it comes back.
        const from = self.own_last;
        self.own_last = to;
        const before = self.matrix.depthOf(from);
        const after = self.matrix.depthOf(to);
        if ((before >= geometry.nearest) != (after >= geometry.nearest)) {
            const t = (geometry.nearest - before) / (after - before);
            const at = self.matrix.apply(.{ .x = from.x + t * (to.x - from.x), .y = from.y + t * (to.y - from.y) });
            try self.seen(at);
        }
        if (after >= geometry.nearest) try self.seen(self.matrix.apply(to));
    }

    fn seen(self: *Pen, p: P) Allocator.Error!void {
        if (self.first != null) try self.scan.line(self.last, p) else self.first = p;
        self.last = p;
    }

    /// Back to where the part began.
    pub fn close(self: *Pen) Allocator.Error!void {
        if (!self.is_affine and !self.own_last.eql(self.own_first)) try self.line(self.own_first);
        if (self.first) |first| try if (self.is_affine) self.edge(self.last, first) else self.scan.line(self.last, first);
        if (self.first_way) |way| self.round.go(way.x, way.y);
        self.first_way = null;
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
        self.lookAt(corners[0]);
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
        return geometry.up(std.math.clamp(part * std.math.pi / @sqrt(2 * flat / @max(r, 2 * flat)), 1, most_pieces));
    }

    /// A curve in as many pieces as `off` at one, in units, asks for: how far it is from its pieces goes with the square of how many there are. With `ends` there may be ends anywhere on
    /// it, that show which way it goes there: three times as many.
    fn piecesOf(self: *const Pen, off: f64, ends: bool) usize {
        const n = @sqrt(off * self.size / flat) * @as(f64, if (ends) 3 else 1);
        return if (n >= 1) geometry.up(@min(n, most_pieces)) else 1;
    }

    /// A path, each part of it closed.
    pub fn path(self: *Pen, of: Path) Allocator.Error!void {
        if (of.points.len != 0) self.lookAt(.of(of.points[0]));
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
        if (of.points.len != 0) self.lookAt(.of(of.points[0]));
        var stroker: Stroker = .{ .pen = self, .line = with, .half = with.width / 2, .points = .empty, .scratch = scratch };
        defer stroker.points.deinit(scratch);
        defer stroker.dash.deinit(scratch);
        defer stroker.sides.deinit(scratch);
        var flattener: Flattener = .{ .path = of, .pen = self, .has_ends = with.dashes.len != 0 };
        while (flattener.next()) |step| switch (step) {
            .move => |p| {
                try stroker.end(false);
                try stroker.points.append(scratch, .{ .p = p });
            },
            .line => |p| {
                const last = &stroker.points.items[stroker.points.items.len - 1];
                const is_end = flattener.done == flattener.count;
                if (last.p.eql(p)) {
                    last.is_within = last.is_within and !is_end;
                    continue;
                }
                if (flattener.done == 1) {
                    last.leaves = flattener.tangent(false);
                    // A curve that goes on as the one before it did, as the quarters of a circle do: nobody drew a corner there.
                    if (last.arrives) |in| if (last.leaves) |on| if (in.x * on.x + in.y * on.y > 0 and @abs(in.x * on.y - in.y * on.x) < 1e-3) {
                        last.is_within = true;
                    };
                }
                try stroker.points.append(scratch, .{ .p = p, .is_within = !is_end, .arrives = if (is_end) flattener.tangent(true) else flattener.wayThere() });
            },
            .close => try stroker.end(true),
        };
        try stroker.end(false);
    }
};

fn direction(a: P, b: P) ?P {
    const length = geometry.long(b.x - a.x, b.y - a.y);
    return if (length > 0) .{ .x = (b.x - a.x) / length, .y = (b.y - a.y) / length } else null;
}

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
    /// Whether a line along it has dashes.
    has_ends: bool = false,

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
                    self.count = 0;
                    self.done = 0;
                    return .{ .line = self.here };
                },
                .close => return .close,
                .quad => {
                    self.curve[0..3].* = .{ self.here, .of(own[0]), .of(own[1]) };
                    const c = &self.curve;
                    self.is_cubic = false;
                    // A piece of a parabola is off its chord by a quarter of how far its bend is off the middle.
                    self.count = self.pen.piecesOf(geometry.long(c[0].x - 2 * c[1].x + c[2].x, c[0].y - 2 * c[1].y + c[2].y) / 4, self.has_ends);
                    self.here = c[2];
                },
                .cubic => {
                    self.curve = .{ self.here, .of(own[0]), .of(own[1]), .of(own[2]) };
                    const c = &self.curve;
                    self.is_cubic = true;
                    // By an eighth of its second derivative at most, which is six times the larger one of the two second differences.
                    const one = geometry.long(c[0].x - 2 * c[1].x + c[2].x, c[0].y - 2 * c[1].y + c[2].y);
                    const two = geometry.long(c[1].x - 2 * c[2].x + c[3].x, c[1].y - 2 * c[2].y + c[3].y);
                    self.count = self.pen.piecesOf(@max(one, two) * 0.75, self.has_ends);
                    self.here = c[3];
                },
                _ => continue,
            }
            self.done = 0;
            return .{ .line = self.ofCurve() };
        }
        return null;
    }

    /// Which way the curve goes where it begins, or where it ends. Null: this is none, or it has none.
    fn tangent(self: *const Flattener, at_end: bool) ?P {
        if (self.count == 0) return null;
        const n: usize = if (self.is_cubic) 4 else 3;
        // (Points that lie on its end say nothing.)
        for (1..n) |i| {
            const way = if (at_end) direction(self.curve[n - 1 - i], self.curve[n - 1]) else direction(self.curve[0], self.curve[i]);
            if (way) |found| return found;
        }
        return null;
    }

    /// Which way the curve goes in the point that it gave last, between its ends.
    fn wayThere(self: *const Flattener) ?P {
        const c = &self.curve;
        const t = @as(f64, @floatFromInt(self.done)) / @as(f64, @floatFromInt(self.count));
        const u = 1 - t;
        const of: [3]f64 = if (self.is_cubic) .{ u * u, 2 * u * t, t * t } else .{ u, t, 0 };
        var x: f64 = 0;
        var y: f64 = 0;
        for (of[0..if (self.is_cubic) 3 else 2], 0..) |much, i| {
            x += much * (c[i + 1].x - c[i].x);
            y += much * (c[i + 1].y - c[i].y);
        }
        return direction(.{}, .{ .x = x, .y = y });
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
    points: std.ArrayList(Point),
    dash: std.ArrayList(Point) = .empty,
    /// The left side of what is being drawn, for the way back.
    sides: std.ArrayList(P) = .empty,
    scratch: Allocator,

    const Point = struct {
        p: P,
        /// Whether it is within a curve, between two of its pieces: there is no corner there that anybody drew.
        is_within: bool = false,
        /// Which way a curve comes to it that ends there, or goes through it; and which way one goes that begins there: not quite that of the pieces beside it.
        arrives: ?P = null,
        leaves: ?P = null,
    };

    /// A line with more dashes than that is one without: they would be smaller than a pixel by far, and must not cost more than a page.
    const most_dashes = 100_000;

    fn end(self: *Stroker, is_closed: bool) Allocator.Error!void {
        defer self.points.clearRetainingCapacity();
        const count = self.points.items.len;
        if (count == 0) return;
        if (is_closed and count > 1 and self.points.items[0].p.eql(self.points.items[count - 1].p)) self.points.items[0].arrives = self.points.pop().?.arrives;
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
        for (points[0 .. points.len - 1], points[1..]) |a, b| length += geometry.long(b.p.x - a.p.x, b.p.y - a.p.y);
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
        for (points[0 .. points.len - 1], points[1..]) |from, to| {
            const a = from.p;
            const b = to.p;
            const long = longOf(from, to);
            var done: f64 = 0;
            while (long - done > left) {
                done += left;
                const p: P = .{ .x = a.x + (b.x - a.x) * done / long, .y = a.y + (b.y - a.y) * done / long };
                if (k % 2 == 0) {
                    try self.further(.{ .p = p });
                    // (A dash of no length is a dot with the direction of the line.)
                    if (self.dash.items.len == 1) try self.dot(p, .{ .x = (b.x - a.x) / long, .y = (b.y - a.y) / long }) else try self.part(self.dash.items, false);
                    self.dash.clearRetainingCapacity();
                } else {
                    self.dash.clearRetainingCapacity();
                    try self.dash.append(self.scratch, .{ .p = p });
                }
                k = (k + 1) % dashes.len;
                left = dashes[k];
            }
            left -= long - done;
            if (k % 2 == 0) try self.further(to);
        }
        if (k % 2 == 0 and self.dash.items.len > 1) try self.part(self.dash.items, false);
        return true;
    }

    /// How long the line is from one point to the next: a piece of a curve is longer than its chord, by the two ways that the curve goes at its ends. (Where a dash begins next to
    /// a corner, a thousandth of a pixel decides whether it turns there.)
    fn longOf(from: Point, to: Point) f64 {
        const chord = geometry.long(to.p.x - from.p.x, to.p.y - from.p.y);
        const ends = to.arrives orelse return chord;
        const begins = from.leaves orelse (if (from.is_within) from.arrives else null) orelse return chord;
        const way = direction(from.p, to.p) orelse return chord;
        // The third power that has the two slopes over its chord, and half the square of its own slope added up along it.
        const a = way.x * begins.y - way.y * begins.x;
        const b = way.x * ends.y - way.y * ends.x;
        return chord * (1 + (2 * (a * a + b * b) - a * b) / 30);
    }

    fn further(self: *Stroker, point: Point) Allocator.Error!void {
        const items = self.dash.items;
        if (items.len == 0 or !items[items.len - 1].p.eql(point.p)) try self.dash.append(self.scratch, point);
    }

    /// The line through `points`: a piece for each segment, each corner and each end.
    fn part(self: *Stroker, points: []const Point, is_closed: bool) Allocator.Error!void {
        const n = points.len;
        const half = self.half;
        if (n == 0) return;
        if (n == 1 or (n == 2 and points[0].p.eql(points[1].p))) return self.dot(points[0].p, .{ .x = 1, .y = 0 });
        const segments = if (is_closed) n else n - 1;
        const more: f64 = if (self.line.cap == .square) half else 0;
        // Which way the last piece went, and which way the line goes where what is drawn of it ends: across that it ends.
        var before: ?P = if (is_closed) direction(points[n - 1].p, points[0].p) else null;
        var arrived = if (is_closed) points[0].arrives orelse before else null;
        var length: f64 = if (is_closed) geometry.long(points[0].p.x - points[n - 1].p.x, points[0].p.y - points[n - 1].p.y) else 0;
        // Whether a ribbon is open: one side of it goes to the pen, and the other one waits.
        var is_open = false;
        // Around something round, with one ribbon that is nowhere wider than its bends are: then it is not wider than what it goes around either (Blaschke's rolling theorem).
        var round: Round = .{};
        var is_ring = is_closed;
        for (0..segments) |i| {
            const one = &points[i];
            const other = &points[(i + 1) % n];
            const way = direction(one.p, other.p) orelse continue;
            const long = geometry.long(other.p.x - one.p.x, other.p.y - one.p.y);
            const is_last = i + 1 == segments;
            const following: ?P = if (other.is_within) direction(other.p, points[(i + 2) % n].p) else null;
            const out = if (one.is_within and before != null) joint(before.?, way, half, @min(long, length)) else null;
            const goes_back = (one.is_within and before != null and out == null) or
                (following != null and joint(way, following.?, half, @min(long, geometry.long(points[(i + 2) % n].p.x - other.p.x, points[(i + 2) % n].p.y - other.p.y))) == null);
            const begins = if (one.is_within) one.arrives orelse between(before orelse way, way) else one.leaves orelse way;
            const ends = other.arrives orelse if (following) |next| between(way, next) else way;
            defer {
                before = way;
                length = long;
                arrived = ends;
            }
            if (is_ring) {
                round.go(way.x, way.y);
                is_ring = !goes_back and (i == 0 or out != null) and round.is_so;
            }
            if (goes_back) {
                // The line is wider than the curve is round: one side of it goes the other way, on the other side of what it goes around.
                if (is_open) try self.endRibbon(one.p, arrived.?, 0);
                is_open = false;
                if (arrived) |in| try self.turnAt(one, in, before.?, way, begins);
                if (!is_closed and i == 0 and more != 0) try self.strip(.{ .x = one.p.x - begins.x * more, .y = one.p.y - begins.y * more }, one.p, begins);
                try self.fan(one.p, begins, other.p, ends);
                if (!is_closed and is_last and more != 0) try self.strip(other.p, .{ .x = other.p.x + ends.x * more, .y = other.p.y + ends.y * more }, ends);
                continue;
            }
            if (is_open and out != null) {
                // On along a curve: the two sides go on where they meet.
                try self.pen.line(.{ .x = one.p.x + out.?.x, .y = one.p.y + out.?.y });
                try self.sides.append(self.scratch, .{ .x = one.p.x - out.?.x, .y = one.p.y - out.?.y });
            } else {
                if (is_open) try self.endRibbon(one.p, arrived.?, 0);
                if (arrived) |in| try self.turnAt(one, in, before.?, way, begins);
                const back: f64 = if (!is_closed and i == 0) more else 0;
                const from: P = .{ .x = one.p.x - begins.x * back, .y = one.p.y - begins.y * back };
                self.sides.clearRetainingCapacity();
                try self.sides.append(self.scratch, .{ .x = from.x - begins.y * half, .y = from.y + begins.x * half });
                try self.pen.move(self.sides.items[0]);
                try self.pen.line(.{ .x = from.x + begins.y * half, .y = from.y - begins.x * half });
                if (back != 0) {
                    // Straight as far as the line itself, whatever way it goes from there.
                    try self.pen.line(.{ .x = one.p.x + begins.y * half, .y = one.p.y - begins.x * half });
                    try self.sides.append(self.scratch, .{ .x = one.p.x - begins.y * half, .y = one.p.y + begins.x * half });
                }
                is_open = true;
            }
            if (is_last) try self.endRibbon(other.p, ends, if (is_closed) 0 else more);
        }
        if (!is_closed and self.line.cap == .round) {
            try self.disc(points[0].p);
            try self.disc(points[n - 1].p);
        }
        if (is_ring) if (direction(points[0].p, points[1].p)) |way| {
            round.go(way.x, way.y);
            if (round.is_so) self.pen.is_ring = true;
        };
    }

    /// Around the corner in `point`, on its outer side: from where what is drawn ends, across `arrived`, to where the next piece begins, across `begins`. At one that somebody drew the
    /// line comes along the curve's own way, or `in`, and goes along that of the next, or `on`.
    fn turnAt(self: *Stroker, point: *const Point, arrived: P, in: P, on: P, begins: P) Allocator.Error!void {
        if (point.is_within) return self.corner(point.p, arrived, begins, .round);
        const arrives = point.arrives orelse in;
        const leaves = point.leaves orelse on;
        try self.corner(point.p, arrived, arrives, .round);
        try self.corner(point.p, arrives, leaves, self.line.join);
        return self.corner(point.p, leaves, begins, .round);
    }

    /// The middle of two ways that are not far from one another.
    fn between(in: P, on: P) P {
        return direction(.{}, .{ .x = in.x + on.x, .y = in.y + on.y }) orelse on;
    }

    fn strip(self: *Stroker, from: P, to: P, way: P) Allocator.Error!void {
        const x = -way.y * self.half;
        const y = way.x * self.half;
        return self.piece(&.{ .{ .x = from.x + x, .y = from.y + y }, .{ .x = to.x + x, .y = to.y + y }, .{ .x = to.x - x, .y = to.y - y }, .{ .x = from.x - x, .y = from.y - y } });
    }

    /// All that the line covers while it goes from `one` to `other`, where it stands across `begins` and then across `ends`: what a stick does that is held in its middle and turned.
    fn fan(self: *Stroker, one: P, begins: P, other: P, ends: P) Allocator.Error!void {
        const half = self.half;
        // Where the two lines across meet: `s` along the first and `t` along the other.
        const turn = begins.x * ends.y - begins.y * ends.x;
        const a: P = .{ .x = -begins.y, .y = begins.x };
        const b: P = .{ .x = -ends.y, .y = ends.x };
        const dx = other.x - one.x;
        const dy = other.y - one.y;
        const s = (dx * b.y - dy * b.x) / turn;
        const t = (dx * a.y - dy * a.x) / turn;
        if (!(@abs(turn) > 1e-9) or !(@abs(s) < half) or !(@abs(t) < half)) return self.piece(&.{
            .{ .x = one.x + a.x * half, .y = one.y + a.y * half },     .{ .x = other.x + b.x * half, .y = other.y + b.y * half },
            .{ .x = other.x - b.x * half, .y = other.y - b.y * half }, .{ .x = one.x - a.x * half, .y = one.y - a.y * half },
        });
        const middle: P = .{ .x = one.x + a.x * s, .y = one.y + a.y * s };
        const angle = std.math.atan2(turn, begins.x * ends.x + begins.y * ends.y);
        // On both sides of that point.
        for ([_]f64{ half, -half }) |side| try self.sector(middle, a, side - s, side - t, angle);
    }

    /// Around `middle`, from `first` along `a` to `last` along the same turned by `angle`.
    fn sector(self: *Stroker, middle: P, a: P, first: f64, last: f64, angle: f64) Allocator.Error!void {
        const n = self.pen.piecesOfTurn(@max(@abs(first), @abs(last)), @abs(angle) / (2 * std.math.pi));
        const step = angle / @as(f64, @floatFromInt(n));
        var from: P = .{ .x = middle.x + a.x * first, .y = middle.y + a.y * first };
        for (1..n + 1) |k| {
            const part_of = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
            const c = @cos(step * @as(f64, @floatFromInt(k)));
            const d = @sin(step * @as(f64, @floatFromInt(k)));
            const far = first + (last - first) * part_of;
            const to: P = .{ .x = middle.x + (a.x * c - a.y * d) * far, .y = middle.y + (a.x * d + a.y * c) * far };
            try self.piece(&.{ middle, from, to });
            from = to;
        }
    }

    /// Half of what is between the two sides of a line where it goes from one direction to another, to its right. Null: it turns so much there, against how long the pieces beside it
    /// are, that its inner side would go back.
    fn joint(in: P, on: P, half: f64, length: f64) ?P {
        const x = in.x + on.x;
        const y = in.y + on.y;
        // 4 times the square of the cosine of half the turn.
        const long = x * x + y * y;
        if (long < 3) return null;
        const turn = @abs(in.x * on.y - in.y * on.x);
        if (half * turn > length) return null;
        const far = 2 * half / long;
        return .{ .x = y * far, .y = -x * far };
    }

    /// The end of a ribbon, across `way`: in `point`, or so much farther.
    fn endRibbon(self: *Stroker, point: P, way: P, more: f64) Allocator.Error!void {
        const to: P = .{ .x = point.x + way.x * more, .y = point.y + way.y * more };
        if (more != 0) try self.pen.line(.{ .x = point.x + way.y * self.half, .y = point.y - way.x * self.half });
        try self.pen.line(.{ .x = to.x + way.y * self.half, .y = to.y - way.x * self.half });
        try self.pen.line(.{ .x = to.x - way.y * self.half, .y = to.y + way.x * self.half });
        if (more != 0) try self.pen.line(.{ .x = point.x - way.y * self.half, .y = point.y + way.x * self.half });
        var i = self.sides.items.len;
        while (i > 1) {
            i -= 1;
            try self.pen.line(self.sides.items[i]);
        }
        try self.pen.close();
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
    fn corner(self: *Stroker, at: P, in: P, on: P, join: dl.Join) Allocator.Error!void {
        const half = self.half;
        const turn = in.x * on.y - in.y * on.x;
        const cosine = in.x * on.x + in.y * on.y;
        if (@abs(turn) < 1e-9 and (cosine > 0 or join != .round)) return;
        // (So little that no pixel has another number for it.)
        const size = half * self.pen.size;
        if (cosine > 0 and @abs(turn) * size * size < 1e-3) return;
        // The outer side is the one that the line does not turn to.
        const side: f64 = if (turn > 0) -half else half;
        const a: P = .{ .x = at.x - in.y * side, .y = at.y + in.x * side };
        const b: P = .{ .x = at.x - on.y * side, .y = at.y + on.x * side };
        if (join == .round) {
            const whole = std.math.acos(std.math.clamp(cosine, -1, 1));
            const n = self.pen.piecesOfTurn(half, whole / (2 * std.math.pi));
            if (n == 1) return self.piece(&.{ at, a, b });
            // Around on the outer side from the one's edge to the other's, with the clock as all pieces go.
            const angle = whole / @as(f64, @floatFromInt(n));
            const c = @cos(angle);
            const s = @sin(angle);
            const begins = if (turn > 0) a else b;
            var x = begins.x - at.x;
            var y = begins.y - at.y;
            try self.pen.move(at);
            for (0..n + 1) |_| {
                try self.pen.line(.{ .x = at.x + x, .y = at.y + y });
                const next = x * c - y * s;
                y = x * s + y * c;
                x = next;
            }
            return self.pen.close();
        }
        // 1 / sin(half the angle between the two) is how far the tip is, against half the width.
        const sine = @sqrt(@max(0, (1 + cosine) / 2));
        if (join == .miter and sine > 0 and 1 <= self.line.miter_limit * sine) {
            const mx = a.x + b.x - 2 * at.x;
            const my = a.y + b.y - 2 * at.y;
            const far = half / sine / geometry.long(mx, my);
            return self.piece(&.{ at, a, .{ .x = at.x + mx * far, .y = at.y + my * far }, b });
        }
        return self.piece(&.{ at, a, b });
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

test "a line wider than anything has no more edges in a row for how wide it is" {
    const testing = std.testing;
    var scan: Scan = .{ .allocator = testing.allocator };
    defer scan.deinit();
    const verbs = [_]dl.Verb{ .move, .cubic, .quad, .close };
    const points = [_]dl.Point{ .{ .x = -1e5, .y = 20 }, .{ .x = 5, .y = 18 }, .{ .x = 2, .y = 16 }, .{ .x = 1, .y = 1 }, .{ .x = 7, .y = 0 }, .{ .x = 0, .y = 19 } };
    for ([_]f64{ 1e3, 1e6, 1e9, 1e20 }) |width| {
        var pen: Pen = .init(&scan, &.identity);
        scan.begin(.{ .right = 24, .bottom = 24 });
        try pen.stroke(.{ .verbs = &verbs, .points = &points }, &.{ .width = width, .cap = .round, .join = .bevel }, testing.allocator);
        // The curves have a thousand pieces.
        try testing.expect(scan.edges.items.len < 20_000);
        var told: Told = .{};
        try scan.finish(.nonzero, &told);
        try testing.expectEqual(255, told.amounts[12 * 64 + 12]);
    }
}

test "a dash along a curve begins as far on as the curve is long" {
    // A quarter of a circle, as near as one third power comes to it: by many chords, and by few pieces with the ways at their ends.
    const part = 0.5522847498;
    const c = [4]P{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 * part }, .{ .x = 10 * part, .y = 10 }, .{ .x = 0, .y = 10 } };
    const lengthOf = struct {
        fn in(curve: *const [4]P, pieces: usize, with_ways: bool) f64 {
            var pen: Pen = .{ .scan = undefined, .matrix = .identity, .is_affine = true, .size = 1 };
            var flattener: Flattener = .{ .path = .{ .verbs = &.{}, .points = &.{} }, .pen = &pen, .curve = curve.*, .count = pieces, .is_cubic = true, .here = curve[3] };
            var from: Stroker.Point = .{ .p = curve[0], .leaves = flattener.tangent(false) };
            var sum: f64 = 0;
            for (0..pieces) |i| {
                const p = flattener.ofCurve();
                const to: Stroker.Point = .{ .p = p, .is_within = i + 1 != pieces, .arrives = if (!with_ways) null else if (i + 1 == pieces) flattener.tangent(true) else flattener.wayThere() };
                sum += Stroker.longOf(from, to);
                from = to;
            }
            return sum;
        }
    }.in;
    const exact = lengthOf(&c, 1 << 16, false);
    try std.testing.expectApproxEqAbs(exact, lengthOf(&c, 8, true), 2e-4);
    try std.testing.expect(@abs(exact - lengthOf(&c, 8, false)) > 1e-2);
}

/// A mask of 64 by 64 pixels that is told of a shape.
const Told = struct {
    amounts: [64 * 64]u8 = @splat(0),

    pub fn run(self: *Told, y: i32, rows: usize, from: i32, to: i32, amount: u8) void {
        for (0..rows) |row| @memset(self.amounts[(@as(usize, @intCast(y)) + row) * 64 ..][@intCast(from)..@intCast(to)], amount);
    }

    pub fn mask(self: *Told, y: i32, rows: usize, from: i32, amounts: []const u8) void {
        for (0..rows) |row| @memcpy(self.amounts[(@as(usize, @intCast(y)) + row) * 64 ..][@intCast(from)..][0..amounts.len], amounts);
    }
};

test "a round shape, and the line around one, is only its sums, and is what it is with every row cut" {
    const allocator = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    var scan: Scan = .{ .allocator = allocator };
    defer scan.deinit();
    var simple = [2]usize{ 0, 0 };
    for (0..600) |turn| {
        const wide = 0.3 + random.float(f32) * 24;
        const high = 0.3 + random.float(f32) * 24;
        const x = random.float(f32) * 80 - 8;
        const y = random.float(f32) * 80 - 8;
        const k = 0.5522847;
        const points = [_]dl.Point{
            .{ .x = x + wide, .y = y },
            .{ .x = x + wide, .y = y + k * high },
            .{ .x = x + k * wide, .y = y + high },
            .{ .x = x, .y = y + high },
            .{ .x = x - k * wide, .y = y + high },
            .{ .x = x - wide, .y = y + k * high },
            .{ .x = x - wide, .y = y },
            .{ .x = x - wide, .y = y - k * high },
            .{ .x = x - k * wide, .y = y - high },
            .{ .x = x, .y = y - high },
            .{ .x = x + k * wide, .y = y - high },
            .{ .x = x + wide, .y = y - k * high },
            .{ .x = x + wide, .y = y },
        };
        // All of it, or a part: a drop, a leaf.
        const count = 1 + random.uintLessThan(usize, 4);
        const verbs = [_]dl.Verb{ .move, .cubic, .cubic, .cubic, .cubic, .close };
        const path: Path = .{ .verbs = if (count == 4) &verbs else verbs[0 .. 1 + count], .points = points[0 .. 1 + 3 * count] };
        const angle = random.float(f64) * 7;
        const turned: Matrix = if (random.boolean()) .identity else .{ .m = .{ @cos(angle), -@sin(angle), 30, @sin(angle), @cos(angle), 30, 0, 0, 1 } };
        const line: Line = .{ .width = 0.2 + random.float(f64) * 30, .cap = if (random.boolean()) .butt else .round, .join = if (random.boolean()) .miter else .round };
        const is_line = turn % 2 == 0;
        var both: [2]Told = .{ .{}, .{} };
        for (&both, 0..) |*told, i| {
            scan.begin(.{ .right = 64, .bottom = 62 });
            var pen: Pen = .init(&scan, &turned);
            if (is_line) try pen.stroke(path, &line, allocator) else try pen.path(path);
            scan.is_simple = i == 0 and pen.isSimple();
            if (scan.is_simple) simple[@intFromBool(is_line)] += 1;
            try scan.finish(.nonzero, told);
            for (scan.field) |n| if (n != 0) return error.NotEmpty;
        }
        // (A row with more ends in it than it is cut at is off by as much as one of its 32 pieces, 8 of 255: that of a very flat shape. The sums are not.)
        for (both[0].amounts, both[1].amounts) |a, b| if (@max(a, b) - @min(a, b) > 8) {
            std.debug.print("turn {d}: {d} and {d}, {any} {any}\n", .{ turn, a, b, path.points, line });
            return error.NotTheSame;
        };
    }
    // Half of them are fills, of which all are round; and a line is where it is not wider than a bend: one of twelve (2,555 of 30,000).
    try std.testing.expectEqual(300, simple[0]);
    try std.testing.expect(simple[1] > 0);
}

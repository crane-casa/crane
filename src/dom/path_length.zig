//! How long a path is, and where a length along it ends (SVG 2 4.4.3 getTotalLength() and getPointAtLength(); 9.6).
//!
//! The length of a curve is the integral of how fast its point goes, taken by the rule of Gauss and Legendre with eight places, and over
//! each half by itself where that says something else. The browsers measure lines that stand for the curve: a circle of radius 10 is 62.427
//! long in Chrome 160, 62.840 in Firefox 162 and 62.841 in Safari 27.3, where it is 62.832.

const std = @import("std");
const canvas_path = @import("canvas_path.zig");

const Command = canvas_path.Command;
const Point = canvas_path.Point;

/// "The user agent's computed value for the total length of the path": what is drawn of it, so a `moveto` adds nothing.
pub fn total(commands: []const Command) f64 {
    var sum: f64 = 0;
    var pieces: Pieces = .{ .commands = commands };
    while (pieces.next()) |piece| sum += piece.length(0, 1);
    return numberOf(sum);
}

/// `sum`, and 0 for a path whose points are so far away that no number has its length.
fn numberOf(sum: f64) f64 {
    return if (std.math.isNan(sum)) 0 else sum;
}

/// A path with the length of each of its lines and curves, for one that is asked again.
pub const Measured = struct {
    commands: []const Command,
    lengths: []const f64,
    total: f64,

    /// Of `commands`, BORROWED; the lengths in memory of `allocator`.
    pub fn of(allocator: std.mem.Allocator, commands: []const Command) std.mem.Allocator.Error!Measured {
        var lengths: std.ArrayList(f64) = .empty;
        errdefer lengths.deinit(allocator);
        var sum: f64 = 0;
        var pieces: Pieces = .{ .commands = commands };
        while (pieces.next()) |piece| {
            const length = piece.length(0, 1);
            try lengths.append(allocator, length);
            sum += length;
        }
        return .{ .commands = commands, .lengths = try lengths.toOwnedSlice(allocator), .total = numberOf(sum) };
    }

    pub fn pointAt(self: Measured, distance: f64) ?Point {
        return pointAlong(self.commands, self.lengths, distance);
    }

    pub fn placeAt(self: Measured, distance: f64) ?Place {
        return placeAlong(self.commands, self.lengths, distance);
    }
};

/// A point where a line or a curve of a path begins or ends, and how far along the path it is.
pub const Stop = struct { distance: f64, place: Place };

/// The points that `commands` name one after another: where the path begins, and where each line and curve ends, `Z`'s with it. A `moveto`
/// within the path is none (SVG Animations 2 2.15). In memory of `allocator`; none for a path of nothing.
///
/// The way of one is where the path goes from there: "if the given distance along the path occurs at a path segment boundary, then the
/// direction of the path is the direction at the start of the segment at the given distance" (SVG 2 9.4), and that of the last one is where
/// the path came from.
pub fn stopsOf(allocator: std.mem.Allocator, commands: []const Command) std.mem.Allocator.Error![]Stop {
    var stops: std.ArrayList(Stop) = .empty;
    errdefer stops.deinit(allocator);
    const first = startOf(commands) orelse return stops.toOwnedSlice(allocator);
    try stops.append(allocator, .{ .distance = 0, .place = .{ .point = first, .angle = 0 } });
    var distance: f64 = 0;
    var angle: f64 = 0;
    // The ones whose way is that of the next line or curve that goes anywhere.
    var open: usize = 0;
    var pieces: Pieces = .{ .commands = commands };
    while (pieces.next()) |piece| {
        const length = piece.length(0, 1);
        if (length > 0) {
            const away = Place.of(first, piece.wayAt(0)).angle;
            for (stops.items[open..]) |*stop| stop.place.angle = away;
            open = stops.items.len;
            distance += length;
            angle = Place.of(first, piece.wayAt(1)).angle;
        }
        try stops.append(allocator, .{ .distance = distance, .place = .{ .point = piece.at(1), .angle = angle } });
    }
    return stops.toOwnedSlice(allocator);
}

/// A point of a path, and the way that the path goes there, in degrees from the x axis: 0 where it goes nowhere.
pub const Place = struct {
    point: Point,
    angle: f64,

    fn of(point: Point, way: Point) Place {
        // Exact along the axes.
        const angle: f64 = if (way.y == 0)
            (if (way.x < 0) 180 else 0)
        else if (way.x == 0)
            (if (way.y < 0) -90 else 90)
        else
            std.math.radiansToDegrees(std.math.atan2(way.y, way.x));
        return .{ .point = point, .angle = angle };
    }
};

/// The point at `distance` along the path and the way that it goes there; null for a path of nothing.
pub fn placeAt(commands: []const Command, distance: f64) ?Place {
    return placeAlong(commands, null, distance);
}

/// The point at `distance` along the path, where one below 0 is 0 and one beyond the end is the end; null for a path of nothing. Where a
/// subpath ends and the next begins it is the end (Chrome 160 and Safari 27.3; Firefox 162 has the beginning).
pub fn pointAt(commands: []const Command, distance: f64) ?Point {
    return pointAlong(commands, null, distance);
}

fn pointAlong(commands: []const Command, lengths: ?[]const f64, distance: f64) ?Point {
    const start = startOf(commands) orelse return null;
    if (!(distance > 0)) return start;
    return placeAlong(commands, lengths, distance).?.point;
}

fn startOf(commands: []const Command) ?Point {
    return switch (if (commands.len == 0) return null else commands[0]) {
        .move => |p| p,
        else => .{ .x = 0, .y = 0 },
    };
}

fn placeAlong(commands: []const Command, lengths: ?[]const f64, distance: f64) ?Place {
    var last: Place = .{ .point = startOf(commands) orelse return null, .angle = 0 };
    var left = if (distance > 0) distance else 0;
    var pieces: Pieces = .{ .commands = commands };
    var i: usize = 0;
    while (pieces.next()) |piece| : (i += 1) {
        const whole = if (lengths) |known| known[i] else piece.length(0, 1);
        // One that goes nowhere has no way there either.
        if (whole > 0 and left <= whole) {
            const t = piece.placeOf(left, whole);
            return .of(piece.at(t), piece.wayAt(t));
        }
        left -= whole;
        last = if (whole > 0) .of(piece.at(1), piece.wayAt(1)) else .{ .point = piece.at(1), .angle = last.angle };
    }
    return last;
}

/// The lines and the curves of a path, one after another.
const Pieces = struct {
    commands: []const Command,
    index: usize = 0,
    /// Where the path has come to, and where its subpath began.
    current: Point = .{ .x = 0, .y = 0 },
    start: Point = .{ .x = 0, .y = 0 },
    /// The line to where the arc `index` begins was given.
    joined: bool = false,

    fn next(self: *Pieces) ?Piece {
        while (self.index < self.commands.len) {
            const command = self.commands[self.index];
            const from = self.current;
            if (command == .arc and !self.joined) {
                self.joined = true;
                self.current = command.arc.startPoint();
                if (!self.current.eql(from)) return .{ .line = .{ from, self.current } };
            }
            self.joined = false;
            self.index += 1;
            const to = switch (command) {
                .close => self.start,
                else => canvas_path.lastPointIn(&.{command}) orelse from,
            };
            self.current = to;
            return switch (command) {
                .move => {
                    self.start = to;
                    continue;
                },
                .line, .close => .{ .line = .{ from, to } },
                .quad => |q| .{ .quad = .{ from, q[0], q[1] } },
                .cubic => |c| .{ .cubic = .{ from, c[0], c[1], c[2] } },
                .arc => |arc| .{ .arc = arc },
            };
        }
        return null;
    }
};

/// A line or a curve, whose point goes from one end to the other while `t` goes from 0 to 1.
const Piece = union(enum) {
    line: [2]Point,
    quad: [3]Point,
    cubic: [4]Point,
    arc: canvas_path.Arc,

    fn at(self: Piece, t: f64) Point {
        const u = 1 - t;
        return switch (self) {
            .line => |p| sum(2, p, .{ u, t }),
            .quad => |p| sum(3, p, .{ u * u, 2 * u * t, t * t }),
            .cubic => |p| sum(4, p, .{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t }),
            .arc => |arc| arc.pointAt(arc.start + arc.sweep * t),
        };
    }

    /// How fast the point goes at `t`.
    fn speed(self: Piece, t: f64) f64 {
        const way = self.derivativeAt(t);
        return std.math.hypot(way.x, way.y);
    }

    /// The way that the point goes at `t`. Where it stands for a moment, at a control point that is an end too, it is the way that it goes
    /// next to that.
    fn wayAt(self: Piece, t: f64) Point {
        const way = self.derivativeAt(t);
        if (way.x != 0 or way.y != 0) return way;
        const from = self.at(@max(t - 1e-4, 0));
        const to = self.at(@min(t + 1e-4, 1));
        return .{ .x = to.x - from.x, .y = to.y - from.y };
    }

    fn derivativeAt(self: Piece, t: f64) Point {
        const u = 1 - t;
        return switch (self) {
            .line => |p| sum(2, p, .{ -1, 1 }),
            .quad => |p| sum(3, p, .{ -2 * u, 2 * u - 2 * t, 2 * t }),
            .cubic => |p| sum(4, p, .{ -3 * u * u, 3 * u * u - 6 * u * t, 6 * u * t - 3 * t * t, 3 * t * t }),
            .arc => |arc| way: {
                const angle = arc.start + arc.sweep * t;
                const x = -@sin(angle) * arc.sweep;
                const y = @cos(angle) * arc.sweep;
                const m = arc.transform;
                break :way .{ .x = m.a * x + m.c * y, .y = m.b * x + m.d * y };
            },
        };
    }

    fn sum(comptime n: usize, points: [n]Point, weights: [n]f64) Point {
        var out: Point = .{ .x = 0, .y = 0 };
        for (points, weights) |p, weight| {
            out.x += p.x * weight;
            out.y += p.y * weight;
        }
        return out;
    }

    /// How far the point goes from `from` to `to`.
    fn length(self: Piece, from: f64, to: f64) f64 {
        if (self == .line) return self.speed(0) * (to - from);
        return self.halved(from, to, self.estimate(from, to), 0);
    }

    fn halved(self: Piece, from: f64, to: f64, whole: f64, depth: u8) f64 {
        const middle = (from + to) / 2;
        const first = self.estimate(from, middle);
        const second = self.estimate(middle, to);
        const both = first + second;
        // Where a curve turns back on itself its speed has a corner, which no number of halves ends: 20 leave a millionth of its place.
        if (depth == 20 or !std.math.isFinite(both) or @abs(both - whole) <= 1e-10 * @max(both, 1)) return both;
        return self.halved(from, middle, first, depth + 1) + self.halved(middle, to, second, depth + 1);
    }

    fn estimate(self: Piece, from: f64, to: f64) f64 {
        const places = [4]f64{ 0.1834346424956498, 0.5255324099163290, 0.7966664774136267, 0.9602898564975363 };
        const weights = [4]f64{ 0.3626837833783620, 0.3137066458778873, 0.2223810344533745, 0.1012285362903763 };
        const half = (to - from) / 2;
        const middle = (to + from) / 2;
        var out: f64 = 0;
        for (places, weights) |place, weight| out += weight * (self.speed(middle - half * place) + self.speed(middle + half * place));
        return out * half;
    }

    /// The `t` at which the point has gone `distance`, of `whole` at the end: Newton's method, kept between the two sides that it knows.
    fn placeOf(self: Piece, distance: f64, whole: f64) f64 {
        if (!(whole > 0)) return 0;
        var t = distance / whole;
        if (self == .line or t == 1) return t;
        var low: f64 = 0;
        var high: f64 = 1;
        var gone = self.length(0, t);
        for (0..64) |_| {
            const off = gone - distance;
            if (@abs(off) <= 1e-9 * @max(whole, 1)) break;
            if (off > 0) high = t else low = t;
            var to = t - off / self.speed(t);
            if (!(to > low and to < high)) to = (low + high) / 2;
            gone += if (to > t) self.length(t, to) else -self.length(to, t);
            t = to;
        }
        return t;
    }
};

test "a path goes a way at each of its points" {
    const allocator = std.testing.allocator;
    // Right, down, and back to where it began, which is up to the left.
    const commands = [_]Command{ .{ .move = .{ .x = 0, .y = 0 } }, .{ .move = .{ .x = 10, .y = 0 } }, .{ .line = .{ .x = 40, .y = 0 } }, .{ .line = .{ .x = 40, .y = 0 } }, .{ .line = .{ .x = 40, .y = 40 } }, .close, .{ .move = .{ .x = 10, .y = 0 } } };
    const measured = try Measured.of(allocator, &commands);
    defer allocator.free(measured.lengths);
    try std.testing.expectEqual(120, measured.total);
    const back = -180 + std.math.radiansToDegrees(std.math.atan2(@as(f64, 40), 30));
    for ([_]struct { f64, f64, f64, f64 }{ .{ -5, 10, 0, 0 }, .{ 0, 10, 0, 0 }, .{ 15, 25, 0, 0 }, .{ 30, 40, 0, 0 }, .{ 50, 40, 20, 90 }, .{ 95, 25, 20, back }, .{ 120, 10, 0, back }, .{ 500, 10, 0, back } }) |row| {
        const place = measured.placeAt(row[0]).?;
        try std.testing.expectApproxEqAbs(row[1], place.point.x, 1e-9);
        try std.testing.expectApproxEqAbs(row[2], place.point.y, 1e-9);
        try std.testing.expectApproxEqAbs(row[3], place.angle, 1e-9);
    }
    // A curve whose first control point is where it begins stands there for a moment, and goes to the second one.
    const curve = [_]Command{ .{ .move = .{ .x = 0, .y = 0 } }, .{ .cubic = .{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 20, .y = 10 } } } };
    const curved = try Measured.of(allocator, &curve);
    defer allocator.free(curved.lengths);
    try std.testing.expectApproxEqAbs(45, curved.placeAt(0).?.angle, 0.01);
    // One that goes nowhere has a point, and one of nothing has none.
    const alone = try Measured.of(allocator, commands[0..1]);
    try std.testing.expectEqual(Place{ .point = .{ .x = 0, .y = 0 }, .angle = 0 }, alone.placeAt(5).?);
    const nothing = try Measured.of(allocator, &.{});
    try std.testing.expectEqual(null, nothing.placeAt(5));
}

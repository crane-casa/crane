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
    return sum;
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
        return .{ .commands = commands, .lengths = try lengths.toOwnedSlice(allocator), .total = sum };
    }

    pub fn pointAt(self: Measured, distance: f64) ?Point {
        return pointAlong(self.commands, self.lengths, distance);
    }
};

/// The point at `distance` along the path, where one below 0 is 0 and one beyond the end is the end; null for a path of nothing. Where a
/// subpath ends and the next begins it is the end (Chrome 160 and Safari 27.3; Firefox 162 has the beginning).
pub fn pointAt(commands: []const Command, distance: f64) ?Point {
    return pointAlong(commands, null, distance);
}

fn pointAlong(commands: []const Command, lengths: ?[]const f64, distance: f64) ?Point {
    var last = switch (if (commands.len == 0) return null else commands[0]) {
        .move => |p| p,
        else => Point{ .x = 0, .y = 0 },
    };
    if (!(distance > 0)) return last;
    var left = distance;
    var pieces: Pieces = .{ .commands = commands };
    var i: usize = 0;
    while (pieces.next()) |piece| : (i += 1) {
        const whole = if (lengths) |known| known[i] else piece.length(0, 1);
        if (left <= whole) return piece.at(piece.placeOf(left, whole));
        left -= whole;
        last = piece.at(1);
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
        const u = 1 - t;
        const way: Point = switch (self) {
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
        return std.math.hypot(way.x, way.y);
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

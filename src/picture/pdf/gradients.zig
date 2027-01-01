//! Gradients as shadings (8.7.4.5): along a line, between circles, and around a point, which PDF has no kind for, as a mesh of sectors.
//!
//! PDF mixes a colour and how much of it is there apart from one another, and a list may mean them mixed as one (`premultiplied`): such a piece is written as sixteen, on whose ends the
//! colour is right. How much is there is a second shading, in grey, as a mask over the first.
//!
//! Where a colour changes at once, the gradient is written in pieces, one shading each: a reader may take 256 colours along a shading and no more (Splash, PDFium and pdf.js do), and an edge
//! in the middle of one is then where the nearest of those is. So it is with one that repeats: each time is a shading of its own. Each piece goes on past its end, and the next is over it,
//! so that no line is between two.

const std = @import("std");
const dl = @import("display_list");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const documents = @import("document.zig");
const Content = @import("content.zig").Content;
const Player = @import("player.zig").Player;
const Allocator = std.mem.Allocator;
const Matrix = shapes.Matrix;
const Box = shapes.Box;
const Text = files.Text;
const Error = files.Error;

/// A colour that is not multiplied with its alpha, and mixed so with the next.
const Stop = struct {
    at: f64,
    color: [4]f64,

    fn of(at: f64, color: dl.Color) Stop {
        return .{ .at = at, .color = .{ part(color.red), part(color.green), part(color.blue), part(color.alpha) } };
    }

    fn part(value: f32) f64 {
        return std.math.clamp(value, 0, 1);
    }
};

/// How many pieces show a mix of two colours that are not as much there as one another.
const pieces = 16;
/// How often a gradient is drawn again at most, and under how many pixels of the paper one time of it is only its middle colour.
const most_times = 20_000;
const least_time = 1.0 / 16.0;

/// Everything within `is` has the gradient.
pub fn paint(player: *Player, of: *const dl.Gradient, alpha: f64, is: Box, mask: ?documents.Mask) Error!void {
    if (is.isEmpty()) return;
    const doc = player.doc;
    const matrix = player.now.matrix.multiply(.of(&of.matrix));
    const back = matrix.inverse() orelse return;
    var arena_state: std.heap.ArenaAllocator = .init(doc.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const stops = try stopsOf(arena, player.list, of);
    for (stops) |*stop| player.tintIt(stop.color[0..3]);
    var shades: Shades = .{ .arena = arena, .of = of, .matrix = matrix, .stops = stops, .is = is };
    for ([_][2]f64{ .{ is.left, is.top }, .{ is.right, is.top }, .{ is.right, is.bottom }, .{ is.left, is.bottom } }, &shades.corners) |corner, *to| to.* = back.apply(corner[0], corner[1]);
    // How much of it there is, as light on black.
    const is_whole = for (stops) |stop| {
        if (stop.color[3] < 1) break false;
    } else true;
    if (is_whole) {
        try player.content.save();
        try doc.setState(player.content, alpha, .Normal, mask);
        try shades.write(player, player.content, .color);
        return player.content.restore();
    }
    const own = made: {
        var light: Content = .init(doc.allocator);
        defer light.deinit();
        try shades.write(player, &light, .alpha);
        break :made try doc.lightMask(&light, is);
    };
    // (Two masks do not go over one another by themselves: the first one makes a sheet for the second.)
    if (mask) |outer| {
        var inner: Content = .init(doc.allocator);
        defer inner.deinit();
        try doc.setState(&inner, 1, .Normal, own);
        try shades.write(player, &inner, .color);
        const sheet = try doc.form(&inner, is, .sheet);
        try player.content.save();
        try doc.setState(player.content, alpha, .Normal, outer);
        try player.content.name(.object, sheet);
        try player.content.text.add("Do\n");
        return player.content.restore();
    }
    try player.content.save();
    try doc.setState(player.content, alpha, .Normal, own);
    try shades.write(player, player.content, .color);
    try player.content.restore();
}

/// The stops as PDF mixes them: from 0 to 1, whatever the list's own ends are.
fn stopsOf(arena: Allocator, list: *const dl.List, of: *const dl.Gradient) Allocator.Error![]Stop {
    const given = dl.some(list.tables.stops, of.stops);
    var out: std.ArrayList(Stop) = .empty;
    if (given[0].offset > 0) try out.append(arena, .of(0, given[0].color));
    for (given, 0..) |stop, i| {
        const now: Stop = .of(stop.offset, stop.color);
        if (i != 0 and of.premultiplied == .yes) mixed: {
            const before = &out.items[out.items.len - 1];
            const a = before.color;
            const b = now.color;
            if (a[3] == b[3] or before.at == now.at or std.mem.eql(f64, a[0..3], b[0..3])) break :mixed;
            // From nothing to a colour it is that colour all along.
            if (a[3] == 0 or b[3] == 0) {
                const seen = if (a[3] == 0) b else a;
                if (a[3] == 0) try out.append(arena, .{ .at = before.at, .color = .{ seen[0], seen[1], seen[2], 0 } }) else try out.append(arena, .{ .at = now.at, .color = .{ seen[0], seen[1], seen[2], 0 } });
                break :mixed;
            }
            const start = before.at;
            for (1..pieces) |k| {
                const t = @as(f64, @floatFromInt(k)) / pieces;
                const there = a[3] + (b[3] - a[3]) * t;
                var color: [4]f64 = undefined;
                for (0..3) |j| color[j] = (a[j] * a[3] * (1 - t) + b[j] * b[3] * t) / there;
                color[3] = there;
                try out.append(arena, .{ .at = start + (now.at - start) * t, .color = color });
            }
        }
        try out.append(arena, now);
    }
    const last = out.items[out.items.len - 1];
    if (last.at < 1) try out.append(arena, .{ .at = 1, .color = last.color });
    return out.items;
}

/// What of the stops a shading has.
const Part = enum { color, alpha };

const Shades = struct {
    arena: Allocator,
    of: *const dl.Gradient,
    /// From the gradient's space to the paper.
    matrix: Matrix,
    stops: []const Stop,
    is: Box,
    /// Those of `is`, in the gradient's space.
    corners: [4]shapes.Point = undefined,

    fn write(self: *Shades, player: *Player, out: *Content, part: Part) Error!void {
        const g = self.of;
        switch (g.kind) {
            .linear => {
                const dx = @as(f64, g.to.x) - g.from.x;
                const dy = @as(f64, g.to.y) - g.from.y;
                const long = dx * dx + dy * dy;
                // (One of no length is all its last colour.)
                if (long == 0) return self.plainly(out, self.stops[self.stops.len - 1].color, part);
                var least = std.math.inf(f64);
                var most = -std.math.inf(f64);
                for (self.corners) |p| {
                    const t = ((p.x - g.from.x) * dx + (p.y - g.from.y) * dy) / long;
                    least = @min(least, t);
                    most = @max(most, t);
                }
                try self.times(player, out, part, least, most, @sqrt(long));
            },
            .radial => {
                const dx = @as(f64, g.to.x) - g.from.x;
                const dy = @as(f64, g.to.y) - g.from.y;
                const dr = @as(f64, g.to_radius) - g.from_radius;
                const apart = std.math.hypot(dx, dy);
                if (apart == 0 and dr == 0) return;
                var far: f64 = 0;
                for (self.corners) |p| far = @max(far, std.math.hypot(p.x - g.from.x, p.y - g.from.y));
                // As far as a circle has to go until all of `is` is in it, or behind it.
                const step = @abs(@abs(dr) - apart);
                const reach = if (step == 0) most_times else (far + g.from_radius) / step;
                const none = if (dr == 0) null else -@as(f64, g.from_radius) / dr;
                const least = if (dr > 0) none.? else -reach;
                const most = if (dr < 0) none.? else reach;
                try self.times(player, out, part, least, most, if (apart < @abs(dr)) @abs(dr) - apart else @max(apart, @abs(dr)));
            },
            .conic => try self.around(player, out, part),
            _ => {},
        }
    }

    fn plainly(self: *Shades, out: *Content, color: [4]f64, part: Part) Allocator.Error!void {
        const own: [3]f32 = if (part == .alpha) @splat(@floatCast(color[3])) else .{ @floatCast(color[0]), @floatCast(color[1]), @floatCast(color[2]) };
        try out.fillColor(own);
        try self.is.write(&out.text);
        try out.text.add("f\n");
    }

    /// The gradient as often as it shows between `least` and `most`; `long` is one time of it, in its own space.
    fn times(self: *Shades, player: *Player, out: *Content, part: Part, least: f64, most: f64, long: f64) Error!void {
        try out.save();
        try self.matrix.write(&out.text);
        try out.text.add("cm\n");
        switch (self.of.spread) {
            .repeat, .reflect => {
                const seen = long * @sqrt(@abs(self.matrix.determinant()));
                const first = @floor(least);
                const last = @ceil(most);
                if (seen < least_time or !(last - first < most_times)) {
                    // Finer than anybody sees it.
                    try out.restore();
                    return self.plainly(out, self.middle(), part);
                }
                const turned = try self.arena.alloc(Stop, self.stops.len);
                for (self.stops, 0..) |stop, i| turned[turned.len - 1 - i] = .{ .at = 1 - stop.at, .color = stop.color };
                var k = first;
                while (k < last) : (k += 1) try self.pieceByPiece(player, out, part, if (self.of.spread == .reflect and @mod(k, 2) == 1) turned else self.stops, k, .{ k == first, true });
            },
            .none => try self.pieceByPiece(player, out, part, self.stops, 0, .{ false, false }),
            else => try self.pieceByPiece(player, out, part, try self.padded(), 0, .{ true, true }),
        }
        try out.restore();
    }

    /// The stops of a gradient that goes on in the colours of its ends. Where several stand at an end, the first of all is before it and the last behind it, and none of the pieces between
    /// two of them has either: so one is made there.
    fn padded(self: *const Shades) Allocator.Error![]const Stop {
        const own = self.stops;
        var out: std.ArrayList(Stop) = .empty;
        if (own[1].at == own[0].at) try out.append(self.arena, .{ .at = own[0].at - 1, .color = own[0].color });
        try out.appendSlice(self.arena, own);
        const last = own[own.len - 1];
        if (own[own.len - 2].at == last.at) try out.append(self.arena, .{ .at = last.at + 1, .color = last.color });
        return out.items;
    }

    /// All colours of `stops` in their middle, as one.
    fn middle(self: *const Shades) [4]f64 {
        var sum: [4]f64 = @splat(0);
        for (self.stops[0 .. self.stops.len - 1], self.stops[1..]) |a, b| for (&sum, a.color, b.color) |*to, from, next| {
            to.* += (from + next) / 2 * (b.at - a.at);
        };
        return sum;
    }

    /// A shading for each run of stops in which no colour changes at once, from `k` to `k` + 1.
    fn pieceByPiece(self: *Shades, player: *Player, out: *Content, part: Part, stops: []const Stop, k: f64, goes_on: [2]bool) Error!void {
        var first: usize = 0;
        while (first + 1 < stops.len) {
            var last = first + 1;
            if (stops[last].at == stops[first].at) {
                first = last;
                continue;
            }
            while (last + 1 < stops.len and stops[last + 1].at > stops[last].at) last += 1;
            // (None goes back over the one before it.)
            const begins = goes_on[0] and first == 0;
            const ref = try self.shading(player, stops[first .. last + 1], part, k, .{ begins, goes_on[1] }) orelse {
                first = last;
                continue;
            };
            try out.name(.shading, ref);
            try out.text.add("sh\n");
            first = last;
        }
    }

    fn shading(self: *Shades, player: *Player, run: []const Stop, part: Part, k: f64, goes_on: [2]bool) Error!?files.Ref {
        const g = self.of;
        var text: Text = .init(self.arena);
        const from = k + run[0].at;
        const to = k + run[run.len - 1].at;
        const dx = @as(f64, g.to.x) - g.from.x;
        const dy = @as(f64, g.to.y) - g.from.y;
        try text.print("<</ShadingType {d}/ColorSpace/{s}/Coords[", .{ @as(u8, if (g.kind == .linear) 2 else 3), if (part == .alpha) "DeviceGray" else "DeviceRGB" });
        if (g.kind == .linear) {
            for ([_]f64{ from, to }) |t| {
                try text.factor(g.from.x + dx * t);
                try text.factor(g.from.y + dy * t);
            }
            try text.add("]");
        } else {
            const dr = @as(f64, g.to_radius) - g.from_radius;
            var ends = [2]f64{ from, to };
            // No circle has less than no radius: the run is shorter there.
            for (&ends, [_]f64{ to, from }) |*t, other| if (g.from_radius + dr * t.* < 0) {
                if (g.from_radius + dr * other <= 0) return null;
                t.* = -@as(f64, g.from_radius) / dr;
            };
            for (ends) |t| {
                try text.factor(g.from.x + dx * t);
                try text.factor(g.from.y + dy * t);
                try text.factor(@max(0, g.from_radius + dr * t));
            }
            try text.add("]");
            if (ends[0] != from or ends[1] != to) {
                try text.add("/Domain[");
                for (ends) |t| try text.factor((t - from) / (to - from));
                try text.add("]");
            }
        }
        try text.print("/Extend[{} {}]/Function", .{ goes_on[0], goes_on[1] });
        try function(&text, run, part);
        try text.add(">>");
        return try player.doc.shared(text.bytes.items);
    }

    /// From 0 to 1, the colours of a run (7.10).
    fn function(out: *Text, run: []const Stop, part: Part) Allocator.Error!void {
        const start = run[0].at;
        const long = run[run.len - 1].at - start;
        if (run.len == 2) return pair(out, &run[0], &run[1], part);
        try out.add("<</FunctionType 3/Domain[0 1]/Functions[");
        for (run[0 .. run.len - 1], run[1..]) |*a, *b| try pair(out, a, b, part);
        try out.add("]/Bounds[");
        for (run[1 .. run.len - 1]) |stop| try out.factor((stop.at - start) / long);
        try out.add("]/Encode[");
        for (run[1..]) |_| try out.add("0 1 ");
        try out.add("]>>");
    }

    fn pair(out: *Text, a: *const Stop, b: *const Stop, part: Part) Allocator.Error!void {
        try out.add("<</FunctionType 2/Domain[0 1]/N 1");
        for ([_]*const Stop{ a, b }, 0..) |stop, i| {
            try out.print("/C{d}[", .{i});
            for (if (part == .alpha) stop.color[3..4] else stop.color[0..3]) |n| try out.factor(n);
            try out.add("]");
        }
        try out.add(">>");
    }

    /// Around a point: patches (type 6) that are sectors, each from one colour to the next along its outer side. The two corners at the middle are the same point.
    fn around(self: *Shades, player: *Player, out: *Content, part: Part) Error!void {
        const g = self.of;
        const x: f64 = g.from.x;
        const y: f64 = g.from.y;
        var far: f64 = 0;
        for (self.corners) |p| far = @max(far, std.math.hypot(p.x - x, p.y - y));
        // A sector's outer side is straight, and no nearer than the farthest corner.
        const widest = 1.0 / 64.0;
        const radius = far / @cos(std.math.pi * widest) * 1.001;
        if (radius == 0) return;
        var data: std.ArrayList(u8) = .empty;
        const parts: usize = if (part == .alpha) 1 else 3;
        for (self.stops[0 .. self.stops.len - 1], self.stops[1..]) |*a, *b| {
            if (a.at == b.at) continue;
            const count: usize = @intFromFloat(@max(1, @ceil((b.at - a.at) / widest)));
            for (0..count) |i| {
                const t = [2]f64{ @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count)), @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(count)) };
                var ends: [2]shapes.Point = undefined;
                for (t, &ends) |its, *end| {
                    const angle = g.angle + 2 * std.math.pi * (a.at + (b.at - a.at) * its);
                    end.* = .{ .x = x + radius * @cos(angle), .y = y + radius * @sin(angle) };
                }
                const middle_: shapes.Point = .{ .x = x, .y = y };
                const corners = [4]shapes.Point{ middle_, ends[0], ends[1], middle_ };
                try data.append(self.arena, 0);
                // Twelve points around it: each corner, and two on the way to the next.
                for (corners, 0..) |p, c| {
                    const q = corners[(c + 1) % 4];
                    for (0..3) |n| {
                        const s = @as(f64, @floatFromInt(n)) / 3;
                        try self.coordinate(&data, p.x + (q.x - p.x) * s, x, radius);
                        try self.coordinate(&data, p.y + (q.y - p.y) * s, y, radius);
                    }
                }
                for ([4]f64{ t[0], t[0], t[1], t[1] }) |s| for (0..parts) |n| {
                    const k = if (part == .alpha) 3 else n;
                    const value = a.color[k] + (b.color[k] - a.color[k]) * s;
                    try data.appendSlice(self.arena, &std.mem.toBytes(std.mem.nativeToBig(u16, @intFromFloat(@round(value * 65535)))));
                };
            }
        }
        var text: Text = .init(self.arena);
        try text.print("/ShadingType 6/ColorSpace/{s}/BitsPerCoordinate 32/BitsPerComponent 16/BitsPerFlag 8/Decode[", .{if (part == .alpha) "DeviceGray" else "DeviceRGB"});
        for ([_]f64{ x - radius, x + radius, y - radius, y + radius }) |n| try text.factor(n);
        for (0..parts) |_| try text.add("0 1 ");
        try text.add("]");
        const ref = try player.doc.file.reserve();
        try player.doc.file.stream(ref, text.bytes.items, data.items, .text);
        try out.save();
        try self.matrix.write(&out.text);
        try out.text.add("cm\n");
        try out.name(.shading, ref);
        try out.text.add("sh\n");
        try out.restore();
    }

    fn coordinate(self: *Shades, data: *std.ArrayList(u8), value: f64, from: f64, radius: f64) Allocator.Error!void {
        const part = std.math.clamp((value - from) / radius / 2 + 0.5, 0, 1);
        try data.appendSlice(self.arena, &std.mem.toBytes(std.mem.nativeToBig(u32, @intFromFloat(@round(part * std.math.maxInt(u32))))));
    }
};

//! How much of each pixel lies inside a shape: exactly, without samples, row after row (GitHub #717).
//!
//! Every edge says on each row that it crosses what it adds to the pixels that it is in, and to all that are right of them: a pixel's number is the change, and the sum of a row up to a pixel is
//! how much of that is inside (FreeType's and AGG's cells; font-rs; Blend2D). So an edge costs what it is long, and what lies between two edges costs nothing.
//!
//! The sum alone is right only where no part of a shape lies on another: it adds what both cover, and in a pixel at the edge of both that is too much. FreeType leaves it so, since a letter has no
//! such parts, and Skia looks at each piece of a row (`SkScan_AAAPath.cpp`). Here a row is cut where an edge begins, ends or crosses another, so that in each piece the edges stand in one order from left to right.
//! Then only those count at which inside and outside meet, by the rule that is asked for, and what they add is exact for any shape. So a line's pieces, its corners and ends may lie on one another as they like
//! (shapes.zig), and a line needs no outline of its own.

const std = @import("std");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const P = geometry.P;

pub const Scan = struct {
    allocator: Allocator,
    /// What is asked for; all else is as if it were not there. Its corner is 0, 0 for the edges.
    box: Box = .{},
    edges: std.ArrayList(Edge) = .empty,
    /// The edges on this row, from left to right.
    active: std.ArrayList(Edge) = .empty,
    /// Where in this row an edge begins or ends.
    cuts: std.ArrayList(f64) = .empty,
    pieces: std.ArrayList(Piece) = .empty,
    /// The changes on this row, two more than there are pixels, and a bit for each that was touched.
    cells: []f32 = &.{},
    touched: []u64 = &.{},
    mask: []u8 = &.{},

    const Edge = struct {
        top: f64,
        bottom: f64,
        /// Where it is at `top`, and how far it goes on a row.
        x: f64,
        slope: f64,
        /// 1 for one that goes down.
        way: i32,

        fn at(self: *const Edge, y: f64) f64 {
            return self.x + (y - self.top) * self.slope;
        }

        fn isBefore(_: void, a: Edge, b: Edge) bool {
            return a.top < b.top;
        }
    };

    /// An edge between two cuts.
    const Piece = struct {
        from: f64,
        to: f64,
        way: i32,

        fn isBefore(_: void, a: Piece, b: Piece) bool {
            return a.from + a.to < b.from + b.to;
        }
    };

    /// A row is cut in no more pieces than this: many edges in one pixel are seen by nobody one by one, and may not cost more than others.
    const most_cuts = 32;
    /// Edges that cross in less than so much of a row are left as they are.
    const least_piece = 1.0 / 32.0;

    pub fn deinit(self: *Scan) void {
        self.edges.deinit(self.allocator);
        self.active.deinit(self.allocator);
        self.cuts.deinit(self.allocator);
        self.pieces.deinit(self.allocator);
        self.allocator.free(self.cells);
        self.allocator.free(self.touched);
        self.allocator.free(self.mask);
        self.* = undefined;
    }

    /// Begins a shape, of which what is in `box` is asked.
    pub fn begin(self: *Scan, box: Box) void {
        self.box = box;
        self.edges.clearRetainingCapacity();
    }

    /// An edge, in pixels. A shape's edges go around it and end where they began.
    pub fn line(self: *Scan, a: P, b: P) Allocator.Error!void {
        if (a.y == b.y) return;
        const left: f64 = @floatFromInt(self.box.left);
        const top: f64 = @floatFromInt(self.box.top);
        const from, const to, const way: i32 = if (a.y < b.y) .{ a, b, 1 } else .{ b, a, -1 };
        const height: f64 = @floatFromInt(self.box.height());
        const y0 = from.y - top;
        const y1 = to.y - top;
        // (So that a number that is none goes nowhere.)
        if (!(y1 > 0 and y0 < height)) return;
        const x0 = from.x - left;
        const slope = (to.x - from.x) / (y1 - y0);
        var edge: Edge = .{ .top = @max(y0, 0), .bottom = @min(y1, height), .x = if (y0 < 0) x0 - y0 * slope else x0, .slope = slope, .way = way };
        if (!std.math.isFinite(slope) or !std.math.isFinite(edge.x)) return;
        // What is right of the box is nothing to it, and what is left of it is all the same.
        const width: f64 = @floatFromInt(self.box.width());
        const last = edge.at(edge.bottom);
        if (edge.x >= width and last >= width) return;
        if (edge.x <= 0 and last <= 0) {
            edge.x = 0;
            edge.slope = 0;
        }
        try self.edges.append(self.allocator, edge);
    }

    /// Tells `sink` how much of each pixel in the box is inside: `sink.run(y, rows, from, to, amount)`, the same amount all along, or `sink.mask(y, rows, from, amounts)`, one for each
    /// pixel from `from` on; both for `rows` rows from `y` on that are alike. An amount is a part of 255. What it is not told of is outside.
    pub fn finish(self: *Scan, rule: dl.FillRule, sink: anytype) Allocator.Error!void {
        if (self.edges.items.len == 0) return;
        const width = self.box.width();
        const height = self.box.height();
        try self.makeRoom(width);
        std.sort.pdq(Edge, self.edges.items, {}, Edge.isBefore);
        self.active.clearRetainingCapacity();
        const edges = self.edges.items;
        var next: usize = 0;
        var y: usize = 0;
        while (y < height) {
            if (self.active.items.len == 0) {
                if (next == edges.len) return;
                y = @max(y, @as(usize, @intFromFloat(edges[next].top)));
                if (y >= height) return;
            }
            const top: f64 = @floatFromInt(y);
            const bottom = top + 1;
            while (next < edges.len and edges[next].top < bottom) : (next += 1) try self.active.append(self.allocator, edges[next]);
            self.cuts.clearRetainingCapacity();
            var is_straight = true;
            var end: f64 = if (next < edges.len) @floor(edges[next].top) else @floatFromInt(height);
            for (self.active.items) |*edge| {
                if (edge.top > top) try self.cuts.append(self.allocator, edge.top);
                if (edge.bottom < bottom) try self.cuts.append(self.allocator, edge.bottom);
                is_straight = is_straight and edge.slope == 0;
                end = @min(end, @floor(edge.bottom));
            }
            var rows: usize = 1;
            if (self.cuts.items.len == 0) {
                // All of them go through, and where all go straight down the next rows are the same.
                if (is_straight) rows = @max(1, @as(usize, @intFromFloat(end)) - y);
                try self.piece(rule, top, bottom);
            } else if (self.cuts.items.len <= most_cuts) {
                std.sort.pdq(f64, self.cuts.items, {}, std.sort.asc(f64));
                var from = top;
                for (self.cuts.items) |cut| {
                    if (cut <= from) continue;
                    try self.piece(rule, from, cut);
                    from = cut;
                }
                if (from < bottom) try self.piece(rule, from, bottom);
            } else {
                for (0..most_cuts) |i| {
                    const from = top + @as(f64, @floatFromInt(i)) / most_cuts;
                    try self.piece(rule, from, from + 1.0 / @as(f64, most_cuts));
                }
            }
            self.tell(y, rows, width, sink);
            y += rows;
            // Those that end here go, and the others keep their order.
            const done: f64 = @floatFromInt(y);
            var kept: usize = 0;
            for (self.active.items) |edge| if (edge.bottom > done) {
                self.active.items[kept] = edge;
                kept += 1;
            };
            self.active.shrinkRetainingCapacity(kept);
        }
    }

    fn makeRoom(self: *Scan, width: usize) Allocator.Error!void {
        if (self.mask.len >= width and self.cells.len != 0) return;
        const wide = @max(width, self.mask.len * 2);
        const cells = try self.allocator.alloc(f32, wide + 2);
        errdefer self.allocator.free(cells);
        const touched = try self.allocator.alloc(u64, wide / 64 + 1);
        errdefer self.allocator.free(touched);
        const mask = try self.allocator.alloc(u8, wide);
        @memset(cells, 0);
        @memset(touched, 0);
        self.allocator.free(self.cells);
        self.allocator.free(self.touched);
        self.allocator.free(self.mask);
        self.cells = cells;
        self.touched = touched;
        self.mask = mask;
    }

    /// What all edges add between `top` and `bottom`, which are in one row.
    fn piece(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64) Allocator.Error!void {
        self.pieces.clearRetainingCapacity();
        const middle = (top + bottom) / 2;
        for (self.active.items) |*edge| {
            if (edge.top > middle or edge.bottom <= middle) continue;
            try self.pieces.append(self.allocator, .{ .from = edge.at(@max(top, edge.top)), .to = edge.at(@min(bottom, edge.bottom)), .way = edge.way });
        }
        const pieces = self.pieces.items;
        // They are nearly in order from the row before.
        if (pieces.len <= 16) std.sort.insertion(Piece, pieces, {}, Piece.isBefore) else std.sort.pdq(Piece, pieces, {}, Piece.isBefore);
        if (bottom - top > least_piece) for (pieces[0..pieces.len -| 1], pieces[@min(1, pieces.len)..]) |*a, *b| {
            // Two that cross by more than a rounding are cut again, where they do.
            const before = b.from - a.from;
            const after = b.to - a.to;
            if (@min(before, after) >= -1.0 / 1024.0) continue;
            const part = std.math.clamp(before / (before - after), 0.125, 0.875);
            const cut = top + (bottom - top) * part;
            try self.piece(rule, top, cut);
            return self.piece(rule, cut, bottom);
        };
        const high: f32 = @floatCast(bottom - top);
        var winding: i32 = 0;
        for (pieces) |*one| {
            const was_inside = isInside(winding, rule);
            winding += one.way;
            const is_inside = isInside(winding, rule);
            if (was_inside != is_inside) self.across(one.from, one.to, if (is_inside) high else -high);
        }
    }

    fn isInside(winding: i32, rule: dl.FillRule) bool {
        return if (rule == .evenodd) winding & 1 != 0 else winding != 0;
    }

    fn touch(self: *Scan, from: usize, to: usize) void {
        for (from / 64..to / 64 + 1) |word| {
            const first: u6 = if (word == from / 64) @intCast(from % 64) else 0;
            const last: u6 = if (word == to / 64) @intCast(to % 64) else 63;
            self.touched[word] |= (@as(u64, std.math.maxInt(u64)) << first) & (@as(u64, std.math.maxInt(u64)) >> (63 - last));
        }
    }

    /// An edge from `one_end` to `other_end` across, which is `whole` high: all that is right of it changes by that.
    fn across(self: *Scan, one_end: f64, other_end: f64, whole: f32) void {
        const width = self.box.width();
        const most: f64 = @floatFromInt(width);
        var left = @min(one_end, other_end);
        var right = @max(one_end, other_end);
        var high = whole;
        if (left >= most) return;
        if (right <= 0) {
            self.cells[0] += high;
            return self.touch(0, 0);
        }
        // What of it is left of the box has all of the row right of it, and what is right of the box nothing.
        if (left < 0) {
            const outside: f32 = @floatCast(@as(f64, high) * -left / (right - left));
            self.cells[0] += outside;
            self.touch(0, 0);
            high -= outside;
            left = 0;
        }
        if (right > most) {
            high = @floatCast(@as(f64, high) * (most - left) / (right - left));
            right = most;
        }
        const first: usize = @intFromFloat(left);
        const last: usize = @intFromFloat(@ceil(right));
        const in: f32 = @floatCast(left - @as(f64, @floatFromInt(first)));
        const long: f32 = @floatCast(right - left);
        if (last <= first + 1) {
            // In one pixel: of this one is inside what is right of its middle, and all of the next.
            const middle = high * (in + long / 2);
            self.cells[first] += high - middle;
            self.cells[first + 1] += middle;
            return self.touch(first, first + 1);
        }
        // Through several: of the first a triangle, of the last all but one, and between them each has as much more than the one before it.
        const each = high / long;
        const in_first = 1 - in;
        const in_last: f32 = @floatCast(right - @as(f64, @floatFromInt(last - 1)));
        const covered = each * in_first * in_first / 2;
        const second = each * (in_first + 0.5);
        const rest = each * in_last * in_last / 2;
        const cells = self.cells[first .. last + 1];
        const n = last - first;
        cells[0] += covered;
        if (n == 2) {
            cells[1] += high - rest - covered;
        } else {
            cells[1] += second - covered;
            for (cells[2 .. n - 1]) |*cell| cell.* += each;
            cells[n - 1] += high - rest - (second + each * @as(f32, @floatFromInt(n - 3)));
        }
        cells[n] += rest;
        self.touch(first, last);
    }

    /// The sum along the row, and what was touched is empty again.
    fn tell(self: *Scan, row: usize, rows: usize, width: usize, sink: anytype) void {
        // (So few pixels of one amount are told with those beside them.)
        const few = 16;
        const y = self.box.top + @as(i32, @intCast(row));
        const left = self.box.left;
        var sum: f32 = 0;
        var x: usize = 0;
        // Where the mask that is not yet told begins.
        var begun: ?usize = null;
        while (x < width) {
            const at = @min(width, self.nextTouched(x) orelse width);
            if (at > x) {
                const amount = amountOf(sum);
                const is_short = amount != 0 and at - x < few and (begun != null or at < width);
                if (is_short) {
                    if (begun == null) begun = x;
                    @memset(self.mask[x..at], amount);
                } else {
                    if (begun) |from| sink.mask(y, rows, left + @as(i32, @intCast(from)), self.mask[from..x]);
                    begun = null;
                    if (amount != 0) sink.run(y, rows, left + @as(i32, @intCast(x)), left + @as(i32, @intCast(at)), amount);
                }
                x = at;
                continue;
            }
            if (begun == null) begun = x;
            const end = @min(width, self.nextUntouched(x));
            for (self.cells[x..end], self.mask[x..end]) |*cell, *to| {
                sum += cell.*;
                cell.* = 0;
                to.* = amountOf(sum);
            }
            x = end;
        }
        if (begun) |from| sink.mask(y, rows, left + @as(i32, @intCast(from)), self.mask[from..width]);
        self.cells[width] = 0;
        self.cells[width + 1] = 0;
        @memset(self.touched[0 .. width / 64 + 1], 0);
    }

    fn nextTouched(self: *const Scan, from: usize) ?usize {
        var word = from / 64;
        var bits = self.touched[word] & (@as(u64, std.math.maxInt(u64)) << @intCast(from % 64));
        const end = self.box.width() / 64;
        while (bits == 0) {
            word += 1;
            if (word > end) return null;
            bits = self.touched[word];
        }
        return word * 64 + @ctz(bits);
    }

    fn nextUntouched(self: *const Scan, from: usize) usize {
        var word = from / 64;
        var bits = ~self.touched[word] & (@as(u64, std.math.maxInt(u64)) << @intCast(from % 64));
        const end = self.box.width() / 64;
        while (bits == 0) {
            word += 1;
            if (word > end) return word * 64;
            bits = ~self.touched[word];
        }
        return word * 64 + @ctz(bits);
    }
};

fn amountOf(sum: f32) u8 {
    return @intFromFloat(@min(@abs(sum), 1) * 255 + 0.5);
}

const testing = std.testing;

/// A small mask that is told of a shape.
const Told = struct {
    width: usize,
    amounts: [400]u8 = @splat(0),

    pub fn run(self: *Told, y: i32, rows: usize, from: i32, to: i32, amount: u8) void {
        for (0..rows) |row| @memset(self.amounts[(@as(usize, @intCast(y)) + row) * self.width ..][@intCast(from)..@intCast(to)], amount);
    }

    pub fn mask(self: *Told, y: i32, rows: usize, from: i32, amounts: []const u8) void {
        for (0..rows) |row| @memcpy(self.amounts[(@as(usize, @intCast(y)) + row) * self.width ..][@intCast(from)..][0..amounts.len], amounts);
    }
};

fn told(polygons: []const []const P, width: i32, height: i32, rule: dl.FillRule) !Told {
    var scan: Scan = .{ .allocator = testing.allocator };
    defer scan.deinit();
    scan.begin(.{ .right = width, .bottom = height });
    for (polygons) |points| for (points, 0..) |p, i| try scan.line(p, points[(i + 1) % points.len]);
    var out: Told = .{ .width = @intCast(width) };
    try scan.finish(rule, &out);
    for (scan.cells) |cell| try testing.expectEqual(0, cell);
    for (scan.touched) |word| try testing.expectEqual(0, word);
    return out;
}

fn square(x0: f64, y0: f64, x1: f64, y1: f64) [4]P {
    return .{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
}

test "a box that begins and ends within pixels, and one that reaches out of the picture" {
    const box = try told(&.{&square(0.5, 0.25, 2.5, 2)}, 4, 3, .nonzero);
    try testing.expectEqualSlices(u8, &.{ 96, 191, 96, 0, 128, 255, 128, 0, 0, 0, 0, 0 }, box.amounts[0..12]);
    const outside = try told(&.{&square(-5, -5, 2, 50)}, 3, 2, .nonzero);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 0, 255, 255, 0 }, outside.amounts[0..6]);
    const wide = try told(&.{&square(1.5, 0, 90.25, 1)}, 100, 2, .nonzero);
    try testing.expectEqual(128, wide.amounts[1]);
    for (wide.amounts[2..90]) |amount| try testing.expectEqual(255, amount);
    try testing.expectEqualSlices(u8, &.{ 64, 0 }, wide.amounts[90..92]);
}

test "a triangle: half of every pixel on its long side, and all of those under it" {
    const mask = try told(&.{&.{ .{ .x = 0, .y = 0 }, .{ .x = 4, .y = 4 }, .{ .x = 0, .y = 4 } }}, 4, 4, .nonzero);
    for (0..4) |y| for (0..4) |x| try testing.expectEqual(@as(u8, if (x < y) 255 else if (x == y) 128 else 0), mask.amounts[y * 4 + x]);
}

test "parts that lie on one another count once, and those that meet in a pixel each for itself" {
    // The same half twice, and one half beside the other.
    try testing.expectEqual(128, (try told(&.{ &square(0, 0, 0.5, 1), &square(0, 0, 0.5, 1) }, 1, 1, .nonzero)).amounts[0]);
    try testing.expectEqual(255, (try told(&.{ &square(0, 0, 0.5, 1), &square(0.5, 0, 1, 1) }, 1, 1, .nonzero)).amounts[0]);
    try testing.expectEqual(0, (try told(&.{ &square(0, 0, 0.5, 1), &square(0, 0, 0.5, 1) }, 1, 1, .evenodd)).amounts[0]);
    // Three quarters and three quarters, the one across and the other down: a sixteenth of it is outside.
    try testing.expectEqual(239, (try told(&.{ &square(0, 0, 0.75, 1), &square(0, 0, 1, 0.75) }, 1, 1, .nonzero)).amounts[0]);
    try testing.expectEqual(96, (try told(&.{ &square(0, 0, 0.75, 1), &square(0, 0, 1, 0.75) }, 1, 1, .evenodd)).amounts[0]);
    // Two that go the other way round: where both are is outside.
    const other = square(0, 0, 1, 1);
    const around: [4]P = .{ other[3], other[2], other[1], other[0] };
    try testing.expectEqual(0, (try told(&.{ &other, &around }, 1, 1, .nonzero)).amounts[0]);
    // A bow that crosses itself in the middle of a pixel: two triangles, a half of it.
    const bow: [4]P = .{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 } };
    try testing.expectApproxEqAbs(@as(f64, 128), @as(f64, @floatFromInt((try told(&.{&bow}, 1, 1, .nonzero)).amounts[0])), 1);
}

test "random shapes that cross themselves, held to a count of places" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..40) |_| {
        var points: [7]P = undefined;
        for (&points) |*p| p.* = .{ .x = random.float(f64) * 14 - 3, .y = random.float(f64) * 14 - 3 };
        const n = 3 + random.uintLessThan(usize, 5);
        const rule: dl.FillRule = if (random.boolean()) .nonzero else .evenodd;
        const mask = try told(&.{points[0..n]}, 8, 8, rule);
        for (0..8) |y| for (0..8) |x| {
            const sure = share(points[0..n], x, y, rule);
            try testing.expectApproxEqAbs(sure, @as(f64, @floatFromInt(mask.amounts[y * 8 + x])) / 255, 0.045);
        };
    }
}

/// How many of 32 by 32 places in a pixel are inside.
fn share(points: []const P, x: usize, y: usize, rule: dl.FillRule) f64 {
    var hits: f64 = 0;
    for (0..32) |j| for (0..32) |i| {
        const px = @as(f64, @floatFromInt(x)) + (@as(f64, @floatFromInt(i)) + 0.5) / 32;
        const py = @as(f64, @floatFromInt(y)) + (@as(f64, @floatFromInt(j)) + 0.5) / 32;
        var winding: i32 = 0;
        for (points, 0..) |a, k| {
            const b = points[(k + 1) % points.len];
            if ((a.y <= py) == (b.y <= py)) continue;
            if (a.x + (py - a.y) / (b.y - a.y) * (b.x - a.x) <= px) winding += if (a.y < b.y) 1 else -1;
        }
        if (Scan.isInside(winding, rule)) hits += 1;
    };
    return hits / 1024;
}

test "very many edges in one row, and edges that are nowhere" {
    var scan: Scan = .{ .allocator = testing.allocator };
    defer scan.deinit();
    scan.begin(.{ .right = 10, .bottom = 1 });
    // A thousand boxes, each a two thousandth of a pixel high: half of the row.
    for (0..1000) |i| {
        const y = @as(f64, @floatFromInt(i)) / 1000;
        const box = square(1, y, 9, y + 0.0005);
        for (box, 0..) |p, k| try scan.line(p, box[(k + 1) % 4]);
    }
    try scan.line(.{ .x = std.math.nan(f64), .y = 0 }, .{ .x = 0, .y = 1 });
    try scan.line(.{ .x = 0, .y = -std.math.inf(f64) }, .{ .x = 0, .y = 1 });
    try scan.line(.{ .x = 1e300, .y = 0 }, .{ .x = -1e300, .y = 1e-300 });
    var out: Told = .{ .width = 10 };
    try scan.finish(.nonzero, &out);
    try testing.expectEqual(0, out.amounts[0]);
    for (out.amounts[1..9]) |amount| try testing.expectApproxEqAbs(@as(f64, 128), @as(f64, @floatFromInt(amount)), 80);
}

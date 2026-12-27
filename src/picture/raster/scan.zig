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
const hot = @import("invariant").hot;
const sorting = @import("sorting");
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const P = geometry.P;

pub const Scan = struct {
    allocator: Allocator,
    /// What is asked for; all else is as if it were not there. Its corner is 0, 0 for the edges.
    box: Box = .{},
    left: f64 = 0,
    top: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    edges: std.ArrayList(Edge) = .empty,
    /// Of each row the last edge that begins there, whose `next` is the one before it.
    begins: std.ArrayList(u32) = .empty,
    /// The edges on this row, in the order that they begin in.
    active: std.ArrayList(u32) = .empty,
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
        next: u32 = none,

        const none = std.math.maxInt(u32);

        fn at(self: *const Edge, y: f64) f64 {
            return self.x + (y - self.top) * self.slope;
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
        self.begins.deinit(self.allocator);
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
        self.left = @floatFromInt(box.left);
        self.top = @floatFromInt(box.top);
        self.width = @floatFromInt(box.width());
        self.height = @floatFromInt(box.height());
        self.edges.clearRetainingCapacity();
    }

    /// An edge, in pixels. A shape's edges go around it and end where they began.
    pub fn line(self: *Scan, a: P, b: P) Allocator.Error!void {
        if (a.y == b.y) return;
        const from, const to, const way: i32 = if (a.y < b.y) .{ a, b, 1 } else .{ b, a, -1 };
        const height = self.height;
        const y0 = from.y - self.top;
        const y1 = to.y - self.top;
        // (So that a number that is none goes nowhere.)
        if (!(y1 > 0 and y0 < height)) return;
        const x0 = from.x - self.left;
        const slope = (to.x - from.x) / (y1 - y0);
        var edge: Edge = .{ .top = @max(y0, 0), .bottom = @min(y1, height), .x = if (y0 < 0) x0 - y0 * slope else x0, .slope = slope, .way = way };
        if (!std.math.isFinite(slope) or !std.math.isFinite(edge.x)) return;
        // What is right of the box is nothing to it, and what is left of it is all the same.
        const width = self.width;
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
        self.active.clearRetainingCapacity();
        const edges = self.edges.items;
        self.begins.clearRetainingCapacity();
        try self.begins.appendNTimes(self.allocator, Edge.none, height);
        const begins = self.begins.items;
        for (edges, 0..) |*edge, i| {
            const row: usize = @min(height - 1, @as(usize, @intFromFloat(edge.top)));
            edge.next = begins[row];
            begins[row] = @intCast(i);
        }
        var y: usize = 0;
        while (y < height) {
            if (self.active.items.len == 0) {
                while (begins[y] == Edge.none) {
                    y += 1;
                    if (y == height) return;
                }
            }
            const top: f64 = @floatFromInt(y);
            const bottom = top + 1;
            var next = begins[y];
            const before = self.active.items.len;
            while (next != Edge.none) : (next = edges[next].next) try self.active.append(self.allocator, next);
            self.sortNew(before);
            const active = self.active.items;
            self.cuts.clearRetainingCapacity();
            var is_straight = true;
            var end: f64 = @floatFromInt(height);
            for (active) |i| {
                const edge = &edges[i];
                if (edge.top > top) try self.cuts.append(self.allocator, edge.top);
                if (edge.bottom < bottom) try self.cuts.append(self.allocator, edge.bottom);
                is_straight = is_straight and edge.slope == 0;
                end = @min(end, edge.bottom);
            }
            var rows: usize = 1;
            if (self.cuts.items.len == 0) {
                // All of them go through, and where all go straight down the next rows are the same, until one begins or ends.
                if (is_straight) while (y + rows < @as(usize, @intFromFloat(end)) and begins[y + rows] == Edge.none) {
                    rows += 1;
                };
                try self.piece(rule, top, bottom);
            } else if (self.chained(rule, top, bottom)) {
                // Nothing to cut: no line of edges in this row has to do with another.
            } else if (self.cuts.items.len <= most_cuts) {
                std.sort.insertion(f64, self.cuts.items, {}, std.sort.asc(f64));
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
            for (active) |i| {
                active[kept] = i;
                kept += @intFromBool(edges[i].bottom > done);
            }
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

    /// Those that begin on a row, which are in `active` from `first` on, by where they do.
    fn sortNew(self: *Scan, first: usize) void {
        const edges = self.edges.items;
        const new = self.active.items[first..];
        if (new.len > 24) return sorting.unstable(u32, new, edges, struct {
            fn isBefore(all: []const Edge, a: u32, b: u32) bool {
                return all[a].top < all[b].top;
            }
        }.isBefore);
        for (1..@max(1, new.len)) |i| {
            const own = new[i];
            const top = edges[own].top;
            var k = i;
            while (k > 0 and top < edges[new[k - 1]].top) : (k -= 1) new[k] = new[k - 1];
            new[k] = own;
        }
    }

    /// Edges that go on from one another: a side of a shape.
    const Chain = struct {
        top: f64,
        bottom: f64,
        /// Where it ends, and the least and the most of where it was.
        x: f64,
        least: f64,
        most: f64,
        way: i32,
        /// Which of `active` are its own, a bit for each.
        edges: u32,
    };

    /// The row between `top` and `bottom` at once, where its edges are a few chains that go through the same part of it, each right of the one before: so are nearly all rows of a shape that does
    /// not cross itself. False, and nothing done: they are not.
    fn chained(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64) bool {
        const edges = self.edges.items;
        const active = self.active.items;
        if (active.len > 32) return false;
        var room: [8]Chain = undefined;
        var n: usize = 0;
        for (active, 0..) |index, i| {
            const edge = &edges[index];
            const begins = @max(top, edge.top);
            const ends = @min(bottom, edge.bottom);
            const from = edge.at(begins);
            const to = edge.at(ends);
            const bit = @as(u32, 1) << @intCast(i);
            for (room[0..n]) |*chain| {
                if (chain.bottom != begins or chain.way != edge.way or @abs(chain.x - from) > 1e-6) continue;
                chain.bottom = ends;
                chain.x = to;
                chain.least = @min(chain.least, to);
                chain.most = @max(chain.most, to);
                chain.edges |= bit;
                break;
            } else {
                if (n == room.len) return false;
                // In its place from left to right.
                const least = @min(from, to);
                var k = n;
                while (k > 0 and room[k - 1].least > least) : (k -= 1) room[k] = room[k - 1];
                room[k] = .{ .top = begins, .bottom = ends, .x = to, .least = least, .most = @max(from, to), .way = edge.way, .edges = bit };
                n += 1;
            }
        }
        const chains = room[0..n];
        const same = 1e-6;
        for (chains[0 .. n - 1], chains[1..]) |*a, *b| {
            if (a.most > b.least or @abs(a.top - b.top) > same or @abs(a.bottom - b.bottom) > same) return false;
        }
        var winding: i32 = 0;
        for (chains) |*chain| {
            const was_inside = isInside(winding, rule);
            winding += chain.way;
            const is_inside = isInside(winding, rule);
            if (was_inside == is_inside) continue;
            var bits = chain.edges;
            while (bits != 0) : (bits &= bits - 1) {
                const edge = &edges[active[@ctz(bits)]];
                const begins = @max(top, edge.top);
                const ends = @min(bottom, edge.bottom);
                const high: f32 = @floatCast(ends - begins);
                self.across(edge.at(begins), edge.at(ends), if (is_inside) high else -high);
            }
        }
        return true;
    }

    /// What all edges add between `top` and `bottom`, which are in one row.
    fn piece(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64) Allocator.Error!void {
        try self.pieces.ensureTotalCapacity(self.allocator, self.active.items.len);
        const room = self.pieces.allocatedSlice();
        const middle = (top + bottom) / 2;
        var count: usize = 0;
        const are_few = self.active.items.len <= 16;
        for (self.active.items) |i| {
            const edge = &self.edges.items[i];
            if (edge.top > middle or edge.bottom <= middle) continue;
            const own: Piece = .{ .from = edge.at(@max(top, edge.top)), .to = edge.at(@min(bottom, edge.bottom)), .way = edge.way };
            var k = count;
            if (are_few) while (k > 0 and Piece.isBefore({}, own, room[k - 1])) : (k -= 1) {
                room[k] = room[k - 1];
            };
            room[k] = own;
            count += 1;
        }
        const pieces = room[0..count];
        if (!are_few) sorting.unstable(Piece, pieces, {}, Piece.isBefore);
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
        const most = self.width;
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
        const y = self.box.top + @as(i32, @intCast(row));
        const left = self.box.left;
        var sum: f32 = 0;
        // Where the mask that is not yet told begins.
        var begun: ?usize = null;
        var at = self.nextTouched(0) orelse width;
        while (at < width) {
            const end = @min(width, self.nextUntouched(at));
            for (self.cells[at..end], self.mask[at..end]) |*cell, *to| {
                sum += cell.*;
                cell.* = 0;
                to.* = amountOf(sum);
            }
            if (begun == null) for (self.mask[at..end], at..) |amount, x| if (amount != 0) {
                begun = x;
                break;
            };
            // From there to the next change all is the same, and so may be the last of these.
            const amount = amountOf(sum);
            const next = if (end < width) @min(width, self.nextTouched(end) orelse width) else width;
            var last = end;
            if (begun) |from| {
                while (last > from and self.mask[last - 1] == amount) last -= 1;
            }
            // (So few pixels of one amount are told with those beside them.)
            if (next - last < @as(usize, if (amount == 0) 4 else 16) and next < width) {
                @memset(self.mask[last..next], amount);
                if (begun == null and amount != 0) begun = last;
            } else {
                if (begun) |from| if (last > from) sink.mask(y, rows, left + @as(i32, @intCast(from)), self.mask[from..last]);
                begun = null;
                if (amount != 0 and next > last) sink.run(y, rows, left + @as(i32, @intCast(last)), left + @as(i32, @intCast(next)), amount);
            }
            at = next;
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

fn amountOf(sum: f32) callconv(hot) u8 {
    return pixels.byteOf(@abs(sum));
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

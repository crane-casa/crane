//! How much of each pixel lies inside a shape: exactly, without samples, row after row (GitHub #717).
//!
//! Every edge says on each row that it crosses what it adds to the pixels that it is in, and to all that are right of them: a pixel's number is the change, and the sum of a row up to a pixel is
//! how much of that is inside (FreeType's and AGG's cells; font-rs; Blend2D). So an edge costs what it is long, and what lies between two edges costs nothing.
//!
//! The sum alone is right only where no part of a shape lies on another: it adds what both cover, and in a pixel at the edge of both that is too much. FreeType leaves it so, since a letter has no
//! such parts, and Skia looks at each piece of a row (`SkScan_AAAPath.cpp`). Here a row is cut where an edge begins, ends or crosses another, so that in each piece the edges stand in one order from left to right.
//! Then only those count at which inside and outside meet, by the rule that is asked for, and what they add is exact for any shape. So a line's pieces, its corners and ends may lie on one another as they like
//! (shapes.zig), and a line needs no outline of its own. Edges that have nothing to do with one another, for there is nothing of the shape between them, are not cut for one another.
//! And of a small shape of which who draws it knows that no part of it lies on another, a circle or the line around one, the sum is all there is to do (`is_simple`).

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
    /// The edges on this row.
    active: std.ArrayList(u32) = .empty,
    spans: std.ArrayList(Span) = .empty,
    /// Where in this row an edge begins or ends.
    cuts: std.ArrayList(f64) = .empty,
    pieces: std.ArrayList(Piece) = .empty,
    /// The changes on this row, two more than there are pixels, and a bit for each that was touched.
    cells: []f32 = &.{},
    touched: []u64 = &.{},
    mask: []u8 = &.{},
    /// Every place is inside of the shape once or not at all: who gives the edges says it, between `begin` and `finish`.
    is_simple: bool = false,
    /// The changes of all rows of a small one of those. All of them are 0 between two shapes.
    field: []f32 = &.{},
    /// How many edges begin to be left of a place in a row, and go down, but those that go up (`counted`). All of them are 0 between two rows.
    counts: []i32 = &.{},

    /// A larger one goes row by row: what lies between its sides costs nothing then.
    const most_of_field = 1 << 12;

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

    /// From where to where an edge is on a row.
    const Span = struct {
        least: f64,
        most: f64,
        /// What the edges of a part of the shape add up to nothing of (`parted`).
        weight: u64,
        edge: u32,

        fn isBefore(_: void, a: Span, b: Span) bool {
            return a.least < b.least;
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
    /// More edges than that in one place are not cut at all, and more than that in a row not sorted.
    const most_exact = 256;
    const most_sorted = 4096;
    /// But counted at so many places across each pixel, and at so many heights: as fine as an amount of 255 may be off by 2 for that, which nobody sees beside a row that is exact. Of those that
    /// are more than can be sorted there are several to each place, and fewer heights will do: so many that a row costs no more than one of as many as can be, but for the very most.
    const across_pixel = 64;
    const most_heights = 64;
    const least_heights = 4;
    /// Edges that cross in less than so much of a row are left as they are.
    const least_piece = 1.0 / 32.0;

    pub fn deinit(self: *Scan) void {
        self.edges.deinit(self.allocator);
        self.begins.deinit(self.allocator);
        self.active.deinit(self.allocator);
        self.spans.deinit(self.allocator);
        self.cuts.deinit(self.allocator);
        self.pieces.deinit(self.allocator);
        self.allocator.free(self.cells);
        self.allocator.free(self.touched);
        self.allocator.free(self.mask);
        self.allocator.free(self.field);
        self.allocator.free(self.counts);
        self.* = undefined;
    }

    /// Begins a shape, of which what is in `box` is asked.
    pub fn begin(self: *Scan, box: Box) void {
        self.box = box;
        self.left = @floatFromInt(box.left);
        self.top = @floatFromInt(box.top);
        self.width = @floatFromInt(box.width());
        self.height = @floatFromInt(box.height());
        self.is_simple = false;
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
        try self.makeRoom(width + 2 + pieces_at_once);
        if (self.is_simple) {
            const stride = std.mem.alignForward(usize, width + 2, pieces_at_once);
            if (stride * height <= most_of_field) return self.summed(stride, height, sink);
        }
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
            while (next != Edge.none) : (next = edges[next].next) try self.active.append(self.allocator, next);
            const active = self.active.items;
            var is_whole = true;
            var is_straight = true;
            var end: f64 = @floatFromInt(height);
            for (active) |i| {
                const edge = &edges[i];
                is_whole = is_whole and edge.top <= top and edge.bottom >= bottom;
                is_straight = is_straight and edge.slope == 0;
                end = @min(end, edge.bottom);
            }
            var rows: usize = 1;
            if (is_whole) {
                // All of them go through, and where all go straight down the next rows are the same, until one begins or ends.
                if (is_straight) while (y + rows < @as(usize, @intFromFloat(end)) and begins[y + rows] == Edge.none) {
                    rows += 1;
                };
                if (active.len <= most_exact) try self.piece(rule, top, bottom, active) else try self.counted(rule, y, active);
            } else if (active.len <= 8) try self.cut(rule, top, bottom, active) else if (active.len <= most_sorted) try self.parted(rule, top, bottom, active) else try self.counted(rule, y, active);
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

    const pieces_at_once = 4;
    const Some = @Vector(pieces_at_once, f32);

    /// A small shape that is simple: each edge once, whatever the others are, and then the sums. A row has as many cells as `stride` says, a number of whole pieces.
    fn summed(self: *Scan, stride: usize, height: usize, sink: anytype) Allocator.Error!void {
        if (self.field.len == 0) {
            self.field = try self.allocator.alloc(f32, most_of_field);
            @memset(self.field, 0);
        }
        const most = self.width;
        for (self.edges.items) |*edge| {
            const way: f32 = @floatFromInt(edge.way);
            const end = edge.at(edge.bottom);
            // Most are nowhere beside the box, and in one pixel of a row.
            const is_within = @min(edge.x, end) >= 0 and @max(edge.x, end) <= most;
            var y: usize = @intFromFloat(edge.top);
            var from = edge.top;
            var x = edge.x;
            while (from < edge.bottom) : (y += 1) {
                const to = @min(edge.bottom, @as(f64, @floatFromInt(y + 1)));
                const next = edge.at(to);
                const high = way * @as(f32, @floatCast(to - from));
                const cells = self.field[y * stride ..][0..stride];
                defer {
                    from = to;
                    x = next;
                }
                if (is_within) {
                    const first: usize = @intFromFloat(@min(x, next));
                    const left: f64 = @floatFromInt(first);
                    if (@max(x, next) <= left + 1) {
                        const middle = high * @as(f32, @floatCast((x + next) / 2 - left));
                        const two = cells[first..][0..2];
                        two[0] += high - middle;
                        two[1] += middle;
                        continue;
                    }
                }
                _ = added(cells, most, x, next, high);
            }
        }
        const width = self.box.width();
        for (0..height) |row| {
            const cells = self.field[row * stride ..][0..stride];
            const mask = self.mask[0..stride];
            var sum: Some = @splat(0);
            var any: u32 = 0;
            var at: usize = 0;
            while (at < stride) : (at += pieces_at_once) {
                const none: Some = @splat(0);
                var some: Some = cells[at..][0..pieces_at_once].*;
                cells[at..][0..pieces_at_once].* = none;
                // Each with the one before it, then with the two before those, and with all that came before.
                some += @shuffle(f32, some, none, [4]i32{ -1, 0, 1, 2 });
                some += @shuffle(f32, some, none, [4]i32{ -1, -1, 0, 1 });
                some += sum;
                sum = @splat(some[pieces_at_once - 1]);
                const amounts = pixels.bytesOf(pieces_at_once, @abs(some));
                any |= @bitCast(amounts);
                mask[at..][0..pieces_at_once].* = amounts;
            }
            if (any == 0) continue;
            const y = self.box.top + @as(i32, @intCast(row));
            const left = self.box.left;
            // All that is whole is told at once, where it is worth it.
            if (width < 24) {
                sink.mask(y, 1, left, mask[0..width]);
                continue;
            }
            var first: usize = 0;
            while (first < width and mask[first] == 0) first += 1;
            var end = width;
            while (end > first and mask[end - 1] == 0) end -= 1;
            if (end == first) continue;
            const whole = first + (std.mem.indexOfScalar(u8, mask[first..end], 255) orelse 0);
            var last = whole;
            while (last < end and mask[last] == 255) last += 1;
            if (last - whole < 16) {
                sink.mask(y, 1, left + @as(i32, @intCast(first)), mask[first..end]);
                continue;
            }
            if (whole > first) sink.mask(y, 1, left + @as(i32, @intCast(first)), mask[first..whole]);
            sink.run(y, 1, left + @as(i32, @intCast(whole)), left + @as(i32, @intCast(last)), 255);
            if (end > last) sink.mask(y, 1, left + @as(i32, @intCast(last)), mask[last..end]);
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

    /// The row between `top` and `bottom`, part after part of the shape from left to right: where one ends no edge of it is farther right, and all of them together take back what they add. (They do where
    /// the sum of their weights is nothing: at each height at which one begins others end, or as many begin that go the other way.)
    fn parted(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64, active: []u32) Allocator.Error!void {
        self.spans.clearRetainingCapacity();
        try self.spans.ensureTotalCapacity(self.allocator, active.len);
        for (active) |i| {
            const edge = &self.edges.items[i];
            const begins = @max(top, edge.top);
            const ends = @min(bottom, edge.bottom);
            const from = edge.at(begins);
            const to = edge.at(ends);
            const weight = weightOf(begins) -% weightOf(ends);
            self.spans.appendAssumeCapacity(.{ .least = @min(from, to), .most = @max(from, to), .weight = if (edge.way > 0) weight else 0 -% weight, .edge = i });
        }
        const spans = self.spans.items;
        sorted(Span, spans);
        // (They stand so for the next row too, where most are the same.)
        for (active, spans) |*to, *span| to.* = span.edge;
        var first: usize = 0;
        var most = spans[0].most;
        var weight = spans[0].weight;
        for (spans[1..], 1..) |*span, i| {
            if (span.least > most and weight == 0) {
                try self.cut(rule, top, bottom, active[first..i]);
                first = i;
            }
            most = @max(most, span.most);
            weight +%= span.weight;
        }
        return self.cut(rule, top, bottom, active[first..]);
    }

    fn weightOf(y: f64) u64 {
        const bits = @as(u64, @bitCast(y)) *% 0x9E3779B97F4A7C15;
        return bits ^ bits >> 29;
    }

    /// Mostly they stand nearly so already.
    fn sorted(comptime T: type, items: []T) void {
        var left = 16 * items.len;
        for (1..@max(1, items.len)) |i| {
            const own = items[i];
            var k = i;
            while (k > 0 and T.isBefore({}, own, items[k - 1])) : (k -= 1) items[k] = items[k - 1];
            items[k] = own;
            left -|= i - k;
            if (left == 0) return sorting.unstable(T, items, {}, T.isBefore);
        }
    }

    /// The edges of `active`, which is a part of them, between `top` and `bottom`, some of which begin or end between the two.
    fn cut(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64, active: []const u32) Allocator.Error!void {
        if (active.len > most_exact) return self.counted(rule, @intFromFloat(top), active);
        // Nothing to cut: no line of edges in this row has to do with another.
        if (self.chained(rule, top, bottom, active)) return;
        self.cuts.clearRetainingCapacity();
        for (active) |i| {
            const edge = &self.edges.items[i];
            if (edge.top > top) try self.cuts.append(self.allocator, edge.top);
            if (edge.bottom < bottom) try self.cuts.append(self.allocator, edge.bottom);
        }
        if (self.cuts.items.len <= most_cuts) {
            std.sort.insertion(f64, self.cuts.items, {}, std.sort.asc(f64));
            var from = top;
            for (self.cuts.items) |at| {
                if (at <= from) continue;
                try self.piece(rule, from, at, active);
                from = at;
            }
            if (from < bottom) try self.piece(rule, from, bottom, active);
            return;
        }
        for (0..most_cuts) |i| {
            const from = top + @as(f64, @floatFromInt(i)) / most_cuts;
            try self.piece(rule, from, from + 1.0 / @as(f64, most_cuts), active);
        }
    }

    /// The row `y` of so many edges that nobody sees one of them: at some heights in it, how many go which way before each place of some to a pixel. The time for it goes with how many there are,
    /// however they lie, and that is bounded by what a page has the time to draw.
    fn counted(self: *Scan, rule: dl.FillRule, y: usize, active: []const u32) Allocator.Error!void {
        const width = self.box.width();
        const places = width * across_pixel;
        if (self.counts.len < places + 1) {
            const more = try self.allocator.alloc(i32, places + 1);
            @memset(more, 0);
            self.allocator.free(self.counts);
            self.counts = more;
        }
        const counts = self.counts[0 .. places + 1];
        const cells = self.cells;
        const heights = std.math.clamp(most_heights * most_sorted / active.len, least_heights, most_heights);
        const each = 1 / @as(f32, @floatFromInt(across_pixel * heights));
        for (0..heights) |i| {
            const at = @as(f64, @floatFromInt(y)) + (@as(f64, @floatFromInt(i)) + 0.5) / @as(f64, @floatFromInt(heights));
            var first = places;
            var last: usize = 0;
            for (active) |index| {
                const edge = &self.edges.items[index];
                if (edge.top > at or edge.bottom <= at) continue;
                const place = @min(places, @as(usize, @intFromFloat(@max(0, @min(edge.at(at), self.width)) * across_pixel + 0.5)));
                counts[place] += edge.way;
                first = @min(first, place);
                last = @max(last, place);
            }
            var winding: i32 = 0;
            var was_inside = false;
            var place = first;
            while (place <= last) : (place += 1) {
                if (counts[place] == 0) {
                    // Most of them are nothing.
                    while (place + 16 <= last and @reduce(.Or, @as(@Vector(16, i32), counts[place..][0..16].*)) == 0) place += 16;
                    if (counts[place] == 0) continue;
                }
                winding += counts[place];
                counts[place] = 0;
                const is_inside = isInside(winding, rule);
                if (is_inside == was_inside) continue;
                was_inside = is_inside;
                // From here on there is more, or less, by what is right of it in its pixel, and by all of it in the next.
                const pixel = place / across_pixel;
                const beside: f32 = @floatFromInt(place % across_pixel);
                const sign: f32 = if (is_inside) each else -each;
                cells[pixel] += sign * (across_pixel - beside);
                cells[pixel + 1] += sign * beside;
            }
        }
        self.touch(0, width);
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
    fn chained(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64, given: []const u32) bool {
        const edges = self.edges.items;
        // In the order that they begin in.
        var order: [32]u32 = undefined;
        if (given.len > order.len) return false;
        for (given, 0..) |own, i| {
            const begins = @max(top, edges[own].top);
            var k = i;
            while (k > 0 and begins < @max(top, edges[order[k - 1]].top)) : (k -= 1) order[k] = order[k - 1];
            order[k] = own;
        }
        const active = order[0..given.len];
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

    /// What the edges of `active` add between `top` and `bottom`, which are in one row.
    fn piece(self: *Scan, rule: dl.FillRule, top: f64, bottom: f64, active: []const u32) Allocator.Error!void {
        self.pieces.clearRetainingCapacity();
        try self.pieces.ensureTotalCapacity(self.allocator, active.len);
        const middle = (top + bottom) / 2;
        for (active) |i| {
            const edge = &self.edges.items[i];
            if (edge.top > middle or edge.bottom <= middle) continue;
            self.pieces.appendAssumeCapacity(.{ .from = edge.at(@max(top, edge.top)), .to = edge.at(@min(bottom, edge.bottom)), .way = edge.way });
        }
        const pieces = self.pieces.items;
        sorted(Piece, pieces);
        if (bottom - top > least_piece) for (pieces[0..pieces.len -| 1], pieces[@min(1, pieces.len)..]) |*a, *b| {
            // Two that cross by more than a rounding are cut again, where they do.
            const before = b.from - a.from;
            const after = b.to - a.to;
            if (@min(before, after) >= -1.0 / 1024.0) continue;
            const part = std.math.clamp(before / (before - after), 0.125, 0.875);
            const at = top + (bottom - top) * part;
            try self.piece(rule, top, at, active);
            return self.piece(rule, at, bottom, active);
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
        const both = added(self.cells, self.width, one_end, other_end, whole) orelse return;
        self.touch(both[0], both[1]);
    }

    /// The same for a row that is `most` wide; and the first and the last of its `all` that changed.
    fn added(all: []f32, most: f64, one_end: f64, other_end: f64, whole: f32) ?[2]usize {
        var left = @min(one_end, other_end);
        var right = @max(one_end, other_end);
        var high = whole;
        if (left >= most) return null;
        if (right <= 0) {
            all[0] += high;
            return .{ 0, 0 };
        }
        // What of it is left of the box has all of the row right of it, and what is right of the box nothing.
        if (left < 0) {
            const outside: f32 = @floatCast(@as(f64, high) * -left / (right - left));
            all[0] += outside;
            high -= outside;
            left = 0;
        }
        if (right > most) {
            high = @floatCast(@as(f64, high) * (most - left) / (right - left));
            right = most;
        }
        const first: usize = @intFromFloat(left);
        const last: usize = geometry.up(right);
        const in: f32 = @floatCast(left - @as(f64, @floatFromInt(first)));
        const long: f32 = @floatCast(right - left);
        if (last <= first + 1) {
            // In one pixel: of this one is inside what is right of its middle, and all of the next.
            const middle = high * (in + long / 2);
            all[first] += high - middle;
            all[first + 1] += middle;
            return .{ first, first + 1 };
        }
        // Through several: of the first a triangle, of the last all but one, and between them each has as much more than the one before it.
        const each = high / long;
        const in_first = 1 - in;
        const in_last: f32 = @floatCast(right - @as(f64, @floatFromInt(last - 1)));
        const covered = each * in_first * in_first / 2;
        const second = each * (in_first + 0.5);
        const rest = each * in_last * in_last / 2;
        const cells = all[first .. last + 1];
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
        return .{ first, last };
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

/// How much of the pixel at `x`, `y` is inside of `points`, of 255, asked at 64 by 64 places in it.
fn asked(points: []const P, x: usize, y: usize, rule: dl.FillRule) i32 {
    var inside: u32 = 0;
    for (0..64) |j| {
        const at = @as(f64, @floatFromInt(y)) + (@as(f64, @floatFromInt(j)) + 0.5) / 64;
        // Where each edge is at that height, by the first of the places that is right of it.
        var changes: [65]i32 = @splat(0);
        for (points, 0..) |a, k| {
            const b = points[(k + 1) % points.len];
            if ((a.y <= at) == (b.y <= at)) continue;
            const place = (a.x + (b.x - a.x) * (at - a.y) / (b.y - a.y) - @as(f64, @floatFromInt(x))) * 64;
            changes[@intFromFloat(@ceil(std.math.clamp(place - 0.5, 0, 64)))] += if (a.y < b.y) 1 else -1;
        }
        var winding: i32 = 0;
        for (changes[0..64]) |change| {
            winding += change;
            inside += @intFromBool(Scan.isInside(winding, rule));
        }
    }
    return @intCast((inside * 255 + 2048) / 4096);
}

test "very many edges in a place are counted, and beside a row of fewer, which is exact, nobody sees it" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    // Lines from one end of the picture to the other, back and forth: from the fourth row on it has some more, and from there on they are counted. The sides of a box are around them, between pixels.
    const few = Scan.most_exact - 10;
    const more = 20;
    for ([_]dl.FillRule{ .nonzero, .evenodd }) |rule| for ([_]usize{ 0, Scan.most_sorted }) |as_well| {
        const count = few + more + as_well;
        const points = try testing.allocator.alloc(P, count + 4);
        defer testing.allocator.free(points);
        for (points[0..count], 0..) |*p, i| p.* = .{ .x = 1.5 + random.float(f64) * 6, .y = if (i & 1 != 0) 9 else if (i < more) 4 else -1 };
        points[count..][0..4].* = .{ .{ .x = 9.53, .y = -1 }, .{ .x = 9.53, .y = 7.47 }, .{ .x = 0.47, .y = 7.47 }, .{ .x = 0.47, .y = -1 } };
        const picture = try told(&.{points}, 12, 8, rule);
        for (0..8) |y| for (0..12) |x| {
            const want = asked(points, x, y, rule);
            const off = @abs(want - picture.amounts[y * 12 + x]);
            // The sides of the box go straight down through both kinds of rows; between them is a grey of hundreds of lines in each pixel, where an exact row is cut at no more than 32 heights
            // and one of thousands is asked at 16.
            const is_side = y != 7 and (x == 0 or x == 9);
            if (off <= @as(u32, if (is_side) 3 else if (as_well == 0) 8 else 40)) continue;
            std.debug.print("{d}, {d}: {d} for {d}, {any}, {d} edges\n", .{ x, y, picture.amounts[y * 12 + x], want, rule, count });
            return error.TestUnexpectedResult;
        };
    };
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

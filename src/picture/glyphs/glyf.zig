//! Outlines of TrueType: `glyf` and `loca` (OpenType 1.9.1, "TrueType outlines"). A letter is some contours of points, of which those that are not on the
//! curve are what it bends to; or it is made of other letters, each moved and scaled.

const std = @import("std");
const bytes = @import("bytes.zig");
const outlines = @import("outline.zig");
const variations = @import("variations.zig");
const Allocator = std.mem.Allocator;
const Error = bytes.Error || Allocator.Error;
const Cursor = bytes.Cursor;

/// A point in units of the font, y up.
const Dot = struct { x: f32, y: f32, on: bool, ends: bool };
const Dots = std.ArrayList(Dot);
const Move = struct { x: f32 = 0, y: f32 = 0 };

/// What one letter may be made of, whatever a file says: letters in letters, how deep, and points. (The largest letter of Noto Sans CJK has 700 points.)
const most_parts = 512;
const most_depth = 16;
const most_dots = 1 << 17;
/// What it may take to read what a place on the axes does to it, in looks at a point.
const most_looks = 1 << 23;

pub const Table = struct {
    glyf: []const u8,
    loca: []const u8,
    /// The places in `loca` have four bytes.
    is_long: bool,
    count: u32,
    /// The first of a letter's horizontal metrics are of four bytes, so many of them, and the others of two (`hmtx`).
    hmtx: []const u8 = &.{},
    metrics: u32 = 0,
    /// What the places on the axes do to the points (variable fonts).
    gvar: []const u8 = &.{},

    /// Adds the letter, as it is at `place`, to `out`. `scratch` is for as long as this takes.
    pub fn outline(self: *const Table, scratch: Allocator, allocator: Allocator, glyph: u32, place: *const variations.Place, placing: *const outlines.Placing, out: *outlines.Outline) Error!void {
        var loader: Loader = .{ .table = self, .scratch = scratch, .place = if (self.gvar.len == 0 or place.isOwn()) null else place };
        defer loader.dots.deinit(scratch);
        const edges = try loader.load(glyph, 0) orelse return;
        var first: usize = 0;
        for (loader.dots.items, 0..) |*dot, i| {
            // It stands where `hmtx` has its left edge, wherever its own numbers begin: so do FreeType and CoreText.
            dot.x -= edges.left;
            if (!dot.ends) continue;
            try contour(allocator, loader.dots.items[first .. i + 1], placing, out);
            first = i + 1;
        }
    }

    /// How much wider the letter is at `place` than the font says, by its own outline.
    pub fn widthDelta(self: *const Table, scratch: Allocator, glyph: u32, place: *const variations.Place) Error!f32 {
        var loader: Loader = .{ .table = self, .scratch = scratch, .place = place };
        const data = try self.dataOf(glyph);
        const contours = if (data.len == 0) 0 else try bytes.i16At(data, 0);
        const count: usize = if (contours > 0) @as(usize, try bytes.u16At(data, 8 + 2 * @as(usize, @intCast(contours)))) + 1 else if (contours < 0) try partsOf(data) else 0;
        const moves = try loader.movesOf(glyph, &.{}, count) orelse return 0;
        defer scratch.free(moves);
        return moves[count + 1].x - moves[count].x;
    }

    fn partsOf(data: []const u8) bytes.Error!usize {
        var c: Cursor = .{ .data = data, .at = 10 };
        var count: usize = 1;
        while (true) : (count += 1) {
            const flags = try c.next(u16);
            try c.skip(@as(usize, if (flags & 0x1 != 0) 6 else 4) + @as(usize, if (flags & 0x8 != 0) 2 else if (flags & 0x40 != 0) 4 else if (flags & 0x80 != 0) 8 else 0));
            if (flags & 0x20 == 0) return count;
        }
    }

    /// Where a letter begins and where the next one does, in the font's own letters.
    fn edgesOf(self: *const Table, glyph: u32, least: i16) Edges {
        const begins: f32 = @floatFromInt(least);
        if (self.metrics == 0) return .{ .left = 0, .right = 0 };
        const bearing = bytes.i16At(self.hmtx, if (glyph < self.metrics) 4 * @as(usize, glyph) + 2 else 4 * @as(usize, self.metrics) + 2 * @as(usize, glyph - self.metrics)) catch least;
        const advance = bytes.u16At(self.hmtx, 4 * @as(usize, @min(glyph, self.metrics - 1))) catch 0;
        const left = begins - @as(f32, @floatFromInt(bearing));
        return .{ .left = left, .right = left + @as(f32, @floatFromInt(advance)) };
    }

    /// A letter as the file has it.
    pub fn dataOf(self: *const Table, glyph: u32) bytes.Error![]const u8 {
        if (glyph >= self.count) return error.BadFont;
        const at: usize = glyph;
        const first: usize, const last: usize = if (self.is_long)
            .{ try bytes.u32At(self.loca, 4 * at), try bytes.u32At(self.loca, 4 * at + 4) }
        else
            .{ 2 * @as(usize, try bytes.u16At(self.loca, 2 * at)), 2 * @as(usize, try bytes.u16At(self.loca, 2 * at + 2)) };
        if (last < first) return error.BadFont;
        return bytes.some(self.glyf, first, last - first);
    }
};

const Edges = struct { left: f32, right: f32 };

const Loader = struct {
    table: *const Table,
    scratch: Allocator,
    /// Null for the font's own letters.
    place: ?*const variations.Place,
    dots: Dots = .empty,
    parts: usize = 0,
    looks: usize = 0,

    /// The points of `glyph` behind those that there are: where it begins and ends, null for one with nothing to see.
    fn load(self: *Loader, glyph: u32, depth: usize) Error!?Edges {
        self.parts += 1;
        if (self.parts > most_parts or depth > most_depth) return error.BadFont;
        const data = try self.table.dataOf(glyph);
        if (data.len == 0) return null;
        const contours = try bytes.i16At(data, 0);
        var edges = self.table.edgesOf(glyph, try bytes.i16At(data, 2));
        if (contours < 0) try self.composite(data, glyph, depth, &edges) else try self.simple(data, glyph, @intCast(contours), &edges);
        return edges;
    }

    fn simple(self: *Loader, data: []const u8, glyph: u32, contours: usize, edges: *Edges) Error!void {
        if (contours == 0) return;
        const scratch = self.scratch;
        const ends = try bytes.some(data, 10, 2 * contours);
        const count = @as(usize, try bytes.u16At(ends, 2 * contours - 2)) + 1;
        if (self.dots.items.len + count > most_dots) return error.BadFont;
        var c: Cursor = .{ .data = data, .at = 10 + 2 * contours };
        // (The instructions, which nobody follows here.)
        try c.skip(try c.next(u16));
        const own = try self.dots.addManyAsSlice(scratch, count);
        const flags = try scratch.alloc(u8, count);
        defer scratch.free(flags);
        var i: usize = 0;
        while (i < count) {
            const flag = try c.next(u8);
            const times = if (flag & repeats != 0) @as(usize, try c.next(u8)) + 1 else 1;
            if (times > count - i) return error.BadFont;
            @memset(flags[i..][0..times], flag);
            i += times;
        }
        var x: i32 = 0;
        for (own, flags) |*dot, flag| {
            x += if (flag & x_short != 0) short: {
                const by: i32 = try c.next(u8);
                break :short if (flag & x_same != 0) by else -by;
            } else if (flag & x_same != 0) 0 else try c.next(i16);
            dot.* = .{ .x = @floatFromInt(x), .y = 0, .on = flag & on_curve != 0, .ends = false };
        }
        var y: i32 = 0;
        for (own, flags) |*dot, flag| {
            y += if (flag & y_short != 0) short: {
                const by: i32 = try c.next(u8);
                break :short if (flag & y_same != 0) by else -by;
            } else if (flag & y_same != 0) 0 else try c.next(i16);
            dot.y = @floatFromInt(y);
        }
        var before: usize = 0;
        for (0..contours) |k| {
            const last: usize = try bytes.u16At(ends, 2 * k);
            if (last >= count or (k > 0 and last < before)) return error.BadFont;
            own[last].ends = true;
            before = last;
        }
        own[count - 1].ends = true;
        const moves = try self.movesOf(glyph, own, count) orelse return;
        defer scratch.free(moves);
        for (own, moves[0..count]) |*dot, move| {
            dot.x += move.x;
            dot.y += move.y;
        }
        edges.left += moves[count].x;
        edges.right += moves[count + 1].x;
    }

    const on_curve = 1;
    const x_short = 2;
    const y_short = 4;
    const repeats = 8;
    const x_same = 16;
    const y_same = 32;

    fn composite(self: *Loader, data: []const u8, glyph: u32, depth: usize, edges: *Edges) Error!void {
        var c: Cursor = .{ .data = data, .at = 10 };
        const from = self.dots.items.len;
        // (Each part is moved as a point is.)
        const count = if (self.place == null) 0 else try Table.partsOf(data);
        const moves = try self.movesOf(glyph, &.{}, count);
        defer if (moves) |all| self.scratch.free(all);
        if (moves) |all| {
            edges.left += all[count].x;
            edges.right += all[count + 1].x;
        }
        var i: usize = 0;
        while (true) : (i += 1) {
            const flags = try c.next(u16);
            const other = try c.next(u16);
            const words = flags & 0x1 != 0;
            // Two numbers to move it by, or a point of what there is and one of it that are to be the same.
            const is_moved = flags & 0x2 != 0;
            const a: i32, const b: i32 = if (is_moved)
                (if (words) .{ try c.next(i16), try c.next(i16) } else .{ try c.next(i8), try c.next(i8) })
            else if (words) .{ try c.next(u16), try c.next(u16) } else .{ try c.next(u8), try c.next(u8) };
            var m: [4]f32 = .{ 1, 0, 0, 1 };
            if (flags & 0x8 != 0) {
                m[0] = try scale(&c);
                m[3] = m[0];
            } else if (flags & 0x40 != 0) {
                m[0] = try scale(&c);
                m[3] = try scale(&c);
            } else if (flags & 0x80 != 0) for (&m) |*n| {
                n.* = try scale(&c);
            };
            const first = self.dots.items.len;
            const its = try self.load(other, depth + 1);
            // USE_MY_METRICS: it begins and ends where this part does.
            if (flags & 0x200 != 0) if (its) |part| {
                edges.* = part;
            };
            const own = self.dots.items[first..];
            for (own) |*dot| {
                const x = m[0] * dot.x + m[2] * dot.y;
                const y = m[1] * dot.x + m[3] * dot.y;
                dot.x = x;
                dot.y = y;
            }
            var x: f32 = 0;
            var y: f32 = 0;
            if (is_moved) {
                x = @floatFromInt(a);
                y = @floatFromInt(b);
                if (moves) |all| {
                    x += all[i].x;
                    y += all[i].y;
                }
                // SCALED_COMPONENT_OFFSET, and not UNSCALED_: the way is scaled with it.
                if (flags & 0x1800 == 0x800) {
                    x *= @sqrt(m[0] * m[0] + m[1] * m[1]);
                    y *= @sqrt(m[2] * m[2] + m[3] * m[3]);
                }
            } else {
                const all = self.dots.items[from..first];
                if (a >= all.len or b >= own.len) return error.BadFont;
                x = all[@intCast(a)].x - own[@intCast(b)].x;
                y = all[@intCast(a)].y - own[@intCast(b)].y;
            }
            for (own) |*dot| {
                dot.x += x;
                dot.y += y;
            }
            if (flags & 0x20 == 0) return;
        }
    }

    /// How far the place on the axes moves each of the `count` points of a letter, which are `own` or its parts, and four more: where it begins, where the next one
    /// does, and the same down (OpenType 1.9.1, "gvar"). Null where nothing moves.
    fn movesOf(self: *Loader, glyph: u32, own: []const Dot, count: usize) Error!?[]Move {
        const place = self.place orelse return null;
        const gvar = self.table.gvar;
        if (try bytes.u16At(gvar, 4) != place.count or glyph >= try bytes.u16At(gvar, 12)) return null;
        const at: usize = glyph;
        const first: usize, const last: usize = if (try bytes.u16At(gvar, 14) & 1 != 0)
            .{ try bytes.u32At(gvar, 20 + 4 * at), try bytes.u32At(gvar, 24 + 4 * at) }
        else
            .{ 2 * @as(usize, try bytes.u16At(gvar, 20 + 2 * at)), 2 * @as(usize, try bytes.u16At(gvar, 22 + 2 * at)) };
        if (last <= first) return null;
        const axes = place.count;
        const shared = try bytes.some(gvar, try bytes.u32At(gvar, 8), 2 * axes * @as(usize, try bytes.u16At(gvar, 6)));
        const data = try bytes.some(try bytes.from(gvar, try bytes.u32At(gvar, 16)), first, last - first);

        const scratch = self.scratch;
        const all = try scratch.alloc(Move, count + 4);
        errdefer scratch.free(all);
        @memset(all, .{});
        // What one region adds, and which points it says that of.
        const one = try scratch.alloc(Move, count + 4);
        defer scratch.free(one);
        const said = try scratch.alloc(bool, count + 4);
        defer scratch.free(said);
        const common = try scratch.alloc(u16, count + 4);
        defer scratch.free(common);
        const private = try scratch.alloc(u16, count + 4);
        defer scratch.free(private);

        const flags = try bytes.u16At(data, 0);
        var heads: Cursor = .{ .data = data, .at = 4 };
        var body: Cursor = .{ .data = data, .at = try bytes.u16At(data, 2) };
        const for_all = if (flags & 0x8000 != 0) try pointsOf(&body, common) else null;
        for (0..flags & 0x0FFF) |_| {
            const size = try heads.next(u16);
            const index = try heads.next(u16);
            const peak = if (index & 0x8000 != 0) try heads.take(2 * axes) else try bytes.some(shared, 2 * axes * @as(usize, index & 0x0FFF), 2 * axes);
            const edges: ?[]const u8 = if (index & 0x4000 != 0) try heads.take(4 * axes) else null;
            var c: Cursor = .{ .data = try body.take(size) };
            var counts: f32 = 1;
            for (place.at[0..axes], 0..) |now, axis| {
                const middle = try bytes.i16At(peak, 2 * axis);
                const from, const to = if (edges) |both| .{ try bytes.i16At(both, 2 * axis), try bytes.i16At(both, 2 * (axes + axis)) } else .{ @min(middle, 0), @max(middle, 0) };
                counts *= variations.share(from, middle, to, now);
            }
            if (counts == 0) continue;
            self.looks += 2 * (count + 4);
            if (self.looks > most_looks) return error.BadFont;
            const points = if (index & 0x2000 != 0) try pointsOf(&c, private) else for_all;
            const deltas = if (points) |some| some.len else count + 4;
            @memset(one, .{});
            var x: Deltas = .{ .c = &c };
            for (0..deltas) |i| {
                const by = try x.next();
                const point = if (points) |some| some[i] else i;
                if (point < one.len) one[point].x = by;
            }
            var y: Deltas = .{ .c = &c };
            for (0..deltas) |i| {
                const by = try y.next();
                const point = if (points) |some| some[i] else i;
                if (point < one.len) one[point].y = by;
            }
            if (points) |some| if (own.len != 0) {
                @memset(said, false);
                for (some) |point| if (point < said.len) {
                    said[point] = true;
                };
                between(own, one[0..own.len], said[0..own.len]);
            };
            for (all, one) |*to, by| to.* = .{ .x = to.x + counts * by.x, .y = to.y + counts * by.y };
        }
        return all;
    }

    /// The numbers of points that a region is about: null for all of them.
    fn pointsOf(c: *Cursor, out: []u16) bytes.Error!?[]const u16 {
        const low: usize = try c.next(u8);
        if (low == 0) return null;
        const count = if (low & 0x80 != 0) (low & 0x7F) << 8 | try c.next(u8) else low;
        if (count > out.len) return error.BadFont;
        var number: u16 = 0;
        var i: usize = 0;
        while (i < count) {
            const control = try c.next(u8);
            const run = @as(usize, control & 0x7F) + 1;
            if (run > count - i) return error.BadFont;
            for (out[i..][0..run]) |*to| {
                number +%= if (control & 0x80 != 0) try c.next(u16) else try c.next(u8);
                to.* = number;
            }
            i += run;
        }
        return out[0..count];
    }

    /// Numbers in runs of the same size.
    const Deltas = struct {
        c: *Cursor,
        left: usize = 0,
        size: u8 = 0,

        fn next(self: *Deltas) bytes.Error!f32 {
            if (self.left == 0) {
                const control = try self.c.next(u8);
                self.left = @as(usize, control & 0x3F) + 1;
                self.size = control >> 6;
            }
            self.left -= 1;
            return switch (self.size) {
                0 => @floatFromInt(try self.c.next(i8)),
                1 => @floatFromInt(try self.c.next(i16)),
                2 => 0,
                else => @floatFromInt(try self.c.next(i32)),
            };
        }
    };

    /// The points that a region says nothing of go with those next to them on their contour that it says something of ("Inferred deltas for un-referenced point numbers").
    fn between(own: []const Dot, moves: []Move, said: []const bool) void {
        var first: usize = 0;
        for (own, 0..) |dot, i| if (dot.ends) {
            for ([_]bool{ true, false }) |is_x| onContour(own[first .. i + 1], moves[first .. i + 1], said[first .. i + 1], is_x);
            first = i + 1;
        };
    }

    fn onContour(own: []const Dot, moves: []Move, said: []const bool, is_x: bool) void {
        const begin = std.mem.indexOfScalar(bool, said, true) orelse return;
        const at = struct {
            fn at(dot: *const Dot, x: bool) f32 {
                return if (x) dot.x else dot.y;
            }
            fn by(move: *Move, x: bool) *f32 {
                return if (x) &move.x else &move.y;
            }
        };
        var before = begin;
        var k: usize = 1;
        while (k <= own.len) : (k += 1) {
            const now = (begin + k) % own.len;
            if (!said[now]) continue;
            // Those from `before` to `now`, around the end of the contour too.
            const from: [2]f32 = .{ at.at(&own[before], is_x), at.at(&own[now], is_x) };
            const by: [2]f32 = .{ at.by(&moves[before], is_x).*, at.by(&moves[now], is_x).* };
            const low: usize = if (from[0] <= from[1]) 0 else 1;
            var i = (before + 1) % own.len;
            while (i != now) : (i = (i + 1) % own.len) {
                const place = at.at(&own[i], is_x);
                at.by(&moves[i], is_x).* = if (from[0] == from[1])
                    (if (by[0] == by[1]) by[0] else 0)
                else if (place <= from[low]) by[low] else if (place >= from[1 - low]) by[1 - low] else by[0] + (by[1] - by[0]) * (place - from[0]) / (from[1] - from[0]);
            }
            before = now;
        }
    }

    fn scale(c: *Cursor) bytes.Error!f32 {
        return @as(f32, @floatFromInt(try c.next(i16))) / 16384;
    }
};

/// One contour: a curve of the second order for each point that is off it, whose ends are its neighbours, or halfway to one that is off it too.
fn contour(allocator: Allocator, dots: []const Dot, placing: *const outlines.Placing, out: *outlines.Outline) Allocator.Error!void {
    // (A point alone is an anchor, for who puts a letter to it.)
    if (dots.len < 2) return;
    const begin = for (dots, 0..) |dot, i| {
        if (dot.on) break i;
    } else null;
    const start = if (begin) |i| .{ dots[i].x, dots[i].y } else .{ (dots[0].x + dots[dots.len - 1].x) / 2, (dots[0].y + dots[dots.len - 1].y) / 2 };
    try out.add(allocator, .move, &.{placing.at(start[0], start[1])});
    var bend: ?*const Dot = null;
    // From the point after the one that it begins at, once around; that one is the end of the last.
    for (if (begin == null) 0 else 1..dots.len) |k| {
        const dot = &dots[((begin orelse 0) + k) % dots.len];
        if (dot.on) {
            const end = placing.at(dot.x, dot.y);
            if (bend) |b| try out.add(allocator, .quad, &.{ placing.at(b.x, b.y), end }) else try out.add(allocator, .line, &.{end});
            bend = null;
        } else {
            if (bend) |b| try out.add(allocator, .quad, &.{ placing.at(b.x, b.y), placing.at((b.x + dot.x) / 2, (b.y + dot.y) / 2) });
            bend = dot;
        }
    }
    if (bend) |b| try out.add(allocator, .quad, &.{ placing.at(b.x, b.y), placing.at(start[0], start[1]) });
    try out.add(allocator, .close, &.{});
}

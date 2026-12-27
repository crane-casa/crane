//! Outlines of TrueType: `glyf` and `loca` (OpenType 1.9.1, "TrueType outlines"). A letter is some contours of points, of which those that are not on the
//! curve are what it bends to; or it is made of other letters, each moved and scaled.

const std = @import("std");
const bytes = @import("bytes.zig");
const outlines = @import("outline.zig");
const Allocator = std.mem.Allocator;
const Error = bytes.Error || Allocator.Error;
const Cursor = bytes.Cursor;

/// A point in units of the font, y up.
const Dot = struct { x: f32, y: f32, on: bool, ends: bool };
const Dots = std.ArrayList(Dot);

/// What one letter may be made of, whatever a file says: letters in letters, how deep, and points. (The largest letter of Noto Sans CJK has 700 points.)
const most_parts = 512;
const most_depth = 16;
const most_dots = 1 << 17;

pub const Table = struct {
    glyf: []const u8,
    loca: []const u8,
    /// The places in `loca` have four bytes.
    is_long: bool,
    count: u32,
    /// The first of a letter's horizontal metrics are of four bytes, so many of them, and the others of two (`hmtx`).
    hmtx: []const u8 = &.{},
    metrics: u32 = 0,

    /// Adds the letter to `out`. `scratch` is for as long as this takes.
    pub fn outline(self: *const Table, scratch: Allocator, allocator: Allocator, glyph: u32, placing: *const outlines.Placing, out: *outlines.Outline) Error!void {
        var dots: Dots = .empty;
        defer dots.deinit(scratch);
        var parts: usize = 0;
        const least = try self.load(scratch, glyph, 0, &parts, &dots) orelse return;
        // It stands where `hmtx` has its left edge, wherever its own numbers begin: so do FreeType and CoreText.
        const shift = @as(f32, @floatFromInt(self.bearingOf(glyph) orelse least)) - @as(f32, @floatFromInt(least));
        var first: usize = 0;
        for (dots.items, 0..) |*dot, i| {
            dot.x += shift;
            if (!dot.ends) continue;
            try contour(allocator, dots.items[first .. i + 1], placing, out);
            first = i + 1;
        }
    }

    fn bearingOf(self: *const Table, glyph: u32) ?i16 {
        if (self.metrics == 0) return null;
        return bytes.i16At(self.hmtx, if (glyph < self.metrics) 4 * @as(usize, glyph) + 2 else 4 * @as(usize, self.metrics) + 2 * @as(usize, glyph - self.metrics)) catch null;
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

    /// The points of `glyph` into `dots`: the least x that it says itself, null for one with nothing to see.
    fn load(self: *const Table, scratch: Allocator, glyph: u32, depth: usize, parts: *usize, dots: *Dots) Error!?i16 {
        parts.* += 1;
        if (parts.* > most_parts or depth > most_depth) return error.BadFont;
        const data = try self.dataOf(glyph);
        if (data.len == 0) return null;
        const contours = try bytes.i16At(data, 0);
        const least = try bytes.i16At(data, 2);
        if (contours < 0) try self.composite(scratch, data, depth, parts, dots) else try simple(scratch, data, @intCast(contours), dots);
        return least;
    }

    fn simple(scratch: Allocator, data: []const u8, contours: usize, dots: *Dots) Error!void {
        if (contours == 0) return;
        const ends = try bytes.some(data, 10, 2 * contours);
        const count = @as(usize, try bytes.u16At(ends, 2 * contours - 2)) + 1;
        const from = dots.items.len;
        if (from + count > most_dots) return error.BadFont;
        var c: Cursor = .{ .data = data, .at = 10 + 2 * contours };
        // (The instructions, which nobody follows here.)
        try c.skip(try c.next(u16));
        const own = try dots.addManyAsSlice(scratch, count);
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
    }

    const on_curve = 1;
    const x_short = 2;
    const y_short = 4;
    const repeats = 8;
    const x_same = 16;
    const y_same = 32;

    fn composite(self: *const Table, scratch: Allocator, data: []const u8, depth: usize, parts: *usize, dots: *Dots) Error!void {
        var c: Cursor = .{ .data = data, .at = 10 };
        const from = dots.items.len;
        while (true) {
            const flags = try c.next(u16);
            const glyph = try c.next(u16);
            const words = flags & 0x1 != 0;
            // Two numbers to move it by, or a point of what there is and one of it that are to be the same.
            const moves = flags & 0x2 != 0;
            const a: i32, const b: i32 = if (moves)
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
            const first = dots.items.len;
            _ = try self.load(scratch, glyph, depth + 1, parts, dots);
            const own = dots.items[first..];
            for (own) |*dot| dot.* = .{ .x = m[0] * dot.x + m[2] * dot.y, .y = m[1] * dot.x + m[3] * dot.y, .on = dot.on, .ends = dot.ends };
            var x: f32 = 0;
            var y: f32 = 0;
            if (moves) {
                x = @floatFromInt(a);
                y = @floatFromInt(b);
                // SCALED_COMPONENT_OFFSET, and not UNSCALED_: the way is scaled with it.
                if (flags & 0x1800 == 0x800) {
                    x *= @sqrt(m[0] * m[0] + m[1] * m[1]);
                    y *= @sqrt(m[2] * m[2] + m[3] * m[3]);
                }
            } else {
                const all = dots.items[from..first];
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

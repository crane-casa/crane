//! A small TrueType font made of outlines: what a document has of a page's fonts. It has the seven tables that a PDF's reader wants (ISO 32000-2, 9.9.1) and no hints, no names and no
//! table of characters, for the document says those itself.
//!
//! TrueType bends to one point alone. A curve that bends to two, as PostScript's do, is written as a few of the others, none of which is farther from it than a quarter of a unit; the
//! fonts that have them have a thousand units to the em mostly, and get twice as many here.

const std = @import("std");
const glyphs = @import("glyphs");
const dl = @import("display_list");
const Allocator = std.mem.Allocator;

pub const Letter = struct {
    /// In units of the new font, y down, its origin at 0, 0.
    outline: glyphs.Outline,
    /// In units.
    advance: f32,
};

/// How many units the em has in a font made of one that has `units`: a multiple of those, so that its whole numbers are whole.
pub fn unitsFor(units: f32) u16 {
    if (!(units >= 16 and units <= 16384)) return 2048;
    return @intFromFloat(units * @ceil(@min(2000, 16384 - units) / units));
}

/// How far a curve of the new font may be from the one it is made of.
const near = 0.25;
/// (`glyf` has 16 bits for a place, and as many for how far it is from the one before.)
const farthest = 16_000;

const Bytes = std.ArrayList(u8);

fn int(allocator: Allocator, out: *Bytes, comptime T: type, value: T) Allocator.Error!void {
    try out.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToBig(T, value)));
}

/// From where to where what a font has is, y up.
const Box = struct {
    left: i16 = std.math.maxInt(i16),
    low: i16 = std.math.maxInt(i16),
    right: i16 = std.math.minInt(i16),
    high: i16 = std.math.minInt(i16),

    fn take(self: *Box, other: Box) void {
        self.* = .{ .left = @min(self.left, other.left), .low = @min(self.low, other.low), .right = @max(self.right, other.right), .high = @max(self.high, other.high) };
    }

    fn numbers(self: Box) [4]i16 {
        return if (self.left > self.right) @splat(0) else .{ self.left, self.low, self.right, self.high };
    }
};

pub const Made = struct {
    /// The file, the caller's.
    bytes: []u8,
    /// Left, low, right, high.
    box: [4]i16,
};

/// The font of `letters`, the first of which stands for what is missing. At most 65,535 of them.
pub fn make(allocator: Allocator, letters: []const Letter, units: u16, ascent: f32, descent: f32) Allocator.Error!Made {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var glyf: Bytes = .empty;
    var starts: std.ArrayList(u32) = .empty;
    var hmtx: Bytes = .empty;
    var all: Box = .{};
    var most: struct { points: u16 = 0, contours: u16 = 0, advance: u16 = 0 } = .{};
    var contour: Contours = .{};
    for (letters) |*letter| {
        try starts.append(arena, @intCast(glyf.items.len));
        try contour.of(arena, &letter.outline);
        const advance: u16 = @intFromFloat(std.math.clamp(@round(letter.advance), 0, 65535));
        most.advance = @max(most.advance, advance);
        try int(arena, &hmtx, u16, advance);
        if (contour.ends.items.len == 0) {
            try int(arena, &hmtx, i16, 0);
            continue;
        }
        const box = try contour.write(arena, &glyf);
        try int(arena, &hmtx, i16, box.left);
        all.take(box);
        most.points = @max(most.points, @as(u16, @intCast(contour.points.items.len)));
        most.contours = @max(most.contours, @as(u16, @intCast(contour.ends.items.len)));
        // (Half of where each begins is written.)
        if (glyf.items.len % 2 != 0) try glyf.append(arena, 0);
    }
    try starts.append(arena, @intCast(glyf.items.len));
    const is_long = glyf.items.len > 2 * 0xFFFF;
    var loca: Bytes = .empty;
    for (starts.items) |start| if (is_long) try int(arena, &loca, u32, start) else try int(arena, &loca, u16, @intCast(start / 2));

    const box = all.numbers();
    var head: Bytes = .empty;
    for ([_]u32{ 0x00010000, 0x00010000, 0, 0x5F0F3CF5 }) |n| try int(arena, &head, u32, n);
    // (The baseline is at 0. And when it was made nobody has to know.)
    for ([_]u16{ 1, units, 0, 0, 0, 0, 0, 0, 0, 0 }) |n| try int(arena, &head, u16, n);
    for (box) |n| try int(arena, &head, i16, n);
    for ([_]u16{ 0, 8, 2, @intFromBool(is_long), 0 }) |n| try int(arena, &head, u16, n);

    const scale: f32 = @floatFromInt(units);
    var hhea: Bytes = .empty;
    try int(arena, &hhea, u32, 0x00010000);
    for ([_]f32{ ascent * scale, -descent * scale, 0 }) |n| try int(arena, &hhea, i16, @intFromFloat(std.math.clamp(@round(n), -32768, 32767)));
    try int(arena, &hhea, u16, most.advance);
    for ([_]i16{ box[0], 0, box[2], 1, 0, 0, 0, 0, 0, 0, 0 }) |n| try int(arena, &hhea, i16, n);
    try int(arena, &hhea, u16, @intCast(letters.len));

    var maxp: Bytes = .empty;
    try int(arena, &maxp, u32, 0x00010000);
    for ([_]u16{ @intCast(letters.len), most.points, most.contours, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0 }) |n| try int(arena, &maxp, u16, n);

    return .{ .bytes = try file(allocator, &.{
        .{ "glyf", glyf.items },
        .{ "head", head.items },
        .{ "hhea", hhea.items },
        .{ "hmtx", hmtx.items },
        .{ "loca", loca.items },
        .{ "maxp", maxp.items },
    }), .box = box };
}

/// A letter as `glyf` has one: points that are on the outline or beside it, in parts that go around.
const Contours = struct {
    points: std.ArrayList(Point) = .empty,
    /// The last point of each.
    ends: std.ArrayList(u16) = .empty,

    const Point = struct { x: i16, y: i16, is_on: bool };

    fn of(self: *Contours, arena: Allocator, outline: *const glyphs.Outline) Allocator.Error!void {
        self.points.clearRetainingCapacity();
        self.ends.clearRetainingCapacity();
        var rest: []const dl.Point = outline.points.items;
        var here: dl.Point = .{};
        var start: usize = 0;
        for (outline.verbs.items) |verb| {
            const own = rest[0..verb.points()];
            rest = rest[own.len..];
            switch (verb) {
                .move => {
                    try self.end(arena, start);
                    start = self.points.items.len;
                    try self.put(arena, own[0], true);
                },
                .line => try self.put(arena, own[0], true),
                .quad => {
                    try self.put(arena, own[0], false);
                    try self.put(arena, own[1], true);
                },
                .cubic => try self.bend(arena, .{ here, own[0], own[1], own[2] }),
                .close => {},
                _ => {},
            }
            if (own.len != 0) here = own[own.len - 1];
        }
        try self.end(arena, start);
        // (More than a font can have of it: a letter that nobody would read.)
        if (self.points.items.len > 0xFFFF) {
            self.points.clearRetainingCapacity();
            self.ends.clearRetainingCapacity();
        }
    }

    /// The part that began at `start` is whole. One of fewer than three points has nothing in it.
    fn end(self: *Contours, arena: Allocator, start: usize) Allocator.Error!void {
        const points = &self.points;
        // It goes back to where it began by itself.
        while (points.items.len > start + 1) {
            const last = points.items[points.items.len - 1];
            if (!last.is_on or !std.meta.eql(last, points.items[start])) break;
            points.items.len -= 1;
        }
        if (points.items.len < start + 3) {
            points.items.len = start;
            return;
        }
        if (points.items.len <= 0xFFFF) try self.ends.append(arena, @intCast(points.items.len - 1));
    }

    fn put(self: *Contours, arena: Allocator, p: dl.Point, is_on: bool) Allocator.Error!void {
        const x = if (std.math.isFinite(p.x)) std.math.clamp(@round(p.x), -farthest, farthest) else 0;
        const y = if (std.math.isFinite(p.y)) std.math.clamp(@round(-p.y), -farthest, farthest) else 0;
        try self.points.append(arena, .{ .x = @intFromFloat(x), .y = @intFromFloat(y), .is_on = is_on });
    }

    /// A curve that bends to two points, as a few that bend to one.
    fn bend(self: *Contours, arena: Allocator, p: [4]dl.Point) Allocator.Error!void {
        // How far the one that bends to one point and is nearest to it is from it: with half of the length each, an eighth of that.
        const off = std.math.hypot(p[3].x - 3 * p[2].x + 3 * p[1].x - p[0].x, p[3].y - 3 * p[2].y + 3 * p[1].y - p[0].y) * @sqrt(3.0) / 36.0;
        const count: usize = if (off > near) @intFromFloat(@min(32, @ceil(std.math.cbrt(off / near)))) else 1;
        const part = 1 / @as(f32, @floatFromInt(count));
        var from = p[0];
        var way = Way.at(&p, 0);
        for (0..count) |i| {
            const t = if (i + 1 == count) 1 else part * @as(f32, @floatFromInt(i + 1));
            const to = if (i + 1 == count) p[3] else at(&p, t);
            const next = Way.at(&p, t);
            // The middle of the two points that the part's own ends point to, each half as far again.
            const third = part / 3;
            const a: dl.Point = .{ .x = from.x + way.x * third, .y = from.y + way.y * third };
            const b: dl.Point = .{ .x = to.x - next.x * third, .y = to.y - next.y * third };
            try self.put(arena, .{ .x = (3 * (a.x + b.x) - from.x - to.x) / 4, .y = (3 * (a.y + b.y) - from.y - to.y) / 4 }, false);
            try self.put(arena, to, true);
            from = to;
            way = next;
        }
    }

    fn at(p: *const [4]dl.Point, t: f32) dl.Point {
        const u = 1 - t;
        const by = [4]f32{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t };
        var out: dl.Point = .{};
        for (p, by) |own, part| out = .{ .x = out.x + own.x * part, .y = out.y + own.y * part };
        return out;
    }

    /// How a curve goes at `t`, three times what is between its points there.
    const Way = struct {
        fn at(p: *const [4]dl.Point, t: f32) dl.Point {
            const u = 1 - t;
            const by = [3]f32{ 3 * u * u, 6 * u * t, 3 * t * t };
            var out: dl.Point = .{};
            for (p[0..3], p[1..4], by) |a, b, part| out = .{ .x = out.x + (b.x - a.x) * part, .y = out.y + (b.y - a.y) * part };
            return out;
        }
    };

    fn write(self: *const Contours, arena: Allocator, out: *Bytes) Allocator.Error!Box {
        const points = self.points.items;
        var box: Box = .{};
        for (points) |p| box.take(.{ .left = p.x, .low = p.y, .right = p.x, .high = p.y });
        try int(arena, out, i16, @intCast(self.ends.items.len));
        for (box.numbers()) |n| try int(arena, out, i16, n);
        for (self.ends.items) |last| try int(arena, out, u16, last);
        // No instructions.
        try int(arena, out, u16, 0);
        // For each point which of the two numbers are one byte, or as before.
        var before: Point = .{ .x = 0, .y = 0, .is_on = true };
        for (points) |p| {
            const flag: u8 = @intFromBool(p.is_on) | flagOf(p.x - before.x) << 1 | flagOf(p.y - before.y) << 2;
            try out.append(arena, flag);
            before = p;
        }
        inline for (.{ "x", "y" }) |axis| {
            var last: i16 = 0;
            for (points) |p| {
                const by = @field(p, axis) - last;
                last = @field(p, axis);
                if (by == 0) continue;
                if (@abs(by) < 256) try out.append(arena, @intCast(@abs(by))) else try int(arena, out, i16, by);
            }
        }
        return box;
    }

    /// Of the bits of a number of one axis, 1 and 8 apart from one another: one byte; and of that, that it is positive, or else that there is none.
    fn flagOf(by: i16) u8 {
        if (by == 0) return 8;
        if (@abs(by) >= 256) return 0;
        return if (by > 0) 9 else 1;
    }
};

const Table = struct { *const [4]u8, []const u8 };

/// A font file: `tables` in the order of their names, each at a multiple of four bytes.
fn file(allocator: Allocator, tables: []const Table) Allocator.Error![]u8 {
    var out: Bytes = .empty;
    errdefer out.deinit(allocator);
    const power = std.math.log2_int(usize, tables.len);
    const span = @as(usize, 16) << power;
    try int(allocator, &out, u32, 0x00010000);
    for ([_]usize{ tables.len, span, power, 16 * tables.len - span }) |n| try int(allocator, &out, u16, @intCast(n));
    var at = 12 + 16 * tables.len;
    for (tables) |table| {
        try out.appendSlice(allocator, table[0]);
        for ([_]usize{ sumOf(table[1]), at, table[1].len }) |n| try int(allocator, &out, u32, @intCast(n));
        at += std.mem.alignForward(usize, table[1].len, 4);
    }
    var head: usize = 0;
    for (tables) |table| {
        if (std.mem.eql(u8, table[0], "head")) head = out.items.len;
        try out.appendSlice(allocator, table[1]);
        try out.appendNTimes(allocator, 0, std.mem.alignForward(usize, table[1].len, 4) - table[1].len);
    }
    // All of the file comes to one number with this one in it.
    std.mem.writeInt(u32, out.items[head + 8 ..][0..4], 0xB1B0AFBA -% sumOf(out.items), .big);
    return out.toOwnedSlice(allocator);
}

fn sumOf(bytes: []const u8) u32 {
    var sum: u32 = 0;
    var i: usize = 0;
    while (i < bytes.len) : (i += 4) {
        var word: [4]u8 = @splat(0);
        const some = bytes[i..@min(i + 4, bytes.len)];
        @memcpy(word[0..some.len], some);
        sum +%= std.mem.readInt(u32, &word, .big);
    }
    return sum;
}

const testing = std.testing;

test "a font of a few outlines is one that our own reader opens, with the same outlines" {
    const allocator = testing.allocator;
    var source: glyphs.Font = try .open(allocator, glyphs.sample, 0, &.{});
    defer source.deinit(allocator);
    const units = unitsFor(source.units_per_em);
    const scale: f32 = @floatFromInt(units);
    var letters: [6]Letter = undefined;
    for (&letters, 0..) |*letter, i| {
        letter.* = .{ .outline = .{}, .advance = source.advanceOf(@intCast(i)) * scale };
        try source.outline(allocator, @intCast(i), scale, .{}, &letter.outline);
    }
    defer for (&letters) |*letter| letter.outline.deinit(allocator);
    const made = try make(allocator, &letters, units, 0.9, 0.2);
    defer allocator.free(made.bytes);
    try testing.expectEqual(0xB1B0AFBA, sumOf(made.bytes));
    var font: glyphs.Font = try .open(allocator, made.bytes, 0, &.{});
    defer font.deinit(allocator);
    try testing.expectEqual(6, font.glyph_count);
    try testing.expectEqual(scale, font.units_per_em);
    for (&letters, 0..) |*letter, i| {
        try testing.expectApproxEqAbs(source.advanceOf(@intCast(i)), font.advanceOf(@intCast(i)), 1e-3);
        var again: glyphs.Outline = .{};
        defer again.deinit(allocator);
        try font.outline(allocator, @intCast(i), scale, .{}, &again);
        const want = letter.outline.extent();
        const got = again.extent();
        try testing.expectEqual(want == null, got == null);
        if (want) |its| inline for (.{ "least", "most" }) |side| {
            try testing.expectApproxEqAbs(@field(its, side).x, @field(got.?, side).x, 0.6);
            try testing.expectApproxEqAbs(@field(its, side).y, @field(got.?, side).y, 0.6);
        };
    }
}

test "a curve that bends to two points is as near as a quarter of a unit" {
    const allocator = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const p = [4]dl.Point{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = -1100 }, .{ .x = 900, .y = -2000 }, .{ .x = 2000, .y = -2000 } };
    var contours: Contours = .{};
    try contours.put(arena, p[0], true);
    try contours.bend(arena, p);
    const points = contours.points.items;
    try testing.expect(points.len > 5 and points.len < 30);
    // Each point of the new curves has one of the old one beside it.
    var i: usize = 0;
    while (i + 2 < points.len) : (i += 2) for (1..8) |n| {
        const t = @as(f64, @floatFromInt(n)) / 8;
        const by = [3]f64{ (1 - t) * (1 - t), 2 * t * (1 - t), t * t };
        var x: f64 = 0;
        var y: f64 = 0;
        for (points[i..][0..3], by) |own, part| {
            x += part * @as(f64, @floatFromInt(own.x));
            y -= part * @as(f64, @floatFromInt(own.y));
        }
        var nearest = std.math.inf(f64);
        for (0..4001) |k| {
            const q = Contours.at(&p, @as(f32, @floatFromInt(k)) / 4000);
            nearest = @min(nearest, std.math.hypot(q.x - x, q.y - y));
        }
        // (A quarter, and what whole numbers and four thousand places are off by.)
        try testing.expect(nearest < 1.3);
    };
}

test "outlines with nothing in them, and with numbers that are none" {
    const allocator = testing.allocator;
    var bad: glyphs.Outline = .{};
    defer bad.deinit(allocator);
    try bad.add(allocator, .move, &.{.{ .x = std.math.nan(f32), .y = 1e30 }});
    try bad.add(allocator, .line, &.{.{ .x = -1e30, .y = std.math.inf(f32) }});
    try bad.add(allocator, .cubic, &.{ .{ .x = 5, .y = 5 }, .{ .x = 1e30, .y = 0 }, .{ .x = 9, .y = -1e30 } });
    try bad.add(allocator, .move, &.{.{ .x = 1, .y = 1 }});
    try bad.add(allocator, .close, &.{});
    const made = try make(allocator, &.{ .{ .outline = .{}, .advance = 1e30 }, .{ .outline = bad, .advance = std.math.nan(f32) } }, 1000, 1, 0);
    defer allocator.free(made.bytes);
    var font: glyphs.Font = try .open(allocator, made.bytes, 0, &.{});
    defer font.deinit(allocator);
    try testing.expectEqual(2, font.glyph_count);
}

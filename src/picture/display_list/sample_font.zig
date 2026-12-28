//! A font of six letters for the tests, made here so that every number in it is known: 1,024 units to the em, TrueType outlines.
//!
//! | Glyph | Character | What it is | Advance |
//! |---|---|---|---|
//! | 0 | none | a square of half an em on the baseline | 1024 |
//! | 1 | A | the whole em over the baseline, 0 to 1024 | 1024 |
//! | 2 | B | a triangle, 1024 wide and as high, with a square hole 256 wide from 384 to 640 across and 128 to 384 up | 1024 |
//! | 3 | O | a ring of curves: around 512, 512 with a radius of 512 and a hole of 256, eight arcs each two of which are nearly a quarter of a circle | 1024 |
//! | 4 | É | glyph 2 at half its size from 256, 0, and glyph 1 at a quarter of its size from 384, 768 | 1024 |
//! | 5 | space | nothing | 512 |

const std = @import("std");

pub const units_per_em = 1024;
pub const advances = [_]u16{ 1024, 1024, 1024, 1024, 1024, 512 };

pub const data: []const u8 = &file;

/// The glyph of a character.
pub fn glyphOf(character: u21) u16 {
    return switch (character) {
        'A' => 1,
        'B' => 2,
        'O' => 3,
        0xC9 => 4,
        ' ' => 5,
        else => 0,
    };
}

const P = struct { i16, i16, bool };

const square = simple(&.{&.{ .{ 0, 0, true }, .{ 0, 512, true }, .{ 512, 512, true }, .{ 512, 0, true } }});
const block = simple(&.{&.{ .{ 0, 0, true }, .{ 0, 1024, true }, .{ 1024, 1024, true }, .{ 1024, 0, true } }});
const triangle = simple(&.{
    &.{ .{ 0, 0, true }, .{ 512, 1024, true }, .{ 1024, 0, true } },
    &.{ .{ 384, 128, true }, .{ 640, 128, true }, .{ 640, 384, true }, .{ 384, 384, true } },
});
/// (Between two points off the curve one on it is meant, halfway: the outer ring says those, the inner one has none.)
const ring = simple(&.{
    &.{ .{ 512, 0, true }, .{ 212, 0, false }, .{ 0, 212, false }, .{ 0, 512, true }, .{ 0, 812, false }, .{ 212, 1024, false }, .{ 512, 1024, true }, .{ 812, 1024, false }, .{ 1024, 812, false }, .{ 1024, 512, true }, .{ 1024, 212, false }, .{ 812, 0, false } },
    &.{ .{ 362, 256, false }, .{ 662, 256, false }, .{ 768, 362, false }, .{ 768, 662, false }, .{ 662, 768, false }, .{ 362, 768, false }, .{ 256, 662, false }, .{ 256, 362, false } },
});
/// Two components, each with a scale: flags 0x000B is "words, x and y, a scale", and 0x0020 says that one more comes.
const both = be16(-1) ++ be16(256) ++ be16(0) ++ be16(768) ++ be16(1024) ++
    be16(0x002B) ++ be16(2) ++ be16(256) ++ be16(0) ++ be16(0x2000) ++
    be16(0x000B) ++ be16(1) ++ be16(384) ++ be16(768) ++ be16(0x1000);

const outlines = [_][]const u8{ &square, &block, &triangle, &ring, &both, "" };

fn be16(comptime n: comptime_int) [2]u8 {
    return .{ @intCast((n >> 8) & 0xFF), @intCast(n & 0xFF) };
}

fn be32(comptime n: comptime_int) [4]u8 {
    return be16(n >> 16) ++ be16(n & 0xFFFF);
}

/// A glyph of contours: every point's flag by itself, and every coordinate in two bytes.
fn simple(comptime contours: []const []const P) [sizeOf(contours)]u8 {
    @setEvalBranchQuota(10_000);
    var least = [2]i16{ 32767, 32767 };
    var most = [2]i16{ -32768, -32768 };
    var ends: []const u8 = "";
    var flags: []const u8 = "";
    var across: []const u8 = "";
    var up: []const u8 = "";
    var last = [2]i16{ 0, 0 };
    var n = 0;
    for (contours) |points| {
        for (points) |p| {
            least = .{ @min(least[0], p[0]), @min(least[1], p[1]) };
            most = .{ @max(most[0], p[0]), @max(most[1], p[1]) };
            flags = flags ++ [1]u8{if (p[2]) 1 else 0};
            across = across ++ be16(p[0] - last[0]);
            up = up ++ be16(p[1] - last[1]);
            last = .{ p[0], p[1] };
            n += 1;
        }
        ends = ends ++ be16(n - 1);
    }
    const all = be16(contours.len) ++ be16(least[0]) ++ be16(least[1]) ++ be16(most[0]) ++ be16(most[1]) ++ ends ++ be16(0) ++ flags ++ across ++ up;
    return all[0..sizeOf(contours)].*;
}

fn sizeOf(comptime contours: []const []const P) usize {
    var n = 0;
    for (contours) |points| n += points.len;
    return 12 + 2 * contours.len + 5 * n;
}

const file = make();

fn make() [length]u8 {
    @setEvalBranchQuota(100_000);
    return whole()[0..length].*;
}

const length = blk: {
    @setEvalBranchQuota(100_000);
    break :blk whole().len;
};

fn whole() []const u8 {
    comptime {
        var glyf: []const u8 = "";
        var loca: []const u8 = &be32(0);
        for (outlines) |outline| {
            glyf = glyf ++ outline;
            while (glyf.len % 4 != 0) glyf = glyf ++ "\x00";
            loca = loca ++ be32(glyf.len);
        }
        var hmtx: []const u8 = "";
        for (advances, 0..) |advance, i| hmtx = hmtx ++ be16(advance) ++ be16(if (i == 4) 256 else 0);
        // One segment of a single character each, and the last one: format 4.
        const characters = .{ .{ 0x20, 5 }, .{ 'A', 1 }, .{ 'B', 2 }, .{ 'O', 3 }, .{ 0xC9, 4 }, .{ 0xFFFF, 0 } };
        const n = characters.len;
        var ends: []const u8 = "";
        var starts: []const u8 = "";
        var deltas: []const u8 = "";
        var offsets: []const u8 = "";
        for (characters) |pair| {
            ends = ends ++ be16(pair[0]);
            starts = starts ++ be16(pair[0]);
            deltas = deltas ++ be16((pair[1] - pair[0]) & 0xFFFF);
            offsets = offsets ++ be16(0);
        }
        const cmap = be16(0) ++ be16(1) ++ be16(3) ++ be16(1) ++ be32(12) ++
            be16(4) ++ be16(16 + 8 * n) ++ be16(0) ++ be16(2 * n) ++ be16(8) ++ be16(2) ++ be16(2 * n - 8) ++ ends ++ be16(0) ++ starts ++ deltas ++ offsets;
        const head = be32(0x00010000) ++ be32(0x00010000) ++ be32(0) ++ be32(0x5F0F3CF5) ++ be16(0x000B) ++ be16(units_per_em) ++ be32(0) ++ be32(0) ++ be32(0) ++ be32(0) ++
            be16(0) ++ be16(0) ++ be16(1024) ++ be16(1024) ++ be16(0) ++ be16(8) ++ be16(2) ++ be16(1) ++ be16(0);
        const hhea = be32(0x00010000) ++ be16(1024) ++ be16(-256) ++ be16(0) ++ be16(1024) ++ be16(0) ++ be16(0) ++ be16(1024) ++ be16(1) ++ be16(0) ++ be16(0) ++ be32(0) ++ be32(0) ++ be16(0) ++ be16(advances.len);
        const maxp = be32(0x00010000) ++ be16(outlines.len) ++ be16(20) ++ be16(2) ++ be16(7) ++ be16(3) ++ be16(1) ++ be16(0) ++ be16(0) ++ be16(0) ++ be16(0) ++ be16(0) ++ be16(0) ++ be16(2) ++ be16(1);
        const post = be32(0x00030000) ++ be32(0) ++ be16(-100) ++ be16(50) ++ be32(0) ++ be32(0) ++ be32(0) ++ be32(0) ++ be32(0);
        const tables = .{ .{ "cmap", cmap }, .{ "glyf", glyf }, .{ "head", head }, .{ "hhea", hhea }, .{ "hmtx", hmtx }, .{ "loca", loca }, .{ "maxp", maxp }, .{ "post", post } };
        var out: []const u8 = &be32(0x00010000) ++ be16(tables.len) ++ be16(128) ++ be16(3) ++ be16(0);
        var body: []const u8 = "";
        for (tables) |table| {
            var bytes: []const u8 = &(table[1][0..table[1].len].*);
            out = out ++ table[0] ++ be32(sumOf(bytes)) ++ be32(12 + 16 * tables.len + body.len) ++ be32(bytes.len);
            while (bytes.len % 4 != 0) bytes = bytes ++ "\x00";
            body = body ++ bytes;
        }
        return out ++ body;
    }
}

fn sumOf(comptime bytes: []const u8) u32 {
    var sum: u32 = 0;
    for (bytes, 0..) |byte, i| sum +%= @as(u32, byte) << @intCast(24 - 8 * (i % 4));
    return sum;
}

test "the font says of itself what the table above does" {
    const testing = std.testing;
    try testing.expectEqual(@as(u16, 8), std.mem.readInt(u16, data[4..6], .big));
    var at: usize = 12;
    var glyf: usize = 0;
    var loca: usize = 0;
    for (0..8) |_| {
        const start = std.mem.readInt(u32, data[at + 8 ..][0..4], .big);
        const len = std.mem.readInt(u32, data[at + 12 ..][0..4], .big);
        try testing.expect(start % 4 == 0 and start + len <= data.len);
        if (std.mem.eql(u8, data[at..][0..4], "glyf")) glyf = start;
        if (std.mem.eql(u8, data[at..][0..4], "loca")) loca = start;
        at += 16;
    }
    // The ring: twenty points in two contours, 0 to 1024 both ways.
    const its = glyf + std.mem.readInt(u32, data[loca + 4 * 3 ..][0..4], .big);
    const said = [_]i16{ 2, 0, 0, 1024, 1024, 11, 19 };
    for (said, 0..) |number, i| try testing.expectEqual(number, std.mem.readInt(i16, data[its + 2 * i ..][0..2], .big));
}

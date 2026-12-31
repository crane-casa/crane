//! A font with much kerning has all of that of its European letters (GitHub #2386). One whose kerning took more than 160 KB had none: each line in it was as wide
//! as with `font-kerning: none`.
const std = @import("std");
const platform = @import("platform");
const files = @import("font_files.zig");

const testing = std.testing;
const Font = files.Font;

/// Every letter that counts as a European one.
const runs = [_][2]u16{ .{ 0x20, 0x17F }, .{ 0x2010, 0x203F }, .{ 0x20AC, 0x20AC }, .{ 0x2122, 0x2122 } };
const letters = count: {
    var all: u16 = 0;
    for (runs) |run| all += run[1] - run[0] + 1;
    break :count all;
};

/// What stands between letter `a` and letter `b`, in 1/1000 em: never nothing, and for no two first letters the same.
fn unitsOf(a: usize, b: usize) i16 {
    return -1 - @as(i16, @intCast((a * 31 + b * 17 + a * b) % 211));
}

/// `kern` of all letters by classes, each letter one of its own, in subtables of 72 first letters each: what is in one stands less than 64 KB from its beginning.
fn kerningOf(font: *Font) ![]const u8 {
    const each = 72;
    const parts = std.math.divCeil(u16, letters, each) catch unreachable;
    var out = font.bytes();
    for ([_]u16{ 1, 0, 10, 30, 44 }) |number| try out.u16_(number);
    try out.u16_(1);
    try out.all("DFLT");
    for ([_]u16{ 8, 4, 0, 0, 0xFFFF, 1, 0, 1 }) |number| try out.u16_(number);
    try out.all("kern");
    for ([_]u16{ 8, 0, 1, 0 }) |number| try out.u16_(number);
    // One lookup of the kind that says where its subtables are in four bytes.
    for ([_]u16{ 1, 4, 9, 0, parts }) |number| try out.u16_(number);
    for (0..parts) |part| try out.u16_(@intCast(6 + 2 * parts + 8 * part));
    const classes = letters + 1;
    const matrix = 16 + 2 * @as(u32, each) * classes;
    const size = matrix + 10 + (6 + 2 * each) + (6 + 2 * @as(u32, letters));
    for (0..parts) |part| {
        try out.u16_(1);
        try out.u16_(2);
        try out.u32_(@intCast(8 * (parts - part) + size * part));
    }
    for (0..parts) |part| {
        const first = part * each;
        for ([_]u16{ 2, @intCast(matrix), 4, 0, @intCast(matrix + 10), @intCast(matrix + 10 + 6 + 2 * each), each, classes }) |number| try out.u16_(number);
        for (0..each) |a| for (0..classes) |b| try out.u16_(@bitCast(if (b == 0 or first + a >= letters) 0 else unitsOf(first + a, b - 1)));
        // The letters' glyphs are the second one and those behind it.
        for ([_]u16{ 2, 1, @intCast(first + 1), @intCast(@min(first + each, letters)), 0 }) |number| try out.u16_(number);
        for ([_]u16{ 1, @intCast(first + 1), each }) |number| try out.u16_(number);
        for (0..each) |a| try out.u16_(@intCast(a));
        for ([_]u16{ 1, 1, letters }) |number| try out.u16_(number);
        for (0..letters) |b| try out.u16_(@intCast(b + 1));
    }
    return out.list.items;
}

fn characterOf(letter: usize) u16 {
    var left: u16 = @intCast(letter);
    for (runs) |run| {
        const its = run[1] - run[0] + 1;
        if (left < its) return run[0] + left;
        left -= its;
    }
    unreachable;
}

test "a font whose kerning takes 650 KB has all of that of its European letters, and no font takes more" {
    const glyphs: [letters + 1][]const u8 = @splat(&.{});
    var font: Font = try .of(&glyphs);
    defer font.deinit();
    var numbers: [letters]u16 = undefined;
    for (&numbers, 1..) |*number, glyph| number.* = @intCast(glyph);
    var map: [runs.len]Font.Run = undefined;
    var begun: usize = 0;
    for (&map, runs) |*its, run| {
        const count = run[1] - run[0] + 1;
        its.* = .{ .first = run[0], .glyphs = numbers[begun..][0..count] };
        begun += count;
    }
    try font.set("cmap", try font.map(&map));
    try font.set("GPOS", try kerningOf(&font));
    var face = try platform.decodeFont(testing.allocator, .from(try font.sfnt()), .{}, .{ .max_bytes = 128 << 20, .max_sfnt_bytes = 128 << 20 });
    defer face.deinit(testing.allocator);
    const pairs = &(try (face.letters orelse return error.NoLetters).at(.{})).pairs;
    var others: usize = 0;
    for (0..letters) |a| for (0..letters) |b| {
        const wanted: i32 = @divFloor(@as(i32, unitsOf(a, b)) * 2048 * 2 + 1000, 2000);
        others += @intFromBool(pairs.between(characterOf(a), characterOf(b)) != wanted);
    };
    try testing.expectEqual(0, others);
    try testing.expectEqual(@as(usize, letters) * letters, pairs.seconds.len);
    try testing.expect(4 * (pairs.seconds.len + pairs.firsts.len + pairs.starts.len) <= 640 << 10);
}

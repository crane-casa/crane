//! How wide the letters of Arabic are where they are joined, in a font of a page (GitHub #717): each by the shape that it has there, at the weight that a style asks for. The font's file is gone by then: what
//! is known of its `GSUB` is what was kept of it.
const std = @import("std");
const platform = @import("platform");
const files = @import("font_files.zig");

const testing = std.testing;
const Font = files.Font;

/// Glyph by glyph how wide it is at a weight of 400, of 1000, and how much more at 900. An alef and a beh by themselves, both last, and the beh first and in the middle.
const widths = [_][2]u16{ .{ 500, 0 }, .{ 300, 10 }, .{ 900, 20 }, .{ 350, 30 }, .{ 950, 40 }, .{ 400, 50 }, .{ 450, 60 } };
const alef = 1;
const beh = 2;
const alef_last = 3;
const beh_last = 4;
const beh_first = 5;
const beh_middle = 6;

/// `fina`, `init` and `medi` for all scripts, a lookup each: what stands for what.
fn shapes(font: *Font) ![]const u8 {
    const features = [_]struct { tag: *const [4]u8, each: []const [2]u16 }{
        .{ .tag = "fina", .each = &.{ .{ alef, alef_last }, .{ beh, beh_last } } },
        .{ .tag = "init", .each = &.{.{ beh, beh_first }} },
        .{ .tag = "medi", .each = &.{.{ beh, beh_middle }} },
    };
    var out = font.bytes();
    for ([_]u16{ 1, 0, 10, 34, 72, 1 }) |number| try out.u16_(number);
    try out.all("DFLT");
    for ([_]u16{ 8, 4, 0, 0, 0xFFFF, 3, 0, 1, 2, 3 }) |number| try out.u16_(number);
    for (features, 0..) |feature, i| {
        try out.all(feature.tag);
        try out.u16_(@intCast(20 + 6 * i));
    }
    for (0..features.len) |i| for ([_]u16{ 0, 1, @intCast(i) }) |number| try out.u16_(number);
    try out.u16_(features.len);
    var at: u16 = 8;
    for (features) |feature| {
        try out.u16_(at);
        at += @intCast(8 + 10 + 4 * feature.each.len);
    }
    for (features) |feature| {
        const count: u16 = @intCast(feature.each.len);
        for ([_]u16{ 1, 0, 1, 8, 2, 6 + 2 * count, count }) |number| try out.u16_(number);
        for (feature.each) |pair| try out.u16_(pair[1]);
        for ([_]u16{ 1, count }) |number| try out.u16_(number);
        for (feature.each) |pair| try out.u16_(pair[0]);
    }
    return out.list.items;
}

/// Where a variable font says how much wider a glyph is.
const Said = enum { nowhere, in_hvar, in_gvar };

fn setWeights(font: *Font, said: Said) !void {
    if (said == .nowhere) return;
    var fvar = font.bytes();
    for ([_]u16{ 1, 0, 16, 2, 1, 20, 0, 8 }) |number| try fvar.u16_(number);
    try fvar.all("wght");
    for ([_]u32{ 100, 400, 900 }) |weight| try fvar.u32_(weight << 16);
    try fvar.u32_(0);
    try font.set("fvar", fvar.list.items);
    var out = font.bytes();
    if (said == .in_hvar) {
        for ([_]u32{ 0x00010000, 20, 0, 0, 0 }) |number| try out.u32_(number);
        try out.u16_(1);
        try out.u32_(12);
        try out.u16_(1);
        try out.u32_(12 + 4 + 6);
        // One region: all of what is heavier than 400. A row of it for each glyph.
        for ([_]u16{ 1, 1, 0, 0x4000, 0x4000, widths.len, 0, 1, 0 }) |number| try out.u16_(number);
        for (widths) |own| try out.u8_(@intCast(own[1]));
        return font.set("HVAR", out.list.items);
    }
    const data_at = 20 + 4 * (@as(u32, widths.len) + 1);
    for ([_]u16{ 1, 0, 1, 0 }) |number| try out.u16_(number);
    try out.u32_(data_at);
    try out.u16_(widths.len);
    try out.u16_(1);
    try out.u32_(data_at);
    const size = 18;
    for (0..widths.len + 1) |glyph| try out.u32_(@intCast(size * glyph));
    // Of each its second phantom point, which is the end of its line.
    for (widths) |own| try out.all(&[size]u8{ 0, 1, 0, 10, 0, 8, 0xA0, 0, 0x40, 0, 1, 0x80, 0, 1, 0x40, 0, @intCast(own[1]), 0x80 });
    try font.set("gvar", out.list.items);
}

/// In 1/2048 em, as the letters are told.
fn units(glyph: usize, is_heavy: bool) i16 {
    const own: u32 = widths[glyph][0] + if (is_heavy) widths[glyph][1] else 0;
    return @intCast((own * 2048 * 2 + 1000) / 2000);
}

test "letters that are joined are as wide as their shapes at each weight of a font whose file is gone" {
    for (std.enums.values(Said)) |said| {
        errdefer std.debug.print("{t}\n", .{said});
        const glyphs: [widths.len][]const u8 = @splat(&.{});
        var font: Font = try .of(&glyphs);
        defer font.deinit();
        try font.set("cmap", try font.map(&.{.{ .first = 0x627, .glyphs = &.{ alef, beh } }}));
        var hhea = font.bytes();
        try hhea.all(font.find("hhea").?[0..34]);
        try hhea.u16_(widths.len);
        try font.set("hhea", hhea.list.items);
        var hmtx = font.bytes();
        for (widths) |own| for ([_]u16{ own[0], 0 }) |number| try hmtx.u16_(number);
        try font.set("hmtx", hmtx.list.items);
        try font.set("GSUB", try shapes(&font));
        try setWeights(&font, said);

        const file = try testing.allocator.dupe(u8, try font.sfnt());
        var face = platform.decodeFont(testing.allocator, .from(file), .{}, .{ .max_bytes = 1 << 20, .max_sfnt_bytes = 1 << 20 }) catch |err| {
            testing.allocator.free(file);
            return err;
        };
        defer face.deinit(testing.allocator);
        testing.allocator.free(file);
        const letters = face.letters orelse return error.NoLetters;
        for ([_]f32{ 400, 900 }) |weight| {
            errdefer std.debug.print("at {d}\n", .{weight});
            const is_heavy = weight == 900 and said != .nowhere;
            const advances = try letters.at(.{ .weight = weight });
            try testing.expectEqual(units(beh, is_heavy), @as(i16, @intCast(advances.of(0x628).?)));
            const its = advances.joins.letters;
            try testing.expectEqual(0x300, its.len);
            try testing.expectEqual([3]i16{ units(beh_first, is_heavy) - units(beh, is_heavy), units(beh_middle, is_heavy) - units(beh_last, is_heavy), units(beh_last, is_heavy) - units(beh, is_heavy) }, its[0x28]);
            try testing.expectEqual([3]i16{ 0, 0, units(alef_last, is_heavy) - units(alef, is_heavy) }, its[0x27]);
        }
    }
}

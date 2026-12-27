//! What a font can make its reader do has an end (GitHub #514): a file of some 100 KB can say of a thousand letters that each goes by all of it. Such a table
//! counts as not there, or as far as there was room for it; the same font with less of it is read as it stands.
const std = @import("std");
const platform = @import("platform");
const files = @import("font_files.zig");

const testing = std.testing;
const Font = files.Font;

const first_letter = 0x4E00;
const letters = 1000;

/// The letters from `first_letter` on, and "f" and "i": one glyph each, from the third one on.
fn setCharacters(font: *Font) !void {
    var glyphs: [letters]u16 = undefined;
    for (&glyphs, 2..) |*glyph, i| glyph.* = @intCast(i);
    try font.set("cmap", try font.map(&.{ .{ .first = 'f', .glyphs = &.{2} }, .{ .first = 'i', .glyphs = &.{3} }, .{ .first = first_letter, .glyphs = &glyphs } }));
}

fn setWeights(font: *Font) !void {
    var fvar = font.bytes();
    for ([_]u16{ 1, 0, 16, 2, 1, 20, 0, 8 }) |number| try fvar.u16_(number);
    try fvar.all("wght");
    for ([_]u32{ 100, 400, 900 }) |weight| try fvar.u32_(weight << 16);
    try fvar.u32_(0);
    try font.set("fvar", fvar.list.items);
}

/// The letters' advances in `font`, whose own are 500 of 1000 units, at a weight of 900: how many of them are another one, and which.
fn movedOf(font: *Font) !struct { count: usize, units: ?u16 } {
    var face = try platform.decodeFont(testing.allocator, .from(try font.sfnt()), .{}, .{ .max_bytes = 128 << 20, .max_sfnt_bytes = 128 << 20 });
    defer face.deinit(testing.allocator);
    const its = face.letters orelse return error.NoLetters;
    const plain, const heavy = .{ try its.at(.{ .weight = 400 }), try its.at(.{ .weight = 900 }) };
    var count: usize = 0;
    var units: ?u16 = null;
    for (0..letters) |i| {
        const character: u21 = @intCast(first_letter + i);
        try testing.expectEqual(1024, plain.of(character).?);
        if (heavy.of(character).? == 1024) continue;
        count += 1;
        if (units) |known| try testing.expectEqual(known, heavy.of(character).?);
        units = heavy.of(character).?;
    }
    return .{ .count = count, .units = units };
}

test "letters whose advances go by five thousand regions each have them as far as there is room" {
    for ([_]struct { regions: u16, count: usize }{ .{ .regions = 5, .count = letters }, .{ .regions = 5000, .count = 798 } }) |case| {
        errdefer std.debug.print("{d} regions\n", .{case.regions});
        const glyphs: [letters + 2][]const u8 = @splat(&.{});
        var font: Font = try .of(&glyphs);
        defer font.deinit();
        try setCharacters(&font);
        try setWeights(&font);
        var hvar = font.bytes();
        const store = 20 + 6;
        for ([_]u32{ 0x00010000, store, 20, 0, 0 }) |number| try hvar.u32_(number);
        // All letters go by the one row that there is.
        try hvar.all(&.{ 0, 0, 0, 1, 0, 0 });
        try hvar.u16_(1);
        try hvar.u32_(12);
        try hvar.u16_(1);
        try hvar.u32_(12 + 4 + 6 * @as(u32, case.regions));
        // Each region is all of what is heavier than 400.
        try hvar.u16_(1);
        try hvar.u16_(case.regions);
        for (0..case.regions) |_| for ([_]u16{ 0, 0x4000, 0x4000 }) |number| try hvar.u16_(number);
        for ([_]u16{ 1, 0, case.regions }) |number| try hvar.u16_(number);
        for (0..case.regions) |region| try hvar.u16_(@intCast(region));
        for (0..case.regions) |_| try hvar.u8_(1);
        try font.set("HVAR", hvar.list.items);
        const moved = try movedOf(&font);
        // (Four million looks are for eight hundred letters: "f" and "i" are the first two.)
        try testing.expectEqual(case.count, moved.count);
        try testing.expectEqual(@divFloor((500 + @as(u32, case.regions)) * 2048 * 2 + 1000, 2000), moved.units.?);
    }
}

test "letters that are all one outline of twenty thousand parts are as wide as the font draws them" {
    for ([_]struct { parts: u16, count: usize }{ .{ .parts = 3, .count = letters }, .{ .parts = 20_000, .count = 0 } }) |case| {
        errdefer std.debug.print("{d} parts\n", .{case.parts});
        var room: Font = .init();
        defer room.deinit();
        var large = room.bytes();
        try large.u16_(0xFFFF);
        try large.zeros(8);
        // (The first glyph has no outline. Its place is of two bytes, and another part follows.)
        for (0..case.parts) |part| for ([_]u16{ if (part + 1 == case.parts) 0x0002 else 0x0022, 0, 0 }) |number| try large.u16_(number);
        // Its metrics are the large one's.
        const small = [_]u8{ 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0x02, 0x02, 0, 1, 0, 0 };
        var glyphs: [letters + 2][]const u8 = @splat(&small);
        glyphs[0] = &.{};
        glyphs[1] = large.list.items;
        var font: Font = try .of(&glyphs);
        defer font.deinit();
        try setCharacters(&font);
        try setWeights(&font);
        var gvar = font.bytes();
        const count: u16 = glyphs.len;
        const data_at = 20 + 4 * (@as(u32, count) + 1);
        for ([_]u16{ 1, 0, 1, 0 }) |number| try gvar.u16_(number);
        try gvar.u32_(data_at);
        try gvar.u16_(count);
        try gvar.u16_(1);
        try gvar.u32_(data_at);
        // The large one's alone: its second phantom point goes 100 units on.
        const tuple = [_]u8{ 0, 1, 0, 10, 0, 8, 0xA0, 0, 0x40, 0, 1, 0x80, @intCast((case.parts + 1) >> 8), @truncate(case.parts + 1), 0x40, 0, 100, 0x80 };
        for (0..@as(usize, count) + 1) |glyph| try gvar.u32_(if (glyph < 2) 0 else tuple.len);
        try gvar.all(&tuple);
        try font.set("gvar", gvar.list.items);
        const moved = try movedOf(&font);
        try testing.expectEqual(case.count, moved.count);
        if (case.count != 0) try testing.expectEqual((600 * 2048 * 2 + 1000) / 2000, moved.units.?);
    }
}

/// A `GPOS` or a `GSUB` of one feature for all scripts. Its first lookup, of `kind`, has the one subtable `sound`; `more` others have 30,000 each, for no glyph.
fn layoutTable(font: *Font, feature: *const [4]u8, kind: u16, sound: []const u8, more: u16) ![]const u8 {
    const count = more + 1;
    var out = font.bytes();
    const features = 10 + 20;
    const lookups = features + 12 + 2 * count;
    for ([_]u16{ 1, 0, 10, features, lookups }) |number| try out.u16_(number);
    try out.u16_(1);
    try out.all("DFLT");
    for ([_]u16{ 8, 4, 0, 0, 0xFFFF, 1, 0 }) |number| try out.u16_(number);
    try out.u16_(1);
    try out.all(feature);
    for ([_]u16{ 8, 0, count }) |number| try out.u16_(number);
    for (0..count) |lookup| try out.u16_(@intCast(lookup));
    const first = 2 + 2 * count;
    try out.u16_(count);
    for (0..count) |lookup| try out.u16_(if (lookup == 0) first else @intCast(first + 8 + sound.len));
    for ([_]u16{ kind, 0, 1, 8 }) |number| try out.u16_(number);
    try out.all(sound);
    const subtables = 30_000;
    for ([_]u16{ kind, 0, subtables }) |number| try out.u16_(number);
    for (0..subtables) |_| try out.u16_(6 + 2 * subtables);
    // Neither has a glyph that it is for. (The numbers behind are those of a subtable for pairs.)
    for ([_]u16{ 1, 10, 4, 0, 0, 1, 0 }) |number| try out.u16_(number);
    return out.list.items;
}

test "the kerning and the ligatures of a font whose tables have six hundred thousand subtables are none" {
    // "f" is the third glyph and "i" the fourth: 100 units less between them, and the fifth for both.
    const pair = [_]u8{ 0, 1, 0, 18, 0, 4, 0, 0, 0, 1, 0, 12, 0, 1, 0, 3, 0xFF, 0x9C, 0, 1, 0, 1, 0, 2 };
    const ligature = [_]u8{ 0, 1, 0, 18, 0, 1, 0, 8, 0, 1, 0, 4, 0, 4, 0, 2, 0, 3, 0, 1, 0, 1, 0, 2 };
    for ([_]u16{ 0, 20 }) |more| {
        errdefer std.debug.print("{d} lookups more\n", .{more});
        const glyphs: [letters + 2][]const u8 = @splat(&.{});
        var font: Font = try .of(&glyphs);
        defer font.deinit();
        try setCharacters(&font);
        try font.set("GPOS", try layoutTable(&font, "kern", 2, &pair, more));
        try font.set("GSUB", try layoutTable(&font, "liga", 4, &ligature, more));
        var face = try platform.decodeFont(testing.allocator, .from(try font.sfnt()), .{}, .{ .max_bytes = 128 << 20, .max_sfnt_bytes = 128 << 20 });
        defer face.deinit(testing.allocator);
        const advances = try (face.letters orelse return error.NoLetters).at(.{});
        try testing.expectEqual(@as(i16, if (more == 0) -205 else 0), advances.pairs.between('f', 'i'));
        try testing.expectEqual(@as(?i16, if (more == 0) -1024 else null), advances.ligatures.between('f', 'i'));
        // Its letters are as wide as ever.
        try testing.expectEqual(1024, advances.of(first_letter).?);
    }
}

//! How wide the words of the scripts of India are in a font of a page (GitHub #2061): each syllable by the letters that the font's rules make of it, at the weight that a style asks for. The font's file is gone by
//! then: what is known of its rules is what was kept of it.
const std = @import("std");
const platform = @import("platform");
const files = @import("font_files.zig");

const testing = std.testing;
const Font = files.Font;

/// The letters of the font: a KA, a TA, a SSA, the sign of an I and the halant, and behind those a KA without its stem and a KSSA.
const Letter = enum(u8) { none, ka, ta, ssa, i, halant, half_ka, kssa };
const characters = [_]u21{ 0x915, 0x924, 0x937, 0x93F, 0x94D };
/// Glyph by glyph how wide it is, of 1000, and how much wider at a weight of 900.
const widths = [_]u16{ 500, 410, 420, 440, 260, 0, 280, 565 };
const more = [widths.len]u8{ 0, 10, 20, 30, 40, 0, 70, 80 };

/// `GSUB` with `akhn` and `half` for Devanagari, a lookup each: several letters that are one.
fn shapes(font: *Font) ![]const u8 {
    const features = [_]struct { tag: *const [4]u8, from: []const Letter, to: Letter }{
        .{ .tag = "akhn", .from = &.{ .ka, .halant, .ssa }, .to = .kssa },
        .{ .tag = "half", .from = &.{ .ka, .halant }, .to = .half_ka },
    };
    var out = font.bytes();
    for ([_]u16{ 1, 0, 10, 32, 58, 1 }) |number| try out.u16_(number);
    try out.all("dev2");
    for ([_]u16{ 8, 4, 0, 0, 0xFFFF, 2, 0, 1, 2 }) |number| try out.u16_(number);
    for (features, 0..) |feature, i| {
        try out.all(feature.tag);
        try out.u16_(@intCast(14 + 6 * i));
    }
    for (0..features.len) |i| for ([_]u16{ 0, 1, @intCast(i) }) |number| try out.u16_(number);
    try out.u16_(features.len);
    var at: u16 = 2 + 2 * features.len;
    for (features) |feature| {
        try out.u16_(at);
        at += @intCast(28 + 2 * feature.from.len);
    }
    for (features) |feature| {
        const count: u16 = @intCast(feature.from.len);
        // One rule for the one letter that such a word begins with.
        for ([_]u16{ 4, 0, 1, 8, 1, 14 + 2 * count, 1, 8, 1, 4, @backingInt(feature.to), count }) |number| try out.u16_(number);
        for (feature.from[1..]) |letter| try out.u16_(@backingInt(letter));
        for ([_]u16{ 1, 1, @backingInt(feature.from[0]) }) |number| try out.u16_(number);
    }
    return out.list.items;
}

/// In 1/2048 em, as the syllables are told.
fn units(letters: []const Letter, is_heavy: bool) i32 {
    var all: i32 = 0;
    for (letters) |letter| all += widths[@backingInt(letter)] + if (is_heavy) more[@backingInt(letter)] else @as(u16, 0);
    return @divFloor(all * 2048 * 2 + 1000, 2000);
}

test "a word of Hindi is as wide as its syllables at each weight of a font whose file is gone" {
    const word = [_]u21{ 0x915, 0x94D, 0x937, 0x93F, 0x924, 0x915, 0x94D, 0x924 };
    const syllables = [_][]const Letter{ &.{ .i, .kssa }, &.{.ta}, &.{ .half_ka, .ta } };
    for (std.enums.values(files.Said)) |said| for ([_]bool{ true, false }) |has_rules| {
        errdefer std.debug.print("{t}\n", .{said});
        const outlines: [widths.len][]const u8 = @splat(&.{});
        var font: Font = try .of(&outlines);
        defer font.deinit();
        try font.set("cmap", try font.map(&.{ .{ .first = characters[0], .glyphs = &.{1} }, .{ .first = characters[1], .glyphs = &.{2} }, .{ .first = characters[2], .glyphs = &.{3} }, .{ .first = characters[3], .glyphs = &.{4} }, .{ .first = characters[4], .glyphs = &.{5} } }));
        var hhea = font.bytes();
        try hhea.all(font.find("hhea").?[0..34]);
        try hhea.u16_(widths.len);
        try font.set("hhea", hhea.list.items);
        var hmtx = font.bytes();
        for (widths) |own| for ([_]u16{ own, 0 }) |number| try hmtx.u16_(number);
        try font.set("hmtx", hmtx.list.items);
        if (has_rules) try font.set("GSUB", try shapes(&font));
        try font.setWeights(said, &more);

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
            const advances = try letters.at(.{ .weight = weight });
            const its = advances.syllables orelse {
                try testing.expect(!has_rules);
                continue;
            };
            try testing.expect(has_rules);
            var each: [word.len]i32 = undefined;
            // (The second time it is known.)
            for (0..2) |_| {
                try testing.expectEqual(syllables.len, its.widths(its.context, &word, &each));
                for (syllables, each[0..syllables.len]) |syllable, own| try testing.expectEqual(units(syllable, weight == 900 and said != .nowhere), own);
            }
        }
    };
}

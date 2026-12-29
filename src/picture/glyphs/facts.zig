//! What a font says of itself, for who looks among many for the one that has a character (kit/font_files): read from its first tables, with none of its letters.

const std = @import("std");
const bytes = @import("bytes.zig");
const files = @import("font.zig");
const Map = @import("characters.zig").Map;

pub const Facts = struct {
    characters: Map,
    /// `OS/2` usWeightClass, 100 to 900.
    weight: u16 = 400,
    /// Its letters lean.
    leans: bool = false,
    /// They have feet, as those of Times do; without a word of the font's own on it they have none.
    has_serifs: bool = false,
    /// Every letter is as wide as any other.
    is_fixed: bool = false,
    /// In which countries the shapes of its ideographs are usual, as `OS/2` ulCodePageRange has it.
    written: Written = .{},
    /// How high its lines are over the baseline and under it, and what is between two of them, in em: as `hhea` has it, or `OS/2` where a bit of that says so (kit/sfnt/describe.zig goes by the same).
    ascent: f32 = 0,
    descent: f32 = 0,
    line_gap: f32 = 0,
    units_per_em: u16,
    hmtx: []const u8,
    metrics: u16,
    /// Its letters are in colours: an emoji's as a picture, and none for a text.
    has_colours: bool = false,

    pub const Written = packed struct(u4) { japan: bool = false, china: bool = false, korea: bool = false, taiwan: bool = false };

    /// Those of font `which` of the file `data`; null where nobody could draw its letters: it is damaged, or they are drawings (`SVG `), or in a table that is Apple's own (`hvgl`).
    pub fn of(data: []const u8, which: u32) ?Facts {
        return read(data, which) catch null;
    }

    fn read(data: []const u8, which: u32) bytes.Error!?Facts {
        const face = try files.faceOf(data, which);
        const has_colours = for (files.Font.colour_tables) |tag| {
            if (files.tableOf(data, face, tag)) |_| break true else |_| {}
        } else false;
        if (has_colours) {} else if (files.tableOf(data, face, "SVG ")) |_| return null else |_| if (files.tableOf(data, face, "glyf")) |_| {} else |_| if (files.tableOf(data, face, "CFF ")) |_| {} else |_| if (files.tableOf(data, face, "CFF2")) |_| {} else |_| return null;
        const units = try bytes.u16At(try files.tableOf(data, face, "head"), 18);
        const hhea = try files.tableOf(data, face, "hhea");
        var self: Facts = .{
            .characters = .of(try files.tableOf(data, face, "cmap")),
            .units_per_em = if (units == 0) return null else units,
            .hmtx = try files.tableOf(data, face, "hmtx"),
            .metrics = try bytes.u16At(hhea, 34),
            .has_colours = has_colours,
        };
        if (self.characters.data.len == 0 or self.metrics == 0) return null;
        self.linesOf(hhea, 4);
        if (files.tableOf(data, face, "post")) |post| {
            self.is_fixed = (bytes.u32At(post, 12) catch 0) != 0;
        } else |_| {}
        const os2 = files.tableOf(data, face, "OS/2") catch return self;
        // fsSelection bit 7, "USE_TYPO_METRICS".
        if ((bytes.u16At(os2, 62) catch 0) & 1 << 7 != 0 or self.ascent == 0 and self.descent == 0) self.linesOf(os2, 68);
        const weight = bytes.u16At(os2, 4) catch return self;
        if (weight >= 1 and weight <= 1000) self.weight = weight;
        self.has_serifs = hasSerifs(os2) catch false;
        // fsSelection: bit 0 "ITALIC", bit 9 "OBLIQUE".
        self.leans = (bytes.u16At(os2, 62) catch 0) & (1 | 1 << 9) != 0;
        // Bit 17 "JIS/Japan", 18 "Chinese: Simplified chars", 19 "Korean Wansung", 20 "Chinese: Traditional chars", 21 "Korean Johab".
        const pages = if ((bytes.u16At(os2, 0) catch 0) == 0) 0 else bytes.u32At(os2, 78) catch 0;
        self.written = .{ .japan = pages & 1 << 17 != 0, .china = pages & 1 << 18 != 0, .korea = pages & (1 << 19 | 1 << 21) != 0, .taiwan = pages & 1 << 20 != 0 };
        return self;
    }

    /// Of three numbers in a row in `table`: how far up, down (negative) and between.
    fn linesOf(self: *Facts, table: []const u8, at: usize) void {
        var own: [3]f32 = undefined;
        for (&own, 0..) |*number, i| number.* = @as(f32, @floatFromInt(@as(i16, @bitCast(bytes.u16At(table, at + 2 * i) catch return)))) / @as(f32, @floatFromInt(self.units_per_em));
        self.ascent, self.descent, self.line_gap = .{ own[0], -own[1], @max(0, own[2]) };
    }

    /// `OS/2` panose, of a Latin text its second number; and where that says nothing, sFamilyClass.
    fn hasSerifs(os2: []const u8) bytes.Error!bool {
        const panose = try bytes.some(os2, 32, 10);
        if (panose[0] == 2 and panose[1] > 1) return panose[1] <= 10;
        return switch (try bytes.u8At(os2, 30)) {
            1...5, 7 => true,
            else => false,
        };
    }

    /// How wide letter `glyph` is, in em.
    pub fn advanceOf(self: *const Facts, glyph: u16) f32 {
        const own = bytes.u16At(self.hmtx, 4 * @as(usize, @min(glyph, self.metrics - 1))) catch return 0;
        return @as(f32, @floatFromInt(own)) / @as(f32, @floatFromInt(self.units_per_em));
    }
};

/// How many fonts are in the file.
pub fn countOf(data: []const u8) u32 {
    if (!std.mem.eql(u8, bytes.some(data, 0, 4) catch return 0, "ttcf")) return 1;
    return @min(bytes.u32At(data, 8) catch 0, 256);
}

/// Whether font `which` of the file has this PostScript name (`name` 6), in ASCII.
pub fn isNamed(data: []const u8, which: u32, name: []const u8) bool {
    return hasName(data, which, name) catch false;
}

fn hasName(data: []const u8, which: u32, wanted: []const u8) bytes.Error!bool {
    const names = try files.tableOf(data, try files.faceOf(data, which), "name");
    const strings = try bytes.from(names, try bytes.u16At(names, 4));
    for (0..try bytes.u16At(names, 2)) |i| {
        const record = try bytes.some(names, 6 + 12 * i, 12);
        if (try bytes.u16At(record, 6) != 6) continue;
        const text = bytes.some(strings, try bytes.u16At(record, 10), try bytes.u16At(record, 8)) catch continue;
        // (The Mac's own are of a byte each, those of Unicode and of Windows of two.)
        const step: usize = if (try bytes.u16At(record, 0) == 1) 1 else 2;
        if (text.len != wanted.len * step) continue;
        for (wanted, 0..) |letter, k| {
            if (text[k * step + step - 1] != letter or step == 2 and text[k * step] != 0) break;
        } else return true;
    }
    return false;
}

test "what a font says of itself" {
    const testing = std.testing;
    const made = @import("made_fonts.zig");
    var arena_: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_.deinit();
    const arena = arena_.allocator();
    const sample = @import("display_list").samples.font.data;
    const own = Facts.of(sample, 0).?;
    try testing.expect(own.characters.glyphOf('A') != 0);
    try testing.expectEqual(null, Facts.of(sample, 1));
    try testing.expectEqual(1, countOf(sample));
    // `OS/2` of version 1: weight 700, a panose with feet, leaning, of Japan and Korea.
    var os2: [86]u8 = @splat(0);
    os2[1] = 1;
    std.mem.writeInt(u16, os2[4..6], 700, .big);
    os2[32..34].* = .{ 2, 4 };
    std.mem.writeInt(u16, os2[62..64], 1, .big);
    std.mem.writeInt(u32, os2[78..82], 1 << 17 | 1 << 21, .big);
    // 800, -200 and 90, and those of `hhea`, which stand until fsSelection says so.
    for ([_]i16{ 800, -200, 90 }, 0..) |number, i| std.mem.writeInt(i16, os2[68 + 2 * i ..][0..2], number, .big);
    // One name of the Mac, one of Windows.
    const names = [_]u8{ 0, 0, 0, 2, 0, 30, 0, 1, 0, 0, 0, 0, 0, 6, 0, 2, 0, 0, 0, 3, 0, 1, 4, 9, 0, 6, 0, 4, 0, 2 } ++ "Ab\x00A\x00c".*;
    const larger = try made.with(arena, &.{ .{ "OS/2", &os2 }, .{ "name", &names } });
    const said = Facts.of(larger, 0).?;
    try testing.expectEqual(700, said.weight);
    try testing.expect(said.has_serifs and said.leans and !said.is_fixed);
    try testing.expectEqual(Facts.Written{ .japan = true, .korea = true }, said.written);
    const em: f32 = @floatFromInt(said.units_per_em);
    try testing.expectEqual([3]f32{ own.ascent, own.descent, own.line_gap }, [3]f32{ said.ascent, said.descent, said.line_gap });
    os2[62] = 0;
    os2[63] = 1 << 7;
    const by_os2 = Facts.of(try made.with(arena, &.{.{ "OS/2", &os2 }}), 0).?;
    try testing.expectEqual([3]f32{ 800 / em, 200 / em, 90 / em }, [3]f32{ by_os2.ascent, by_os2.descent, by_os2.line_gap });
    for ([_][]const u8{ "Ab", "Ac" }) |name| try testing.expect(isNamed(larger, 0, name));
    try testing.expect(!isNamed(larger, 0, "Ad"));
    // One whose letters are drawings is none, one of pictures says so, and no length of a file is too short to be asked.
    try testing.expectEqual(null, Facts.of(try made.with(arena, &.{.{ "SVG ", "x" }}), 0));
    try testing.expect(Facts.of(try made.with(arena, &.{.{ "sbix", "x" }}), 0).?.has_colours and !own.has_colours);
    for (0..larger.len) |len| if (Facts.of(larger[0..len], 0)) |some| {
        _ = some.advanceOf(some.characters.glyphOf('A'));
    };
}

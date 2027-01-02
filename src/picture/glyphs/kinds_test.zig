//! Outlines of PostScript and of variable fonts, on small fonts whose every number is known. (All letters of WPT's fonts, of the fonts of recorded sites and of 190
//! others were held to fontTools 4.62 once, on 2026-12-27.)

const std = @import("std");
const list = @import("display_list");
const glyphs = @import("root.zig");
const made = @import("made_fonts.zig");
const testing = std.testing;

/// The outline as words: "m 0 0 l 10 0 z", y up, in units of the font.
fn said(arena: std.mem.Allocator, font: *const glyphs.Font, glyph: u16) ![]const u8 {
    var outline: glyphs.Outline = .{};
    defer outline.deinit(testing.allocator);
    try font.outline(testing.allocator, glyph, font.units_per_em, .{}, &outline);
    var out: std.Io.Writer.Allocating = .init(arena);
    var at: usize = 0;
    for (outline.verbs.items, 0..) |verb, i| {
        if (i != 0) try out.writer.writeAll(" ");
        try out.writer.writeAll(switch (verb) {
            .move => "m",
            .line => "l",
            .quad => "q",
            .cubic => "c",
            else => "z",
        });
        for (outline.points.items[at..][0..verb.points()]) |p| try out.writer.print(" {d} {d}", .{ @round(p.x * 100) / 100, @round(-p.y * 100) / 100 + 0.0 });
        at += verb.points();
    }
    return out.written();
}

test "each operator of a PostScript letter draws what Adobe's note says" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_][2][]const u8{
        .{ "500 10 20 rmoveto 100 200 -100 hlineto endchar", "m 10 20 l 110 20 l 110 220 l 10 220 z" },
        .{ "10 hmoveto 5 6 7 8 rlineto endchar", "m 10 0 l 15 6 l 22 14 z" },
        .{ "7 20 vmoveto 100 1200 -100 vlineto 3 hmoveto 4 5 rlineto", "m 0 20 l 0 120 l 1200 120 l 1200 20 z m 1203 20 l 1207 25 z" },
        // A width, stems and a mask whose stems are not said: three of them, in one byte.
        .{ "300 0 10 hstemhm 0 10 20 5 hintmask vmoveto 1 1 rmoveto 2 hlineto endchar", "m 1 1 l 3 1 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 rrcurveto endchar", "m 0 0 c 1 2 4 6 9 12 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 10 10 rcurveline endchar", "m 0 0 c 1 2 4 6 9 12 l 19 22 z" },
        .{ "0 hmoveto 10 10 1 2 3 4 5 6 rlinecurve endchar", "m 0 0 l 10 10 c 11 12 14 16 19 22 z" },
        .{ "0 hmoveto 9 1 2 3 4 5 6 7 8 hhcurveto endchar", "m 0 0 c 1 9 3 12 7 12 c 12 12 18 19 26 19 z" },
        .{ "0 hmoveto 9 1 2 3 4 vvcurveto endchar", "m 0 0 c 9 1 11 4 11 8 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 7 8 9 hvcurveto endchar", "m 0 0 c 1 0 3 3 3 7 c 3 12 9 19 17 28 z" },
        .{ "0 hmoveto 1 2 3 4 5 vhcurveto endchar", "m 0 0 c 0 1 2 4 6 9 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 7 hflex endchar", "m 0 0 c 1 0 3 3 7 3 c 12 3 18 0 25 0 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 7 8 9 10 11 12 50 flex endchar", "m 0 0 c 1 2 4 6 9 12 c 16 20 25 30 36 42 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 7 8 9 hflex1 endchar", "m 0 0 c 1 2 4 6 9 6 c 15 6 22 14 31 0 z" },
        .{ "0 hmoveto 1 2 3 4 5 6 7 8 9 9 10 flex1 endchar", "m 0 0 c 1 2 4 6 9 12 c 16 20 25 29 0 39 z" },
        // A part of the font's own and one of its letters', which calls the other.
        .{ "0 hmoveto 4 -106 callsubr endchar", "m 0 0 l 4 0 l 4 7 l 9 7 z" },
        .{ "0 hmoveto 3 4 add 2 mul 7 sub neg 0 exch rlineto 1.5 3 2 div rlineto endchar", "m 0 0 l 0 -7 l 1.5 -5.5 z" },
        .{ "0 hmoveto 1 2 3 3 1 roll 9 0 put 0 get drop drop rlineto 5 6 1 2 ifelse 8 rlineto endchar", "m 0 0 l 3 1 l 8 9 z" },
        // A letter and one over it, by their codes in the standard encoding: A is the second letter here and the acute accent the third.
        .{ "30 40 65 194 endchar", "m 10 20 l 110 20 l 110 220 l 10 220 z m 40 40 l 45 46 l 52 54 z" },
        // Something that is wrong leaves nothing.
        .{ "0 hmoveto 1 1 rlineto -100 callsubr endchar", "" },
        .{ "0 hmoveto 1 1 rlineto drop endchar", "" },
        .{ "endchar", "" },
        .{ "10 10 rmoveto endchar", "" },
    };
    var letters: std.ArrayList([]const u8) = .empty;
    for (cases) |case| try letters.append(arena, try made.program(arena, case[0]));
    var names: std.ArrayList(u16) = .empty;
    for (1..cases.len) |i| try names.append(arena, @intCast(switch (i) {
        1 => 125,
        else => 200 + i,
    }));
    // (The first letter has no name in the list. A's number is 34, and it is letter 0 here, so letter 22 is another one like it.)
    names.items[cases.len - 2] = 34;
    letters.items[cases.len - 1] = letters.items[0];
    const maxp = std.mem.toBytes(std.mem.nativeToBig(u32, 0x00005000)) ++ std.mem.toBytes(std.mem.nativeToBig(u16, cases.len));
    const data = try made.with(arena, &.{
        .{ "CFF ", try made.cff(arena, &.{
            .letters = letters.items,
            .names = names.items,
            .global = &.{try made.program(arena, "7 vlineto 5 hlineto return")},
            .local = &.{ "", try made.program(arena, "hlineto -107 callgsubr return") },
        }) },
        .{ "maxp", &maxp },
    });
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    for (cases[0 .. cases.len - 1], 0..) |case, i| testing.expectEqualStrings(case[1], try said(arena, &font, @intCast(i))) catch |err| {
        std.debug.print("{s}\n", .{case[0]});
        return err;
    };
    try testing.expectEqualStrings("", try said(arena, &font, cases.len));
}

test "a PostScript font whose letters have 2,000 units to the em is as large as one of 1,000" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 0.0005, twice, in nibbles: ".0005" and the end.
    const half = "\x1E\xA0\x00\x5F";
    const data = try made.with(arena, &.{.{ "CFF ", try made.cff(arena, &.{
        .letters = &.{try made.program(arena, "1000 hmoveto 1000 hlineto 2000 vlineto endchar")},
        .matrix = half ++ "\x8B\x8B" ++ half ++ "\x8B\x8B\x0C\x07",
    }) }});
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    // (The sample font's em is 1,024 units.)
    try testing.expectEqualStrings("m 512 0 l 1024 0 l 1024 1024 z", try said(arena, &font, 0));
}

test "one letter for two, for a word, and by a lookup that is far away" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var gsub: made.Bytes = .{ .arena = arena };
    // Scripts, features and lookups; Latin has two features, of which `calt` is not read.
    try gsub.int(u16, &.{ 1, 0, 10, 32, 58 });
    try gsub.int(u16, &.{1});
    try gsub.put("latn");
    try gsub.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, 2, 0, 1 });
    try gsub.int(u16, &.{2});
    try gsub.put("calt");
    try gsub.int(u16, &.{14});
    try gsub.put("liga");
    try gsub.int(u16, &.{ 20, 0, 1, 1, 0, 1, 0 });
    // One lookup of two subtables: the first one says where another is.
    try gsub.int(u16, &.{ 1, 4, 7, 0, 1, 8, 1, 4, 0, 8 });
    // Letters 1 to 3 each have a set, in a run: 1 2 3 is 5 and 1 2 is 4; 2 has none that is a pair; 3 3 is 1.
    try gsub.int(u16, &.{ 1, 12, 3, 22, 42, 44 });
    try gsub.int(u16, &.{ 2, 1, 1, 3, 0 });
    try gsub.int(u16, &.{ 2, 6, 14, 5, 3, 2, 3, 4, 2, 2 });
    try gsub.int(u16, &.{ 0, 1, 4, 1, 2, 3 });
    const data = try made.with(arena, &.{.{ "GSUB", gsub.all.items }});
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    try testing.expectEqual(1, font.ligatures.subtables.len);
    try testing.expectEqualDeep(@TypeOf(font.ligatureOf(&.{}).?){ .glyph = 5, .count = 3 }, font.ligatureOf(&.{ 1, 2, 3, 3 }).?);
    try testing.expectEqual(4, font.ligatureOf(&.{ 1, 2, 2 }).?.glyph);
    try testing.expectEqual(1, font.ligatureOf(&.{ 3, 3 }).?.glyph);
    for ([_][]const u16{ &.{}, &.{1}, &.{ 1, 3 }, &.{ 2, 2 }, &.{ 4, 4 }, &.{ 0, 1 } }) |none| try testing.expectEqual(null, font.ligatureOf(none));
}

test "letters that are joined have a shape for where they stand, and two are one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var gsub: made.Bytes = .{ .arena = arena };
    // Arabic has two features: letter 4 is letter 1 where it begins a run, and 5 is that one with a 3 behind it.
    try gsub.int(u16, &.{ 1, 0, 10, 32, 58 });
    try gsub.int(u16, &.{1});
    try gsub.put("arab");
    try gsub.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, 2, 0, 1 });
    try gsub.int(u16, &.{2});
    try gsub.put("init");
    try gsub.int(u16, &.{14});
    try gsub.put("rlig");
    try gsub.int(u16, &.{ 20, 0, 1, 0, 0, 1, 1 });
    try gsub.int(u16, &.{ 2, 6, 28 });
    try gsub.int(u16, &.{ 1, 0, 1, 8, 2, 8, 1, 4, 1, 1, 1 });
    try gsub.int(u16, &.{ 4, 0, 1, 8, 1, 8, 1, 14, 1, 1, 4, 1, 4, 5, 2, 3 });
    const data = try made.with(arena, &.{.{ "GSUB", gsub.all.items }});
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    var forms: glyphs.joining.Forms = try .of(testing.allocator, &font);
    defer forms.deinit(testing.allocator);
    try testing.expectEqual(4, forms.shaped(1, .initial));
    for ([_]glyphs.joining.Form{ .isolated, .medial, .final }) |form| try testing.expectEqual(1, forms.shaped(1, form));
    try testing.expectEqualDeep(glyphs.Ligature{ .glyph = 5, .count = 2 }, forms.together(&.{ 4, 3, 1 }).?);
    try testing.expectEqual(null, forms.together(&.{ 1, 3 }));
    // Latin has none of it.
    try testing.expectEqual(1, font.substitutes.instead(1));
    try testing.expectEqual(null, font.ligatureOf(&.{ 4, 3 }));
}

test "the letters for a line that goes down are for that alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var gsub: made.Bytes = .{ .arena = arena };
    // Latin has the one feature, whose one lookup has letter 4 for letter 1.
    try gsub.int(u16, &.{ 1, 0, 10, 30, 44 });
    try gsub.int(u16, &.{1});
    try gsub.put("latn");
    try gsub.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, 1, 0 });
    try gsub.int(u16, &.{1});
    try gsub.put("vert");
    try gsub.int(u16, &.{ 8, 0, 1, 0 });
    try gsub.int(u16, &.{ 1, 4, 1, 0, 1, 8, 2, 8, 1, 4, 1, 1, 1 });
    const data = try made.with(arena, &.{.{ "GSUB", gsub.all.items }});
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    var standing = try font.standing(testing.allocator, &.{});
    defer standing.deinit(testing.allocator);
    try testing.expectEqual(4, standing.instead(1));
    try testing.expectEqual(2, standing.instead(2));
    try testing.expectEqual(1, font.substitutes.instead(1));
    // A font without any has the letters that it has.
    var plain: glyphs.Font = try .open(testing.allocator, list.samples.font.data, 0, &.{});
    defer plain.deinit(testing.allocator);
    var none = try plain.standing(testing.allocator, &.{});
    defer none.deinit(testing.allocator);
    try testing.expectEqual(1, none.instead(1));
}

test "a part of a TrueType letter that is turned" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Letter 0: the block, turned a quarter to the left, half as high, and then 100 to the right.
    var turned: made.Bytes = .{ .arena = arena };
    try turned.int(i16, &.{ -1, 0, 0, 0, 0, 0x0083, 1, 100, 0, 0, 0x2000, -0x4000, 0 });
    var block: made.Bytes = .{ .arena = arena };
    try block.int(i16, &.{ 1, 0, 0, 1024, 512, 2, 0 });
    try block.put("\x01\x01\x01");
    try block.int(i16, &.{ 0, 1024, 0, 0, 0, 512 });
    var loca: made.Bytes = .{ .arena = arena };
    const first: u32 = @intCast(turned.all.items.len);
    const both: u32 = @intCast(first + block.all.items.len);
    try loca.int(u32, &.{ 0, first, both, both, both, both, both });
    try turned.put(block.all.items);
    const data = try made.with(arena, &.{ .{ "glyf", turned.all.items }, .{ "loca", loca.all.items } });
    var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
    defer font.deinit(testing.allocator);
    try testing.expectEqualStrings("m 0 0 l 1024 0 l 1024 512 z", try said(arena, &font, 1));
    try testing.expectEqualStrings("m 100 0 l 100 512 l -412 512 z", try said(arena, &font, 0));
}

test "a variable font's PostScript letters stand where its axis does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const data = try made.with(arena, &.{
        .{ "CFF2", try made.cff2(arena, &.{try made.program(arena, "10 20 100 200 2 blend rmoveto 50 60 1 blend 7 hlineto")}) },
        .{ "fvar", try made.axes(arena) },
    });
    for ([_]f32{ 400, 900, 650, 100, 5000, std.math.nan(f32) }, [_][]const u8{
        "m 10 20 l 60 20 l 60 27 z", "m 110 220 l 220 220 l 220 227 z", "m 60 120 l 140 120 l 140 127 z", "m 10 20 l 60 20 l 60 27 z", "m 110 220 l 220 220 l 220 227 z", "m 10 20 l 60 20 l 60 27 z",
    }) |weight, wants| {
        var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{.{ .tag = "wght".*, .value = weight }});
        defer font.deinit(testing.allocator);
        try testing.expectEqualStrings(wants, try said(arena, &font, 0));
    }
}

test "a variable font's TrueType points stand where its axis does, and those between them that nothing is said of" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const variation: made.Table = .{ "gvar", try made.gvar(arena) };
    const axis: made.Table = .{ "fvar", try made.axes(arena) };
    const at_end: []const list.Axis = &.{.{ .tag = "wght".*, .value = 900 }};
    {
        var font: glyphs.Font = try .open(testing.allocator, try made.with(arena, &.{ axis, variation }), 0, at_end);
        defer font.deinit(testing.allocator);
        try testing.expectEqualStrings("m 0 0 l 0 1024 l 1124 1024 l 1124 -40 z", try said(arena, &font, 1));
        // The width is that of the outline's own points where no table has it.
        try testing.expectEqual(1124.0 / 1024.0, font.advanceOf(1));
        try testing.expectEqual(1, font.advanceOf(2));
        const parts = try said(arena, &font, 4);
        // (The second part has the block as it is there, at a quarter of its size.)
        try testing.expectEqualStrings("m 224 0 l 480 512 l 736 0 z m 416 64 l 544 64 l 544 192 l 416 192 z m 384 768 l 384 1024 l 665 1024 l 665 758 z", parts);
    }
    {
        // Halfway, and a map that has the axis at three quarters there.
        var avar: made.Bytes = .{ .arena = arena };
        try avar.int(u16, &.{ 1, 0, 0, 1, 4, 0xC000, 0xC000, 0, 0, 8192, 12288, 16384, 16384 });
        var hvar: made.Bytes = .{ .arena = arena };
        try hvar.int(u16, &.{ 1, 0 });
        try hvar.int(u32, &.{ 20, 0, 0, 0 });
        try hvar.put(try made.store(arena, &.{ 0, 200, 0, 0, 0, 0 }));
        const data = try made.with(arena, &.{ axis, variation, .{ "avar", avar.all.items }, .{ "HVAR", hvar.all.items } });
        var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{.{ .tag = "wght".*, .value = 650 }});
        defer font.deinit(testing.allocator);
        try testing.expectEqualStrings("m 0 0 l 0 1024 l 1099 1024 l 1099 -30 z", try said(arena, &font, 1));
        try testing.expectEqual((1024.0 + 150.0) / 1024.0, font.advanceOf(1));
    }
    // Numbers of 32 bits, which more than fill one when they are added: a letter is no wider than its table can say.
    for ([_]struct { i32, i32 }{ .{ std.math.maxInt(i32), 0xFFFF }, .{ std.math.minInt(i32), 0 } }) |row| {
        const by, const wide = row;
        var hvar: made.Bytes = .{ .arena = arena };
        try hvar.int(u16, &.{ 1, 0 });
        try hvar.int(u32, &.{ 20, 0, 0, 0 });
        try hvar.int(u16, &.{1});
        try hvar.int(u32, &.{12});
        try hvar.int(u16, &.{1});
        try hvar.int(u32, &.{22});
        try hvar.int(u16, &.{ 1, 1, 0, 16384, 16384, 2, 0x8001, 1, 0 });
        try hvar.int(i32, &.{ 0, by });
        var font: glyphs.Font = try .open(testing.allocator, try made.with(arena, &.{ axis, variation, .{ "HVAR", hvar.all.items } }), 0, at_end);
        defer font.deinit(testing.allocator);
        try testing.expectEqual(wide, (glyphs.words.Reader{ .font = &font }).advanceOf(1));
    }
    {
        var font: glyphs.Font = try .open(testing.allocator, try made.with(arena, &.{ axis, variation }), 0, &.{});
        defer font.deinit(testing.allocator);
        try testing.expectEqualStrings("m 0 0 l 0 1024 l 1024 1024 l 1024 0 z", try said(arena, &font, 1));
    }
}

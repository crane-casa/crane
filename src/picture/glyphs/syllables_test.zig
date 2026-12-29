//! Syllables of Hindi in a font every rule of which is known (made_fonts.zig `hindi`), where those of Khmer and Burmese end, and marks of Thai. (That real words are shaped as HarfBuzz 15.2.0 shapes them was compared by
//! hand: 38,934 of them in 34 fonts, for twelve scripts, and none was another. Of 192,000 made of letters without sense in these and 111,000 in 37 more, 1,403 and 2,424 were, all but 7 in two fonts of
//! Apple's, for Gurmukhi and Sinhala, which HarfBuzz takes by the rules in Apple's own tables. By those Malayalam is shaped, 1,272 words in two fonts, and Tibetan: the same letters, a sixtieth of an em less near.
//! Of Thai and Lao 2,620 words and 6,000 without sense in fifteen fonts: the same as HarfBuzz's in all of Noto's and in Thonburi; in Apple's other fonts for Thai the words are those of macOS itself, which HarfBuzz differs from; in
//! Tahoma a tone stands on the vowel's mark, as the font says, whose classes HarfBuzz does not believe; and in two fonts for Lao it goes by Apple's tables and not by the font's others.)

const std = @import("std");
const made_fonts = @import("made_fonts.zig");
const syllables = @import("syllables.zig");
const words = @import("words.zig");
const Font = @import("font.zig").Font;
const Hindi = made_fonts.Hindi;
const testing = std.testing;

const Seen = struct { is: Hindi, x: i32 = 0, y: i32 = 0 };

/// What is seen of `text`, each letter with its place from where the one before it ends.
fn expect(font: *const Font, all: *words.Words, text: []const u8, wanted: []const Seen) !void {
    errdefer std.debug.print("{s}\n", .{text});
    var characters: [16]u21 = undefined;
    var count: usize = 0;
    // utf-8: the texts are those of this file.
    var each = (try std.unicode.Utf8View.init(text)).iterator();
    while (each.nextCodepoint()) |character| : (count += 1) characters[count] = character;
    const reader: words.Reader = .{ .font = font };
    const shaper = (try all.shaperOf(testing.allocator, reader, characters[0])).?;
    var buffer: syllables.Buffer = .{};
    shaper.shape(reader, characters[0..count], true, &buffer);
    var seen: [16]Seen = undefined;
    for (buffer.all(), seen[0..buffer.len]) |*item, *own| own.* = .{ .is = @fromBackingInt(@intCast(item.glyph)), .x = item.x, .y = item.y };
    try testing.expectEqualSlices(Seen, wanted, seen[0..buffer.len]);
}

test "a syllable is the letters that its font has for it, in the order of the line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const font: Font = try .open(arena.allocator(), try made_fonts.hindi(arena.allocator()), 0, &.{});
    var all: words.Words = .{ .tables = .of(&font) };
    defer all.deinit(testing.allocator);
    const rows = [_]struct { []const u8, []const Seen }{
        .{ "\u{915}\u{924}", &.{ .{ .is = .ka }, .{ .is = .ta } } },
        // The sign of an I stands before the letter that it is spoken behind, also where that is two joined to one, or a half one and a whole.
        .{ "\u{915}\u{93F}", &.{ .{ .is = .i }, .{ .is = .ka } } },
        .{ "\u{915}\u{94D}\u{937}\u{93F}\u{924}", &.{ .{ .is = .i }, .{ .is = .kssa }, .{ .is = .ta } } },
        .{ "\u{915}\u{94D}\u{924}\u{93F}", &.{ .{ .is = .i }, .{ .is = .half_ka }, .{ .is = .ta } } },
        // One that is not to be joined has its halant.
        .{ "\u{915}\u{94D}\u{200C}\u{937}", &.{ .{ .is = .ka }, .{ .is = .halant }, .{ .is = .ssa } } },
        .{ "\u{915}\u{94D}\u{200D}\u{937}", &.{ .{ .is = .half_ka }, .{ .is = .ssa } } },
        // An E is on its letter, by their points, and the hook of an R on the letter that comes after it.
        .{ "\u{924}\u{915}\u{947}", &.{ .{ .is = .ta }, .{ .is = .ka }, .{ .is = .e, .x = 100 - 5 - 2, .y = 700 - 7 } } },
        .{ "\u{930}\u{94D}\u{924}", &.{ .{ .is = .ta }, .{ .is = .hook, .x = 110 - 5 - 4, .y = 710 - 7 } } },
        // What has no letter is on a circle.
        .{ "\u{93F}", &.{ .{ .is = .i }, .{ .is = .circle } } },
    };
    for (rows) |row| try expect(&font, &all, row[0], row[1]);
}

test "a word is as wide as its syllables, the second time too, and a font without rules says nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const font: Font = try .open(arena.allocator(), try made_fonts.hindi(arena.allocator()), 0, &.{});
    const reader: words.Reader = .{ .font = &font };
    var all: words.Words = .{ .tables = .of(&font) };
    defer all.deinit(testing.allocator);
    const text = [_]u21{ 0x915, 0x94D, 0x937, 0x93F, 0x924, 0x947 };
    var each: [text.len]i32 = undefined;
    for (0..2) |_| {
        each = undefined;
        try testing.expectEqual(2, all.widthsOf(testing.allocator, reader, 2048, &text, &each));
        try testing.expectEqual([2]i32{ 32 + 256, 4 }, each[0..2].*);
    }
    // In 1/2048 em, whatever the font counts in.
    var other: words.Words = .{ .tables = .of(&font) };
    defer other.deinit(testing.allocator);
    try testing.expectEqual(2, other.widthsOf(testing.allocator, reader, 1024, &text, &each));
    try testing.expectEqual([2]i32{ 2 * (32 + 256), 8 }, each[0..2].*);
    // It has rules for one script.
    try testing.expectEqual(0, all.widthsOf(testing.allocator, reader, 2048, &.{ 0x995, 0x9BF }, &each));
    var none: words.Words = .{};
    defer none.deinit(testing.allocator);
    for (0..2) |_| try testing.expectEqual(0, none.widthsOf(testing.allocator, reader, 2048, &text, &each));
}

test "rules that are cut off lead nowhere" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const font: Font = try .open(arena.allocator(), try made_fonts.hindi(arena.allocator()), 0, &.{});
    const reader: words.Reader = .{ .font = &font };
    const whole: words.Tables = .of(&font);
    const text = [_]u21{ 0x930, 0x94D, 0x915, 0x94D, 0x937, 0x93F, 0x924, 0x947, 0x200D };
    var each: [text.len]i32 = undefined;
    inline for ([_][]const u8{ "gsub", "gpos", "gdef" }) |name| for (0..@field(whole, name).len) |end| {
        var tables = whole;
        @field(tables, name) = @field(whole, name)[0..end];
        var all: words.Words = .{ .tables = tables };
        defer all.deinit(testing.allocator);
        _ = all.widthsOf(testing.allocator, reader, 2048, &text, &each);
    };
}

test "the sign of an AM in Thai is a ring on the letter, below the tone, and an AA behind it; and no mark has room of its own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Thai = made_fonts.Thai;
    const font: Font = try .open(arena.allocator(), try made_fonts.thai(arena.allocator()), 0, &.{});
    const reader: words.Reader = .{ .font = &font };
    var all: words.Words = .{ .tables = .of(&font) };
    defer all.deinit(testing.allocator);
    const shaper = (try all.shaperOf(testing.allocator, reader, 0xE19)).?;
    // "Water", and a PO with the mark of a short vowel, which hangs over the letter before it where the font has no place for it.
    for ([_]struct { []const u21, []const Seen_ }{
        .{ &.{ 0xE19, 0xE48, 0xE33 }, &.{ .{ .no, 0, 2 }, .{ .ring_and_tone, -128, 0 }, .{ .aa, 0, 8 } } },
        .{ &.{ 0xE1B, 0xE47, 0xE19 }, &.{ .{ .po, 0, 4 }, .{ .short, -16, 0 }, .{ .no, 0, 2 } } },
        .{ &.{ 0xE19, 0xE33 }, &.{ .{ .no, 0, 2 }, .{ .ring, -64, 0 }, .{ .aa, 0, 8 } } },
    }) |row| {
        var buffer: syllables.Buffer = .{};
        shaper.shape(reader, row[0], true, &buffer);
        var seen: [8]Seen_ = undefined;
        for (buffer.all(), seen[0..buffer.len]) |*item, *own| own.* = .{ @as(Thai, @fromBackingInt(@intCast(item.glyph))), item.x, item.advance };
        try testing.expectEqualDeep(row[1], seen[0..buffer.len]);
    }
    var each: [8]i32 = undefined;
    try testing.expectEqual(2, all.widthsOf(testing.allocator, reader, 2048, &.{ 0xE19, 0xE48, 0xE33, 0xE1B, 0xE47 }, &each));
    try testing.expectEqual([2]i32{ 10, 4 }, each[0..2].*);
}

const Seen_ = struct { made_fonts.Thai, i32, i32 };

//! Letters of the font of the display list's samples, every number of which is known, and of the built-in ones.

const std = @import("std");
const list = @import("display_list");
const glyphs = @import("root.zig");
const testing = std.testing;
const sample = list.samples.font;
const Point = list.Point;

fn expectLetter(font: *const glyphs.Font, glyph: u16, size: f32, look: glyphs.Look, verbs: []const list.Verb, points: []const Point) !void {
    var outline: glyphs.Outline = .{};
    defer outline.deinit(testing.allocator);
    try font.outline(testing.allocator, glyph, size, look, &outline);
    try testing.expectEqualSlices(list.Verb, verbs, outline.verbs.items);
    try testing.expectEqualSlices(Point, points, outline.points.items);
}

test "the sample font's letters have the outlines that its numbers say" {
    var font: glyphs.Font = try .open(testing.allocator, sample.data, 0, &.{});
    defer font.deinit(testing.allocator);
    for ([_]u21{ 'A', 'B', 'O', 0xC9, ' ', 'x', 0x1F600 }) |character| try testing.expectEqual(sample.glyphOf(character), font.glyphOf(character));
    for (sample.advances, 0..) |advance, glyph| try testing.expectEqual(@as(f32, @floatFromInt(advance)) / 1024, font.advanceOf(@intCast(glyph)));
    const four = [_]list.Verb{ .move, .line, .line, .line, .close };
    try expectLetter(&font, 1, 16, .{}, &four, &.{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = -16 }, .{ .x = 16, .y = -16 }, .{ .x = 16, .y = 0 } });
    try expectLetter(&font, 1, 16, .{ .slant = 0.25 }, &four, &.{ .{ .x = 0, .y = 0 }, .{ .x = 4, .y = -16 }, .{ .x = 20, .y = -16 }, .{ .x = 16, .y = 0 } });
    try expectLetter(&font, 1, 16, .{ .embolden = 1.0 / 16.0 }, &four, &.{ .{ .x = -1, .y = 1 }, .{ .x = -1, .y = -17 }, .{ .x = 17, .y = -17 }, .{ .x = 17, .y = 1 } });
    // The triangle at half its size with its hole, and the block over it.
    try expectLetter(&font, 4, 16, .{}, &([_]list.Verb{ .move, .line, .line, .close } ++ four ++ four), &.{
        .{ .x = 4, .y = 0 },    .{ .x = 8, .y = -8 },   .{ .x = 12, .y = 0 },
        .{ .x = 7, .y = -1 },   .{ .x = 9, .y = -1 },   .{ .x = 9, .y = -3 },
        .{ .x = 7, .y = -3 },   .{ .x = 6, .y = -12 },  .{ .x = 6, .y = -16 },
        .{ .x = 10, .y = -16 }, .{ .x = 10, .y = -12 },
    });
    try expectLetter(&font, 5, 16, .{}, &.{}, &.{});
    try expectLetter(&font, 6, 16, .{}, &.{}, &.{});
}

test "a ring whose inner side has no point on it covers what a ring does" {
    var font: glyphs.Font = try .open(testing.allocator, sample.data, 0, &.{});
    defer font.deinit(testing.allocator);
    var outline: glyphs.Outline = .{};
    defer outline.deinit(testing.allocator);
    try font.outline(testing.allocator, 3, 64, .{}, &outline);
    const mask = try glyphs.cover(testing.allocator, &outline, .nonzero);
    defer testing.allocator.free(mask.coverage);
    try testing.expectEqual([4]i64{ 0, -64, 64, 64 }, [4]i64{ mask.left, mask.top, mask.width, mask.height });
    var sum: u64 = 0;
    for (mask.coverage) |one| sum += one;
    // (Of eight arcs each: the polygon of their ends, and two thirds of the triangle that each end and what the arc bends to make. 916,288 units outside, 229,072 inside.)
    try testing.expectApproxEqRel((916288.0 - 229072.0) / 256.0, @as(f64, @floatFromInt(sum)) / 255, 0.001);
    try testing.expectEqual(0, mask.at(32, -32));
    try testing.expectEqual(255, mask.at(8, -32));
    try testing.expectEqual(0, mask.at(1, -2));
}

test "a letter's mask stands at a quarter of a pixel, is made once, and the oldest go" {
    var font: glyphs.Font = try .open(testing.allocator, sample.data, 0, &.{});
    defer font.deinit(testing.allocator);
    var masks: glyphs.Masks = .init(testing.allocator, 4096);
    defer masks.deinit();
    const one = (try masks.at(&font, 7, 1, 8, .{}, .{ .x = 10.3, .y = 20.4 })).?;
    try testing.expectEqual([4]i64{ 10, 12, 9, 8 }, [4]i64{ one.left, one.top, one.width, one.height });
    try testing.expectEqualSlices(u8, &.{ 191, 255, 255, 255, 255, 255, 255, 255, 64 }, one.coverage[0..9]);
    const again = (try masks.at(&font, 7, 1, 8, .{}, .{ .x = -3.8, .y = -0.6 })).?;
    try testing.expectEqual([2]i32{ -4, -9 }, [2]i32{ again.left, again.top });
    try testing.expectEqual(one.coverage.ptr, again.coverage.ptr);
    try testing.expectEqual(1, masks.made);
    // (A space has one too, so that nobody asks the font for it again.)
    for (0..2) |_| try testing.expectEqual(null, try masks.at(&font, 7, 5, 8, .{}, .{}));
    try testing.expectEqual(2, masks.made);
    for (0..3) |_| _ = (try masks.at(&font, 0, 1, 8, .{}, .{})).?;
    try testing.expectEqual(5, masks.made);
    for (1..200) |i| {
        _ = (try masks.at(&font, 7, 2, @floatFromInt(i % 40 + 1), .{}, .{ .x = @as(f32, @floatFromInt(i % 4)) / 4 })).?;
        try testing.expect(masks.bytes <= 4096);
    }
    // One that is larger than all that there is room for is there for who asked.
    try testing.expectEqual(512 * 512, (try masks.at(&font, 7, 1, 512, .{}, .{})).?.coverage.len);
    try testing.expectEqual(null, try masks.at(&font, 7, 1, 512, .{}, .{ .x = std.math.nan(f32) }));
}

test "the built-in faces open, and have the letters that a page's text has" {
    for (std.enums.values(glyphs.builtin.Face)) |face| {
        // (It has signs alone: tools/fonts/make_built_in_faces.zig looks at it.)
        if (face == .math) continue;
        const data = try glyphs.builtin.data(testing.allocator, face);
        defer testing.allocator.free(data);
        var font: glyphs.Font = try .open(testing.allocator, data, 0, &.{});
        defer font.deinit(testing.allocator);
        try testing.expectEqual(2048, font.units_per_em);
        var outline: glyphs.Outline = .{};
        defer outline.deinit(testing.allocator);
        // Letters of three scripts, with an accent, and signs.
        for ([_]u21{ 'a', 'g', 'W', '&', 0xC9, 0xDF, 0x3A9, 0x3AE, 0x416, 0x451, 0x2014, 0x201C, 0x20AC }) |character| {
            const glyph = font.glyphOf(character);
            try testing.expect(glyph != 0);
            outline.clear();
            try font.outline(testing.allocator, glyph, 1, .{}, &outline);
            const box = outline.bounds().?;
            try testing.expect(box.least.x > -0.3 and box.most.x < font.advanceOf(glyph) + 0.3 and box.least.y > -1.1 and box.most.y < 0.4);
        }
    }
}

test "a block is one as wide as its advance and as high as letters are; a dash, a full stop and an l of straight lines are none" {
    const allocator = testing.allocator;
    var letter: glyphs.Outline = .{};
    defer letter.deinit(allocator);
    for ([_]glyphs.builtin.Face{ .dejavu_sans, .sans }, [_][]const u21{ &.{0x2588}, &.{ 'l', 'I', '.', '-', '_', 0x2014, 'H', ' ' } }, [_]bool{ true, false }) |face, characters, is_block| {
        const data = try glyphs.builtin.data(allocator, face);
        defer allocator.free(data);
        var font = try glyphs.Font.open(allocator, data, 0, &.{});
        defer font.deinit(allocator);
        for (characters) |character| {
            const glyph = font.glyphOf(character);
            // (Which the font has: else this says nothing.)
            try testing.expect(glyph != 0);
            for ([_]f32{ 10, 13.5, 40 }) |size| {
                letter.clear();
                try font.outline(allocator, glyph, size, .{}, &letter);
                const own = font.blockOf(glyph, size, &letter);
                try testing.expectEqual(is_block, own != null);
                if (own) |box| try testing.expect(box.width >= font.advanceOf(glyph) * size - 0.05 and box.height > size / 2);
            }
        }
    }
}

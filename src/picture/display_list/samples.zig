//! Ten display lists made by hand, one for each part of what who draws one has to know, for the tests of the raster, of the PDF writer, and of whoever else reads one.
//! With each goes what is sure of its picture: pixels that have one colour whatever way a renderer has of edges and of curves, at one pixel to the CSS pixel, on white.

const std = @import("std");
const root = @import("root.zig");
pub const font = @import("sample_font.zig");
const Builder = root.Builder;
const Owned = root.Owned;
const Error = @import("builder.zig").Error;

pub const Sample = struct {
    name: []const u8,
    /// What there is to be seen, for a person.
    says: []const u8,
    size: root.Point,
    build: *const fn (*Builder) Error!void,
    pixels: []const Pixel,

    pub fn make(self: *const Sample, allocator: std.mem.Allocator) (Error || error{BadList})!Owned {
        var b: Builder = .init(allocator);
        defer b.deinit();
        try self.build(&b);
        return b.finish(self.size);
    }
};

/// The pixel whose corner is `x`, `y` has the colour `rgb`, to `within` in each part.
pub const Pixel = struct { x: u32, y: u32, rgb: u24, within: u8 = 1 };

const red: root.Color = .hex(0xFF0000);
const green: root.Color = .hex(0x008000);
const blue: root.Color = .hex(0x0000FF);
const black: root.Color = .black;

fn plain(color: root.Color) root.Paint {
    return .of(color);
}

pub const all = [_]Sample{
    .{
        .name = "boxes",
        .says = "A page's boxes: one over another, one see-through, two that touch between two pixels with no line between them, and one thinner than a pixel that is a line all the same.",
        .size = .{ .x = 200, .y = 100 },
        .build = boxes,
        .pixels = &.{
            .{ .x = 5, .y = 5, .rgb = 0xEEEEEE },
            .{ .x = 30, .y = 30, .rgb = 0xFF0000 },
            // Blue over red, half of each; and over the grey.
            .{ .x = 60, .y = 45, .rgb = 0x800080 },
            .{ .x = 85, .y = 65, .rgb = 0x7777F7 },
            // 110.375 to 120.5 and on to 130.625: 110 to 121 and 121 to 131.
            .{ .x = 109, .y = 25, .rgb = 0xEEEEEE },
            .{ .x = 110, .y = 25, .rgb = 0x008000 },
            .{ .x = 120, .y = 25, .rgb = 0x008000 },
            .{ .x = 121, .y = 25, .rgb = 0x0000FF },
            .{ .x = 130, .y = 25, .rgb = 0x0000FF },
            .{ .x = 131, .y = 25, .rgb = 0xEEEEEE },
            // An eighth of a pixel high at 60.25: the row 60.
            .{ .x = 150, .y = 59, .rgb = 0xEEEEEE },
            .{ .x = 150, .y = 60, .rgb = 0x000000 },
            .{ .x = 150, .y = 61, .rgb = 0xEEEEEE },
            // One of a fifth, exactly where it is: a fifth of black over the grey.
            .{ .x = 150, .y = 70, .rgb = 0xBEBEBE, .within = 2 },
        },
    },
    .{
        .name = "borders",
        .says = "Borders: a ring with round corners in one colour around a round box, four sides in four colours that meet aslant, a dashed and a dotted line.",
        .size = .{ .x = 200, .y = 100 },
        .build = borders,
        .pixels = &.{
            // The ring, 10 to 90, with sides of 8 and corners of 20.
            .{ .x = 50, .y = 12, .rgb = 0x0000FF },
            .{ .x = 12, .y = 50, .rgb = 0x0000FF },
            .{ .x = 50, .y = 50, .rgb = 0xFFFF00 },
            .{ .x = 27, .y = 27, .rgb = 0xFFFFFF },
            .{ .x = 22, .y = 50, .rgb = 0xFFFFFF },
            .{ .x = 10, .y = 10, .rgb = 0xFFFFFF },
            .{ .x = 18, .y = 18, .rgb = 0x0000FF },
            // The four sides of 110 to 190, 10 to 50, each 10 wide.
            .{ .x = 150, .y = 12, .rgb = 0xFF0000 },
            .{ .x = 187, .y = 30, .rgb = 0x008000 },
            .{ .x = 150, .y = 47, .rgb = 0x0000FF },
            .{ .x = 113, .y = 30, .rgb = 0x000000 },
            .{ .x = 150, .y = 30, .rgb = 0xFFFFFF },
            .{ .x = 116, .y = 11, .rgb = 0xFF0000 },
            .{ .x = 111, .y = 17, .rgb = 0x000000 },
            // Dashes of 10 with gaps of 5, from 110 on, in the rows 68 to 72.
            .{ .x = 112, .y = 70, .rgb = 0x000000 },
            .{ .x = 122, .y = 70, .rgb = 0xFFFFFF },
            .{ .x = 127, .y = 70, .rgb = 0x000000 },
            // Dots 8 wide, every 16 from 114 on, around the row 86.
            .{ .x = 114, .y = 86, .rgb = 0xFF0000 },
            .{ .x = 122, .y = 86, .rgb = 0xFFFFFF },
            .{ .x = 130, .y = 86, .rgb = 0xFF0000 },
        },
    },
    .{
        .name = "letters",
        .says = "Letters of a font whose shapes are known (sample_font.zig): a square, a triangle with a hole, a ring, one made of two others; one made bolder and one leaning; one see-through text.",
        .size = .{ .x = 200, .y = 100 },
        .build = letters,
        .pixels = &.{
            // "A" is 16 to 48 across and 8 to 40 down.
            .{ .x = 20, .y = 12, .rgb = 0x000000 },
            .{ .x = 46, .y = 38, .rgb = 0x000000 },
            .{ .x = 50, .y = 12, .rgb = 0xFFFFFF },
            .{ .x = 30, .y = 42, .rgb = 0xFFFFFF },
            // "B" from 48 on: its foot, its hole (60 to 68, 28 to 36), and beside its top.
            .{ .x = 53, .y = 38, .rgb = 0x000000 },
            .{ .x = 63, .y = 31, .rgb = 0xFFFFFF },
            .{ .x = 63, .y = 20, .rgb = 0x000000 },
            .{ .x = 50, .y = 12, .rgb = 0xFFFFFF },
            // "O" from 80 on: its left side, the middle, a corner.
            .{ .x = 83, .y = 24, .rgb = 0x000000 },
            .{ .x = 95, .y = 24, .rgb = 0xFFFFFF },
            .{ .x = 80, .y = 8, .rgb = 0xFFFFFF },
            // "É" from 112 on: a small square over a small triangle.
            .{ .x = 127, .y = 12, .rgb = 0x000000 },
            .{ .x = 128, .y = 19, .rgb = 0xFFFFFF },
            .{ .x = 124, .y = 38, .rgb = 0x000000 },
            // Bolder by a sixteenth of 32 px: two more on each side of 16 to 48, 52 to 84.
            .{ .x = 14, .y = 60, .rgb = 0x008000 },
            .{ .x = 49, .y = 60, .rgb = 0x008000 },
            .{ .x = 12, .y = 60, .rgb = 0xFFFFFF },
            // Leaning by a quarter: the top of 80 to 112 is eight to the right.
            .{ .x = 81, .y = 54, .rgb = 0xFFFFFF },
            .{ .x = 117, .y = 54, .rgb = 0x0000FF },
            .{ .x = 82, .y = 82, .rgb = 0x0000FF },
            .{ .x = 115, .y = 82, .rgb = 0xFFFFFF },
            // Two see-through letters beside one another.
            .{ .x = 140, .y = 60, .rgb = 0xFF8080 },
            .{ .x = 170, .y = 60, .rgb = 0xFF8080 },
        },
    },
    .{
        .name = "pictures",
        .says = "A picture of four pixels: as large as it is, larger by its nearest pixels, larger and smooth, half of it alone, see-through, and a large one made small.",
        .size = .{ .x = 200, .y = 100 },
        .build = pictures,
        .pixels = &.{
            .{ .x = 5, .y = 5, .rgb = 0xFF0000 },
            .{ .x = 6, .y = 5, .rgb = 0x008000 },
            .{ .x = 5, .y = 6, .rgb = 0x0000FF },
            .{ .x = 6, .y = 6, .rgb = 0xFFFFFF },
            .{ .x = 7, .y = 5, .rgb = 0xFFFFFF },
            // 40 px for each.
            .{ .x = 21, .y = 11, .rgb = 0xFF0000 },
            .{ .x = 59, .y = 49, .rgb = 0xFF0000 },
            .{ .x = 60, .y = 49, .rgb = 0x008000 },
            .{ .x = 59, .y = 50, .rgb = 0x0000FF },
            // Smooth: a corner is its pixel's, for a quarter of the width, and the middle is all four.
            .{ .x = 111, .y = 11, .rgb = 0xFF0000 },
            .{ .x = 129, .y = 29, .rgb = 0x805979, .within = 6 },
            // Its right half, 160 to 180.
            .{ .x = 162, .y = 12, .rgb = 0x008000 },
            .{ .x = 178, .y = 12, .rgb = 0x008000 },
            .{ .x = 170, .y = 28, .rgb = 0xFFFFFF },
            // Half see-through.
            .{ .x = 111, .y = 61, .rgb = 0xFF8080 },
            // A board of black and white pixels, 64 wide, in 8: grey.
            .{ .x = 164, .y = 64, .rgb = 0x808080, .within = 2 },
        },
    },
    .{
        .name = "clips",
        .says = "What is seen in a rectangle alone, in one with round corners in it, in a star whose middle is a hole, and in nothing.",
        .size = .{ .x = 200, .y = 100 },
        .build = clips,
        .pixels = &.{
            .{ .x = 9, .y = 50, .rgb = 0xFFFFFF },
            .{ .x = 12, .y = 50, .rgb = 0xFF0000 },
            .{ .x = 79, .y = 50, .rgb = 0xFF0000 },
            .{ .x = 80, .y = 50, .rgb = 0xFFFFFF },
            .{ .x = 21, .y = 68, .rgb = 0xFF0000 },
            .{ .x = 45, .y = 22, .rgb = 0x0000FF },
            .{ .x = 45, .y = 45, .rgb = 0x0000FF },
            // The star around 150, 50.
            .{ .x = 150, .y = 20, .rgb = 0x008000 },
            .{ .x = 150, .y = 50, .rgb = 0xFFFFFF },
            .{ .x = 120, .y = 20, .rgb = 0xFFFFFF },
        },
    },
    .{
        .name = "transforms",
        .says = "A box twice as large, one turned by 45 degrees with a letter on it, one turned by 90 that is on whole pixels still, and one seen from the side.",
        .size = .{ .x = 200, .y = 100 },
        .build = transforms,
        .pixels = &.{
            .{ .x = 10, .y = 10, .rgb = 0xFF0000 },
            .{ .x = 29, .y = 29, .rgb = 0xFF0000 },
            .{ .x = 30, .y = 29, .rgb = 0xFFFFFF },
            // Around 70, 50, the corners 28.28 away.
            .{ .x = 70, .y = 24, .rgb = 0x0000FF },
            .{ .x = 45, .y = 50, .rgb = 0x0000FF },
            .{ .x = 52, .y = 32, .rgb = 0xFFFFFF },
            .{ .x = 70, .y = 40, .rgb = 0xFFFFFF },
            // 110.4 to 130.4 across and 20 to 60 down, after a quarter of a turn: 110 to 130.
            .{ .x = 110, .y = 40, .rgb = 0x008000 },
            .{ .x = 129, .y = 40, .rgb = 0x008000 },
            .{ .x = 130, .y = 40, .rgb = 0xFFFFFF },
            // Its left side is 40 high and its right one 20.
            .{ .x = 151, .y = 32, .rgb = 0x000000 },
            .{ .x = 187, .y = 32, .rgb = 0xFFFFFF },
            .{ .x = 187, .y = 50, .rgb = 0x000000 },
        },
    },
    .{
        .name = "gradients",
        .says = "Gradients: across, with a hard edge in the middle, over and over; from a point outwards, as an ellipse; around a point; from a colour to nothing, both ways to mix them.",
        .size = .{ .x = 200, .y = 100 },
        .build = gradients,
        .pixels = &.{
            // Black to white over 80 px.
            .{ .x = 10, .y = 15, .rgb = 0x020202, .within = 2 },
            .{ .x = 50, .y = 15, .rgb = 0x818181, .within = 2 },
            // Red to the middle, and then blue.
            .{ .x = 49, .y = 35, .rgb = 0xFF0000 },
            .{ .x = 50, .y = 35, .rgb = 0x0000FF },
            // Stripes of 5.
            .{ .x = 12, .y = 55, .rgb = 0x008000 },
            .{ .x = 17, .y = 55, .rgb = 0xFFFFFF },
            .{ .x = 22, .y = 55, .rgb = 0x008000 },
            // The ellipse, 40 across and 20 down around 140, 30.
            .{ .x = 140, .y = 30, .rgb = 0xFFFF00, .within = 12 },
            .{ .x = 101, .y = 11, .rgb = 0x0000FF },
            // Around 120, 75: right black, left the middle.
            .{ .x = 135, .y = 76, .rgb = 0x030303, .within = 4 },
            .{ .x = 105, .y = 75, .rgb = 0x808080, .within = 3 },
            // Red to nothing, over white: halfway FF8080. The same without its alpha in the mixing, to a black of nothing: BF8080.
            .{ .x = 170, .y = 65, .rgb = 0xFF8080, .within = 3 },
            .{ .x = 170, .y = 85, .rgb = 0xBF8080, .within = 3 },
        },
    },
    .{
        .name = "tiles",
        .says = "Backgrounds that repeat: a picture, a gradient that is a board, one with room between, one that begins outside, and one that turns.",
        .size = .{ .x = 200, .y = 100 },
        .build = tiles,
        .pixels = &.{
            .{ .x = 10, .y = 10, .rgb = 0xFF0000 },
            .{ .x = 11, .y = 10, .rgb = 0x008000 },
            .{ .x = 12, .y = 10, .rgb = 0xFF0000 },
            .{ .x = 10, .y = 11, .rgb = 0x0000FF },
            .{ .x = 49, .y = 49, .rgb = 0xFFFFFF },
            // Black and white, 10 px each.
            .{ .x = 65, .y = 15, .rgb = 0x000000 },
            .{ .x = 75, .y = 15, .rgb = 0xFFFFFF },
            .{ .x = 85, .y = 35, .rgb = 0x000000 },
            // 8 of red every 16.
            .{ .x = 113, .y = 13, .rgb = 0xFF0000 },
            .{ .x = 121, .y = 13, .rgb = 0xFFFFFF },
            .{ .x = 129, .y = 29, .rgb = 0xFF0000 },
            .{ .x = 113, .y = 21, .rgb = 0xFFFFFF },
            // Alone, and half see-through.
            .{ .x = 165, .y = 15, .rgb = 0x80C080 },
            .{ .x = 185, .y = 15, .rgb = 0xFFFFFF },
        },
    },
    .{
        .name = "sheets",
        .says = "Layers: two boxes that are see-through as one, one that multiplies, a mask, a blurred one, one without its colours, and a filter of what is under it.",
        .size = .{ .x = 200, .y = 100 },
        .build = sheets,
        .pixels = &.{
            // Red and green over it, at half: no red shines through the green.
            .{ .x = 12, .y = 12, .rgb = 0xFF8080 },
            .{ .x = 30, .y = 30, .rgb = 0x80C080 },
            // Yellow times cyan.
            .{ .x = 75, .y = 25, .rgb = 0x00FF00 },
            .{ .x = 65, .y = 15, .rgb = 0xFFFF00 },
            // The mask lets the left half through.
            .{ .x = 115, .y = 25, .rgb = 0x0000FF },
            .{ .x = 135, .y = 25, .rgb = 0xFFFFFF },
            // Blurred, a side of the box is halfway.
            .{ .x = 30, .y = 75, .rgb = 0x000000, .within = 3 },
            .{ .x = 10, .y = 75, .rgb = 0x737373, .within = 12 },
            // Grey as red is (0.2126).
            .{ .x = 75, .y = 75, .rgb = 0x363636, .within = 2 },
            // The other way round of what is below.
            .{ .x = 125, .y = 75, .rgb = 0x00FFFF },
            .{ .x = 112, .y = 62, .rgb = 0xFF0000 },
        },
    },
    .{
        .name = "shadows",
        .says = "Shadows of boxes: a sharp one, a soft one of a round box, one inside; with the box not painted on. And what is not seen: a link, a page of another process, a title.",
        .size = .{ .x = 200, .y = 100 },
        .build = shadows,
        .pixels = &.{
            // Sharp, 5 to the right and down of 10 to 50.
            .{ .x = 52, .y = 30, .rgb = 0x000000 },
            .{ .x = 30, .y = 52, .rgb = 0x000000 },
            .{ .x = 30, .y = 30, .rgb = 0xFFFFFF },
            .{ .x = 12, .y = 52, .rgb = 0xFFFFFF },
            // Soft: halfway at the edge that throws it, and none far away.
            .{ .x = 100, .y = 58, .rgb = 0x808080, .within = 24 },
            .{ .x = 100, .y = 80, .rgb = 0xFFFFFF, .within = 2 },
            .{ .x = 100, .y = 30, .rgb = 0xFFFFFF },
            // Inside, 10 wide from the left alone.
            .{ .x = 144, .y = 30, .rgb = 0xFF0000 },
            .{ .x = 165, .y = 30, .rgb = 0xFFFFFF },
            .{ .x = 139, .y = 30, .rgb = 0xFFFFFF },
        },
    },
};

fn boxes(b: *Builder) Error!void {
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 200, 100), .paint = plain(.hex(0xEEEEEE)) });
    try b.add(.fill_rect, .{ .rect = .of(20, 20, 50, 40), .paint = plain(red) });
    try b.add(.fill_rect, .{ .rect = .of(50, 40, 50, 40), .paint = plain(blue.withAlpha(0.5)) });
    try b.add(.fill_rect, .{ .rect = .of(110.375, 20, 10.125, 10), .paint = plain(green) });
    try b.add(.fill_rect, .{ .rect = .of(120.5, 20, 10.125, 10), .paint = plain(blue) });
    try b.add(.fill_rect, .{ .rect = .of(140, 60.25, 40, 0.125), .paint = plain(black) });
    try b.add(.fill_rect, .{ .rect = .of(140, 70.25, 40, 0.2), .paint = plain(black), .edges = .exact });
}

fn borders(b: *Builder) Error!void {
    try b.add(.fill_ring, .{ .outer = .{ .rect = .of(10, 10, 80, 80), .radii = @splat(.{ .x = 20, .y = 20 }) }, .inner = .{ .rect = .of(18, 18, 64, 64), .radii = @splat(.{ .x = 12, .y = 12 }) }, .paint = plain(blue) });
    try b.add(.fill_round_rect, .{ .shape = .{ .rect = .of(26, 26, 48, 48), .radii = @splat(.{ .x = 10, .y = 10 }) }, .paint = plain(.hex(0xFFFF00)) });
    const sides = [_]struct { root.Color, [4]root.Point }{
        .{ red, .{ .{ .x = 110, .y = 10 }, .{ .x = 190, .y = 10 }, .{ .x = 180, .y = 20 }, .{ .x = 120, .y = 20 } } },
        .{ green, .{ .{ .x = 190, .y = 10 }, .{ .x = 190, .y = 50 }, .{ .x = 180, .y = 40 }, .{ .x = 180, .y = 20 } } },
        .{ blue, .{ .{ .x = 190, .y = 50 }, .{ .x = 110, .y = 50 }, .{ .x = 120, .y = 40 }, .{ .x = 180, .y = 40 } } },
        .{ black, .{ .{ .x = 110, .y = 50 }, .{ .x = 110, .y = 10 }, .{ .x = 120, .y = 20 }, .{ .x = 120, .y = 40 } } },
    };
    for (sides) |side| try b.add(.fill_path, .{ .path = try polygon(b, &side[1]), .paint = plain(side[0]) });
    try b.add(.stroke_path, .{ .path = try polyline(b, &.{ .{ .x = 110, .y = 70 }, .{ .x = 190, .y = 70 } }), .paint = plain(black), .width = 4, .dashes = try b.numbersOf(&.{ 10, 5 }) });
    try b.add(.stroke_path, .{ .path = try polyline(b, &.{ .{ .x = 114.5, .y = 86.5 }, .{ .x = 180, .y = 86.5 } }), .paint = plain(red), .width = 8, .cap = .round, .dashes = try b.numbersOf(&.{ 0, 16 }) });
}

fn polygon(b: *Builder, points: []const root.Point) Error!u32 {
    try b.beginPath();
    for (points, 0..) |p, i| if (i == 0) try b.moveTo(p.x, p.y) else try b.lineTo(p.x, p.y);
    try b.close();
    return b.endPath();
}

fn polyline(b: *Builder, points: []const root.Point) Error!u32 {
    try b.beginPath();
    for (points, 0..) |p, i| if (i == 0) try b.moveTo(p.x, p.y) else try b.lineTo(p.x, p.y);
    return b.endPath();
}

/// `text` in the font of the samples, from `x` on the baseline `y`.
fn run(b: *Builder, font_index: u32, text: []const u8, x: f32, y: f32, size: f32, like: struct { color: root.Color = .black, embolden: f32 = 0, slant: f32 = 0, outline: f32 = 0 }) Error!void {
    var glyphs: [32]Builder.Glyph = undefined;
    var n: usize = 0;
    var at = x;
    // utf-8: a sample's own literal.
    var view: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    while (true) {
        const start = view.i;
        const character = view.nextCodepoint() orelse break;
        const id = font.glyphOf(character);
        glyphs[n] = .{ .id = id, .x = at, .y = y, .text = @intCast(start) };
        at += @as(f32, @floatFromInt(font.advances[id])) * size / font.units_per_em;
        n += 1;
    }
    try b.add(.glyphs, .{ .font = font_index, .size = size, .glyphs = try b.glyphsOf(glyphs[0..n]), .text = try b.textOf(text), .paint = plain(like.color), .embolden = like.embolden, .slant = like.slant, .outline = like.outline });
}

fn letters(b: *Builder) Error!void {
    const own = try b.font(.{ .data = font.data, .key = 1 }, &.{});
    try run(b, own, "ABO\u{C9}", 16, 40, 32, .{});
    try run(b, own, "A", 16, 84, 32, .{ .color = green, .embolden = 1.0 / 16.0 });
    try run(b, own, "A", 80, 84, 32, .{ .color = blue, .slant = 0.25 });
    try run(b, own, "AA", 124, 84, 32, .{ .color = red.withAlpha(0.5) });
}

/// Red, green; blue, white.
const four = [16]u8{ 255, 0, 0, 255, 0, 128, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255 };
/// A board of black and white pixels, 64 by 64.
const board = blk: {
    @setEvalBranchQuota(20_000);
    var out: [64 * 64 * 4]u8 = undefined;
    for (0..64) |y| for (0..64) |x| {
        const byte: u8 = if ((x + y) % 2 == 0) 0 else 255;
        out[(y * 64 + x) * 4 ..][0..4].* = .{ byte, byte, byte, 255 };
    };
    break :blk out;
};

fn pictures(b: *Builder) Error!void {
    const small = try b.picture(.{ .width = 2, .height = 2, .pixels = &four, .is_opaque = true });
    const large = try b.picture(.{ .width = 64, .height = 64, .pixels = &board, .is_opaque = true });
    const whole: root.Rect = .of(0, 0, 2, 2);
    try b.add(.image, .{ .image = small, .source = whole, .target = .of(5, 5, 2, 2) });
    try b.add(.image, .{ .image = small, .source = whole, .target = .of(20, 10, 80, 80), .sampling = .nearest });
    try b.add(.image, .{ .image = small, .source = whole, .target = .of(110, 10, 40, 40) });
    try b.add(.image, .{ .image = small, .source = .of(1, 0, 1, 2), .target = .of(160, 10, 20, 20), .sampling = .nearest });
    try b.add(.image, .{ .image = small, .source = whole, .target = .of(110, 60, 40, 30), .sampling = .nearest, .opacity = 0.5 });
    try b.add(.image, .{ .image = large, .source = .of(0, 0, 64, 64), .target = .of(160, 60, 8, 8) });
}

fn clips(b: *Builder) Error!void {
    try b.add(.clip_rect, .{ .shape = .{ .rect = .of(10, 20, 70, 60) } });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 200, 100), .paint = plain(red) });
    try b.add(.clip_rect, .{ .shape = .{ .rect = .of(20, 0, 50, 70), .radii = @splat(.{ .x = 25, .y = 25 }) } });
    try b.add(.fill_rect, .{ .rect = .of(0, 20, 200, 80), .paint = plain(blue) });
    try b.pop();
    try b.pop();
    // Five corners, each joined with the next but one: the middle is around twice.
    var star: [5]root.Point = undefined;
    for (&star, 0..) |*p, i| {
        const angle = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i)) * 4.0 * std.math.pi / 5.0;
        p.* = .{ .x = 150.5 + 40 * @cos(angle), .y = 50.5 + 40 * @sin(angle) };
    }
    try b.add(.clip_path, .{ .path = try polygon(b, &star), .rule = .evenodd });
    try b.add(.fill_rect, .{ .rect = .of(100, 0, 100, 100), .paint = plain(green) });
    try b.pop();
    try b.add(.clip_rect, .{ .shape = .{} });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 200, 100), .paint = plain(black) });
    try b.pop();
}

fn transforms(b: *Builder) Error!void {
    try b.add(.transform, .{ .a = 2, .d = 2, .e = 10, .f = 10 });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 10, 10), .paint = plain(red) });
    try b.pop();
    const half = @sqrt(0.5);
    try b.add(.transform, .{ .a = half, .b = half, .c = -half, .d = half, .e = 70.5, .f = 50.5 });
    try b.add(.fill_rect, .{ .rect = .of(-20, -20, 40, 40), .paint = plain(blue) });
    const own = try b.font(.{ .data = font.data, .key = 1 }, &.{});
    try run(b, own, "A", -10, 10, 20, .{ .color = .white });
    try b.pop();
    try b.add(.transform, .{ .a = 0, .b = 1, .c = -1, .d = 0, .e = 130.4, .f = 20 });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 40, 20), .paint = plain(green) });
    try b.pop();
    // x' = (150 + 230 u) / (1 + u) and y' = 50 + 20 v / (1 + u) for u from 0 to 1 and v from -1 to 1.
    try b.add(.projection, .{ .m = .{ 230, 0, 150, 50, 20, 50, 1, 0, 1 } });
    try b.add(.fill_rect, .{ .rect = .of(0, -1, 1, 2), .paint = plain(black) });
    try b.pop();
}

fn gradients(b: *Builder) Error!void {
    const black_to_white = [_]root.Stop{ .{ .offset = 0, .color = .black }, .{ .offset = 1, .color = .white } };
    try b.add(.fill_rect, .{ .rect = .of(10, 10, 80, 15), .paint = try b.gradient(.{ .kind = .linear, .from = .{ .x = 10 }, .to = .{ .x = 90 } }, &black_to_white, 1) });
    try b.add(.fill_rect, .{ .rect = .of(10, 30, 80, 15), .paint = try b.gradient(.{ .kind = .linear, .from = .{ .x = 10 }, .to = .{ .x = 90 } }, &.{ .{ .offset = 0, .color = red }, .{ .offset = 0.5, .color = red }, .{ .offset = 0.5, .color = blue }, .{ .offset = 1, .color = blue } }, 1) });
    try b.add(.fill_rect, .{ .rect = .of(10, 50, 80, 40), .paint = try b.gradient(.{ .kind = .linear, .spread = .repeat, .from = .{ .x = 10 }, .to = .{ .x = 20 } }, &.{ .{ .offset = 0, .color = green }, .{ .offset = 0.5, .color = green }, .{ .offset = 0.5, .color = .white }, .{ .offset = 1, .color = .white } }, 1) });
    try b.add(.fill_rect, .{ .rect = .of(100, 10, 80, 40), .paint = try b.gradient(.{ .kind = .radial, .to_radius = 1, .matrix = .{ .a = 40, .d = 20, .e = 140, .f = 30 } }, &.{ .{ .offset = 0, .color = .hex(0xFFFF00) }, .{ .offset = 1, .color = blue } }, 1) });
    try b.add(.fill_rect, .{ .rect = .of(100, 60, 40, 30), .paint = try b.gradient(.{ .kind = .conic, .from = .{ .x = 120, .y = 75.5 } }, &black_to_white, 1) });
    inline for (.{ .{ 60, root.Truth.yes }, .{ 80, root.Truth.no } }) |which| {
        try b.add(.fill_rect, .{ .rect = .of(150, which[0], 40, 10), .paint = try b.gradient(.{ .kind = .linear, .from = .{ .x = 150.5 }, .to = .{ .x = 190.5 }, .premultiplied = which[1] }, &.{ .{ .offset = 0, .color = red }, .{ .offset = 1, .color = .withAlpha(.black, 0) } }, 1) });
    }
}

fn tiles(b: *Builder) Error!void {
    const small = try b.picture(.{ .width = 2, .height = 2, .pixels = &four, .is_opaque = true });
    try b.beginPattern();
    try b.add(.image, .{ .image = small, .source = .of(0, 0, 2, 2), .target = .of(0, 0, 2, 2) });
    try b.add(.fill_rect, .{ .rect = .of(10, 10, 40, 40), .paint = try b.endPattern(.{ .tile = .of(0, 0, 2, 2), .step = .{ .x = 2, .y = 2 }, .matrix = .translation(10, 10) }, 1) });
    // A board: each quarter of a turn another colour.
    try b.beginPattern();
    const quarters = try b.gradient(.{ .kind = .conic, .from = .{ .x = 10, .y = 10 } }, &.{ .{ .offset = 0, .color = black }, .{ .offset = 0.25, .color = black }, .{ .offset = 0.25, .color = .white }, .{ .offset = 0.5, .color = .white }, .{ .offset = 0.5, .color = black }, .{ .offset = 0.75, .color = black }, .{ .offset = 0.75, .color = .white }, .{ .offset = 1, .color = .white } }, 1);
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 20, 20), .paint = quarters });
    try b.add(.fill_rect, .{ .rect = .of(60, 10, 40, 40), .paint = try b.endPattern(.{ .tile = .of(0, 0, 20, 20), .step = .{ .x = 20, .y = 20 }, .matrix = .translation(60, 10) }, 1) });
    // Room between, and the first one half outside.
    try b.beginPattern();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 8, 8), .paint = plain(red) });
    try b.add(.fill_rect, .{ .rect = .of(110, 10, 40, 40), .paint = try b.endPattern(.{ .tile = .of(0, 0, 8, 8), .step = .{ .x = 16, .y = 16 }, .matrix = .translation(90, -10) }, 1) });
    // One alone.
    try b.beginPattern();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 100, 100), .paint = plain(green) });
    try b.add(.fill_rect, .{ .rect = .of(160, 10, 40, 40), .paint = try b.endPattern(.{ .tile = .of(0, 0, 20, 20), .matrix = .translation(160, 10) }, 0.5) });
    // Turned, in a pattern of its own.
    try b.beginPattern();
    try b.beginPattern();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 4, 4), .paint = plain(blue), .edges = .exact });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 16, 16), .paint = try b.endPattern(.{ .tile = .of(0, 0, 4, 4), .step = .{ .x = 8, .y = 8 } }, 1) });
    const half = @sqrt(0.5);
    try b.add(.fill_rect, .{ .rect = .of(10, 60, 180, 30), .paint = try b.endPattern(.{ .tile = .of(0, 0, 16, 16), .step = .{ .x = 20, .y = 20 }, .matrix = .{ .a = half, .b = half, .c = -half, .d = half } }, 1) });
}

fn sheets(b: *Builder) Error!void {
    try b.add(.layer, .{ .bounds = .of(10, 10, 40, 40), .opacity = 0.5 });
    try b.add(.fill_rect, .{ .rect = .of(10, 10, 30, 30), .paint = plain(red) });
    try b.add(.fill_rect, .{ .rect = .of(20, 20, 30, 30), .paint = plain(green) });
    try b.pop();
    try b.add(.fill_rect, .{ .rect = .of(60, 10, 20, 30), .paint = plain(.hex(0xFFFF00)) });
    try b.add(.layer, .{ .bounds = .of(70, 20, 20, 30), .mode = .multiply });
    try b.add(.fill_rect, .{ .rect = .of(70, 20, 20, 30), .paint = plain(.hex(0x00FFFF)) });
    try b.pop();
    // A box, and its mask over it.
    try b.add(.layer, .{ .bounds = .of(110, 10, 40, 40) });
    try b.add(.fill_rect, .{ .rect = .of(110, 10, 40, 40), .paint = plain(blue) });
    try b.add(.layer, .{ .bounds = .of(110, 10, 40, 40), .mode = .destination_in });
    try b.add(.fill_rect, .{ .rect = .of(110, 10, 20, 40), .paint = plain(black) });
    try b.pop();
    try b.pop();
    try b.add(.layer, .{ .bounds = .of(10, 60, 40, 30), .filters = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 4, 4 }) ++ @as([18]f32, @splat(0)) }}) });
    try b.add(.fill_rect, .{ .rect = .of(10, 60, 40, 30), .paint = plain(black) });
    try b.pop();
    const row = [5]f32{ 0.2126, 0.7152, 0.0722, 0, 0 };
    try b.add(.layer, .{ .bounds = .of(60, 60, 30, 30), .filters = try b.filtersOf(&.{.{ .kind = .color_matrix, .numbers = row ++ row ++ row ++ [5]f32{ 0, 0, 0, 1, 0 } }}) });
    try b.add(.fill_rect, .{ .rect = .of(60, 60, 30, 30), .paint = plain(red) });
    try b.pop();
    try b.add(.fill_rect, .{ .rect = .of(110, 60, 30, 30), .paint = plain(red) });
    try b.add(.layer, .{ .bounds = .of(115, 65, 20, 20), .behind = .{ .rect = .of(115, 65, 20, 20) }, .backdrop_filters = try b.filtersOf(&.{.{ .kind = .color_matrix, .numbers = .{ -1, 0, 0, 0, 1, 0, -1, 0, 0, 1, 0, 0, -1, 0, 1, 0, 0, 0, 1, 0 } }}) });
    try b.pop();
}

fn shadows(b: *Builder) Error!void {
    b.title = try b.textOf("Sh\u{E4}dows");
    b.language = try b.textOf("en");
    try b.place("top", .{});
    try b.add(.shadow, .{ .shape = .{ .rect = .of(15, 15, 40, 40) }, .box = .{ .rect = .of(10, 10, 40, 40) }, .color = black, .sigma = 0 });
    const round: [4]root.Point = @splat(.{ .x = 10, .y = 10 });
    try b.add(.shadow, .{ .shape = .{ .rect = .of(75, 15, 50, 43), .radii = round }, .box = .{ .rect = .of(75, 10, 50, 43), .radii = round }, .color = black, .sigma = 5 });
    try b.add(.shadow, .{ .shape = .{ .rect = .of(150, 0, 60, 60) }, .box = .{ .rect = .of(140, 10, 50, 40) }, .color = red, .sigma = 0, .inset = .yes });
    try b.add(.link, .{ .rect = .of(10, 10, 40, 40), .target = try b.textOf("https://example.com/\u{E4}") });
    try b.add(.link, .{ .rect = .of(75, 10, 50, 43), .target = try b.textOf("#top") });
    try b.add(.frame, .{ .rect = .of(140, 60, 50, 30), .id = .{ 7, 0 } });
}

test "every op, every kind of paint and every kind of filter is in one of the lists" {
    const testing = std.testing;
    var ops: std.EnumSet(std.meta.Tag(root.Item)) = .empty;
    var gradient_kinds: [3]bool = @splat(false);
    var filter_kinds: [2]bool = @splat(false);
    for (all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        for (owned.list.tables.commands) |command| ops.insert(owned.list.item(command));
        for (owned.list.tables.gradients) |*gradient| gradient_kinds[@backingInt(gradient.kind)] = true;
        for (owned.list.tables.filters) |*filter| if (@backingInt(filter.kind) < 2) {
            filter_kinds[@backingInt(filter.kind)] = true;
        };
        try testing.expect(sample.pixels.len != 0);
        for (sample.pixels) |pixel| try testing.expect(@as(f32, @floatFromInt(pixel.x)) < sample.size.x and @as(f32, @floatFromInt(pixel.y)) < sample.size.y);
    }
    try testing.expect(ops.eql(.full));
    for (gradient_kinds) |seen| try testing.expect(seen);
    for (filter_kinds) |seen| try testing.expect(seen);
}

test {
    _ = font;
}

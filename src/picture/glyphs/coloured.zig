//! Letters in colours (OpenType 1.9.1): small pictures (`CBDT` with `CBLC`, as most Linux systems have their emoji; `sbix`, as macOS has its), and layers of the font's other letters, each in a
//! colour of a palette (`COLR` version 0, `CPAL`). It reads where they are; who has them drawn reads a picture itself, for the bytes of one are as strange as the rest of the file.
//!
//! TODO: the layers of `COLR` version 1, with gradients, turns and blend modes (GitHub #2087).

const std = @import("std");
const list = @import("display_list");
const bytes = @import("bytes.zig");
const Font = @import("font.zig").Font;
const Error = bytes.Error;
const u8At = bytes.u8At;
const u16At = bytes.u16At;
const i16At = bytes.i16At;
const u32At = bytes.u32At;

/// A picture of a letter, and where it is from the letter's origin on the baseline, right and up, all in em.
pub const Picture = struct {
    /// A file, PNG as a rule.
    file: []const u8,
    left: f32,
    /// Its upper edge above the baseline.
    top: f32,
    width: f32,
    height: f32,
};

/// A letter of the font itself, filled with a colour of a palette by its number there, or with that of the text.
pub const Layer = struct {
    glyph: u16,
    colour: u16,

    pub const of_text = 0xFFFF;
};

pub const Layers = struct {
    records: []const u8,
    at: usize = 0,

    pub fn next(self: *Layers) ?Layer {
        const record = bytes.some(self.records, self.at, 4) catch return null;
        self.at += 4;
        return .{ .glyph = u16At(record, 0) catch return null, .colour = u16At(record, 2) catch return null };
    }
};

/// The picture that `font` has of `glyph` for letters `size` px high: of all sizes that it has the smallest one that is not smaller, or else the largest.
pub fn pictureOf(font: *const Font, glyph: u16, size: f32) ?Picture {
    if (!font.has_colours or glyph >= font.glyph_count) return null;
    if (font.table("CBLC")) |places| if (font.table("CBDT")) |data| return inBitmaps(places, data, glyph, size) catch null else |_| {} else |_| {}
    if (font.table("sbix")) |strikes| {
        var own = (inStrikes(strikes, glyph, font.glyph_count, size) catch null) orelse return null;
        own.top -= font.sinks;
        return own;
    } else |_| {}
    return null;
}

/// Whether strike `ppem` is a better one for `size` than `other`.
fn isBetter(ppem: u16, other: u16, size: f32) bool {
    const own: f32 = @floatFromInt(ppem);
    const its: f32 = @floatFromInt(other);
    return if (own >= size) its < size or own < its else its < size and own > its;
}

fn inBitmaps(places: []const u8, data: []const u8, glyph: u16, size: f32) Error!?Picture {
    var best: ?Picture = null;
    var best_ppem: u16 = 0;
    for (0..@min(try u32At(places, 4), 64)) |i| {
        const strike = try bytes.some(places, 8 + 48 * i, 48);
        const ppem: u16 = strike[45];
        if (ppem == 0 or strike[44] == 0 or glyph < try u16At(strike, 40) or glyph > try u16At(strike, 42)) continue;
        if (best != null and !isBetter(ppem, best_ppem, size)) continue;
        // (Another strike may have it where this one has not.)
        best = try inBitmapStrike(places, data, strike, glyph) orelse continue;
        best_ppem = ppem;
    }
    return best;
}

fn inBitmapStrike(places: []const u8, data: []const u8, strike: []const u8, glyph: u16) Error!?Picture {
    const tables = try bytes.from(places, try u32At(strike, 0));
    for (0..@min(try u32At(strike, 8), 0xFFFF)) |i| {
        const record = try bytes.some(tables, 8 * i, 8);
        const first = try u16At(record, 0);
        if (glyph < first or glyph > try u16At(record, 2)) continue;
        const table = try bytes.from(tables, try u32At(record, 4));
        const place = @as(usize, glyph - first);
        const format = try u16At(table, 2);
        const base = @as(usize, try u32At(table, 4));
        // Where its bytes are behind `base`, and how many of them; and its measures, where all have the same.
        var metrics: ?[]const u8 = null;
        const from: usize, const until: usize = switch (try u16At(table, 0)) {
            1 => .{ try u32At(table, 8 + 4 * place), try u32At(table, 12 + 4 * place) },
            3 => .{ try u16At(table, 8 + 2 * place), try u16At(table, 10 + 2 * place) },
            2 => of_one_size: {
                const each = @as(usize, try u32At(table, 8));
                metrics = try bytes.some(table, 12, 8);
                break :of_one_size .{ each * place, each * (place + 1) };
            },
            4 => found: {
                const count = @min(try u32At(table, 8), 0xFFFF);
                var least: usize = 0;
                var most: usize = count;
                while (least < most) {
                    const middle = (least + most) / 2;
                    if (try u16At(table, 12 + 4 * middle) < glyph) least = middle + 1 else most = middle;
                }
                if (least >= count or try u16At(table, 12 + 4 * least) != glyph) continue;
                break :found .{ try u16At(table, 14 + 4 * least), try u16At(table, 18 + 4 * least) };
            },
            5 => found: {
                const each = @as(usize, try u32At(table, 8));
                metrics = try bytes.some(table, 12, 8);
                const count = @min(try u32At(table, 20), 0xFFFF);
                var least: usize = 0;
                var most: usize = count;
                while (least < most) {
                    const middle = (least + most) / 2;
                    if (try u16At(table, 24 + 2 * middle) < glyph) least = middle + 1 else most = middle;
                }
                if (least >= count or try u16At(table, 24 + 2 * least) != glyph) continue;
                break :found .{ each * least, each * (least + 1) };
            },
            else => return null,
        };
        if (until <= from) return null;
        const own = try bytes.some(data, base +| from, until - from);
        // Its own measures, small ones or large ones, and how long the file is that comes then.
        const head: usize = switch (format) {
            17 => 5,
            18 => 8,
            19 => 0,
            else => return null,
        };
        if (head != 0) metrics = try bytes.some(own, 0, head);
        const said = metrics orelse return null;
        const file = try bytes.some(own, head + 4, try u32At(own, head));
        return measured(file, .{ @floatFromInt(@as(i8, @bitCast(said[2]))), @floatFromInt(@as(i8, @bitCast(said[3]))) }, .{ @floatFromInt(said[1]), @floatFromInt(said[0]) }, .{ strike[44], strike[45] });
    }
    return null;
}

fn measured(file: []const u8, at: [2]f32, size: [2]f32, ppem: [2]u16) ?Picture {
    if (!(size[0] > 0) or !(size[1] > 0)) return null;
    const across: f32 = @floatFromInt(ppem[0]);
    const down: f32 = @floatFromInt(ppem[1]);
    return .{ .file = file, .left = at[0] / across, .top = at[1] / down, .width = size[0] / across, .height = size[1] / down };
}

fn inStrikes(table: []const u8, glyph: u16, count: u32, size: f32) Error!?Picture {
    var best: ?Picture = null;
    var best_ppem: u16 = 0;
    for (0..@min(try u32At(table, 4), 64)) |i| {
        const strike = bytes.from(table, u32At(table, 8 + 4 * i) catch break) catch continue;
        const ppem = u16At(strike, 0) catch continue;
        if (ppem == 0 or best != null and !isBetter(ppem, best_ppem, size)) continue;
        best = (inStrike(strike, glyph, count, ppem) catch continue) orelse continue;
        best_ppem = ppem;
    }
    return best;
}

fn inStrike(strike: []const u8, glyph: u16, count: u32, ppem: u16) Error!?Picture {
    var own = glyph;
    // (One may be said to be as another one is, and that one is itself.)
    for (0..2) |_| {
        const from = @as(usize, try u32At(strike, 4 + 4 * @as(usize, own)));
        const until = @as(usize, try u32At(strike, 8 + 4 * @as(usize, own)));
        if (until < from +| 8) return null;
        const data = try bytes.some(strike, from, until - from);
        const kind = data[4..8];
        if (std.mem.eql(u8, kind, "dupe")) {
            own = try u16At(data, 8);
            if (own >= count) return null;
            continue;
        }
        const file = data[8..];
        const pixels = pixelsOf(file) orelse return null;
        const left: f32 = @floatFromInt(try i16At(data, 0));
        const bottom: f32 = @floatFromInt(try i16At(data, 2));
        return measured(file, .{ left, bottom + pixels[1] }, pixels, .{ ppem, ppem });
    }
    return null;
}

/// How large a PNG says that it is; null for another file, and for one that is larger than a letter is.
fn pixelsOf(file: []const u8) ?[2]f32 {
    if (file.len < 24 or !std.mem.eql(u8, file[0..8], "\x89PNG\r\n\x1a\n") or !std.mem.eql(u8, file[12..16], "IHDR")) return null;
    var out: [2]f32 = undefined;
    for (&out, 0..) |*side, i| {
        const own = u32At(file, 16 + 4 * i) catch return null;
        if (own == 0 or own > most_pixels) return null;
        side.* = @floatFromInt(own);
    }
    return out;
}

/// No strike is larger than this for a letter: a font's picture is a letter, and never as large as it says.
pub const most_pixels = 1024;

/// The layers that `font` has for `glyph`, the lowest one first; null for a letter without any.
pub fn layersOf(font: *const Font, glyph: u16) ?Layers {
    if (!font.has_colours) return null;
    return layersIn(font.table("COLR") catch return null, glyph) catch null;
}

fn layersIn(colr: []const u8, glyph: u16) Error!?Layers {
    const count: usize = try u16At(colr, 2);
    const letters = try bytes.from(colr, try u32At(colr, 4));
    var least: usize = 0;
    var most = count;
    while (least < most) {
        const middle = (least + most) / 2;
        if (try u16At(letters, 6 * middle) < glyph) least = middle + 1 else most = middle;
    }
    if (least >= count or try u16At(letters, 6 * least) != glyph) return null;
    const first: usize = try u16At(letters, 6 * least + 2);
    const own: usize = try u16At(letters, 6 * least + 4);
    if (first + own > try u16At(colr, 12)) return error.BadFont;
    return .{ .records = try bytes.some(colr, try u32At(colr, 8) +| 4 * first, 4 * own) };
}

/// The palettes of a font (`CPAL`).
pub const Palettes = struct {
    data: []const u8,
    /// How many colours each of them has, and how many there are.
    size: u16,
    count: u16,

    pub fn of(font: *const Font) ?Palettes {
        const data = font.table("CPAL") catch return null;
        const self: Palettes = .{ .data = data, .size = u16At(data, 2) catch return null, .count = u16At(data, 4) catch return null };
        return if (self.size == 0 or self.count == 0) null else self;
    }

    /// Colour `number` of palette `which`; null where that has none.
    pub fn colourOf(self: *const Palettes, which: u16, number: u16) ?list.Color {
        return self.colour(which, number) catch null;
    }

    fn colour(self: *const Palettes, which: u16, number: u16) Error!?list.Color {
        if (which >= self.count or number >= self.size) return null;
        const at = @as(usize, try u16At(self.data, 12 + 2 * @as(usize, which))) + number;
        if (at >= try u16At(self.data, 6)) return null;
        const record = try bytes.some(self.data, try u32At(self.data, 8) +| 4 * at, 4);
        var out: list.Color = .hex(@as(u24, record[2]) << 16 | @as(u24, record[1]) << 8 | record[0]);
        out.alpha = @as(f32, @floatFromInt(record[3])) / 255;
        return out;
    }

    /// The first palette that is said to be for a light background, or for a dark one (CSS Fonts 4 9.1); null where the font says so of none.
    pub fn forGround(self: *const Palettes, is_dark: bool) ?u16 {
        if ((u16At(self.data, 0) catch 0) < 1) return null;
        const kinds = @as(usize, u32At(self.data, 12 + 2 * @as(usize, self.count)) catch return null);
        if (kinds == 0) return null;
        for (0..self.count) |i| if ((u32At(self.data, kinds +| 4 * i) catch return null) & @as(u32, if (is_dark) 2 else 1) != 0) return @intCast(i);
        return null;
    }
};

/// Whether `font` has something in colours for `glyph`.
pub fn has(font: *const Font, glyph: u16) bool {
    return font.has_colours and (layersOf(font, glyph) != null or pictureOf(font, glyph, 16) != null);
}

const testing = std.testing;
const made = @import("made_fonts.zig");

fn opened(arena: std.mem.Allocator, tables: []const made.Table) !Font {
    return .open(arena, try made.emoji(arena, tables), 0, &.{});
}

test "the picture of a letter, by each way that a font says where it is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    for (1..6) |places| {
        errdefer std.debug.print("index format {d}\n", .{places});
        const font = try opened(arena, &try made.bitmaps(arena, @intCast(places)));
        for (1..4) |glyph| {
            const own = pictureOf(&font, @intCast(glyph), 16).?;
            const width: f32 = if (places == 2 or places == 5) 10 else @floatFromInt(10 * glyph);
            try testing.expectEqual(Picture{ .file = own.file, .left = 0.03, .top = 0.7, .width = width / 100, .height = 0.8 }, own);
            try testing.expectEqual([2]f32{ width, 80 }, pixelsOf(own.file).?);
        }
        try testing.expectEqual(null, pictureOf(&font, 4, 16));
        try testing.expect(has(&font, 1) and !has(&font, 4));
    }
}

test "of the sizes that a font has a letter in the one that is large enough is taken, and a letter that is as another one is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const font = try opened(arena, &.{try made.strikes(arena, 15)});
    for ([_]struct { f32, f32 }{ .{ 10, 20 }, .{ 20, 20 }, .{ 21, 40 }, .{ 100, 160 }, .{ 500, 160 } }) |row| for ([_]u16{ 1, 2 }) |glyph| {
        const own = pictureOf(&font, glyph, row[0]).?;
        try testing.expectEqual([2]f32{ row[1], row[1] }, pixelsOf(own.file).?);
        try testing.expectEqual(Picture{ .file = own.file, .left = 0, .top = 0.9, .width = 1, .height = 1 }, own);
    };
    try testing.expectEqual(null, pictureOf(&font, 3, 16));
}

test "the layers of a letter, and their colours by the palette" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const font = try opened(arena, &try made.layers(arena));
    var all = layersOf(&font, 8).?;
    try testing.expectEqual(Layer{ .glyph = 1, .colour = 1 }, all.next().?);
    try testing.expectEqual(Layer{ .glyph = 2, .colour = Layer.of_text }, all.next().?);
    try testing.expectEqual(null, all.next());
    try testing.expectEqual(null, layersOf(&font, 7));
    const palettes = Palettes.of(&font).?;
    try testing.expectEqual(list.Color.hex(0xFF0000), palettes.colourOf(0, 0).?);
    try testing.expectEqual(list.Color.hex(0x00FF00).withAlpha(128.0 / 255.0), palettes.colourOf(0, 1).?);
    try testing.expectEqual(list.Color.hex(0x0000FF), palettes.colourOf(1, 0).?);
    try testing.expectEqual(null, palettes.colourOf(0, 2));
    try testing.expectEqual(null, palettes.colourOf(2, 0));
    try testing.expectEqual(1, palettes.forGround(true));
    try testing.expectEqual(null, palettes.forGround(false));
}

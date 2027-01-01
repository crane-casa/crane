//! Fonts that something has happened to: whatever their bytes say, a letter is drawn or it is not, in time, and nothing is lost.

const std = @import("std");
const list = @import("display_list");
const glyphs = @import("root.zig");
const made = @import("made_fonts.zig");
const testing = std.testing;

/// Asks for everything of a font that a page asks for, of `letters` of its letters.
pub fn ask(allocator: std.mem.Allocator, data: []const u8, rand: std.Random, letters: usize) !void {
    const settings: []const list.Axis = &.{ .{ .tag = "wght".*, .value = rand.float(f32) * 1000 }, .{ .tag = "wdth".*, .value = 75 }, .{ .tag = "opsz".*, .value = 30 } };
    var font = glyphs.Font.open(allocator, data, 0, settings[0..rand.uintAtMost(usize, settings.len)]) catch |err| switch (err) {
        error.OutOfMemory => return err,
        error.BadFont => return,
    };
    defer font.deinit(allocator);
    var masks: glyphs.Masks = .init(allocator, 1 << 16);
    defer masks.deinit();
    for (0..letters) |i| {
        const glyph = if (i % 2 == 0) rand.int(u16) % @as(u16, @intCast(@max(1, font.glyph_count))) else font.glyphOf(rand.intRangeAtMost(u21, 0, 0x2FFF));
        const width = font.advanceOf(glyph);
        if (!std.math.isFinite(width) or width < 0) return error.WidthIsNone;
        const look: glyphs.Look = .{ .slant = if (rand.boolean()) 0.2 else 0, .embolden = if (rand.boolean()) 0.02 else 0 };
        _ = try masks.at(&font, 1, glyph, 1 + rand.float(f32) * 40, look, .{ .x = rand.float(f32) * 100, .y = 10 });
        _ = font.ligatureOf(&.{ glyph, glyph +% 1, glyph });
        if (glyphs.coloured.pictureOf(&font, glyph, rand.float(f32) * 200)) |picture| {
            for ([_]f32{ picture.left, picture.top, picture.width, picture.height }) |n| if (!std.math.isFinite(n)) return error.WidthIsNone;
            std.mem.doNotOptimizeAway(std.hash.Wyhash.hash(0, picture.file));
        }
        if (glyphs.painted.has(&font, glyph)) {
            var state: std.heap.ArenaAllocator = .init(allocator);
            defer state.deinit();
            var to: list.Builder = .init(allocator);
            defer to.deinit();
            const palettes = glyphs.coloured.Palettes.of(&font);
            const Own = struct {
                fn of(context: *const anyopaque, number: u16) ?list.Color {
                    const own: *const ?glyphs.coloured.Palettes = @ptrCast(@alignCast(context));
                    return if (own.*) |*its| its.colourOf(0, number) else null;
                }
            };
            _ = glyphs.painted.write(state.allocator(), &font, glyph, rand.float(f32) * 100, .{ .x = 1, .y = 2 }, .{ .context = &palettes, .of = Own.of }, &to) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => return,
            };
            // (Whatever is in it, what is open is closed again.)
            var owned = to.finish(.{ .x = 100, .y = 100 }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TooLarge => return,
                error.BadList => return error.BadList,
            };
            owned.deinit();
        }
        if (glyphs.coloured.layersOf(&font, glyph)) |found| {
            var all = found;
            const palettes = glyphs.coloured.Palettes.of(&font);
            while (all.next()) |layer| if (palettes) |own| {
                _ = own.colourOf(rand.int(u2), layer.colour);
                _ = own.forGround(rand.boolean());
            };
        }
    }
}

/// `data` with some bytes changed: any value, one that is at an edge, or a stretch of it from elsewhere; and sometimes its end missing.
pub fn damage(data: []u8, rand: std.Random) []u8 {
    for (0..1 + rand.uintLessThan(usize, 12)) |_| {
        // (Most of it is outlines: every other time something of the first kilobyte, where the tables' places and the head of most are.)
        const at = rand.uintLessThan(usize, if (rand.boolean()) @min(data.len, 1024) else data.len);
        switch (rand.uintLessThan(u8, 4)) {
            0 => data[at] = rand.int(u8),
            1 => data[at] = ([_]u8{ 0, 1, 0x7F, 0x80, 0xFF })[rand.uintLessThan(usize, 5)],
            2 => data[at] ^= @as(u8, 1) << rand.int(u3),
            else => {
                const len = @min(rand.uintLessThan(usize, 16), data.len - at);
                const from = rand.uintAtMost(usize, data.len - len);
                std.mem.copyForwards(u8, data[at..][0..len], data[from..][0..len]);
            },
        }
    }
    return if (rand.uintLessThan(u8, 10) == 0) data[0..rand.uintLessThan(usize, data.len)] else data;
}

test "a font that is damaged at random ends nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    const axis: made.Table = .{ "fvar", try made.axes(arena) };
    const fonts = [_][]const u8{
        list.samples.font.data,
        try glyphs.builtin.data(arena, .serif),
        try made.with(arena, &.{ axis, .{ "gvar", try made.gvar(arena) } }),
        try made.with(arena, &.{ axis, .{ "CFF2", try made.cff2(arena, &.{try made.program(arena, "10 20 100 200 2 blend rmoveto 50 60 1 blend 7 hlineto 1 2 3 4 5 6 rrcurveto")}) } }),
        try made.with(arena, &.{.{ "CFF ", try made.cff(arena, &.{
            .letters = &.{ try made.program(arena, "0 hmoveto 4 -107 callsubr 1 2 3 4 5 6 7 hflex endchar"), try made.program(arena, "3 4 65 65 endchar") },
            .local = &.{try made.program(arena, "hlineto 1 2 3 4 5 hvcurveto return")},
            .names = &.{34},
        }) }}),
        try made.emoji(arena, &try made.bitmaps(arena, 1)),
        try made.emoji(arena, &try made.bitmaps(arena, 2)),
        try made.emoji(arena, &try made.bitmaps(arena, 3)),
        try made.emoji(arena, &try made.bitmaps(arena, 4)),
        try made.emoji(arena, &try made.bitmaps(arena, 5)),
        try made.emoji(arena, &.{try made.strikes(arena, 15)}),
        try made.emoji(arena, &try made.layers(arena)),
        try made.emoji(arena, &try made.painted(arena)),
    };
    for (0..1200) |i| {
        const font = fonts[i % fonts.len];
        const copy = try testing.allocator.dupe(u8, font);
        defer testing.allocator.free(copy);
        ask(testing.allocator, damage(copy, rand), rand, 6) catch |err| {
            std.debug.print("font {d}, turn {d}\n", .{ i % fonts.len, i });
            return err;
        };
    }
}

test "what it takes a font to say as much as it can has an end" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A part that calls the next one twice, sixteen deep and more, each of which draws; and a letter that is made of itself.
    var local: std.ArrayList([]const u8) = .empty;
    for (0..30) |i| try local.append(arena, try made.program(arena, try std.fmt.allocPrint(arena, "1 1 rlineto {0d} callsubr {0d} callsubr", .{@as(i32, @intCast(i)) - 106})));
    var font: glyphs.Font = try .open(testing.allocator, try made.with(arena, &.{.{ "CFF ", try made.cff(arena, &.{ .letters = &.{try made.program(arena, "0 hmoveto -107 callsubr endchar")}, .local = local.items }) }}), 0, &.{});
    defer font.deinit(testing.allocator);
    var outline: glyphs.Outline = .{};
    defer outline.deinit(testing.allocator);
    try font.outline(testing.allocator, 0, 16, .{}, &outline);
    try testing.expect(outline.isEmpty());

    var itself: made.Bytes = .{ .arena = arena };
    for (0..2) |_| try itself.int(i16, &.{ -1, 0, 0, 0, 0, 0x0023, 0, 1, 1, 0x0003, 0, 1, 1 });
    var loca: made.Bytes = .{ .arena = arena };
    try loca.int(u32, &.{ 0, @intCast(itself.all.items.len), 0, 0, 0, 0, 0 });
    var other: glyphs.Font = try .open(testing.allocator, try made.with(arena, &.{ .{ "glyf", itself.all.items }, .{ "loca", loca.all.items } }), 0, &.{});
    defer other.deinit(testing.allocator);
    try other.outline(testing.allocator, 0, 16, .{}, &outline);
    try testing.expect(outline.isEmpty());
}

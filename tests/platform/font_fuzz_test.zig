//! A font file is a stranger's: with any of its bytes changed it is a font or it is none, and whoever asked goes on. A sum of two numbers of a file that does
//! not fit where it is put ends the browser in the build that ships (ReleaseSafe): a page could do that with a character map whose ranges of variation
//! sequences end beyond Unicode.
//!
//! One font of each kind that WPT has: TrueType, CFF and bitmap glyphs, the formats 4, 12 and 14 of a character map, vertical metrics, a collection, WOFF, and
//! WOFF 2.0 with its own forms of tables, its stream stored as it is, so that a change is one of a table's bytes (font_files.zig).

const std = @import("std");
const platform = @import("platform");
const files = @import("font_files.zig");

const testing = std.testing;
const limits: platform.FontLimits = .{ .max_bytes = 128 << 20, .max_sfnt_bytes = 8 << 20 };

const fonts = [_][]const u8{
    "css/css-values/resources/ExTest.woff",
    "css/css-values/resources/ChTestShortZero.woff",
    "css/css-fonts/support/fonts/rtl-ink-overflow.ttf",
    "css/css-fonts/resources/vs/MPLUS1-Regular_without-cmap14-subset.ttf",
    "css/css-fonts/resources/vs/NotoSansJP-Regular_with-cmap14-subset.ttf",
    "css/css-fonts/resources/vs/NotoEmoji-Regular_subset.ttf",
    "css/css-fonts/resources/vs/STIXTwoMath-Regular_with-cmap14-subset.ttf",
    "css/WOFF2/support/SFNT-CFF-Fallback.otf",
    "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt-300C.otf",
    "css/css-writing-modes/support/WidthTest-Regular.otf",
    "fonts/adobe-fonts/CSSHWOrientationTest.otf",
    "fonts/noto/color-emoji/NotoColorEmoji-subset.ttf",
    "css/css-fonts/variations/resources/ahem.ttc",
    "css/WOFF2/support/valid-001.woff2",
    "css/WOFF2/support/valid-005.woff2",
    "css/WOFF2/support/tabledata-glyf-bbox-001.woff2",
    "css/WOFF2/support/tabledata-transform-hmtx-001.woff2",
    "css/WOFF2/support/available-002.woff2",
    "fonts/noto/NotoSansNko-regular-webfont.woff2",
};

const rounds = 60;

/// One change of `file`: a byte or two of its directory or of a table, mostly of the beginning, where the numbers are that say where everything else is.
fn change(random: std.Random, file: []u8, places: []const files.Place) void {
    const place: files.Place = place: {
        const its = places[random.uintLessThan(usize, places.len)];
        if (its.len >= 4 and its.at + its.len <= file.len and random.uintLessThan(u32, 8) != 0) break :place its;
        break :place .{ .at = 0, .len = file.len };
    };
    const most = place.len - 3;
    const at = place.at + if (random.boolean()) random.uintLessThan(usize, @min(most, 48)) else random.uintLessThan(usize, most);
    switch (random.uintLessThan(u32, 9)) {
        0, 1 => file[at] = random.int(u8),
        2 => file[at] = 0xFF,
        3 => @memset(file[at..][0..2], 0xFF),
        4 => @memset(file[at..][0..3], 0xFF),
        5 => file[at] +%= if (random.boolean()) 1 else 0xFF,
        6 => std.mem.writeInt(u16, file[at..][0..2], random.int(u16), .big),
        7 => file[at] = 0,
        else => file[at] ^= @as(u8, 1) << random.int(u3),
    }
}

test "fuzz: a font file with any of its bytes changed is a font or none" {
    const seed = testing.random_seed;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var decoded: usize = 0;
    for (fonts) |path| {
        var font: files.Placed = try .read(path);
        defer font.deinit();
        // (As it is it is a font: a WOFF 2.0 too, whose stream is stored.)
        var whole = platform.decodeFont(testing.allocator, .from(font.file), .{}, limits) catch |err| {
            std.debug.print("{s} as it is: {t}\n", .{ path, err });
            return err;
        };
        whole.deinit(testing.allocator);
        const changed = try testing.allocator.alloc(u8, font.file.len);
        defer testing.allocator.free(changed);
        for (0..rounds) |round| {
            errdefer std.debug.print("seed {d}, {s}, round {d}\n", .{ seed, path, round });
            @memcpy(changed, font.file);
            for (0..1 + random.uintLessThan(usize, 3)) |_| change(random, changed, font.places);
            // (Some are cut off.)
            const len = if (random.uintLessThan(u32, 16) == 0) random.uintLessThan(usize, changed.len) else changed.len;
            const name = if (random.boolean()) "" else "AhemNBSP";
            var face = platform.decodeFont(testing.allocator, .from(changed[0..len]), .from(name), limits) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => continue,
            };
            face.deinit(testing.allocator);
            decoded += 1;
        }
    }
    try testing.expect(decoded > 40);
}

fn expectDamaged(file: []const u8) !void {
    try testing.expectError(error.Corrupt, platform.decodeFont(testing.allocator, .from(file), .{}, limits));
}

fn expectFont(file: []const u8) !void {
    var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
    face.deinit(testing.allocator);
}

test "a character map whose ranges of variation sequences end beyond Unicode is damaged" {
    const file = try files.readFile("css/css-fonts/resources/vs/NotoSansJP-Regular_with-cmap14-subset.ttf");
    defer testing.allocator.free(file);
    // The subtable of the format 14, and in it a selector whose default ranges begin where a u24 ends.
    const table = table: {
        const count = std.mem.readInt(u16, file[4..6], .big);
        for (0..count) |i| if (std.mem.eql(u8, file[12 + 16 * i ..][0..4], "cmap")) break :table std.mem.readInt(u32, file[12 + 16 * i + 8 ..][0..4], .big);
        return error.NoCharacterMap;
    };
    const subtables = std.mem.readInt(u16, file[table + 2 ..][0..2], .big);
    for (0..subtables) |i| {
        const at = table + std.mem.readInt(u32, file[table + 4 + 8 * i + 4 ..][0..4], .big);
        if (std.mem.readInt(u16, file[at..][0..2], .big) != 14) continue;
        // (Its records have one of the two tables, which begin with a number of entries: this makes the first one's the ranges, of one.)
        const record = at + 10;
        const default = std.mem.readInt(u32, file[record + 3 ..][0..4], .big);
        const other = std.mem.readInt(u32, file[record + 7 ..][0..4], .big);
        const its = if (default != 0) default else other;
        std.mem.writeInt(u32, file[record + 3 ..][0..4], its, .big);
        std.mem.writeInt(u32, file[record + 7 ..][0..4], 0, .big);
        std.mem.writeInt(u32, file[at + its ..][0..4], 1, .big);
        @memset(file[at + its + 4 ..][0..4], 0xFF);
        try expectDamaged(file);
        return;
    }
    return error.NoVariationSequences;
}

test "the smallest font of the tests' own is one, plain, in a collection and packed" {
    var font: files.Font = try .of(&.{ "", "" });
    defer font.deinit();
    try expectFont(try font.sfnt());
    try expectFont(try font.collection(3));
    try expectFont(try font.woff());
    try expectFont(try font.woff2(&.{}, &.{}));
    const face = [_]u16{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    try expectFont(try font.woff2(&.{}, &.{ &face, &face }));
}

test "the name of a glyph may have 255 letters" {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    var post = font.bytes();
    try post.u32_(0x00020000);
    try post.zeros(28);
    try post.u16_(1);
    try post.u16_(258); // the first name of its own
    try post.u8_(255);
    for (0..255) |_| try post.u8_('a');
    try font.set("post", post.list.items);
    try expectFont(try font.sfnt());
    try font.set("post", post.list.items[0 .. post.list.items.len - 1]);
    try expectDamaged(try font.sfnt());
}

/// A glyph made of others, one after the other.
fn composite(comptime components: []const u16) []const u8 {
    return comptime made: {
        var data: []const u8 = &[_]u8{ 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0 };
        for (components, 1..) |component, i| {
            const more = if (i < components.len) 0x20 else 0;
            data = data ++ [_]u8{ 0, more, component >> 8, component & 0xFF, 0, 0 };
        }
        break :made data;
    };
}

/// A point at 0, 0.
const dot = [_]u8{ 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x31 };

test "a component of a component that is no glyph of the font is damage" {
    var font: files.Font = try .of(&.{ composite(&.{1}), composite(&.{4}), "" });
    defer font.deinit();
    // (loca says more than it has to: what it says of a fourth glyph and a fifth ends before it begins.)
    var loca = font.bytes();
    try loca.all(font.find("loca").?);
    try loca.u32_(8);
    try loca.u32_(4);
    try font.set("loca", loca.list.items);
    try expectDamaged(try font.sfnt());
}

test "a character whose glyph is none of the font's has no glyph" {
    // 'x' and 'H' are measured where the font does not say how high they are. The map reads their glyph from its list and adds a number to it.
    var font: files.Font = try .of(&.{ "", "" });
    defer font.deinit();
    try font.set("cmap", try font.map(&.{ .{ .first = '0', .glyphs = &.{1}, .add = 2 }, .{ .first = 'H', .glyphs = &.{1}, .add = 2 }, .{ .first = 'x', .glyphs = &.{1}, .add = 2 } }));
    var loca = font.bytes();
    try loca.all(font.find("loca").?);
    try loca.u32_(8);
    try loca.u32_(4);
    try font.set("loca", loca.list.items);
    var face = try platform.decodeFont(testing.allocator, .from(try font.sfnt()), .{}, limits);
    defer face.deinit(testing.allocator);
    try testing.expect(!face.metrics.x_height.present and !face.metrics.cap_height.present and !face.metrics.zero_advance.present);
}

test "a glyph among its own components is damage, however much it names" {
    // Two hundred components, each the glyph itself: what is still to be looked at grows by them at each.
    var glyph: std.ArrayList(u8) = .empty;
    defer glyph.deinit(testing.allocator);
    try glyph.appendSlice(testing.allocator, &.{ 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0 });
    for (1..201) |i| try glyph.appendSlice(testing.allocator, &.{ 0, if (i < 200) 0x20 else 0, 0, 0, 0, 0 });
    var font: files.Font = try .of(&.{glyph.items});
    defer font.deinit();
    const file = try font.sfnt();
    const room = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(room);
    var buffer: std.heap.FixedBufferAllocator = .init(room);
    try testing.expectError(error.Corrupt, platform.decodeFont(buffer.allocator(), .from(file), .{}, limits));
}

test "each glyph's points are counted once, however often it is named" {
    // Forty glyphs, each the next one twice, and the last of them empty: 2^40 glyphs to look at one by one, and no point.
    const chain = comptime chain: {
        var glyphs: [41][]const u8 = undefined;
        for (0..40) |i| glyphs[i] = composite(&.{ i + 1, i + 1 });
        glyphs[40] = "";
        const made = glyphs;
        break :chain made;
    };
    var font: files.Font = try .of(&chain);
    defer font.deinit();
    try expectFont(try font.sfnt());
    // With one point in the last there are 2^40, and an outline has at most 65,535.
    var points = chain;
    points[40] = &dot;
    var other: files.Font = try .of(&points);
    defer other.deinit();
    try expectDamaged(try other.sfnt());
    // Of fifteen doublings there are 32,768.
    var short: files.Font = try .of(points[25..]);
    defer short.deinit();
    var glyf = short.bytes();
    try glyf.all(short.find("glyf").?);
    for (0..15) |i| for (0..2) |component| std.mem.writeInt(u16, glyf.list.items[24 * i + 12 + 6 * component ..][0..2], @intCast(i + 1), .big);
    try short.set("glyf", glyf.list.items);
    try expectFont(try short.sfnt());
}

/// The smallest font with so many tables more that no reader wants.
fn withTables(count: usize) !files.Font {
    var font: files.Font = try .of(&.{""});
    errdefer font.deinit();
    for (0..count) |i| try font.tables.append(font.arena.allocator(), .{ .tag = .{ 'z', @intCast('A' + i / 676), @intCast('A' + i / 26 % 26), @intCast('A' + i % 26) }, .data = "crab" });
    return font;
}

test "a WOFF of 4,096 tables is damaged: a font has fewer" {
    var font = try withTables(4096 - 10);
    defer font.deinit();
    try testing.expectEqual(4096, font.tables.items.len);
    try expectDamaged(try font.woff());
    font.tables.items.len -= 1;
    try expectFont(try font.woff());
}

test "a WOFF 2.0 of 4,096 tables is damaged" {
    var font = try withTables(4096 - 10);
    defer font.deinit();
    try expectDamaged(try font.woff2(&.{}, &.{}));
    font.tables.items.len -= 1;
    try expectFont(try font.woff2(&.{}, &.{}));
}

test "a face of a WOFF 2.0's collection that has 4,096 tables is damaged" {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    const face: [4096]u16 = @splat(0);
    try expectDamaged(try font.woff2(&.{}, &.{ &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 }, &face }));
}

/// The outlines of one glyph in WOFF 2.0's own form, of these contours: how many points each has, whether the box around them is written, and the rest of what
/// its streams have.
fn outline(font: *files.Font, contours: []const u8, box: bool, points: []const u8) ![]const u8 {
    var out = font.bytes();
    try out.u32_(0);
    try out.u16_(1); // one glyph
    try out.u16_(1); // loca of 32 bits
    try out.u32_(2);
    try out.u32_(@intCast(contours.len));
    try out.u32_(@intCast(points.len));
    try out.u32_(@intCast(points.len + 1));
    try out.u32_(0);
    try out.u32_(if (box) 12 else 4);
    try out.u32_(0);
    try out.u16_(@intCast(contours.len));
    try out.all(contours);
    try out.all(points); // (a flag for each point: 1 is a step up, whose size is in the stream of glyphs)
    try out.all(points);
    try out.u8_(0); // no instructions
    try out.u32_(if (box) 0x80000000 else 0);
    if (box) try out.zeros(8);
    return out.list.items;
}

fn expectOutline(contours: []const u8, box: bool, points: []const u8, sound: bool) !void {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    const file = try font.woff2(&.{ .{ .tag = "glyf", .data = try outline(&font, contours, box, points), .length = 0 }, .{ .tag = "loca", .data = "", .length = 8 } }, &.{});
    if (sound) try expectFont(file) else try expectDamaged(file);
}

test "a contour of a WOFF 2.0's outline has a point" {
    try expectOutline(&.{2}, false, &.{ 1, 1 }, true);
    try expectOutline(&.{2}, true, &.{ 1, 1 }, true);
    try expectOutline(&.{ 1, 1 }, true, &.{ 1, 1 }, true);
}

test "a WOFF 2.0's outline with no point at all is damaged" {
    try expectOutline(&.{0}, false, &.{}, false);
}

test "a WOFF 2.0's outline whose first contour has no point is damaged" {
    try expectOutline(&.{ 0, 2 }, true, &.{ 1, 1 }, false);
}

test "a WOFF 2.0 with two tables of outlines leaves nothing behind" {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    try font.tables.append(font.arena.allocator(), .{ .tag = .{ 'g', 'l', 'y', 'f' }, .data = "" });
    const file = try font.woff2(&.{ .{ .tag = "glyf", .data = try outline(&font, &.{2}, false, &.{ 1, 1 }), .length = 0 }, .{ .tag = "loca", .data = "", .length = 8 } }, &.{});
    var face = platform.decodeFont(testing.allocator, .from(file), .{}, limits) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };
    face.deinit(testing.allocator);
}

test "a subtable that 60,000 records of a character map name is read once" {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    // (Each of 32,747 characters has the glyph 0 in a list, and there is no longer one: so many steps to read it.)
    const zeros: [32_747]u16 = @splat(0);
    const one = try font.map(&.{.{ .first = 0, .glyphs = &zeros }});
    var cmap = font.bytes();
    try cmap.u16_(0);
    try cmap.u16_(60_000);
    for (0..60_000) |_| {
        try cmap.u16_(3);
        try cmap.u16_(1);
        try cmap.u32_(4 + 8 * 60_000);
    }
    try cmap.all(one[12..]);
    try font.set("cmap", cmap.list.items);
    try expectFont(try font.sfnt());
}

test "a collection that names one face 60,000 times is damaged" {
    var font: files.Font = try .of(&.{""});
    defer font.deinit();
    try font.set("GPOS", &@as([1 << 16]u8, @splat(0)));
    try expectFont(try font.collection(250));
    try expectDamaged(try font.collection(60_000));
}

//! What a text in a font of the page's own is measured with (`platform.DecodedFont.letters`; GitHub #514): the advance of each character, what the
//! face has between two of them, and both where a variable font's axes stand.
//!
//! The expected numbers are those of another reader: fontTools 4.62's tables of the same files, with the rules of the feature `kern` applied as HarfBuzz
//! applies them (the first subtable of a lookup that has both letters ends it, and lookups add up), and HVAR's deltas by its VarStoreInstancer. The fonts are
//! WPT's own, and `inter`.

const std = @import("std");
const platform = @import("platform");

const testing = std.testing;
const limits: platform.FontLimits = .{ .max_bytes = 128 << 20, .max_sfnt_bytes = 128 << 20 };

/// A font of WPT's, by its path there, or one of tests/platform/fixtures.
fn readFont(path: []const u8) ![]u8 {
    var name: [256]u8 = undefined;
    return std.Io.Dir.cwd().readFileAlloc(testing.io, if (std.mem.startsWith(u8, path, "tests/")) path else try std.fmt.bufPrint(&name, "tests/wpt/{s}", .{path}), testing.allocator, .limited(16 << 20));
}

/// Of all numbers in the order of their characters.
const Sum = struct {
    count: usize = 0,
    all: i64 = 0,
    hash: u32 = 7,

    fn add(self: *Sum, units: i32) void {
        self.count += 1;
        self.all += units;
        self.hash = self.hash *% 31 +% @as(u32, @bitCast(units));
    }
};

fn advancesOf(advances: *const platform.FontAdvances) Sum {
    var sum: Sum = .{};
    for (0..0x110000) |character| if (advances.of(@intCast(character))) |units| sum.add(units);
    return sum;
}

fn pairsOf(pairs: *const platform.FontPairs) !Sum {
    var sum: Sum = .{};
    for (pairs.firsts) |first| {
        const row = pairs.of(first);
        for (row.seconds, 0..) |second, i| {
            const units = row.unitsAt(i);
            try testing.expectEqual(units, pairs.between(first, second));
            // (One that moves may come to nothing where the axes stand.)
            if (units != 0) sum.add(units);
        }
    }
    return sum;
}

const support = "css/css-fonts/support/fonts/";
/// A piece of Google's Inter, whose kerning goes by the size of the text too (its README).
const inter: []const u8 = "tests/platform/fixtures/fonts/inter-headline.ttf";
const warp = "css/css-fonts/resources/avar/DesignSpaceWarpTestAvar1[opsz,wdth,wght].ttf";
/// The same font, whose axes move one another (the second version of `avar`).
const warp_together = "css/css-fonts/resources/avar/DesignSpaceWarpTestAvar2[opsz,wdth,wght].ttf";

/// A font as it is, and what a text field counts in it (`average`, `widest`). Of a ligature the sum has its two letters and what it is wider.
const Font = struct { path: []const u8, advances: Sum, pairs: Sum = .{}, ligatures: Sum = .{}, words: struct { count: usize = 0, all: i64 = 0 } = .{}, average: f32, widest: ?f32 = null };

const fonts = [_]Font{
    // Kerning by classes and by pairs, in extension subtables too, and of several scripts; ligatures.
    .{ .path = support ++ "Exo-DemiBold.otf", .advances = .{ .count = 398, .all = 440610, .hash = 0x442ad9ef }, .pairs = .{ .count = 11823, .all = -902764, .hash = 0xa213237d }, .ligatures = .{ .count = 6, .all = 443, .hash = 0x262563f4 }, .average = 1107.968, .widest = 2908.16 },
    .{ .path = support ++ "Exo2-SemiBold.otf", .advances = .{ .count = 909, .all = 1045827, .hash = 0x2f07ce28 }, .pairs = .{ .count = 61568, .all = -2498147, .hash = 0xb8e0cc48 }, .ligatures = .{ .count = 9, .all = 460, .hash = 0xc5085be3 }, .average = 1163.264, .widest = 3434.496 },
    .{ .path = support ++ "LinLibertine_Re-4.7.5.woff", .advances = .{ .count = 2549, .all = 2780310, .hash = 0xae4e4787 }, .pairs = .{ .count = 107325, .all = -1411269, .hash = 0x1caac4b6 }, .ligatures = .{ .count = 69, .all = 4338, .hash = 0xf0b6cbe1 }, .average = 1153.024, .widest = 14854.144 },
    .{ .path = "css/css-text/hyphens/resources/roboto_hyphenation_subset.ttf", .advances = .{ .count = 16, .all = 16384, .hash = 0x7ac27fe1 }, .pairs = .{ .count = 9, .all = -101, .hash = 0xa510f2c8 }, .ligatures = .{ .count = 3, .all = 132, .hash = 0x4b9eb }, .average = 1161, .widest = 6013 },
    .{ .path = "svg/import/woffs/FreeSansASCII.woff", .advances = .{ .count = 97, .all = 104820, .hash = 0xa187a591 }, .pairs = .{ .count = 352, .all = -22825, .hash = 0x689ec4cc }, .average = 903.168, .widest = 1992.704 },
    .{ .path = "fonts/noto/noto-sans-v8-latin-regular.woff", .advances = .{ .count = 228, .all = 249160, .hash = 0xeb0f3855 }, .pairs = .{ .count = 961, .all = -24880, .hash = 0x694e0d55 }, .average = 1169, .widest = 3938 },
    .{ .path = "fonts/Lato-Medium-Liga.ttf", .advances = .{ .count = 7, .all = 6196, .hash = 0x9940ab4f }, .pairs = .{ .count = 1, .all = -38, .hash = 0xb3 }, .ligatures = .{ .count = 18, .all = 1059, .hash = 0x12e2192 }, .average = 884.736, .widest = 2032.64 },
    // That of all its characters is more than one face may have: that of the European ones.
    .{ .path = "fonts/Lato-Medium.ttf", .advances = .{ .count = 2164, .all = 2390749, .hash = 0xc83ddea6 }, .pairs = .{ .count = 36482, .all = -1355205, .hash = 0xc187b28c }, .ligatures = .{ .count = 150, .all = 64471, .hash = 0x353360e }, .average = 1138.688, .widest = 3900.416 },
    // Features of one script alone.
    .{ .path = "css/css-fonts/variations/resources/csstest-weights-100-kerned.ttf", .advances = .{ .count = 12, .all = 30242, .hash = 0x4d1ba445 }, .pairs = .{ .count = 4, .all = -11532, .hash = 0xfb186bc7 }, .average = 961 },
    // Its list of features is empty.
    .{ .path = "css/css-fonts/matching/resources/variabletest_matching.ttf", .advances = .{ .count = 45, .all = 46285, .hash = 0xb65ed4a6 }, .average = 0 },
    // Kerning by the table `kern` alone.
    .{ .path = "svg/import/woffs/anglepoi.woff", .advances = .{ .count = 338, .all = 216414, .hash = 0x2e03f2a3 }, .pairs = .{ .count = 24, .all = -3690, .hash = 0x2b8f85b7 }, .average = 641.024, .widest = 1449.984 },
    // A font of symbols: a word is one of them. And one that has a ligature and nothing else.
    .{ .path = support ++ "LigatureSymbolsWithSpaces.woff", .advances = .{ .count = 353, .all = 475026, .hash = 0xc56cfa57 }, .ligatures = .{ .count = 15, .all = -2103, .hash = 0xfbb3f33c }, .words = .{ .count = 303, .all = 427704 }, .average = 1354, .widest = 6094 },
    .{ .path = "svg/import/woffs/embeded-text-text-06.woff", .advances = .{ .count = 8, .all = 21094, .hash = 0xac402fe1 }, .ligatures = .{ .count = 3, .all = -817, .hash = 0x4b636 }, .average = 2779.136, .widest = 2048 },
    // Two maps that say something else of "A": the one of all of Unicode counts. Characters past U+FFFF.
    .{ .path = support ++ "FontWithFancyFeatures.otf", .advances = .{ .count = 124, .all = 253952, .hash = 0x6015ab87 }, .average = 2048, .widest = 2048 },
    .{ .path = "fonts/noto/NotoSansDeseret-Regular.ttf", .advances = .{ .count = 85, .all = 99077, .hash = 0xae5f8f20 }, .average = 1202, .widest = 1667 },
    // Ideographs, whose width is the font's average one: a field counts zeros.
    .{ .path = "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-chws.otf", .advances = .{ .count = 180, .all = 265332, .hash = 0x55140a23 }, .pairs = .{ .count = 1113, .all = -63292, .hash = 0x379fe013 }, .ligatures = .{ .count = 9, .all = 607, .hash = 0xbf583988 }, .average = 1136.64 },
    .{ .path = support ++ "Rochester.otf", .advances = .{ .count = 228, .all = 208092, .hash = 0xa16a1f5 }, .average = 906, .widest = 2370 },
    .{ .path = "fonts/Ahem.ttf", .advances = .{ .count = 278, .all = 552039, .hash = 0xa98ecfb4 }, .average = 2011.136, .widest = 2048 },
};

test "a font's advances, its kerning and its ligatures are those that another reader finds" {
    for (fonts) |font| {
        errdefer std.debug.print("{s}\n", .{font.path});
        const file = try readFont(font.path);
        defer testing.allocator.free(file);
        var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
        defer face.deinit(testing.allocator);
        const advances = try (face.letters orelse return error.NoLetters).at(.{});
        try testing.expectEqual(font.advances, advancesOf(advances));
        try testing.expectEqual(font.pairs, try pairsOf(&advances.pairs));
        const ligatures = &advances.ligatures;
        var sum: Sum = .{};
        for (ligatures.pairs) |pair| {
            const first: u21, const second: u21 = .{ @intCast(pair.letters >> 16), @intCast(pair.letters & 0xFFFF) };
            for ([_]i32{ first, second, pair.units }) |number| sum.add(number);
            try testing.expectEqual(pair.units, ligatures.between(first, second).?);
        }
        try testing.expectEqual(font.ligatures, sum);
        try testing.expectEqual(null, ligatures.between('x', 'x'));
        var words: i64 = 0;
        for (ligatures.advances) |units| words += units;
        try testing.expectEqual(font.words.count, ligatures.words.len);
        try testing.expectEqual(font.words.all, words);
        // (Those of three letters are no words of a page, where a font has none that is longer.)
        try testing.expectEqual(null, ligatures.ofWord("ffi"));
        try testing.expect(!ligatures.are_required);
        try testing.expectApproxEqAbs(font.average, advances.average, 0.01);
        try testing.expectEqual(font.widest == null, advances.widest == null);
        if (font.widest) |widest| try testing.expectApproxEqAbs(widest, advances.widest.?, 0.01);
    }
}

const Case = struct { path: []const u8, axes: platform.FontAxes = .{}, advances: Sum, pairs: Sum = .{} };

const cases = [_]Case{
    // Variable fonts, with the axes' own map (`avar`) and without.
    .{ .path = warp, .axes = .{ .size = 14 }, .advances = .{ .count = 8, .all = 8690, .hash = 0xa96d53e7 }, .pairs = .{ .count = 4, .all = -1000, .hash = 0xffed3607 } },
    .{ .path = warp, .axes = .{ .weight = 850, .width = 80, .size = 100 }, .advances = .{ .count = 8, .all = 8540, .hash = 0xed0a1587 }, .pairs = .{ .count = 4, .all = -816, .hash = 0x2d187 } },
    .{ .path = warp_together, .axes = .{ .weight = 850, .width = 80, .size = 100 }, .advances = .{ .count = 8, .all = 8540, .hash = 0xed0a1587 }, .pairs = .{ .count = 4, .all = -816, .hash = 0x2d187 } },
    .{ .path = warp_together, .axes = .{ .weight = 200, .size = 14 }, .advances = .{ .count = 8, .all = 8496, .hash = 0x79a79807 }, .pairs = .{ .count = 4, .all = -1020, .hash = 0xffeadcc7 } },
    .{ .path = support ++ "RobotoExtremo-VF.subset.ttf", .axes = .{ .weight = 100, .size = 12 }, .advances = .{ .count = 3, .all = 2413, .hash = 0x10dc90 } },
    .{ .path = support ++ "RobotoExtremo-VF.subset.ttf", .axes = .{ .weight = 900, .width = 150, .size = 12 }, .advances = .{ .count = 3, .all = 3343, .hash = 0x178658 } },
    .{ .path = support ++ "Inter-VF.subset.ttf", .advances = .{ .count = 3, .all = 3043, .hash = 0x150b8a }, .pairs = .{ .count = 3, .all = -88, .hash = 0x2c019 } },
    .{ .path = support ++ "Inter-VF.subset.ttf", .axes = .{ .weight = 700 }, .advances = .{ .count = 3, .all = 3195, .hash = 0x15865c }, .pairs = .{ .count = 3, .all = -73, .hash = 0x2e5a8 } },
    // What font-variation-settings says goes before the weight.
    .{ .path = support ++ "Inter-VF.subset.ttf", .axes = .{ .weight = 400, .settings = &.{ .{ .tag = 0x77676874, .value = 100 }, .{ .tag = 0x77676874, .value = 700 } } }, .advances = .{ .count = 3, .all = 3195, .hash = 0x15865c }, .pairs = .{ .count = 3, .all = -73, .hash = 0x2e5a8 } },
    .{ .path = support ++ "NotoSansJP.subset.ttf", .axes = .{ .weight = 900 }, .advances = .{ .count = 3, .all = 3176, .hash = 0x159819 }, .pairs = .{ .count = 5, .all = -260, .hash = 0x9afb6dd } },
};

test "a variable font's advances and its kerning are those that another reader finds, at each place of its axes" {
    for (cases) |case| {
        errdefer std.debug.print("{s} at weight {d}\n", .{ case.path, case.axes.weight });
        const file = try readFont(case.path);
        defer testing.allocator.free(file);
        var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
        defer face.deinit(testing.allocator);
        const letters = face.letters orelse return error.NoLetters;
        const advances = try letters.at(case.axes);
        try testing.expectEqual(case.advances, advancesOf(advances));
        try testing.expectEqual(case.pairs, try pairsOf(&advances.pairs));
        // Asked again it is the same one.
        try testing.expectEqual(advances, try letters.at(case.axes));
    }
}

test "the kerning of a variable font goes by its axes, as another reader finds" {
    const file = try readFont(inter);
    defer testing.allocator.free(file);
    var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
    defer face.deinit(testing.allocator);
    const letters = face.letters orelse return error.NoLetters;
    // (The font is drawn itself for a text of 14 px. Some pairs have something between them in a larger text alone, others nothing any more.)
    const rows = [_]struct { f32, f32, Sum }{
        .{ 400, 16, .{ .count = 228, .all = -14868, .hash = 0xbfa1c14f } },
        .{ 400, 32, .{ .count = 220, .all = -18190, .hash = 0x3c64152d } },
        .{ 700, 32, .{ .count = 228, .all = -18696, .hash = 0x2afa8fc1 } },
        .{ 100, 14, .{ .count = 190, .all = -15070, .hash = 0xc0e9d953 } },
        .{ 900, 20, .{ .count = 229, .all = -17875, .hash = 0xaae315da } },
        .{ 550, 24, .{ .count = 235, .all = -17000, .hash = 0x64cedbc9 } },
    };
    for (rows) |row| {
        errdefer std.debug.print("weight {d}, {d} px\n", .{ row[0], row[1] });
        try testing.expectEqual(row[2], try pairsOf(&(try letters.at(.{ .weight = row[0], .size = row[1] })).pairs));
    }
    // Its pairs are noted once, whatever a page asks for.
    const small, const large = .{ &(try letters.at(.{ .size = 14 })).pairs, &(try letters.at(.{ .size = 32 })).pairs };
    try testing.expectEqual(small.units.ptr, large.units.ptr);
    try testing.expectEqual(0, small.moved.len);
}

test "a font that has no HVAR has the advances that the phantom points of its outlines say" {
    var moved: usize = 0;
    for (cases) |case| {
        errdefer std.debug.print("{s} at weight {d}\n", .{ case.path, case.axes.weight });
        const file = try readFont(case.path);
        defer testing.allocator.free(file);
        if (file[0] == 'w') continue;
        const table = tableOf(file, "HVAR") orelse continue;
        // (Under a name that nobody asks for, and which the list of the tables stays in order with.)
        file[table.record + 3] = 'Q';
        var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
        defer face.deinit(testing.allocator);
        const letters = face.letters orelse return error.NoLetters;
        // (The numbers of `cases` are HVAR's. fontTools finds the same ones from gvar.)
        try testing.expectEqual(case.advances, advancesOf(try letters.at(case.axes)));
        moved += @intFromBool(!std.meta.eql(case.advances, advancesOf(try letters.at(.{ .weight = 251, .width = 90, .size = 33 }))));
    }
    try testing.expect(moved > 6);
}

test "a font whose axes a page moves without end keeps so many of its instances" {
    const file = try readFont(support ++ "Inter-VF.subset.ttf");
    defer testing.allocator.free(file);
    var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
    defer face.deinit(testing.allocator);
    var last: ?*const platform.FontAdvances = null;
    var made: usize = 0;
    for (0..300) |i| {
        const advances = try face.letters.?.at(.{ .weight = 100 + 2 * @as(f32, @floatFromInt(i)) });
        if (advances != last) made += 1;
        last = advances;
    }
    try testing.expect(made > 8 and made <= 32);
}

// The letters outlive the face when they are taken.
test "a font says whether it has the small capitals that are asked for" {
    const tag = struct {
        fn tag(comptime name: *const [4]u8) u32 {
            return comptime std.mem.readInt(u32, name, .big);
        }
    }.tag;
    const small: []const platform.FontFeature = &.{.{ .tag = tag("smcp"), .value = 1 }};
    const all: []const platform.FontFeature = &.{ .{ .tag = tag("c2sc"), .value = 1 }, .{ .tag = tag("smcp"), .value = 1 } };
    const Asked = struct { []const u8, []const platform.FontFeature, bool };
    for ([_]Asked{
        .{ support ++ "LinLibertine_Re-4.7.5.woff", small, true },
        .{ support ++ "LinLibertine_Re-4.7.5.woff", all, true },
        .{ support ++ "Exo-DemiBold.otf", all, true },
        // Nobody asked, or for another one, or for one that is off, or for one of two that it has not.
        .{ support ++ "Exo-DemiBold.otf", &.{}, false },
        .{ support ++ "Exo-DemiBold.otf", &.{.{ .tag = tag("dlig"), .value = 1 }}, false },
        .{ support ++ "Exo-DemiBold.otf", &.{.{ .tag = tag("smcp"), .value = 0 }}, false },
        .{ support ++ "Exo-DemiBold.otf", &.{ .{ .tag = tag("smcp"), .value = 1 }, .{ .tag = tag("unic"), .value = 1 } }, false },
        // A font with none.
        .{ "fonts/noto/noto-sans-v8-latin-regular.woff", small, false },
        .{ "fonts/Ahem.ttf", small, false },
    }) |asked| {
        errdefer std.debug.print("{s}, {d} features\n", .{ asked[0], asked[1].len });
        const file = try readFont(asked[0]);
        defer testing.allocator.free(file);
        var own = limits;
        own.features = asked[1].ptr;
        own.feature_count = @intCast(asked[1].len);
        var face = try platform.decodeFont(testing.allocator, .from(file), .{}, own);
        defer face.deinit(testing.allocator);
        try testing.expectEqual(asked[2], face.letters.?.has_small_capitals);
    }
}

test "the letters are the taker's" {
    const file = try readFont("fonts/Ahem.ttf");
    defer testing.allocator.free(file);
    var face = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
    const letters = face.takeLetters().?;
    face.deinit(testing.allocator);
    defer letters.deinit();
    try testing.expectEqual(2048, (try letters.at(.{})).of('X').?);
    try testing.expectEqual(null, (try letters.at(.{})).of(0x10FFFF));
}

/// Where the table `tag` of a font file of its own (no collection, not packed) is.
fn tableOf(file: []const u8, tag: *const [4]u8) ?struct { record: usize, at: usize, len: usize } {
    const count = std.mem.readInt(u16, file[4..6], .big);
    for (0..count) |i| {
        const record = 12 + 16 * i;
        if (!std.mem.eql(u8, file[record..][0..4], tag)) continue;
        return .{ .record = record, .at = std.mem.readInt(u32, file[record + 8 ..][0..4], .big), .len = std.mem.readInt(u32, file[record + 12 ..][0..4], .big) };
    }
    return null;
}

/// The font's map for Windows becomes a symbol font's (3,0), with the characters of Latin-1 at U+F000 and on. (Its map for Unicode shares the data in these files.)
fn makeSymbols(file: []u8) !void {
    const data = file[(tableOf(file, "cmap") orelse return error.NoMap).at..];
    const Number = struct {
        fn at(bytes: []u8, place: usize) *[2]u8 {
            return bytes[place..][0..2];
        }
    };
    for (0..std.mem.readInt(u16, data[2..4], .big)) |i| {
        const record = data[4 + 8 * i ..][0..8];
        if (!std.mem.eql(u8, record[0..4], &.{ 0, 3, 0, 1 })) continue;
        record[3] = 0;
        const map = data[std.mem.readInt(u32, record[4..8], .big)..];
        const segments = std.mem.readInt(u16, Number.at(map, 6), .big) / 2;
        for (0..segments) |segment| {
            const end, const start, const delta, const offset = .{ Number.at(map, 14 + 2 * segment), Number.at(map, 16 + 2 * (segments + segment)), Number.at(map, 16 + 2 * (2 * segments + segment)), Number.at(map, 16 + 2 * (3 * segments + segment)) };
            if (end[0] != 0) continue;
            end[0], start[0] = .{ 0xF0, 0xF0 };
            if (std.mem.eql(u8, offset, &.{ 0, 0 })) delta[0] -%= 0xF0;
        }
        return;
    }
    return error.NoMap;
}

// Chrome 160 and Firefox 162 show "abc" in such a font as with the letters of its own; Safari 27.3's WebKit does so where the font has no other map.
test "a symbol font's characters from U+F000 on are those of Latin-1 too" {
    for ([_][]const u8{ "fonts/Lato-Medium-Liga.ttf", "css/css-text/hyphens/resources/roboto_hyphenation_subset.ttf" }) |path| {
        errdefer std.debug.print("{s}\n", .{path});
        const file = try readFont(path);
        defer testing.allocator.free(file);
        var plain = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
        defer plain.deinit(testing.allocator);
        try makeSymbols(file);
        var symbols = try platform.decodeFont(testing.allocator, .from(file), .{}, limits);
        defer symbols.deinit(testing.allocator);
        const its, const wanted = .{ try (symbols.letters orelse return error.NoLetters).at(.{}), try plain.letters.?.at(.{}) };
        for (0..0x100) |character| {
            try testing.expectEqual(wanted.of(@intCast(character)), its.of(@intCast(character)));
            try testing.expectEqual(wanted.of(@intCast(character)), its.of(@intCast(0xF000 + character)));
        }
        try testing.expectEqual(wanted.pairs.units.len, its.pairs.units.len);
        try testing.expectEqual(plain.metrics.zero_advance, symbols.metrics.zero_advance);
        try testing.expectEqual(wanted.ligatures.pairs.len, its.ligatures.pairs.len);
    }
}

/// Everything that a text could ask of `advances`, and that no table is larger than it may be.
fn askAll(advances: *const platform.FontAdvances, random: std.Random) !void {
    try testing.expect(advances.pages.len * @sizeOf([256]u16) <= 256 << 10);
    for (advances.tops) |top| try testing.expect(top <= advances.pages.len);
    _ = advancesOf(advances);
    const pairs = &advances.pairs;
    try testing.expect((pairs.seconds.len + pairs.firsts.len + pairs.starts.len) * 4 <= (160 << 10) + 64);
    try testing.expectEqual(pairs.firsts.len, pairs.rows.len);
    try testing.expect(pairs.moves.len == 0 or pairs.moves.len == pairs.seconds.len);
    if (pairs.moved.len != 0) for (pairs.moves) |move| try testing.expect(move <= pairs.moved.len);
    if (pairs.firsts.len > 1) for (1..pairs.firsts.len) |i| try testing.expect(pairs.firsts[i - 1] < pairs.firsts[i]);
    _ = try pairsOf(pairs);
    for (0..200) |_| _ = pairs.between(random.uintLessThan(u21, 0x3000), random.uintLessThan(u21, 0x3000));
    const ligatures = &advances.ligatures;
    try testing.expect(ligatures.pairs.len <= 1024 and ligatures.words.len <= 8192);
    try testing.expectEqual(ligatures.words.len, ligatures.advances.len);
    if (ligatures.pairs.len > 1) for (ligatures.pairs[1..], ligatures.pairs[0 .. ligatures.pairs.len - 1]) |pair, before| try testing.expect(before.letters < pair.letters);
    for (0..200) |_| _ = ligatures.between(random.uintLessThan(u21, 0x3000), random.uintLessThan(u21, 0x3000));
    // The words of the scripts that a font has rules for: each is as many widths as it said, and what they are is added up by who asked.
    if (advances.syllables) |its| for (asked_words) |word| {
        var characters: [64]u21 = undefined;
        var each: [64]i32 = undefined;
        var count: usize = 0;
        var letters: std.unicode.Utf8Iterator = .{ .bytes = word, .i = 0 };
        while (letters.nextCodepoint()) |character| : (count += 1) characters[count] = character;
        try testing.expect(its.widths(its.context, characters[0..count], &each) <= count);
    };
    // As many letters as are read at once and more, and one with a pile of marks.
    if (advances.syllables) |its| for ([_][2]u21{ .{ 0x628, 0x628 }, .{ 0x644, 0x627 }, .{ 0x628, 0x64E }, .{ 0x915, 0x94D } }, 0..) |two, nth| for ([_]usize{ 43, 44, 45, 64 }) |count| {
        var characters: [64]u21 = undefined;
        var each: [64]i32 = undefined;
        for (&characters, 0..) |*own, i| own.* = two[if (nth == 2) @intFromBool(i != 0) else i % 2];
        try testing.expect(its.widths(its.context, characters[0..count], &each) <= count);
    };
}

/// Arabic with marks, a lam and an alef, and joiners; Persian, Urdu, Syriac, N'Ko and Mandaic; Hindi and Khmer.
const asked_words = [_][]const u8{
    "1/2",
    "123/4567890",
    "\u{627}\u{644}\u{633}\u{644}\u{627}\u{645}",
    "\u{627}\u{644}\u{644}\u{651}\u{64E}\u{647}\u{650}",
    "\u{200D}\u{628}\u{64E}\u{651}\u{628}\u{200C}\u{628}\u{200D}",
    "\u{627}\u{654}\u{648}\u{654}\u{64A}\u{654}",
    "\u{67E}\u{6CC}\u{634}\u{6AF}\u{641}\u{62A}",
    "\u{679}\u{6BE}\u{6CC}\u{6A9}\u{6D2}",
    "\u{712}\u{710}\u{715}\u{710}\u{712}",
    "\u{7CA}\u{7DE}\u{7D0}\u{7EB}",
    "\u{841}\u{840}\u{842}",
    "\u{915}\u{94D}\u{937}\u{93F}\u{924}\u{947}",
    "\u{1780}\u{17D2}\u{1798}\u{17C2}",
};

const fuzzed = [_][]const u8{
    inter,
    warp,
    warp_together,
    support ++ "Inter-VF.subset.ttf",
    support ++ "NotoSansJP.subset.ttf",
    support ++ "RobotoExtremo-VF.subset.ttf",
    support ++ "Exo-DemiBold.otf",
    support ++ "Exo2-SemiBoldCondensed.otf",
    "fonts/Lato-Medium-Liga.ttf",
    "css/css-fonts/variations/resources/csstest-weights-full-w4-kerned.ttf",
    // The rules of scripts whose letters are joined, and of one of India.
    fixtures ++ "arabic-sans.ttf",
    fixtures ++ "arabic-mada.ttf",
    fixtures ++ "arabic-kufi.ttf",
    fixtures ++ "arabic-amiri.ttf",
    "fonts/noto/NotoSansDevanagari-Regular.ttf",
    // What a feature does to a letter by itself.
    "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt.otf",
};

/// What a style may ask of a font: letters that are moved by themselves, and fractions.
const asked_features = [_]platform.FontFeature{
    .{ .tag = std.mem.readInt(u32, "palt", .big), .value = 1 }, .{ .tag = std.mem.readInt(u32, "halt", .big), .value = 1 },
    .{ .tag = std.mem.readInt(u32, "cpsp", .big), .value = 1 }, .{ .tag = std.mem.readInt(u32, "frac", .big), .value = 1 },
};

const fixtures = "tests/platform/fixtures/fonts/";

const rounds = 80;

test "fuzz: a font that was cut or changed has letters within their bounds, or none" {
    const seed = testing.random_seed;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var with_letters: usize = 0;
    for (fuzzed) |path| {
        const file = try readFont(path);
        defer testing.allocator.free(file);
        const changed = try testing.allocator.alloc(u8, file.len);
        defer testing.allocator.free(changed);
        for (0..rounds) |round| {
            errdefer std.debug.print("seed {d}, {s}, round {d}\n", .{ seed, path, round });
            @memcpy(changed, file);
            // Its advances are in `gvar` then.
            const hidden = if (random.boolean()) tableOf(file, "HVAR") else null;
            if (hidden) |table| changed[table.record + 3] = 'Q';
            for (0..1 + random.uintLessThan(usize, 4)) |_| {
                // Mostly in the tables that no sanitizer reads.
                const tags = [_]*const [4]u8{ "GPOS", "GPOS", "GPOS", "HVAR", "HVAR", "fvar", "avar", "kern", "hmtx", "cmap", "hhea", "GSUB", "GSUB", "GSUB", "GDEF", "GDEF" };
                const table = tableOf(file, if (hidden != null and random.boolean()) "gvar" else tags[random.uintLessThan(usize, tags.len)]) orelse continue;
                if (table.len < 4) continue;
                // (Its beginning has the offsets of everything else.)
                const at = table.at + if (random.boolean()) random.uintLessThan(usize, @min(table.len - 1, 64)) else random.uintLessThan(usize, table.len - 1);
                switch (random.uintLessThan(u32, 6)) {
                    0 => changed[at] = random.int(u8),
                    1 => changed[at] = 0xFF,
                    2 => @memset(changed[at..][0..2], 0xFF),
                    3 => changed[at] +%= if (random.boolean()) 1 else 0xFF,
                    4 => std.mem.writeInt(u16, changed[at..][0..2], random.int(u16), .big),
                    // Cut off.
                    else => std.mem.writeInt(u32, changed[table.record + 12 ..][0..4], random.uintLessThan(u32, @intCast(table.len)), .big),
                }
            }
            var own = limits;
            own.features = &asked_features;
            own.feature_count = if (random.boolean()) asked_features.len else 0;
            var face = platform.decodeFont(testing.allocator, .from(changed), .{}, own) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => continue,
            };
            defer face.deinit(testing.allocator);
            const letters = face.letters orelse continue;
            with_letters += 1;
            for (0..3) |_| try askAll(try letters.at(.{
                .weight = random.float(f32) * 1200 - 100,
                .width = random.float(f32) * 300,
                .slant = random.float(f32) * 180 - 90,
                .size = if (random.boolean()) random.float(f32) * 200 else std.math.nan(f32),
            }), random);
        }
    }
    // (Many are no fonts any more.)
    try testing.expect(with_letters > 100);
}

test "a font's letters with no memory for a part of them leave nothing behind" {
    for ([_][]const u8{ warp, support ++ "Inter-VF.subset.ttf", inter }) |path| {
        const file = try readFont(path);
        defer testing.allocator.free(file);
        try testing.checkAllAllocationFailures(testing.allocator, struct {
            fn run(allocator: std.mem.Allocator, bytes: []const u8) !void {
                var face = try platform.decodeFont(allocator, .from(bytes), .{}, limits);
                defer face.deinit(allocator);
                _ = try face.letters.?.at(.{ .weight = 650 });
            }
        }.run, .{file});
    }
    // And of those that a style asks for.
    for ([_][]const u8{ "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt.otf", support ++ "Exo2-SemiBoldCondensed.otf", support ++ "Inter-VF.subset.ttf" }) |path| {
        const file = try readFont(path);
        defer testing.allocator.free(file);
        try testing.checkAllAllocationFailures(testing.allocator, struct {
            fn run(allocator: std.mem.Allocator, bytes: []const u8) !void {
                var own = limits;
                own.features = &asked_features;
                own.feature_count = asked_features.len;
                var face = try platform.decodeFont(allocator, .from(bytes), .{}, own);
                defer face.deinit(allocator);
                _ = try face.letters.?.at(.{});
            }
        }.run, .{file});
    }
}

test "a letter that a feature moves by itself is as wide as the feature makes it" {
    const tag = struct {
        fn tag(comptime name: *const [4]u8) u32 {
            return comptime std.mem.readInt(u32, name, .big);
        }
    }.tag;
    const noto = "fonts/noto/cjk/NotoSansCJKjp-Regular-subset-halt.otf";
    const One = struct { []const u8, []const platform.FontFeature, []const struct { u21, u16 } };
    // In 1/2048 em: what `hmtx` has and the `XAdvance` of the feature's lookups.
    for ([_]One{
        .{ noto, &.{}, &.{ .{ '「', 2048 }, .{ '＃', 2048 } } },
        .{ noto, &.{.{ .tag = tag("palt"), .value = 1 }}, &.{ .{ '「', 1024 }, .{ '」', 1024 }, .{ '＃', 1679 }, .{ '々', 1931 } } },
        .{ noto, &.{.{ .tag = tag("halt"), .value = 1 }}, &.{ .{ '「', 1024 }, .{ '＃', 2048 } } },
        // The last one of a name counts, and two features move a letter twice.
        .{ noto, &.{ .{ .tag = tag("palt"), .value = 1 }, .{ .tag = tag("palt"), .value = 0 } }, &.{.{ '「', 2048 }} },
        .{ noto, &.{ .{ .tag = tag("palt"), .value = 1 }, .{ .tag = tag("halt"), .value = 1 } }, &.{ .{ '「', 0 }, .{ '＃', 1679 } } },
        // What moves a letter down a line leaves it as wide as it is.
        .{ noto, &.{.{ .tag = tag("vpal"), .value = 1 }}, &.{.{ '「', 2048 }} },
        .{ support ++ "LinLibertine_Re-4.7.5.woff", &.{}, &.{.{ 'H', 1495 }} },
        .{ support ++ "LinLibertine_Re-4.7.5.woff", &.{.{ .tag = tag("cpsp"), .value = 1 }}, &.{.{ 'H', 1505 }} },
    }) |row| {
        const file = try readFont(row[0]);
        defer testing.allocator.free(file);
        var own = limits;
        own.features = row[1].ptr;
        own.feature_count = @intCast(row[1].len);
        var face = try platform.decodeFont(testing.allocator, .from(file), .{}, own);
        defer face.deinit(testing.allocator);
        const advances = try face.letters.?.at(.{});
        for (row[2]) |one| {
            errdefer std.debug.print("{s}, {d} features, {u}\n", .{ row[0], row[1].len, one[0] });
            try testing.expectEqual(one[1], advances.of(one[0]));
        }
    }
}

//! A font file is a stranger's: with any of its bytes changed it is a font or it is none, and whoever asked goes on. A sum of two numbers of a file that does
//! not fit where it is put ends the browser in the build that ships (ReleaseSafe): a page could do that with a character map whose ranges of variation
//! sequences end beyond Unicode.
//!
//! One font of each kind that WPT has: TrueType, CFF and bitmap glyphs, the formats 4, 12 and 14 of a character map, vertical metrics, a collection, packed and not.

const std = @import("std");
const platform = @import("platform");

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
    "css/css-fonts/support/fonts/FontWithFeatures2.otf",
    "fonts/noto/color-emoji/NotoColorEmoji-subset.ttf",
    "css/css-fonts/variations/resources/ahem.ttc",
};

const rounds = 60;

/// One change of `file`: a byte or two of any table, mostly of its beginning, where the numbers are that say where everything else is.
fn change(random: std.Random, file: []u8) void {
    const table: [2]usize = table: {
        const count = std.mem.readInt(u16, file[4..6], .big);
        const directory = 12 + 16 * @as(usize, count);
        // (Packed, or a collection: any place.)
        if (std.mem.eql(u8, file[0..3], "wOF") or std.mem.eql(u8, file[0..4], "ttcf") or count == 0 or directory > file.len or random.uintLessThan(u32, 8) == 0) break :table .{ 0, file.len };
        const record = file[12 + 16 * random.uintLessThan(usize, count) ..][0..16];
        const at = std.mem.readInt(u32, record[8..12], .big);
        const len = std.mem.readInt(u32, record[12..16], .big);
        if (len < 4 or @as(u64, at) + len > file.len) break :table .{ 0, file.len };
        break :table .{ at, len };
    };
    const most = table[1] - 3;
    const at = table[0] + if (random.boolean()) random.uintLessThan(usize, @min(most, 48)) else random.uintLessThan(usize, most);
    switch (random.uintLessThan(u32, 8)) {
        0, 1 => file[at] = random.int(u8),
        2 => file[at] = 0xFF,
        3 => @memset(file[at..][0..2], 0xFF),
        4 => @memset(file[at..][0..3], 0xFF),
        5 => file[at] +%= if (random.boolean()) 1 else 0xFF,
        6 => std.mem.writeInt(u16, file[at..][0..2], random.int(u16), .big),
        else => file[at] ^= @as(u8, 1) << random.int(u3),
    }
}

test "fuzz: a font file with any of its bytes changed is a font or none" {
    const seed = testing.random_seed;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    var decoded: usize = 0;
    for (fonts) |path| {
        var name: [256]u8 = undefined;
        const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.bufPrint(&name, "tests/wpt/{s}", .{path}), testing.allocator, .limited(16 << 20));
        defer testing.allocator.free(file);
        const changed = try testing.allocator.alloc(u8, file.len);
        defer testing.allocator.free(changed);
        for (0..rounds) |round| {
            errdefer std.debug.print("seed {d}, {s}, round {d}\n", .{ seed, path, round });
            @memcpy(changed, file);
            for (0..1 + random.uintLessThan(usize, 3)) |_| change(random, changed);
            // (Some are cut off.)
            const len = if (random.uintLessThan(u32, 16) == 0) random.uintLessThan(usize, changed.len) else changed.len;
            var face = platform.decodeFont(testing.allocator, .from(changed[0..len]), .{}, limits) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => continue,
            };
            face.deinit(testing.allocator);
            decoded += 1;
        }
    }
    try testing.expect(decoded > 40);
}

test "a character map whose ranges of variation sequences end beyond Unicode is damaged" {
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/css/css-fonts/resources/vs/NotoSansJP-Regular_with-cmap14-subset.ttf", testing.allocator, .limited(1 << 20));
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
        try testing.expectError(error.Corrupt, platform.decodeFont(testing.allocator, .from(file), .{}, limits));
        return;
    }
    return error.NoVariationSequences;
}

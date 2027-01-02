//! A good file made bad by chance, from a number: the same file and number are the same bytes on every host (tools/answer_hunt.zig).
//!
//! A binary file gets some bytes, or numbers of 16 or 32 bits, that are others, mostly the least and the most that fit there and mostly where files have their heads; or it ends early, or a piece of it is gone or there twice. In a font
//! the place is one of a table, for a table's head says more than its rows. A text gets other numbers, and pieces of it are gone or there again.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Random = std.Random;
const testing = std.testing;
const Way = @import("answers.zig").Way;

/// What a file is, by its name's end, and how a page meets it.
pub const Kind = struct {
    end: []const u8,
    /// Its type, or for a way `coded` its coding.
    type: []const u8,
    way: Way,
    is_text: bool = false,
    order: std.builtin.Endian = .big,
};

pub const kinds = [_]Kind{
    .{ .end = ".png", .type = "image/png", .way = .picture },
    .{ .end = ".gif", .type = "image/gif", .way = .picture, .order = .little },
    .{ .end = ".webp", .type = "image/webp", .way = .picture, .order = .little },
    .{ .end = ".avif", .type = "image/avif", .way = .picture },
    .{ .end = ".jpg", .type = "image/jpeg", .way = .picture },
    .{ .end = ".bmp", .type = "image/bmp", .way = .picture, .order = .little },
    .{ .end = ".ico", .type = "image/x-icon", .way = .picture, .order = .little },
    .{ .end = ".cur", .type = "image/x-icon", .way = .picture, .order = .little },
    .{ .end = ".svg", .type = "image/svg+xml", .way = .picture, .is_text = true },
    .{ .end = ".ttf", .type = "font/ttf", .way = .font },
    .{ .end = ".otf", .type = "font/otf", .way = .font },
    .{ .end = ".ttc", .type = "font/collection", .way = .font },
    .{ .end = ".woff", .type = "font/woff", .way = .font },
    .{ .end = ".woff2", .type = "font/woff2", .way = .font },
    .{ .end = ".wav", .type = "audio/wav", .way = .sound, .order = .little },
    .{ .end = ".vtt", .type = "text/vtt", .way = .track, .is_text = true },
    .{ .end = ".xml", .type = "text/xml", .way = .xml, .is_text = true },
    .{ .end = ".gz", .type = "gzip", .way = .coded, .order = .little },
    .{ .end = ".br", .type = "br", .way = .coded, .order = .little },
    .{ .end = ".zst", .type = "zstd", .way = .coded, .order = .little },
};

pub fn kindOf(name: []const u8) ?*const Kind {
    for (&kinds) |*kind| if (std.mem.endsWith(u8, name, kind.end)) return kind;
    return null;
}

/// `good` with changes by `seed`; number 0 of a file is the file itself, so that its own faults are found as well.
pub fn change(arena: Allocator, kind: *const Kind, good: []const u8, seed: u64, number: u32) Allocator.Error![]const u8 {
    if (number == 0 or good.len == 0) return good;
    var source: Random.DefaultPrng = .init(seed ^ (@as(u64, number) << 32) ^ std.hash.Wyhash.hash(0, good));
    const random = source.random();
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendSlice(arena, good);
    const times = ([_]u8{ 1, 1, 1, 2, 3, 6 })[random.uintLessThan(usize, 6)];
    for (0..times) |_| {
        if (bytes.items.len == 0) break;
        if (kind.is_text) try changeText(arena, &bytes, random) else try changeBytes(arena, &bytes, random, kind);
    }
    if (std.mem.eql(u8, kind.type, "image/png")) sumPng(bytes.items);
    return bytes.items;
}

fn changeBytes(arena: Allocator, bytes: *std.ArrayList(u8), random: Random, kind: *const Kind) Allocator.Error!void {
    const all = bytes.items;
    const at = (if (kind.way == .font) placeInTable(all, random) else null) orelse nearStart(random, all.len);
    switch (random.uintLessThan(u8, 100)) {
        0...24 => all[at] = random.int(u8),
        25...34 => all[at] ^= @as(u8, 1) << random.int(u3),
        35...71 => {
            const ends = [_]u16{ 0, 1, 0x7fff, 0x8000, 0xffff, 0xfffe, 0x100, random.int(u16) };
            put(u16, all, at & ~@as(usize, 1), ends[random.uintLessThan(usize, ends.len)], kind.order);
        },
        72...89 => {
            const len: u32 = @truncate(all.len);
            const ends = [_]u32{ 0, 1, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff, 0xffff_fffe, 0x1_0000, len, len -| 1, random.int(u32) };
            put(u32, all, at & ~@as(usize, 1), ends[random.uintLessThan(usize, ends.len)], kind.order);
        },
        90...92 => bytes.shrinkRetainingCapacity(at),
        93...95 => bytes.replaceRangeAssumeCapacity(at, @min(all.len - at, random.intRangeAtMost(usize, 1, 64)), &.{}),
        else => {
            const from = random.uintLessThan(usize, all.len);
            const piece = try arena.dupe(u8, all[from..][0..@min(all.len - from, random.intRangeAtMost(usize, 1, 2000))]);
            try bytes.insertSlice(arena, at, piece);
        },
    }
}

fn put(comptime T: type, all: []u8, at: usize, value: T, order: std.builtin.Endian) void {
    if (at + @sizeOf(T) <= all.len) std.mem.writeInt(T, all[at..][0..@sizeOf(T)], value, order);
}

/// Somewhere in `len` bytes, more often near the first.
fn nearStart(random: Random, len: usize) usize {
    const powers = [_]f64{ 1, 2, 4, 8 };
    const part = std.math.pow(f64, random.float(f64), powers[random.uintLessThan(usize, powers.len)]);
    return @min(len - 1, @as(usize, @intFromFloat(part * @as(f64, @floatFromInt(len)))));
}

/// A place in one of the tables of `font`, each as likely as any other; null for a font that has none in the open.
fn placeInTable(font: []const u8, random: Random) ?usize {
    if (font.len < 12 or !(std.mem.startsWith(u8, font, "OTTO") or std.mem.startsWith(u8, font, "\x00\x01\x00\x00"))) return null;
    const count = std.mem.readInt(u16, font[4..6], .big);
    if (count == 0 or random.uintLessThan(u8, 10) == 0) return null;
    const entry = 12 + 16 * @as(usize, random.uintLessThan(u16, count));
    if (entry + 16 > font.len) return null;
    const offset = std.mem.readInt(u32, font[entry + 8 ..][0..4], .big);
    if (offset >= font.len) return null;
    return offset + nearStart(random, @max(1, @min(font.len - offset, std.mem.readInt(u32, font[entry + 12 ..][0..4], .big))));
}

/// The sums of a PNG's pieces: with a wrong one nothing of the piece would be looked at.
fn sumPng(all: []u8) void {
    var at: usize = 8;
    while (at + 12 <= all.len) {
        const len = std.mem.readInt(u32, all[at..][0..4], .big);
        if (at + 12 + @as(usize, len) > all.len) return;
        std.mem.writeInt(u32, all[at + 8 + len ..][0..4], std.hash.Crc32.hash(all[at + 4 ..][0 .. len + 4]), .big);
        at += 12 + @as(usize, len);
    }
}

fn changeText(arena: Allocator, bytes: *std.ArrayList(u8), random: Random) Allocator.Error!void {
    const all = bytes.items;
    if (random.uintLessThan(u8, 4) != 0) {
        // Another number.
        var count: usize = 0;
        var at: usize = 0;
        while (numberFrom(all, at)) |one| : (at = one[1]) count += 1;
        if (count != 0) {
            const chosen = random.uintLessThan(usize, count);
            at = 0;
            for (0..chosen) |_| at = numberFrom(all, at).?[1];
            const one = numberFrom(all, at).?;
            const others = [_][]const u8{ "0", "-1", "1e999", "-1e999", "4294967296", "18446744073709551616", "-2147483649", "1e-400", "", "NaN", "100%", "65536", "1e38", "0.0000001", "999999999999999999999999999999999999999999999999999999999999", "url(#a)", "none" };
            return bytes.replaceRange(arena, one[0], one[1] - one[0], others[random.uintLessThan(usize, others.len)]);
        }
    }
    const at = random.uintLessThan(usize, all.len);
    const len = @min(all.len - at, random.intRangeAtMost(usize, 1, 200));
    switch (random.uintLessThan(u8, 3)) {
        0 => bytes.replaceRangeAssumeCapacity(at, @min(len, 60), &.{}),
        1 => {
            const piece = try arena.dupe(u8, all[at..][0..len]);
            for (0..([_]usize{ 1, 1, 50 })[random.uintLessThan(usize, 3)]) |_| try bytes.insertSlice(arena, at, piece);
        },
        else => {
            const words = [_][]const u8{ "&a;", "<g>", "\xed\xa0\x80", "\xff", "\"", "\x00", "]]>", "-->", "<!--" };
            try bytes.insertSlice(arena, at, words[random.uintLessThan(usize, words.len)]);
        },
    }
}

/// Where the first number of `text` from `start` on begins and ends.
fn numberFrom(text: []const u8, start: usize) ?[2]usize {
    const first = std.mem.indexOfAnyPos(u8, text, start, "0123456789") orelse return null;
    return .{ first, std.mem.indexOfNonePos(u8, text, first, "0123456789.") orelse text.len };
}

test "a change is the same for the same number, and another for another" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const good = "<svg width=\"10\" height=\"20\"><rect x=\"1.5\"/></svg>";
    const kind = kindOf("a.svg").?;
    try testing.expectEqualStrings(good, try change(arena.allocator(), kind, good, 7, 0));
    var others: usize = 0;
    for (1..50) |number| {
        const one = try change(arena.allocator(), kind, good, 7, @intCast(number));
        try testing.expectEqualStrings(one, try change(arena.allocator(), kind, good, 7, @intCast(number)));
        others += @intFromBool(!std.mem.eql(u8, one, good));
    }
    try testing.expect(others > 40);
}

test "every kind of file can be changed a thousand times" {
    var bytes: [600]u8 = undefined;
    for (&bytes, 0..) |*byte, i| byte.* = @truncate(i);
    @memcpy(bytes[0..6], "OTTO\x00\x02");
    for (&kinds) |*kind| for ([_]usize{ 1, 3, 40, bytes.len }) |len| for (0..1000) |number| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        _ = try change(arena.allocator(), kind, bytes[0..len], 1, @intCast(number));
    };
}

test "a changed PNG has the sums of its pieces" {
    var png = [_]u8{ 0x89, 'P', 'N', 'G', 13, 10, 26, 10, 0, 0, 0, 1, 'a', 'b', 'c', 'd', 5, 0, 0, 0, 0 };
    sumPng(&png);
    try testing.expectEqual(std.hash.Crc32.hash("abcd\x05"), std.mem.readInt(u32, png[17..21], .big));
}

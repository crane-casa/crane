//! Fonts for the tests, made of the display list's sample font with other tables, so that every number in them is known.

const std = @import("std");
const list = @import("display_list");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub const Table = struct { *const [4]u8, []const u8 };

/// Bytes that grow, in an arena.
pub const Bytes = struct {
    arena: Allocator,
    all: std.ArrayList(u8) = .empty,

    pub fn int(self: *Bytes, comptime T: type, values: []const T) !void {
        for (values) |value| std.mem.writeInt(T, try self.all.addManyAsArray(self.arena, @divExact(@bitSizeOf(T), 8)), value, .big);
    }

    pub fn put(self: *Bytes, bytes: []const u8) !void {
        try self.all.appendSlice(self.arena, bytes);
    }
};

/// The sample font with `tables` in the place of its own of the same name, and without `glyf` and `loca` where one of them has outlines of another kind.
pub fn with(arena: Allocator, tables: []const Table) ![]const u8 {
    const base = list.samples.font.data;
    var all: std.ArrayList(Table) = .empty;
    const has_others = for (tables) |table| {
        if (std.mem.startsWith(u8, table[0], "CFF")) break true;
    } else false;
    for (0..std.mem.readInt(u16, base[4..6], .big)) |i| {
        const record = base[12 + 16 * i ..][0..16];
        if (has_others and (std.mem.eql(u8, record[0..4], "glyf") or std.mem.eql(u8, record[0..4], "loca"))) continue;
        const own = base[std.mem.readInt(u32, record[8..12], .big)..][0..std.mem.readInt(u32, record[12..16], .big)];
        const data = for (tables) |table| {
            if (std.mem.eql(u8, table[0], record[0..4])) break null;
        } else own;
        if (data) |bytes| try all.append(arena, .{ record[0..4], bytes });
    }
    try all.appendSlice(arena, tables);
    var out: Bytes = .{ .arena = arena };
    try out.int(u32, &.{if (has_others) 0x4F54544F else 0x00010000});
    try out.int(u16, &.{ @intCast(all.items.len), 0, 0, 0 });
    var at: u32 = @intCast(12 + 16 * all.items.len);
    for (all.items) |table| {
        try out.put(table[0]);
        try out.int(u32, &.{ 0, at, @intCast(table[1].len) });
        at += @intCast(std.mem.alignForward(usize, table[1].len, 4));
    }
    for (all.items) |table| {
        try out.put(table[1]);
        try out.all.appendNTimes(arena, 0, std.mem.alignForward(usize, table[1].len, 4) - table[1].len);
    }
    return out.all.items;
}

/// A program of a letter from its words: numbers, and operators by their names in Adobe's notes.
pub fn program(arena: Allocator, text: []const u8) ![]const u8 {
    const operators = [_]struct { []const u8, []const u8 }{
        .{ "hstem", "\x01" },     .{ "vstem", "\x03" },     .{ "vmoveto", "\x04" },    .{ "rlineto", "\x05" },    .{ "hlineto", "\x06" },    .{ "vlineto", "\x07" },    .{ "rrcurveto", "\x08" },
        .{ "callsubr", "\x0A" },  .{ "return", "\x0B" },    .{ "endchar", "\x0E" },    .{ "vsindex", "\x0F" },    .{ "blend", "\x10" },      .{ "hstemhm", "\x12" },    .{ "hintmask", "\x13" },
        .{ "rmoveto", "\x15" },   .{ "hmoveto", "\x16" },   .{ "vstemhm", "\x17" },    .{ "rcurveline", "\x18" }, .{ "rlinecurve", "\x19" }, .{ "vvcurveto", "\x1A" },  .{ "hhcurveto", "\x1B" },
        .{ "callgsubr", "\x1D" }, .{ "vhcurveto", "\x1E" }, .{ "hvcurveto", "\x1F" },  .{ "hflex", "\x0C\x22" },  .{ "flex", "\x0C\x23" },   .{ "hflex1", "\x0C\x24" }, .{ "flex1", "\x0C\x25" },
        .{ "add", "\x0C\x0A" },   .{ "sub", "\x0C\x0B" },   .{ "div", "\x0C\x0C" },    .{ "mul", "\x0C\x18" },    .{ "neg", "\x0C\x0E" },    .{ "dup", "\x0C\x1B" },    .{ "exch", "\x0C\x1C" },
        .{ "index", "\x0C\x1D" }, .{ "roll", "\x0C\x1E" },  .{ "ifelse", "\x0C\x16" }, .{ "put", "\x0C\x14" },    .{ "get", "\x0C\x15" },    .{ "drop", "\x0C\x12" },   .{ "mask1", "\xFF" },
    };
    var out: Bytes = .{ .arena = arena };
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    words: while (words.next()) |word| {
        for (operators) |one| if (std.mem.eql(u8, one[0], word)) {
            try out.put(one[1]);
            continue :words;
        };
        // Each number in the shortest way that there is for it, so that all of them are read.
        const number = try std.fmt.parseFloat(f64, word);
        if (@round(number) != number) {
            try out.put("\xFF");
            try out.int(i32, &.{@intFromFloat(number * 65536)});
        } else if (@abs(number) <= 107) {
            try out.put(&.{@intFromFloat(number + 139)});
        } else if (@abs(number) <= 1131) {
            const over: u16 = @intFromFloat(@abs(number) - 108);
            try out.put(&.{ @intCast((if (number > 0) @as(u16, 247) else 251) + over / 256), @intCast(over % 256) });
        } else {
            try out.put("\x1C");
            try out.int(i16, &.{@intFromFloat(number)});
        }
    }
    return out.all.items;
}

/// Pieces of data one after the other, as both formats of PostScript have them.
fn index(out: *Bytes, pieces: []const []const u8, is_second: bool) !void {
    if (is_second) try out.int(u32, &.{@intCast(pieces.len)}) else try out.int(u16, &.{@intCast(pieces.len)});
    if (pieces.len == 0) return;
    try out.put("\x02");
    var at: u16 = 1;
    try out.int(u16, &.{at});
    for (pieces) |piece| {
        at += @intCast(piece.len);
        try out.int(u16, &.{at});
    }
    for (pieces) |piece| try out.put(piece);
}

/// A number of a description that takes five bytes whatever it is.
fn wide(out: *Bytes, number: usize) !void {
    try out.put("\x1D");
    try out.int(i32, &.{@intCast(number)});
}

pub const Cff = struct {
    letters: []const []const u8,
    global: []const []const u8 = &.{},
    local: []const []const u8 = &.{},
    /// The names of the letters after the first, by their numbers.
    names: []const u16 = &.{},
    /// "0.001 0 0 0.001 0 0" as the font has it: nibbles, for a font whose letters have other units.
    matrix: []const u8 = "",
};

/// `CFF `.
pub fn cff(arena: Allocator, font: *const Cff) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    // Twice: the places are known when all of it has been written once.
    var places: [4]usize = @splat(0);
    for (0..2) |_| {
        out.all.clearRetainingCapacity();
        try out.put("\x01\x00\x04\x02");
        try index(&out, &.{"Made"}, false);
        var top: Bytes = .{ .arena = arena };
        try top.put(font.matrix);
        try wide(&top, places[0]);
        try top.put("\x11");
        try wide(&top, places[1]);
        try wide(&top, places[2]);
        try top.put("\x12");
        if (font.names.len != 0) {
            try wide(&top, places[3]);
            try top.put("\x0F");
        }
        try index(&out, &.{top.all.items}, false);
        try index(&out, &.{}, false);
        try index(&out, font.global, false);
        places[0] = out.all.items.len;
        try index(&out, font.letters, false);
        places[2] = out.all.items.len;
        // The parts that letters share begin behind the description that says so, which is six bytes long.
        if (font.local.len != 0) {
            try wide(&out, 6);
            try out.put("\x13");
        }
        places[1] = out.all.items.len - places[2];
        if (font.local.len != 0) try index(&out, font.local, false);
        places[3] = out.all.items.len;
        if (font.names.len != 0) {
            try out.put("\x00");
            try out.int(u16, font.names);
        }
    }
    return out.all.items;
}

/// `CFF2` with one region of one axis, which counts whole at its end.
pub fn cff2(arena: Allocator, letters: []const []const u8) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    var places: [4]usize = @splat(0);
    for (0..2) |_| {
        out.all.clearRetainingCapacity();
        var top: Bytes = .{ .arena = arena };
        try wide(&top, places[0]);
        try top.put("\x11");
        try wide(&top, places[1]);
        try top.put("\x0C\x24");
        try wide(&top, places[2]);
        try top.put("\x18");
        try out.put("\x02\x00\x05");
        try out.int(u16, &.{@intCast(top.all.items.len)});
        try out.put(top.all.items);
        try index(&out, &.{}, true);
        places[0] = out.all.items.len;
        try index(&out, letters, true);
        places[1] = out.all.items.len;
        // One part, whose own description is empty.
        try index(&out, &.{"\x8B\x8B\x12"}, true);
        places[2] = out.all.items.len;
        const rows = try store(arena, &.{});
        try out.int(u16, &.{@intCast(rows.len)});
        try out.put(rows);
    }
    return out.all.items;
}

/// Rows of numbers that the end of the one axis adds: an item variation store.
pub fn store(arena: Allocator, rows: []const i16) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{1});
    try out.int(u32, &.{12});
    try out.int(u16, &.{1});
    try out.int(u32, &.{22});
    try out.int(u16, &.{ 1, 1, 0, 16384, 16384 });
    try out.int(u16, &.{ @intCast(rows.len), 1, 1, 0 });
    try out.int(i16, rows);
    return out.all.items;
}

/// `fvar` with `wght` from 100 over 400 to 900.
pub fn axes(arena: Allocator) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 1, 0, 16, 2, 1, 20, 0, 0 });
    try out.put("wght");
    try out.int(i32, &.{ 100 << 16, 400 << 16, 900 << 16 });
    try out.int(u16, &.{ 0, 256 });
    return out.all.items;
}

/// `gvar` for the sample font: at the end of the axis the block (letter 1) is 100 wider and its lower right corner alone goes 40 down too, and the triangle in the letter
/// that is made of two (letter 4) goes 32 to the left.
pub fn gvar(arena: Allocator) ![]const u8 {
    var block: Bytes = .{ .arena = arena };
    // One region, with its own points: the first, the last and the second of the four that are no points of the outline.
    try block.int(u16, &.{ 1, 10, 20, 0xA000, 16384 });
    try block.put("\x03\x02\x00\x03\x02" ++ "\x42");
    try block.int(i16, &.{ 0, 100, 100 });
    try block.put("\x02\x00\xD8\x00" ++ "\x00\x00\x00\x00");
    var two: Bytes = .{ .arena = arena };
    // All points: two parts and the four.
    try two.int(u16, &.{ 1, 10, 10, 0x8000, 16384 });
    try two.put("\x00\xE0" ++ "\x84" ++ "\x85" ++ "\x00\x00\x00\x00\x00\x00");
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 1, 0, 1, 0 });
    try out.int(u32, &.{34});
    try out.int(u16, &.{ 6, 0 });
    try out.int(u32, &.{34});
    const first: u16 = @intCast(block.all.items.len / 2);
    const second: u16 = @intCast(two.all.items.len / 2);
    try out.int(u16, &.{ 0, 0, first, first, first, first + second, first + second });
    try out.put(block.all.items);
    try out.put(two.all.items);
    return out.all.items;
}

/// Letter `i + 1` of `emoji` for each of these, 1024 units wide and 8 more for each letter before it, of 2048 to the em.
pub const emoji_characters = [_]u21{ '1', 0x200D, 0x20E3, 0x2764, 0x1F1E9, 0x1F1EA, 0x1F3FD, 0x1F44D, 0x1F468, 0x1F469 };
/// And behind those the ones for several.
pub const emoji_joined = [_][]const u16{ &.{ 9, 2, 10 }, &.{ 8, 7 }, &.{ 5, 6 }, &.{ 1, 3 }, &.{ 10, 2, 9, 2, 8 } };

/// A font of emoji: one letter for a man and a woman, a thumb with a skin tone, a flag, a digit with a frame around it, and a woman, a man and a thumb, by `ccmp`. `tables` have its colours.
pub fn emoji(arena: Allocator, tables: []const Table) ![]const u8 {
    var gsub: Bytes = .{ .arena = arena };
    // The one script, with no language of its own; the one feature; the one lookup.
    try gsub.int(u16, &.{ 1, 0, 10, 30, 44 });
    try gsub.int(u16, &.{1});
    try gsub.put("DFLT");
    try gsub.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, 1, 0 });
    try gsub.int(u16, &.{1});
    try gsub.put("ccmp");
    try gsub.int(u16, &.{ 8, 0, 1, 0 });
    try gsub.int(u16, &.{ 1, 4, 4, 0, 1, 8 });
    // Each first letter, in the order of their numbers, has one that begins with it.
    const order = [_]usize{ 3, 2, 1, 0, 4 };
    invariant.assert(order.len == emoji_joined.len, @src());
    const start: u16 = 6 + 2 * order.len;
    try gsub.int(u16, &.{ 1, start, order.len });
    var at: u16 = start + 4 + 2 * order.len;
    for (order) |i| {
        try gsub.int(u16, &.{at});
        at += 4 + 4 + 2 * @as(u16, @intCast(emoji_joined[i].len - 1));
    }
    try gsub.int(u16, &.{ 1, order.len });
    for (order) |i| try gsub.int(u16, &.{emoji_joined[i][0]});
    for (order) |i| {
        try gsub.int(u16, &.{ 1, 4, @intCast(1 + emoji_characters.len + i), @intCast(emoji_joined[i].len) });
        try gsub.int(u16, emoji_joined[i][1..]);
    }
    var widths: [1 + emoji_characters.len + emoji_joined.len]u16 = undefined;
    for (&widths, 0..) |*own, i| own.* = @intCast(1024 + 8 * i);
    return lettersOf(arena, &emoji_characters, &widths, try std.mem.concat(arena, Table, &.{ &.{.{ "GSUB", gsub.all.items }}, tables }));
}

/// A font of a man and a woman, who are two halves of a picture where a joiner is between them, as the couples of macOS's own font are: `morx` says which two, and `GPOS` that the right one stands on
/// the left one, 100 of 2048 units further. The letters are 1 a joiner, 2 the man, 3 the woman, 4 the left half and 5 the right half.
pub fn couple(arena: Allocator) ![]const u8 {
    var halves: Bytes = .{ .arena = arena };
    try halves.int(u16, &.{ 6, 4, 3, 8, 1, 4, 1, 0xFFFF, 2, 5, 3, 4 });
    var place: Bytes = .{ .arena = arena };
    try place.int(u16, &.{ 4, 0, 1, 8 });
    // The mark, the letter, one kind of points, and where that is on the one and on the other.
    try place.int(u16, &.{ 1, 12, 18, 1, 24, 36, 1, 1, 5, 1, 1, 4 });
    try place.int(u16, &.{ 1, 0, 6, 1, 10, 0 });
    try place.int(u16, &.{ 1, 4, 1, 110, 0 });
    return lettersOf(arena, &.{ 0x200D, 0x1F468, 0x1F469 }, &.{ 0, 0, 1000, 1100, 1200, 1300 }, try std.mem.concat(arena, Table, &.{ &.{
        .{ "morx", try machines(arena, &.{.{ 4, halves.all.items }}) },
        .{ "GPOS", try rulesFor(arena, "DFLT", &.{"mark"}, &.{place.all.items}) },
    }, &try layers(arena) }));
}

/// A font that has two ideographs (U+4E00 and U+6F22), whose family has `name` in ASCII, and which says by `OS/2` that it is for the countries of `pages` (ulCodePageRange1).
pub fn han(arena: Allocator, name: []const u8, pages: u32) ![]const u8 {
    var os2: Bytes = .{ .arena = arena };
    try os2.int(u16, &.{ 1, 0, 400 });
    try os2.int(u8, &(@as([72]u8, @splat(0))));
    try os2.int(u32, &.{ pages, 0 });
    var names: Bytes = .{ .arena = arena };
    // Of Windows, in the English of the United States: name 1, "Font Family name".
    try names.int(u16, &.{ 0, 1, 18, 3, 1, 0x409, 1, @intCast(2 * name.len), 0 });
    for (name) |letter| try names.int(u16, &.{letter});
    return lettersOf(arena, &.{ 0x4E00, 0x6F22 }, &.{ 0, 2048, 2048 }, &.{ .{ "OS/2", os2.all.items }, .{ "name", names.all.items } });
}

/// A font of 2048 to the em: letter `i + 1` is that of `characters[i]`, which go up, and `widths` say how wide each letter is, from letter 0 on.
fn lettersOf(arena: Allocator, characters: []const u21, widths: []const u16, tables: []const Table) ![]const u8 {
    var cmap: Bytes = .{ .arena = arena };
    try cmap.int(u16, &.{ 0, 1, 3, 10 });
    try cmap.int(u32, &.{12});
    try cmap.int(u16, &.{ 12, 0 });
    try cmap.int(u32, &.{ @intCast(16 + 12 * characters.len), 0, @intCast(characters.len) });
    for (characters, 1..) |character, glyph| try cmap.int(u32, &.{ character, character, @intCast(glyph) });
    var hmtx: Bytes = .{ .arena = arena };
    for (widths) |own| try hmtx.int(u16, &.{ own, 0 });
    const count: u16 = @intCast(widths.len);
    const base = list.samples.font.data;
    const face = @import("font.zig");
    const head = try arena.dupe(u8, try face.tableOf(base, 0, "head"));
    std.mem.writeInt(u16, head[18..20], 2048, .big);
    const hhea = try arena.dupe(u8, try face.tableOf(base, 0, "hhea"));
    std.mem.writeInt(u16, hhea[34..36], count, .big);
    const maxp = try arena.dupe(u8, try face.tableOf(base, 0, "maxp"));
    std.mem.writeInt(u16, maxp[4..6], count, .big);
    return with(arena, try std.mem.concat(arena, Table, &.{ &.{ .{ "cmap", cmap.all.items }, .{ "hmtx", hmtx.all.items }, .{ "head", head }, .{ "hhea", hhea }, .{ "maxp", maxp } }, tables }));
}

/// The letters of `hindi`: a KA, a TA, an RA, a SSA, the sign of an I, that of an E, the halant and a circle of dots; and behind those a KA without its stem, the hook of an R and a KSSA.
pub const Hindi = enum(u16) {
    none,
    ka,
    ta,
    ra,
    ssa,
    i,
    e,
    halant,
    circle,
    half_ka,
    hook,
    kssa,

    pub const characters = [_]u21{ 0x915, 0x924, 0x930, 0x937, 0x93F, 0x947, 0x94D, 0x25CC };
    /// Of 2048; no two sums of them are the same.
    pub const widths = [_]u16{ 1, 2, 4, 8, 16, 32, 0, 0, 64, 128, 0, 256 };
};

/// A font for a little Hindi: KA and TA and SSA have a point for what stands over them, 100 to the right and 700 up and 10 more of each for the next letter, and the E and the hook the one that lies on it, 5 to
/// the right and 7 up.
pub fn hindi(arena: Allocator) ![]const u8 {
    const Rule = struct { *const [4]u8, []const u16, Hindi };
    const all = [_]Rule{
        .{ "akhn", &.{ 1, 7, 4 }, .kssa },
        .{ "half", &.{ 1, 7 }, .half_ka },
        .{ "rphf", &.{ 3, 7 }, .hook },
    };
    var tags: [all.len]*const [4]u8 = undefined;
    var lookups: [all.len][]const u8 = undefined;
    for (all, &tags, &lookups) |rule, *tag, *lookup| {
        var own: Bytes = .{ .arena = arena };
        const count: u16 = @intCast(rule[1].len);
        try own.int(u16, &.{ 4, 0, 1, 8, 1, 14 + 2 * count, 1, 8, 1, 4, @backingInt(rule[2]), count });
        try own.int(u16, rule[1][1..]);
        try own.int(u16, &.{ 1, 1, rule[1][0] });
        tag.*, lookup.* = .{ rule[0], own.all.items };
    }
    var place: Bytes = .{ .arena = arena };
    try place.int(u16, &.{ 4, 0, 1, 8 });
    // The marks and the letters that have a point, one kind of points, and where those of the ones and of the others are.
    try place.int(u16, &.{ 1, 12, 20, 1, 30, 46, 1, 2, 6, 10, 1, 3, 1, 2, 4 });
    try place.int(u16, &.{ 2, 0, 10, 0, 10 });
    try place.int(i16, &.{ 1, 5, 7 });
    try place.int(u16, &.{ 3, 8, 14, 20 });
    try place.int(i16, &.{ 1, 100, 700, 1, 110, 710, 1, 120, 720 });
    var gdef: Bytes = .{ .arena = arena };
    // What each is: a letter, or a mark.
    try gdef.int(u16, &.{ 1, 0, 12, 0, 0, 0, 2, 4, 1, 5, 1, 6, 7, 3, 8, 9, 1, 10, 10, 3 });
    return lettersOf(arena, &Hindi.characters, &Hindi.widths, &.{
        .{ "GSUB", try rulesFor(arena, "dev2", &tags, &lookups) },
        .{ "GPOS", try rulesFor(arena, "dev2", &.{"abvm"}, &.{place.all.items}) },
        .{ "GDEF", gdef.all.items },
    });
}

/// The letters of `thai`: a NO, a PO, an AA, a short vowel's mark, a tone, the ring that the sign of an AM begins with; and behind those the ring with the tone on it.
pub const Thai = enum(u16) {
    none,
    no,
    po,
    aa,
    short,
    tone,
    ring,
    ring_and_tone,

    pub const characters = [_]u21{ 0xE19, 0xE1B, 0xE32, 0xE47, 0xE48, 0xE4D };
    /// Of 2048. (A mark is as wide as one that stands alone, as in many a font.)
    pub const widths = [_]u16{ 1, 2, 4, 8, 16, 32, 64, 128 };
};

/// A font for a little Thai, whose ring takes the tone behind it on itself.
pub fn thai(arena: Allocator) ![]const u8 {
    var own: Bytes = .{ .arena = arena };
    try own.int(u16, &.{ 4, 0, 1, 8, 1, 18, 1, 8, 1, 4, @backingInt(Thai.ring_and_tone), 2, @backingInt(Thai.tone), 1, 1, @backingInt(Thai.ring) });
    var gdef: Bytes = .{ .arena = arena };
    try gdef.int(u16, &.{ 1, 0, 12, 0, 0, 0, 2, 2, 1, 3, 1, 4, 7, 3 });
    return lettersOf(arena, &Thai.characters, &Thai.widths, &.{ .{ "GSUB", try rulesFor(arena, "thai", &.{"ccmp"}, &.{own.all.items}) }, .{ "GDEF", gdef.all.items } });
}

/// `GSUB` or `GPOS` with one script, which has a feature of each name with one of `lookups`.
fn rulesFor(arena: Allocator, script: *const [4]u8, tags: []const *const [4]u8, lookups: []const []const u8) ![]const u8 {
    const count: u16 = @intCast(tags.len);
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 1, 0, 10, 28 + 2 * count, 30 + 14 * count, 1 });
    try out.put(script);
    try out.int(u16, &.{ 8, 4, 0, 0, 0xFFFF, count });
    for (0..count) |i| try out.int(u16, &.{@intCast(i)});
    try out.int(u16, &.{count});
    for (tags, 0..) |tag, i| {
        try out.put(tag);
        try out.int(u16, &.{@intCast(2 + 6 * count + 6 * i)});
    }
    for (0..count) |i| try out.int(u16, &.{ 0, 1, @intCast(i) });
    try out.int(u16, &.{count});
    var at: u16 = 2 + 2 * count;
    for (lookups) |lookup| {
        try out.int(u16, &.{at});
        at += @intCast(lookup.len);
    }
    for (lookups) |lookup| try out.put(lookup);
    return out.all.items;
}

/// The least that says of itself that it is a PNG so large.
pub fn png(arena: Allocator, width: u32, height: u32) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    try out.put("\x89PNG\r\n\x1a\n\x00\x00\x00\x0DIHDR");
    try out.int(u32, &.{ width, height });
    return out.all.items;
}

/// `CBLC` and `CBDT` with letters 1 to 3, one strike of 100 px to the em, their places by index format `places` (1 to 5): letter n is a picture `n * 10` px wide and 80 high, 3 px to the right and
/// 70 px above the baseline; the formats that say one size for all have 10 px for each.
pub fn bitmaps(arena: Allocator, places: u16) ![2]Table {
    const is_even = places == 2 or places == 5;
    var data: Bytes = .{ .arena = arena };
    try data.int(u16, &.{ 3, 0 });
    var starts: [4]u32 = undefined;
    for (starts[0..3], 1..) |*start, n| {
        start.* = @intCast(data.all.items.len - 4);
        const width: u8 = if (is_even) 10 else @intCast(10 * n);
        if (!is_even) try data.put(&.{ 80, width, 3, 70, 100 });
        const file = try png(arena, width, 80);
        try data.int(u32, &.{@intCast(file.len)});
        try data.put(file);
    }
    starts[3] = @intCast(data.all.items.len - 4);
    var index_: Bytes = .{ .arena = arena };
    try index_.int(u16, &.{ places, if (is_even) 19 else 17 });
    try index_.int(u32, &.{4});
    switch (places) {
        1 => try index_.int(u32, &starts),
        3 => for (starts) |start| try index_.int(u16, &.{@intCast(start)}),
        4 => {
            try index_.int(u32, &.{3});
            for (starts, 1..) |start, n| try index_.int(u16, &.{ @intCast(n), @intCast(start) });
        },
        else => {
            try index_.int(u32, &.{starts[1]});
            try index_.put(&.{ 80, 10, 3, 70, 100, 0, 0, 0 });
            if (places == 5) {
                try index_.int(u32, &.{3});
                try index_.int(u16, &.{ 1, 2, 3 });
            }
        },
    }
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 3, 0 });
    try out.int(u32, &.{ 1, 56, @intCast(8 + index_.all.items.len), 1, 0 });
    try out.all.appendNTimes(arena, 0, 24);
    try out.int(u16, &.{ 1, 3 });
    try out.put(&.{ 100, 100, 32, 1 });
    try out.int(u16, &.{ 1, 3 });
    try out.int(u32, &.{8});
    try out.put(index_.all.items);
    return .{ .{ "CBLC", out.all.items }, .{ "CBDT", data.all.items } };
}

/// `sbix` with strikes of 20, 40 and 160 px: letter 1 is a square as large as the em, a tenth of it below the baseline, letter 2 the same as letter 1, and others there are none.
pub fn strikes(arena: Allocator, count: u16) !Table {
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 1, 1 });
    const sizes = [_]u16{ 20, 40, 160 };
    try out.int(u32, &.{sizes.len});
    const each: u32 = 4 + 4 * (@as(u32, count) + 1) + 8 + 24 + 10;
    for (0..sizes.len) |i| try out.int(u32, &.{8 + 4 * @as(u32, sizes.len) + each * @as(u32, @intCast(i))});
    for (sizes) |size| {
        try out.int(u16, &.{ size, 72 });
        const first = 4 + 4 * (@as(u32, count) + 1);
        for (0..count + 1) |glyph| try out.int(u32, &.{if (glyph <= 1) first else if (glyph == 2) first + 32 else first + 42});
        try out.int(i16, &.{ 0, -@as(i16, @intCast(size / 10)) });
        try out.put("png ");
        try out.put(try png(arena, size, size));
        try out.int(i16, &.{ 0, 0 });
        try out.put("dupe");
        try out.int(u16, &.{1});
    }
    return .{ "sbix", out.all.items };
}

/// `COLR` with letter 8 of letter 1 in colour 1 and letter 2 in the text's, and `CPAL` with two palettes, the second for a dark ground: red and half of green, and blue and white.
pub fn layers(arena: Allocator) ![2]Table {
    var colr: Bytes = .{ .arena = arena };
    try colr.int(u16, &.{ 0, 1 });
    try colr.int(u32, &.{ 14, 20 });
    try colr.int(u16, &.{ 2, 8, 0, 2, 1, 1, 2, 0xFFFF });
    var cpal: Bytes = .{ .arena = arena };
    try cpal.int(u16, &.{ 1, 2, 2, 4 });
    try cpal.int(u32, &.{28});
    try cpal.int(u16, &.{ 0, 2 });
    try cpal.int(u32, &.{ 44, 0, 0 });
    try cpal.put(&.{ 0, 0, 255, 255, 0, 255, 0, 128, 255, 0, 0, 255, 255, 255, 255, 255 });
    try cpal.int(u32, &.{ 0, 2 });
    return .{ .{ "COLR", colr.all.items }, .{ "CPAL", cpal.all.items } };
}

/// `morx`: letters 5 and 6 are letter 13, and letter 4 is taken away.
pub fn machine(arena: Allocator) ![]const u8 {
    var plain: Bytes = .{ .arena = arena };
    // A lookup table of single letters.
    try plain.int(u16, &.{ 6, 4, 1, 4, 0, 0, 4, 0xFFFF });
    var own: Bytes = .{ .arena = arena };
    // Six classes: the four that are none of a letter's own, letter 5, letter 6; three states, the last of them behind letter 5.
    const classes = 28;
    const states = classes + 10;
    const entries = states + 2 * 3 * 6;
    const actions = entries + 4 * 6;
    const components = actions + 8;
    try own.int(u32, &.{ 6, classes, states, entries, actions, components, components + 14 });
    try own.int(u16, &.{ 8, 5, 2, 4, 5 });
    // Which entry each class has in each state: 1 takes letter 5, 3 takes letter 6 behind it, and what is taken away is passed over by 2.
    try own.int(u16, &.{ 0, 0, 0, 0, 1, 0 });
    try own.int(u16, &.{ 0, 0, 0, 0, 1, 0 });
    try own.int(u16, &.{ 0, 0, 2, 0, 1, 3 });
    try own.int(u16, &.{ 0, 0, 0, 2, 0x8000, 0, 2, 0, 0, 0, 0xA000, 0 });
    // From the last one back: letter 6 has number 1, and letter 5 is where the one for both stands.
    try own.int(u32, &.{ 0, 0x80000000 });
    try own.int(u16, &.{ 0, 0, 0, 0, 0, 0, 1 });
    try own.int(u16, &.{ 0, 13 });
    return machines(arena, &.{ .{ 4, plain.all.items }, .{ 2, own.all.items } });
}

/// `morx` of `parts`, each its coverage and flags and what is behind them.
fn machines(arena: Allocator, parts: []const struct { u32, []const u8 }) ![]const u8 {
    var out: Bytes = .{ .arena = arena };
    try out.int(u16, &.{ 3, 0 });
    try out.int(u32, &.{1});
    var length: u32 = 16;
    for (parts) |part| length += 12 + @as(u32, @intCast(part[1].len));
    try out.int(u32, &.{ 1, length, 0, @intCast(parts.len) });
    for (parts) |part| {
        try out.int(u32, &.{ @intCast(12 + part[1].len), part[0], 1 });
        try out.put(part[1]);
    }
    return out.all.items;
}

/// The letters of `joinedLetters` for characters.
pub const JoinedLetters = struct {
    pub fn glyphOf(_: @This(), character: u21) u16 {
        return switch (character) {
            0x628 => 20,
            0x644 => 30,
            0x627 => 40,
            else => 0,
        };
    }
};

/// `morx` of a font of Arabic. A beh, letter 20, is 21 where it is first, 22 in the middle and 23 where it is last; a lam, letter 30, is 31 to 33; an alef, letter 40, is 43 where something is joined to it, and
/// with a lam before it they are 50, or 51 where something is joined to the lam. `coverage` says which way the machines go.
pub fn joinedLetters(arena: Allocator, coverage: u32) ![]const u8 {
    var shapes: Bytes = .{ .arena = arena };
    const Lookup = []const u16;
    const classes: Lookup = &.{ 6, 4, 3, 8, 1, 4, 20, 4, 30, 4, 40, 5, 0xFFFF, 0xFFFF };
    const first: Lookup = &.{ 6, 4, 2, 8, 1, 0, 20, 21, 30, 31, 0xFFFF, 0xFFFF };
    const last: Lookup = &.{ 6, 4, 3, 8, 1, 4, 20, 23, 30, 33, 40, 43, 0xFFFF, 0xFFFF };
    const middle: Lookup = &.{ 6, 4, 2, 8, 1, 0, 23, 22, 33, 32, 0xFFFF, 0xFFFF };
    // Classes 4 and 5: what joins both sides, and what joins what is before it alone. States 2 and 3: behind a letter of class 4 by itself, and behind one that is joined.
    const states: Lookup = &.{ 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 2, 3, 0, 0, 0, 0, 4, 5 };
    const none = 0xFFFF;
    const entries: Lookup = &.{ 0, 0, none, none, 2, 0x8000, none, none, 3, 0x8000, 0, 1, 0, 0, 0, 1, 3, 0x8000, 2, 1, 0, 0, 2, 1 };
    const at: u32 = @intCast(20 + 2 * (classes.len + states.len + entries.len));
    try shapes.int(u32, &.{ 6, 20, @intCast(20 + 2 * classes.len), @intCast(20 + 2 * (classes.len + states.len)), at });
    for ([_]Lookup{ classes, states, entries }) |part| try shapes.int(u16, part);
    try shapes.int(u32, &.{ 12, @intCast(12 + 2 * first.len), @intCast(12 + 2 * (first.len + last.len)) });
    for ([_]Lookup{ first, last, middle }) |part| try shapes.int(u16, part);
    var both: Bytes = .{ .arena = arena };
    const kinds: Lookup = &.{ 6, 4, 3, 8, 1, 4, 31, 4, 32, 4, 43, 5, 0xFFFF, 0xFFFF };
    const start: u32 = @intCast(28 + 2 * kinds.len);
    try both.int(u32, &.{ 6, 28, start, start + 36, start + 54, start + 62, start + 68 });
    try both.int(u16, kinds);
    try both.int(u16, &.{ 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 2 });
    try both.int(u16, &.{ 0, 0, 0, 2, 0x8000, 0, 0, 0xA000, 0 });
    // From the last one back: the alef's number is the first of them, and that of a lam the one behind it or the next.
    try both.int(u32, &.{ @as(u30, @bitCast(@as(i30, -43))), 0x80000000 | @as(u32, @as(u30, @bitCast(@as(i30, -30)))) });
    try both.int(u16, &.{ 0, 0, 1 });
    try both.int(u16, &.{ 50, 51 });
    return machines(arena, &.{ .{ coverage | 1, shapes.all.items }, .{ coverage | 2, both.all.items } });
}

/// `COLR` of version 1 and `CPAL`, for letters 8 to 11: 8 is letter 1 in a gradient from the left to the right of it, the first stop of colour 0 and the last one of colour 1, and on that letter 2 in colour 0,
/// half of it, turned by 90 degrees against the clock and 100 units further to the right; 9 is letter 1 all in a radial gradient, seen where letter 8 is; 10 is letter 1 in a gradient around its middle, cut off at
/// the box from 0, -100 to 500, 700; 11 is itself, again and again.
pub fn painted(arena: Allocator) ![2]Table {
    const Node = struct {
        arena: Allocator,

        /// `head`, whose bytes at `at` say where `child` is: right behind it.
        fn over(self: @This(), head: []const u8, at: usize, child: []const u8) ![]const u8 {
            const out = try std.mem.concat(self.arena, u8, &.{ head, child });
            std.mem.writeInt(u24, out[at..][0..3], @intCast(head.len), .big);
            return out;
        }

        fn of(self: @This(), format: u8, numbers: []const i16) ![]const u8 {
            var out: Bytes = .{ .arena = self.arena };
            try out.put(&.{format});
            // Where the child is, in each of those that have one.
            if (format >= 4 and format != 11) try out.put(&.{ 0, 0, 0 });
            try out.int(i16, numbers);
            return out.all.items;
        }

        /// Of two stops, 0 and 1 (or `last`).
        fn line(self: @This(), spread: u8, last: i16) ![]const u8 {
            var out: Bytes = .{ .arena = self.arena };
            try out.put(&.{ spread, 0, 2 });
            try out.int(i16, &.{ 0, 0, 0x4000, last, 1, 0x4000 });
            return out.all.items;
        }
    };
    const node: Node = .{ .arena = arena };
    const solid = try node.of(2, &.{ 0, 0x2000 });
    const layers_ = [_][]const u8{
        try node.over(try node.of(10, &.{1}), 1, try node.over(try node.of(4, &.{ 0, 0, 1000, 0, 0, 100 }), 1, try node.line(0, 0x4000))),
        try node.over(try node.of(14, &.{ 100, 0 }), 1, try node.over(try node.of(24, &.{0x2000}), 1, try node.over(try node.of(10, &.{2}), 1, solid))),
    };
    const source = try node.over(try node.of(10, &.{1}), 1, try node.over(try node.of(6, &.{ 500, 300, 0, 500, 300, 400 }), 1, try node.line(1, 0x2000)));
    // The mode is 5, `COMPOSITE_SRC_IN`: a place in 24 bits, the mode, and another place.
    var both: Bytes = .{ .arena = arena };
    try both.put(&.{ 32, 0, 0, 8, 5 });
    try both.int(u24, &.{@intCast(8 + source.len)});
    try both.put(source);
    try both.put(&.{ 11, 0, 8 });
    const letters = [_][]const u8{
        &.{ 1, 2, 0, 0, 0, 0 },
        both.all.items,
        try node.over(try node.of(10, &.{1}), 1, try node.over(try node.of(8, &.{ 500, 300, -0x4000, 0x4000 }), 1, try node.line(0, 0x4000))),
        &.{ 11, 0, 11 },
    };
    var base: Bytes = .{ .arena = arena };
    try base.int(u32, &.{letters.len});
    var at: u32 = 4 + 6 * letters.len;
    for (letters, 8..) |letter, glyph| {
        try base.int(u16, &.{@intCast(glyph)});
        try base.int(u32, &.{at});
        at += @intCast(letter.len);
    }
    for (letters) |letter| try base.put(letter);
    var drawn: Bytes = .{ .arena = arena };
    try drawn.int(u32, &.{ layers_.len, 12, @intCast(12 + layers_[0].len) });
    for (layers_) |layer| try drawn.put(layer);
    var clips: Bytes = .{ .arena = arena };
    try clips.put(&.{1});
    try clips.int(u32, &.{1});
    try clips.int(u16, &.{ 10, 10 });
    try clips.int(u24, &.{12});
    try clips.put(&.{1});
    try clips.int(i16, &.{ 0, -100, 500, 700 });
    var colr: Bytes = .{ .arena = arena };
    try colr.int(u16, &.{ 1, 0 });
    try colr.int(u32, &.{ 0, 0 });
    try colr.int(u16, &.{0});
    const start: u32 = 34;
    try colr.int(u32, &.{ start, @intCast(start + base.all.items.len), @intCast(start + base.all.items.len + drawn.all.items.len), 0, 0 });
    for ([_][]const u8{ base.all.items, drawn.all.items, clips.all.items }) |part| try colr.put(part);
    return .{ .{ "COLR", colr.all.items }, (try layers(arena))[1] };
}

//! Makes the fonts that Crane draws with where a page has none of its own (src/picture/glyphs/faces, GitHub #717): of each of fourteen released files the outlines
//! and the widths of the characters that the layout has widths of, and nothing else - no hints, no kerning, no other characters - under a name of its own, as
//! both licences ask of who changes a font. The layout measures with the same files (font_advances.zig), so a letter is as wide as its room.
//!
//! Put the files that `inputs` names into one directory - Debian's and Ubuntu's fonts-liberation 2.1.5 and fonts-dejavu-core 2.37 have them - and run
//!
//!   zig build picture-faces -j2 -- <font directory> src/picture/glyphs/faces
//!
//! It downloads nothing, takes no file whose sum is another, and looks at every letter that it made beside the one it was made of before it writes a file.

const std = @import("std");
const glyphs = @import("glyphs");
const font_advances = @import("font_advances");
const Allocator = std.mem.Allocator;

const Licence = enum { ofl, vera };
const Input = struct { face: glyphs.builtin.Face, file: []const u8, sha256: *const [64]u8, family: []const u8, style: []const u8 = "Regular", licence: Licence };

const inputs = [_]Input{
    .{ .face = .serif, .file = "LiberationSerif-Regular.ttf", .sha256 = "350f4ffd773cae53560c63dca3d89a5070595614fde12f772bf43feb63d81064", .family = "Crane Serif", .licence = .ofl },
    .{ .face = .serif_bold, .file = "LiberationSerif-Bold.ttf", .sha256 = "bb033fae52dcbf67a55494a08829aaa788324624d72a195af7f93da3061c928f", .family = "Crane Serif", .style = "Bold", .licence = .ofl },
    .{ .face = .serif_italic, .file = "LiberationSerif-Italic.ttf", .sha256 = "c1882fbb05e78537b9c39dad3c07c4f231c987a3747b20c8745737aed50cd488", .family = "Crane Serif", .style = "Italic", .licence = .ofl },
    .{ .face = .serif_bold_italic, .file = "LiberationSerif-BoldItalic.ttf", .sha256 = "10ec0fa22bc6f12a239d600c051752884d155997aafd19ebc24c4f4a8d2b98d0", .family = "Crane Serif", .style = "Bold Italic", .licence = .ofl },
    .{ .face = .sans, .file = "LiberationSans-Regular.ttf", .sha256 = "075e71be4c58beda172ecb574a799308f04c3d054c6a5b7434954d3b0f1b28d8", .family = "Crane Sans", .licence = .ofl },
    .{ .face = .sans_bold, .file = "LiberationSans-Bold.ttf", .sha256 = "b72c65e551d653b54217ffad0d1454ce0657e4e8d4a28bcc79e0acd2598f4bf3", .family = "Crane Sans", .style = "Bold", .licence = .ofl },
    .{ .face = .sans_italic, .file = "LiberationSans-Italic.ttf", .sha256 = "4ccb79043bd3a6d131b5a53901abb21261b1417f6052b38a9fa9716a4e5a3d81", .family = "Crane Sans", .style = "Italic", .licence = .ofl },
    .{ .face = .sans_bold_italic, .file = "LiberationSans-BoldItalic.ttf", .sha256 = "64263238517af60213cdb469165fc7e9acd0c09c35f4155f924a379f97125a57", .family = "Crane Sans", .style = "Bold Italic", .licence = .ofl },
    .{ .face = .mono, .file = "LiberationMono-Regular.ttf", .sha256 = "d18235f1e874771f4eaec3ddd6ddb4db849d334bdc6930c5c2185d9344834e62", .family = "Crane Mono", .licence = .ofl },
    .{ .face = .dejavu_serif, .file = "DejaVuSerif.ttf", .sha256 = "a52c2a69dfc93d0b511b98c1019a57eb3d6a62d328bdf1387f00851b02e3a315", .family = "Crane DejaVu Serif", .licence = .vera },
    .{ .face = .dejavu_serif_bold, .file = "DejaVuSerif-Bold.ttf", .sha256 = "3f704f75238454f68a8202e5098cb0687887480dd63d3dc20b34bdbdfa9d9f3f", .family = "Crane DejaVu Serif", .style = "Bold", .licence = .vera },
    .{ .face = .dejavu_sans, .file = "DejaVuSans.ttf", .sha256 = "b4c632e3cdf9acc7f28758fb5a323c8524d7fc6660d46904d9b6cbe2809c419c", .family = "Crane DejaVu Sans", .licence = .vera },
    .{ .face = .dejavu_sans_bold, .file = "DejaVuSans-Bold.ttf", .sha256 = "e1d733afbbfce842a1b43dced0c9885a76a4e67290dc7e690c4e9b76ebfc7d23", .family = "Crane DejaVu Sans", .style = "Bold", .licence = .vera },
    .{ .face = .dejavu_sans_mono, .file = "DejaVuSansMono.ttf", .sha256 = "a54dca07c76d6289e717e75e0a58c0128f6d7269ef3faf76417c9d7d3bba37ab", .family = "Crane DejaVu Sans Mono", .licence = .vera },
};

/// Unicode's blocks that the layout has widths of (font_advances.zig, text_metrics.zig), the marks that stand on letters, the two old ligatures and what stands
/// for a character that is none.
const characters = [_][2]u16{
    .{ 0x20, 0x7E },     .{ 0xA0, 0x24F },    .{ 0x250, 0x2FF },   .{ 0x300, 0x36F },   .{ 0x370, 0x52F },   .{ 0x530, 0x5FF },   .{ 0x10A0, 0x10FF }, .{ 0x1D00, 0x1DBF },
    .{ 0x1E00, 0x1FFF }, .{ 0x2000, 0x205F }, .{ 0x2070, 0x20BF }, .{ 0x2100, 0x23FF }, .{ 0x2460, 0x2469 }, .{ 0x2500, 0x28FF }, .{ 0xFB00, 0xFB04 }, .{ 0xFFFD, 0xFFFD },
};

/// Characters that look like another: where a font has no letter for the first one, that of the second stands for it (a hyphen where no line ends, the signs of
/// kelvin and ångström, spaces). A shaper finds these by Unicode's decompositions and by what a space is, and the layout counts them so.
const alike = [_][2]u16{
    .{ 0x2011, 0x2010 }, .{ 0x212A, 'K' }, .{ 0x212B, 0xC5 }, .{ 0x2000, ' ' }, .{ 0x2001, ' ' }, .{ 0x2002, ' ' }, .{ 0x2003, ' ' }, .{ 0x2004, ' ' }, .{ 0x2005, ' ' },
    .{ 0x2006, ' ' },    .{ 0x2008, ' ' }, .{ 0x2009, ' ' },  .{ 0x200A, ' ' }, .{ 0x202F, ' ' }, .{ 0x205F, ' ' },
};

fn letterOf(font: *const glyphs.Font, character: usize) u16 {
    const own = font.glyphOf(@intCast(character));
    if (own != 0) return own;
    for (alike) |pair| if (pair[0] == character) return font.glyphOf(pair[1]);
    return 0;
}

const Bytes = std.ArrayList(u8);

/// The font of `characters` of `source`, with the names of `input`.
fn make(allocator: Allocator, source: []const u8, input: *const Input) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const font: glyphs.Font = try .open(arena, source, 0, &.{});

    // The letters in the order of their characters, so that few numbers say which is whose; then those that others are made of.
    const none = std.math.maxInt(u16);
    const place = try arena.alloc(u16, font.glyph_count);
    @memset(place, none);
    var letters: std.ArrayList(u16) = .empty;
    try letters.append(arena, 0);
    place[0] = 0;
    var pairs: std.ArrayList([2]u16) = .empty;
    for (characters) |block| for (block[0]..@as(u32, block[1]) + 1) |character| {
        const letter = letterOf(&font, character);
        if (letter == 0) continue;
        if (place[letter] == none) {
            place[letter] = @intCast(letters.items.len);
            try letters.append(arena, letter);
        }
        try pairs.append(arena, .{ @intCast(character), place[letter] });
    };
    var glyf: Bytes = .empty;
    var starts: std.ArrayList(u32) = .empty;
    var i: usize = 0;
    while (i < letters.items.len) : (i += 1) {
        try starts.append(arena, @intCast(glyf.items.len));
        try addLetter(arena, try font.shapes.glyf.dataOf(letters.items[i]), &glyf, &letters, place);
        if (glyf.items.len % 2 != 0) try glyf.append(arena, 0);
    }
    try starts.append(arena, @intCast(glyf.items.len));

    const is_long = glyf.items.len > 2 * 0xFFFF;
    var loca: Bytes = .empty;
    for (starts.items) |start| if (is_long) try int(arena, &loca, u32, start) else try int(arena, &loca, u16, @intCast(start / 2));
    var hmtx: Bytes = .empty;
    for (letters.items) |letter| {
        const metrics = try font.metricsOf(letter);
        try int(arena, &hmtx, u16, metrics.advance);
        try int(arena, &hmtx, i16, metrics.bearing);
    }

    const head = try arena.dupe(u8, try font.table("head"));
    put(head, u32, 8, 0);
    // (Bits 2 to 4 are of hints: that they change widths, that sizes are whole.)
    put(head, u16, 16, std.mem.readInt(u16, head[16..18], .big) & ~@as(u16, 0x1C));
    put(head, i16, 50, @intFromBool(is_long));
    const hhea = try arena.dupe(u8, try font.table("hhea"));
    put(hhea, u16, 34, @intCast(letters.items.len));
    const maxp = try arena.dupe(u8, try font.table("maxp"));
    put(maxp, u16, 4, @intCast(letters.items.len));
    // One zone, and no storage, functions, stack or instructions.
    if (maxp.len >= 32) {
        put(maxp, u16, 14, 1);
        @memset(maxp[16..28], 0);
    }
    const post = try arena.dupe(u8, (try font.table("post"))[0..32]);
    put(post, u32, 0, 0x00030000);

    var tables: std.ArrayList(Table) = .empty;
    if (font.table("OS/2")) |bytes| {
        const os2 = try arena.dupe(u8, bytes);
        put(os2, u16, 64, pairs.items[0][0]);
        put(os2, u16, 66, pairs.items[pairs.items.len - 1][0]);
        try tables.append(arena, .{ "OS/2".*, os2 });
    } else |_| {}
    try tables.appendSlice(arena, &.{
        .{ "cmap".*, try characterMap(arena, pairs.items) },
        .{ "glyf".*, glyf.items },
        .{ "head".*, head },
        .{ "hhea".*, hhea },
        .{ "hmtx".*, hmtx.items },
        .{ "loca".*, loca.items },
        .{ "maxp".*, maxp },
        .{ "name".*, try names(arena, input) },
        .{ "post".*, post },
    });
    return file(allocator, tables.items);
}

/// The letter's data without its instructions. The letters that it is made of get their place in the new font.
fn addLetter(arena: Allocator, data: []const u8, out: *Bytes, letters: *std.ArrayList(u16), place: []u16) !void {
    if (data.len == 0) return;
    if (data.len < 10) return error.BadFont;
    const contours = std.mem.readInt(i16, data[0..2], .big);
    try out.appendSlice(arena, data[0..10]);
    if (contours >= 0) {
        const ends = 10 + 2 * @as(usize, @intCast(contours));
        if (data.len < ends + 2) return if (contours == 0) {} else error.BadFont;
        const hints = std.mem.readInt(u16, data[ends..][0..2], .big);
        try out.appendSlice(arena, data[10..ends]);
        try out.appendSlice(arena, &.{ 0, 0 });
        if (data.len < ends + 2 + hints) return error.BadFont;
        const points = if (contours == 0) 0 else @as(usize, std.mem.readInt(u16, data[ends - 2 ..][0..2], .big)) + 1;
        return out.appendSlice(arena, try pointsOf(data[ends + 2 + hints ..], points));
    }
    var at: usize = 10;
    while (true) {
        if (data.len < at + 4) return error.BadFont;
        const flags = std.mem.readInt(u16, data[at..][0..2], .big);
        const letter = std.mem.readInt(u16, data[at + 2 ..][0..2], .big);
        if (letter >= place.len) return error.BadFont;
        if (place[letter] == std.math.maxInt(u16)) {
            place[letter] = @intCast(letters.items.len);
            try letters.append(arena, letter);
        }
        const scale: usize = if (flags & 0x8 != 0) 2 else if (flags & 0x40 != 0) 4 else if (flags & 0x80 != 0) 8 else 0;
        const size = 4 + @as(usize, if (flags & 0x1 != 0) 4 else 2) + scale;
        if (data.len < at + size) return error.BadFont;
        // (0x100: instructions follow.)
        try int(arena, out, u16, flags & ~@as(u16, 0x100));
        try int(arena, out, u16, place[letter]);
        try out.appendSlice(arena, data[at + 4 .. at + size]);
        at += size;
        if (flags & 0x20 == 0) return;
    }
}

/// The flags and the numbers of `count` points, without what fills a letter up to a whole number of four bytes behind them.
fn pointsOf(data: []const u8, count: usize) ![]const u8 {
    var at: usize = 0;
    var size: usize = 0;
    var i: usize = 0;
    while (i < count) {
        if (at + 1 >= data.len) return error.BadFont;
        const flag = data[at];
        // (8: as many more of the same follow as the next byte says.)
        const times: usize = if (flag & 8 != 0) @as(usize, data[at + 1]) + 1 else 1;
        at += if (flag & 8 != 0) 2 else 1;
        i += times;
        // For each of the two numbers one byte, none for one that is as before, or two.
        for ([_][2]u8{ .{ 2, 16 }, .{ 4, 32 } }) |bits| size += times * @as(usize, if (flag & bits[0] != 0) 1 else if (flag & bits[1] != 0) 0 else 2);
    }
    return if (at + size > data.len) error.BadFont else data[0 .. at + size];
}

/// `cmap` with one subtable of format 4: runs of characters whose letters stand side by side as they do.
fn characterMap(arena: Allocator, pairs: []const [2]u16) ![]u8 {
    var ends: Bytes = .empty;
    var starts: Bytes = .empty;
    var deltas: Bytes = .empty;
    var i: usize = 0;
    while (i < pairs.len) {
        var last = i;
        while (last + 1 < pairs.len and pairs[last + 1][0] == pairs[last][0] + 1 and pairs[last + 1][1] == pairs[last][1] + 1) last += 1;
        try int(arena, &ends, u16, pairs[last][0]);
        try int(arena, &starts, u16, pairs[i][0]);
        try int(arena, &deltas, u16, pairs[i][1] -% pairs[i][0]);
        i = last + 1;
    }
    try int(arena, &ends, u16, 0xFFFF);
    try int(arena, &starts, u16, 0xFFFF);
    try int(arena, &deltas, u16, 1);
    const segments: u16 = @intCast(ends.items.len / 2);
    const power = std.math.log2_int(u16, segments);
    var out: Bytes = .empty;
    for ([_]u16{ 0, 1, 3, 1, 0, 12 }) |n| try int(arena, &out, u16, n);
    for ([_]u16{ 4, @intCast(16 + 8 * @as(usize, segments)), 0, 2 * segments, @as(u16, 2) << power, power, 2 * segments - (@as(u16, 2) << power) }) |n| try int(arena, &out, u16, n);
    try out.appendSlice(arena, ends.items);
    try int(arena, &out, u16, 0);
    try out.appendSlice(arena, starts.items);
    try out.appendSlice(arena, deltas.items);
    try out.appendNTimes(arena, 0, 2 * @as(usize, segments));
    return out.items;
}

/// `name`: what the font is called, whose it is, and under what licence, for Windows in English.
fn names(arena: Allocator, input: *const Input) ![]u8 {
    const full = if (std.mem.eql(u8, input.style, "Regular")) input.family else try std.fmt.allocPrint(arena, "{s} {s}", .{ input.family, input.style });
    const plain = try std.mem.replaceOwned(u8, arena, input.family, " ", "");
    const texts = [_]struct { u16, []const u8 }{
        .{ 0, switch (input.licence) {
            .ofl => "Digitized data copyright (c) 2010 Google Corporation. Copyright (c) 2012 Red Hat, Inc.",
            .vera => "Copyright (c) 2003 by Bitstream, Inc. All Rights Reserved. Copyright (c) 2006 by Tavmjong Bah. All Rights Reserved. DejaVu changes are in public domain.",
        } },
        .{ 1, input.family },
        .{ 2, input.style },
        .{ 3, full },
        .{ 4, full },
        .{ 5, try std.fmt.allocPrint(arena, "Made of {s}, without its hints and most of its characters", .{switch (input.licence) {
            .ofl => "a font of the release 2.1.5 of 2021",
            .vera => "a font of the release 2.37 of 2016",
        }}) },
        .{ 6, try std.fmt.allocPrint(arena, "{s}-{s}", .{ plain, try std.mem.replaceOwned(u8, arena, input.style, " ", "") }) },
        .{ 13, switch (input.licence) {
            .ofl => "This Font Software is licensed under the SIL Open Font License, Version 1.1.",
            .vera => "The licence of the fonts that this one is made of: those of Bitstream and of Tavmjong Bah.",
        } },
        .{ 14, switch (input.licence) {
            .ofl => "http://scripts.sil.org/OFL",
            .vera => "https://dejavu-fonts.github.io/License.html",
        } },
    };
    var out: Bytes = .empty;
    for ([_]u16{ 0, texts.len, 6 + 12 * texts.len }) |n| try int(arena, &out, u16, n);
    var at: u16 = 0;
    for (texts) |text| {
        const size: u16 = @intCast(2 * text[1].len);
        for ([_]u16{ 3, 1, 0x409, text[0], size, at }) |n| try int(arena, &out, u16, n);
        at += size;
    }
    for (texts) |text| for (text[1]) |letter| try int(arena, &out, u16, letter);
    return out.items;
}

const Table = struct { [4]u8, []const u8 };

fn file(allocator: Allocator, tables: []const Table) ![]u8 {
    var out: Bytes = .empty;
    errdefer out.deinit(allocator);
    const power = std.math.log2_int(usize, tables.len);
    try int(allocator, &out, u32, 0x00010000);
    for ([_]usize{ tables.len, @as(usize, 16) << power, power, 16 * tables.len - (@as(usize, 16) << power) }) |n| try int(allocator, &out, u16, @intCast(n));
    var at = 12 + 16 * tables.len;
    var head: usize = 0;
    for (tables) |table| {
        if (std.mem.eql(u8, &table[0], "head")) head = at;
        try out.appendSlice(allocator, &table[0]);
        try int(allocator, &out, u32, sumOf(table[1]));
        try int(allocator, &out, u32, @intCast(at));
        try int(allocator, &out, u32, @intCast(table[1].len));
        at += std.mem.alignForward(usize, table[1].len, 4);
    }
    for (tables) |table| {
        try out.appendSlice(allocator, table[1]);
        try out.appendNTimes(allocator, 0, std.mem.alignForward(usize, table[1].len, 4) - table[1].len);
    }
    put(out.items, u32, head + 8, 0xB1B0AFBA -% sumOf(out.items));
    return out.toOwnedSlice(allocator);
}

fn sumOf(bytes: []const u8) u32 {
    var sum: u32 = 0;
    for (bytes, 0..) |byte, i| sum +%= @as(u32, byte) << @intCast(24 - 8 * (i % 4));
    return sum;
}

fn int(allocator: Allocator, out: *Bytes, comptime T: type, value: T) !void {
    std.mem.writeInt(T, try out.addManyAsArray(allocator, @divExact(@bitSizeOf(T), 8)), value, .big);
}

fn put(bytes: []u8, comptime T: type, at: usize, value: T) void {
    std.mem.writeInt(T, bytes[at..][0..@divExact(@bitSizeOf(T), 8)], value, .big);
}

/// Whether every character of `characters` has the outline and the width in `made` that it has in `source`: how many there are.
fn compare(allocator: Allocator, source: []const u8, made: []const u8) !usize {
    var fonts: [2]glyphs.Font = undefined;
    for (&fonts, [_][]const u8{ source, made }) |*font, data| font.* = try .open(allocator, data, 0, &.{});
    defer for (&fonts) |*font| font.deinit(allocator);
    var outlines: [2]glyphs.Outline = .{ .{}, .{} };
    defer for (&outlines) |*outline| outline.deinit(allocator);
    var count: usize = 0;
    for (characters) |block| for (block[0]..@as(u32, block[1]) + 1) |character| {
        var advances: [2]f32 = undefined;
        for (&fonts, &outlines, &advances) |*font, *outline, *advance| {
            const letter = letterOf(font, character);
            outline.clear();
            try font.outline(allocator, letter, font.units_per_em, .{}, outline);
            advance.* = font.advanceOf(letter);
        }
        if (advances[0] != advances[1] or !std.mem.eql(glyphs.Outline.Verb, outlines[0].verbs.items, outlines[1].verbs.items) or
            !std.mem.eql(u8, std.mem.sliceAsBytes(outlines[0].points.items), std.mem.sliceAsBytes(outlines[1].points.items))) return error.LetterIsAnother;
        if (fonts[1].glyphOf(@intCast(character)) != 0) count += 1;
    };
    return count;
}

fn packed_(allocator: Allocator, data: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window);
    try out.ensureUnusedCapacity(64);
    var compress: std.compress.flate.Compress = try .init(&out.writer, window, .gzip, .best);
    try compress.writer.writeAll(data);
    try compress.finish();
    return out.toOwnedSlice();
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const from = args.next() orelse return error.FontDirectoryRequired;
    const to = args.next() orelse return error.OutputDirectoryRequired;
    if (args.next() != null) return error.TooManyArguments;
    var all: [2]usize = .{ 0, 0 };
    for (&inputs) |*input| {
        const path = try std.fs.path.join(allocator, &.{ from, input.file });
        defer allocator.free(path);
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, allocator, .limited(8 * 1024 * 1024));
        defer allocator.free(source);
        var sum: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(source, &sum, .{});
        if (!std.mem.eql(u8, &std.fmt.bytesToHex(sum, .lower), input.sha256)) return error.FontIsAnother;
        const made = try make(allocator, source, input);
        defer allocator.free(made);
        const count = try compare(allocator, source, made);
        const small = try packed_(allocator, made);
        defer allocator.free(small);
        const name = try std.fmt.allocPrint(allocator, "{s}/{s}.ttf.gz", .{ to, @tagName(input.face) });
        defer allocator.free(name);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = name, .data = small });
        std.debug.print("{s}: {d} characters, {d} bytes of {d}, {d} packed\n", .{ @tagName(input.face), count, made.len, source.len, small.len });
        all[0] += made.len;
        all[1] += small.len;
    }
    std.debug.print("all: {d} bytes, {d} packed\n", .{ all[0], all[1] });
}

test "every face is made, once" {
    try std.testing.expectEqual(std.enums.values(glyphs.builtin.Face).len, inputs.len);
    for (inputs, 0..) |input, i| try std.testing.expectEqual(i, @backingInt(input.face));
}

test "the faces' letters are as wide as the layout has them, and who has none finds it in another" {
    const allocator = std.testing.allocator;
    const Face = glyphs.builtin.Face;
    const measured = .{
        .{ Face.serif, "liberation_serif" },         .{ Face.serif_bold, "liberation_serif_bold" }, .{ Face.serif_italic, "liberation_serif_italic" }, .{ Face.serif_bold_italic, "liberation_serif_bold_italic" }, .{ Face.sans_italic, "liberation_sans_italic" }, .{ Face.sans_bold_italic, "liberation_sans_bold_italic" }, .{ Face.sans, "liberation_sans" },
        .{ Face.sans_bold, "liberation_sans_bold" }, .{ Face.mono, "liberation_mono" },             .{ Face.dejavu_serif, "dejavu_serif" },            .{ Face.dejavu_serif_bold, "dejavu_serif_bold" },            .{ Face.dejavu_sans, "dejavu_sans" },            .{ Face.dejavu_sans_bold, "dejavu_sans_bold" },            .{ Face.dejavu_sans_mono, "dejavu_sans_mono" },
    };
    var data: [std.enums.values(Face).len][]u8 = @splat(&.{});
    defer for (data) |one| allocator.free(one);
    var fonts: std.EnumArray(Face, glyphs.Font) = .initUndefined();
    for (std.enums.values(Face), &data) |face, *own| {
        own.* = try glyphs.builtin.data(allocator, face);
        fonts.set(face, try .open(allocator, own.*, 0, &.{}));
    }
    const none: font_advances.Advances = .{};
    var same: usize = 0;
    inline for (measured) |pair| {
        const font = fonts.getPtr(pair[0]);
        for (characters) |block| for (block[0]..@as(u32, block[1]) + 1) |character| {
            const width = font_advances.of(&@field(font_advances, pair[1]), &none, @intCast(character)) orelse continue;
            const letter = font.glyphOf(@intCast(character));
            if (letter == 0) {
                try std.testing.expect(fonts.getPtr(.dejavu_sans).glyphOf(@intCast(character)) != 0 or fonts.getPtr(.serif).glyphOf(@intCast(character)) != 0);
                continue;
            }
            const is_space = for (alike) |two| {
                if (two[0] == character and two[1] == ' ') break true;
            } else false;
            if (!is_space) try std.testing.expectEqual(width, @as(u16, @intFromFloat(@round(font.advanceOf(letter) * 2048))));
            same += 1;
        };
    }
    try std.testing.expect(same > 31_000);
}

test "a font of the letters that are asked for has their outlines and widths, and others' that they are made of" {
    const allocator = std.testing.allocator;
    const made = try make(allocator, glyphs.sample, &inputs[1]);
    defer allocator.free(made);
    // A space, A, B, O and the letter that is made of two others; and twelve more spaces, for which the first one stands.
    try std.testing.expectEqual(17, try compare(allocator, glyphs.sample, made));
    var font: glyphs.Font = try .open(allocator, made, 0, &.{});
    defer font.deinit(allocator);
    try std.testing.expectEqual(6, font.glyph_count);
    try std.testing.expectEqual(1, font.glyphOf(' '));
    try std.testing.expectEqual(0, sumOf(made) -% 0xB1B0AFBA);
    try std.testing.expect(std.mem.indexOf(u8, try font.table("name"), "\x00C\x00r\x00a\x00n\x00e\x00 \x00S\x00e\x00r\x00i\x00f\x00 \x00B\x00o\x00l\x00d") != null);
    const small = try packed_(allocator, made);
    defer allocator.free(small);
    const again = try glyphs.builtin.unpacked(allocator, small);
    defer allocator.free(again);
    try std.testing.expectEqualSlices(u8, made, again);
}

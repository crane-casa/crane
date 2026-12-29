//! Generate what the glyphs of the layout's faces cover (src/platform/kit/html_layout/font_ink.zig): the rectangle around each outline, for the
//! letters up to U+00FF, which text_metrics.zig has the advances of, for the punctuation that prose is written with and for the euro sign
//! (GitHub #1442). A font says these numbers for each of its glyphs, in front of the outline, and no more than they is read.
//! Put the hash-pinned font files below into one directory - on Debian and Ubuntu the packages fonts-liberation 2.1.5 and fonts-dejavu-core 2.37
//! have them - then run:
//! zig build font-ink -j2 -- <font-directory> src/platform/kit/html_layout/font_ink.zig
//! The generator never downloads files. Normal tests use a font of three glyphs that is made there.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// The faces of text_metrics.zig, and the files that their advances were read from (font_advances.zig names them too).
const Input = struct { face: []const u8, name: []const u8, sha256: []const u8 };
const inputs = [_]Input{
    .{ .face = "liberation_serif", .name = "LiberationSerif-Regular.ttf", .sha256 = "350f4ffd773cae53560c63dca3d89a5070595614fde12f772bf43feb63d81064" },
    .{ .face = "liberation_serif_bold", .name = "LiberationSerif-Bold.ttf", .sha256 = "bb033fae52dcbf67a55494a08829aaa788324624d72a195af7f93da3061c928f" },
    .{ .face = "liberation_serif_italic", .name = "LiberationSerif-Italic.ttf", .sha256 = "c1882fbb05e78537b9c39dad3c07c4f231c987a3747b20c8745737aed50cd488" },
    .{ .face = "liberation_serif_bold_italic", .name = "LiberationSerif-BoldItalic.ttf", .sha256 = "10ec0fa22bc6f12a239d600c051752884d155997aafd19ebc24c4f4a8d2b98d0" },
    .{ .face = "liberation_sans", .name = "LiberationSans-Regular.ttf", .sha256 = "075e71be4c58beda172ecb574a799308f04c3d054c6a5b7434954d3b0f1b28d8" },
    .{ .face = "liberation_sans_bold", .name = "LiberationSans-Bold.ttf", .sha256 = "b72c65e551d653b54217ffad0d1454ce0657e4e8d4a28bcc79e0acd2598f4bf3" },
    .{ .face = "liberation_sans_italic", .name = "LiberationSans-Italic.ttf", .sha256 = "4ccb79043bd3a6d131b5a53901abb21261b1417f6052b38a9fa9716a4e5a3d81" },
    .{ .face = "liberation_sans_bold_italic", .name = "LiberationSans-BoldItalic.ttf", .sha256 = "64263238517af60213cdb469165fc7e9acd0c09c35f4155f924a379f97125a57" },
    .{ .face = "liberation_mono", .name = "LiberationMono-Regular.ttf", .sha256 = "d18235f1e874771f4eaec3ddd6ddb4db849d334bdc6930c5c2185d9344834e62" },
    .{ .face = "dejavu_serif", .name = "DejaVuSerif.ttf", .sha256 = "a52c2a69dfc93d0b511b98c1019a57eb3d6a62d328bdf1387f00851b02e3a315" },
    .{ .face = "dejavu_serif_bold", .name = "DejaVuSerif-Bold.ttf", .sha256 = "3f704f75238454f68a8202e5098cb0687887480dd63d3dc20b34bdbdfa9d9f3f" },
    .{ .face = "dejavu_sans", .name = "DejaVuSans.ttf", .sha256 = "b4c632e3cdf9acc7f28758fb5a323c8524d7fc6660d46904d9b6cbe2809c419c" },
    .{ .face = "dejavu_sans_bold", .name = "DejaVuSans-Bold.ttf", .sha256 = "e1d733afbbfce842a1b43dced0c9885a76a4e67290dc7e690c4e9b76ebfc7d23" },
    .{ .face = "dejavu_sans_mono", .name = "DejaVuSansMono.ttf", .sha256 = "a54dca07c76d6289e717e75e0a58c0128f6d7269ef3faf76417c9d7d3bba37ab" },
};

/// The characters that the tables have.
const blocks = [_]struct { name: []const u8, first: u21, last: u21 }{
    .{ .name = "latin", .first = 0x20, .last = 0xFF },
    .{ .name = "punctuation", .first = 0x2010, .last = 0x2027 },
    .{ .name = "euro", .first = 0x20AC, .last = 0x20AC },
};

/// The left, the lowest, the right and the highest edge of what a glyph covers, in units of the font, from its origin on the baseline to the
/// right and up. All 0 for one with no outline.
const Box = [4]i16;

/// A font file of TrueType outlines (OpenType 1.9.1, chapter "TrueType Outlines"), as far as its glyphs' boxes are in it.
const Font = struct {
    glyf: []const u8,
    loca: []const u8,
    hmtx: []const u8,
    /// A `cmap` subtable of format 4: Windows, Unicode BMP.
    characters: []const u8,
    /// The offsets of `loca` are of four bytes.
    long_offsets: bool,
    /// How many of the glyphs have an advance of their own in `hmtx`.
    metrics: u16,

    fn parse(bytes: []const u8) !Font {
        const head = try table(bytes, "head");
        if (try int(u16, head, 18) != 2048) return error.UnexpectedEm;
        return .{
            .glyf = try table(bytes, "glyf"),
            .loca = try table(bytes, "loca"),
            .hmtx = try table(bytes, "hmtx"),
            .characters = try charactersOf(try table(bytes, "cmap")),
            .long_offsets = try int(i16, head, 50) != 0,
            .metrics = try int(u16, try table(bytes, "hhea"), 34),
        };
    }

    fn table(bytes: []const u8, tag: *const [4]u8) ![]const u8 {
        for (0..try int(u16, bytes, 4)) |i| {
            const record = try from(bytes, 12 + 16 * i);
            if (record.len < 16) return error.EndOfFont;
            if (std.mem.eql(u8, record[0..4], tag)) return some(bytes, try int(u32, record, 8), try int(u32, record, 12));
        }
        return error.TableMissing;
    }

    fn charactersOf(cmap: []const u8) ![]const u8 {
        for (0..try int(u16, cmap, 2)) |i| {
            const record = try from(cmap, 4 + 8 * i);
            if (try int(u16, record, 0) != 3 or try int(u16, record, 2) != 1) continue;
            const subtable = try from(cmap, try int(u32, record, 4));
            if (try int(u16, subtable, 0) != 4) return error.UnexpectedFormat;
            return some(subtable, 0, try int(u16, subtable, 2));
        }
        return error.TableMissing;
    }

    /// The glyph of a character: 0, what a font has for a character that it does not have, for one of those.
    fn glyphOf(self: *const Font, character: u16) !u16 {
        const segments: usize = try int(u16, self.characters, 6);
        const ends = 14;
        const starts = ends + segments + 2;
        const deltas = starts + segments;
        const ranges = deltas + segments;
        var i: usize = 0;
        while (i < segments) : (i += 2) {
            if (try int(u16, self.characters, ends + i) < character) continue;
            const start = try int(u16, self.characters, starts + i);
            if (start > character) return 0;
            const delta = try int(u16, self.characters, deltas + i);
            const range = try int(u16, self.characters, ranges + i);
            if (range == 0) return character +% delta;
            const glyph = try int(u16, self.characters, ranges + i + range + 2 * @as(usize, character - start));
            return if (glyph == 0) 0 else glyph +% delta;
        }
        return 0;
    }

    fn boxOf(self: *const Font, glyph: u16) !Box {
        const first = try self.offsetOf(glyph);
        const last = try self.offsetOf(@as(usize, glyph) + 1);
        if (first == last) return @splat(0);
        const outline = try some(self.glyf, first, last - first);
        const left = try int(i16, outline, 2);
        // The outline is where `hmtx` has the glyph's left edge, wherever its own numbers begin: that is where a rasterizer sets it.
        const bearing = try self.bearingOf(glyph);
        return .{ bearing, try int(i16, outline, 4), bearing + (try int(i16, outline, 6) - left), try int(i16, outline, 8) };
    }

    fn offsetOf(self: *const Font, glyph: usize) !usize {
        return if (self.long_offsets) try int(u32, self.loca, 4 * glyph) else 2 * @as(usize, try int(u16, self.loca, 2 * glyph));
    }

    fn bearingOf(self: *const Font, glyph: u16) !i16 {
        return int(i16, self.hmtx, if (glyph < self.metrics) 4 * @as(usize, glyph) + 2 else 4 * @as(usize, self.metrics) + 2 * @as(usize, glyph - self.metrics));
    }
};

fn from(bytes: []const u8, at: usize) ![]const u8 {
    return if (at > bytes.len) error.EndOfFont else bytes[at..];
}

fn some(bytes: []const u8, at: usize, len: usize) ![]const u8 {
    const rest = try from(bytes, at);
    return if (len > rest.len) error.EndOfFont else rest[0..len];
}

fn int(comptime T: type, bytes: []const u8, at: usize) !T {
    return std.mem.readInt(T, (try some(bytes, at, @sizeOf(T)))[0..@sizeOf(T)], .big);
}

const header =
    \\//! What the glyphs of the faces of text_metrics.zig cover: the rectangle around each outline (GitHub #1442). Numbers, no font data, from the files
    \\//! that the advances are from: the Liberation fonts 2.1.5 (SIL Open Font License 1.1) and the DejaVu fonts 2.37 (the Bitstream Vera license).
    \\//! Regenerate: zig build font-ink -j2 -- <fonts> src/platform/kit/html_layout/font_ink.zig
    \\
;

const runtime_source =
    \\
    \\/// The left, the lowest, the right and the highest edge, in 1/2048 em, from the glyph's origin on the baseline to the right and up. All 0 where
    \\/// there is nothing to see.
    \\pub const Box = [4]i16;
    \\
    \\/// Those of a face: 0 in a character that it has no glyph for, as in a space.
    \\pub const Ink = struct {
    \\    /// U+0020 to U+00FF.
    \\    latin: [0x100 - 0x20]Box,
    \\    /// U+2010 to U+2027: dashes, quotation marks, daggers, bullets, the ellipsis.
    \\    punctuation: [0x2028 - 0x2010]Box,
    \\    euro: [1]Box,
    \\
    \\    /// Null for a character that no table has.
    \\    pub fn of(self: *const Ink, cp: u21) ?Box {
    \\        return switch (cp) {
    \\            0x20...0xFF => self.latin[cp - 0x20],
    \\            0x2010...0x2027 => self.punctuation[cp - 0x2010],
    \\            0x20AC => self.euro[0],
    \\            else => null,
    \\        };
    \\    }
    \\};
    \\
;

fn write(w: *std.Io.Writer, face: []const u8, font: *const Font) !void {
    try w.print("\npub const {s}: Ink = .{{\n", .{face});
    for (blocks) |block| {
        try w.print(".{s} = .{{\n", .{block.name});
        for (block.first..block.last + 1) |character| {
            const glyph = try font.glyphOf(@intCast(character));
            const box: Box = if (glyph == 0) @splat(0) else try font.boxOf(glyph);
            try w.print(".{{ {d}, {d}, {d}, {d} }},{s}", .{ box[0], box[1], box[2], box[3], if ((character - block.first) % 6 == 5) "\n" else " " });
        }
        try w.writeAll("\n},\n");
    }
    try w.writeAll("};\n");
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next();
    const input_dir = args.next() orelse return error.InputDirectoryRequired;
    const output_path = args.next() orelse return error.OutputPathRequired;
    if (args.next() != null) return error.TooManyArguments;

    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const w = &output.writer;
    try w.writeAll("//! Generated by tools/fonts/generate_font_ink.zig; DO NOT EDIT.\n");
    try w.writeAll(header);
    for (inputs) |input| try w.print("//! {s} SHA256: {s}\n", .{ input.name, input.sha256 });
    try w.writeAll(runtime_source);
    for (inputs) |input| {
        const path = try std.fs.path.join(allocator, &.{ input_dir, input.name });
        defer allocator.free(path);
        const file = try std.Io.Dir.cwd().openFile(init.io, path, .{});
        defer file.close(init.io);
        var reader = file.reader(init.io, &.{});
        const bytes = try reader.interface.allocRemaining(allocator, .limited(8 * 1024 * 1024));
        defer allocator.free(bytes);
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
        if (!std.mem.eql(u8, &std.fmt.bytesToHex(hash, .lower), input.sha256)) return error.InputHashMismatch;
        try write(w, input.face, &try .parse(bytes));
    }

    const source = try allocator.dupeSentinel(u8, output.written(), 0);
    defer allocator.free(source);
    var tree = try std.zig.Ast.parse(allocator, source, .{ .mode = .zig });
    defer tree.deinit(allocator);
    if (tree.errors.len != 0) return error.InvalidGeneratedZig;
    const formatted = try tree.renderAlloc(allocator);
    defer allocator.free(formatted);
    const file = try std.Io.Dir.cwd().createFile(init.io, output_path, .{});
    defer file.close(init.io);
    try file.writeStreamingAll(init.io, formatted);
}

/// A font with a glyph for what it has not, one for "a" and "b" each, and none for a space but its room.
const small = font: {
    @setEvalBranchQuota(10_000);
    const Table = struct { *const [4]u8, []const u8 };
    const outline = "\x00\x01" ++ be(i16, 100) ++ be(i16, -20) ++ be(i16, 900) ++ be(i16, 1400);
    const tables = [_]Table{
        // The offset of a subtable that is not asked for, and of the one that is.
        .{
            "cmap",
            be(u16, 0) ++ be(u16, 2) ++ be(u16, 1) ++ be(u16, 0) ++ be(u32, 0) ++ be(u16, 3) ++ be(u16, 1) ++ be(u32, 20) ++
                // Two segments and the last one: a space by a delta, "a" and "b" by a list of glyphs.
                be(u16, 4) ++ be(u16, 44) ++ be(u16, 0) ++ be(u16, 6) ++ be(u16, 0) ++ be(u16, 0) ++ be(u16, 0) ++
                be(u16, 0x20) ++ be(u16, 'b') ++ be(u16, 0xFFFF) ++ be(u16, 0) ++
                be(u16, 0x20) ++ be(u16, 'a') ++ be(u16, 0xFFFF) ++
                be(u16, 0x10000 - 0x20 + 3) ++ be(u16, 0) ++ be(u16, 1) ++
                be(u16, 0) ++ be(u16, 4) ++ be(u16, 0) ++
                be(u16, 1) ++ be(u16, 2),
        },
        .{ "glyf", outline ++ outline ++ "\x00\x01" ++ be(i16, 0) ++ be(i16, 0) ++ be(i16, 500) ++ be(i16, 700) },
        .{ "head", zeros(18) ++ be(u16, 2048) ++ zeros(30) ++ be(i16, 0) ++ zeros(2) },
        .{ "hhea", zeros(34) ++ be(u16, 2) },
        // The advance and the left edge of two glyphs, and the left edge alone of the others.
        .{ "hmtx", be(u16, 1000) ++ be(i16, 100) ++ be(u16, 1000) ++ be(i16, 130) ++ be(i16, -5) ++ be(i16, 0) },
        .{ "loca", be(u16, 0) ++ be(u16, 5) ++ be(u16, 10) ++ be(u16, 15) ++ be(u16, 15) },
    };
    var directory: []const u8 = be(u32, 0x00010000) ++ be(u16, tables.len) ++ zeros(6);
    var body: []const u8 = "";
    for (tables) |one| {
        directory = directory ++ one[0] ++ zeros(4) ++ be(u32, 12 + 16 * tables.len + body.len) ++ be(u32, one[1].len);
        body = body ++ one[1];
    }
    break :font directory ++ body;
};

fn be(comptime T: type, comptime value: T) *const [@sizeOf(T)]u8 {
    comptime {
        var bytes: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &bytes, value, .big);
        const constant = bytes;
        return &constant;
    }
}

fn zeros(comptime count: usize) *const [count]u8 {
    comptime {
        const constant: [count]u8 = @splat(0);
        return &constant;
    }
}

test "a glyph's box is where the font sets its outline" {
    const font: Font = try .parse(small);
    try std.testing.expectEqual([3]u16{ 1, 2, 3 }, [3]u16{ try font.glyphOf('a'), try font.glyphOf('b'), try font.glyphOf(' ') });
    for ([_]u16{ 0x1F, '!', 'c', 0x2010 }) |other| try std.testing.expectEqual(0, try font.glyphOf(other));
    // Moved to the left edge that the metrics say: 30 to the right, and 5 to the left.
    try std.testing.expectEqual(Box{ 130, -20, 930, 1400 }, try font.boxOf(1));
    try std.testing.expectEqual(Box{ -5, 0, 495, 700 }, try font.boxOf(2));
    // No outline.
    try std.testing.expectEqual(Box{ 0, 0, 0, 0 }, try font.boxOf(3));
    try std.testing.expectError(error.EndOfFont, font.boxOf(9));
    try std.testing.expectError(error.EndOfFont, Font.parse(small[0..40]));
}

test "a face's table has a box for each character of the blocks" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try write(&output.writer, "small", &try .parse(small));
    const text = output.written();
    var boxes: usize = 0;
    for (blocks) |block| boxes += block.last - block.first + 1;
    try std.testing.expectEqual(boxes, std.mem.count(u8, text, ".{ "));
    try std.testing.expect(std.mem.startsWith(u8, text, "\npub const small: Ink = .{\n.latin = .{\n.{ 0, 0, 0, 0 },"));
    try std.testing.expectEqual(1, std.mem.count(u8, text, ".{ 130, -20, 930, 1400 }"));
}

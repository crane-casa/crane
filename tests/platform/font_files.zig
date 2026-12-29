//! Font files made by a test, table by table: a plain one, a collection, a WOFF and a WOFF 2.0. What a test asks for is what is written, sound or not: the
//! smallest sound font of some glyphs is `Font.of`, and any table of it can be another. A WOFF 2.0's stream is stored as it is (in RFC 7932's uncompressed
//! blocks), so a test says each byte that its reader unpacks: glyf, loca and hmtx have forms of their own there.

const std = @import("std");
const platform = @import("platform");

const testing = std.testing;

/// A file of web-platform-tests, which the caller frees.
pub fn readFile(path: []const u8) ![]u8 {
    var name: [256]u8 = undefined;
    return std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.bufPrint(&name, "tests/wpt/{s}", .{path}), testing.allocator, .limited(16 << 20));
}

pub const Table = struct { tag: [4]u8, data: []const u8 };

/// A list of big-endian numbers and bytes.
pub const Bytes = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,

    pub fn u8_(self: *Bytes, value: u8) !void {
        try self.list.append(self.allocator, value);
    }

    pub fn u16_(self: *Bytes, value: u16) !void {
        try self.list.appendSlice(self.allocator, &std.mem.toBytes(std.mem.nativeToBig(u16, value)));
    }

    pub fn u32_(self: *Bytes, value: u32) !void {
        try self.list.appendSlice(self.allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, value)));
    }

    pub fn all(self: *Bytes, data: []const u8) !void {
        try self.list.appendSlice(self.allocator, data);
    }

    pub fn zeros(self: *Bytes, count: usize) !void {
        try self.list.appendNTimes(self.allocator, 0, count);
    }

    pub fn pad(self: *Bytes) !void {
        while (self.list.items.len % 4 != 0) try self.u8_(0);
    }

    /// WOFF2 3.1's UIntBase128.
    pub fn base128(self: *Bytes, value: u32) !void {
        var shift: u5 = 28;
        while (shift > 0 and value >> shift == 0) shift -= 7;
        while (shift > 0) : (shift -= 7) try self.u8_(0x80 | @as(u8, @intCast(value >> shift & 0x7F)));
        try self.u8_(@intCast(value & 0x7F));
    }

    /// WOFF2 3.1's 255UInt16, in its longest form when it needs one.
    pub fn short(self: *Bytes, value: u16) !void {
        if (value < 253) return self.u8_(@intCast(value));
        try self.u8_(253);
        try self.u16_(value);
    }
};

/// Where a variable font says how much wider a glyph is.
pub const Said = enum { nowhere, in_hvar, in_gvar };

/// Some tables, and the bytes that a test made for them: all of it is freed at once.
pub const Font = struct {
    arena: std.heap.ArenaAllocator,
    tables: std.ArrayList(Table) = .empty,

    pub fn init() Font {
        return .{ .arena = .init(testing.allocator) };
    }

    pub fn deinit(self: *Font) void {
        self.arena.deinit();
    }

    pub fn bytes(self: *Font) Bytes {
        return .{ .allocator = self.arena.allocator() };
    }

    pub fn find(self: *const Font, tag: *const [4]u8) ?[]const u8 {
        for (self.tables.items) |table| if (std.mem.eql(u8, &table.tag, tag)) return table.data;
        return null;
    }

    /// Give the font this table, in the place of the one that it has.
    pub fn set(self: *Font, tag: *const [4]u8, data: []const u8) !void {
        const own = try self.arena.allocator().dupe(u8, data);
        for (self.tables.items) |*table| if (std.mem.eql(u8, &table.tag, tag)) {
            table.data = own;
            return;
        };
        try self.tables.append(self.arena.allocator(), .{ .tag = tag.*, .data = own });
    }

    /// An axis of weights from 100 over 400 to 900, at the end of which glyph `i` is `more[i]` units wider.
    pub fn setWeights(font: *Font, said: Said, more: []const u8) !void {
        if (said == .nowhere) return;
        var fvar = font.bytes();
        for ([_]u16{ 1, 0, 16, 2, 1, 20, 0, 8 }) |value| try fvar.u16_(value);
        try fvar.all("wght");
        for ([_]u32{ 100, 400, 900 }) |weight| try fvar.u32_(weight << 16);
        try fvar.u32_(0);
        try font.set("fvar", fvar.list.items);
        var out = font.bytes();
        if (said == .in_hvar) {
            for ([_]u32{ 0x00010000, 20, 0, 0, 0 }) |value| try out.u32_(value);
            try out.u16_(1);
            try out.u32_(12);
            try out.u16_(1);
            try out.u32_(12 + 4 + 6);
            // One region: all of what is heavier than 400. A row of it for each glyph.
            for ([_]u16{ 1, 1, 0, 0x4000, 0x4000, @intCast(more.len), 0, 1, 0 }) |value| try out.u16_(value);
            try out.all(more);
            return font.set("HVAR", out.list.items);
        }
        const data_at = 20 + 4 * (@as(u32, @intCast(more.len)) + 1);
        for ([_]u16{ 1, 0, 1, 0 }) |value| try out.u16_(value);
        try out.u32_(data_at);
        try out.u16_(@intCast(more.len));
        try out.u16_(1);
        try out.u32_(data_at);
        const size = 18;
        for (0..more.len + 1) |glyph| try out.u32_(@intCast(size * glyph));
        // Of each its second phantom point, which is the end of its line.
        for (more) |own| try out.all(&[size]u8{ 0, 1, 0, 10, 0, 8, 0xA0, 0, 0x40, 0, 1, 0x80, 0, 1, 0x40, 0, own, 0x80 });
        try font.set("gvar", out.list.items);
    }

    /// The smallest font that holds `glyphs`, whose data is what each of them is: 1000 units an em, one advance for all, no character and no name.
    pub fn of(glyphs: []const []const u8) !Font {
        var font: Font = .init();
        errdefer font.deinit();
        const count: u16 = @intCast(glyphs.len);

        var maxp = font.bytes();
        try maxp.u32_(0x00010000);
        try maxp.u16_(count);
        try maxp.zeros(26);
        try font.set("maxp", maxp.list.items);

        var head = font.bytes();
        try head.u32_(0x00010000);
        try head.zeros(8);
        try head.u32_(0x5F0F3CF5);
        try head.u16_(0);
        try head.u16_(1000);
        try head.zeros(16 + 8 + 6);
        try head.u16_(1); // loca has offsets of 32 bits
        try head.u16_(0);
        try font.set("head", head.list.items);

        var os2 = font.bytes();
        try os2.u16_(0);
        try os2.u16_(500);
        try os2.u16_(400);
        try os2.u16_(5);
        try os2.zeros(78 - 8);
        try font.set("OS/2", os2.list.items);

        try font.set("cmap", try font.map(&.{}));

        var hhea = font.bytes();
        try hhea.u32_(0x00010000);
        try hhea.u16_(800);
        try hhea.u16_(@bitCast(@as(i16, -200)));
        try hhea.zeros(36 - 8 - 2);
        try hhea.u16_(1);
        try font.set("hhea", hhea.list.items);

        var hmtx = font.bytes();
        try hmtx.u16_(500);
        try hmtx.zeros(2 * @as(usize, count));
        try font.set("hmtx", hmtx.list.items);

        try font.set("name", &.{ 0, 0, 0, 0, 0, 6 });

        var post = font.bytes();
        try post.u32_(0x00030000);
        try post.zeros(28);
        try font.set("post", post.list.items);

        var loca = font.bytes();
        var glyf = font.bytes();
        for (glyphs) |glyph| {
            try loca.u32_(@intCast(glyf.list.items.len));
            try glyf.all(glyph);
            try glyf.pad();
        }
        try loca.u32_(@intCast(glyf.list.items.len));
        // (No table is empty; and the glyphs come before their places, as WOFF 2.0 has them.)
        if (glyf.list.items.len == 0) try glyf.u32_(0);
        try font.set("glyf", glyf.list.items);
        try font.set("loca", loca.list.items);
        return font;
    }

    /// One run of characters whose glyphs are read from a list of them, to each of which `add` is added (cmap's format 4).
    pub const Run = struct { first: u16, glyphs: []const u16, add: u16 = 0 };

    /// A character map of these runs, in the order of their characters.
    pub fn map(self: *Font, runs: []const Run) ![]const u8 {
        var out = self.bytes();
        const segments: u16 = @intCast(runs.len + 1);
        const power = std.math.floorPowerOfTwo(u16, segments);
        var glyphs: usize = 0;
        for (runs) |run| glyphs += run.glyphs.len;
        try out.u16_(0);
        try out.u16_(1);
        try out.u16_(3);
        try out.u16_(1);
        try out.u32_(12);
        try out.u16_(4);
        try out.u16_(@intCast(16 + 8 * @as(usize, segments) + 2 * glyphs));
        try out.u16_(0);
        try out.u16_(segments * 2);
        try out.u16_(power * 2);
        try out.u16_(std.math.log2_int(u16, power));
        try out.u16_((segments - power) * 2);
        for (runs) |run| try out.u16_(run.first + @as(u16, @intCast(run.glyphs.len)) - 1);
        try out.u16_(0xFFFF);
        try out.u16_(0);
        for (runs) |run| try out.u16_(run.first);
        try out.u16_(0xFFFF);
        for (runs) |run| try out.u16_(run.add);
        try out.u16_(1);
        var before: usize = 0;
        for (runs, 0..) |run, i| {
            try out.u16_(@intCast(2 * (segments - i) + 2 * before));
            before += run.glyphs.len;
        }
        try out.u16_(0);
        for (runs) |run| for (run.glyphs) |glyph| try out.u16_(glyph);
        return out.list.items;
    }

    /// The font as a plain file.
    pub fn sfnt(self: *Font) ![]const u8 {
        return self.collection(1);
    }

    /// A plain file; or a collection that names the font so many times over.
    pub fn collection(self: *Font, faces: u32) ![]const u8 {
        var out = self.bytes();
        const start: usize = if (faces == 1) 0 else 12 + 4 * @as(usize, faces);
        if (faces != 1) {
            try out.all("ttcf");
            try out.u32_(0x00010000);
            try out.u32_(faces);
            for (0..faces) |_| try out.u32_(@intCast(start));
        }
        try out.u32_(0x00010000);
        try out.u16_(@intCast(self.tables.items.len));
        try out.zeros(6);
        var at = start + 12 + 16 * self.tables.items.len;
        for (self.tables.items) |table| {
            try out.all(&table.tag);
            try out.u32_(0);
            try out.u32_(@intCast(at));
            try out.u32_(@intCast(table.data.len));
            at += std.mem.alignForward(usize, table.data.len, 4);
        }
        for (self.tables.items) |table| {
            try out.all(table.data);
            try out.pad();
        }
        return out.list.items;
    }

    /// The font as a WOFF whose tables are as they are.
    pub fn woff(self: *Font) ![]const u8 {
        var out = self.bytes();
        var total: usize = 0;
        for (self.tables.items) |table| total += std.mem.alignForward(usize, table.data.len, 4);
        const count = self.tables.items.len;
        try out.all("wOFF");
        try out.u32_(0x00010000);
        try out.u32_(@intCast(44 + 20 * count + total));
        try out.u16_(@intCast(count));
        try out.u16_(0);
        try out.u32_(@intCast(12 + 16 * count + total));
        try out.zeros(24);
        var at = 44 + 20 * count;
        for (self.tables.items) |table| {
            try out.all(&table.tag);
            try out.u32_(@intCast(at));
            try out.u32_(@intCast(table.data.len));
            try out.u32_(@intCast(table.data.len));
            try out.u32_(0);
            at += std.mem.alignForward(usize, table.data.len, 4);
        }
        for (self.tables.items) |table| {
            try out.all(table.data);
            try out.pad();
        }
        return out.list.items;
    }

    /// A table in a form of WOFF 2.0's own: the bytes that its stream has of it, and how long it is unpacked.
    pub const Form = struct { tag: *const [4]u8, data: []const u8, length: u32 };

    /// The font as a WOFF 2.0, the tables that `forms` names in that form; or a collection whose faces are these tables of it.
    pub fn woff2(self: *Font, forms: []const Form, faces: []const []const u16) ![]const u8 {
        var directory = self.bytes();
        var stream = self.bytes();
        for (self.tables.items) |table| {
            const form = for (forms) |form| {
                if (std.mem.eql(u8, form.tag, &table.tag)) break form;
            } else null;
            // (Of glyf and loca the form 0 is their own, and 3 the plain one; of any other table 0 is the plain one.)
            const outline = std.mem.eql(u8, &table.tag, "glyf") or std.mem.eql(u8, &table.tag, "loca");
            try directory.u8_(0x3F | @as(u8, if (form != null and !outline) 0x40 else if (form == null and outline) 0xC0 else 0));
            try directory.all(&table.tag);
            try directory.base128(if (form) |its| its.length else @intCast(table.data.len));
            if (form) |its| try directory.base128(@intCast(its.data.len));
            try stream.all(if (form) |its| its.data else table.data);
        }
        if (faces.len > 0) {
            try directory.u32_(0x00010000);
            try directory.short(@intCast(faces.len));
            for (faces) |face| {
                try directory.short(@intCast(face.len));
                try directory.u32_(0x00010000);
                for (face) |table| try directory.short(table);
            }
        }
        return self.packed2(if (faces.len > 0) "ttcf" else "\x00\x01\x00\x00", @intCast(self.tables.items.len), directory.list.items, stream.list.items);
    }

    fn packed2(self: *Font, flavor: *const [4]u8, tables: u16, directory: []const u8, stream: []const u8) ![]const u8 {
        var blocks = self.bytes();
        try store(&blocks, stream);
        var out = self.bytes();
        const size: u32 = @intCast(std.mem.alignForward(usize, 48 + directory.len + blocks.list.items.len, 4));
        try out.all("wOF2");
        try out.all(flavor);
        try out.u32_(size);
        try out.u16_(tables);
        try out.u16_(0);
        try out.u32_(size);
        try out.u32_(@intCast(blocks.list.items.len));
        try out.zeros(24);
        try out.all(directory);
        try out.all(blocks.list.items);
        try out.pad();
        return out.list.items;
    }
};

/// `data` as a Brotli stream of blocks that are stored as they are (RFC 7932 9.2).
pub fn store(out: *Bytes, data: []const u8) !void {
    var rest = data;
    var first = true;
    while (rest.len > 0) {
        const block = rest[0..@min(rest.len, 1 << 16)];
        rest = rest[block.len..];
        // Its length less one in 16 bits, after ISLAST = 0 and MNIBBLES = 0 and before ISUNCOMPRESSED = 1; the first has the window's size before it, 0.
        const header = (@as(u32, @intCast(block.len - 1)) << 3 | 1 << 19) << @intFromBool(first);
        first = false;
        try out.all(&.{ @truncate(header), @truncate(header >> 8), @truncate(header >> 16) });
        try out.all(block);
    }
    // (ISLAST and ISLASTEMPTY.)
    try out.u8_(if (first) 0b110 else 0b11);
}

/// Some bytes of a file that belong together.
pub const Place = struct { at: usize, len: usize };

/// A file of web-platform-tests, and where it has its numbers: its directory, and each of its tables, those of every face of a collection. A WOFF 2.0's
/// stream is stored as it is, so that a change of one byte of the file is a change of one byte of a table.
pub const Placed = struct {
    file: []const u8,
    places: []const Place,

    pub fn deinit(self: *Placed) void {
        testing.allocator.free(self.file);
        testing.allocator.free(self.places);
    }

    pub fn read(path: []const u8) !Placed {
        const file = try readFile(path);
        errdefer testing.allocator.free(file);
        var places: std.ArrayList(Place) = .empty;
        defer places.deinit(testing.allocator);
        if (std.mem.eql(u8, file[0..4], "wOF2")) {
            const unpacked = try unpack(file, &places);
            testing.allocator.free(file);
            errdefer testing.allocator.free(unpacked);
            return .{ .file = unpacked, .places = try places.toOwnedSlice(testing.allocator) };
        }
        if (std.mem.eql(u8, file[0..4], "wOFF")) {
            const count = number(u16, file, 12);
            try places.append(testing.allocator, .{ .at = 0, .len = 44 + 20 * @as(usize, count) });
            for (0..count) |i| try places.append(testing.allocator, .{ .at = number(u32, file, 48 + 20 * i), .len = number(u32, file, 52 + 20 * i) });
        } else if (std.mem.eql(u8, file[0..4], "ttcf")) {
            const faces = number(u32, file, 8);
            try places.append(testing.allocator, .{ .at = 0, .len = 12 + 4 * @as(usize, faces) });
            for (0..faces) |i| try placesOfFace(&places, file, number(u32, file, 12 + 4 * i));
        } else try placesOfFace(&places, file, 0);
        return .{ .file = file, .places = try places.toOwnedSlice(testing.allocator) };
    }

    fn placesOfFace(places: *std.ArrayList(Place), file: []const u8, face: usize) !void {
        const count = number(u16, file, face + 4);
        try places.append(testing.allocator, .{ .at = face, .len = 12 + 16 * @as(usize, count) });
        for (0..count) |i| {
            const record = face + 12 + 16 * i;
            try places.append(testing.allocator, .{ .at = number(u32, file, record + 8), .len = number(u32, file, record + 12) });
        }
    }

    /// The WOFF 2.0 `file` with its stream stored as it is.
    fn unpack(file: []const u8, places: *std.ArrayList(Place)) ![]const u8 {
        var from: Numbers = .{ .file = file, .at = 48 };
        const tables = number(u16, file, 12);
        // The directory says how long each table is in the stream (WOFF2 4.1).
        const lengths = try testing.allocator.alloc(usize, tables);
        defer testing.allocator.free(lengths);
        var total: usize = 0;
        for (lengths) |*length| {
            const flag = from.byte();
            const known = flag & 0x3F;
            const tag = if (known == 0x3F) from.bytes(4) else "";
            const outline = known == 10 or known == 11 or std.mem.eql(u8, tag, "glyf") or std.mem.eql(u8, tag, "loca");
            length.* = from.base128();
            if (if (outline) flag >> 6 == 0 else flag >> 6 != 0) length.* = from.base128();
            total += length.*;
        }
        if (std.mem.eql(u8, file[4..8], "ttcf")) {
            _ = from.bytes(4);
            for (0..from.short()) |_| {
                const count = from.short();
                _ = from.bytes(4);
                for (0..count) |_| _ = from.short();
            }
        }
        const stream = try testing.allocator.alloc(u8, total);
        defer testing.allocator.free(stream);
        const decoder = try platform.createBrotliDecoder(testing.allocator);
        defer platform.destroyBrotliDecoder(decoder);
        const progress = try platform.decompressBrotli(decoder, .from(file[from.at..][0..number(u32, file, 20)]), stream);
        try testing.expectEqual(total, progress.produced);

        var out: Bytes = .{ .allocator = testing.allocator };
        errdefer out.list.deinit(testing.allocator);
        try out.all(file[0..from.at]);
        try store(&out, stream);
        const stored = out.list.items.len - from.at;
        try out.pad();
        const written = out.list.items;
        std.mem.writeInt(u32, written[8..12], @intCast(written.len), .big);
        std.mem.writeInt(u32, written[16..20], @intCast(@max(written.len, number(u32, file, 16))), .big);
        std.mem.writeInt(u32, written[20..24], @intCast(stored), .big);
        @memset(written[28..48], 0);

        try places.append(testing.allocator, .{ .at = 0, .len = from.at });
        var offset: usize = 0;
        for (lengths) |length| {
            if (length > 0) try places.append(testing.allocator, .{ .at = from.at + offset + 3 * (offset / (1 << 16) + 1), .len = length });
            offset += length;
        }
        return out.list.toOwnedSlice(testing.allocator);
    }
};

fn number(comptime T: type, file: []const u8, at: usize) T {
    return std.mem.readInt(T, file[at..][0..@sizeOf(T)], .big);
}

/// A WOFF 2.0's own numbers, of a file that has them.
const Numbers = struct {
    file: []const u8,
    at: usize,

    fn byte(self: *Numbers) u8 {
        return self.bytes(1)[0];
    }

    fn bytes(self: *Numbers, count: usize) []const u8 {
        defer self.at += count;
        return self.file[self.at..][0..count];
    }

    fn base128(self: *Numbers) usize {
        var value: usize = 0;
        while (true) {
            const next = self.byte();
            value = value << 7 | (next & 0x7F);
            if (next & 0x80 == 0) return value;
        }
    }

    fn short(self: *Numbers) u16 {
        return switch (self.byte()) {
            253 => std.mem.readInt(u16, self.bytes(2)[0..2], .big),
            254 => 506 + @as(u16, self.byte()),
            255 => 253 + @as(u16, self.byte()),
            else => |value| value,
        };
    }
};

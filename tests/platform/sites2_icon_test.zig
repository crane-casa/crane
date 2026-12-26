//! Icon and cursor files (GitHub #1502): a `.ico` in an `<img>` was a broken picture. What is shown is one of the pictures that the file
//! holds, the largest, and no file reads what is not its own, asks for much memory with few bytes, or keeps any of it.
//!
//! What each file is was asked of Chrome 160 and Firefox 162 (2026-12-25), which agree but where a row says so. The files are made here, a
//! byte at a time: a directory (ICONDIR and its ICONDIRENTRYs), and pictures that are bitmaps with a mask below their colors, or PNGs.

const std = @import("std");
const platform = @import("platform");
const checks = @import("img171_picture_checks.zig");

const testing = std.testing;
const limits = checks.limits;
const Color = [4]u8;

const icon: checks.Format = .{ .mime = "image/x-icon", .dir = "", .extension = "ico" };

const red: Color = .{ 255, 0, 0, 255 };
const green: Color = .{ 0, 255, 0, 255 };
const blue: Color = .{ 0, 0, 255, 255 };
const nothing: Color = .{ 0, 0, 0, 0 };

/// One of the pictures of a file under construction, and what the directory says of it.
const Entry = struct {
    /// What the directory says: a side of 256 is a 0 there.
    width: u32,
    height: u32,
    bits: u16 = 32,
    colors: u8 = 0,
    picture: []const u8,
    /// In place of where the picture is.
    offset: ?u32 = null,
};

const Maker = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),

    fn deinit(self: *Maker) void {
        self.arena.deinit();
    }

    fn bytes(self: *Maker) std.Io.Writer.Allocating {
        return .init(self.arena.allocator());
    }

    /// The file with `entries`; `kind` is 1 for an icon and 2 for a cursor, whose hot spot stands where an icon has its bits.
    fn file(self: *Maker, kind: u16, entries: []const Entry) ![]u8 {
        var out = self.bytes();
        const w = &out.writer;
        try w.writeInt(u16, 0, .little);
        try w.writeInt(u16, kind, .little);
        try w.writeInt(u16, @intCast(entries.len), .little);
        var at: usize = 6 + 16 * entries.len;
        for (entries) |entry| {
            try w.writeAll(&.{ @truncate(entry.width), @truncate(entry.height), entry.colors, 0 });
            try w.writeInt(u16, if (kind == 2) 3 else 1, .little);
            try w.writeInt(u16, if (kind == 2) 900 else entry.bits, .little);
            try w.writeInt(u32, @intCast(entry.picture.len), .little);
            try w.writeInt(u32, entry.offset orelse @intCast(at), .little);
            at += entry.picture.len;
        }
        for (entries) |entry| try w.writeAll(entry.picture);
        return out.written();
    }

    const Bitmap = struct {
        width: u32,
        height: u32,
        bits: u16 = 32,
        color: Color = red,
        /// The color of the row that is on top.
        top: ?Color = null,
        /// What each byte of the mask is: 0xff keeps all of a row from view. Null for no mask in the file.
        mask: ?u8 = 0,
        /// The height that the header says, where it is another than twice the picture's.
        says: ?i32 = null,
        top_down: bool = false,
    };

    /// A bitmap as an icon has it: no file header, and a height that counts the mask's rows too.
    fn bitmap(self: *Maker, it: Bitmap) ![]u8 {
        var out = self.bytes();
        const w = &out.writer;
        try w.writeInt(u32, 40, .little);
        try w.writeInt(u32, it.width, .little);
        const both: i32 = @intCast(it.height * 2);
        try w.writeInt(i32, it.says orelse if (it.top_down) -both else both, .little);
        try w.writeInt(u16, 1, .little);
        try w.writeInt(u16, it.bits, .little);
        try w.splatByteAll(0, 24);
        // The palette: the color, the top row's, and black.
        if (it.bits <= 8) {
            for ([_]Color{ it.color, it.top orelse it.color }) |c| try w.writeAll(&.{ c[2], c[1], c[0], 0 });
            try w.splatByteAll(0, ((@as(usize, 1) << @intCast(it.bits)) - 2) * 4);
        }
        for (0..it.height) |row| {
            const on_top = if (it.top_down) row == 0 else row == it.height - 1;
            const c = if (on_top) it.top orelse it.color else it.color;
            var len: usize = 0;
            if (it.bits > 8) {
                len = it.width * it.bits / 8;
                for (0..it.width) |_| try w.writeAll((&[_]u8{ c[2], c[1], c[0], c[3] })[0 .. it.bits / 8]);
            } else {
                len = (it.width * it.bits + 7) / 8;
                const index: u8 = @intFromBool(on_top and it.top != null);
                const all: u8 = switch (it.bits) {
                    1 => index * 0xff,
                    4 => index * 0x11,
                    else => index,
                };
                try w.splatByteAll(all, len);
            }
            try w.splatByteAll(0, std.mem.alignForward(usize, len, 4) - len);
        }
        if (it.mask) |mask| try w.splatByteAll(mask, std.mem.alignForward(usize, it.width, 32) / 8 * it.height);
        return out.written();
    }

    /// A PNG of one color.
    fn png(self: *Maker, width: u32, height: u32, color: Color) ![]u8 {
        var out = self.bytes();
        const w = &out.writer;
        try w.writeAll("\x89PNG\r\n\x1a\n");
        var header: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, 6, 0, 0, 0 };
        std.mem.writeInt(u32, header[0..4], width, .big);
        std.mem.writeInt(u32, header[4..8], height, .big);
        try chunk(w, "IHDR", &header);
        var data = self.bytes();
        // One stored block: its rows, each with a filter byte of 0.
        const len: u16 = @intCast(height * (1 + width * 4));
        try data.writer.writeAll(&.{ 0x78, 0x01, 0x01 });
        try data.writer.writeInt(u16, len, .little);
        try data.writer.writeInt(u16, ~len, .little);
        for (0..height) |_| {
            try data.writer.writeByte(0);
            for (0..width) |_| try data.writer.writeAll(&color);
        }
        const rows = data.written()[7..];
        try data.writer.writeInt(u32, std.hash.Adler32.hash(rows), .big);
        try chunk(w, "IDAT", data.written());
        try chunk(w, "IEND", "");
        return out.written();
    }

    fn chunk(w: *std.Io.Writer, name: *const [4]u8, data: []const u8) !void {
        try w.writeInt(u32, @intCast(data.len), .big);
        try w.writeAll(name);
        try w.writeAll(data);
        var crc: std.hash.Crc32 = .init();
        crc.update(name);
        crc.update(data);
        try w.writeInt(u32, crc.final(), .big);
    }

    /// An entry whose directory says what its bitmap is.
    fn square(self: *Maker, side: u32, bits: u16, color: Color) !Entry {
        return .{ .width = side, .height = side, .bits = bits, .picture = try self.bitmap(.{ .width = side, .height = side, .bits = bits, .color = color }) };
    }
};

const Want = struct { width: u32, height: u32, top: Color, bottom: Color };

fn of(width: u32, height: u32, color: Color) Want {
    return .{ .width = width, .height = height, .top = color, .bottom = color };
}

/// The file is the picture `want`: its size, and the first pixel of its first and of its last row. Null for a broken picture.
fn expectPicture(what: []const u8, file: []const u8, want: ?Want) !void {
    errdefer std.debug.print("{s}\n", .{what});
    const picture = want orelse {
        try testing.expectError(error.Corrupt, icon.metadata(file, limits));
        try testing.expectError(error.Corrupt, icon.decode(testing.allocator, file, limits));
        return;
    };
    const image = try icon.decode(testing.allocator, file, limits);
    defer image.free(testing.allocator);
    const pixels = image.pixels.slice();
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expectEqual([2]u32{ picture.width, picture.height }, [2]u32{ image.width, image.height });
    try testing.expectEqual(picture.top, pixels[0..4].*);
    try testing.expectEqual(picture.bottom, pixels[pixels.len - 4 * picture.width ..][0..4].*);
    _ = try checks.expectSound(icon, file, limits);
}

test "the platform decodes icon files, by either of their types" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    try testing.expect(platform.imageMimeTypeSupported(.from("image/x-icon")));
    try testing.expect(platform.imageMimeTypeSupported(.from("image/vnd.microsoft.icon")));
    var m: Maker = .{};
    defer m.deinit();
    const file = try m.file(1, &.{try m.square(4, 32, red)});
    const image = try platform.decodeImage(testing.allocator, .from("image/vnd.microsoft.icon"), .from(file), limits);
    defer image.free(testing.allocator);
    try testing.expectEqual(@as(u32, 4), image.width);
}

test "of the pictures of an icon file the largest is shown, and of two that are equally large the one with more bits" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    const small = try m.square(16, 32, red);
    const large = try m.square(32, 32, green);
    try expectPicture("small, then large", try m.file(1, &.{ small, large }), of(32, 32, green));
    try expectPicture("large, then small", try m.file(1, &.{ large, small }), of(32, 32, green));
    try expectPicture("fewer bits first", try m.file(1, &.{ try m.square(16, 24, red), try m.square(16, 32, green) }), of(16, 16, green));
    try expectPicture("more bits first", try m.file(1, &.{ try m.square(16, 32, green), try m.square(16, 24, red) }), of(16, 16, green));
    // (Chrome has the first of two that are equal in all, Firefox the last.)
    try expectPicture("equal in all", try m.file(1, &.{ small, try m.square(16, 32, blue) }), of(16, 16, red));
    // An entry that says no bits says how many colors there are, and 0 colors are 256.
    var few = try m.square(16, 32, red);
    few.bits = 0;
    few.colors = 16;
    var many = try m.square(16, 32, green);
    many.bits = 0;
    try expectPicture("16 colors, then 256", try m.file(1, &.{ few, many }), of(16, 16, green));
    // A side of 256 is a 0.
    try expectPicture("256 wide", try m.file(1, &.{ large, .{ .width = 256, .height = 256, .picture = try m.png(256, 1, blue) } }), of(256, 1, blue));
    // A cursor has its hot spot in the place of the bits.
    try expectPicture("a cursor", try m.file(2, &.{ small, large }), of(32, 32, green));
}

test "a picture of an icon file is a PNG, or a bitmap whose mask keeps a part of it from view" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    try expectPicture("a PNG", try m.file(1, &.{.{ .width = 8, .height = 8, .picture = try m.png(8, 8, .{ 1, 2, 3, 128 }) }}), of(8, 8, .{ 1, 2, 3, 128 }));
    for ([_]u16{ 1, 4, 8, 24, 32 }) |bits| for ([_]bool{ false, true }) |top_down| {
        errdefer std.debug.print("{d} bits, {s}\n", .{ bits, if (top_down) "top down" else "bottom up" });
        const it: Maker.Bitmap = .{ .width = 5, .height = 3, .bits = bits, .color = blue, .top = green, .top_down = top_down };
        try expectPicture("no part is masked", try m.file(1, &.{.{ .width = 5, .height = 3, .bits = bits, .picture = try m.bitmap(it) }}), .{ .width = 5, .height = 3, .top = green, .bottom = blue });
        var masked = it;
        masked.mask = 0xff;
        // The alpha of 32 bits says it, and the mask nothing.
        try expectPicture("all is masked", try m.file(1, &.{.{ .width = 5, .height = 3, .bits = bits, .picture = try m.bitmap(masked) }}), if (bits == 32) .{ .width = 5, .height = 3, .top = green, .bottom = blue } else of(5, 3, nothing));
        var alone = it;
        alone.mask = null;
        try expectPicture("no mask", try m.file(1, &.{.{ .width = 5, .height = 3, .bits = bits, .picture = try m.bitmap(alone) }}), .{ .width = 5, .height = 3, .top = green, .bottom = blue });
    };
    try expectPicture("half alpha", try m.file(1, &.{try m.square(4, 32, .{ 0, 0, 255, 128 })}), of(4, 4, .{ 0, 0, 255, 128 }));
    // 32 bits whose alpha is 0 everywhere have none, and the mask counts (Firefox and Windows; in Chrome 160 nothing is shown).
    const clear: Color = .{ 0, 0, 255, 0 };
    try expectPicture("no alpha", try m.file(1, &.{try m.square(4, 32, clear)}), of(4, 4, blue));
    try expectPicture("no alpha, masked", try m.file(1, &.{.{ .width = 4, .height = 4, .picture = try m.bitmap(.{ .width = 4, .height = 4, .color = clear, .mask = 0xff }) }}), of(4, 4, nothing));
    // A mask that ends early keeps from view what it has: its rows go from the bottom up, as the colors' do.
    const whole = try m.bitmap(.{ .width = 4, .height = 4, .bits = 24, .color = blue, .mask = 0xff });
    try expectPicture("half of the mask", try m.file(1, &.{.{ .width = 4, .height = 4, .bits = 24, .picture = whole[0 .. whole.len - 8] }}), .{ .width = 4, .height = 4, .top = blue, .bottom = nothing });
}

test "a picture of an icon file has the size that it has, whatever the directory says" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    // Both browsers take the directory's word, and show nothing where the picture is another; Firefox takes the picture's for a side of 256,
    // which is all that the directory can say of a larger one.
    try expectPicture("a PNG of 32 that says 16", try m.file(1, &.{.{ .width = 16, .height = 16, .picture = try m.png(32, 32, red) }}), of(32, 32, red));
    try expectPicture("a bitmap of 8 that says 16", try m.file(1, &.{.{ .width = 16, .height = 16, .picture = try m.bitmap(.{ .width = 8, .height = 8 }) }}), of(8, 8, red));
    try expectPicture("a PNG of 300 x 2 that says 256", try m.file(1, &.{.{ .width = 256, .height = 256, .picture = try m.png(300, 2, red) }}), of(300, 2, red));
    try expectPicture("an odd height", try m.file(1, &.{.{ .width = 4, .height = 4, .picture = try m.bitmap(.{ .width = 4, .height = 4, .says = 9 }) }}), of(4, 4, red));
}

test "an icon file with no picture in it is broken, and a picture that lies nowhere in the file is none" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    const good = try m.square(16, 32, green);
    try expectPicture("no bytes", "", null);
    try expectPicture("no entry", try m.file(1, &.{}), null);
    try expectPicture("another type", try m.file(3, &.{good}), null);
    const reserved = try m.file(1, &.{good});
    reserved[0] = 1;
    try expectPicture("no icon's first bytes", reserved, null);
    // More entries than there are, and then the pictures' bytes are read as one: Chrome shows 40 x 256 of nothing, Firefox no picture.
    const more = try m.file(1, &.{try m.square(1, 32, red)});
    more[4] = 9;
    try expectPicture("a directory that is cut", more, null);
    try expectPicture("a picture that is none", try m.file(1, &.{.{ .width = 32, .height = 32, .picture = &@as([200]u8, @splat(7)) }}), null);
    // A bitmap's own file header is not of an icon.
    try expectPicture("a whole BMP file", try m.file(1, &.{.{ .width = 2, .height = 2, .picture = "BM" ++ @as([68]u8, @splat(0)) }}), null);
    // An OS/2 header: icons have Windows' (Blink's BMPImageReader).
    try expectPicture("an OS/2 bitmap", try m.file(1, &.{.{ .width = 2, .height = 2, .picture = "\x0c\x00\x00\x00\x02\x00\x04\x00\x01\x00\x18\x00" ++ @as([40]u8, @splat(9)) }}), null);
    // An entry that points into the directory, behind the file, or at its last bytes is passed over: what is left is shown.
    const large = try m.square(32, 32, red);
    for ([_]u32{ 0, 37, 1 << 20, std.math.maxInt(u32) }) |offset| {
        var lost = large;
        lost.offset = offset;
        try expectPicture("one of two lies elsewhere", try m.file(1, &.{ lost, good }), of(16, 16, green));
        try expectPicture("the only one lies elsewhere", try m.file(1, &.{lost}), null);
    }
}

test "an icon whose picture ends early has its size, and the rows that are there" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    const file = try m.file(1, &.{try m.square(8, 32, green)});
    // 40 bytes of header, 8 rows of 32 bytes, 8 rows of 4 of the mask.
    const picture = file.len - (40 + 8 * 32 + 8 * 4);
    for (picture..file.len) |cut| {
        errdefer std.debug.print("cut at {d} of {d}\n", .{ cut, file.len });
        const status = try checks.expectSound(icon, file[0..cut], limits);
        if (cut < picture + 40) {
            try testing.expectEqual(null, status);
            continue;
        }
        const image = try icon.decode(testing.allocator, file[0..cut], limits);
        defer image.free(testing.allocator);
        const rows = @min((cut - picture - 40) / 32, 8);
        try testing.expectEqual(@as(platform.ImageDecodeStatus, if (rows == 8) .complete else .truncated), image.status);
        for (0..8) |row| try testing.expectEqual(if (row >= 8 - rows) green else nothing, image.pixels.slice()[row * 32 ..][0..4].*);
    }
}

test "a picture of an icon file that is larger than the limits is refused before any memory is asked for" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    const wide = try m.bitmap(.{ .width = 4, .height = 4 });
    std.mem.writeInt(u32, wide[4..8], 40_000, .little);
    std.mem.writeInt(u32, wide[8..12], 80_000, .little);
    const drawn = try m.png(4, 4, red);
    std.mem.writeInt(u32, drawn[16..20], 1 << 30, .big);
    var crc: std.hash.Crc32 = .init();
    crc.update(drawn[12..29]);
    std.mem.writeInt(u32, drawn[29..33], crc.final(), .big);
    for ([_][]const u8{ wide, drawn }) |picture| {
        const file = try m.file(1, &.{.{ .width = 4, .height = 4, .picture = picture }});
        try testing.expectError(error.TooLarge, icon.metadata(file, limits));
        try testing.expectError(error.TooLarge, icon.decode(.failing, file, limits));
    }
    const file = try m.file(1, &.{try m.square(16, 32, red)});
    try testing.expectError(error.TooLarge, icon.decode(.failing, file, .{ .max_dimension = 15, .max_pixels = 1 << 20 }));
    try testing.expectError(error.TooLarge, icon.metadata(file, .{ .max_dimension = 16, .max_pixels = 255 }));
}

test "an icon file asks for one picture's memory, however many pictures its directory names and wherever they lie" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    // As many entries as a directory can have, all of one picture's bytes.
    const entries = try m.arena.allocator().alloc(Entry, std.math.maxInt(u16));
    const at: u32 = @intCast(6 + 16 * entries.len);
    const picture = try m.bitmap(.{ .width = 64, .height = 64, .color = blue });
    for (entries, 0..) |*entry, i| entry.* = .{ .width = 64, .height = 64, .bits = if (i == 40_000) 33 else 32, .picture = if (i == 0) picture else "", .offset = at };
    const file = try m.file(1, entries);
    const room = try testing.allocator.alloc(u8, 64 * 64 * 4 + 1024);
    defer testing.allocator.free(room);
    var fixed: std.heap.FixedBufferAllocator = .init(room);
    const image = try icon.decode(fixed.allocator(), file, limits);
    try testing.expectEqual(blue, image.pixels.slice()[0..4].*);
}

test "each allocation of an icon's decode that fails is an OutOfMemory, with nothing left behind" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    try testing.expectEqual(1, try checks.sweepAllocations(icon, try m.file(1, &.{try m.square(16, 24, red)})));
    try testing.expect(try checks.sweepAllocations(icon, try m.file(1, &.{.{ .width = 8, .height = 8, .picture = try m.png(8, 8, red) }})) > 0);
}

/// Files with a thing each that goes wrong in its own way.
fn kinds(m: *Maker) ![5][]const u8 {
    return .{
        try m.file(1, &.{ try m.square(4, 32, red), try m.square(8, 32, green) }),
        try m.file(1, &.{.{ .width = 5, .height = 3, .bits = 24, .picture = try m.bitmap(.{ .width = 5, .height = 3, .bits = 24, .mask = 0x55 }) }}),
        try m.file(2, &.{.{ .width = 9, .height = 4, .bits = 4, .picture = try m.bitmap(.{ .width = 9, .height = 4, .bits = 4, .top = blue }) }}),
        try m.file(1, &.{.{ .width = 6, .height = 6, .picture = try m.bitmap(.{ .width = 6, .height = 6, .color = .{ 9, 9, 9, 0 }, .mask = 0xf0, .top_down = true }) }}),
        try m.file(1, &.{ .{ .width = 7, .height = 5, .picture = try m.png(7, 5, .{ 1, 2, 3, 77 }) }, try m.square(4, 1, red) }),
    };
}

test "the header and the pixels of an icon agree, and nothing of an earlier use of the memory shows, whole, cut and damaged" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    for (try kinds(&m), 0..) |file, which| {
        errdefer std.debug.print("file {d}\n", .{which});
        const bytes = try m.arena.allocator().dupe(u8, file);
        try testing.expectEqual(.complete, try checks.expectSound(icon, bytes, limits));
        for (0..bytes.len) |at| {
            errdefer std.debug.print("at {d}\n", .{at});
            _ = try checks.expectSound(icon, bytes[0..at], limits);
            for ([_]u8{ 0xff, 0x80, 0x01 }) |mask| {
                bytes[at] ^= mask;
                defer bytes[at] ^= mask;
                _ = try checks.expectSound(icon, bytes, .{ .max_dimension = 1 << 12, .max_pixels = 1 << 18 });
            }
        }
    }
}

test "mutated icon files: 6,000 of them" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var m: Maker = .{};
    defer m.deinit();
    const files = try kinds(&m);
    const became = try checks.mutateFiles(icon, &files, 6000, testing.random_seed);
    // Mutations that never reach the pixels, or never go wrong there, are no test.
    if (@min(became.whole, became.damaged, became.refused) >= 6000 / 20) return;
    std.debug.print("of 6,000 mutations {d} were drawn whole, {d} were damaged and {d} no picture\n", .{ became.whole, became.damaged, became.refused });
    return error.TestUnexpectedResult;
}

//! Image encoding through the platform protocol (docs/platform-protocol.md,
//! `image_encoding`): `platform.encodeImage` turns straight-alpha RGBA8 into
//! one file - PNG, which HTML 4.12.5.5 requires, JPEG or WebP, from
//! kit/image_encoding on every built-in platform. The files are read back with
//! the bound platform's own decoder (kit/image_decoding) and a PNG's chunks
//! checked by hand: signature, IHDR, sRGB, pHYs at 96 dpi, IDAT, IEND, each CRC.

const std = @import("std");
const platform = @import("platform");

const testing = std.testing;

const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 24 };

fn encode(allocator: std.mem.Allocator, width: u32, height: u32, pixels: []const u8) platform.ImageEncodeError![]const u8 {
    const file = try platform.encodeImage(allocator, platform.Str.from("image/png"), .{ .width = width, .height = height, .pixels = platform.Bytes.from(pixels) }, -1);
    return file.slice();
}

fn expectRoundTrip(width: u32, height: u32, pixels: []const u8) !void {
    const file = try encode(testing.allocator, width, height, pixels);
    defer testing.allocator.free(file);
    // A file says that there is transparency where there is some.
    const seen = for (0..pixels.len / 4) |i| {
        if (pixels[4 * i + 3] != 255) break false;
    } else true;
    try expectChunks(file, width, height, if (seen) 2 else 6);
    const image = try platform.decodeImage(testing.allocator, platform.Str.from("image/png"), platform.Bytes.from(file), limits);
    defer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual(width, image.width);
    try testing.expectEqual(height, image.height);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    try testing.expectEqualSlices(u8, pixels, image.pixels.slice());
}

/// The datastream's chunks, in order, each with a correct CRC.
fn expectChunks(file: []const u8, width: u32, height: u32, colour_type: u8) !void {
    try testing.expect(std.mem.startsWith(u8, file, "\x89PNG\r\n\x1a\n"));
    var at: usize = 8;
    var kinds: [8][4]u8 = undefined;
    var count: usize = 0;
    while (at < file.len) {
        const length = std.mem.readInt(u32, file[at..][0..4], .big);
        const kind = file[at + 4 ..][0..4];
        const data = file[at + 8 ..][0..length];
        const crc = std.mem.readInt(u32, file[at + 8 + length ..][0..4], .big);
        var expected = std.hash.Crc32.init();
        expected.update(kind);
        expected.update(data);
        try testing.expectEqual(expected.final(), crc);
        if (std.mem.eql(u8, kind, "IHDR")) {
            try testing.expectEqual(width, std.mem.readInt(u32, data[0..4], .big));
            try testing.expectEqual(height, std.mem.readInt(u32, data[4..8], .big));
            try testing.expectEqualSlices(u8, &.{ 8, colour_type, 0, 0, 0 }, data[8..13]);
        }
        if (std.mem.eql(u8, kind, "pHYs")) {
            // HTML 4.12.5.5: 96 dpi, as pixels per metre.
            try testing.expectEqual(@as(u32, 3780), std.mem.readInt(u32, data[0..4], .big));
            try testing.expectEqual(@as(u32, 3780), std.mem.readInt(u32, data[4..8], .big));
            try testing.expectEqual(@as(u8, 1), data[8]);
        }
        if (count < kinds.len) kinds[count] = kind.*;
        count += 1;
        at += 12 + length;
    }
    try testing.expectEqual(file.len, at);
    try testing.expectEqual(@as(usize, 5), count);
    for ([_]*const [4]u8{ "IHDR", "sRGB", "pHYs", "IDAT", "IEND" }, 0..) |kind, i| {
        try testing.expectEqualSlices(u8, kind, &kinds[i]);
    }
}

test "image_encoding is native on the testing platform: PNG, JPEG and WebP" {
    try testing.expectEqual(platform.Support.native, platform.capabilities.image_encoding);
    for ([_][]const u8{ "image/png", "image/jpeg", "image/webp" }) |essence| try testing.expect(platform.imageEncodingMimeTypeSupported(platform.Str.from(essence)));
    // Crane lowercases the type above the protocol: the query takes it as given.
    try testing.expect(!platform.imageEncodingMimeTypeSupported(platform.Str.from("IMAGE/PNG")));
    try testing.expect(!platform.imageEncodingMimeTypeSupported(platform.Str.from("image/gif")));
    try testing.expectError(error.UnsupportedFormat, platform.encodeImage(testing.allocator, platform.Str.from("image/gif"), .{ .width = 1, .height = 1, .pixels = platform.Bytes.from(&[_]u8{ 0, 0, 0, 0 }) }, 0.5));
}

/// A picture with slopes, edges and, where `see_through`, every transparency.
fn drawn(width: usize, height: usize, see_through: bool) ![]u8 {
    const pixels = try testing.allocator.alloc(u8, width * height * 4);
    for (0..height) |y| for (0..width) |x| {
        const box = (x / 24 + y / 24) % 3 == 0;
        pixels[(y * width + x) * 4 ..][0..4].* = .{
            if (box) 200 else @intCast(x * 255 / width),
            if (box) 30 else @intCast(y * 255 / height),
            if (box) 60 else 128,
            if (see_through) @intCast((x + y) * 255 / (width + height)) else 255,
        };
    };
    return pixels;
}

/// The file of `pixels` in the type `essence`, and how far each of its samples is from what it was: on average, in 255ths.
fn lossy(essence: []const u8, width: u32, height: u32, pixels: []const u8, quality: f64, on_black: bool) !struct { len: usize, off: f64 } {
    const file = try platform.encodeImage(testing.allocator, platform.Str.from(essence), .{ .width = width, .height = height, .pixels = platform.Bytes.from(pixels) }, quality);
    defer testing.allocator.free(file.slice());
    const image = try platform.decodeImage(testing.allocator, platform.Str.from(essence), file, limits);
    defer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual(width, image.width);
    try testing.expectEqual(height, image.height);
    try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
    var off: u64 = 0;
    for (0..pixels.len / 4) |i| {
        const was = pixels[4 * i ..][0..4];
        const is = image.pixels.slice()[4 * i ..][0..4];
        if (on_black) try testing.expectEqual(255, is[3]);
        for (0..3) |k| {
            // What nobody can see is not compared.
            const seen: u32 = if (on_black) (@as(u32, was[k]) * was[3] + 127) / 255 else if (was[3] < 8) is[k] else was[k];
            off += @abs(@as(i64, seen) - is[k]);
        }
        if (!on_black) off += @abs(@as(i64, was[3]) - is[3]);
    }
    return .{ .len = file.slice().len, .off = @as(f64, @floatFromInt(off)) / @as(f64, @floatFromInt(pixels.len)) };
}

test "a JPEG and a WebP have what the picture had, better and larger with a higher quality" {
    for ([_][2]u32{ .{ 1, 1 }, .{ 17, 9 }, .{ 320, 200 } }) |size| {
        const pixels = try drawn(size[0], size[1], false);
        defer testing.allocator.free(pixels);
        for ([_][]const u8{ "image/jpeg", "image/webp" }) |essence| {
            errdefer std.debug.print("{s} {any}\n", .{ essence, size });
            const low = try lossy(essence, size[0], size[1], pixels, 0.1, false);
            const usual = try lossy(essence, size[0], size[1], pixels, -1, false);
            const high = try lossy(essence, size[0], size[1], pixels, 1, false);
            try testing.expect(usual.off < 6);
            try testing.expect(high.off < 1.5);
            if (size[0] < 100) continue;
            try testing.expect(low.len < usual.len and usual.off < low.off and high.off < usual.off);
        }
    }
}

test "a WebP of the highest quality is the picture itself, and keeps what is transparent" {
    const pixels = try drawn(120, 90, true);
    defer testing.allocator.free(pixels);
    try testing.expectEqual(0, (try lossy("image/webp", 120, 90, pixels, 1, false)).off);
    try testing.expect((try lossy("image/webp", 120, 90, pixels, 0.9, false)).off < 6);
}

test "a JPEG has no transparency: its picture stands on black (HTML 4.12.5.5)" {
    const pixels = try drawn(120, 90, true);
    defer testing.allocator.free(pixels);
    try testing.expect((try lossy("image/jpeg", 120, 90, pixels, 0.95, true)).off < 3);
}

test "a JPEG and a WebP that cannot be are refused, and one that has no memory leaves none behind" {
    const pixels = try drawn(64, 64, true);
    defer testing.allocator.free(pixels);
    for ([_][]const u8{ "image/jpeg", "image/webp" }) |essence| {
        const mime = platform.Str.from(essence);
        const max: u32 = if (essence[6] == 'j') 65_500 else 16_383;
        for ([_][2]u32{ .{ 0, 1 }, .{ 1, 0 }, .{ max + 1, 1 }, .{ 1, max + 1 } }) |size| {
            try testing.expectError(error.TooLarge, platform.encodeImage(testing.failing_allocator, mime, .{ .width = size[0], .height = size[1], .pixels = platform.Bytes.from("") }, -1));
        }
        try testing.expectError(error.UnsupportedFormat, platform.encodeImage(testing.failing_allocator, mime, .{ .width = 64, .height = 65, .pixels = platform.Bytes.from(pixels) }, -1));
        for ([_]f64{ 0.5, 1 }) |quality| {
            var fails_at: usize = 0;
            while (true) : (fails_at += 1) {
                var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = fails_at });
                const file = platform.encodeImage(failing.allocator(), mime, .{ .width = 64, .height = 64, .pixels = platform.Bytes.from(pixels) }, quality) catch |err| {
                    try testing.expectEqual(error.OutOfMemory, err);
                    continue;
                };
                failing.allocator().free(file.slice());
                break;
            }
            try testing.expect(fails_at > 1);
        }
    }
}

test "a 1x1 image round-trips, transparent and opaque" {
    try expectRoundTrip(1, 1, &.{ 0, 0, 0, 0 });
    try expectRoundTrip(1, 1, &.{ 12, 34, 56, 255 });
    try expectRoundTrip(1, 1, &.{ 255, 255, 255, 1 });
}

test "odd widths and heights round-trip: every stride, every row filter" {
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    for ([_][2]u32{ .{ 3, 1 }, .{ 1, 7 }, .{ 5, 3 }, .{ 7, 9 }, .{ 33, 17 }, .{ 300, 150 } }) |size| {
        const pixels = try testing.allocator.alloc(u8, @as(usize, size[0]) * size[1] * 4);
        defer testing.allocator.free(pixels);
        // Noise, a gradient and flat runs, so each filter type wins some row.
        for (pixels, 0..) |*byte, i| {
            const row = i / (@as(usize, size[0]) * 4);
            byte.* = switch (row % 3) {
                0 => random.int(u8),
                1 => @truncate(i),
                else => 0x80,
            };
        }
        try expectRoundTrip(size[0], size[1], pixels);
    }
}

test "a canvas's default bitmap - 300x150 transparent black - round-trips" {
    const pixels = try testing.allocator.alloc(u8, 300 * 150 * 4);
    defer testing.allocator.free(pixels);
    @memset(pixels, 0);
    try expectRoundTrip(300, 150, pixels);
    @memset(pixels, 0xff);
    try expectRoundTrip(300, 150, pixels);
}

test "a large image's file is smaller than its pixels: the stream is compressed" {
    const width = 512;
    const height = 256;
    const pixels = try testing.allocator.alloc(u8, width * height * 4);
    defer testing.allocator.free(pixels);
    for (0..height) |y| for (0..width) |x| {
        const p = pixels[(y * width + x) * 4 ..][0..4];
        p.* = .{ @truncate(x), @truncate(y), 0x40, 0xff };
    };
    const file = try encode(testing.allocator, width, height, pixels);
    defer testing.allocator.free(file);
    try testing.expect(file.len < pixels.len / 10);
    try expectRoundTrip(width, height, pixels);
}

test "dimensions PNG cannot hold are TooLarge, refused before anything is allocated" {
    // The failing allocator turns any allocation into OutOfMemory: TooLarge
    // shows the size was refused first.
    const none = testing.failing_allocator;
    try testing.expectError(error.TooLarge, encode(none, 1 << 31, 1, &.{}));
    try testing.expectError(error.TooLarge, encode(none, 1, 1 << 31, &.{}));
    // The largest dimensions PNG holds are not too large for the format:
    // pixels that cannot be theirs are refused, still before allocating.
    try testing.expectError(error.UnsupportedFormat, encode(none, (1 << 31) - 1, (1 << 31) - 1, &.{}));
    try testing.expectError(error.TooLarge, encode(none, 0, 1, &.{}));
    try testing.expectError(error.TooLarge, encode(none, 1, 0, &.{}));
    // Pixels of the wrong length are refused too, before any allocation.
    try testing.expectError(error.UnsupportedFormat, encode(none, 2, 2, &.{ 0, 0, 0, 0 }));
}

test "an allocation that fails mid-encode is OutOfMemory and leaks nothing" {
    const pixels: [64]u8 = @splat(0x7f);
    var fail_index: usize = 0;
    while (fail_index < 32) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        const result = encode(failing.allocator(), 4, 4, &pixels);
        if (result) |file| {
            failing.allocator().free(file);
            break;
        } else |err| try testing.expectEqual(error.OutOfMemory, err);
    }
    try testing.expect(fail_index < 32);
}

/// A picture whose rows are made as they are asked for: some at a time, in memory that the next ones have again.
const Made = struct {
    width: u32,
    height: u32,
    /// Of whom the rows are copies; null: they are `line`'s own.
    of: ?[]const u8 = null,
    memory: []u8,
    /// How many rows were given, and how many are given before there is no memory.
    given: u32 = 0,
    most: u32 = std.math.maxInt(u32),
    random: std.Random.DefaultPrng = .init(717),

    fn source(self: *Made, is_opaque: bool) platform.RowSource {
        return .{ .context = self, .rowsFrom = rowsFrom, .is_opaque = is_opaque };
    }

    fn rowsFrom(context: *anyopaque, y: u32) callconv(.c) platform.Bytes {
        const self: *Made = @ptrCast(@alignCast(context));
        // In order, and none twice.
        if (y != self.given or y >= self.most) return .empty;
        const stride = self.width * 4;
        const count = @min(self.height - y, 1 + self.random.random().uintLessThan(u32, @intCast(self.memory.len / stride)));
        @memset(self.memory, 0xaa);
        for (0..count) |i| {
            const row = self.memory[i * stride ..][0..stride];
            if (self.of) |all| @memcpy(row, all[(y + i) * stride ..][0..stride]) else for (0..self.width) |x| {
                row[4 * x ..][0..4].* = if ((y + i) % 20 < 12 and x * 7 % 23 < 9) .{ 20, 20, 20, 255 } else .{ 255, 255, 255, 255 };
            }
        }
        self.given += count;
        return .from(self.memory[0 .. count * stride]);
    }
};

const mimes = [_][]const u8{ "image/png", "image/jpeg", "image/webp" };

test "a picture whose rows are made as they are asked for has the same file as one that is there whole" {
    var memory: [7 * 97 * 4]u8 = undefined;
    for ([_]bool{ true, false }) |see_through| {
        const pixels = try drawn(97, 61, see_through);
        defer testing.allocator.free(pixels);
        for (mimes) |essence| {
            errdefer std.debug.print("{s}, see-through {}\n", .{ essence, see_through });
            const whole = try platform.encodeImage(testing.allocator, .from(essence), .{ .width = 97, .height = 61, .pixels = .from(pixels) }, 0.8);
            defer testing.allocator.free(whole.slice());
            var made: Made = .{ .width = 97, .height = 61, .of = pixels, .memory = &memory };
            const file = try platform.encodeImage(testing.allocator, .from(essence), .{ .width = 97, .height = 61, .rows = &made.source(!see_through) }, 0.8);
            defer testing.allocator.free(file.slice());
            try testing.expectEqual(61, made.given);
            try testing.expectEqualSlices(u8, whole.slice(), file.slice());
            // Where the rows end in the middle there was no memory for them, and nothing is left behind.
            var short: Made = .{ .width = 97, .height = 61, .of = pixels, .memory = &memory, .most = 30 };
            try testing.expectError(error.OutOfMemory, platform.encodeImage(testing.allocator, .from(essence), .{ .width = 97, .height = 61, .rows = &short.source(false) }, 0.8));
        }
    }
}

test "a page's picture of any length needs memory for its file, and none for its pixels" {
    // 40,000 rows, 160 MB of pixels.
    const width = 1000;
    const memory = try testing.allocator.alloc(u8, 64 * width * 4);
    defer testing.allocator.free(memory);
    for (mimes[0..2]) |essence| {
        errdefer std.debug.print("{s}\n", .{essence});
        var made: Made = .{ .width = width, .height = 40_000, .memory = memory };
        var counted: Counted = .{ .child = testing.allocator };
        const file = try platform.encodeImage(counted.allocator(), .from(essence), .{ .width = width, .height = 40_000, .rows = &made.source(true) }, 0.5);
        defer counted.allocator().free(file.slice());
        try testing.expectEqual(40_000, made.given);
        errdefer std.debug.print("{d} bytes at most, a file of {d}\n", .{ counted.most, file.slice().len });
        try testing.expect(counted.most < 4 * file.slice().len + (4 << 20));
        try testing.expect(counted.most < 40 << 20);
    }
}

/// How much of `child`'s memory was in use at once.
const Counted = struct {
    child: std.mem.Allocator,
    now: usize = 0,
    most: usize = 0,

    fn allocator(self: *Counted) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn count(self: *Counted, before: usize, after: usize) void {
        self.now = self.now + after - before;
        self.most = @max(self.most, self.now);
    }
    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, at: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        const got = self.child.rawAlloc(len, alignment, at) orelse return null;
        self.count(0, len);
        return got;
    }
    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) bool {
        const self: *Counted = @ptrCast(@alignCast(context));
        if (!self.child.rawResize(memory, alignment, len, at)) return false;
        self.count(memory.len, len);
        return true;
    }
    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) ?[*]u8 {
        const self: *Counted = @ptrCast(@alignCast(context));
        const got = self.child.rawRemap(memory, alignment, len, at) orelse return null;
        self.count(memory.len, len);
        return got;
    }
    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, at: usize) void {
        const self: *Counted = @ptrCast(@alignCast(context));
        self.child.rawFree(memory, alignment, at);
        self.count(memory.len, 0);
    }
};

/// The first chunk of a PNG that has `name`, its data.
fn chunkOf(png: []const u8, name: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, png, name) orelse return error.NoChunk;
    return png[at + 4 ..][0..std.mem.readInt(u32, png[at - 4 ..][0..4], .big)];
}

test "a PNG in Display P3 says so twice, and is read so by either (GitHub #2011)" {
    if (platform.capabilities.image_encoding == .unsupported or platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    const red = [4]u8{ 234, 51, 35, 255 };
    const file = try platform.encodeImage(testing.allocator, .from("image/png"), .{ .width = 1, .height = 1, .pixels = .from(&red), .space = .display_p3 }, -1);
    defer testing.allocator.free(file.slice());
    // H.273's four numbers; without them the profile, for a chunk whose name was changed has a bad sum; and without both the numbers are sRGB's.
    try testing.expectEqualSlices(u8, &.{ 12, 13, 0, 1 }, try chunkOf(file.slice(), "cICP"));
    const own = try testing.allocator.dupe(u8, file.slice());
    defer testing.allocator.free(own);
    for ([_]platform.ImageSpace{ .display_p3, .display_p3, .srgb }, [_][]const u8{ "", "cICP", "iCCP" }) |space, unnamed| {
        if (unnamed.len != 0) own[std.mem.indexOf(u8, own, unnamed).?] = 'x';
        const image = try platform.decodeImage(testing.allocator, .from("image/png"), .from(own), .{ .max_dimension = 1, .max_pixels = 1, .colors = .srgb_or_p3 });
        defer image.free(testing.allocator);
        try testing.expectEqual(space, image.space);
        try testing.expectEqualSlices(u8, &red, image.pixels.slice());
    }
}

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

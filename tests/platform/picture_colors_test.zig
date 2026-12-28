//! The colours that a picture's file says its numbers are (GitHub #2011): files of one colour in Display P3, made by others (fixtures/colors/README.md), decoded for who takes
//! sRGB alone, for who takes Display P3 too, and for who wants the numbers as they stand there. What a profile may say and how it may be damaged is tested where it is read
//! (kit/image_colors).
const std = @import("std");
const platform = @import("platform");
const testing = std.testing;

/// The red of sRGB, in Display P3 (CSS Color 4 10.1): any other red of those numbers is a paler one.
const red = [4]u8{ 234, 51, 35, 255 };

/// A file, and how far what it was packed with may be off.
const File = struct { mime: []const u8, bytes: []const u8, by: u8 };

const files = [_]File{
    .{ .mime = "image/png", .bytes = @embedFile("fixtures/colors/profile.png"), .by = 0 },
    .{ .mime = "image/png", .bytes = @embedFile("fixtures/colors/numbers.png"), .by = 0 },
    .{ .mime = "image/jpeg", .bytes = @embedFile("fixtures/colors/profile.jpg"), .by = 2 },
    .{ .mime = "image/webp", .bytes = @embedFile("fixtures/colors/profile.webp"), .by = 3 },
    .{ .mime = "image/avif", .bytes = @embedFile("fixtures/colors/numbers.avif"), .by = 3 },
};

/// The middle pixel, what its numbers are, and whether they are others than the file's.
const Seen = struct { pixel: [4]u8, space: platform.ImageSpace, converted: bool };

fn decoded(mime: []const u8, file: []const u8, takes: platform.ImageLimits.Colors) !Seen {
    const image = try platform.decodeImage(testing.allocator, .from(mime), .from(file), .{ .max_dimension = 1 << 10, .max_pixels = 1 << 20, .colors = takes });
    defer image.free(testing.allocator);
    try testing.expectEqual(.complete, image.status);
    try testing.expectEqual([2]u32{ 16, 16 }, [2]u32{ image.width, image.height });
    return .{ .pixel = image.pixels.slice()[4 * (16 * 8 + 8) ..][0..4].*, .space = image.space, .converted = image.converted };
}

fn expectNear(want: [4]u8, got: [4]u8, by: u8) !void {
    for (want, got) |a, b| if (@max(a, b) - @min(a, b) > by) {
        std.debug.print("{any}, not {any}\n", .{ got, want });
        return error.TestUnexpectedResult;
    };
}

test "a picture that says that it is in Display P3" {
    if (platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    for (files) |file| {
        errdefer std.debug.print("{s}, {d} bytes\n", .{ file.mime, file.bytes.len });
        // Who takes it has the numbers of the file, and who does not has sRGB's red.
        const own = try decoded(file.mime, file.bytes, .srgb_or_p3);
        try testing.expectEqual(.display_p3, own.space);
        try testing.expect(!own.converted);
        try expectNear(red, own.pixel, file.by);
        const nearest = try decoded(file.mime, file.bytes, .srgb);
        try testing.expectEqual(.srgb, nearest.space);
        try testing.expect(nearest.converted);
        // (A little more or less of a green or a blue that there is nearly nothing of is much of its number.)
        try expectNear(.{ 255, 0, 0, 255 }, nearest.pixel, 1 + 8 * file.by);
        const stored = try decoded(file.mime, file.bytes, .as_in_file);
        try testing.expectEqual(.srgb, stored.space);
        try testing.expect(!stored.converted);
        try testing.expectEqual(own.pixel, stored.pixel);
    }
}

test "a picture that says nothing of its colours is sRGB's, whoever asks" {
    if (platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    // The four numbers under another name, which nobody knows: PNG 13.3, a chunk with a sum that is wrong is no chunk.
    var file = files[1].bytes[0..].*;
    file[std.mem.indexOf(u8, &file, "cICP").?] = 'x';
    for (std.enums.values(platform.ImageLimits.Colors)) |takes| {
        const own = try decoded("image/png", &file, takes);
        try testing.expectEqual(Seen{ .pixel = red, .space = .srgb, .converted = false }, own);
    }
}

fn decodeOnce(allocator: std.mem.Allocator, file: File, takes: platform.ImageLimits.Colors) !void {
    const image = try platform.decodeImage(allocator, .from(file.mime), .from(file.bytes), .{ .max_dimension = 1 << 10, .max_pixels = 1 << 20, .colors = takes });
    image.free(allocator);
}

test "without memory to find out its colours a picture is an OutOfMemory, and none in the wrong ones" {
    if (platform.capabilities.image_decoding == .unsupported) return error.SkipZigTest;
    for (files) |file| try testing.checkAllAllocationFailures(testing.allocator, decodeOnce, .{ file, .srgb });
}

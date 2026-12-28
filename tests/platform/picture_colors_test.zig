//! The colours that a picture's file says its numbers are (GitHub #2011): a PNG, a JPEG and a WebP of one colour with the profile of Display P3 in them, decoded for who
//! takes sRGB alone and for who takes Display P3 too. What a profile may say and how it may be damaged is tested where it is read (kit/image_colors).
const std = @import("std");
const platform = @import("platform");
const testing = std.testing;

const limits: platform.ImageLimits = .{ .max_dimension = 1 << 10, .max_pixels = 1 << 20 };
const width = 16;
const height = 16;

/// The red of sRGB, in Display P3 (CSS Color 4 10.1): any other red of those numbers is a paler one.
const red = [4]u8{ 234, 51, 35, 255 };

fn encoded(mime: []const u8, space: platform.ImageSpace) ![]const u8 {
    var pixels: [width * height][4]u8 = @splat(red);
    const file = try platform.encodeImage(testing.allocator, .from(mime), .{ .width = width, .height = height, .pixels = .from(std.mem.sliceAsBytes(&pixels)), .space = space }, 1);
    return file.slice();
}

/// The middle pixel, and what its numbers are.
fn decoded(mime: []const u8, file: []const u8, takes: platform.ImageLimits.Colors) !struct { [4]u8, platform.ImageSpace } {
    var its = limits;
    its.colors = takes;
    const image = try platform.decodeImage(testing.allocator, .from(mime), .from(file), its);
    defer image.free(testing.allocator);
    try testing.expectEqual(.complete, image.status);
    return .{ image.pixels.slice()[4 * (width * 8 + 8) ..][0..4].*, image.space };
}

fn expectNear(want: [4]u8, got: [4]u8, by: u8) !void {
    for (want, got) |a, b| if (@max(a, b) - @min(a, b) > by) {
        std.debug.print("{any}, not {any}\n", .{ got, want });
        return error.TestUnexpectedResult;
    };
}

/// `file` says Display P3: who takes it has the numbers of the file, and who does not has sRGB's red.
fn expectWide(mime: []const u8, file: []const u8, by: u8) !void {
    const own, const space = try decoded(mime, file, .srgb_or_p3);
    try testing.expectEqual(.display_p3, space);
    try expectNear(red, own, by);
    const nearest, const other = try decoded(mime, file, .srgb);
    try testing.expectEqual(.srgb, other);
    try expectNear(.{ 255, 0, 0, 255 }, nearest, 4 * by);
}

/// The first chunk of a PNG that has `name`, its data.
fn chunkOf(png: []const u8, name: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, png, name) orelse return error.NoChunk;
    return png[at + 4 ..][0..std.mem.readInt(u32, png[at - 4 ..][0..4], .big)];
}

/// The profile that Crane writes into a PNG: behind its name, the way it is packed, and the seven bytes before and the four behind one stored block.
fn profileOf(png: []const u8) ![]const u8 {
    const chunk = try chunkOf(png, "iCCP");
    const begins = "Display P3\x00\x00".len + 7;
    return chunk[begins .. chunk.len - 4];
}

test "a PNG in Display P3 says so twice, and is read so by either" {
    if (platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    const file = try encoded("image/png", .display_p3);
    defer testing.allocator.free(file);
    try testing.expectEqualSlices(u8, &.{ 12, 13, 0, 1 }, try chunkOf(file, "cICP"));
    try expectWide("image/png", file, 1);
    // Without the four numbers, by its profile: a chunk that is not of its kind any more has a bad sum, and is no chunk.
    const one = try testing.allocator.dupe(u8, file);
    defer testing.allocator.free(one);
    one[std.mem.indexOf(u8, one, "cICP").?] = 'x';
    try expectWide("image/png", one, 1);
    // Without both its numbers are sRGB's.
    one[std.mem.indexOf(u8, one, "iCCP").?] = 'x';
    const plain, const space = try decoded("image/png", one, .srgb_or_p3);
    try testing.expectEqual(red, plain);
    try testing.expectEqual(.srgb, space);
}

test "a JPEG and a WebP with the profile of Display P3" {
    if (platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    const png = try encoded("image/png", .display_p3);
    defer testing.allocator.free(png);
    const profile = try profileOf(png);
    try testing.expectEqualStrings("acsp", profile[36..40]);
    var file: std.ArrayList(u8) = .empty;
    defer file.deinit(testing.allocator);
    {
        // Behind the first marker, as one part of one.
        const jpeg = try encoded("image/jpeg", .srgb);
        defer testing.allocator.free(jpeg);
        const name = "ICC_PROFILE\x00\x01\x01";
        try file.appendSlice(testing.allocator, jpeg[0..2]);
        try file.appendSlice(testing.allocator, "\xff\xe2");
        try file.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToBig(u16, @intCast(2 + name.len + profile.len))));
        try file.appendSlice(testing.allocator, name);
        try file.appendSlice(testing.allocator, profile);
        try file.appendSlice(testing.allocator, jpeg[2..]);
        try expectWide("image/jpeg", file.items, 3);
    }
    {
        // The simple file's own chunk behind a header that says that there is a profile, and that.
        const webp = try encoded("image/webp", .srgb);
        defer testing.allocator.free(webp);
        file.clearRetainingCapacity();
        try file.appendSlice(testing.allocator, "RIFF\x00\x00\x00\x00WEBPVP8X\x0a\x00\x00\x00\x20\x00\x00\x00");
        try file.appendSlice(testing.allocator, &.{ width - 1, 0, 0, height - 1, 0, 0 });
        try file.appendSlice(testing.allocator, "ICCP");
        try file.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToLittle(u32, @intCast(profile.len))));
        try file.appendSlice(testing.allocator, profile);
        if (profile.len % 2 != 0) try file.append(testing.allocator, 0);
        try file.appendSlice(testing.allocator, webp[12..]);
        std.mem.writeInt(u32, file.items[4..8], @intCast(file.items.len - 8), .little);
        try expectWide("image/webp", file.items, 4);
    }
}

test "a picture without a profile is sRGB's, whoever asks" {
    if (platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for ([_][]const u8{ "image/png", "image/jpeg", "image/webp" }) |mime| {
        const file = try encoded(mime, .srgb);
        defer testing.allocator.free(file);
        for ([_]platform.ImageLimits.Colors{ .srgb, .srgb_or_p3 }) |takes| {
            const got, const space = try decoded(mime, file, takes);
            try testing.expectEqual(.srgb, space);
            try expectNear(red, got, 4);
        }
    }
}

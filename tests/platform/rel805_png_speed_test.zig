//! What GitHub #660 and #1175 made of the PNG decoder: its header walk leaves
//! the image data alone, and rows undone many bytes at a time, some of them
//! where the pixels will stand, are the rows that the specification's own
//! equations give.

const std = @import("std");
const platform = @import("platform");
const Used = @import("rel805_used_memory.zig").Used;

const testing = std.testing;
const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 24 };
const signature = "\x89PNG\r\n\x1a\n";

fn chunk(out: *std.ArrayList(u8), kind: *const [4]u8, data: []const u8) !void {
    try out.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(data.len))));
    try out.appendSlice(testing.allocator, kind);
    try out.appendSlice(testing.allocator, data);
    var crc: std.hash.Crc32 = .init();
    crc.update(kind);
    crc.update(data);
    try out.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, crc.final())));
}

fn header(out: *std.ArrayList(u8), width: u32, height: u32, color: u8) !void {
    try out.appendSlice(testing.allocator, signature);
    var data: [13]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 8, color, 0, 0, 0 };
    std.mem.writeInt(u32, data[0..4], width, .big);
    std.mem.writeInt(u32, data[4..8], height, .big);
    try chunk(out, "IHDR", &data);
}

test "the header walk of a PNG reads nothing of its image data (GitHub #1175)" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    // The first IDAT chunk's length and type end at the end of a page of
    // memory, and its data stand on one that nothing may read.
    const page = std.heap.pageSize();
    const pages = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_max), 2 * page);
    defer std.heap.page_allocator.free(pages);
    var head: std.ArrayList(u8) = .empty;
    defer head.deinit(testing.allocator);
    try header(&head, 640, 427, 6);
    try head.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(page - 8))));
    try head.appendSlice(testing.allocator, "IDAT");
    const bytes = pages[page - head.items.len ..];
    @memcpy(bytes[0..head.items.len], head.items);
    const data: *align(std.heap.page_size_min) anyopaque = @ptrCast(@alignCast(&pages[page]));
    try testing.expectEqual(0, std.c.mprotect(data, page, .{}));
    defer _ = std.c.mprotect(data, page, .{ .READ = true, .WRITE = true });
    const metadata = try platform.decodeImageMetadata(platform.Str.from("image/png"), platform.Bytes.from(bytes), limits);
    try testing.expectEqual(640, metadata.width);
    try testing.expectEqual(427, metadata.height);
}

/// 9.4's PaethPredictor, as the specification writes it.
fn paeth(a: i32, b: i32, c: i32) i32 {
    const p = a + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    return if (pb <= pc) b else c;
}

test "every filter, on rows of every colour type and any width, whole and cut" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const allocator = testing.allocator;
    // A page never reads what was in the memory of its pixels before.
    var used: Used = .{ .child = testing.allocator };
    const memory = used.allocator();
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var palette: [256 * 3]u8 = undefined;
    random.bytes(&palette);
    for (0..60) |turn| {
        const color: u8 = ([_]u8{ 0, 2, 3, 4, 6 })[turn % 5];
        const channels: usize = switch (color) {
            0, 3 => 1,
            2 => 3,
            4 => 2,
            else => 4,
        };
        const width = random.uintAtMost(u32, 60) + 1;
        const height = random.uintAtMost(u32, 30) + 1;
        const stride = width * channels;
        // The samples, and what PNG 9.2 makes of them.
        const samples = try allocator.alloc(u8, stride * height);
        defer allocator.free(samples);
        random.bytes(samples);
        const filtered = try allocator.alloc(u8, (stride + 1) * height);
        defer allocator.free(filtered);
        for (0..height) |y| {
            const filter = random.uintAtMost(u8, 4);
            filtered[y * (stride + 1)] = filter;
            for (0..stride) |x| {
                const a: i32 = if (x >= channels) samples[y * stride + x - channels] else 0;
                const b: i32 = if (y > 0) samples[(y - 1) * stride + x] else 0;
                const c: i32 = if (x >= channels and y > 0) samples[(y - 1) * stride + x - channels] else 0;
                const predicted = switch (filter) {
                    0 => 0,
                    1 => a,
                    2 => b,
                    3 => @divFloor(a + b, 2),
                    else => paeth(a, b, c),
                };
                filtered[y * (stride + 1) + 1 + x] = samples[y * stride + x] -% @as(u8, @intCast(predicted));
            }
        }
        // Stored blocks: what is cut off is then counted in whole rows.
        var stream: std.ArrayList(u8) = .empty;
        defer stream.deinit(allocator);
        try stream.appendSlice(allocator, &.{ 0x78, 0x01 });
        const len: u16 = @intCast(filtered.len);
        try stream.append(allocator, 1);
        try stream.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToLittle(u16, len)));
        try stream.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~len)));
        try stream.appendSlice(allocator, filtered);
        try stream.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, std.hash.Adler32.hash(filtered))));
        var file: std.ArrayList(u8) = .empty;
        defer file.deinit(allocator);
        try header(&file, width, height, color);
        if (color == 3) try chunk(&file, "PLTE", &palette);
        // In one IDAT chunk, or in several.
        const data_at = file.items.len + 8;
        const parts = if (turn % 3 == 0) 1 + random.uintAtMost(usize, 3) else 1;
        var from: usize = 0;
        for (0..parts) |part| {
            const to = if (part + 1 == parts) stream.items.len else from + random.uintAtMost(usize, stream.items.len - from);
            try chunk(&file, "IDAT", stream.items[from..to]);
            from = to;
        }
        try chunk(&file, "IEND", "");
        const rows_left = random.uintAtMost(u32, height);
        const cut = data_at + 7 + rows_left * (stride + 1) + random.uintAtMost(usize, stride);
        const sizes = [_]struct { usize, u32 }{ .{ file.items.len, height }, .{ @min(cut, file.items.len), rows_left } };
        for (sizes[0..if (parts == 1) 2 else 1]) |size| {
            const bytes, const rows = size;
            const image = try platform.decodeImage(memory, platform.Str.from("image/png"), platform.Bytes.from(file.items[0..bytes]), limits);
            defer memory.free(image.pixels.slice());
            try testing.expectEqual(width, image.width);
            try testing.expectEqual(height, image.height);
            // Every row there is all of the image, whatever is missing after it.
            const expected_status: platform.ImageDecodeStatus = if (bytes == file.items.len or rows == height) .complete else .truncated;
            try testing.expectEqual(expected_status, image.status);
            const pixels = image.pixels.slice();
            for (0..height) |y| for (0..width) |x| {
                const s = samples[(y * width + x) * channels ..];
                const expected: [4]u8 = if (y >= rows) @splat(0) else switch (color) {
                    0 => .{ s[0], s[0], s[0], 255 },
                    2 => .{ s[0], s[1], s[2], 255 },
                    3 => palette[@as(usize, s[0]) * 3 ..][0..3].* ++ [1]u8{255},
                    4 => .{ s[0], s[0], s[0], s[1] },
                    else => s[0..4].*,
                };
                try testing.expectEqual(expected, pixels[(y * width + x) * 4 ..][0..4].*);
            };
        }
    }
}

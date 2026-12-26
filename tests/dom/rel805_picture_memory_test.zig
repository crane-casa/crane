//! What a page's pictures keep (GitHub #1175): a document's list of available
//! images has room for so many bytes of those that nothing else holds, a
//! Browser for so many decoded pixels, and the engine is told of what the
//! elements hold. Before, the list held every picture that the document ever
//! loaded, with its pixels, until the document ended.

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
const images = dom.style.engine.available_images;

const testing = std.testing;

const width = 100;

/// A whole bitmap of `width` x 1 pixels, whose first byte of blue is `mark`:
/// 24 bits a pixel, which is whole words in a row of these.
fn bitmap(allocator: std.mem.Allocator, mark: u8) ![]u8 {
    const file = try allocator.alloc(u8, file_bytes);
    @memset(file, 0);
    @memcpy(file[0..2], "BM");
    std.mem.writeInt(u32, file[2..6], @intCast(file.len), .little);
    std.mem.writeInt(u32, file[10..14], 54, .little);
    std.mem.writeInt(u32, file[14..18], 40, .little);
    std.mem.writeInt(i32, file[18..22], width, .little);
    std.mem.writeInt(i32, file[22..26], 1, .little);
    std.mem.writeInt(u16, file[26..28], 1, .little);
    std.mem.writeInt(u16, file[28..30], 24, .little);
    file[54] = mark;
    return file;
}

/// A picture as an img has it once it is loaded: its size and its bytes.
fn picture(mark: u8, memory: ?*runtime.gc.ExternalMemory) !*images.Image {
    const allocator = testing.allocator;
    const file = try bitmap(allocator, mark);
    defer allocator.free(file);
    const encoded = try images.Encoded.create(allocator, file, "image/bmp");
    defer encoded.release();
    return images.Image.create(allocator, .{ .width = width, .height = 1, .cors_same_origin = true, .encoded = encoded, .memory = memory });
}

/// The bytes of its file and the file's type, and of its pixels.
const file_bytes = 54 + width * 3;
const pixel_bytes = width * 4;

fn keyOf(buffer: *[32]u8, n: usize) images.Key {
    return .{ .url = std.fmt.bufPrint(buffer, "https://a.test/{d}.bmp", .{n}) catch unreachable };
}

test "the list keeps of the pictures that nothing holds the last ones let go of, as many as it has room for" {
    var list: images.Cache = .init(testing.allocator);
    defer list.deinit();
    list.most_unheld = 3 * file_bytes + 10;
    var name: [32]u8 = undefined;
    // One is held all the time, and takes no room.
    const held = try picture(200, null);
    defer held.release();
    try list.put(keyOf(&name, 1000), held);
    for (0..10) |n| {
        const one = try picture(@intCast(n), null);
        try list.put(keyOf(&name, n), one);
        one.release();
        try testing.expect(list.unheld_bytes <= list.most_unheld);
    }
    try testing.expectEqual(3 * file_bytes, list.unheld_bytes);
    for (0..10) |n| try testing.expectEqual(n >= 7, list.get(keyOf(&name, n)) != null);
    try testing.expectEqual(held, list.get(keyOf(&name, 1000)).?);

    // One that is taken up again leaves the ones that wait, and comes back
    // as the newest of them: the others go before it.
    const again = list.get(keyOf(&name, 7)).?.retain();
    try testing.expectEqual(2 * file_bytes, list.unheld_bytes);
    again.release();
    const next = try picture(77, null);
    try list.put(keyOf(&name, 77), next);
    next.release();
    try testing.expect(list.get(keyOf(&name, 7)) != null);
    try testing.expect(list.get(keyOf(&name, 8)) == null);
    try testing.expect(list.get(keyOf(&name, 9)) != null);
}

test "a picture under a key that had another takes its place, and one larger than the room goes at once" {
    var list: images.Cache = .init(testing.allocator);
    defer list.deinit();
    var name: [32]u8 = undefined;
    const key = keyOf(&name, 1);
    const first = try picture(1, null);
    try list.put(key, first);
    first.release();
    const second = try picture(2, null);
    try list.put(key, second);
    try testing.expectEqual(second, list.get(key).?);
    try testing.expectEqual(0, list.unheld_bytes);
    list.most_unheld = file_bytes - 1;
    second.release();
    try testing.expect(list.get(key) == null);
    try testing.expectEqual(0, list.unheld_bytes);
}

test "the pixels of a picture that only the list has go, and its bytes give them again" {
    var pixels: images.Pixels = .init(testing.allocator);
    defer pixels.deinit();
    var list: images.Cache = .init(testing.allocator);
    defer list.deinit();
    var name: [32]u8 = undefined;
    const one = try picture(41, null);
    try list.put(keyOf(&name, 1), one);
    try testing.expect(one.needsDecoding());
    try testing.expect(one.pixelsNow(&pixels));
    try testing.expect(!one.needsDecoding());
    try testing.expectEqual(41, one.pixels[2]);
    try testing.expectEqual(pixel_bytes, pixels.bytes);
    one.release();
    try testing.expectEqual(0, pixels.bytes);
    try testing.expectEqual(file_bytes, list.unheld_bytes);
    const again = list.get(keyOf(&name, 1)).?.retain();
    defer again.release();
    try testing.expect(again.needsDecoding());
    try testing.expect(!again.decodingFails());
    try testing.expect(again.pixelsNow(&pixels));
    try testing.expectEqual(41, again.pixels[2]);
}

test "a Browser's decoded pixels stay in their room: those asked for longest ago go, and come back when asked for" {
    var pixels: images.Pixels = .init(testing.allocator);
    defer pixels.deinit();
    pixels.most = 4 * pixel_bytes;
    var all: [10]*images.Image = undefined;
    for (&all, 0..) |*one, n| one.* = try picture(@intCast(n), null);
    defer for (all) |one| one.release();
    for (all) |one| {
        try testing.expect(one.pixelsNow(&pixels));
        try testing.expect(pixels.bytes <= pixels.most);
    }
    for (all, 0..) |one, n| try testing.expectEqual(n < 6, one.needsDecoding());
    // The oldest of the four is asked for, so the next oldest goes for a new one.
    try testing.expect(all[6].pixelsNow(&pixels));
    try testing.expect(all[0].pixelsNow(&pixels));
    try testing.expectEqual(0, all[0].pixels[2]);
    try testing.expect(!all[6].needsDecoding());
    try testing.expect(all[7].needsDecoding());
    // One that has more than all the room has them while it is the last.
    pixels.most = pixel_bytes - 1;
    try testing.expect(all[3].pixelsNow(&pixels));
    try testing.expectEqual(3, all[3].pixels[2]);
    try testing.expectEqual(pixel_bytes, pixels.bytes);
}

test "pictures that are drawn again and again keep their pixels, more of them than there is room for" {
    var pixels: images.Pixels = .init(testing.allocator);
    defer pixels.deinit();
    pixels.most = 2 * pixel_bytes;
    var now: i64 = 1;
    pixels.clock = .{ .at = &now };
    var all: [6]*images.Image = undefined;
    for (&all, 0..) |*one, n| one.* = try picture(@intCast(n), null);
    defer for (all) |one| one.release();
    // Six sprites a frame, 60 frames a second. Each is decoded for the first
    // frame and for the second; after that they are seen to be in use.
    const frame = std.time.ns_per_s / 60;
    for (0..5) |_| {
        for (all) |one| try testing.expect(one.drawnNow(&pixels));
        now += frame;
    }
    try testing.expectEqual(12, pixels.decodes);
    try testing.expectEqual(6 * pixel_bytes, pixels.bytes);
    // The page draws others, and a second later the first ones have gone.
    now += 2 * std.time.ns_per_s;
    const other = try picture(9, null);
    defer other.release();
    try testing.expect(other.drawnNow(&pixels));
    try testing.expectEqual(2 * pixel_bytes, pixels.bytes);
}

test "the engine is told of a picture's bytes while something holds it, and of its pixels while it has them" {
    var memory: runtime.gc.ExternalMemory = .{};
    var pixels: images.Pixels = .init(testing.allocator);
    defer pixels.deinit();
    var list: images.Cache = .init(testing.allocator);
    defer list.deinit();
    var name: [32]u8 = undefined;
    const block = runtime.gc.ExternalMemory.blockBytes;
    const one = try picture(5, &memory);
    try testing.expectEqual(block(file_bytes), memory.live);
    try testing.expectEqual(memory.live, one.ofOneHolder());
    try list.put(keyOf(&name, 1), one);
    try testing.expect(one.pixelsNow(&pixels));
    try testing.expectEqual(block(file_bytes) + block(pixel_bytes), memory.live);
    // A second holder adds nothing, and then neither holds it alone.
    const other = one.retain();
    try testing.expectEqual(block(file_bytes) + block(pixel_bytes), memory.live);
    try testing.expectEqual(0, one.ofOneHolder());
    other.release();
    try testing.expectEqual(memory.live, one.ofOneHolder());
    // Only the list has it: no collection would free it.
    one.release();
    try testing.expectEqual(0, memory.live);
    const again = list.get(keyOf(&name, 1)).?.retain();
    try testing.expectEqual(block(file_bytes), memory.live);
    again.release();
    try testing.expectEqual(0, memory.live);
}

test "a list that ends leaves the pictures that something holds, and frees the others" {
    var list: images.Cache = .init(testing.allocator);
    var name: [32]u8 = undefined;
    const held = try picture(1, null);
    defer held.release();
    try list.put(keyOf(&name, 1), held);
    const let_go = try picture(2, null);
    try list.put(keyOf(&name, 2), let_go);
    let_go.release();
    list.deinit();
    try testing.expect(held.needsDecoding());
}

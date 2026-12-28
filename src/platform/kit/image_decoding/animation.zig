//! An animated picture at a time (`platform.ImageLimits.time`): which of its frames is seen then, and what those before it have left of the canvas. How a GIF (GIF89a 23), a PNG (PNG Third Edition 12)
//! and a WebP (RFC 9649 2.7.1.1) say that is each decoder's; what it means is here, for it is the same.

const std = @import("std");
const platform = @import("platform");

const Allocator = std.mem.Allocator;
const ImageError = platform.ImageError;

pub const Frame = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    /// How long it is seen, in ms, as the file says it.
    delay: u32,
    /// What its rectangle is once it has been seen: what it is, nothing, or what it was before.
    leaves: enum { itself, nothing, what_was } = .itself,
    /// Its pixels are over what is there, and do not replace it.
    blends: bool = true,

    /// "We follow Firefox's behavior and use a duration of 100 ms for any frames that specify a duration of <= 10 ms", since a page flashes else (Blink's ImageDecoder; Gecko's FrameTimeout and WebKit's
    /// ImageSource have the same; read for the rule).
    fn lasts(self: *const Frame) u64 {
        return if (self.delay <= 10) 100 else self.delay;
    }

    fn covers(self: *const Frame, width: u32, height: u32) bool {
        return self.x == 0 and self.y == 0 and self.width >= width and self.height >= height;
    }
};

/// The frame that is seen `time` ms after the first one began, where all of them are played `plays` times, or without an end with 0: the last one stays then.
pub fn frameAt(frames: []const Frame, plays: u32, time: u64) usize {
    var all: u64 = 0;
    for (frames) |*frame| all += frame.lasts();
    if (frames.len < 2 or (plays != 0 and time / all >= plays)) return frames.len -| 1;
    var left = time % all;
    for (frames, 0..) |*frame, i| {
        if (left < frame.lasts()) return i;
        left -= frame.lasts();
    }
    return frames.len - 1;
}

/// Frame `wanted` on a canvas of `width` by `height`, OWNED: `source.draw(i, canvas)` draws the i-th over what is there, or in its place.
pub fn composed(allocator: Allocator, width: u32, height: u32, frames: []const Frame, wanted: usize, source: anytype) ImageError![]u8 {
    const canvas = try platform.DecodedImage.allocPixels(allocator, @as(usize, width) * height * 4);
    errdefer platform.DecodedImage.freePixels(allocator, canvas);
    @memset(canvas, 0);
    // What is before one that replaces all of it nobody sees, nor before one that leaves nothing.
    var first = wanted;
    while (first > 0) : (first -= 1) {
        if (frames[first].covers(width, height) and !frames[first].blends) break;
        const before = &frames[first - 1];
        if (before.leaves == .nothing and before.covers(width, height)) break;
    }
    for (frames[first .. wanted + 1], first..) |*frame, i| {
        // (One that leaves what was there has no part in those behind it.)
        if (i != wanted and frame.leaves == .what_was) continue;
        try source.draw(i, canvas);
        if (i != wanted and frame.leaves == .nothing) clear(canvas, width, height, frame);
    }
    return canvas;
}

fn clear(canvas: []u8, width: u32, height: u32, frame: *const Frame) void {
    const from = @min(frame.x, width);
    const to = @min(@as(u64, frame.x) + frame.width, width);
    for (@min(frame.y, height)..@min(@as(u64, frame.y) + frame.height, height)) |y| @memset(canvas[(y * width + from) * 4 .. @intCast((y * width + to) * 4)], 0);
}

/// `pixels`, as large as `frame`, RGBA with straight alpha, on the canvas.
pub fn put(canvas: []u8, width: u32, height: u32, frame: *const Frame, pixels: []const u8) void {
    for (0..frame.height) |row| {
        const y = frame.y + row;
        if (y >= height) return;
        for (0..frame.width) |column| {
            const x = frame.x + column;
            if (x >= width) break;
            const from = pixels[(row * frame.width + column) * 4 ..][0..4];
            const to = canvas[(y * width + x) * 4 ..][0..4];
            to.* = if (frame.blends) over(from.*, to.*) else from.*;
        }
    }
}

/// PNG Third Edition 12.4, "APNG_BLEND_OP_OVER": the simple "source over" of straight alpha.
fn over(from: [4]u8, under: [4]u8) [4]u8 {
    if (from[3] == 255 or under[3] == 0) return from;
    if (from[3] == 0) return under;
    const a: u32 = from[3];
    const rest = @as(u32, under[3]) * (255 - a);
    const alpha = a * 255 + rest;
    var out: [4]u8 = undefined;
    for (out[0..3], from[0..3], under[0..3]) |*to, s, d| to.* = @intCast((@as(u32, s) * a * 255 + @as(u32, d) * rest + alpha / 2) / alpha);
    out[3] = @intCast((alpha + 127) / 255);
    return out;
}

test "which frame is seen when" {
    const one: Frame = .{ .x = 0, .y = 0, .width = 1, .height = 1, .delay = 20 };
    var frames: [3]Frame = @splat(one);
    frames[1].delay = 200;
    // One of no time has a tenth of a second.
    frames[2].delay = 0;
    for ([_]struct { u64, u32, usize }{ .{ 0, 1, 0 }, .{ 19, 1, 0 }, .{ 20, 1, 1 }, .{ 219, 1, 1 }, .{ 220, 1, 2 }, .{ 320, 1, 2 }, .{ 320, 0, 0 }, .{ 320, 2, 0 }, .{ 350, 2, 1 }, .{ 640, 2, 2 } }) |row| {
        try std.testing.expectEqual(row[2], frameAt(&frames, row[1], row[0]));
    }
    try std.testing.expectEqual(0, frameAt(frames[0..1], 0, 1000));
}

test "what the frames before one leave" {
    // Four pixels in a row: each frame is one letter on some of them.
    const Letters = struct {
        frames: []const Frame,

        pub fn draw(self: @This(), i: usize, canvas: []u8) ImageError!void {
            var pixels: [16]u8 = undefined;
            for (0..4) |n| pixels[n * 4 ..][0..4].* = .{ 'a' + @as(u8, @intCast(i)), 0, 0, if (n == 1) 0 else 255 };
            put(canvas, 4, 1, &self.frames[i], &pixels);
        }
    };
    const all = struct {
        fn at(x: u32, width: u32, leaves: @FieldType(Frame, "leaves"), blends: bool) Frame {
            return .{ .x = x, .y = 0, .width = width, .height = 1, .delay = 100, .leaves = leaves, .blends = blends };
        }
    }.at;
    // (The second pixel of each is nothing.)
    for ([_]struct { []const Frame, []const u8 }{
        .{ &.{ all(0, 4, .itself, true), all(1, 1, .itself, true) }, "abaa" },
        .{ &.{ all(0, 4, .nothing, true), all(1, 1, .itself, true) }, ".b.." },
        .{ &.{ all(0, 4, .itself, true), all(0, 4, .what_was, true), all(3, 1, .itself, true) }, "a.ac" },
        .{ &.{ all(0, 4, .itself, true), all(0, 4, .itself, false) }, "b.bb" },
        .{ &.{ all(0, 1, .itself, true), all(2, 2, .itself, true), all(0, 1, .itself, true) }, "c.b." },
        .{ &.{ all(0, 1, .itself, true), all(3, 4, .nothing, true), all(2, 1, .itself, true) }, "a.c." },
    }) |row| {
        const pixels = try composed(std.testing.allocator, 4, 1, row[0], row[0].len - 1, Letters{ .frames = row[0] });
        defer platform.DecodedImage.freePixels(std.testing.allocator, pixels);
        var said: [4]u8 = undefined;
        for (&said, 0..) |*c, n| c.* = if (pixels[n * 4 + 3] == 0) '.' else pixels[n * 4];
        try std.testing.expectEqualStrings(row[1], &said);
    }
}

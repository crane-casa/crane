//! An animated WebP at a time (RFC 9649 2.7.1): its frames are kit/image_codecs', what they leave to the next ones animation.zig's.

const std = @import("std");
const platform = @import("platform");
const codec = @import("kit_image_codecs").webp;
const animation = @import("animation.zig");

const ImageError = platform.ImageError;

/// No page is known with so many; a file of a few kilobytes may say more, each of them a pixel large.
const most_frames = 1024;

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.DecodedImage {
    if (limits.time != 0) if (try decodeAt(allocator, bytes, limits)) |image| return image;
    return codec.decode(allocator, bytes, limits);
}

const Played = struct {
    allocator: std.mem.Allocator,
    bytes: []const u8,
    limits: platform.ImageLimits,
    width: u32,
    height: u32,
    frames: []const animation.Frame,

    pub fn draw(self: *const Played, i: usize, canvas: []u8) ImageError!void {
        const pixels = try codec.framePixels(self.allocator, self.bytes, @intCast(i), self.limits) orelse return;
        defer platform.DecodedImage.freePixels(self.allocator, pixels);
        animation.put(canvas, self.width, self.height, &self.frames[i], pixels);
    }
};

/// As it is `limits.time` ms after it began to play; null for one that has one frame alone.
fn decodeAt(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!?platform.DecodedImage {
    const canvas = try codec.metadata(bytes, limits);
    if (!canvas.moves) return null;
    const first = try codec.frame(bytes, 0, limits);
    if (first.count < 2) return null;
    const frames = try allocator.alloc(animation.Frame, @min(first.count, most_frames));
    defer allocator.free(frames);
    for (frames, 0..) |*to, i| {
        const own = if (i == 0) first else try codec.frame(bytes, @intCast(i), limits);
        to.* = .{ .x = own.x, .y = own.y, .width = own.width, .height = own.height, .delay = own.delay, .leaves = if (own.leaves_nothing) .nothing else .itself, .blends = own.blends };
    }
    const played: Played = .{ .allocator = allocator, .bytes = bytes, .limits = limits, .width = canvas.width, .height = canvas.height, .frames = frames };
    const pixels = try animation.composed(allocator, canvas.width, canvas.height, frames, animation.frameAt(frames, first.plays, limits.time), &played);
    return .{ .width = canvas.width, .height = canvas.height, .pixels = .from(pixels), .status = .complete, .empty = false };
}

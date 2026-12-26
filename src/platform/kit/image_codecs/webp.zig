//! kit/image_decoding's WebP decoder (GitHub #171): RFC 9649's lossy (VP8) and
//! lossless (VP8L) pictures, with and without transparency, through libwebp,
//! which Chrome, Firefox and the Linux ports of WebKit use as well - so its
//! pixels and what it makes of a file that breaks the rules are the browsers'.
//! webp.c asks it as they do.
//!
//! - The default image of an animation is its first frame, onto a transparent
//!   canvas of the file's size, and nothing after the frame's data is read, as
//!   for a GIF (gif.zig). The background colour that a file may name is a hint
//!   (RFC 9649 2.7.1.1) that no browser takes.
//! - No colour management: a profile (the ICCP chunk) is skipped, as png.zig
//!   skips one (decision 19). So are Exif and XMP data; no browser turns a
//!   WebP by its Exif orientation.
//! - The dimensions are known once the header of the first frame is - for an
//!   animation, once the whole frame is - where the library's demuxer says so
//!   to the browsers. Before it a file has no image (corrupt).
//! - After it nothing is fatal, but a frame whose data end early or go bad is
//!   not drawn at all: `truncated` or `corrupt`, `empty`, and every pixel
//!   transparent. Chrome 160 and Firefox 162, asked with a photograph cut at
//!   10, 50 and 90 per cent, fire load for one and draw nothing of it, unlike a
//!   PNG or a JPEG, whose rows that came they draw.
//! - What the file says after a frame that is whole is not read: such a picture
//!   is complete, as a PNG without its IEND chunk is.
//! - Limits: the canvas is checked against them before the pixels' memory is
//!   asked for. What the library asks for besides grows with the frame, which
//!   is no larger than the canvas.

const std = @import("std");
const platform = @import("platform");
const CodecMemory = @import("codec_memory.zig").CodecMemory;
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");

const ImageError = platform.ImageError;
const DecodedImage = platform.DecodedImage;

/// The file's header, held to the limits: `decode`'s first step and all of
/// `metadata`, so that both fail at the same places.
fn open(memory: *CodecMemory, bytes: []const u8, limits: platform.ImageLimits) ImageError!c.struct_crane_webp {
    var image: c.struct_crane_webp = undefined;
    const result = c.crane_webp_open(bytes.ptr, bytes.len, &image);
    if (memory.failed) return error.OutOfMemory;
    if (result != c.CRANE_COMPLETE) return error.Corrupt;
    const pixels = @as(u64, image.width) * image.height;
    if (image.width > limits.max_dimension or image.height > limits.max_dimension or
        pixels > limits.max_pixels or pixels > std.math.maxInt(usize) / 4) return error.TooLarge;
    return image;
}

/// decodeImageMetadata's WebP ([ruling imgdecode1-1]). The library's demuxer
/// makes a small record for each frame and chunk, which nobody's allocator is
/// named for here.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    var memory: CodecMemory = .{ .allocator = std.heap.c_allocator };
    memory.begin();
    defer memory.end();
    const image = try open(&memory, bytes, limits);
    return .{ .width = image.width, .height = image.height };
}

/// The pixels are OWNED by `allocator`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!DecodedImage {
    var memory: CodecMemory = .{ .allocator = allocator };
    memory.begin();
    defer memory.end();
    const image = try open(&memory, bytes, limits);
    const pixels = try DecodedImage.allocPixels(allocator, @intCast(@as(u64, image.width) * image.height * 4));
    errdefer DecodedImage.freePixels(allocator, pixels);
    // An animation's first frame may leave some of the canvas free.
    if (image.frame_width != image.width or image.frame_height != image.height) @memset(pixels, 0);
    const result = c.crane_webp_decode(&image, pixels.ptr);
    if (memory.failed or result == c.CRANE_OOM) return error.OutOfMemory;
    const whole = result == c.CRANE_COMPLETE;
    if (!whole) @memset(pixels, 0);
    return .{
        .width = image.width,
        .height = image.height,
        .pixels = .from(pixels),
        .status = switch (result) {
            c.CRANE_COMPLETE => .complete,
            c.CRANE_TRUNCATED => .truncated,
            else => .corrupt,
        },
        .empty = !whole,
    };
}

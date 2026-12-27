//! Vendored JPEG, WebP, AVIF and SVG decoders for kit/image_decoding, which
//! every built-in platform runs (D1, the user 2026-11-09), and the vector code
//! of the first (jpeg_kernels.zig). The returned pixels use the caller's
//! allocator; native codec contexts are scoped to one call.
const std = @import("std");
const platform = @import("platform");
/// The encoders of the first two, for kit/image_encoding.
pub const encode = @import("encode.zig");
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");

comptime {
    // What jpeg_vectors.c calls.
    @import("jpeg_kernels.zig").exportAs("");
}

/// The limits' check on an image of `width` x `height`, before any pixel
/// memory: `room`'s first step, and the metadata's last.
fn checkLimits(width: u32, height: u32, limits: platform.ImageLimits) platform.ImageError!void {
    const count = @as(u64, width) * height;
    if (width > limits.max_dimension or height > limits.max_dimension or count > limits.max_pixels or count > std.math.maxInt(usize) / 4)
        return error.TooLarge;
}

/// Room for an image's pixels, OWNED by `allocator`, with nothing in it.
fn room(allocator: std.mem.Allocator, width: u32, height: u32, limits: platform.ImageLimits) platform.ImageError![]u8 {
    try checkLimits(width, height, limits);
    return platform.DecodedImage.allocPixels(allocator, @intCast(@as(u64, width) * height * 4));
}

pub fn jpeg(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) platform.ImageError!platform.DecodedImage {
    var width: u32 = 0;
    var height: u32 = 0;
    var result: c_int = 0;
    const codec = c.crane_jpeg_open(bytes.ptr, bytes.len, &width, &height, &result) orelse
        return if (result == c.CRANE_OOM) error.OutOfMemory else error.Corrupt;
    defer c.crane_jpeg_close(codec);
    var output = try room(allocator, width, height, limits);
    errdefer platform.DecodedImage.freePixels(allocator, output);
    // jpeg_finish_decompress releases saved APP markers: read metadata first.
    const orientation = c.crane_jpeg_orientation(codec);
    var rows: u32 = 0;
    result = c.crane_jpeg_decode(codec, output.ptr, &rows);
    if (result == c.CRANE_OOM) return error.OutOfMemory;
    // What the data does not reach is transparent black.
    @memset(output[@as(usize, rows) * width * 4 ..], 0);
    if (orientation != 1) {
        // EXIF/TIFF orientation, CSS Images 3 5.1's from-image default.
        const oriented = try platform.DecodedImage.allocPixels(allocator, output.len);
        const target_width = if (orientation >= 5) height else width;
        for (0..height) |y| for (0..width) |x| {
            const target_x = switch (orientation) {
                2, 3 => width - 1 - x,
                5, 8 => y,
                6, 7 => height - 1 - y,
                else => x,
            };
            const target_y = switch (orientation) {
                3, 4 => height - 1 - y,
                5, 6 => x,
                7, 8 => width - 1 - x,
                else => y,
            };
            @memcpy(oriented[(target_y * target_width + target_x) * 4 ..][0..4], output[(y * width + x) * 4 ..][0..4]);
        };
        platform.DecodedImage.freePixels(allocator, output);
        output = oriented;
        if (orientation >= 5) std.mem.swap(u32, &width, &height);
    }
    return .{
        .width = width,
        .height = height,
        .pixels = .from(output),
        .status = switch (result) {
            c.CRANE_COMPLETE => .complete,
            c.CRANE_TRUNCATED => .truncated,
            else => .corrupt,
        },
        .empty = rows == 0,
    };
}

/// decodeImageMetadata's JPEG ([ruling imgdecode1-1]): `jpeg`'s own steps up
/// to its pixel memory - libjpeg-turbo's header read (crane_jpeg_open), the
/// limits, and the EXIF orientation that swaps a rotated image's sides - so
/// the two fail at exactly the same places.
pub fn jpegMetadata(bytes: []const u8, limits: platform.ImageLimits) platform.ImageError!platform.ImageMetadata {
    var width: u32 = 0;
    var height: u32 = 0;
    var result: c_int = 0;
    const codec = c.crane_jpeg_open(bytes.ptr, bytes.len, &width, &height, &result) orelse
        return if (result == c.CRANE_OOM) error.OutOfMemory else error.Corrupt;
    defer c.crane_jpeg_close(codec);
    try checkLimits(width, height, limits);
    const orientation = c.crane_jpeg_orientation(codec);
    return if (orientation >= 5) .{ .width = height, .height = width } else .{ .width = width, .height = height };
}

/// SVG, through Expat and NanoSVG.
pub const svg = @import("svg.zig").decode;
pub const svgMetadata = @import("svg.zig").metadata;

/// WebP, through libwebp, and AVIF, whose AV1 is dav1d's (GitHub #171).
pub const webp = @import("webp.zig");
pub const avif = @import("avif.zig");

test {
    _ = @import("codec_memory.zig");
    _ = avif;
    _ = @import("avif_file.zig");
    _ = @import("avif_colors.zig");
}

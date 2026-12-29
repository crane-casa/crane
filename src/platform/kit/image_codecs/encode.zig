//! The vendored codecs' encoders, for kit/image_encoding: JPEG through
//! libjpeg-turbo (jpeg_encode.c) and WebP through libwebp (webp_encode.c). A
//! picture is RGBA8 with straight alpha, rows top down: a WebP's whole, and a
//! JPEG's as it asks for it. The file is OWNED by the caller's allocator, from which everything else comes that the
//! adapters ask for (codec_memory.zig).

const std = @import("std");
const codec_memory = @import("codec_memory.zig");
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");

pub const Error = error{ OutOfMemory, TooLarge, UnsupportedFormat };

/// ITU T.81 B.2.2 has 65,535, and libjpeg keeps some of it (JPEG_MAX_DIMENSION).
pub const jpeg_max = 65_500;
/// RFC 9649 2.5 and 3.4: 14 bits (WEBP_MAX_DIMENSION).
pub const webp_max = 16_383;

/// HTML's quality level, 0 to 1; what is asked for with a negative one is what
/// all three browsers take for a JPEG that names none, and Chrome for a WebP.
const jpeg_quality = 0.92;
const webp_quality = 0.8;

/// `from` gives rows from `y` on, and says how many; null: it has none.
pub const Rows = c.struct_crane_rows;

/// A baseline JPEG, transparent pixels on black. Of a size that `checkSize` takes.
pub fn jpeg(allocator: std.mem.Allocator, width: u32, height: u32, rows: *const Rows, quality: f64) Error![]u8 {
    // libjpeg's quality is 1 to 100.
    const percent = std.math.clamp(@round((if (quality < 0) jpeg_quality else @min(quality, 1)) * 100), 1, 100);
    return run(allocator, c.crane_jpeg_encode, .{ rows, width, height, @as(c_int, @intFromFloat(percent)) });
}

/// A lossy WebP; a lossless one for a quality of 1, which asks for the best
/// that the format has. Of a size that `checkSize` takes, `pixels` all of it.
pub fn webp(allocator: std.mem.Allocator, width: u32, height: u32, pixels: []const u8, quality: f64) Error![]u8 {
    const lossless = quality >= 1;
    // Of a lossless picture the number is the effort: libwebp's own.
    const percent: f32 = if (lossless) 75 else @floatCast((if (quality < 0) webp_quality else quality) * 100);
    return run(allocator, c.crane_webp_encode, .{ pixels.ptr, width, height, percent, @as(c_int, @intFromBool(lossless)) });
}

/// Whether a format whose sides have at most `max` pixels has such a picture.
pub fn checkSize(width: u32, height: u32, max: u32) Error!void {
    if (width == 0 or height == 0 or width > max or height > max) return error.TooLarge;
}

fn run(allocator: std.mem.Allocator, comptime encoder: anytype, arguments: anytype) Error![]u8 {
    // The libraries are left in the middle of their work where there is no
    // memory: what they had goes back with this.
    var all: codec_memory.Bounded = .{ .child = allocator, .left = std.math.maxInt(usize) };
    defer all.deinit();
    var memory: codec_memory.CodecMemory = .{ .allocator = all.allocator() };
    memory.begin();
    defer memory.end();
    var bytes: [*c]u8 = null;
    var length: usize = 0;
    const result = @call(.auto, encoder, arguments ++ .{ &bytes, &length });
    if (memory.failed or result == c.CRANE_OOM) return error.OutOfMemory;
    if (result != c.CRANE_COMPLETE) return error.UnsupportedFormat;
    return allocator.dupe(u8, bytes[0..length]);
}

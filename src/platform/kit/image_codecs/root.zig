//! Vendored JPEG, WebP, AVIF and SVG decoders for kit/image_decoding, which
//! every built-in platform runs (D1, the user 2026-11-09), and the vector code
//! of the first (jpeg_kernels.zig). The returned pixels use the caller's
//! allocator; native codec contexts are scoped to one call.
const std = @import("std");
const platform = @import("platform");
/// The encoders of the first two, for kit/image_encoding.
pub const encode = @import("encode.zig");
pub const exif = @import("exif.zig");
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");
const jpeg_scan = @import("jpeg_scan.zig");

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
    return jpegBy(allocator, bytes, limits, .scan_first, null);
}

/// Who knows the colours of a picture in four inks (GitHub #2437). It is asked once the file's header says that this is one.
pub const Inks = struct {
    context: *anyopaque,
    /// Whether it does for this one. If not, the picture's are by the plain formula.
    knows: *const fn (context: *anyopaque) error{OutOfMemory}!bool,
    /// Rows of ink, each from none, 0, to all, 255: colours in their place, opaque.
    color: *const fn (context: *anyopaque, pixels: [][4]u8) void,
};

/// `jpeg`, where somebody may know the colours of four inks, or libjpeg-turbo alone, which jpeg_scan_test.zig holds it to.
pub fn jpegBy(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits, by: enum { scan_first, library }, inks: ?Inks) platform.ImageError!platform.DecodedImage {
    var width: u32 = 0;
    var height: u32 = 0;
    var result: c_int = 0;
    const codec = c.crane_jpeg_open(bytes.ptr, bytes.len, &width, &height, &result) orelse
        return if (result == c.CRANE_OOM) error.OutOfMemory else error.Corrupt;
    defer c.crane_jpeg_close(codec);
    var output = try room(allocator, width, height, limits);
    errdefer platform.DecodedImage.freePixels(allocator, output);
    // jpeg_finish_decompress releases saved APP markers: read metadata first.
    const orientation = jpegSaid(codec, width, height).orientation;
    const known: ?Inks = if (inks) |own| (if (c.crane_jpeg_has_inks(codec) != 0 and try own.knows(own.context)) own else null) else null;
    if (known != null) c.crane_jpeg_keep_inks(codec);
    var rows: u32 = 0;
    if (by == .scan_first and try isScanned(allocator, codec, output)) {
        rows = height;
    } else {
        result = c.crane_jpeg_decode(codec, output.ptr, &rows);
        if (result == c.CRANE_OOM) return error.OutOfMemory;
    }
    if (known) |own| own.color(own.context, @ptrCast(output[0 .. @as(usize, rows) * width * 4]));
    // What the data does not reach is transparent black.
    @memset(output[@as(usize, rows) * width * 4 ..], 0);
    // EXIF/TIFF orientation, CSS Images 3 5.1's from-image default.
    if (limits.is_turned and orientation != 1) {
        const oriented = try turned(allocator, output, &width, &height, orientation);
        platform.DecodedImage.freePixels(allocator, output);
        output = oriented;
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

/// `pixels`, a picture of `width` by `height`, as Exif's `orientation` (TIFF 6.0, tag 274) has it stand: OWNED, and the two sizes are its own.
pub fn turned(allocator: std.mem.Allocator, pixels: []const u8, width: *u32, height: *u32, orientation: u8) error{OutOfMemory}![]u8 {
    const across = width.*;
    const down = height.*;
    const out = try platform.DecodedImage.allocPixels(allocator, pixels.len);
    const target_width = if (orientation >= 5) down else across;
    for (0..down) |y| for (0..across) |x| {
        const target_x = switch (orientation) {
            2, 3 => across - 1 - x,
            5, 8 => y,
            6, 7 => down - 1 - y,
            else => x,
        };
        const target_y = switch (orientation) {
            3, 4 => down - 1 - y,
            5, 6 => x,
            7, 8 => across - 1 - x,
            else => y,
        };
        @memcpy(out[(target_y * target_width + target_x) * 4 ..][0..4], pixels[(y * across + x) * 4 ..][0..4]);
    };
    if (orientation >= 5) std.mem.swap(u32, width, height);
    return out;
}

/// A picture of `width` by `height` in its file, whose Exif data says this.
pub fn metadataTurned(width: u32, height: u32, said: exif.Said, limits: platform.ImageLimits) platform.ImageMetadata {
    const is_sideways = said.orientation >= 5;
    const swaps = is_sideways and limits.is_turned;
    const seen = said.size orelse .{ 0, 0 };
    return .{
        .width = if (swaps) height else width,
        .height = if (swaps) width else height,
        .seen_width = seen[@intFromBool(swaps)],
        .seen_height = seen[@intFromBool(!swaps)],
        .is_sideways = is_sideways,
        .is_turned = said.orientation != 1,
    };
}

fn jpegSaid(codec: *const c.struct_crane_jpeg, width: u32, height: u32) exif.Said {
    var length: usize = 0;
    const data = c.crane_jpeg_exif(codec, &length) orelse return .{};
    return exif.read(data[0..length], width, height);
}

/// Whether jpeg_scan.zig made all of the picture's pixels. Where it did not the library has nothing less to do.
fn isScanned(allocator: std.mem.Allocator, codec: *c.struct_crane_jpeg, output: []u8) platform.ImageError!bool {
    comptime std.debug.assert(@sizeOf(c.struct_crane_jpeg_plan) == @sizeOf(jpeg_scan.Plan));
    var plan: jpeg_scan.Plan = undefined;
    return c.crane_jpeg_plan(codec, @ptrCast(&plan)) != 0 and try jpeg_scan.decode(allocator, &plan, output);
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
    return metadataTurned(width, height, jpegSaid(codec, width, height), limits);
}

/// SVG, through Expat and NanoSVG.
pub const svg = @import("svg.zig").decode;
pub const svgMetadata = @import("svg.zig").metadata;

/// WebP, through libwebp, and AVIF, whose AV1 is dav1d's (GitHub #171).
pub const webp = @import("webp.zig");
pub const avif = @import("avif.zig");

test {
    _ = @import("jpeg_scan_test.zig");
    _ = @import("codec_memory.zig");
    _ = exif;
    _ = avif;
    _ = @import("avif_file.zig");
    _ = @import("avif_colors.zig");
}

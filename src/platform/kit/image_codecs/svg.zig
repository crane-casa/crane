//! kit/image_decoding's decoder of SVG pictures: Expat reads the XML, and pinned
//! NanoSVG the geometry and the paints (svg.c, which has what stands around them,
//! and the rows). Paths, shapes, fills, strokes, transforms and gradients are
//! drawn; README.md has what is not.
//!
//! A drawing is the one picture whose size says nothing of its work and memory: a
//! hundred bytes can ask for any amount of both. So both have a bound (GitHub
//! #1541), of the kind that a picture's pixels have:
//!
//! - Memory: `most_memory`, and so much more for each byte of the file. It is the
//!   decode's own, as libwebp's and dav1d's is (codec_memory.zig).
//! - Work: `most_steps`, and so many more for each byte of the file and each pixel. A
//!   step is a nanosecond or a few: an edge that crosses a line of the raster, a pixel
//!   that is covered. They are counted before they are done, so the bound is the same
//!   on every machine.
//!
//! Beyond either while it is read a drawing is no picture; while it is drawn, it is
//! one with nothing in it, as one whose numbers the raster cannot hold is.

const std = @import("std");
const platform = @import("platform");
const codec_memory = @import("codec_memory.zig");
const CodecMemory = codec_memory.CodecMemory;
const Styles = @import("svg_styles.zig").Styles;
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");

const ImageError = platform.ImageError;
const DecodedImage = platform.DecodedImage;

const most_memory = 128 << 20;
const memory_per_byte = 64;
const most_steps = 1 << 28;
const steps_per_byte = 64;
const steps_per_pixel = 32;

/// The steps that a file of `len` bytes may take for `count` pixels.
fn stepsFor(len: usize, count: u64) f64 {
    return @floatFromInt(@as(u64, most_steps) +| steps_per_byte *| @as(u64, len) +| steps_per_pixel *| count);
}

/// The memory of one decode and what is Crane's own in it, set up in place:
/// `CodecMemory` is found by its address.
const Memory = struct {
    bounded: codec_memory.Bounded,
    codec: CodecMemory,
    styles: Styles,

    fn begin(self: *Memory, allocator: std.mem.Allocator, bytes: []const u8) void {
        self.bounded = .{ .child = allocator, .left = most_memory +| memory_per_byte *| bytes.len };
        self.codec = .{ .allocator = self.bounded.allocator() };
        self.styles = .{ .allocator = self.bounded.allocator(), .file = bytes, .selectors = .{ .allocator = self.bounded.allocator() } };
        self.codec.begin();
    }

    fn end(self: *Memory) void {
        self.codec.end();
        self.bounded.deinit();
    }

    /// Whether the machine had no memory, which is no word of the file.
    fn failed(self: *const Memory) bool {
        return self.bounded.refused;
    }
};

const Drawing = struct {
    codec: *c.struct_crane_svg,
    width: u32,
    height: u32,
    /// The ratio of the file's `viewBox`, 0 with none, and which of its two sizes it says.
    ratio: f64,
    has_width: bool,
    has_height: bool,
};

/// The file read, its size held to the limits: `decode`'s first step and all of
/// `metadata`, so that both fail at the same places.
fn open(memory: *Memory, bytes: []const u8, limits: platform.ImageLimits) ImageError!Drawing {
    var width: f64 = 0;
    var height: f64 = 0;
    var ratio: f64 = 0;
    var said: c_int = 0;
    var result: c_int = 0;
    const codec = c.crane_svg_open(@ptrCast(&memory.styles), @intFromBool(hasSheets(bytes)), bytes.ptr, bytes.len, stepsFor(bytes.len, 0), &width, &height, &ratio, &said, &result) orelse
        return if (memory.failed()) error.OutOfMemory else error.Corrupt;
    const size = try pixels(width, height, limits);
    return .{ .codec = codec, .width = size[0], .height = size[1], .ratio = ratio, .has_width = said & c.CRANE_SAYS_WIDTH != 0, .has_height = said & c.CRANE_SAYS_HEIGHT != 0 };
}

/// Whether a style sheet may stand in the file, which is read once more for them:
/// one in UTF-16 is not looked at, and has a 0 beside its first byte.
fn hasSheets(bytes: []const u8) bool {
    return std.mem.indexOf(u8, bytes, "<style") != null or std.mem.indexOf(u8, bytes, ":style") != null or
        std.mem.indexOfScalar(u8, bytes[0..@min(bytes.len, 4)], 0) != null;
}

/// An SVG's size in whole pixels, checked as the rasterizer needs it.
fn pixels(width_f: f64, height_f: f64, limits: platform.ImageLimits) ImageError!struct { u32, u32 } {
    if (!std.math.isFinite(width_f) or !std.math.isFinite(height_f) or width_f < 0 or height_f < 0) return error.Corrupt;
    if (width_f > @as(f64, @floatFromInt(@min(limits.max_dimension, std.math.maxInt(c_int) / 4))) or
        height_f > @as(f64, @floatFromInt(@min(limits.max_dimension, std.math.maxInt(c_int))))) return error.TooLarge;
    const width: u32 = @intFromFloat(@ceil(width_f));
    const height: u32 = @intFromFloat(@ceil(height_f));
    const count = @as(u64, width) * height;
    // NanoSVG indexes rows with signed int arithmetic.
    if (width > limits.max_dimension or height > limits.max_dimension or count > limits.max_pixels or count > std.math.maxInt(c_int) / 4) return error.TooLarge;
    return .{ width, height };
}

/// decodeImageMetadata's SVG ([ruling imgdecode1-1]): the file is read, for its
/// size, and nothing is drawn. The memory is given back before this returns, and
/// nobody's allocator is named for it here.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    var memory: Memory = undefined;
    memory.begin(std.heap.c_allocator, bytes);
    defer memory.end();
    const drawing = try open(&memory, bytes, limits);
    const sizeless = !drawing.has_width and !drawing.has_height;
    // (Two sizes have the ratio that they come to, but where one of them is 0: that has none, and the viewBox has. CSS Values 4, "degenerate ratio".)
    const has_both = drawing.has_width and drawing.has_height and drawing.width != 0 and drawing.height != 0;
    return .{
        .width = drawing.width,
        .height = drawing.height,
        .sizeless = sizeless,
        .ratio = if (has_both) 0 else drawing.ratio,
        .lacks = if (sizeless or drawing.has_width == drawing.has_height) .nothing else if (drawing.has_width) .height else .width,
    };
}

/// The pixels are OWNED by `allocator`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!DecodedImage {
    var memory: Memory = undefined;
    memory.begin(allocator, bytes);
    defer memory.end();
    const drawing = try open(&memory, bytes, limits);
    const count = @as(u64, drawing.width) * drawing.height;
    const output = try DecodedImage.allocPixels(allocator, @intCast(count * 4));
    errdefer DecodedImage.freePixels(allocator, output);
    @memset(output, 0);
    const whole = c.crane_svg_render(drawing.codec, output.ptr, @intCast(drawing.width), @intCast(drawing.height), stepsFor(bytes.len, count)) == c.CRANE_COMPLETE;
    if (memory.failed()) return error.OutOfMemory;
    if (!whole) @memset(output, 0);
    return .{ .width = drawing.width, .height = drawing.height, .pixels = .from(output), .status = if (whole) .complete else .corrupt, .empty = !whole };
}

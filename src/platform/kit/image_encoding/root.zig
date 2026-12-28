//! kit/image_encoding: the built-in image encoders, which every built-in
//! platform - darwin, linux and testing - answers the `image_encoding`
//! capability with, as kit/image_decoding answers `image_decoding` (D1, the
//! user 2026-11-09: "The platform itself that is compiled in will decide if
//! these features are built within the platform or dynamically link out to
//! existing capabilities on the platform"). Crane runs HTML's "a
//! serialization of the bitmap as a file" (4.12.5.5) above the protocol -
//! the type, its fallback to PNG, the alpha conversion - and the platform
//! turns pixels into one file of the type Crane chose.
//!
//! | MIME type | Encoder |
//! |---|---|
//! | image/png | png.zig (W3C PNG Third Edition), which HTML requires every user agent to support |
//! | image/jpeg | libjpeg-turbo, kit/image_codecs/jpeg_encode.c; every browser has it |
//! | image/webp | libwebp, kit/image_codecs/webp_encode.c; Chrome and Firefox have it |
//!
//! Anything else is `UnsupportedFormat`. HTML lets a user agent support
//! more ("User agents may support other types").

const std = @import("std");
const platform = @import("platform");
const png = @import("png.zig");
const Rows = @import("rows.zig").Rows;
const codecs = @import("kit_image_codecs").encode;
const image_colors = @import("kit_image_colors");

const Encoder = struct {
    essence: []const u8,
    encode: *const fn (std.mem.Allocator, u32, u32, *const Rows, f64, platform.ImageSpace) png.Error![]u8,
};

const display_p3: png.ColorSpace = .{ .primaries = 12, .transfer = 13, .name = "Display P3", .profile = image_colors.display_p3_profile };

// One table answers both the query and the encode, so they cannot drift.
const encoders = [_]Encoder{
    .{ .essence = "image/png", .encode = lossless },
    .{ .essence = "image/jpeg", .encode = jpeg },
    .{ .essence = "image/webp", .encode = webp },
};

const display_p3: png.ColorSpace = .{ .primaries = 12, .transfer = 13, .name = "Display P3", .profile = image_colors.display_p3_profile };

/// PNG has no quality level.
fn lossless(allocator: std.mem.Allocator, width: u32, height: u32, rows: *const Rows, _: f64, space: platform.ImageSpace) png.Error![]u8 {
    return png.encode(allocator, width, height, rows, if (space == .display_p3) &display_p3 else null);
}

fn jpeg(allocator: std.mem.Allocator, width: u32, height: u32, rows: *const Rows, quality: f64, _: platform.ImageSpace) png.Error![]u8 {
    const Given = struct {
        rows: *const Rows,
        width: u32,
        height: u32,
        failure: ?png.Error = null,

        fn from(context: ?*anyopaque, y: u32, count: [*c]u32) callconv(.c) [*c]const u8 {
            const self: *@This() = @ptrCast(@alignCast(context orelse return null));
            const stride = @as(usize, self.width) * 4;
            const some = self.rows.from(y, self.height, stride) catch |err| {
                self.failure = err;
                return null;
            };
            count.* = @intCast(some.len / stride);
            return some.ptr;
        }
    };
    try codecs.checkSize(width, height, codecs.jpeg_max);
    try rows.check(width, height);
    var given: Given = .{ .rows = rows, .width = width, .height = height };
    return codecs.jpeg(allocator, width, height, &.{ .context = &given, .from = Given.from }, quality) catch |err| return given.failure orelse err;
}

/// It looks at the picture more than once, and has it whole.
fn webp(allocator: std.mem.Allocator, width: u32, height: u32, rows: *const Rows, quality: f64, _: platform.ImageSpace) png.Error![]u8 {
    try codecs.checkSize(width, height, codecs.webp_max);
    const pixels = try rows.all(allocator, width, height);
    defer pixels.deinit(allocator);
    return codecs.webp(allocator, width, height, pixels.bytes, quality);
}

pub fn imageEncodingMimeTypeSupported(essence: platform.Str) bool {
    for (encoders) |encoder| {
        if (std.mem.eql(u8, essence.slice(), encoder.essence)) return true;
    }
    return false;
}

pub fn encodeImage(allocator: std.mem.Allocator, mime: platform.Str, source: platform.EncodeSource, quality: f64) platform.ImageEncodeError!platform.Bytes {
    for (encoders) |encoder| {
        if (!std.mem.eql(u8, mime.slice(), encoder.essence)) continue;
        const rows: Rows = .{ .whole = source.pixels.slice(), .made = if (source.rows) |own| .{ .context = own, .from = &rowsFrom, .is_opaque = own.is_opaque } else null };
        const bytes = encoder.encode(allocator, source.width, source.height, &rows, quality, source.space) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLarge => error.TooLarge,
            error.UnsupportedFormat => error.UnsupportedFormat,
        };
        return platform.Bytes.from(bytes);
    }
    return error.UnsupportedFormat;
}

fn rowsFrom(context: *const anyopaque, y: u32) []const u8 {
    const own: *const platform.RowSource = @ptrCast(@alignCast(context));
    return own.rowsFrom(own.context, y).slice();
}

test {
    _ = png;
}

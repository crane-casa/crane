//! kit/image_decoding: the built-in image decoders (decisions 19, 19a and
//! 19c), which every built-in platform - darwin, linux and testing - answers
//! the `image_decoding` capability with (D1, the user 2026-11-09). The
//! decoders are compiled into the platform, so Crane's results do not depend
//! on the machine's image libraries; linking out to the OS's decoders instead
//! is an adapter's own choice (the user, 2026-11-09 21:09 UTC: "The platform
//! itself that is compiled in will decide if these features are built within
//! the platform or dynamically link out to existing capabilities on the
//! platform"). The MIME type Crane determined picks the decoder (MIME
//! Sniffing's image rules run above the protocol); each decoder writes the
//! protocol's DecodedImage.
//!
//! | MIME type | Decoder |
//! |---|---|
//! | image/png, image/apng | png.zig (W3C PNG Third Edition) |
//! | image/bmp | bmp.zig (Windows and OS/2 bitmaps, as Blink reads them; decision 19a) |
//! | image/gif | gif.zig (GIF87a and GIF89a; decision 19c) |
//! | image/jpeg | pinned libjpeg-turbo, through kit/image_codecs |
//! | image/webp | pinned libwebp, through kit/image_codecs, and webp.zig for one that moves |
//! | image/avif | avif.zig and pinned dav1d, through kit/image_codecs |
//! | image/x-icon, image/vnd.microsoft.icon | ico.zig (Windows icons and cursors: the largest of their pictures, a PNG or a bitmap) |
//! | image/svg+xml | pinned Expat + NanoSVG, through kit/image_codecs |
//!
//! Anything else is `UnsupportedFormat`: the image is broken.

const std = @import("std");
const platform = @import("platform");
const png = @import("png.zig");
const bmp = @import("bmp.zig");
const gif = @import("gif.zig");
const ico = @import("ico.zig");
const webp = @import("webp.zig");
const image_codecs = @import("kit_image_codecs");
const image_colors = @import("kit_image_colors");

const Decoder = struct {
    essence: []const u8,
    decode: *const fn (std.mem.Allocator, []const u8, platform.ImageLimits) platform.ImageError!platform.DecodedImage,
    /// The same decoder's header walk (decodeImageMetadata).
    metadata: *const fn ([]const u8, platform.ImageLimits) platform.ImageError!platform.ImageMetadata,
    /// What the file says of its colours, for one that can.
    said: ?image_colors.Said.Finder = null,
    /// Its Exif data, where the decoder does not turn it by that itself.
    exif: ?*const fn ([]const u8) ?[]const u8 = null,
};

// One table answers selection, decoding and the header, so they cannot drift.
const decoders = [_]Decoder{
    .{ .essence = "image/png", .decode = png.decode, .metadata = png.metadata, .said = png.said, .exif = png.exif },
    .{ .essence = "image/apng", .decode = png.decode, .metadata = png.metadata, .said = png.said, .exif = png.exif },
    .{ .essence = "image/bmp", .decode = bmp.decode, .metadata = bmp.metadata },
    .{ .essence = "image/x-bmp", .decode = bmp.decode, .metadata = bmp.metadata },
    .{ .essence = "image/x-ms-bmp", .decode = bmp.decode, .metadata = bmp.metadata },
    .{ .essence = "image/gif", .decode = gif.decode, .metadata = gif.metadata },
    .{ .essence = "image/jpeg", .decode = jpeg, .metadata = image_codecs.jpegMetadata, .said = image_colors.ofJpeg },
    .{ .essence = "image/webp", .decode = webp.decode, .metadata = image_codecs.webp.metadata, .said = image_colors.ofWebp },
    .{ .essence = "image/avif", .decode = image_codecs.avif.decode, .metadata = image_codecs.avif.metadata, .said = avifSaid },
    // MIME Sniffing has the first name, IANA the second.
    .{ .essence = "image/x-icon", .decode = ico.decode, .metadata = ico.metadata },
    .{ .essence = "image/vnd.microsoft.icon", .decode = ico.decode, .metadata = ico.metadata },
    .{ .essence = "image/svg+xml", .decode = image_codecs.svg, .metadata = image_codecs.svgMetadata },
};

pub fn imageMimeTypeSupported(essence: platform.Str) bool {
    for (decoders) |decoder| {
        if (std.mem.eql(u8, essence.slice(), decoder.essence)) return true;
    }
    return false;
}

pub fn decodeImage(allocator: std.mem.Allocator, mime: platform.Str, bytes: platform.Bytes, limits: platform.ImageLimits) platform.ImageError!platform.DecodedImage {
    const essence = mimeEssence(mime.slice());
    for (decoders) |decoder| {
        if (!std.ascii.eqlIgnoreCase(essence, decoder.essence)) continue;
        var image = try decoder.decode(allocator, bytes.slice(), limits);
        errdefer image.free(allocator);
        if (limits.colors != .as_in_file and !image.converted) if (decoder.said) |said| try convert(allocator, &image, said, bytes.slice(), limits.colors);
        const orientation = if (limits.is_turned) saidOf(&decoder, bytes.slice(), image.width, image.height).orientation else 1;
        if (orientation != 1) {
            const turned = try image_codecs.turned(allocator, image.pixels.slice(), &image.width, &image.height, orientation);
            image.free(allocator);
            image.pixels = .from(turned);
        }
        return image;
    }
    return error.UnsupportedFormat;
}

/// The colours that the file means, in the numbers of a space that the caller takes (kit/image_colors).
fn convert(allocator: std.mem.Allocator, image: *platform.DecodedImage, said: image_colors.Said.Finder, file: []const u8, takes: platform.ImageLimits.Colors) error{OutOfMemory}!void {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const plan = try image_colors.planOf(arena.allocator(), try said(arena.allocator(), file), takes == .srgb_or_p3);
    image.space = plan.space;
    image.converted = plan.change != null;
    if (plan.change) |change| change.apply(@ptrCast(@constCast(image.pixels.slice())));
}

/// A JPEG, whose rows are in four inks where it has a profile for those (GitHub #2437).
fn jpeg(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) platform.ImageError!platform.DecodedImage {
    if (limits.colors == .as_in_file) return image_codecs.jpeg(allocator, bytes, limits);
    var inks: Inks = .{ .arena = .init(allocator), .file = bytes, .takes_p3 = limits.colors == .srgb_or_p3 };
    defer inks.arena.deinit();
    var image = try image_codecs.jpegBy(allocator, bytes, limits, .scan_first, .{ .context = &inks, .knows = Inks.knows, .color = Inks.color });
    if (inks.plan) |plan| {
        image.space = plan.space;
        image.converted = true;
    }
    return image;
}

const Inks = struct {
    arena: std.heap.ArenaAllocator,
    file: []const u8,
    takes_p3: bool,
    plan: ?image_colors.Plan = null,

    fn knows(context: *anyopaque) error{OutOfMemory}!bool {
        const self: *Inks = @ptrCast(@alignCast(context));
        const arena = self.arena.allocator();
        self.plan = try image_colors.planOfInks(arena, try image_colors.ofJpeg(arena, self.file), self.takes_p3);
        return self.plan != null;
    }

    fn color(context: *anyopaque, pixels: [][4]u8) void {
        const self: *Inks = @ptrCast(@alignCast(context));
        self.plan.?.change.?.apply(pixels);
    }
};

fn avifSaid(arena: std.mem.Allocator, file: []const u8) error{OutOfMemory}!image_colors.Said {
    return switch (try image_codecs.avif.said(arena, file)) {
        .nothing => .nothing,
        .icc => |profile| .{ .icc = profile },
        .cicp => |codes| .{ .cicp = .{ .primaries = std.math.cast(u8, codes.primaries) orelse return .nothing, .transfer = std.math.cast(u8, codes.transfer) orelse return .nothing } },
    };
}

/// The header of `bytes` by the decoder `decodeImage` would pick: each
/// decoder's own header walk, which fails exactly where its decode would
/// (tests/platform/imgdecode1_metadata_test.zig pins it at every cut).
pub fn decodeImageMetadata(mime: platform.Str, bytes: platform.Bytes, limits: platform.ImageLimits) platform.ImageError!platform.ImageMetadata {
    const essence = mimeEssence(mime.slice());
    for (decoders) |decoder| {
        if (!std.ascii.eqlIgnoreCase(essence, decoder.essence)) continue;
        const said = try decoder.metadata(bytes.slice(), limits);
        if (decoder.exif == null) return said;
        var out = image_codecs.metadataTurned(said.width, said.height, saidOf(&decoder, bytes.slice(), said.width, said.height), limits);
        out.moves = said.moves;
        return out;
    }
    return error.UnsupportedFormat;
}

fn saidOf(decoder: *const Decoder, file: []const u8, width: u32, height: u32) image_codecs.exif.Said {
    const find = decoder.exif orelse return .{};
    return image_codecs.exif.read(find(file) orelse return .{}, width, height);
}

/// The type and subtype of a MIME type string, parameters and surrounding
/// whitespace dropped (MIME Sniffing 4.1's essence, without the full parse:
/// Crane passes a serialized MIME type).
fn mimeEssence(mime: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, mime, ';') orelse mime.len;
    return std.mem.trim(u8, mime[0..end], " \t\r\n");
}

test {
    _ = @import("animation.zig");
}

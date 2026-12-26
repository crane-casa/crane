//! kit/image_decoding's decoder of Windows icon and cursor files, .ico and
//! .cur (GitHub #1502), in Zig. There is no web specification of them either:
//! the format is Microsoft's (ICONDIR and ICONDIRENTRY), a directory of
//! pictures, each a bitmap as bmp.zig's `decodeInIcon` reads it or, since
//! Windows Vista, a whole PNG file.
//!
//! One of them is the image: the largest by the directory's word, of those
//! equally large the one with the most bits, of those the first. So it is in
//! Chrome 160 and Firefox 162 (which has the last of the equal ones), as in
//! Windows for a size that nobody asked for. An entry whose picture lies in the
//! directory or behind the file's end is passed over; how many bytes an entry
//! says that it has is not looked at, for files are wrong about it and nothing
//! depends on it (both as Blink's ICOImageDecoder, read 2026-12-25: its design,
//! not its code).
//!
//! The image has the size that its picture has. Where the directory says
//! another, both browsers take the directory's and show nothing, but for a side
//! of 256 in Firefox: a directory writes it as 0, and cannot say more. Such a
//! file is wrong in one byte, and all of its picture is there.
//!
//! What a file costs: the directory is read once, 16 bytes of the file an
//! entry, and one picture is decoded, however many there are.

const std = @import("std");
const platform = @import("platform");
const bmp = @import("bmp.zig");
const png = @import("png.zig");

const ImageError = platform.ImageError;

const directory_len = 6;
const entry_len = 16;

/// Decode `bytes`, a whole icon or cursor file. The pixels are OWNED by
/// `allocator`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.DecodedImage {
    const picture = try best(bytes);
    return if (png.hasSignature(picture)) png.decode(allocator, picture, limits) else bmp.decodeInIcon(allocator, picture, limits);
}

/// decodeImageMetadata's icon: `decode`'s own walk to the picture, and that
/// one's header ([ruling imgdecode1-1]). Nothing is allocated.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    const picture = try best(bytes);
    return if (png.hasSignature(picture)) png.metadata(picture, limits) else bmp.metadataInIcon(picture, limits);
}

/// The file from where its best picture begins.
fn best(bytes: []const u8) ImageError![]const u8 {
    if (bytes.len < directory_len or read(u16, bytes, 0) != 0) return error.Corrupt;
    const is_cursor = switch (read(u16, bytes, 2)) {
        1 => false,
        2 => true,
        else => return error.Corrupt,
    };
    const end = directory_len + @as(usize, read(u16, bytes, 4)) * entry_len;
    if (bytes.len < end) return error.Corrupt;
    var found: ?struct { offset: usize, area: u32, bits: u16 } = null;
    var at: usize = directory_len;
    while (at < end) : (at += entry_len) {
        const entry = bytes[at..][0..entry_len];
        const offset = read(u32, entry, 12);
        if (offset < end or offset >= bytes.len) continue;
        const area = side(entry[0]) * side(entry[1]);
        // A cursor's hot spot is where an icon has the bits of a pixel. Who says none says how many colours there are.
        const said = if (is_cursor) 0 else read(u16, entry, 6);
        const bits = if (said != 0) said else std.math.log2_int_ceil(u32, side(entry[2]));
        if (found) |it| if (area < it.area or area == it.area and bits <= it.bits) continue;
        found = .{ .offset = offset, .area = area, .bits = bits };
    }
    return bytes[(found orelse return error.Corrupt).offset..];
}

/// A side of a picture, or a number of colours, which fit into a byte but for 256.
fn side(byte: u8) u32 {
    return if (byte == 0) 256 else byte;
}

fn read(comptime T: type, bytes: []const u8, at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

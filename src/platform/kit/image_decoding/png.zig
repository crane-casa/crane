//! kit/image_decoding's PNG decoder (decision 19): PNG datastreams to
//! RGBA8, in Zig - its zlib data through kit/inflate, which stops exactly
//! where truncated data does - so the WPT runner's results do not depend on
//! the machine's image libraries. W3C PNG (Third Edition),
//! specs/w3c/png-3.md, as a decoder that extracts the image:
//!
//! - every colour type and bit depth of Table 11.1, Adam7 interlacing (8.2),
//!   the five filter types (9.2-9.4), tRNS (11.3.1.1);
//! - of an animated PNG (12) the default image, the IDAT data, or, asked for a
//!   time (`ImageLimits.time`), what is seen then (`Played`, animation.zig);
//! - samples are delivered as stored; `said` finds what the file says of
//!   their colours, cICP or iCCP (GitHub #2011), for kit/image_colors. gAMA,
//!   cHRM, mDCV, cLLI and sBIT are skipped;
//! - 16-bit samples rescaled to 8 by 13.12's "most accurate" equation,
//!   floor(v * 255 / 65535 + 0.5), after tRNS is compared exactly (13.12);
//!   sub-8-bit greys by the same equation (v * 255 / (2^depth - 1));
//! - errors as 13.1 says, up to the image's dimensions: a signature or CRC
//!   mismatch on a critical chunk, an unknown critical chunk, a bad IHDR, a
//!   missing PLTE for an indexed image, a datastream that ends before its
//!   image data begins, are fatal (`Corrupt`); an ancillary chunk with a bad
//!   CRC, misplaced or of the wrong length is discarded; an out-of-range
//!   palette index is opaque black (13.1, now required); a missing IEND is
//!   tolerated once the image data is complete;
//! - the dimensions are known once the first IDAT chunk begins - its length
//!   and type read - as the browsers know them (libpng calls its info
//!   callback there, which is where Gecko's nsPNGDecoder posts the size; the
//!   png crate's read_info, under Chrome's SkPngRustCodec, stops there; and
//!   ImageIO, probed on macOS 27, has no size for smiley.png cut before it
//!   and one cut 8 bytes into it). From there nothing is fatal: data that
//!   ends early or goes bad leaves a partial image (the protocol's
//!   ImageDecodeStatus) - the whole scanlines decoded before that point, the
//!   rest transparent black - as libpng, which hands a row over only when it
//!   is whole, and the png crate decode it. An IDAT chunk's data is decoded
//!   as it arrives, before its CRC (streaming, as both do): a chunk cut short
//!   is decoded as far as it goes, and an IDAT whose CRC does not match is
//!   decoded and then ends the datastream, corrupt. A bad filter type, a
//!   zlib stream that is invalid or holds too few scanlines, and an invalid
//!   chunk after the image data are corrupt; a datastream that ends before
//!   the image data does is truncated. Of an interlaced image, the pixels of
//!   the passes decoded so far (not blown up to fill the gaps, as Gecko's
//!   ADAM7 interpolation shows a progressive load).

const std = @import("std");
const invariant = @import("invariant");
const platform = @import("platform");
const inflate = @import("kit_inflate");
const image_colors = @import("kit_image_colors");
const animation = @import("animation.zig");
const hot = invariant.hot;

const ImageError = platform.ImageError;

/// PNG 5.2.
const signature = "\x89PNG\r\n\x1a\n";

/// PNG 6.1, Table 11.1.
const ColorType = enum(u8) {
    greyscale = 0,
    truecolor = 2,
    indexed = 3,
    greyscale_alpha = 4,
    truecolor_alpha = 6,

    fn channels(self: ColorType) u8 {
        return switch (self) {
            .greyscale, .indexed => 1,
            .greyscale_alpha => 2,
            .truecolor => 3,
            .truecolor_alpha => 4,
        };
    }

    /// The bit depths Table 11.1 allows for the colour type.
    fn allows(self: ColorType, depth: u8) bool {
        return switch (self) {
            .greyscale => depth == 1 or depth == 2 or depth == 4 or depth == 8 or depth == 16,
            .indexed => depth == 1 or depth == 2 or depth == 4 or depth == 8,
            .truecolor, .greyscale_alpha, .truecolor_alpha => depth == 8 or depth == 16,
        };
    }
};

/// IHDR (11.2.1).
const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    color: ColorType,
    interlaced: bool,
};

/// A pass of the image: its origin and spacing in the reference image (8.2).
const Pass = struct { x0: u32, y0: u32, dx: u32, dy: u32 };

const adam7 = [7]Pass{
    .{ .x0 = 0, .y0 = 0, .dx = 8, .dy = 8 },
    .{ .x0 = 4, .y0 = 0, .dx = 8, .dy = 8 },
    .{ .x0 = 0, .y0 = 4, .dx = 4, .dy = 8 },
    .{ .x0 = 2, .y0 = 0, .dx = 4, .dy = 4 },
    .{ .x0 = 0, .y0 = 2, .dx = 2, .dy = 4 },
    .{ .x0 = 1, .y0 = 0, .dx = 2, .dy = 2 },
    .{ .x0 = 0, .y0 = 1, .dx = 1, .dy = 2 },
};
const no_interlace = [1]Pass{.{ .x0 = 0, .y0 = 0, .dx = 1, .dy = 1 }};

/// The pixels of `pass` across and down an image of `header`'s size.
fn passSize(header: Header, pass: Pass) struct { u32, u32 } {
    const w = if (header.width > pass.x0) (header.width - pass.x0 + pass.dx - 1) / pass.dx else 0;
    const h = if (header.height > pass.y0) (header.height - pass.y0 + pass.dy - 1) / pass.dy else 0;
    return .{ w, h };
}

/// The bytes of one scanline of `width` pixels, without its filter byte (7.2).
fn rowBytes(header: Header, width: u32) u64 {
    return (@as(u64, width) * header.color.channels() * header.depth + 7) / 8;
}

/// Whether `data` begins with the PNG signature: the MIME Sniffing signature
/// is Crane's to check; this is the decoder's own first check (13.1 item 1).
pub fn hasSignature(data: []const u8) bool {
    return data.len >= signature.len and std.mem.eql(u8, data[0..signature.len], signature);
}

/// Decode `bytes`, a PNG datastream - whole, or as much of one as the fetch
/// delivered. The pixels are OWNED by `allocator`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.DecodedImage {
    if (limits.time != 0) if (try decodeAt(allocator, bytes, limits)) |image| return image;
    return decodeDatastream(.pixels, allocator, bytes, limits);
}

/// The frames of an animated PNG (12, "Animated PNG").
const Played = struct {
    allocator: std.mem.Allocator,
    limits: platform.ImageLimits,
    /// The header, and the chunks before the image data that every frame has in common.
    header: []const u8 = &.{},
    shared: std.ArrayList([]const u8) = .empty,
    frames: std.ArrayList(animation.Frame) = .empty,
    /// The data of all of them, and how much of these are of each.
    data: std.ArrayList([]const u8) = .empty,
    ends: std.ArrayList(usize) = .empty,
    plays: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,

    fn deinit(self: *Played) void {
        self.shared.deinit(self.allocator);
        self.frames.deinit(self.allocator);
        self.data.deinit(self.allocator);
        self.ends.deinit(self.allocator);
    }

    /// Whether the file is one, whole and in its order: "it is an error if a frame control chunk is out of sequence", and such a file is the still image.
    fn read(self: *Played, bytes: []const u8) error{OutOfMemory}!bool {
        var count: ?u32 = null;
        var sequence: u32 = 0;
        var at: usize = signature.len;
        // Whether the frame that was said last has its data now.
        var in_frame = false;
        while (bytes.len - at >= 12) {
            const length = std.mem.readInt(u32, bytes[at..][0..4], .big);
            if (bytes.len - at - 12 < length) return false;
            const whole = bytes[at..][0 .. length + 12];
            const kind = whole[4..8];
            const data = whole[8..][0..length];
            at += whole.len;
            const is = struct {
                fn is(name: *const [4]u8, wanted: *const [4]u8) bool {
                    return std.mem.eql(u8, name, wanted);
                }
            }.is;
            if (is(kind, "IDAT") and self.ends.items.len == 0 and count == null) return false;
            if ((is(kind, "fcTL") or is(kind, "fdAT") or is(kind, "acTL")) and inflate.crc32(&.{ kind, data }) != std.mem.readInt(u32, whole[whole.len - 4 ..][0..4], .big)) return false;
            if (is(kind, "IHDR")) {
                if (length != 13) return false;
                self.header = data;
                self.width = std.mem.readInt(u32, data[0..4], .big);
                self.height = std.mem.readInt(u32, data[4..8], .big);
            } else if (is(kind, "acTL")) {
                if (length != 8 or count != null) return false;
                count = std.mem.readInt(u32, data[0..4], .big);
                self.plays = std.mem.readInt(u32, data[4..8], .big);
            } else if (is(kind, "fcTL")) {
                if (length != 26 or count == null or std.mem.readInt(u32, data[0..4], .big) != sequence) return false;
                sequence += 1;
                if (in_frame and self.data.items.len == self.dataBefore()) return false;
                if (in_frame) try self.ends.append(self.allocator, self.data.items.len);
                in_frame = true;
                const n = struct {
                    fn n(from: []const u8, k: usize) u32 {
                        return std.mem.readInt(u32, from[k..][0..4], .big);
                    }
                }.n;
                const parts = std.mem.readInt(u16, data[22..24], .big);
                const frame: animation.Frame = .{
                    .x = n(data, 12),
                    .y = n(data, 16),
                    .width = n(data, 4),
                    .height = n(data, 8),
                    // "If the denominator is 0, it is to be treated as if it were 100".
                    .delay = @as(u32, std.mem.readInt(u16, data[20..22], .big)) * 1000 / if (parts == 0) 100 else parts,
                    .leaves = switch (data[24]) {
                        0 => .itself,
                        1 => .nothing,
                        2 => .what_was,
                        else => return false,
                    },
                    .blends = switch (data[25]) {
                        0 => false,
                        1 => true,
                        else => return false,
                    },
                };
                if (frame.width == 0 or frame.height == 0 or @as(u64, frame.x) + frame.width > self.width or @as(u64, frame.y) + frame.height > self.height) return false;
                try self.frames.append(self.allocator, frame);
            } else if (is(kind, "IDAT")) {
                // (Without a frame control chunk before it "the static image is not part of the animation".)
                if (in_frame) try self.data.append(self.allocator, data);
            } else if (is(kind, "fdAT")) {
                if (length < 4 or !in_frame or std.mem.readInt(u32, data[0..4], .big) != sequence) return false;
                sequence += 1;
                try self.data.append(self.allocator, data[4..]);
            } else if (is(kind, "IEND")) {
                break;
            } else if (self.data.items.len == 0) try self.shared.append(self.allocator, whole);
        }
        if (in_frame) try self.ends.append(self.allocator, self.data.items.len);
        return count != null and self.frames.items.len == count.? and self.ends.items.len == count.? and self.data.items.len != 0;
    }

    fn dataBefore(self: *const Played) usize {
        return self.ends.getLastOrNull() orelse 0;
    }

    /// The frame as a file of its own, as the text has it: "a frame ... is decoded as if it were a PNG datastream" with the header's other fields and the chunks that all share.
    pub fn draw(self: *const Played, i: usize, canvas: []u8) ImageError!void {
        const frame = &self.frames.items[i];
        const from = if (i == 0) 0 else self.ends.items[i - 1];
        var file: std.ArrayList(u8) = .empty;
        defer file.deinit(self.allocator);
        try file.appendSlice(self.allocator, signature);
        var header: [13]u8 = self.header[0..13].*;
        std.mem.writeInt(u32, header[0..4], frame.width, .big);
        std.mem.writeInt(u32, header[4..8], frame.height, .big);
        try self.chunk(&file, "IHDR", &.{&header});
        for (self.shared.items) |whole| try file.appendSlice(self.allocator, whole);
        try self.chunk(&file, "IDAT", self.data.items[from..self.ends.items[i]]);
        try self.chunk(&file, "IEND", &.{});
        const image = decodeDatastream(.pixels, self.allocator, file.items, self.limits) catch |err| return if (err == error.OutOfMemory) err else {};
        defer image.free(self.allocator);
        animation.put(canvas, self.width, self.height, frame, image.pixels.slice());
    }

    fn chunk(self: *const Played, file: *std.ArrayList(u8), kind: *const [4]u8, parts: []const []const u8) error{OutOfMemory}!void {
        var length: usize = 0;
        for (parts) |part| length += part.len;
        var word: [4]u8 = undefined;
        std.mem.writeInt(u32, &word, @intCast(length), .big);
        try file.appendSlice(self.allocator, &word);
        const at = file.items.len;
        try file.appendSlice(self.allocator, kind);
        for (parts) |part| try file.appendSlice(self.allocator, part);
        std.mem.writeInt(u32, &word, inflate.crc32(&.{file.items[at..]}), .big);
        try file.appendSlice(self.allocator, &word);
    }
};

/// As it is `limits.time` ms after it began to play; null for a file that is no animation.
fn decodeAt(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!?platform.DecodedImage {
    if (!(try metadata(bytes, limits)).moves) return null;
    var played: Played = .{ .allocator = allocator, .limits = limits };
    defer played.deinit();
    if (!try played.read(bytes)) return null;
    const frames = played.frames.items;
    const pixels = try animation.composed(allocator, played.width, played.height, frames, animation.frameAt(frames, played.plays, limits.time), &played);
    return .{ .width = played.width, .height = played.height, .pixels = .from(pixels), .status = .complete, .empty = false };
}

/// decodeImageMetadata's PNG ([ruling imgdecode1-1]): the same chunk walk as
/// `decode`, ended where the dimensions become known - the first IDAT
/// chunk's header (the module comment) - so the two fail at exactly the same
/// places, with the same errors. Nothing is allocated.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    return decodeDatastream(.header, .failing, bytes, limits);
}

/// What the file says of its colours (4.3): cICP before iCCP, and that before what says that they are sRGB's. The chunks stand before the image data (5.6); of one with a
/// bad CRC nothing is read.
pub fn said(arena: std.mem.Allocator, file: []const u8) error{OutOfMemory}!image_colors.Said {
    var profile: ?[]const u8 = null;
    var at: usize = signature.len;
    while (at + 12 <= file.len) {
        const length = std.mem.readInt(u32, file[at..][0..4], .big);
        const kind = file[at + 4 ..][0..4];
        if (file.len - at - 12 < length or std.mem.eql(u8, kind, "IDAT")) break;
        const data = file[at + 8 ..][0..length];
        at += 12 + @as(usize, length);
        const is_codes = std.mem.eql(u8, kind, "cICP");
        if (!is_codes and !std.mem.eql(u8, kind, "iCCP")) continue;
        if (inflate.crc32(&.{ kind, data }) != std.mem.readInt(u32, file[at - 4 ..][0..4], .big)) continue;
        // 11.3.2.6: the colours of a PNG are RGB (0) in the full range (1).
        if (is_codes and data.len == 4 and data[2] == 0 and data[3] == 1) return .{ .cicp = .{ .primaries = data[0], .transfer = data[1] } };
        if (!is_codes and profile == null) profile = data;
    }
    // 11.3.2.3: a name, how it is packed (0: deflate), and the profile. As much of it as those have that this reads.
    const packed_ = profile orelse return .nothing;
    const name = std.mem.indexOfScalar(u8, packed_[0..@min(packed_.len, 80)], 0) orelse return .nothing;
    if (packed_.len < name + 2 or packed_[name + 1] != 0) return .nothing;
    const room = try arena.alloc(u8, most_of_profile);
    const read = inflate.zlib(room, packed_[name + 2 ..]);
    return if (read.end == .invalid) .nothing else .{ .icc = room[0..read.len] };
}

/// How the picture is to be turned, by its Exif data (11.3.4.5): 1 where it has none that say it. The chunk stands anywhere, behind the image data too, whose bytes are not looked at. (Chrome 160,
/// Firefox 162 and Safari 27.3 turn it by one there as well; the older way, Exif in a text chunk, is no browser's.)
pub fn orientation(file: []const u8) u8 {
    var at: usize = signature.len;
    while (at + 12 <= file.len) {
        const length = std.mem.readInt(u32, file[at..][0..4], .big);
        if (file.len - at - 12 < length) return 1;
        if (std.mem.eql(u8, file[at + 4 ..][0..4], "eXIf")) return exifOrientation(file[at + 8 ..][0..length]);
        at += 12 + @as(usize, length);
    }
    return 1;
}

/// The orientation that the first directory of `data`, a TIFF file, says (TIFF 6.0 2, tag 274).
fn exifOrientation(data: []const u8) u8 {
    if (data.len < 8) return 1;
    const order: std.builtin.Endian = if (std.mem.startsWith(u8, data, "II*\x00")) .little else if (std.mem.startsWith(u8, data, "MM\x00*")) .big else return 1;
    const from = std.mem.readInt(u32, data[4..8], order);
    if (from > data.len or data.len - from < 2) return 1;
    const entries = data[from + 2 ..];
    for (0..@min(std.mem.readInt(u16, data[from..][0..2], order), entries.len / 12)) |i| {
        const entry = entries[i * 12 ..][0..12];
        if (std.mem.readInt(u16, entry[0..2], order) != 274) continue;
        const value = std.mem.readInt(u16, entry[8..10], order);
        return if (value >= 1 and value <= 8) @intCast(value) else 1;
    }
    return 1;
}

/// The curves and the primaries of a profile stand in its first few thousand bytes.
const most_of_profile = 1 << 18;

/// The data of the IDAT chunks, one after the other (10.1): of a single one
/// where they are, of several in a copy.
const ImageData = struct {
    first: []const u8 = &.{},
    joined: std.ArrayList(u8) = .empty,

    fn add(self: *ImageData, allocator: std.mem.Allocator, data: []const u8) ImageError!void {
        if (data.len == 0) return;
        if (self.first.len == 0) {
            self.first = data;
            return;
        }
        if (self.joined.items.len == 0) self.joined.appendSlice(allocator, self.first) catch return error.OutOfMemory;
        self.joined.appendSlice(allocator, data) catch return error.OutOfMemory;
    }

    fn bytes(self: *const ImageData) []const u8 {
        return if (self.joined.items.len == 0) self.first else self.joined.items;
    }
};

/// What a walk of the datastream makes: its pixels, or only its header.
const Walk = enum { pixels, header };

fn WalkResult(comptime walk: Walk) type {
    return switch (walk) {
        .pixels => platform.DecodedImage,
        .header => platform.ImageMetadata,
    };
}

fn decodeDatastream(comptime walk: Walk, allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!WalkResult(walk) {
    if (!hasSignature(bytes)) return error.Corrupt;

    var header: ?Header = null;
    var palette: ?[]const u8 = null;
    var transparency: ?[]const u8 = null;
    var image_data: ImageData = .{};
    defer image_data.joined.deinit(allocator);
    // IDAT chunks are consecutive (5.6); the run ends at the next chunk.
    var idat_state: enum { before, in_run, after } = .before;
    // How the chunk stream ended once the image data had begun (before
    // that, an error is fatal): at IEND or the data's end between chunks
    // (null), with the data ending inside a chunk, or at an invalid chunk.
    var ended: ?platform.ImageDecodeStatus = null;
    var saw_iend = false;
    var moves = false;

    var pos: usize = signature.len;
    chunks: while (bytes.len - pos >= 8) {
        // 5.3: length, type, data, CRC.
        const length = std.mem.readInt(u32, bytes[pos..][0..4], .big);
        const kind = bytes[pos + 4 ..][0..4];
        const valid_kind = for (kind) |c| {
            if (!std.ascii.isAlphabetic(c)) break false;
        } else true;
        if (length > std.math.maxInt(i32) or !valid_kind) {
            if (idat_state == .before) return error.Corrupt;
            ended = .corrupt;
            break;
        }
        const is_idat = std.mem.eql(u8, kind, "IDAT");
        // The image data begins: the dimensions are known. What its CRC says,
        // or whether all of it is there, comes too late to change them, so
        // the header walk does not read it (GitHub #1175: the CRC of a
        // photograph's data was a millisecond of the thread that runs script).
        if (walk == .header and is_idat) {
            const h = header orelse return error.Corrupt;
            if (h.color == .indexed and palette == null) return error.Corrupt;
            return .{ .width = h.width, .height = h.height, .moves = moves };
        }
        // 5.4: bit 5 of the first byte clear means critical.
        const critical = kind[0] & 0x20 == 0;
        if (bytes.len - pos - 8 < @as(usize, length) + 4) {
            // A chunk cut short ends the datastream (an unexpected end,
            // 13.1). Before the image data, what came before decides; an
            // IDAT's data is decoded as far as it goes, as a streaming
            // decoder decodes it before its CRC arrives.
            if (is_idat and idat_state != .after) {
                const h = header orelse return error.Corrupt;
                if (h.color == .indexed and palette == null) return error.Corrupt;
                const available = bytes[pos + 8 ..][0..@min(length, bytes.len - pos - 8)];
                try image_data.add(allocator, available);
                idat_state = .in_run;
            }
            if (idat_state != .before) ended = .truncated;
            break;
        }
        const data = bytes[pos + 8 ..][0..length];
        const stored_crc = std.mem.readInt(u32, bytes[pos + 8 + length ..][0..4], .big);
        pos += 12 + @as(usize, length);

        if (inflate.crc32(&.{ kind, data }) != stored_crc) {
            // 13.1 item 3: a CRC mismatch is a corrupted datastream - fatal
            // for the chunks the image needs; an ancillary chunk is dropped.
            if (!critical) continue;
            if (idat_state == .before and !is_idat) return error.Corrupt;
            // Once the image data has begun: an IDAT's data has been decoded
            // by the time its CRC is checked; the datastream ends there.
            if (is_idat and idat_state != .after) {
                const h = header orelse return error.Corrupt;
                if (h.color == .indexed and palette == null) return error.Corrupt;
                try image_data.add(allocator, data);
                idat_state = .in_run;
            }
            ended = .corrupt;
            break;
        }

        if (idat_state == .in_run and !is_idat) idat_state = .after;
        if (header == null and !std.mem.eql(u8, kind, "IHDR")) return error.Corrupt;

        if (std.mem.eql(u8, kind, "IHDR")) {
            if (header != null) {
                if (idat_state == .before) return error.Corrupt;
                ended = .corrupt;
                break;
            }
            header = try parseHeader(data);
            try checkLimits(header.?, limits);
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            // 11.2.2: one PLTE, before the image data.
            if (idat_state != .before) {
                ended = .corrupt;
                break;
            }
            if (palette != null) return error.Corrupt;
            const entries = data.len / 3;
            const valid = data.len % 3 == 0 and entries >= 1 and entries <= 256;
            switch (header.?.color) {
                // Required, and needed: a bad one is fatal.
                .indexed => {
                    if (!valid) return error.Corrupt;
                    palette = data;
                },
                // A suggested palette for a truecolour image: not needed.
                .truecolor, .truecolor_alpha => {},
                // 11.2.2: PLTE "shall not appear" for greyscale; nothing
                // here needs it, so it is ignored (13.1's "invalid PLTE in a
                // truecolour image" leniency).
                .greyscale, .greyscale_alpha => {},
            }
        } else if (is_idat) {
            if (header.?.color == .indexed and palette == null) return error.Corrupt;
            switch (idat_state) {
                .before, .in_run => {
                    idat_state = .in_run;
                    try image_data.add(allocator, data);
                },
                // IDAT chunks not consecutive: the image data ended at the
                // first run; a later IDAT is extra data, ignored.
                .after => {},
            }
        } else if (std.mem.eql(u8, kind, "IEND")) {
            saw_iend = true;
            break :chunks;
        } else if (std.mem.eql(u8, kind, "acTL")) {
            moves = true;
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            // 11.3.1.1: before the image data, after PLTE, of the length its
            // colour type says; anything else is discarded.
            if (idat_state != .before or transparency != null) continue;
            switch (header.?.color) {
                .greyscale => if (data.len == 2) {
                    transparency = data;
                },
                .truecolor => if (data.len == 6) {
                    transparency = data;
                },
                .indexed => if (palette) |p| {
                    // No more entries than the palette has.
                    transparency = data[0..@min(data.len, p.len / 3)];
                },
                .greyscale_alpha, .truecolor_alpha => {},
            }
        } else if (critical) {
            // 13.1: an unknown critical chunk is fatal - before the image
            // data; after it, the datastream ends there.
            if (idat_state == .before) return error.Corrupt;
            ended = .corrupt;
            break;
        }
        // Any other ancillary chunk - colour space, text, time, animation,
        // and every unknown one - is skipped.
    } else {
        // Fewer bytes than a chunk's length and type: the datastream ended
        // inside a chunk, unless it ended between two.
        if (bytes.len != pos and idat_state != .before) ended = .truncated;
    }

    const h = header orelse return error.Corrupt;
    // No image data begun: the dimensions were never known (libpng's info
    // callback comes with the first IDAT).
    if (idat_state == .before) return error.Corrupt;
    // How the datastream ended: whole, at its IEND; truncated, before it; or
    // at an invalid chunk.
    const datastream: platform.ImageDecodeStatus = ended orelse if (saw_iend) .complete else .truncated;
    return switch (walk) {
        .header => invariant.fail(@src(), "the header walk returned at the first IDAT"),
        .pixels => decodeImageData(allocator, h, image_data.bytes(), palette, transparency, datastream),
    };
}

/// IHDR's 13 bytes (11.2.1), checked.
fn parseHeader(data: []const u8) ImageError!Header {
    if (data.len != 13) return error.Corrupt;
    const width = std.mem.readInt(u32, data[0..4], .big);
    const height = std.mem.readInt(u32, data[4..8], .big);
    // 11.2.1: zero is invalid; the maximum is 2^31 - 1.
    if (width == 0 or height == 0 or width > std.math.maxInt(i32) or height > std.math.maxInt(i32)) return error.Corrupt;
    const depth = data[8];
    const color = std.enums.fromInt(ColorType, data[9]) orelse return error.Corrupt;
    if (!color.allows(depth)) return error.Corrupt;
    // Compression method 0, filter method 0, interlace method 0 or 1.
    if (data[10] != 0 or data[11] != 0 or data[12] > 1) return error.Corrupt;
    return .{ .width = width, .height = height, .depth = depth, .color = color, .interlaced = data[12] == 1 };
}

fn checkLimits(header: Header, limits: platform.ImageLimits) ImageError!void {
    if (header.width > limits.max_dimension or header.height > limits.max_dimension) return error.TooLarge;
    if (@as(u64, header.width) * header.height > limits.max_pixels) return error.TooLarge;
}

/// Inflate the image data, undo the filters pass by pass and write RGBA8.
/// The scanlines the data holds whole are decoded; the image is partial
/// when that is not all of them, and `datastream` - how the chunk stream
/// ended - says why: truncated when it ended before its IEND, corrupt when
/// an invalid chunk ended it or when, whole, it holds too little image data
/// (13.1's "short image data").
fn decodeImageData(
    allocator: std.mem.Allocator,
    header: Header,
    compressed: []const u8,
    palette: ?[]const u8,
    transparency: ?[]const u8,
    datastream: platform.ImageDecodeStatus,
) ImageError!platform.DecodedImage {
    const passes: []const Pass = if (header.interlaced) &adam7 else &no_interlace;
    // The size of the filtered image data (7.2, 8.2): each pass's scanlines,
    // each with its filter byte. Empty passes have no scanlines.
    var raw_len: u64 = 0;
    for (passes) |pass| {
        const w, const h = passSize(header, pass);
        if (w == 0 or h == 0) continue;
        raw_len += (rowBytes(header, w) + 1) * h;
    }
    const pixel_len = @as(u64, header.width) * header.height * 4;
    if (raw_len > std.math.maxInt(usize) or pixel_len > std.math.maxInt(usize)) return error.TooLarge;

    // 8 bits of each of red, green, blue and alpha, the rows in order: the
    // scanlines are the pixels, each with its filter byte before it. They are
    // inflated where the pixels will be, and each row moved down by the filter
    // bytes before it while its filter is undone.
    const in_place = header.color == .truecolor_alpha and header.depth == 8 and !header.interlaced;

    // zlib (10.1): as many bytes as the scanlines take, as far as the data
    // goes - exactly, so that a truncated image's last rows are the ones its
    // data holds whole.
    var buffer = try platform.DecodedImage.allocPixels(allocator, @intCast(raw_len));
    defer platform.DecodedImage.freePixels(allocator, buffer);
    const raw = buffer[0..inflate.zlib(buffer, compressed).len];

    var pixels = if (in_place) buffer else try platform.DecodedImage.allocPixels(allocator, @intCast(pixel_len));
    errdefer if (!in_place) platform.DecodedImage.freePixels(allocator, pixels);
    // What the data does not reach is transparent black: of an interlaced
    // image, anything; of any other, the rows from the first that is missing.
    if (header.interlaced) @memset(pixels, 0);
    var converter: Converter = .init(header, palette orelse &.{}, transparency);

    var offset: usize = 0;
    var rows: u64 = 0;
    var bad_filter = false;
    passes: for (passes) |pass| {
        const w, const h = passSize(header, pass);
        if (w == 0 or h == 0) continue;
        const stride: usize = @intCast(rowBytes(header, w));
        // The filter's "corresponding byte of the pixel to the left" (9.2):
        // a whole pixel back, at least one byte.
        const bpp: usize = @max(1, (@as(usize, header.color.channels()) * header.depth) / 8);
        var previous: ?[]const u8 = null;
        for (0..h) |row| {
            // A scanline the data does not hold whole is not decoded.
            if (raw.len - offset < stride + 1) break :passes;
            const filter = raw[offset];
            const filtered = raw[offset + 1 ..][0..stride];
            const line = if (in_place) pixels[row * stride ..][0..stride] else filtered;
            offset += stride + 1;
            unfilter(filter, line, filtered, previous, bpp) catch {
                bad_filter = true;
                break :passes;
            };
            previous = line;
            if (!in_place) converter.writeRow(pixels, line, pass, @intCast(row), w);
            rows += 1;
        }
    }
    if (!header.interlaced) @memset(pixels[@intCast(rows * header.width * 4)..@intCast(pixel_len)], 0);
    if (in_place) {
        // Without the room of the filter bytes: in place where the allocator
        // can, and this buffer's own no more.
        pixels = allocator.remap(buffer, @intCast(pixel_len)) orelse moved: {
            const moved = try platform.DecodedImage.allocPixels(allocator, @intCast(pixel_len));
            @memcpy(moved, buffer[0..moved.len]);
            platform.DecodedImage.freePixels(allocator, buffer);
            break :moved moved;
        };
        buffer = &.{};
    }
    const status: platform.ImageDecodeStatus = if (offset == raw_len and !bad_filter)
        // Every scanline: complete - unless an invalid chunk came after
        // them (the pixels are whole, the datastream is not without errors).
        (if (datastream == .corrupt) .corrupt else .complete)
    else if (bad_filter or datastream == .complete)
        .corrupt
    else
        datastream;
    return .{
        .width = header.width,
        .height = header.height,
        .pixels = platform.Bytes.from(pixels),
        .status = status,
        .empty = status != .complete and rows == 0,
    };
}

/// Undo filter type `filter` (9.2-9.4): `filtered` becomes `line`, which is
/// where it stands, or before it in the same memory. `previous` is the
/// unfiltered scanline above in the same pass, null for its first.
fn unfilter(filter: u8, line: []u8, filtered: []const u8, previous: ?[]const u8, bpp: usize) ImageError!void {
    switch (filter) {
        0 => if (line.ptr != filtered.ptr) moveDown(line, filtered),
        // Sub: Recon(x) = Filt(x) + Recon(a).
        // Average: Recon(x) = Filt(x) + floor((Recon(a) + Recon(b)) / 2).
        // Paeth: Recon(x) = Filt(x) + PaethPredictor(Recon(a), Recon(b), Recon(c)).
        inline 1, 3, 4 => |kind| switch (bpp) {
            inline 3, 4 => |pixel_bytes| unfilterPixels(pixel_bytes, kind, line, filtered, previous),
            else => for (line, filtered, 0..) |*x, filt, i| {
                const a: u8 = if (i >= bpp) line[i - bpp] else 0;
                const b: u8 = if (previous) |up| up[i] else 0;
                const c: u8 = if (i >= bpp) (if (previous) |up| up[i - bpp] else 0) else 0;
                x.* = filt +% switch (kind) {
                    1 => a,
                    3 => @as(u8, @intCast((@as(u16, a) + b) / 2)),
                    else => paeth(a, b, c),
                };
            },
        },
        // Up: Recon(x) = Filt(x) + Recon(b).
        2 => if (previous) |up| {
            const Step = @Vector(16, u8);
            var i: usize = 0;
            while (line.len - i >= 16) : (i += 16) line[i..][0..16].* = @as(Step, filtered[i..][0..16].*) +% @as(Step, up[i..][0..16].*);
            for (line[i..], filtered[i..], up[i..]) |*x, filt, b| x.* = filt +% b;
        } else if (line.ptr != filtered.ptr) moveDown(line, filtered),
        // 9.2: filter types 0 to 4 only.
        else => return error.Corrupt,
    }
}

/// Copies `from` to `to`, which begins before it.
fn moveDown(to: []u8, from: []const u8) void {
    var i: usize = 0;
    while (to.len - i >= 16) : (i += 16) to[i..][0..16].* = @as(@Vector(16, u8), from[i..][0..16].*);
    for (to[i..], from[i..]) |*x, y| x.* = y;
}

/// `unfilter` for the filters that read the pixel to the left, of an image
/// whose pixel has `bpp` bytes, 3 or 4: a pixel at a time, as four bytes in one
/// register either way.
fn unfilterPixels(comptime bpp: usize, comptime filter: u8, line: []u8, filtered: []const u8, previous: ?[]const u8) void {
    // One scanline is whole pixels.
    const to = pixelsOf(bpp, line);
    const from = pixelsOf(bpp, filtered);
    if (previous) |up| {
        unfilterUnder(bpp, filter, to, from, pixelsOf(bpp, up));
    } else {
        var a: Pixel = @splat(0);
        for (to, from) |*x, *filt| {
            a = load(bpp, filt) +% switch (filter) {
                // With nothing above it Paeth's is the one to the left.
                1, 4 => a,
                else => half(a, @splat(0)),
            };
            store(bpp, x, a);
        }
    }
}

const Pixel = @Vector(4, u8);

fn pixelsOf(comptime bpp: usize, bytes: anytype) (if (@TypeOf(bytes) == []u8) [][bpp]u8 else []const [bpp]u8) {
    return @as(if (@TypeOf(bytes) == []u8) [*][bpp]u8 else [*]const [bpp]u8, @ptrCast(bytes.ptr))[0 .. bytes.len / bpp];
}

fn load(comptime bpp: usize, from: *const [bpp]u8) callconv(hot) Pixel {
    if (bpp == 4) return from.*;
    const two: *align(1) const u16 = @ptrCast(from[0..2]);
    return @bitCast(@as(u32, two.*) | @as(u32, from[2]) << 16);
}

fn store(comptime bpp: usize, to: *[bpp]u8, pixel: Pixel) callconv(hot) void {
    if (bpp == 4) {
        to.* = pixel;
        return;
    }
    const all: u32 = @bitCast(pixel);
    const two: *align(1) u16 = @ptrCast(to[0..2]);
    two.* = @truncate(all);
    to[2] = @truncate(all >> 16);
}

/// floor((a + b) / 2) of each byte: the processors' own mean goes up, and is one
/// too many where just one of the two is odd.
fn half(a: Pixel, b: Pixel) callconv(hot) Pixel {
    const Wide = @Vector(4, u16);
    const up: Pixel = @truncate((@as(Wide, a) +% @as(Wide, b) +% @as(Wide, @splat(1))) >> @splat(1));
    return up -% ((a ^ b) & @as(Pixel, @splat(1)));
}

fn unfilterUnder(comptime bpp: usize, comptime filter: u8, to: [][bpp]u8, from: []const [bpp]u8, above: []const [bpp]u8) void {
    var a: Pixel = @splat(0);
    var c: Pixel = @splat(0);
    for (to, from, above) |*x, *filt, *up| {
        const own = load(bpp, filt);
        const b = load(bpp, up);
        a = own +% switch (filter) {
            1 => a,
            3 => half(a, b),
            else => paethPixel(a, b, c),
        };
        c = b;
        store(bpp, x, a);
    }
}

/// `paeth` of each byte of a pixel.
fn paethPixel(a: Pixel, b: Pixel, c: Pixel) callconv(hot) Pixel {
    const Wide = @Vector(4, i16);
    const wide_a: Wide = a;
    const wide_b: Wide = b;
    const wide_c: Wide = c;
    // p - a, p - b and p - c, where p is a + b - c. (None of these can go over.)
    const from_a = wide_b -% wide_c;
    const from_b = wide_a -% wide_c;
    const from_c = from_a +% from_b;
    const pa = @max(from_a, -%from_a);
    const pb = @max(from_b, -%from_b);
    const pc = @max(from_c, -%from_c);
    // a where its distance is the least, then b, then c.
    const least = @min(pa, pb, pc);
    const picked = @select(i16, least == pa, wide_a, @select(i16, least == pb, wide_b, wide_c));
    return @truncate(@as(@Vector(4, u16), @bitCast(picked)));
}

/// 9.4's PaethPredictor.
fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    return if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
}

/// Samples to RGBA8.
const Converter = struct {
    header: Header,
    transparency: ?[]const u8,
    /// Of an image whose pixel is one sample of up to 8 bits, a grey or an
    /// index: the pixel of each value.
    pixels_of: [256][4]u8,

    fn init(header: Header, palette: []const u8, transparency: ?[]const u8) Converter {
        var self: Converter = .{ .header = header, .transparency = transparency, .pixels_of = undefined };
        if (header.depth <= 8) switch (header.color) {
            .greyscale => for (self.pixels_of[0 .. @as(usize, 1) << @intCast(header.depth)], 0..) |*pixel, v| {
                pixel.* = self.greyPixel(@intCast(v));
            },
            .indexed => for (&self.pixels_of, 0..) |*pixel, index| {
                // 13.1: an out-of-range index is opaque black.
                pixel.* = if (index * 3 + 3 > palette.len) .{ 0, 0, 0, 255 } else .{
                    palette[index * 3],
                    palette[index * 3 + 1],
                    palette[index * 3 + 2],
                    if (transparency) |t| (if (index < t.len) t[index] else 255) else 255,
                };
            },
            .truecolor, .greyscale_alpha, .truecolor_alpha => {},
        };
        return self;
    }

    /// Write pass row `row` (`width` pixels, unfiltered) into `pixels`.
    fn writeRow(self: *const Converter, pixels: []u8, line: []const u8, pass: Pass, row: u32, width: u32) void {
        const y = pass.y0 + row * pass.dy;
        const to = pixels[@as(usize, y) * self.header.width * 4 ..][0 .. @as(usize, self.header.width) * 4];
        if (self.header.depth == 8 and pass.dx == 1) switch (self.header.color) {
            .truecolor => if (self.transparency == null) return writeOpaque(to, line),
            .greyscale, .indexed => {
                for (line, 0..) |v, x| to[x * 4 ..][0..4].* = self.pixels_of[v];
                return;
            },
            .greyscale_alpha, .truecolor_alpha => {},
        };
        for (0..width) |column| to[(pass.x0 + column * pass.dx) * 4 ..][0..4].* = self.pixelOf(line, column);
    }

    /// A row of red, green and blue, 8 bits each: four bytes are read for
    /// three, and the fourth becomes the alpha.
    fn writeOpaque(to: []u8, line: []const u8) void {
        const at_once = 4;
        var x: usize = 0;
        while (line.len - x * 3 > at_once * 3) : (x += at_once) {
            const from = line[x * 3 ..][0 .. at_once * 3 + 1];
            const four = to[x * 4 ..][0 .. at_once * 4];
            inline for (0..at_once) |i| std.mem.writeInt(u32, four[i * 4 ..][0..4], std.mem.readInt(u32, from[i * 3 ..][0..4], .little) | 0xff00_0000, .little);
        }
        while (line.len > x * 3) : (x += 1) to[x * 4 ..][0..4].* = line[x * 3 ..][0..3].* ++ [1]u8{255};
    }

    fn pixelOf(self: *const Converter, line: []const u8, column: usize) [4]u8 {
        const first = column * self.header.color.channels();
        switch (self.header.color) {
            .greyscale, .indexed => {
                const v = self.sample(line, first);
                return if (self.header.depth <= 8) self.pixels_of[v] else self.greyPixel(v);
            },
            .truecolor => {
                const r = self.sample(line, first);
                const g = self.sample(line, first + 1);
                const b = self.sample(line, first + 2);
                return .{ self.scale(r), self.scale(g), self.scale(b), if (self.isTransparentColor(r, g, b)) 0 else 255 };
            },
            .greyscale_alpha => {
                const grey = self.scale(self.sample(line, first));
                return .{ grey, grey, grey, self.scale(self.sample(line, first + 1)) };
            },
            .truecolor_alpha => return .{
                self.scale(self.sample(line, first)),
                self.scale(self.sample(line, first + 1)),
                self.scale(self.sample(line, first + 2)),
                self.scale(self.sample(line, first + 3)),
            },
        }
    }

    fn greyPixel(self: *const Converter, v: u16) [4]u8 {
        const grey = self.scale(v);
        return .{ grey, grey, grey, if (self.isTransparentGrey(v)) 0 else 255 };
    }

    /// Sample `index` of the scanline, at the image's bit depth: packed most
    /// significant bits first below 8 (7.2), two bytes big-endian at 16 (7.1).
    fn sample(self: *const Converter, line: []const u8, index: usize) u16 {
        return switch (self.header.depth) {
            16 => std.mem.readInt(u16, line[index * 2 ..][0..2], .big),
            8 => line[index],
            else => |depth| blk: {
                const per_byte = 8 / depth;
                const byte = line[index / per_byte];
                const shift: u3 = @intCast(8 - depth * (index % per_byte + 1));
                const mask = (@as(u16, 1) << @intCast(depth)) - 1;
                break :blk (byte >> shift) & mask;
            },
        };
    }

    /// 13.12: output = floor(input * 255 / (2^depth - 1) + 0.5).
    fn scale(self: *const Converter, v: u16) u8 {
        const max: u32 = (@as(u32, 1) << @intCast(self.header.depth)) - 1;
        return @intCast((@as(u32, v) * 255 + max / 2) / max);
    }

    /// 11.3.1.1: a greyscale image's single transparent grey, compared at
    /// the image's own depth (13.12: exactly, before rescaling).
    fn isTransparentGrey(self: *const Converter, v: u16) bool {
        const t = self.transparency orelse return false;
        return std.mem.readInt(u16, t[0..2], .big) == v;
    }

    fn isTransparentColor(self: *const Converter, r: u16, g: u16, b: u16) bool {
        const t = self.transparency orelse return false;
        return std.mem.readInt(u16, t[0..2], .big) == r and
            std.mem.readInt(u16, t[2..4], .big) == g and
            std.mem.readInt(u16, t[4..6], .big) == b;
    }
};

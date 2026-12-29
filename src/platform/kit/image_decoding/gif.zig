//! kit/image_decoding's GIF decoder (decision 19c): GIF87a and GIF89a to
//! RGBA8, in Zig. specs/w3c/gif89a.txt is the format; what a browser does
//! where it is silent or where files break it is the browsers' choice
//! (golden rule 2). Read 2026-10-12, their design and not their code:
//! Firefox's image/decoders/nsGIFDecoder2.cpp, Safari's
//! Source/WebCore/platform/image-decoders/gif/GIFImageReader.cpp and
//! GIFImageDecoder.cpp, and Chrome's Wuffs std/gif/decode_gif.wuffs and
//! std/lzw/decode_lzw.wuffs as Skia's src/codec/SkWuffsCodec.cpp drives it.
//! Firefox and Safari both descend from Netscape's decoder and agree with
//! each other where Chrome differs, so most rules below are theirs.
//!
//! - Asked for a time (`ImageLimits.time`) an animated GIF is as it is then (`Played`, animation.zig).
//! - The default image of an animated GIF is its first frame, drawn onto a transparent canvas of the logical screen's
//!   size. Nothing after the first frame's data is read.
//! - The logical screen (18): when the first frame is wider or taller than
//!   the screen, or the file is GIF87a, the screen becomes the first frame's
//!   size and the frame moves to (0, 0) (as Firefox and Safari
//!   have it; Chrome instead grows the screen to cover the frame). A frame with no width or height
//!   takes the screen's (Firefox, Safari); with neither, there is no image.
//!   The rest of a frame outside the screen is clipped.
//! - The background colour index is ignored: what the frame does not cover
//!   is transparent (all three).
//! - Colour tables (19, 21): the local table if the frame has one, else the
//!   global one. An index with no entry - past the table, or with no table at
//!   all - is opaque black. The browsers split three ways here (Chrome:
//!   opaque black, Wuffs pads its palette with it; Firefox: the index wraps
//!   within the table's power-of-two size, and entries past the table, or no
//!   table, are opaque white; Safari: the pixel is left transparent). The
//!   GIF spec is silent, so the integrator settled it (2026-10-12) by
//!   analogy with PNG 13.1's rule for an out-of-range palette index, which
//!   png.zig follows - also Chrome's. This is the built-in decoder only: a
//!   platform that links out to the OS's decoder may differ.
//! - The Graphic Control Extension (23) before the frame sets its
//!   transparent index: those pixels are transparent black. The last one
//!   before the frame applies; a block size under 4 still reads 4 bytes
//!   (Firefox, Safari), and a block size of 0 ends the extension (16, a
//!   block terminator; Firefox). Comment, Plain Text, Application and
//!   unknown extensions are skipped, whatever the version. A NETSCAPE2.0 or
//!   ANIMEXTS1.0 application block's sub-blocks are read as Firefox and
//!   Safari read them (at least 3 bytes each; kind 1, looping, and 2,
//!   buffering, are allowed, any other kind is corrupt).
//! - Before the first frame, anything but an extension or an image
//!   descriptor - the trailer, or junk - means there is no image (corrupt).
//! - LZW (Appendix F): `readStrings`, written from the standard. A code size of 0 or 1, which the standard does not allow, is read as any other
//!   (Chrome 160 and Safari 27.3 read 1 so, Chrome 0 too; Firefox 162 stays at two bits, and Safari has no image of 0). A code that has no string yet
//!   is read as the next one that would have it, the string before it and that string's first index again (Firefox and Safari; Chrome ends the
//!   picture there), but nothing is built on it: a string that would begin with it is none. A code that has no string and nothing before it, or
//!   whose string is none, is where the picture is damaged: what came before it is shown.
//! - Interlaced frames (Appendix E): four passes, rows 0, 4, 2 and 1 modulo
//!   8, 8, 4 and 2.
//! - The frame's data ends at its end code, at its block terminator, or when
//!   every pixel is decoded; pixels the data did not reach stay transparent
//!   (Firefox, Safari; WPT's own
//!   26-byte 1x1 GIF has no LZW data at all). Data past the last pixel is
//!   ignored. A missing trailer after the first frame is no matter.
//! - The dimensions are known at the first image descriptor (the screen as
//!   adjusted below): Gecko's nsGIFDecoder2 posts the size there (BeginGIF),
//!   and Chrome's Wuffs decoder has the image's configuration from it;
//!   ImageIO, probed on macOS 27, has no size until the whole first frame
//!   has arrived - the minority. Before it, a file that ends or breaks has no
//!   image (corrupt). After it, nothing is fatal: a file that ENDS before the
//!   frame's data does (no end code, no terminator, pixels missing) is a
//!   truncated partial image, and data that breaks - a minimum code size
//!   over 11, a code without a string - a corrupt one (the
//!   protocol's ImageDecodeStatus), with the pixels decoded before that
//!   point and the rest transparent.
//! - Limits: the logical screen, as adjusted above, is checked against them
//!   before the canvas is allocated.

const std = @import("std");
const platform = @import("platform");
const animation = @import("animation.zig");
const hot = @import("invariant").hot;

const ImageError = platform.ImageError;

/// Whether `bytes` begins with a GIF signature and version (17).
pub fn hasSignature(bytes: []const u8) bool {
    return bytes.len >= 6 and (std.mem.eql(u8, bytes[0..6], "GIF87a") or std.mem.eql(u8, bytes[0..6], "GIF89a"));
}

/// The bytes still to read.
const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,

    fn take(self: *Reader, n: usize) ?[]const u8 {
        if (self.bytes.len - self.pos < n) return null;
        defer self.pos += n;
        return self.bytes[self.pos..][0..n];
    }

    fn byte(self: *Reader) ?u8 {
        const b = self.take(1) orelse return null;
        return b[0];
    }

    /// Skip data sub-blocks up to and including their block terminator
    /// (15, 16). Null if the data ends first.
    fn skipSubBlocks(self: *Reader) ?void {
        while (true) {
            const len = self.byte() orelse return null;
            if (len == 0) return;
            _ = self.take(len) orelse return null;
        }
    }
};

fn readU16(bytes: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, bytes[at..][0..2], .little);
}

/// Decode `bytes`, a GIF - whole, or as much of one as the fetch delivered.
/// The pixels are OWNED by `allocator`.
/// What the datastream says up to its first image's descriptor: where the
/// dimensions become known (the file comment). `decode` and `metadata`
/// both read it, so they fail at exactly the same places.
const Head = struct {
    /// At the first frame's colour table or image data.
    reader: Reader,
    screen_width: u32,
    screen_height: u32,
    global: ?[]const u8,
    transparent: ?u8,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    flags: u8,
    /// A Graphic Control Extension, or one that says how often it is played, stands before the first image: there may be more.
    moves: bool,
};

fn readHead(bytes: []const u8, limits: platform.ImageLimits) ImageError!Head {
    var r: Reader = .{ .bytes = bytes };

    // 17. Header.
    if (!hasSignature(bytes)) return error.Corrupt;
    const gif87a = bytes[4] == '7';
    r.pos = 6;

    // 18. Logical Screen Descriptor; 19. Global Color Table.
    const screen = r.take(7) orelse return error.Corrupt;
    var screen_width: u32 = readU16(screen, 0);
    var screen_height: u32 = readU16(screen, 2);
    var global: ?[]const u8 = null;
    if (screen[4] & 0x80 != 0) {
        global = r.take(3 * (@as(usize, 2) << @intCast(screen[4] & 0x07))) orelse return error.Corrupt;
    }

    // Blocks up to the first image. 23: the Graphic Control Extension's
    // scope is the next graphic rendering block; the last one wins.
    var transparent: ?u8 = null;
    var moves = false;
    while (true) {
        const introducer = r.byte() orelse return error.Corrupt;
        switch (introducer) {
            0x21 => {
                const label = r.byte() orelse return error.Corrupt;
                moves = moves or label == 0xf9 or label == 0xff;
                try readExtension(&r, label, &transparent);
            },
            0x2c => break,
            // The trailer, or anything else: no image comes first.
            else => return error.Corrupt,
        }
    }

    // 20. Image Descriptor.
    const descriptor = r.take(9) orelse return error.Corrupt;
    var x: u32 = readU16(descriptor, 0);
    var y: u32 = readU16(descriptor, 2);
    var width: u32 = readU16(descriptor, 4);
    var height: u32 = readU16(descriptor, 6);
    const flags = descriptor[8];
    // The screen follows the first frame when it is larger, or for GIF87a
    // (Firefox, Safari; see the file comment).
    if (gif87a or screen_width < width or screen_height < height) {
        screen_width = width;
        screen_height = height;
        x = 0;
        y = 0;
    }
    if (width == 0 or height == 0) {
        width = screen_width;
        height = screen_height;
        if (width == 0 or height == 0) return error.Corrupt;
    }
    if (screen_width > limits.max_dimension or screen_height > limits.max_dimension or
        @as(u64, screen_width) * screen_height > limits.max_pixels) return error.TooLarge;
    if (@as(u64, screen_width) * screen_height * 4 > std.math.maxInt(usize)) return error.TooLarge;
    return .{
        .reader = r,
        .screen_width = screen_width,
        .screen_height = screen_height,
        .global = global,
        .transparent = transparent,
        .x = x,
        .y = y,
        .width = width,
        .height = height,
        .flags = flags,
        .moves = moves,
    };
}

/// decodeImageMetadata's GIF ([ruling imgdecode1-1]): the logical screen as
/// the first image descriptor leaves it - `decode`'s own head, which
/// allocates nothing.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    const head = try readHead(bytes, limits);
    return .{ .width = head.screen_width, .height = head.screen_height, .moves = head.moves };
}

/// All of its images, as far as the file has them whole.
const Played = struct {
    allocator: std.mem.Allocator,
    bytes: []const u8,
    head: Head,
    frames: std.ArrayList(animation.Frame) = .empty,
    /// Of each: where its colour table or its data begins, the flags of its descriptor, and which index is no colour.
    places: std.ArrayList(struct { at: usize, flags: u8, transparent: ?u8 }) = .empty,
    /// 0: without an end.
    plays: u32 = 1,

    fn deinit(self: *Played) void {
        self.frames.deinit(self.allocator);
        self.places.deinit(self.allocator);
    }

    /// Reads on from the first image. (What is wrong behind that ends the animation there, as in the three browsers.)
    fn read(self: *Played) error{OutOfMemory}!void {
        var r: Reader = .{ .bytes = self.bytes, .pos = 13 };
        if (self.head.global) |table| r.pos += table.len;
        // 23: of the next image.
        var control: struct { delay: u32 = 0, leaves: @FieldType(animation.Frame, "leaves") = .itself, transparent: ?u8 = null } = .{};
        while (r.byte()) |introducer| switch (introducer) {
            0x21 => {
                const label = r.byte() orelse return;
                const size = r.byte() orelse return;
                if (size == 0) continue;
                const data = r.take(size) orelse return;
                if (label == 0xf9 and size >= 4) control = .{
                    .delay = @as(u32, readU16(data, 1)) * 10,
                    // ("Restore to previous" is 3, and 4 too, which some encoders wrote: Blink, Gecko.)
                    .leaves = switch (data[0] >> 2 & 7) {
                        2 => .nothing,
                        3, 4 => .what_was,
                        else => .itself,
                    },
                    .transparent = if (data[0] & 1 != 0) data[3] else null,
                };
                if (label == 0xff and size == 11 and (std.mem.eql(u8, data, "NETSCAPE2.0") or std.mem.eql(u8, data, "ANIMEXTS1.0"))) {
                    // How often it is played again; 0 has no end.
                    while (r.byte()) |len| {
                        if (len == 0) break;
                        const own = r.take(len) orelse return;
                        if (len >= 3 and own[0] & 7 == 1) self.plays = if (readU16(own, 1) == 0) 0 else @as(u32, readU16(own, 1)) + 1;
                    }
                } else r.skipSubBlocks() orelse return;
            },
            0x2c => {
                const descriptor = r.take(9) orelse return;
                const flags = descriptor[8];
                const at = r.pos;
                if (flags & 0x80 != 0) _ = r.take(3 * (@as(usize, 2) << @intCast(flags & 7))) orelse return;
                _ = r.byte() orelse return;
                r.skipSubBlocks() orelse return;
                const is_first = self.frames.items.len == 0;
                const width: u32 = readU16(descriptor, 4);
                const height: u32 = readU16(descriptor, 6);
                try self.frames.append(self.allocator, .{
                    .x = if (is_first) self.head.x else readU16(descriptor, 0),
                    .y = if (is_first) self.head.y else readU16(descriptor, 2),
                    .width = if (is_first) self.head.width else if (width == 0) self.head.screen_width else width,
                    .height = if (is_first) self.head.height else if (height == 0) self.head.screen_height else height,
                    .delay = control.delay,
                    .leaves = control.leaves,
                    .blends = control.transparent != null,
                });
                try self.places.append(self.allocator, .{ .at = at, .flags = flags, .transparent = control.transparent });
                control = .{};
            },
            else => return,
        };
    }

    pub fn draw(self: *const Played, i: usize, canvas: []u8) ImageError!void {
        const frame = &self.frames.items[i];
        const screen_width, const screen_height = .{ self.head.screen_width, self.head.screen_height };
        if (!frame.blends) return self.decodeOnto(i, .{ .screen = std.mem.bytesAsSlice([4]u8, canvas), .screen_width = screen_width, .screen_height = screen_height, .x = frame.x, .y = frame.y, .width = frame.width, .height = frame.height, .interlaced = false, .left = frame.height });
        // (What is of no colour in it leaves what is there: so it is made apart, as much of it as the screen shows.)
        if (frame.x >= screen_width or frame.y >= screen_height) return;
        var shown = frame.*;
        shown.width = @min(frame.width, screen_width - frame.x);
        shown.height = @min(frame.height, screen_height - frame.y);
        const own = self.allocator.alloc([4]u8, @as(usize, shown.width) * shown.height) catch return error.OutOfMemory;
        defer self.allocator.free(own);
        @memset(own, @splat(0));
        try self.decodeOnto(i, .{ .screen = own, .screen_width = shown.width, .screen_height = shown.height, .x = 0, .y = 0, .width = frame.width, .height = frame.height, .interlaced = false, .left = frame.height });
        animation.put(canvas, screen_width, screen_height, &shown, std.mem.sliceAsBytes(own));
    }

    /// The i-th image, whose rows are `onto`; as much of it as can be read.
    fn decodeOnto(self: *const Played, i: usize, onto: Rows) error{OutOfMemory}!void {
        const place = &self.places.items[i];
        var r: Reader = .{ .bytes = self.bytes, .pos = place.at };
        var rows = onto;
        rows.interlaced = place.flags & 0x40 != 0;
        var head = self.head;
        head.flags = place.flags;
        head.transparent = place.transparent;
        decodeFrame(self.allocator, &r, &rows, head) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory;
    }
};

/// As it is `limits.time` ms after it began to play; null for one that has no second image.
fn decodeAt(allocator: std.mem.Allocator, bytes: []const u8, head: *const Head, time: u64) ImageError!?platform.DecodedImage {
    var played: Played = .{ .allocator = allocator, .bytes = bytes, .head = head.* };
    defer played.deinit();
    try played.read();
    const frames = played.frames.items;
    const wanted = animation.frameAt(frames, played.plays, time);
    if (wanted == 0) return null;
    const pixels = try animation.composed(allocator, head.screen_width, head.screen_height, frames, wanted, &played);
    return .{ .width = head.screen_width, .height = head.screen_height, .pixels = .from(pixels), .status = .complete, .empty = false };
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.DecodedImage {
    const head = try readHead(bytes, limits);
    if (limits.time != 0 and head.moves) if (try decodeAt(allocator, bytes, &head, limits.time)) |image| return image;
    var r = head.reader;
    const screen_width = head.screen_width;
    const screen_height = head.screen_height;
    const pixel_len = @as(u64, screen_width) * screen_height * 4;
    const pixels = allocator.alloc(u8, @intCast(pixel_len)) catch return error.OutOfMemory;
    errdefer allocator.free(pixels);
    // A transparent canvas.
    @memset(pixels, 0);

    // From here the dimensions are known: what fails leaves a partial image.
    var rows: Rows = .{
        .screen = std.mem.bytesAsSlice([4]u8, pixels),
        .screen_width = screen_width,
        .screen_height = screen_height,
        .x = head.x,
        .y = head.y,
        .width = head.width,
        .height = head.height,
        .interlaced = head.flags & 0x40 != 0,
        .left = head.height,
    };
    const status: platform.ImageDecodeStatus = if (decodeFrame(allocator, &r, &rows, head)) |_| .complete else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Truncated => .truncated,
        error.Invalid => .corrupt,
    };
    return .{
        .width = screen_width,
        .height = screen_height,
        .pixels = platform.Bytes.from(pixels),
        .status = status,
        .empty = status != .complete and !rows.begun(),
    };
}

/// How a frame's data failed after the dimensions: it ended, or it broke.
const FrameError = error{ OutOfMemory, Truncated, Invalid };

/// The first frame's colour table and data (21, 22), into `rows`.
fn decodeFrame(allocator: std.mem.Allocator, r: *Reader, rows: *Rows, head: Head) FrameError!void {
    // 21. Local Color Table.
    var table: []const u8 = head.global orelse &.{};
    if (head.flags & 0x80 != 0) {
        table = r.take(3 * (@as(usize, 2) << @intCast(head.flags & 0x07))) orelse return error.Truncated;
    }
    // 22. Table Based Image Data: the LZW minimum code size, and the codes in data sub-blocks.
    const min_code_size = r.byte() orelse return error.Truncated;
    if (min_code_size > max_min_code_size) return error.Invalid;

    const strings = allocator.create(Strings) catch return error.OutOfMemory;
    defer allocator.destroy(strings);
    rows.begin();
    var codes: Codes = .{ .reader = r };
    try readStrings(strings, &codes, rows, @intCast(min_code_size), &colorsOf(table, head.transparent));
}

/// The pixel that each index is: its colour, no colour for the transparent index (23), and opaque black for one that the table does not have (the file
/// comment).
fn colorsOf(table: []const u8, transparent: ?u8) [256][4]u8 {
    var colors: [256][4]u8 = @splat(.{ 0, 0, 0, 255 });
    for (colors[0 .. table.len / 3], 0..) |*color, i| color.* = table[i * 3 ..][0..3].* ++ [1]u8{255};
    if (transparent) |index| colors[index] = @splat(0);
    return colors;
}

/// Firefox and Safari: the clear code, 2^size, must be below 4096.
const max_min_code_size = 11;

/// One extension (12, 23-26), its label read.
fn readExtension(r: *Reader, label: u8, transparent: *?u8) ImageError!void {
    const size = r.byte() orelse return error.Corrupt;
    // 16: a block size of 0 is a block terminator; the extension ends.
    if (size == 0) return;
    switch (label) {
        // 23. Graphic Control Extension: packed fields, delay, transparent
        // index. Firefox and Safari read at least 4 bytes whatever the block
        // size says.
        0xf9 => {
            const data = r.take(@max(size, 4)) orelse return error.Corrupt;
            transparent.* = if (data[0] & 0x01 != 0) data[3] else null;
        },
        // 26. Application Extension: NETSCAPE2.0 and ANIMEXTS1.0 sub-blocks
        // are read as Firefox and Safari read them; any other application's
        // data is skipped.
        0xff => {
            const identifier = r.take(size) orelse return error.Corrupt;
            if (size == 11 and (std.mem.eql(u8, identifier, "NETSCAPE2.0") or std.mem.eql(u8, identifier, "ANIMEXTS1.0"))) {
                while (true) {
                    const len = r.byte() orelse return error.Corrupt;
                    if (len == 0) return;
                    const data = r.take(@max(len, 3)) orelse return error.Corrupt;
                    switch (data[0] & 0x07) {
                        // Looping, and buffering: allowed, and not needed
                        // for the first frame.
                        1, 2 => {},
                        // No other kind has a meaning: the file is damaged.
                        else => return error.Corrupt,
                    }
                }
            }
        },
        // Comment (24), Plain Text (25; Plain Text is a graphic rendering
        // block, but every browser skips it) and unknown extensions.
        else => _ = r.take(size) orelse return error.Corrupt,
    }
    r.skipSubBlocks() orelse return error.Corrupt;
}

/// Where a frame's pixels go: its rows, in the order of the stream (Appendix E), each from left to right.
const Rows = struct {
    screen: [][4]u8,
    screen_width: u32,
    screen_height: u32,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    interlaced: bool,
    /// How many rows are not whole yet: the one that is being filled, and those after it.
    left: u32,
    /// The row that is being filled, and how much of it is.
    row: u32 = 0,
    column: u32 = 0,
    /// Of an interlaced frame, which of the four groups of rows (Appendix E) `row` is in.
    group: u2 = 0,
    /// What of `row` is on the screen: nothing, or its pixels from the first on.
    shown: [][4]u8 = &.{},

    /// Appendix E: each group's first row, and how many rows further its next one is.
    const groups = [4]struct { first: u32, step: u32 }{ .{ .first = 0, .step = 8 }, .{ .first = 4, .step = 8 }, .{ .first = 2, .step = 4 }, .{ .first = 1, .step = 2 } };

    /// Whether a pixel has come, on the screen or not.
    fn begun(self: *const Rows) bool {
        return self.column > 0 or self.left < self.height;
    }

    /// To the beginning of `row`.
    fn begin(self: *Rows) void {
        self.column = 0;
        const y = self.y + self.row;
        if (y >= self.screen_height or self.x >= self.screen_width) {
            self.shown = &.{};
            return;
        }
        const start = @as(usize, y) * self.screen_width + self.x;
        self.shown = self.screen[start..][0..@min(self.width, self.screen_width - self.x)];
    }

    /// The row is whole: on to the next one of the stream, if there is one.
    fn finish(self: *Rows) void {
        self.left -= 1;
        if (self.left == 0) return;
        if (self.interlaced) {
            self.row += groups[self.group].step;
            // A row is left, so one of the groups after this one has it.
            while (self.row >= self.height) {
                self.group += 1;
                self.row = groups[self.group].first;
            }
        } else self.row += 1;
        self.begin();
    }

    /// The place of the next `n` pixels, where it is one piece: they are all in this row and all on the screen. Who takes it fills it.
    fn take(self: *Rows, n: u32) callconv(hot) ?[][4]u8 {
        if (self.column + n > self.shown.len) return null;
        const place = self.shown[self.column..][0..n];
        self.column += n;
        if (self.column == self.width) self.finish();
        return place;
    }

    /// The next pixels, wherever they go. What comes after the frame's last one goes nowhere.
    fn put(self: *Rows, pixels: []const [4]u8) void {
        var rest = pixels;
        while (rest.len > 0 and self.left > 0) {
            const n: u32 = @intCast(@min(rest.len, self.width - self.column));
            if (self.column < self.shown.len) {
                const place = self.shown[self.column..];
                const on_screen = @min(n, place.len);
                @memcpy(place[0..on_screen], rest[0..on_screen]);
            }
            rest = rest[n..];
            self.column += n;
            if (self.column == self.width) self.finish();
        }
    }
};

/// The codes of a frame's image data (22 d, Appendix F "Build 8-bit bytes"): a stream of bits through its data sub-blocks, each byte's lowest first.
const Codes = struct {
    reader: *Reader,
    /// How much of the sub-block that is being read is still to come.
    block: usize = 0,
    /// The bits that were read and belong to no code yet, the next one lowest, and how many they are.
    bits: u64 = 0,
    count: u6 = 0,

    /// The next code, of `width` bits. Null at the block terminator: bits that are left over then are no code.
    fn next(self: *Codes, width: u4) callconv(hot) error{Truncated}!?u12 {
        if (self.count < width and !try self.fill(width)) return null;
        const code: u12 = @truncate(self.bits & ((@as(u64, 1) << width) - 1));
        self.bits >>= width;
        self.count -= width;
        return code;
    }

    /// Bytes until there are `width` bits, at most 12: four at once where the sub-block has them. False at the block terminator.
    fn fill(self: *Codes, width: u4) error{Truncated}!bool {
        while (self.count < width) {
            while (self.block == 0) {
                self.block = self.reader.byte() orelse return error.Truncated;
                if (self.block == 0) return false;
            }
            if (self.block >= 4) if (self.reader.take(4)) |four| {
                self.bits |= @as(u64, std.mem.readInt(u32, four[0..4], .little)) << self.count;
                self.count += 32;
                self.block -= 4;
                continue;
            };
            self.bits |= @as(u64, self.reader.byte() orelse return error.Truncated) << self.count;
            self.count += 8;
            self.block -= 1;
        }
        return true;
    }
};

/// What each code stands for (Appendix F's "translation table"): a string of pixels, kept as its last one and the code of all that stands before it.
/// The pixels are colours already, not indices, so that a string is written where it is shown, from its end to its beginning, and never copied.
const Strings = struct {
    of: [4096]String,
    /// Where a string is made that is in two rows, or partly off the screen.
    apart: [4096][4]u8,

    const String = struct {
        last: [4]u8,
        /// The code of the string without its last pixel. Of no meaning in a string of one.
        before: u12,
        /// How many pixels it has. 0: this code has no string, and none that begins with it has one.
        length: u16,
    };

    /// Writes the string of `code` over `place`, which is as long as the string is; says its first pixel.
    fn write(self: *const Strings, code: u12, place: [][4]u8) callconv(hot) [4]u8 {
        var at = code;
        var pixel: [4]u8 = undefined;
        var i = place.len;
        while (i > 0) {
            i -= 1;
            const string = &self.of[at];
            pixel = string.last;
            place[i] = pixel;
            at = string.before;
        }
        return pixel;
    }

    /// The string of `code` as the next pixels of `rows`; says its first pixel.
    fn show(self: *Strings, code: u12, rows: *Rows) callconv(hot) error{Invalid}![4]u8 {
        const length = self.of[code].length;
        if (length == 0) return error.Invalid;
        if (rows.take(length)) |place| return self.write(code, place);
        const place = self.apart[0..length];
        const first = self.write(code, place);
        rows.put(place);
        return first;
    }
};

/// Written from GIF89a, Appendix F ("Variable-Length-Code LZW Compression"), and T. Welch, "A Technique for High-Performance Data Compression"
/// (Computer, June 1984), which it names for the method: the codes of a frame, until its last pixel, the end code or the block terminator.
fn readStrings(strings: *Strings, codes: *Codes, rows: *Rows, min_code_size: u4, colors: *const [256][4]u8) FrameError!void {
    // Difference 1: 2 to the code size is the clear code. The codes below it are the single pixels; of a code size over 8, which has more of them than a
    // table has colours, the low 8 bits count.
    const clear = @as(u12, 1) << min_code_size;
    for (strings.of[0..clear], 0..) |*string, i| string.* = .{ .last = colors[i & 0xff], .before = 0, .length = 1 };
    // Difference 2: the one after it is the end of information. Neither has a string: `clear` stands below for the code that has none.
    const end = clear + 1;
    strings.of[clear] = .{ .last = undefined, .before = 0, .length = 0 };
    // Difference 3: the first code that a string gets is the one after that. Of 13 bits: 4096 when there is none left.
    const first_free = @as(u13, end) + 1;

    // The start-up state, which each clear code brings back; a stream that does not begin with one begins in it too.
    var free = first_free;
    var width = min_code_size + 1;
    // The code that was read before, and the first pixel of its string.
    var previous: ?u12 = null;
    var first: [4]u8 = undefined;
    while (rows.left > 0) {
        const code = try codes.next(width) orelse return;
        if (code == clear) {
            free = first_free;
            width = min_code_size + 1;
            previous = null;
            continue;
        }
        if (code == end) return;
        const is_there = code < free;
        const is_next = code == free;
        if (is_there) first = try strings.show(code, rows);
        // The compressor made a string with this code: the one before, and the first pixel of this one. A code that is not there yet can only be the one
        // of that very string, whose first pixel is the first one of the string before.
        if (!is_there and previous == null) return error.Invalid;
        if (previous) |begins_with| if (free < strings.of.len) {
            const made: u12 = @intCast(free);
            const length = strings.of[begins_with].length;
            strings.of[made] = .{ .last = first, .before = begins_with, .length = if (length == 0) 0 else length + 1 };
            free += 1;
            if (!is_there) first = try strings.show(made, rows);
        };
        // Damaged data can have a code that is further away than that. For what comes after it, it has no string.
        previous = if (is_there or is_next) code else clear;
        // Difference 4: a code that would not fit makes all of them one bit wider, up to 12. A full table stays as it is until it is cleared.
        if (width < 12 and free >= @as(u13, 1) << width) width += 1;
    }
}

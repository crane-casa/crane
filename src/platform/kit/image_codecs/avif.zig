//! kit/image_decoding's AVIF decoder (GitHub #171): still pictures and the
//! first frame of an image sequence, 8, 10 and 12 bits, grey, 4:2:0, 4:2:2 and
//! 4:4:4, with and without opacity, in one piece or a grid. The boxes of the
//! file are read in Zig (avif_file.zig), the AV1 data are dav1d's, as in Chrome,
//! Firefox and the Linux ports of WebKit (av1.c), and the colours are made in
//! Zig with libyuv's arithmetic (avif_colors.zig). So the pixels, and which file
//! is no picture, are Chrome 160's.
//!
//! - The matrix and the range of the file's colours are applied, for without
//!   them the samples are no colours; its primaries, its transfer curve and a
//!   colour profile are for kit/image_colors (`said`; GitHub #2011).
//! - What the file says of how the picture is shown is done to the pixels: it is
//!   cut, turned and mirrored here, and its size is the one after that. A cut
//!   that does not begin at the left upper corner is not made, nor one that is
//!   no whole number of pixels: the rest of the picture would be in the file
//!   unseen, and Chrome shows it whole
//!   (https://github.com/AOMediaCodec/av1-avif/issues/188).
//! - The size is known once the file's boxes are there. After that nothing is
//!   fatal, but a picture whose data end early or go bad is not drawn at all:
//!   `truncated` or `corrupt`, `empty`, and every pixel transparent. Chrome 160
//!   fires load for one and draws nothing; Firefox 162 fires error. It is what
//!   both do with a WebP.
//! - Limits: the canvas is held to them before any memory for it is asked for,
//!   and so is every coded picture, by the size that its item gives it. Its data
//!   may code only so many frames (`most_frames`), as jpeg.c counts its scans.

const std = @import("std");
const platform = @import("platform");
const avif_file = @import("avif_file.zig");
const avif_colors = @import("avif_colors.zig");
const CodecMemory = @import("codec_memory.zig").CodecMemory;
// image_codecs.h, translated by build.zig (addCImport).
const c = @import("image_codecs_c");

const Allocator = std.mem.Allocator;
const ImageError = platform.ImageError;
const DecodedImage = platform.DecodedImage;

/// What of the picture is shown, and how it lies.
const Shown = struct {
    /// Of the coded picture, from its left upper corner.
    cut: [2]u32,
    width: u32,
    height: u32,
    /// Where the cut's first pixel goes, and how far from it the next one of its
    /// row and the first one of the next row are.
    first: isize,
    along: isize,
    down: isize,

    fn of(picture: *const avif_file.Picture, limits: platform.ImageLimits) error{TooLarge}!Shown {
        const pixels = @as(u64, picture.width) * picture.height;
        if (picture.width > limits.max_dimension or picture.height > limits.max_dimension or
            pixels > limits.max_pixels or pixels > std.math.maxInt(isize) / 4) return error.TooLarge;
        const cut = cutSize(picture) orelse .{ picture.width, picture.height };
        const upright = picture.turns % 2 == 0;
        var shown: Shown = .{
            .cut = cut,
            .width = if (upright) cut[0] else cut[1],
            .height = if (upright) cut[1] else cut[0],
            .first = 0,
            .along = 1,
            .down = cut[0],
        };
        const first = shown.place(picture, 0, 0);
        shown.along = shown.place(picture, 1, 0) - first;
        shown.down = shown.place(picture, 0, 1) - first;
        shown.first = first;
        return shown;
    }

    /// Where the cut's pixel at x, y is shown: turned against the clock, so that
    /// the right edge comes to the top, and then mirrored.
    fn place(self: *const Shown, picture: *const avif_file.Picture, x: isize, y: isize) isize {
        const last: [2]isize = .{ @as(isize, self.cut[0]) - 1, @as(isize, self.cut[1]) - 1 };
        var to: [2]isize = switch (picture.turns) {
            0 => .{ x, y },
            1 => .{ y, last[0] - x },
            2 => .{ last[0] - x, last[1] - y },
            3 => .{ last[1] - y, x },
        };
        if (picture.mirror) |axis| {
            if (axis == 0) to[1] = @as(isize, self.height) - 1 - to[1] else to[0] = @as(isize, self.width) - 1 - to[0];
        }
        return to[1] * self.width + to[0];
    }

    fn asItIs(self: *const Shown) bool {
        return self.first == 0 and self.along == 1 and self.down == self.cut[0];
    }
};

/// `clap`'s size, when it cuts from the left upper corner: then the middle of the
/// cut is as far from the picture's middle as half of what is left out.
fn cutSize(picture: *const avif_file.Picture) ?[2]u32 {
    const clap = picture.clap orelse return null;
    var size: [2]u32 = undefined;
    for (&size, [2][2]u32{ clap.width, clap.height }, [2][2]u32{ clap.right, clap.down }, [2]u32{ picture.width, picture.height }) |*to, length, off, whole| {
        if (length[1] == 0 or length[0] % length[1] != 0 or off[1] == 0 or off[1] > std.math.maxInt(i32)) return null;
        to.* = length[0] / length[1];
        if (to.* == 0 or to.* > whole) return null;
        const moved: i64 = @as(i32, @bitCast(off[0]));
        if (moved * 2 != (@as(i64, to.*) - whole) * off[1]) return null;
    }
    return size;
}

/// decodeImageMetadata's AVIF ([ruling imgdecode1-1]). What the boxes say is kept
/// in lists as long as the boxes, which nobody's allocator is named for here.
pub fn metadata(bytes: []const u8, limits: platform.ImageLimits) ImageError!platform.ImageMetadata {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const picture = try avif_file.read(arena.allocator(), bytes);
    const shown: Shown = try .of(&picture, limits);
    return .{ .width = shown.width, .height = shown.height };
}

/// What the file says of its colours: a profile, or H.273's numbers for the primaries and the curve. (Those of the AV1 data alone are not looked at.)
pub fn said(arena: Allocator, file: []const u8) error{OutOfMemory}!union(enum) { nothing, icc: []const u8, cicp: struct { primaries: u16, transfer: u16 } } {
    const picture = avif_file.read(arena, file) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else .nothing;
    if (picture.profile) |profile| return .{ .icc = profile };
    const colors = picture.colors orelse return .nothing;
    return .{ .cicp = .{ .primaries = colors.primaries, .transfer = colors.transfer } };
}

/// The pixels are OWNED by `allocator`.
pub fn decode(allocator: Allocator, bytes: []const u8, limits: platform.ImageLimits) ImageError!DecodedImage {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const picture = try avif_file.read(arena.allocator(), bytes);
    const shown: Shown = try .of(&picture, limits);
    const pixels = try DecodedImage.allocPixels(allocator, @as(usize, shown.width) * shown.height * 4);
    errdefer DecodedImage.freePixels(allocator, pixels);
    const status: platform.ImageDecodeStatus = if (draw(allocator, arena.allocator(), &picture, &shown, limits, pixels)) .complete else |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.Truncated => .truncated,
        error.Corrupt => .corrupt,
    };
    if (status != .complete) @memset(pixels, 0);
    return .{ .width = shown.width, .height = shown.height, .pixels = .from(pixels), .status = status, .empty = status != .complete };
}

const DrawError = error{ OutOfMemory, Truncated, Corrupt };

fn draw(allocator: Allocator, arena: Allocator, picture: *const avif_file.Picture, shown: *const Shown, limits: platform.ImageLimits, pixels: []u8) DrawError!void {
    // A picture is drawn whole or not at all, so one whose data are not all there
    // is not decoded.
    for (picture.color.tiles) |tile| try allThere(tile);
    if (picture.alpha) |alpha| for (alpha.tiles) |tile| try allThere(tile);

    var memory: CodecMemory = .{ .allocator = allocator };
    memory.begin();
    defer memory.end();
    drawWith(allocator, arena, picture, shown, limits, pixels) catch |err| return if (memory.failed) error.OutOfMemory else err;
}

/// A still picture is coded as one frame, a layered one as up to four, and the
/// first of a sequence as one, with a few that are not shown themselves. Each is a
/// decode of the whole size and can stand in some dozen bytes, so that a file of a
/// megabyte could keep the page that shows it for a quarter of an hour.
const most_frames = 32;

/// The frames that AV1 data code, by the headers of their OBUs (AV1 5.3.2).
fn framesIn(data: []const u8) usize {
    var frames: usize = 0;
    var at: usize = 0;
    while (at < data.len) {
        const header: packed struct(u8) { reserved: u1, has_size: bool, extended: bool, kind: u4, forbidden: u1 } = @bitCast(data[at]);
        // A frame's header alone, and one with its tiles.
        if (header.kind == 3 or header.kind == 6) frames += 1;
        at += if (header.extended) 2 else 1;
        // One without a size goes on to the end.
        if (!header.has_size) break;
        var size: u64 = 0;
        for (0..8) |i| {
            if (at >= data.len) return frames;
            const byte = data[at];
            at += 1;
            size |= @as(u64, byte & 0x7f) << @intCast(i * 7);
            if (byte & 0x80 == 0) break;
        }
        if (size >= data.len - at) break;
        at += @intCast(size);
    }
    return frames;
}

fn allThere(tile: avif_file.Tile) error{Truncated}!void {
    for (tile.extents) |extent| if (extent.bytes.len < extent.len) return error.Truncated;
}

fn drawWith(allocator: Allocator, arena: Allocator, picture: *const avif_file.Picture, shown: *const Shown, limits: platform.ImageLimits, pixels: []u8) DrawError!void {
    // Both have the size that the limits were asked about, before there is any
    // memory for them.
    for ([_]?avif_file.Tiles{ picture.color, picture.alpha }) |some| if (some) |tiles| {
        if (tiles.width != picture.width or tiles.height != picture.height) return error.Corrupt;
    };
    var color: Canvas = try .decode(allocator, arena, &picture.color, &picture.coding, .all, limits);
    defer color.deinit(allocator);
    var alpha: ?Canvas = if (picture.alpha) |*tiles| try .decode(allocator, arena, tiles, &picture.coding, .luma, limits) else null;
    defer if (alpha) |*canvas| canvas.deinit(allocator);
    // The file's word on the colours goes before the coded picture's own.
    const colors = picture.colors orelse color.colors;
    const rows = avif_colors.Rows.init(allocator, .{
        .width = shown.cut[0],
        .height = shown.cut[1],
        .depth = picture.coding.depth,
        .luma = color.planes[0],
        .chroma = if (picture.coding.monochrome) null else color.planes[1..3].*,
        .shift_x = picture.coding.shift_x,
        .shift_y = picture.coding.shift_y,
        .alpha = if (alpha) |canvas| canvas.planes[0] else null,
        .matrix = colors.matrix,
        .primaries = colors.primaries,
        .full_range = colors.full_range,
        .alpha_full_range = if (alpha) |canvas| canvas.colors.full_range else true,
        .premultiplied = picture.premultiplied,
    }) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        // A matrix that no browser reads either.
        error.Unsupported => return error.Corrupt,
    };
    defer rows.deinit(allocator);
    const width: usize = shown.cut[0];
    if (shown.asItIs()) {
        for (0..shown.cut[1]) |y| rows.read(@intCast(y), pixels[y * width * 4 ..][0 .. width * 4]);
        return;
    }
    const line = try allocator.alloc(u8, width * 4);
    defer allocator.free(line);
    var start = shown.first;
    for (0..shown.cut[1]) |y| {
        rows.read(@intCast(y), line);
        var to = start;
        for (0..width) |x| {
            pixels[@as(usize, @intCast(to)) * 4 ..][0..4].* = line[x * 4 ..][0..4].*;
            to += shown.along;
        }
        start += shown.down;
    }
}

/// A decoded picture: the decoder's own planes, or a grid's tiles put together.
const Canvas = struct {
    width: u32,
    height: u32,
    planes: [3]avif_colors.Plane,
    colors: avif_file.Colors,
    decoder: ?*anyopaque = null,
    held: ?c.struct_crane_av1_picture = null,
    own: ?[]u16 = null,

    /// `planes`: opacity is the luma of a picture, whatever else is in it.
    fn decode(allocator: Allocator, arena: Allocator, tiles: *const avif_file.Tiles, coding: *const avif_file.Coding, planes: enum { all, luma }, limits: platform.ImageLimits) DrawError!Canvas {
        const single = tiles.columns == 1 and tiles.rows == 1 and tiles.width == tiles.tiles[0].width and tiles.height == tiles.tiles[0].height;
        var decoder: ?*anyopaque = null;
        errdefer if (decoder) |open| c.crane_av1_close(open);
        var how: struct { u32, u8, bool } = undefined;
        var canvas: Canvas = undefined;
        var own: ?[]u16 = null;
        errdefer if (own) |samples| allocator.free(samples);
        const words: usize = if (coding.depth == 8) 1 else 2;
        const count: usize = if (planes == .luma or coding.monochrome) 1 else 3;
        var joined: std.ArrayList(u8) = .empty;
        for (tiles.tiles, 0..) |tile, i| {
            const most = @as(u64, tile.width) * tile.height;
            if (most > limits.max_pixels) return error.Corrupt;
            const wanted: @TypeOf(how) = .{ @intCast(most), tile.operating_point, tile.layer != null };
            if (decoder) |open| if (!std.meta.eql(wanted, how)) {
                c.crane_av1_close(open);
                decoder = null;
            };
            if (decoder == null and c.crane_av1_open(&decoder, wanted[0], wanted[1], @intFromBool(wanted[2])) != c.CRANE_COMPLETE) return error.OutOfMemory;
            how = wanted;
            const data = try tile.data(arena, &joined);
            if (framesIn(data) > most_frames) return error.Corrupt;
            var picture: c.struct_crane_av1_picture = undefined;
            switch (c.crane_av1_decode(decoder.?, data.ptr, data.len, if (tile.layer) |layer| layer else -1, &picture)) {
                c.CRANE_COMPLETE => {},
                c.CRANE_OOM => return error.OutOfMemory,
                else => return error.Corrupt,
            }
            var keep = false;
            defer if (!keep) c.crane_av1_release(&picture);
            // The coded picture is the one that the file speaks of.
            if (picture.width != tile.width or picture.height != tile.height or picture.depth != coding.depth) return error.Corrupt;
            if (planes == .all and ((picture.monochrome != 0) != coding.monochrome or (!coding.monochrome and (picture.shift_x != coding.shift_x or picture.shift_y != coding.shift_y)))) return error.Corrupt;
            const colors: avif_file.Colors = .{ .primaries = @intCast(picture.primaries), .matrix = @intCast(picture.matrix), .full_range = picture.full_range != 0 };
            if (single) {
                keep = true;
                canvas = .{ .width = tile.width, .height = tile.height, .planes = undefined, .colors = colors, .decoder = decoder, .held = picture };
                for (canvas.planes[0..count], picture.planes[0..count], 0..) |*to, from, plane| to.* = .{ .data = from, .stride = @intCast(picture.strides[@min(plane, 1)]) };
                return canvas;
            }
            const shifts: [2]u1 = .{ coding.shift_x, coding.shift_y };
            if (i == 0) {
                try checkGrid(tiles, coding);
                // One after another, each row at a multiple of 16 bytes.
                var starts: [3]usize = undefined;
                var strides: [3]usize = undefined;
                var len: usize = 0;
                for (starts[0..count], strides[0..count], 0..) |*start, *stride, plane| {
                    const size = planeSize(plane, .{ tiles.width, tiles.height }, shifts);
                    start.* = len;
                    stride.* = std.mem.alignForward(usize, size[0] * words, 16);
                    len += stride.* * size[1];
                }
                const samples = try allocator.alloc(u16, len / 2);
                own = samples;
                const bytes = std.mem.sliceAsBytes(samples);
                canvas = .{ .width = tiles.width, .height = tiles.height, .planes = undefined, .colors = colors, .own = samples };
                for (canvas.planes[0..count], starts[0..count], strides[0..count]) |*plane, start, stride| plane.* = .{ .data = bytes.ptr + start, .stride = stride };
            }
            if (tile.width != tiles.tiles[0].width or tile.height != tiles.tiles[0].height or !std.meta.eql(colors, canvas.colors)) return error.Corrupt;
            for (0..count) |plane| {
                const whole = planeSize(plane, .{ tiles.width, tiles.height }, shifts);
                const size = planeSize(plane, .{ tile.width, tile.height }, shifts);
                const at: [2]usize = .{ i % tiles.columns * size[0], i / tiles.columns * size[1] };
                const width = @min(size[0], whole[0] - at[0]) * words;
                for (0..@min(size[1], whole[1] - at[1])) |y| {
                    const from = picture.planes[plane] + y * @as(usize, @intCast(picture.strides[@min(plane, 1)]));
                    const to = @constCast(canvas.planes[plane].data) + (at[1] + y) * canvas.planes[plane].stride + at[0] * words;
                    @memcpy(to[0..width], from[0..width]);
                }
            }
        }
        c.crane_av1_close(decoder.?);
        return canvas;
    }

    fn deinit(self: *Canvas, allocator: Allocator) void {
        if (self.held) |*picture| c.crane_av1_release(picture);
        if (self.decoder) |decoder| c.crane_av1_close(decoder);
        if (self.own) |samples| allocator.free(samples);
    }

    fn planeSize(plane: usize, size: [2]u32, shifts: [2]u1) [2]usize {
        if (plane == 0) return .{ size[0], size[1] };
        return .{ (@as(usize, size[0]) + shifts[0]) >> shifts[0], (@as(usize, size[1]) + shifts[1]) >> shifts[1] };
    }

    /// The tiles cover the grid, and each column and row of them has a part in it
    /// (HEIF 6.6.2.3.1, MIAF 7.3.11.4.2).
    fn checkGrid(tiles: *const avif_file.Tiles, coding: *const avif_file.Coding) error{Corrupt}!void {
        const tile = tiles.tiles[0];
        if (@as(u64, tile.width) * tiles.columns < tiles.width or @as(u64, tile.height) * tiles.rows < tiles.height or
            @as(u64, tile.width) * (tiles.columns - 1) >= tiles.width or @as(u64, tile.height) * (tiles.rows - 1) >= tiles.height or
            tile.width < 64 or tile.height < 64) return error.Corrupt;
        if (coding.monochrome) return;
        if (coding.shift_x == 1 and (tiles.width | tile.width) & 1 != 0) return error.Corrupt;
        if (coding.shift_y == 1 and (tiles.height | tile.height) & 1 != 0) return error.Corrupt;
    }
};

const testing = std.testing;

test "the frames of a picture's data are counted by their headers, whatever the data are" {
    // A temporal delimiter, a sequence header of 2 bytes, and frames: one with its
    // tiles, one with an extension and a size of two bytes, and one to the end.
    const start = "\x12\x00" ++ "\x0a\x02\x32\x32";
    try testing.expectEqual(0, framesIn(""));
    try testing.expectEqual(0, framesIn(start));
    try testing.expectEqual(1, framesIn(start ++ "\x32\x01\x32"));
    const long = @as([130]u8, @splat(0x32));
    try testing.expectEqual(3, framesIn(start ++ "\x1a\x00" ++ "\x36\x08\x82\x01" ++ long ++ "\x30\x32\x32"));
    // Sizes that go past the end, or never end.
    try testing.expectEqual(1, framesIn(start ++ "\x32\xff\xff\xff\xff\xff\xff\xff\x7f\x32\x00"));
    try testing.expectEqual(1, framesIn("\x32\xff"));
    try testing.expectEqual(1, framesIn("\x32"));
    const many: [most_frames + 1][2]u8 = @splat(.{ 0x1a, 0 });
    try testing.expectEqual(many.len, framesIn(std.mem.asBytes(&many)));
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    var noise: [64]u8 = undefined;
    for (0..2000) |_| {
        const some = noise[0..prng.random().uintAtMost(usize, noise.len)];
        prng.random().bytes(some);
        try testing.expect(framesIn(some) <= some.len);
    }
}

test "a picture is turned against the clock and then mirrored" {
    // A picture of 3 by 2, by the number of each pixel:  0 1 2
    //                                                    3 4 5
    const cases = [_]struct { u2, ?u1, [6]u8 }{
        .{ 0, null, .{ 0, 1, 2, 3, 4, 5 } },
        .{ 1, null, .{ 2, 5, 1, 4, 0, 3 } },
        .{ 2, null, .{ 5, 4, 3, 2, 1, 0 } },
        .{ 3, null, .{ 3, 0, 4, 1, 5, 2 } },
        .{ 0, 0, .{ 3, 4, 5, 0, 1, 2 } },
        .{ 0, 1, .{ 2, 1, 0, 5, 4, 3 } },
        .{ 1, 0, .{ 0, 3, 1, 4, 2, 5 } },
        .{ 1, 1, .{ 5, 2, 4, 1, 3, 0 } },
        .{ 3, 0, .{ 5, 2, 4, 1, 3, 0 } },
    };
    for (cases) |case| {
        var picture: avif_file.Picture = undefined;
        picture.width = 3;
        picture.height = 2;
        picture.clap = null;
        picture.turns = case[0];
        picture.mirror = case[1];
        const shown: Shown = try .of(&picture, .{ .max_dimension = 3, .max_pixels = 6 });
        try testing.expectEqual(@as(u32, if (case[0] % 2 == 0) 3 else 2), shown.width);
        var out: [6]u8 = undefined;
        for (0..2) |y| for (0..3) |x| {
            const to = shown.first + @as(isize, @intCast(x)) * shown.along + @as(isize, @intCast(y)) * shown.down;
            out[@intCast(to)] = @intCast(y * 3 + x);
        };
        try testing.expectEqualSlices(u8, &case[2], &out);
        try testing.expectEqual(case[0] == 0 and case[1] == null, shown.asItIs());
    }
}

test "a picture is cut where the cut begins at its corner, and shown whole else" {
    var picture: avif_file.Picture = undefined;
    picture.width = 40;
    picture.height = 30;
    const negative = struct {
        fn of(value: i32) u32 {
            return @bitCast(value);
        }
    }.of;
    // 24 by 20: the middle is 8 to the left of the picture's, and 5 above it.
    picture.clap = .{ .width = .{ 24, 1 }, .height = .{ 40, 2 }, .right = .{ negative(-16), 2 }, .down = .{ negative(-5), 1 } };
    try testing.expectEqual([2]u32{ 24, 20 }, cutSize(&picture).?);
    const good = picture.clap.?;
    inline for (.{ "right", "down" }) |field| {
        picture.clap = good;
        @field(picture.clap.?, field) = .{ 0, 1 };
        try testing.expectEqual(null, cutSize(&picture));
    }
    picture.clap = good;
    picture.clap.?.width = .{ 49, 2 };
    try testing.expectEqual(null, cutSize(&picture));
    picture.clap.?.width = .{ 24, 0 };
    try testing.expectEqual(null, cutSize(&picture));
    picture.clap.?.width = .{ 41, 1 };
    try testing.expectEqual(null, cutSize(&picture));
}

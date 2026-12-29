//! A PNG encoder (W3C PNG Third Edition, https://www.w3.org/TR/png-3/): one
//! RGBA8 image, straight alpha, rows top down, to a PNG datastream of colour
//! type 6 (truecolour with alpha), or 2 (truecolour) where every pixel is
//! opaque, bit depth 8, no interlace.
//!
//! Its chunks, in order: IHDR; the bitmap's colour space (HTML 4.12.5.5: "the
//! serialized image must include a color profile indicating the color space of
//! the underlying bitmap"): sRGB, rendering intent perceptual, libpng's
//! PNG_sRGB_INTENT_PERCEPTUAL default, or for another space cICP, and iCCP with
//! a profile for readers that do not know that; pHYs, 96 dpi (HTML 4.12.5.5: "the resolution must be
//! given as 96dpi" - 3780 pixels per metre, unit metre); IDAT, the zlib
//! stream of the filtered scanlines (PNG 9, 10); IEND.
//!
//! Each scanline takes the filter type (PNG 9.2: None, Sub, Up, Average,
//! Paeth) whose filtered bytes have the smallest sum of absolute values,
//! read as signed - the heuristic PNG 12.8 recommends and libpng's adaptive
//! filtering applies to truecolour images - and one that is the row above
//! once more takes Up without a question. A row that is drawn, as a page's
//! are, takes none (`isDrawn`). deflate.zig packs them.

const std = @import("std");
const invariant = @import("invariant");
const Deflate = @import("deflate.zig").Deflate;
const Rows = @import("rows.zig").Rows;

pub const Error = @import("rows.zig").Error;

/// PNG 11.2.1: "The maximum for each [width and height] is 2^31 - 1".
pub const max_dimension: u32 = (1 << 31) - 1;

const signature = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };

/// 96 dpi in pixels per metre: 96 / 0.0254 = 3779.53, rounded.
const pixels_per_metre_96dpi: u32 = 3780;

/// A colour space other than sRGB, for a reader: H.273's codes, and an ICC profile with its name.
pub const ColorSpace = struct { primaries: u8, transfer: u8, name: []const u8, profile: []const u8 };

/// Encode `width` x `height` RGBA8 pixels (straight alpha, rows top down) as a
/// PNG datastream, OWNED by `allocator`. A dimension of zero or above
/// `max_dimension`, or a size whose bytes cannot be counted, is TooLarge, found
/// before anything is allocated.
pub fn encode(allocator: std.mem.Allocator, width: u32, height: u32, rows: *const Rows, space: ?*const ColorSpace) Error![]u8 {
    if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) return error.TooLarge;
    const stride = std.math.mul(usize, width, 4) catch return error.TooLarge;
    const total = std.math.mul(usize, stride, height) catch return error.TooLarge;
    // The filtered stream adds one filter byte per row.
    _ = std.math.add(usize, total, height) catch return error.TooLarge;
    try rows.check(width, height);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &signature);

    // IHDR (PNG 11.2.1).
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    const channels: usize = if (if (rows.made) |made| made.is_opaque else isOpaque(rows.whole)) 3 else 4;
    ihdr[9] = if (channels == 3) 2 else 6; // colour type: truecolour, or that with alpha
    ihdr[10] = 0; // compression method: deflate
    ihdr[11] = 0; // filter method: adaptive, five types
    ihdr[12] = 0; // interlace method: none
    try writeChunk(allocator, &out, "IHDR", &ihdr);

    if (space) |own| {
        // cICP (11.3.2.6): no matrix, the full range.
        try writeChunk(allocator, &out, "cICP", &.{ own.primaries, own.transfer, 0, 1 });
        // iCCP (11.3.2.3): its name, deflate, and one stored block (RFC 1950, 1951).
        const length: u16 = @intCast(own.profile.len);
        const chunk = try beginChunk(allocator, &out, "iCCP");
        try out.appendSlice(allocator, own.name);
        try out.appendSlice(allocator, "\x00\x00" ++ "\x78\x01" ++ "\x01");
        try out.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToLittle(u16, length)));
        try out.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToLittle(u16, ~length)));
        try out.appendSlice(allocator, own.profile);
        try out.appendSlice(allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, std.hash.Adler32.hash(own.profile))));
        try endChunk(allocator, &out, chunk);
        // sRGB (PNG 11.3.2.5): rendering intent 0, perceptual.
    } else try writeChunk(allocator, &out, "sRGB", &.{0});

    // pHYs (PNG 11.3.4.3): 96 dpi, unit 1 (the metre).
    var phys: [9]u8 = undefined;
    std.mem.writeInt(u32, phys[0..4], pixels_per_metre_96dpi, .big);
    std.mem.writeInt(u32, phys[4..8], pixels_per_metre_96dpi, .big);
    phys[8] = 1;
    try writeChunk(allocator, &out, "pHYs", &phys);

    try writeRows(allocator, &out, stride, channels, height, rows);

    // IEND (PNG 11.2.4).
    try writeChunk(allocator, &out, "IEND", &.{});
    return out.toOwnedSlice(allocator);
}

/// PNG 5.3: length, type, data, and the CRC-32 of type and data.
fn writeChunk(allocator: std.mem.Allocator, out: *std.ArrayList(u8), comptime kind: *const [4]u8, data: []const u8) error{OutOfMemory}!void {
    const chunk = try beginChunk(allocator, out, kind);
    try out.appendSlice(allocator, data);
    try endChunk(allocator, out, chunk);
}

/// A chunk whose data is written behind it, up to `endChunk`. Where that is.
fn beginChunk(allocator: std.mem.Allocator, out: *std.ArrayList(u8), comptime kind: *const [4]u8) error{OutOfMemory}!usize {
    try out.appendSlice(allocator, "\x00\x00\x00\x00" ++ kind);
    return out.items.len;
}

fn endChunk(allocator: std.mem.Allocator, out: *std.ArrayList(u8), data: usize) error{OutOfMemory}!void {
    std.mem.writeInt(u32, out.items[data - 8 ..][0..4], @intCast(out.items.len - data), .big);
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, std.hash.Crc32.hash(out.items[data - 4 ..]), .big);
    try out.appendSlice(allocator, &sum);
}

/// Whether every pixel's alpha is 255.
fn isOpaque(pixels: []const u8) bool {
    const others: V = @splat(0xff);
    const alpha: V = @bitCast(@as(@Vector(4, u32), @splat(std.mem.nativeToLittle(u32, 0xff000000))));
    var rest = pixels;
    while (rest.len >= 256) : (rest = rest[256..]) {
        var all = others;
        inline for (0..16) |i| all &= @as(V, rest[16 * i ..][0..16].*);
        if (@reduce(.Or, (all & alpha) != alpha)) return false;
    }
    var i: usize = 3;
    while (i < rest.len) : (i += 4) if (rest[i] != 0xff) return false;
    return true;
}

/// A row in `Rows`: so many bytes before it are zero, for its first pixel has
/// none on its left (PNG 9.2), and so many behind it, for it is read and
/// written sixteen at a time.
const margin = 16;
const V = @Vector(16, u8);

/// The IDAT chunks (PNG 11.2.3): the zlib stream (PNG 10.1, compression method
/// 0) of every scanline, each its filter type byte then its filtered bytes
/// (PNG 9.2). A chunk's length is at most 2^31 - 1, so a larger stream is
/// split over several, as PNG 10.1 allows.
fn writeRows(allocator: std.mem.Allocator, out: *std.ArrayList(u8), stride: usize, channels: usize, height: u32, rows: *const Rows) Error!void {
    const len = stride / 4 * channels;
    const held = len + 2 * margin;
    // The row, the one above it, and the row in each of the five filters, each of those behind its type byte. And the last of the rows that came together.
    const memory = try allocator.alloc(u8, 2 * held + 5 * (held + 1) + stride);
    defer allocator.free(memory);
    @memset(memory, 0);
    var now = memory[0..held];
    var above = memory[held..][0..held];
    var filtered: [5][]u8 = undefined;
    for (&filtered, 0..) |*f, i| {
        f.* = memory[2 * held + i * (held + 1) ..][0 .. held + 1];
        f.*[0] = @intCast(i);
    }
    const last = memory[memory.len - stride ..];

    var chunk = try beginChunk(allocator, out, "IDAT");
    var deflate: Deflate = try .init(allocator, out);
    defer deflate.deinit();
    var y: u32 = 0;
    while (y < height) {
        const some = try rows.from(y, height, stride);
        var from: usize = 0;
        while (from < some.len) : (from += stride) {
            const row = some[from..][0..stride];
            const upper: ?[]const u8 = if (from != 0) some[from - stride ..][0..stride] else if (y != 0) last else null;
            if (channels == 4) @memcpy(now[margin..][0..len], row) else packOpaque(now[margin..], row);
            if (isDrawn(row, upper)) {
                try deflate.write(&.{0});
                try deflate.write(now[margin..][0..len]);
            } else try deflate.write(filterRow(&filtered, now, above, len, channels)[0 .. len + 1]);
            std.mem.swap([]u8, &now, &above);
            if (out.items.len - chunk > 1 << 30) {
                try endChunk(allocator, out, chunk);
                chunk = try beginChunk(allocator, out, "IDAT");
            }
        }
        y += @intCast(some.len / stride);
        @memcpy(last, some[some.len - stride ..]);
    }
    try deflate.finish();
    try endChunk(allocator, out, chunk);
}

/// Whether a row is drawn rather than photographed: at least an eighth of its
/// pixels are the one on their left or the one above them. Such a row is
/// smallest without a filter, whatever the sums say (PNG 12.8 is about
/// photographs): what it has of runs and of letters that stood there before is
/// what deflate looks for, and a filter breaks it up.
fn isDrawn(row: []const u8, above: ?[]const u8) bool {
    const Pixels = @Vector(4, u32);
    const count = row.len / 4;
    var same: usize = 0;
    var i: usize = 1;
    while (i + 4 <= count) {
        const end = @min(count - 3, i + 4 * 64);
        var lanes: Pixels = @splat(0);
        while (i < end) : (i += 4) {
            const here: Pixels = @bitCast(row[4 * i ..][0..16].*);
            const left: Pixels = @bitCast(row[4 * i - 4 ..][0..16].*);
            const up: Pixels = if (above) |a| @bitCast(a[4 * i ..][0..16].*) else ~here;
            lanes += @intFromBool(here == left) | @intFromBool(here == up);
        }
        same += @reduce(.Add, lanes);
    }
    return same * 8 >= count - 1 - (count - 1) % 4;
}

/// Red, green and blue of each pixel of `row`: two at a time, six bytes that
/// are written as eight, the next two over the last two of them. There are two
/// more behind the row.
fn packOpaque(into: []u8, row: []const u8) void {
    var o: usize = 0;
    const pairs = std.mem.bytesAsSlice([8]u8, row[0 .. row.len / 8 * 8]);
    for (pairs) |pair| {
        const two = std.mem.readInt(u64, &pair, .little);
        std.mem.writeInt(u64, into[o..][0..8], (two & 0xffffff) | (two >> 8 & 0xffffff000000), .little);
        o += 6;
    }
    if (row.len % 8 != 0) {
        into[o..][0..3].* = row[row.len - 4 ..][0..3].*;
        o += 3;
    }
    @memset(into[o..][0..2], 0);
}

/// The row in the filter that makes its bytes smallest, one of `filtered`.
fn filterRow(filtered: *const [5][]u8, now: []const u8, above: []const u8, len: usize, bpp: usize) []const u8 {
    if (std.mem.eql(u8, now[margin..][0..len], above[margin..][0..len])) {
        @memset(filtered[2][1..][0..len], 0);
        return filtered[2];
    }
    return switch (bpp) {
        3 => filterRowOf(3, filtered, now, above, len),
        4 => filterRowOf(4, filtered, now, above, len),
        else => invariant.fail(@src(), "a pixel has three or four bytes"),
    };
}

fn filterRowOf(comptime bpp: usize, filtered: *const [5][]u8, now: []const u8, above: []const u8, len: usize) []const u8 {
    // Sixteen bytes at a time, and what is behind the row is nobody's.
    const count = (len + 15) / 16;
    const Sixteen = [16]u8;
    const xs = std.mem.bytesAsSlice(Sixteen, now[margin..][0 .. 16 * count]);
    const as = std.mem.bytesAsSlice(Sixteen, now[margin - bpp ..][0 .. 16 * count]);
    const bs = std.mem.bytesAsSlice(Sixteen, above[margin..][0 .. 16 * count]);
    const cs = std.mem.bytesAsSlice(Sixteen, above[margin - bpp ..][0 .. 16 * count]);
    var into: [5][]Sixteen = undefined;
    for (&into, filtered) |*its, f| its.* = std.mem.bytesAsSlice(Sixteen, f[1..][0 .. 16 * count]);
    // The sum of the bytes' absolute values, read as signed. A lane holds 256 of them.
    var costs: [5]u64 = @splat(0);
    var at: usize = 0;
    while (at < count) {
        var lanes: [5]@Vector(16, u16) = @splat(@splat(0));
        const n = @min(count - at, 256);
        for (xs[at..][0..n], as[at..][0..n], bs[at..][0..n], cs[at..][0..n], into[0][at..][0..n], into[1][at..][0..n], into[2][at..][0..n], into[3][at..][0..n], into[4][at..][0..n]) |x16, a16, b16, c16, *f0, *f1, *f2, *f3, *f4| {
            const x: V = x16;
            const a: V = a16;
            const b: V = b16;
            const c: V = c16;
            // (a + b) / 2, rounded down: the bits that both have, and half of the others.
            const middle = (a & b) + ((a ^ b) >> @splat(1));
            const all = [5]V{ x, x -% a, x -% b, x -% middle, x -% paeth(V, a, b, c) };
            inline for (all, .{ f0, f1, f2, f3, f4 }, 0..) |f, to, k| {
                to.* = f;
                lanes[k] += @min(f, @as(V, @splat(0)) -% f);
            }
        }
        at += n;
        inline for (&costs, lanes) |*cost, sums| cost.* += @reduce(.Add, @as(@Vector(16, u32), sums));
    }
    var best: usize = 0;
    for (costs, 0..) |cost, k| {
        if (cost < costs[best]) best = k;
    }
    return filtered[best];
}

/// PNG 9.4, the Paeth predictor: of left, above and above the left the one
/// that is nearest to left + above - upper left, the earlier one where two
/// are, in each lane of `T`. All in bytes: how far each is from it is
/// |b - c|, |a - c| and |(b - c) + (a - c)|, and the last is the sum of the
/// other two where both have one sign, and their difference where not. A sum
/// over 255 is larger than either, as 255 is or one of them is it.
fn paeth(comptime T: type, a: T, b: T, c: T) T {
    const pa = @max(b, c) - @min(b, c);
    const pb = @max(a, c) - @min(a, c);
    const together = (b >= c) == (a >= c);
    const pc = @select(u8, together, pa +| pb, @max(pa, pb) - @min(pa, pb));
    return @select(u8, (pa <= pb) & (pa <= pc), a, @select(u8, pb <= pc, b, c));
}

/// The predictor as the specification writes it.
fn paethOf(a: u8, b: u8, c: u8) u8 {
    const p: i16 = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

test "paeth picks the nearest of left, up and upper-left, in that order on ties" {
    try std.testing.expectEqual(@as(u8, 10), paethOf(10, 10, 10));
    try std.testing.expectEqual(@as(u8, 20), paethOf(10, 20, 10));
    try std.testing.expectEqual(@as(u8, 10), paethOf(10, 20, 20));
    // p = 200 + 100 - 5 = 295: |p - a| = 95 is the smallest.
    try std.testing.expectEqual(@as(u8, 200), paethOf(200, 100, 5));
    // p = 0 + 0 - 255 = -255: |p - c| = 510, |p - a| = |p - b| = 255 -> a.
    try std.testing.expectEqual(@as(u8, 0), paethOf(0, 0, 255));
    // Sixteen at once: every a and b, and of c the ends and what is near them and every seventh.
    for (0..256) |a| for (0..256) |b| {
        var c: [16]u8 = undefined;
        for (&c, 0..) |*its, i| its.* = @truncate(switch (i) {
            0 => a,
            1 => b,
            2 => a + 1,
            3 => b + 1,
            4 => a + 255,
            5 => b + 255,
            6 => 0,
            7 => 255,
            else => a * 7 + b * 13 + i * 31,
        });
        const all: [16]u8 = paeth(V, @splat(@intCast(a)), @splat(@intCast(b)), c);
        for (all, c) |one, its| try std.testing.expectEqual(paethOf(@intCast(a), @intCast(b), its), one);
    };
}

/// The rows of a PNG that `encode` made, read as the specification says (PNG
/// 9.2, 10): colour type, and RGBA again.
fn decoded(allocator: std.mem.Allocator, file: []const u8, width: usize, height: usize) !struct { type: u8, pixels: []u8 } {
    try std.testing.expectEqualSlices(u8, &signature, file[0..8]);
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(allocator);
    var at: usize = 8;
    var colour: u8 = 0;
    while (at < file.len) {
        const len = std.mem.readInt(u32, file[at..][0..4], .big);
        const kind = file[at + 4 ..][0..4];
        const data = file[at + 8 ..][0..len];
        try std.testing.expectEqual(std.hash.Crc32.hash(file[at + 4 ..][0 .. len + 4]), std.mem.readInt(u32, file[at + 8 + len ..][0..4], .big));
        if (std.mem.eql(u8, kind, "IHDR")) colour = data[9];
        if (std.mem.eql(u8, kind, "IDAT")) try idat.appendSlice(allocator, data);
        at += len + 12;
    }
    try std.testing.expectEqual(file.len, at);
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window);
    var in: std.Io.Reader = .fixed(idat.items);
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
    const rows = try inflate.reader.allocRemaining(allocator, .unlimited);
    defer allocator.free(rows);
    const bpp: usize = if (colour == 2) 3 else 4;
    const stride = width * bpp;
    try std.testing.expectEqual((stride + 1) * height, rows.len);
    const pixels = try allocator.alloc(u8, width * height * 4);
    errdefer allocator.free(pixels);
    @memset(pixels, 0xff);
    for (0..height) |y| {
        const row = rows[y * (stride + 1) ..][0 .. stride + 1];
        for (row[1..], 0..) |*x, i| {
            const a = if (i >= bpp) row[1 + i - bpp] else 0;
            const b = if (y > 0) rows[(y - 1) * (stride + 1) + 1 + i] else 0;
            const c = if (i >= bpp and y > 0) rows[(y - 1) * (stride + 1) + 1 + i - bpp] else 0;
            x.* +%= switch (row[0]) {
                0 => 0,
                1 => a,
                2 => b,
                3 => @intCast((@as(u16, a) + b) / 2),
                4 => paethOf(a, b, c),
                else => return error.BadFilter,
            };
            pixels[(y * width + i / bpp) * 4 + i % bpp] = x.*;
        }
    }
    return .{ .type = colour, .pixels = pixels };
}

test "pictures of every kind and size come back, opaque ones without their alpha" {
    const allocator = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(29);
    const random = prng.random();
    for (0..90) |round| {
        const width = 1 + random.uintLessThan(u32, if (round < 60) 40 else 700);
        const height = 1 + random.uintLessThan(u32, 40);
        const pixels = try allocator.alloc(u8, width * height * 4);
        defer allocator.free(pixels);
        for (pixels, 0..) |*x, i| x.* = switch (round % 5) {
            // Noise, one colour, a slope, the row above with a few changes, a few colours.
            0 => random.int(u8),
            1 => 0x3c,
            2 => @truncate(i / 4 % width * 3 + i / 4 / width * 5 + i % 4 * 40),
            3 => if (i < width * 4 or random.uintLessThan(u8, 50) == 0) random.int(u8) else pixels[i - width * 4],
            else => random.uintLessThan(u8, 3) * 90,
        };
        const seen = round % 3 != 0;
        if (seen) for (0..width * height) |i| {
            pixels[i * 4 + 3] = 0xff;
        };
        // One pixel that is not is enough.
        if (round % 3 == 1) pixels[random.uintLessThan(usize, width * height) * 4 + 3] = 0xfe;
        const file = try encode(allocator, width, height, &.{ .whole = pixels }, null);
        defer allocator.free(file);
        const back = try decoded(allocator, file, width, height);
        defer allocator.free(back.pixels);
        try std.testing.expectEqual(@as(u8, if (round % 3 == 2) 2 else 6), back.type);
        try std.testing.expectEqualSlices(u8, pixels, back.pixels);
    }
}

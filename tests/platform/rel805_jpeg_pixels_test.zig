//! A JPEG's pixels are the ones that its numbers say (GitHub #1175): files made
//! here of any coefficients, of every sampling and any size, decoded and
//! compared with libjpeg-turbo's portable arithmetic done one sample at a time
//! (jidctint.c, jdsample.c, jdcolor.c). Crane does it many samples at a time
//! (kit/image_codecs/jpeg_kernels.zig), and a page's canvas must not see that.

const std = @import("std");
const platform = @import("platform");
const Used = @import("rel805_used_memory.zig").Used;

const testing = std.testing;
const limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 24 };

/// The places of the coefficients in the order that a file has them (T.81,
/// figure A.6).
const zigzag = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

/// One component: its blocks' coefficients, already times their table, and its
/// samples.
const Plane = struct {
    /// How many blocks it has, padded to whole units.
    across: usize,
    down: usize,
    /// How many of its samples are the picture's.
    width: usize,
    height: usize,
    coefficients: [][64]i16,
    samples: []u8,

    /// The sample at `x`, `y`, or the nearest there is.
    fn at(self: *const Plane, x: isize, y: isize) u32 {
        const column: usize = @intCast(std.math.clamp(x, 0, @as(isize, @intCast(self.width)) - 1));
        const row: usize = @intCast(std.math.clamp(y, 0, @as(isize, @intCast(self.height)) - 1));
        return self.samples[row * self.across * 8 + column];
    }
};

/// jpeg_idct_islow, whose first pass keeps two bits after the point.
fn inverseTransform(plane: *Plane, block: usize) void {
    var half: [64]i64 = undefined;
    for (0..8) |column| {
        var x: [8]i64 = undefined;
        for (&x, 0..) |*one, row| one.* = plane.coefficients[block][8 * row + column];
        for (pass(x, 11), 0..) |one, row| half[8 * row + column] = one;
    }
    const stride = plane.across * 8;
    const corner = block / plane.across * 8 * stride + block % plane.across * 8;
    for (0..8) |row| for (pass(half[8 * row ..][0..8].*, 18), 0..) |one, column| {
        plane.samples[corner + row * stride + column] = @intCast(std.math.clamp(one + 128, 0, 255));
    };
}

fn pass(x: [8]i64, shift: u6) [8]i64 {
    const z1 = (x[2] + x[6]) * 4433;
    const even_2 = z1 - x[6] * 15137;
    const even_3 = z1 + x[2] * 6270;
    const even = [4]i64{
        ((x[0] + x[4]) << 13) + even_3, ((x[0] - x[4]) << 13) + even_2,
        ((x[0] - x[4]) << 13) - even_2, ((x[0] + x[4]) << 13) - even_3,
    };
    const z5 = (x[7] + x[3] + x[5] + x[1]) * 9633;
    const far = (x[7] + x[1]) * -7373;
    const near = (x[5] + x[3]) * -20995;
    const first = (x[7] + x[3]) * -16069 + z5;
    const second = (x[5] + x[1]) * -3196 + z5;
    const odd = [4]i64{ x[1] * 12299 + far + second, x[3] * 25172 + near + first, x[5] * 16819 + near + second, x[7] * 2446 + far + first };
    var out: [8]i64 = undefined;
    const rounding = @as(i64, 1) << (shift - 1);
    for (even, odd, 0..) |e, o, k| {
        out[k] = (e + o + rounding) >> shift;
        out[7 - k] = (e - o + rounding) >> shift;
    }
    return out;
}

/// The colour's sample of the picture's pixel (h2v1_fancy_upsample and its
/// two brothers, or the nearest sample).
fn colorAt(plane: *const Plane, h: usize, v: usize, x: usize, y: usize) u32 {
    const i: isize = @intCast(x / h);
    const j: isize = @intCast(y / v);
    const side: isize = if (x % 2 == 0) -1 else 1;
    const next: isize = if (y % 2 == 0) -1 else 1;
    if (h == 1 and v == 2) return (3 * plane.at(i, j) + plane.at(i, j + next) + @as(u32, if (y % 2 == 0) 1 else 2)) >> 2;
    if (h != 2 or plane.width <= 2) return plane.at(i, j);
    if (v == 1) return (3 * plane.at(i, j) + plane.at(i + side, j) + @as(u32, if (x % 2 == 0) 1 else 2)) >> 2;
    const own = 3 * plane.at(i, j) + plane.at(i, j + next);
    const beside = 3 * plane.at(i + side, j) + plane.at(i + side, j + next);
    return (3 * own + beside + @as(u32, if (x % 2 == 0) 8 else 7)) >> 4;
}

fn pixel(y: i64, cb: i64, cr: i64) [4]u8 {
    const b = cb - 128;
    const r = cr - 128;
    return .{
        @intCast(std.math.clamp(y + ((91881 * r + 32768) >> 16), 0, 255)),
        @intCast(std.math.clamp(y + ((-22554 * b - 46802 * r + 32768) >> 16), 0, 255)),
        @intCast(std.math.clamp(y + ((116130 * b + 32768) >> 16), 0, 255)),
        255,
    };
}

/// The entropy-coded data. Its Huffman codes are all of one length: a DC
/// symbol's is itself in 4 bits, and an AC symbol's its place in `symbols` in
/// 8.
const Writer = struct {
    out: *std.ArrayList(u8),
    bits: u64 = 0,
    count: u6 = 0,

    const symbols = symbols: {
        var all: [162]u8 = undefined;
        all[0] = 0x00;
        all[1] = 0xf0;
        var n: usize = 2;
        for (0..16) |run| for (1..11) |size| {
            all[n] = run << 4 | size;
            n += 1;
        };
        break :symbols all;
    };

    fn put(self: *Writer, value: u32, count: u6) !void {
        self.bits = self.bits << count | value;
        self.count += count;
        while (self.count >= 8) {
            self.count -= 8;
            const byte: u8 = @truncate(self.bits >> self.count);
            try self.out.append(testing.allocator, byte);
            // T.81 B.1.1.5: a 0xFF of the data is followed by a zero.
            if (byte == 0xff) try self.out.append(testing.allocator, 0);
        }
    }

    /// T.81 F.1.2.1: a number is as many bits as it needs, a negative one less
    /// one.
    fn number(value: i32) struct { u32, u6 } {
        const size: u6 = @intCast(32 - @clz(@abs(value)));
        return .{ @intCast(if (value < 0) value + (@as(i32, 1) << @intCast(size)) - 1 else value), size };
    }

    fn block(self: *Writer, quantized: *const [64]i16, last_dc: *i32) !void {
        const bits, const size = number(quantized[0] - last_dc.*);
        last_dc.* = quantized[0];
        try self.put(size, 4);
        try self.put(bits, size);
        var run: u8 = 0;
        for (zigzag[1..]) |place| {
            if (quantized[place] == 0) {
                run += 1;
                continue;
            }
            while (run > 15) : (run -= 16) try self.put(1, 8);
            const ac_bits, const ac_size = number(quantized[place]);
            const symbol = run << 4 | @as(u8, ac_size);
            try self.put(@intCast(std.mem.indexOfScalar(u8, &symbols, symbol).?), 8);
            try self.put(ac_bits, ac_size);
            run = 0;
        }
        if (run > 0) try self.put(0, 8);
    }

    fn end(self: *Writer) !void {
        if (self.count > 0) try self.put((@as(u32, 1) << @intCast(8 - self.count)) - 1, 8 - self.count);
    }
};

fn segment(out: *std.ArrayList(u8), marker: u8, parts: []const []const u8) !void {
    var len: usize = 2;
    for (parts) |part| len += part.len;
    try out.appendSlice(testing.allocator, &.{ 0xff, marker, @intCast(len >> 8), @truncate(len) });
    for (parts) |part| try out.appendSlice(testing.allocator, part);
}

const Kind = struct { colors: bool, h: u8, v: u8 };
const kinds = [_]Kind{
    .{ .colors = false, .h = 1, .v = 1 }, .{ .colors = true, .h = 1, .v = 1 }, .{ .colors = true, .h = 2, .v = 1 },
    .{ .colors = true, .h = 2, .v = 2 },  .{ .colors = true, .h = 1, .v = 2 }, .{ .colors = true, .h = 4, .v = 1 },
};

/// A picture of random coefficients, its file and what it must look like.
const Picture = struct {
    kind: Kind,
    width: usize,
    height: usize,
    file: std.ArrayList(u8) = .empty,
    planes: [3]Plane = undefined,

    fn make(arena: std.mem.Allocator, random: std.Random, kind: Kind, width: usize, height: usize) !Picture {
        var self: Picture = .{ .kind = kind, .width = width, .height = height };
        errdefer self.file.deinit(testing.allocator);
        const units_across = std.math.divCeil(usize, width, 8 * @as(usize, kind.h)) catch unreachable;
        const units_down = std.math.divCeil(usize, height, 8 * @as(usize, kind.v)) catch unreachable;
        const planes = self.planes[0..if (kind.colors) 3 else 1];
        const tables = try arena.alloc([64]u8, planes.len);
        const quantized = try arena.alloc([][64]i16, planes.len);
        // How busy a block is: of one brightness, of a few frequencies, of all.
        const most = ([_]usize{ 0, 3, 10, 64 })[random.uintLessThan(usize, 4)];
        for (planes, tables, quantized, 0..) |*plane, *table, *numbers, i| {
            const h: usize = if (i == 0) kind.h else 1;
            const v: usize = if (i == 0) kind.v else 1;
            plane.* = .{
                .across = units_across * h,
                .down = units_down * v,
                .width = if (i == 0) width else std.math.divCeil(usize, width, kind.h) catch unreachable,
                .height = if (i == 0) height else std.math.divCeil(usize, height, kind.v) catch unreachable,
                .coefficients = undefined,
                .samples = undefined,
            };
            const blocks = plane.across * plane.down;
            plane.coefficients = try arena.alloc([64]i16, blocks);
            plane.samples = try arena.alloc(u8, blocks * 64);
            numbers.* = try arena.alloc([64]i16, blocks);
            for (table) |*entry| entry.* = random.intRangeAtMost(u8, 1, 80);
            for (plane.coefficients, numbers.*, 0..) |*coefficients, *block, at| {
                block.* = @splat(0);
                block[0] = @divTrunc(random.intRangeAtMost(i16, -1024, 1023), table[0]);
                // No sample leaves the 10 bits that the library's C looks at.
                var room: i32 = 1500;
                for (0..random.uintAtMost(usize, most)) |_| {
                    const place = zigzag[1 + random.uintLessThan(usize, if (random.boolean()) 63 else 9)];
                    if (block[place] != 0) continue;
                    const size = @min(1023, @divTrunc(room, table[place]));
                    if (size == 0) continue;
                    const value = random.intRangeAtMost(i32, -size, size);
                    room -= @intCast(@abs(value) * table[place]);
                    block[place] = @intCast(value);
                }
                for (coefficients, block, table) |*one, number, entry| one.* = number * entry;
                inverseTransform(plane, at);
            }
        }
        const out = &self.file;
        try out.appendSlice(testing.allocator, &.{ 0xff, 0xd8 });
        for (tables, 0..) |*table, i| {
            var in_order: [64]u8 = undefined;
            for (&in_order, zigzag) |*entry, place| entry.* = table[place];
            try segment(out, 0xdb, &.{ &.{@intCast(i)}, &in_order });
        }
        const frame = [_]u8{ 8, @intCast(height >> 8), @truncate(height), @intCast(width >> 8), @truncate(width), @intCast(planes.len) };
        const components = [_]u8{ 1, kind.h << 4 | kind.v, 0, 2, 0x11, 1, 3, 0x11, 2 };
        try segment(out, 0xc0, &.{ &frame, components[0 .. 3 * planes.len] });
        const dc_symbols = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
        try segment(out, 0xc4, &.{ &.{ 0x00, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, &dc_symbols });
        try segment(out, 0xc4, &.{ &.{ 0x10, 0, 0, 0, 0, 0, 0, 0, 162, 0, 0, 0, 0, 0, 0, 0, 0 }, &Writer.symbols });
        const selectors = [_]u8{ 1, 0, 2, 0, 3, 0 };
        try segment(out, 0xda, &.{ &.{@intCast(planes.len)}, selectors[0 .. 2 * planes.len], &.{ 0, 63, 0 } });
        var writer: Writer = .{ .out = out };
        var last: [3]i32 = @splat(0);
        for (0..units_down) |down| for (0..units_across) |across| {
            for (planes, quantized, last[0..planes.len], 0..) |*plane, numbers, *last_dc, i| {
                const h: usize = if (i == 0) kind.h else 1;
                const v: usize = if (i == 0) kind.v else 1;
                for (0..v) |y| for (0..h) |x| try writer.block(&numbers[(down * v + y) * plane.across + across * h + x], last_dc);
            }
        };
        try writer.end();
        try out.appendSlice(testing.allocator, &.{ 0xff, 0xd9 });
        return self;
    }

    fn pixelAt(self: *const Picture, x: usize, y: usize) [4]u8 {
        const luma = self.planes[0].at(@intCast(x), @intCast(y));
        if (!self.kind.colors) return .{ @intCast(luma), @intCast(luma), @intCast(luma), 255 };
        return pixel(luma, colorAt(&self.planes[1], self.kind.h, self.kind.v, x, y), colorAt(&self.planes[2], self.kind.h, self.kind.v, x, y));
    }
};

test "a picture of every sampling and any size has the pixels that its numbers say, whole and cut (GitHub #1175)" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    // A page never reads what was in the memory of its pixels before.
    var used: Used = .{ .child = testing.allocator };
    const memory = used.allocator();
    for (0..120) |turn| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        // The first ones are as small as can be.
        const longest: usize = if (turn < 36) 6 else 150;
        var picture: Picture = try .make(arena.allocator(), random, kinds[turn % kinds.len], random.uintLessThan(usize, longest) + 1, random.uintLessThan(usize, longest / 2) + 1);
        defer picture.file.deinit(testing.allocator);
        errdefer std.debug.print("{d} x {d}, {any}\n", .{ picture.width, picture.height, picture.kind });
        const image = try platform.decodeImage(memory, .from("image/jpeg"), .from(picture.file.items), limits);
        defer memory.free(image.pixels.slice());
        try testing.expectEqual(picture.width, image.width);
        try testing.expectEqual(picture.height, image.height);
        try testing.expectEqual(platform.ImageDecodeStatus.complete, image.status);
        const pixels = image.pixels.slice();
        for (0..picture.height) |y| for (0..picture.width) |x| {
            try testing.expectEqual(picture.pixelAt(x, y), pixels[(y * picture.width + x) * 4 ..][0..4].*);
        };
        // Of a file whose end is missing, the rows that came, and nothing below.
        const cut = picture.file.items.len - 2 - random.uintLessThan(usize, 200);
        const partial = platform.decodeImage(memory, .from("image/jpeg"), .from(picture.file.items[0..cut]), limits) catch |err| {
            // The cut is in what stands before the picture's size.
            try testing.expectEqual(error.Corrupt, err);
            continue;
        };
        defer memory.free(partial.pixels.slice());
        const got = partial.pixels.slice();
        const stride = picture.width * 4;
        var rows: usize = 0;
        while (rows < picture.height and got[rows * stride + 3] == 255) rows += 1;
        try testing.expectEqualSlices(u8, pixels[0 .. rows * stride], got[0 .. rows * stride]);
        for (got[rows * stride ..]) |byte| try testing.expectEqual(0, byte);
        try testing.expectEqual(rows == 0, partial.empty);
    }
}

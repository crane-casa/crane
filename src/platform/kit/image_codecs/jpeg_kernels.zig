//! The arithmetic of a JPEG's pixels, many samples at a time (GitHub #1175):
//! the inverse transform of a block, the colour samples brought to the
//! picture's size, and the conversion to RGBA. libjpeg-turbo has an interface
//! for exactly this (jsimd.h, jsimddct.h), which its own assembler and
//! intrinsics fill in; jpeg_vectors.c fills it in with these, so that the
//! library stays as it was released, with its checks on, and no assembler is
//! needed for any target.
//!
//! Every sample is the one that the library's own vector code gives, and so
//! the one that Chrome, Firefox and Safari show, whose decoders run that code.
//! For a picture that an encoder made that is also what its portable C gives,
//! bit for bit. The two part where a damaged file's numbers leave 16 bits: the
//! C wraps the result to 10 bits, which shows as a pixel of the opposite
//! brightness, and the vector code stops at the end of the scale. Crane takes
//! the second, as every browser does.
//!
//! VECTORS. All is said in vectors of 32 bytes, in two lanes of 16: what moves
//! a number moves it within its lane, but for `lanes`. That is how x86's AVX2
//! does it, and where a register has 16 bytes the compiler makes each step of
//! two registers, a lane in each, at no loss. x86-64 programs are built for its
//! first processors, which have 16; jpeg_kernels_avx2.zig is this file compiled
//! once more for those with 32, and jpeg_vectors.c asks the processor which it
//! is, for each picture.
//!
//! The integers wrap (`*%`, `+%`) where the numbers cannot overflow for any
//! input, which each place says: no check is lost, for there is nothing to
//! check. Loads and stores go through slices, whose bounds are checked.

const std = @import("std");
const builtin = @import("builtin");

const Bytes = @Vector(32, u8);
const Words = @Vector(16, i16);
const Sums = @Vector(8, i32);

/// LLVM's names for x86's instructions, where it does not find the instruction
/// in what stands here in its place for every other target.
const x86 = struct {
    const named = builtin.cpu.arch == .x86_64 and builtin.zig_backend == .stage2_llvm;
    const wide = named and std.Target.x86.featureSetHas(builtin.cpu.features, .avx2);
    const Half = @Vector(8, i16);
    extern fn @"llvm.x86.sse2.pmadd.wd"(Half, Half) @Vector(4, i32);
    extern fn @"llvm.x86.avx2.pmadd.wd"(Words, Words) Sums;
    extern fn @"llvm.x86.avx2.packssdw"(Sums, Sums) Words;
    extern fn @"llvm.x86.avx2.packsswb"(Words, Words) @Vector(32, i8);
    extern fn @"llvm.x86.avx2.packuswb"(Words, Words) Bytes;
};

/// The kernels by their C names (jpeg_vectors.c), with `suffix`.
pub fn exportAs(comptime suffix: []const u8) void {
    const names = .{
        .{ &transform, "crane_jpeg_transform" },
        .{ &across, "crane_jpeg_across" },
        .{ &between, "crane_jpeg_between" },
        .{ &colors, "crane_jpeg_colors" },
        .{ &grays, "crane_jpeg_grays" },
    };
    for (names) |name| @export(name[0], .{ .name = name[1] ++ suffix, .visibility = .hidden });
}

// ----------------------------------------------------------------------------
// Vectors.

const Part = enum { first, last };

/// In each lane, the elements of two vectors in turn: those of the first half
/// of both lanes, or of the last.
inline fn zip(comptime part: Part, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const info = @typeInfo(@TypeOf(a)).vector;
    return @shuffle(info.child, a, b, @field(InTurn(info.len), @tagName(part)));
}

/// `zip`'s masks for vectors of `len`. An index of the second one is said by
/// its complement.
fn InTurn(comptime len: usize) type {
    return struct {
        const first = from(0);
        const last = from(len / 4);

        fn from(start: usize) [len]i32 {
            var places: [len]i32 = undefined;
            for (&places, 0..) |*place, i| {
                const own_lane = i / (len / 2) * (len / 2);
                const at: i32 = @intCast(own_lane + start + i % (len / 2) / 2);
                place.* = if (i % 2 == 0) at else ~at;
            }
            return places;
        }
    };
}

/// The first lanes of two vectors, or their last.
inline fn lanes(comptime part: Part, a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    const info = @typeInfo(@TypeOf(a)).vector;
    return @shuffle(info.child, a, b, @field(ByLane(info.len), @tagName(part)));
}

fn ByLane(comptime len: usize) type {
    return struct {
        const first = from(0);
        const last = from(len / 2);

        fn from(start: usize) [len]i32 {
            var places: [len]i32 = undefined;
            for (&places, 0..) |*place, i| {
                const at: i32 = @intCast(start + i % (len / 2));
                place.* = if (i < len / 2) at else ~at;
            }
            return places;
        }
    };
}

/// One lane of a vector.
inline fn lane(comptime part: Part, a: anytype) @Vector(@typeInfo(@TypeOf(a)).vector.len / 2, @typeInfo(@TypeOf(a)).vector.child) {
    const info = @typeInfo(@TypeOf(a)).vector;
    const places = @field(ByLane(info.len), @tagName(part));
    return @shuffle(info.child, a, undefined, places[0 .. info.len / 2].*);
}

/// Two vectors one after the other.
inline fn joined(a: anytype, b: @TypeOf(a)) @Vector(2 * @typeInfo(@TypeOf(a)).vector.len, @typeInfo(@TypeOf(a)).vector.child) {
    const info = @typeInfo(@TypeOf(a)).vector;
    return @shuffle(info.child, a, b, After(info.len).places);
}

fn After(comptime len: usize) type {
    return struct {
        const places = places: {
            var all: [2 * len]i32 = undefined;
            for (&all, 0..) |*place, i| place.* = if (i < len) i else ~@as(i32, i - len);
            break :places all;
        };
    };
}

/// In each lane, the numbers of `a` and then those of `b` in the narrower `To`,
/// whose least and most they stop at: one instruction for 16 bytes (packssdw,
/// packsswb, packuswb; sqxtn, sqxtun).
inline fn pack(comptime To: type, a: anytype, b: @TypeOf(a)) @Vector(2 * @typeInfo(@TypeOf(a)).vector.len, To) {
    if (comptime x86.wide) return switch (To) {
        i16 => x86.@"llvm.x86.avx2.packssdw"(a, b),
        i8 => x86.@"llvm.x86.avx2.packsswb"(a, b),
        u8 => x86.@"llvm.x86.avx2.packuswb"(a, b),
        else => comptime unreachable,
    };
    const From = @typeInfo(@TypeOf(a)).vector.child;
    const len = @typeInfo(@TypeOf(a)).vector.len;
    const Both = @Vector(2 * len, From);
    const both: Both = joined(lanes(.first, a, b), lanes(.last, a, b));
    // In numbers of the size they have: `@min` and `@max` answer in the fewest
    // bits that hold both bounds, and nothing narrows from 15 at once.
    const no_less: Both = @max(both, @as(Both, @splat(std.math.minInt(To))));
    const no_more: Both = @min(no_less, @as(Both, @splat(std.math.maxInt(To))));
    if (@typeInfo(To).int.signedness == .signed) return @truncate(no_more);
    return @truncate(@as(@Vector(2 * len, @Int(.unsigned, @bitSizeOf(From))), @bitCast(no_more)));
}

/// Of each two numbers that stand together, the first times `by` and the second
/// times `and_by`, added up: two products and their sum in one instruction on
/// x86, two on arm64 (smull, smlal). None of this file's sums of them can
/// overflow: the constants of one add up to 61,214.
inline fn products(pairs: Words, comptime by: i16, comptime and_by: i16) Sums {
    if (comptime x86.named) {
        const factors: Words = @bitCast(@as(@Vector(8, i32), @splat(@as(i32, and_by) << 16 | @as(i32, @as(u16, @bitCast(by))))));
        if (comptime x86.wide) return x86.@"llvm.x86.avx2.pmadd.wd"(pairs, factors);
        const in_a_lane = lane(.first, factors);
        return joined(x86.@"llvm.x86.sse2.pmadd.wd"(lane(.first, pairs), in_a_lane), x86.@"llvm.x86.sse2.pmadd.wd"(lane(.last, pairs), in_a_lane));
    }
    const one = @shuffle(i16, pairs, undefined, [8]i32{ 0, 2, 4, 6, 8, 10, 12, 14 });
    const other = @shuffle(i16, pairs, undefined, [8]i32{ 1, 3, 5, 7, 9, 11, 13, 15 });
    return @as(Sums, one) *% @as(Sums, @splat(by)) +% @as(Sums, other) *% @as(Sums, @splat(and_by));
}

/// `from`, 32 or 16 bytes of a vector or 8 of a number, to `to`, an array of as
/// many, in one store. A vector that is assigned to an array goes element by
/// element.
inline fn put(from: anytype, to: anytype) void {
    comptime std.debug.assert(@sizeOf(@TypeOf(from)) == @sizeOf(@TypeOf(to.*)));
    @as(*align(1) @TypeOf(from), @ptrCast(to)).* = from;
}

// ----------------------------------------------------------------------------
// The inverse transform (jidctint.c, "a slow-but-accurate integer
// implementation of the inverse DCT", after Loeffler, Ligtenberg and
// Moschytz). The library's comment is the reference; what follows is its
// arithmetic with the common factors multiplied out, so that each result is a
// sum of 16-bit numbers times constants (`products`). The C's constants have 13
// fractional bits, and so have these, which are sums of them.

const fraction_bits = 13;
/// The first pass keeps this many fractional bits for the second.
const kept_bits = 2;

/// Eight rows of eight numbers, two in each vector: the first four numbers of
/// both in the first lane, the last four in the second.
const Rows = [4]Words;

/// How many of eight there are, from the first on; the rest are 0.
const Extent = enum { four, eight };

/// One pass, of eight columns at once: the k-th row of `x` has the coefficient
/// of the k-th frequency in each, and the k-th row of the result their k-th
/// sample. A picture's blocks mostly have the lower `frequencies` alone, which
/// take two thirds of the work.
inline fn pass(x: Rows, comptime bits: u5, comptime frequencies: Extent) Rows {
    const one = 1 << fraction_bits;
    const half: Sums = @splat(1 << (bits - 1));
    var even: [4]Sums = undefined;
    var odd: [4]Sums = undefined;
    switch (frequencies) {
        .four => {
            const even_pairs = zip(.first, x[0], x[1]);
            even = .{
                products(even_pairs, one, 10703) +% half, products(even_pairs, one, 4433) +% half,
                products(even_pairs, one, -4433) +% half, products(even_pairs, one, -10703) +% half,
            };
            const odd_pairs = zip(.last, x[0], x[1]);
            odd = .{
                products(odd_pairs, 11363, 9633),  products(odd_pairs, 9633, -2259),
                products(odd_pairs, 6437, -11362), products(odd_pairs, 2260, -6436),
            };
        },
        .eight => {
            const first_and_fifth = zip(.first, x[0], x[2]);
            const sum = products(first_and_fifth, one, one) +% half;
            const difference = products(first_and_fifth, one, -one) +% half;
            const third_and_seventh = zip(.first, x[1], x[3]);
            const turned = products(third_and_seventh, 10703, 4433);
            const turned_less = products(third_and_seventh, 4433, -10704);
            even = .{ sum +% turned, difference +% turned_less, difference -% turned_less, sum -% turned };
            const second_and_sixth = zip(.last, x[0], x[2]);
            const fourth_and_eighth = zip(.last, x[1], x[3]);
            odd = .{
                products(second_and_sixth, 11363, 6437) +% products(fourth_and_eighth, 9633, 2260),
                products(second_and_sixth, 9633, -11362) +% products(fourth_and_eighth, -2259, -6436),
                products(second_and_sixth, 6437, 2261) +% products(fourth_and_eighth, -11362, 9633),
                products(second_and_sixth, 2260, 9633) +% products(fourth_and_eighth, -6436, -11363),
            };
        },
    }
    var out: [8]Sums = undefined;
    inline for (even, odd, 0..) |e, o, k| {
        out[k] = (e +% o) >> @splat(bits);
        out[7 - k] = (e -% o) >> @splat(bits);
    }
    return .{ pack(i16, out[0], out[1]), pack(i16, out[2], out[3]), pack(i16, out[4], out[5]), pack(i16, out[6], out[7]) };
}

/// Rows for columns: in each lane four rows' four numbers change places, and
/// then the lanes.
inline fn transposed(rows: Rows) Rows {
    var fours: [4]Words = undefined;
    inline for (0..2) |i| {
        const even = zip(.first, rows[2 * i], rows[2 * i + 1]);
        const odd = zip(.last, rows[2 * i], rows[2 * i + 1]);
        fours[2 * i] = zip(.first, even, odd);
        fours[2 * i + 1] = zip(.last, even, odd);
    }
    return .{ lanes(.first, fours[0], fours[2]), lanes(.first, fours[1], fours[3]), lanes(.last, fours[0], fours[2]), lanes(.last, fours[1], fours[3]) };
}

/// One block. `coefficients` are in rows, a vertical frequency in each, and
/// each counts as often as its entry of the component's `table` says; the
/// samples go to eight rows, from `column` on.
fn transform(coefficients: *const [64]i16, table: *const [64]i16, rows: *const [8][*]u8, column: u32) callconv(.c) void {
    var x: [4]Words = undefined;
    inline for (&x, 0..) |*two, k| two.* = coefficients[16 * k ..][0..16].*;
    // Whether the fifth and later rows have anything, or such columns.
    const later: Words = .{ 0, 0, 0, 0, -1, -1, -1, -1, 0, 0, 0, 0, -1, -1, -1, -1 };
    if (@reduce(.Or, x[2] | x[3] | ((x[0] | x[1]) & later)) != 0) return transformAll(.eight, &x, table, rows, column);
    const but_the_first: Words = .{ 0, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1 };
    if (@reduce(.Or, x[1] | (x[0] & but_the_first)) != 0) return transformAll(.four, &x, table, rows, column);
    // One brightness, the first coefficient's: what the two passes come to for
    // it, (4x + 16) >> 5, whatever it is.
    const level = (@as(i32, coefficients[0] *% table[0]) + 4) >> 3;
    const sample: u8 = @intCast(std.math.clamp(level + 128, 0, 255));
    for (rows) |row| put(@as(u64, sample) * 0x0101_0101_0101_0101, row[column..][0..8]);
}

/// `transform`, of a block with more than one coefficient, all of them in the
/// first `corner` rows and columns.
inline fn transformAll(comptime corner: Extent, coefficients: *const [4]Words, table: *const [64]i16, rows: *const [8][*]u8, column: u32) void {
    var x: Rows = @splat(@splat(0));
    inline for (x[0..if (corner == .four) 2 else 4], coefficients[0..if (corner == .four) 2 else 4], 0..) |*two, from, k| {
        // A product past 16 bits is of a damaged file: the library's vector
        // code keeps the low ones.
        const values = from *% @as(Words, table[16 * k ..][0..16].*);
        two.* = @shuffle(i16, values, undefined, [16]i32{ 0, 1, 2, 3, 8, 9, 10, 11, 4, 5, 6, 7, 12, 13, 14, 15 });
    }
    const columns = pass(transposed(pass(x, fraction_bits - kept_bits, corner)), fraction_bits + kept_bits + 3, corner);
    var samples: [2]Bytes = undefined;
    inline for (&samples, 0..) |*sixteen, i| sixteen.* = @as(Bytes, @bitCast(pack(i8, columns[2 * i], columns[2 * i + 1]))) ^ @as(Bytes, @splat(128));
    // In each lane, eight columns' samples of four rows. Each round turns the
    // five bits of a sample's place - three of its column, two of its row - by
    // one: after three the row comes first.
    inline for (0..3) |_| {
        const next = [2]Bytes{ zip(.first, samples[0], samples[1]), zip(.last, samples[0], samples[1]) };
        samples = next;
    }
    inline for (samples, 0..) |four, i| {
        const eights: @Vector(4, u64) = @bitCast(four);
        inline for ([4]usize{ 0, 1, 4, 5 }, 0..) |row, k| put(eights[k], rows[row + 2 * i][column..][0..8]);
    }
}

// ----------------------------------------------------------------------------
// The colour samples (jdsample.c). A picture mostly has one for two of its
// columns, and often of its rows; between them the library's "fancy
// upsampling" takes 3/4 of the nearer and 1/4 of the farther one, in each
// direction, and rounds up and down by turns so that no brightness is added.

/// (a + b + 1) >> 1.
inline fn halfUp(a: Bytes, b: Bytes) Bytes {
    const Doubles = @Vector(32, u16);
    return @truncate((@as(Doubles, a) +% @as(Doubles, b) +% @as(Doubles, @splat(1))) >> @splat(1));
}

/// (a + b) >> 1.
inline fn halfDown(a: Bytes, b: Bytes) Bytes {
    return halfUp(a, b) -% ((a ^ b) & @as(Bytes, @splat(1)));
}

/// A row to twice its width (h2v1_fancy_upsample): `count` samples to twice as
/// many. The sample before the first is the first, and the one after the last
/// is the last.
fn across(from: [*]const u8, count: u32, to: [*]u8) callconv(.c) void {
    const in = from[0..count];
    const out = to[0 .. 2 * in.len];
    if (in.len == 0) return;
    if (in.len < 34) {
        for (0..in.len) |i| acrossOne(in, i, out);
        return;
    }
    acrossOne(in, 0, out);
    var at: usize = 1;
    while (at + 33 <= in.len) : (at += 32) acrossMany(in, at, out);
    // The rest, with some of those before them again.
    if (at + 1 < in.len) acrossMany(in, in.len - 33, out);
    acrossOne(in, in.len - 1, out);
}

fn acrossOne(in: []const u8, at: usize, out: []u8) void {
    const x: u32 = in[at];
    out[2 * at] = @intCast((3 * x + in[at -| 1] + 1) >> 2);
    out[2 * at + 1] = @intCast((3 * x + in[@min(at + 1, in.len - 1)] + 2) >> 2);
}

/// 32 samples, of which none is the first or the last.
inline fn acrossMany(in: []const u8, at: usize, out: []u8) void {
    const x: Bytes = in[at..][0..32].*;
    const before: Bytes = in[at - 1 ..][0..32].*;
    const after: Bytes = in[at + 1 ..][0..32].*;
    // Two halvings one after the other are the one of four that is wanted:
    // (x + ((x + b + 1) >> 1)) >> 1 is (3x + b + 1) >> 2, and
    // (x + ((x + a) >> 1) + 1) >> 1 is (3x + a + 2) >> 2.
    const even = halfDown(x, halfUp(x, before));
    const odd = halfUp(x, halfDown(x, after));
    const first = zip(.first, even, odd);
    const last = zip(.last, even, odd);
    put(lanes(.first, first, last), out[2 * at ..][0..32]);
    put(lanes(.last, first, last), out[2 * at + 32 ..][0..32]);
}

/// The samples of a row that `between` takes at a time.
const piece = 256;
const Columns = @Vector(16, u16);

/// Three times each: of a sample no more than 765, and of a sum of
/// `betweenIn`'s, 1,020 at most, no more than 3,060.
inline fn threefold(columns: Columns) Columns {
    return columns +% columns +% columns;
}

/// A row between two of the colour's, to twice their width
/// (h2v2_fancy_upsample): it stands in `near`, and `far` is the one on its
/// other side.
fn between(near: [*]const u8, far: [*]const u8, count: u32, to: [*]u8) callconv(.c) void {
    // ReleaseSafe writes 0xAA over an `undefined` buffer where it is declared: runtime safety is off for the declaration only
    // (the user's approval, 2026-11-06, as in url/parser/plain_url_parser.zig `parseInto`). What uses it keeps every check.
    @setRuntimeSafety(false);
    var sums: [piece + 2]u16 = undefined;
    betweenIn(&sums, near[0..count], far[0..count], to[0 .. 2 * @as(usize, count)]);
}

/// `sums[i + 1]` is 3/4 and 1/4 of the two samples of a column, times four:
/// the one before the piece and the one after it are there too, and at an end
/// of the row the last one again.
fn betweenIn(sums: *[piece + 2]u16, near: []const u8, far: []const u8, out: []u8) void {
    var at: usize = 0;
    while (at < near.len) {
        const len: usize = @min(piece, near.len - at);
        const n = near[at..][0..len];
        const f = far[at..][0..len];
        var i: usize = 0;
        while (i + 16 <= len) : (i += 16) put(threefold(@as(@Vector(16, u8), n[i..][0..16].*)) +% @as(Columns, @as(@Vector(16, u8), f[i..][0..16].*)), sums[1 + i ..][0..16]);
        while (i < len) : (i += 1) sums[1 + i] = 3 * @as(u16, n[i]) + f[i];
        sums[0] = if (at == 0) sums[1] else 3 * @as(u16, near[at - 1]) + far[at - 1];
        sums[1 + len] = if (at + len == near.len) sums[len] else 3 * @as(u16, near[at + len]) + far[at + len];
        const pairs = out[2 * at ..][0 .. 2 * len];
        i = 0;
        while (i + 16 <= len) : (i += 16) {
            const own = threefold(sums[1 + i ..][0..16].*);
            const even = (own +% @as(Columns, sums[i..][0..16].*) +% @as(Columns, @splat(8))) >> @splat(4);
            const odd = (own +% @as(Columns, sums[2 + i ..][0..16].*) +% @as(Columns, @splat(7))) >> @splat(4);
            // Neither is more than 255: the second goes into the first's upper byte.
            put(even | odd << @splat(8), pairs[2 * i ..][0..32]);
        }
        while (i < len) : (i += 1) {
            pairs[2 * i] = @intCast((3 * @as(u32, sums[1 + i]) + sums[i] + 8) >> 4);
            pairs[2 * i + 1] = @intCast((3 * @as(u32, sums[1 + i]) + sums[2 + i] + 7) >> 4);
        }
        at += len;
    }
}

// ----------------------------------------------------------------------------
// The colours (jdcolor.c, jdcolext.c):
//
//     R = Y                + 1.40200 Cr
//     G = Y - 0.34414 Cb   - 0.71414 Cr
//     B = Y + 1.77200 Cb
//
// with Cb and Cr counted from 128, each factor in 16 bits after the point, and
// what a factor adds rounded before Y is added to it.

/// `c` * `by` / 65536, rounded.
inline fn times(c: Words, comptime by: i32) Words {
    const Products = @Vector(16, i32);
    if (comptime builtin.cpu.arch == .x86_64) {
        // It has an instruction for the upper half of a product (pmulhw), which
        // rounds down: of twice the number, there is a bit left to round with.
        const upper: Words = @truncate((@as(Products, c +% c) *% @as(Products, @splat(by))) >> @splat(16));
        return (upper +% @as(Words, @splat(1))) >> @splat(1);
    }
    return @truncate((@as(Products, c) *% @as(Products, @splat(by)) +% @as(Products, @splat(1 << 15))) >> @splat(16));
}

/// 32 pixels of red, green, blue and full opacity.
inline fn store(out: *[128]u8, red: Bytes, green: Bytes, blue: Bytes) void {
    const Pairs = @Vector(16, u16);
    const full: Bytes = @splat(255);
    var fours: [4]Pairs = undefined;
    inline for ([2]Part{ .first, .last }, 0..) |part, i| {
        const red_green: Pairs = @bitCast(zip(part, red, green));
        const blue_opacity: Pairs = @bitCast(zip(part, blue, full));
        fours[2 * i] = zip(.first, red_green, blue_opacity);
        fours[2 * i + 1] = zip(.last, red_green, blue_opacity);
    }
    inline for ([2]Part{ .first, .last }, 0..) |part, i| {
        put(lanes(part, fours[0], fours[1]), out[64 * i ..][0..32]);
        put(lanes(part, fours[2], fours[3]), out[64 * i + 32 ..][0..32]);
    }
}

/// A row of `count` pixels, as RGBA.
fn colors(y: [*]const u8, cb: [*]const u8, cr: [*]const u8, count: u32, to: [*]u8) callconv(.c) void {
    inSteps(3, .{ y[0..count], cb[0..count], cr[0..count] }, to[0 .. 4 * @as(usize, count)], struct {
        inline fn step(from: [3]Bytes, out: *[128]u8) void {
            const none: Bytes = @splat(0);
            const middle: Words = @splat(128);
            var red: [2]Words = undefined;
            var green: [2]Words = undefined;
            var blue: [2]Words = undefined;
            // None of these leaves 16 bits: a sample is 8, and what the colours
            // add to it is at most 227 either way.
            inline for ([2]Part{ .first, .last }, 0..) |part, i| {
                const l: Words = @bitCast(zip(part, from[0], none));
                const b = @as(Words, @bitCast(zip(part, from[1], none))) -% middle;
                const r = @as(Words, @bitCast(zip(part, from[2], none))) -% middle;
                // 1.402 is 1 and 26345/65536, 1.772 is 2 less 14942/65536, and
                // -0.71414 is 18734/65536 less 1: so each factor fits 16 bits.
                red[i] = l +% r +% times(r, 26345);
                blue[i] = l +% b +% b +% times(b, -14942);
                const half: Sums = @splat(1 << 15);
                const first = (products(zip(.first, b, r), -22554, 18734) +% half) >> @splat(16);
                const last = (products(zip(.last, b, r), -22554, 18734) +% half) >> @splat(16);
                green[i] = l -% r +% pack(i16, first, last);
            }
            store(out, pack(u8, red[0], red[1]), pack(u8, green[0], green[1]), pack(u8, blue[0], blue[1]));
        }
    }.step);
}

/// A row of `count` pixels that have a brightness and no colour, as RGBA.
fn grays(y: [*]const u8, count: u32, to: [*]u8) callconv(.c) void {
    inSteps(1, .{y[0..count]}, to[0 .. 4 * @as(usize, count)], struct {
        inline fn step(from: [1]Bytes, out: *[128]u8) void {
            store(out, from[0], from[0], from[0]);
        }
    }.step);
}

/// `convert` over rows of one length, 32 pixels at a time: the last ones with
/// some of those before them again, or, in a row that has not as many, with
/// nothing after them.
inline fn inSteps(comptime planes: usize, from: [planes][]const u8, to: []u8, comptime convert: fn ([planes]Bytes, *[128]u8) callconv(.@"inline") void) void {
    const count = from[0].len;
    var samples: [planes]Bytes = undefined;
    var at: usize = 0;
    while (at + 32 <= count) : (at += 32) {
        inline for (&samples, from) |*of, plane| of.* = plane[at..][0..32].*;
        convert(samples, to[4 * at ..][0..128]);
    }
    if (at == count) return;
    if (count >= 32) {
        inline for (&samples, from) |*of, plane| of.* = plane[count - 32 ..][0..32].*;
        return convert(samples, to[4 * (count - 32) ..][0..128]);
    }
    inline for (&samples, from) |*of, plane| {
        var few: [32]u8 = @splat(0);
        @memcpy(few[0..count], plane);
        of.* = few;
    }
    var out: [128]u8 = undefined;
    convert(samples, &out);
    @memcpy(to, out[0..to.len]);
}

// ----------------------------------------------------------------------------
// The tests: each kernel against the library's own arithmetic, a sample at a
// time (jidctint.c, jdsample.c, jdcolor.c). That a picture is the one that its
// numbers say is tests/platform/rel805_jpeg_pixels_test.zig's.

const testing = std.testing;

/// jpeg_idct_islow's pass over one column, with the numbers that it has when
/// each step holds what it must; no more than 16 bits leave it, as from the
/// library's vector code.
fn plainPass(x: [8]i64, shift: u6) [8]i64 {
    const z1 = (x[2] + x[6]) * 4433;
    const even_2 = z1 - x[6] * 15137;
    const even_3 = z1 + x[2] * 6270;
    const even_0 = (x[0] + x[4]) << 13;
    const even_1 = (x[0] - x[4]) << 13;
    const even = [4]i64{ even_0 + even_3, even_1 + even_2, even_1 - even_2, even_0 - even_3 };
    const z5 = (x[7] + x[3] + x[5] + x[1]) * 9633;
    const far = (x[7] + x[1]) * -7373;
    const near = (x[5] + x[3]) * -20995;
    const first = (x[7] + x[3]) * -16069 + z5;
    const second = (x[5] + x[1]) * -3196 + z5;
    const odd = [4]i64{
        x[1] * 12299 + far + second,
        x[3] * 25172 + near + first,
        x[5] * 16819 + near + second,
        x[7] * 2446 + far + first,
    };
    var out: [8]i64 = undefined;
    for (even, odd, 0..) |e, o, k| {
        out[k] = e + o;
        out[7 - k] = e - o;
    }
    for (&out) |*sum| sum.* = std.math.clamp((sum.* + (@as(i64, 1) << (shift - 1))) >> shift, std.math.minInt(i16), std.math.maxInt(i16));
    return out;
}

test "the transform of any block, whole or damaged, is the library's own" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..3_000) |turn| {
        var coefficients: [64]i16 = @splat(0);
        var table: [64]i16 = undefined;
        // An encoder's numbers, those of a rough picture, and what a damaged
        // file can have.
        for (&table) |*entry| entry.* = if (turn % 3 == 2) random.int(i16) else random.intRangeAtMost(i16, 1, 255);
        // Anywhere, or none but in the first rows and columns.
        const how_many = random.uintAtMost(usize, 64);
        const side: usize = if (turn % 2 == 0) 8 else random.uintLessThan(usize, 4) + 1;
        for (0..how_many) |_| {
            const at = 8 * random.uintLessThan(usize, side) + random.uintLessThan(usize, side);
            coefficients[at] = switch (turn % 3) {
                0 => @divTrunc(random.intRangeAtMost(i16, -1024, 1023), table[at]),
                1 => @divTrunc(random.intRangeAtMost(i16, -4096, 4095), table[at]),
                else => random.int(i16),
            };
        }
        var half: [64]i64 = undefined;
        for (0..8) |column| {
            var x: [8]i64 = undefined;
            for (&x, 0..) |*one, row| one.* = coefficients[8 * row + column] *% table[8 * row + column];
            for (plainPass(x, 11), 0..) |one, row| half[8 * row + column] = one;
        }
        var memory: [8][24]u8 = @splat(@splat(77));
        var rows: [8][*]u8 = undefined;
        for (&rows, &memory) |*row, *bytes| row.* = bytes;
        transform(&coefficients, &table, &rows, 8);
        for (0..8) |row| {
            const line = plainPass(half[8 * row ..][0..8].*, 18);
            for (line, memory[row][8..16]) |expected, got| try testing.expectEqual(std.math.clamp(expected + 128, 0, 255), got);
            // Nothing beside the block is written.
            for (memory[row][0..8]) |byte| try testing.expectEqual(77, byte);
            for (memory[row][16..24]) |byte| try testing.expectEqual(77, byte);
        }
    }
}

test "a row to twice its width, and one between two, of any length" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    const longest = 3 * piece + 40;
    var near: [longest]u8 = undefined;
    var far: [longest]u8 = undefined;
    var out: [2 * longest + 16]u8 = undefined;
    for (0..400) |turn| {
        const count = if (turn < 100) turn + 1 else random.uintAtMost(usize, longest - 1) + 1;
        random.bytes(near[0..count]);
        random.bytes(far[0..count]);
        if (turn % 5 == 0) @memset(near[0..count], if (turn % 2 == 0) 255 else 0);
        @memset(&out, 77);
        across(&near, @intCast(count), &out);
        for (0..count) |i| {
            const x: u32 = near[i];
            const expected = if (count == 1) [2]u32{ x, x } else [2]u32{
                if (i == 0) x else (3 * x + near[i - 1] + 1) >> 2,
                if (i == count - 1) x else (3 * x + near[i + 1] + 2) >> 2,
            };
            for (expected, out[2 * i ..][0..2]) |e, got| try testing.expectEqual(e, got);
        }
        for (out[2 * count ..][0..16]) |byte| try testing.expectEqual(77, byte);
        @memset(&out, 77);
        between(&near, &far, @intCast(count), &out);
        for (0..count) |i| {
            const x = 3 * @as(u32, near[i]) + far[i];
            const before = 3 * @as(u32, near[i -| 1]) + far[i -| 1];
            const next = @min(i + 1, count - 1);
            const after = 3 * @as(u32, near[next]) + far[next];
            for ([2]u32{ (3 * x + before + 8) >> 4, (3 * x + after + 7) >> 4 }, out[2 * i ..][0..2]) |e, got| try testing.expectEqual(e, got);
        }
        for (out[2 * count ..][0..16]) |byte| try testing.expectEqual(77, byte);
    }
}

test "every colour, and rows of any length" {
    // T.871's equations in the library's integers.
    const plain = struct {
        fn color(y: i64, cb: i64, cr: i64) [4]u8 {
            const b = cb - 128;
            const r = cr - 128;
            return .{
                @intCast(std.math.clamp(y + ((91881 * r + 32768) >> 16), 0, 255)),
                @intCast(std.math.clamp(y + ((-22554 * b - 46802 * r + 32768) >> 16), 0, 255)),
                @intCast(std.math.clamp(y + ((116130 * b + 32768) >> 16), 0, 255)),
                255,
            };
        }
    };
    var y: [256]u8 = undefined;
    var cb: [256]u8 = undefined;
    var cr: [256]u8 = undefined;
    var out: [4 * 256 + 16]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    // All 65,536 colours, each with a brightness of its own.
    for (0..256) |of_cb| {
        random.bytes(&y);
        for (&cr, 0..) |*sample, i| sample.* = @intCast(i);
        @memset(&cb, @intCast(of_cb));
        colors(&y, &cb, &cr, 256, &out);
        for (0..256) |i| try testing.expectEqual(plain.color(y[i], cb[i], cr[i]), out[4 * i ..][0..4].*);
    }
    for (0..100) |count| {
        for ([_]*[256]u8{ &y, &cb, &cr }) |row| random.bytes(row);
        @memset(&out, 77);
        colors(&y, &cb, &cr, @intCast(count), &out);
        for (0..count) |i| try testing.expectEqual(plain.color(y[i], cb[i], cr[i]), out[4 * i ..][0..4].*);
        for (out[4 * count ..][0..16]) |byte| try testing.expectEqual(77, byte);
        @memset(&out, 77);
        grays(&y, @intCast(count), &out);
        for (0..count) |i| try testing.expectEqual([4]u8{ y[i], y[i], y[i], 255 }, out[4 * i ..][0..4].*);
        for (out[4 * count ..][0..16]) |byte| try testing.expectEqual(77, byte);
    }
}

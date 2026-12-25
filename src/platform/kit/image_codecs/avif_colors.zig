//! The planes of a decoded AV1 picture as RGBA, 8 bits a sample, straight alpha
//! (GitHub #171).
//!
//! The arithmetic is libyuv's, which Chrome converts an AVIF with (libyuv at
//! 1e2e3a35, BSD-3-Clause: source/row_common.cc's YuvPixel, YuvPixel10 and
//! YPixel, source/scale_common.cc's ScaleRowUp2_Linear and ScaleRowUp2_Bilinear,
//! source/convert_argb.cc's I420ToARGBMatrixBilinear), written anew with
//! vectors: 6 bits of fraction, a chroma sample shared by two or four pixels
//! weighed 9:3:3:1 between its neighbours. So a canvas reads the numbers that it
//! reads in Chrome, and not one off by the last bit. Matrices that libyuv has no
//! constants for go through floats, as CrabbyAvif's do
//! (src/reformat/rgb_impl.rs).
//!
//! What a matrix and a range are: ISO/IEC 23091-2 (ITU-T H.273). The primaries
//! and the transfer curve are not applied, as no decoder here applies a profile
//! (decision 19).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");

const Allocator = std.mem.Allocator;

pub const Plane = struct {
    data: [*]const u8,
    /// In bytes.
    stride: usize,

    fn row(self: Plane, comptime Sample: type, y: usize, len: usize) []const Sample {
        const start: [*]const Sample = @ptrCast(@alignCast(self.data + y * self.stride));
        return start[0..len];
    }
};

pub const Planes = struct {
    width: u32,
    height: u32,
    /// 8, or 10 or 12 in 16-bit words.
    depth: u8,
    luma: Plane,
    /// Cb and Cr; none for a picture in grey.
    chroma: ?[2]Plane,
    /// The colour planes are half as wide, half as high.
    shift_x: u1,
    shift_y: u1,
    alpha: ?Plane = null,
    /// ISO/IEC 23091-2's number of the matrix, and of the primaries.
    matrix: u16,
    primaries: u16,
    full_range: bool,
    alpha_full_range: bool = true,
    /// The colours were multiplied with the opacity.
    premultiplied: bool = false,
};

/// libyuv's constants for a matrix and a range (MAKEYUVCONSTANTS): what a step
/// of a sample gives, in 1/64.
const Fixed = struct {
    /// Luma, of 16 bits, over 2^16, and what is added to it: half a step to
    /// round, and in the limited range the 16 steps that are black.
    luma: u16,
    bias: i16,
    blue: i16,
    green: [2]i16,
    red: i16,

    fn of(matrix: Known, full_range: bool) Fixed {
        return if (full_range) switch (matrix) {
            .bt601 => .{ .luma = 16320, .bias = 32, .blue = 113, .green = .{ 22, 46 }, .red = 90 },
            .bt709 => .{ .luma = 16320, .bias = 32, .blue = 119, .green = .{ 12, 30 }, .red = 101 },
            .bt2020 => .{ .luma = 16320, .bias = 32, .blue = 120, .green = .{ 11, 37 }, .red = 94 },
        } else switch (matrix) {
            // Blue is 2.02 to 2.14, and libyuv has 2: a signed byte holds no more.
            .bt601 => .{ .luma = 18997, .bias = -1160, .blue = 128, .green = .{ 25, 52 }, .red = 102 },
            .bt709 => .{ .luma = 18997, .bias = -1160, .blue = 128, .green = .{ 14, 34 }, .red = 115 },
            .bt2020 => .{ .luma = 19003, .bias = -1160, .blue = 128, .green = .{ 12, 42 }, .red = 107 },
        };
    }
};

const Known = enum { bt601, bt709, bt2020 };

/// A matrix by the shares of red and blue in luma, or one of the few that are
/// none.
const Float = union(enum) {
    shares: struct { red: f32, blue: f32 },
    identity,
    ycgco,
};

const Way = union(enum) {
    fixed: Fixed,
    float: Float,
    /// Green, blue and red as they are.
    copy,
};

fn wayOf(planes: *const Planes) error{Unsupported}!Way {
    const known: Known = switch (planes.matrix) {
        0 => {
            if (planes.chroma != null) {
                if (planes.shift_x != 0 or planes.shift_y != 0) return error.Unsupported;
                return if (planes.depth == 8 and planes.full_range) .copy else .{ .float = .identity };
            }
            return .{ .fixed = .of(.bt601, planes.full_range) };
        },
        1 => .bt709,
        4 => return .{ .float = .{ .shares = .{ .red = 0.30, .blue = 0.11 } } },
        7 => return .{ .float = .{ .shares = .{ .red = 0.212, .blue = 0.087 } } },
        8 => return if (planes.full_range) .{ .float = .ycgco } else error.Unsupported,
        9 => .bt2020,
        // Luma from the primaries (H.273 8.3's equations).
        12 => switch (planes.primaries) {
            1, 2 => .bt709,
            5, 6 => .bt601,
            9 => .bt2020,
            4 => return .{ .float = .{ .shares = .{ .red = 0.299, .blue = 0.1146 } } },
            7 => return .{ .float = .{ .shares = .{ .red = 0.212, .blue = 0.087 } } },
            8 => return .{ .float = .{ .shares = .{ .red = 0.2536, .blue = 0.06808 } } },
            10 => return .{ .float = .{ .shares = .{ .red = 0, .blue = 0 } } },
            11 => return .{ .float = .{ .shares = .{ .red = 0.2095, .blue = 0.0689 } } },
            12 => return .{ .float = .{ .shares = .{ .red = 0.229, .blue = 0.0793 } } },
            22 => return .{ .float = .{ .shares = .{ .red = 0.2318, .blue = 0.096 } } },
            else => return .{ .float = .{ .shares = .{ .red = 0.2126, .blue = 0.0722 } } },
        },
        // Constant luminance, ICtCp and the two that make YCgCo exact are not
        // read, by the browsers neither.
        3, 10, 11, 13, 14, 16, 17 => return error.Unsupported,
        // 5 and 6, and 2: nobody said.
        else => .bt601,
    };
    return .{ .fixed = .of(known, planes.full_range) };
}

/// Gives the picture's rows as RGBA, any of them.
pub const Rows = struct {
    planes: Planes,
    way: Way,
    /// A row of Cb and one of Cr with a sample for each pixel; and where samples
    /// are made 8 bits wide first, the rows that those come from.
    scratch: []align(16) u8,

    const pads = 8;

    pub fn init(allocator: Allocator, planes: Planes) error{ OutOfMemory, Unsupported }!Rows {
        const way = try wayOf(&planes);
        const each = rowBytes(planes.width);
        return .{ .planes = planes, .way = way, .scratch = try allocator.alignedAlloc(u8, .@"16", each * pads) };
    }

    pub fn deinit(self: *const Rows, allocator: Allocator) void {
        allocator.free(self.scratch);
    }

    fn rowBytes(width: u32) usize {
        return std.mem.alignForward(usize, @as(usize, width) * 2, 16);
    }

    fn pad(self: *const Rows, comptime Sample: type, index: usize) []Sample {
        const each = rowBytes(self.planes.width);
        const row: []align(16) u8 = @alignCast(self.scratch[index * each ..][0..each]);
        return std.mem.bytesAsSlice(Sample, row)[0..self.planes.width];
    }

    /// Row `y`, onto `width` pixels of 4 bytes.
    pub fn read(self: *const Rows, y: u32, out: []u8) void {
        invariant.assert(out.len == @as(usize, self.planes.width) * 4, @src());
        const planes = &self.planes;
        switch (self.way) {
            .fixed => |*fixed| switch (taken(planes)) {
                inline 8, 10, 12 => |depth| self.fixedRow(depth, fixed, y, out),
                else => invariant.fail(@src(), "taken gives 8, 10 or 12"),
            },
            .copy => {
                const width = planes.width;
                const green = planes.luma.row(u8, y, width);
                const blue = planes.chroma.?[0].row(u8, y, width);
                const red = planes.chroma.?[1].row(u8, y, width);
                for (0..width) |x| out[x * 4 ..][0..4].* = .{ red[x], green[x], blue[x], 255 };
            },
            .float => |float| self.floatRow(float, y, out),
        }
        if (planes.alpha != null) self.alphaRow(y, out);
    }

    /// The bits of the samples that a function of libyuv's takes: it has one for 10
    /// bits with colours, and one for 12 where four pixels share a colour. All
    /// else is cut to 8 first, before anything is made of it.
    fn taken(planes: *const Planes) u8 {
        if (planes.chroma == null) return 8;
        return if (planes.depth == 10 or (planes.depth == 12 and planes.shift_y == 1)) planes.depth else 8;
    }

    /// `Sample`s of a plane's row, which are the plane's own, or cut to 8 bits
    /// into `into`.
    fn samples(self: *const Rows, comptime Sample: type, plane: Plane, y: usize, len: usize, into: []u8) []const Sample {
        if (Sample == u16 or self.planes.depth == 8) return plane.row(Sample, y, len);
        const wide = plane.row(u16, y, len);
        const cut: u4 = @intCast(self.planes.depth - 8);
        for (into[0..len], wide) |*to, from| to.* = @truncate(@min(from >> cut, 255));
        return into[0..len];
    }

    fn fixedRow(self: *const Rows, comptime depth: u8, fixed: *const Fixed, y: u32, out: []u8) void {
        const Sample = SampleOf(depth);
        const planes = &self.planes;
        const width = planes.width;
        const luma = self.samples(Sample, planes.luma, y, width, self.pad(u8, 2));
        const chroma = planes.chroma orelse return convertRow(depth, 1, fixed, .{luma}, out);
        var full: [2][]const Sample = undefined;
        for (&full, chroma, 0..) |*to, plane, i| {
            const own = y >> planes.shift_y;
            const near = self.samples(Sample, plane, own, (width + planes.shift_x) >> planes.shift_x, self.pad(u8, 3 + i));
            if (planes.shift_x == 0) {
                to.* = near;
                continue;
            }
            const into = self.pad(Sample, i);
            to.* = into;
            // Of 12 bits a colour is each of its pixels' as it is.
            if (depth == 12) {
                for (into, 0..) |*sample, x| sample.* = near[x / 2];
                continue;
            }
            // The other row that has a part in this one is the one above for an
            // even row and the one below for an odd one, except at the edges.
            const far: ?usize = if (planes.shift_y == 0)
                null
            else if (y % 2 == 0)
                (if (y == 0) null else own - 1)
            else
                (if (y + 1 == planes.height) null else own + 1);
            widen(Sample, near, if (far) |row| self.samples(Sample, plane, row, near.len, self.pad(u8, 5 + i)) else null, into);
        }
        convertRow(depth, 3, fixed, .{ luma, full[0], full[1] }, out);
    }

    fn alphaRow(self: *const Rows, y: u32, out: []u8) void {
        const planes = &self.planes;
        const width = planes.width;
        const plane = planes.alpha.?;
        if (planes.depth == 8) {
            for (plane.row(u8, y, width), 0..) |alpha, x| out[x * 4 + 3] = if (planes.alpha_full_range) alpha else @intCast(toFullRange(8, alpha));
        } else {
            const cut: u4 = @intCast(planes.depth - 8);
            const most: u16 = (@as(u16, 1) << @intCast(planes.depth)) - 1;
            const rounded = planes.chroma == null or self.way != .fixed or taken(planes) == 12;
            for (plane.row(u16, y, width), 0..) |sample, x| {
                const alpha = if (planes.alpha_full_range) sample else toFullRange(planes.depth, sample);
                // Which function of libyuv or of CrabbyAvif's has it decides.
                out[x * 4 + 3] = if (rounded)
                    @intFromFloat(@min(255, 0.5 + @as(f32, @floatFromInt(alpha)) / @as(f32, @floatFromInt(most)) * 255))
                else
                    @truncate(@min(alpha >> cut, 255));
            }
        }
        if (!planes.premultiplied) return;
        // ARGBUnattenuate: by 1 over the opacity in 8 bits of fraction, the last of
        // which are cut.
        for (0..width) |x| {
            const pixel = out[x * 4 ..][0..4];
            const over: u32 = switch (pixel[3]) {
                0 => 0,
                1 => 0xffff,
                255 => 0x100,
                else => |alpha| @divTrunc(0x10000, @as(u32, alpha)),
            };
            for (pixel[0..3]) |*sample| sample.* = @intCast(@min(255, (@as(u32, sample.*) * 0x101 * over) >> 16));
        }
    }

    fn floatRow(self: *const Rows, float: Float, y: u32, out: []u8) void {
        if (self.planes.depth == 8) self.floatRowOf(u8, float, y, out) else self.floatRowOf(u16, float, y, out);
    }

    fn floatRowOf(self: *const Rows, comptime Sample: type, float: Float, y: u32, out: []u8) void {
        const planes = &self.planes;
        const step: f32 = @floatFromInt(@as(u32, 1) << @intCast(planes.depth - 8));
        const most: f32 = @floatFromInt((@as(u32, 1) << @intCast(planes.depth)) - 1);
        const black: f32 = if (planes.full_range) 0 else 16 * step;
        const range: f32 = if (planes.full_range) most else 219 * step;
        const middle: f32 = 128 * step;
        const chroma_range: f32 = if (planes.full_range) most else 224 * step;
        const luma = planes.luma.row(Sample, y, planes.width);
        for (0..planes.width) |x| {
            const pixel = out[x * 4 ..][0..4];
            const light = (@as(f32, @floatFromInt(luma[x])) - black) / range;
            var rgb: [3]f32 = @splat(light);
            if (planes.chroma) |chroma| {
                const cb = self.floatChroma(Sample, chroma[0], x, y);
                const cr = self.floatChroma(Sample, chroma[1], x, y);
                rgb = switch (float) {
                    .identity => .{ (cr - black) / range, light, (cb - black) / range },
                    .ycgco => ycgco: {
                        const green = (cb - middle) / chroma_range;
                        const orange = (cr - middle) / chroma_range;
                        break :ycgco .{ light - green + orange, light + green, light - green - orange };
                    },
                    .shares => |share| shares: {
                        const blue = (cb - middle) / chroma_range;
                        const red = (cr - middle) / chroma_range;
                        const rest = 1 - share.red - share.blue;
                        break :shares .{
                            light + (2 * (1 - share.red)) * red,
                            light - (2 * ((share.red * (1 - share.red) * red) + (share.blue * (1 - share.blue) * blue))) / rest,
                            light + (2 * (1 - share.blue)) * blue,
                        };
                    },
                };
            }
            for (pixel[0..3], rgb) |*to, value| to.* = @intFromFloat(0.5 + std.math.clamp(value, 0, 1) * 255);
            pixel[3] = 255;
        }
    }

    /// A chroma sample at a pixel, weighed between its neighbours.
    fn floatChroma(self: *const Rows, comptime Sample: type, plane: Plane, x: usize, y: usize) f32 {
        const planes = &self.planes;
        const columns = (planes.width + planes.shift_x) >> planes.shift_x;
        const at = x >> planes.shift_x;
        const row = y >> planes.shift_y;
        const near = plane.row(Sample, row, columns);
        if (planes.shift_x == 0) return @floatFromInt(near[at]);
        const beside = other(x, planes.width, at);
        const far = plane.row(Sample, if (planes.shift_y == 0) row else other(y, planes.height, row), columns);
        const four: [4]f32 = .{ @floatFromInt(near[at]), @floatFromInt(near[beside]), @floatFromInt(far[at]), @floatFromInt(far[beside]) };
        return four[0] * (9.0 / 16.0) + four[1] * (3.0 / 16.0) + four[2] * (3.0 / 16.0) + four[3] * (1.0 / 16.0);
    }

    /// The neighbour of the chroma sample `at` that is nearer to pixel `of`.
    fn other(of: usize, len: usize, at: usize) usize {
        if (of == 0 or (of + 1 == len and of % 2 != 0)) return at;
        return if (of % 2 != 0) at + 1 else at - 1;
    }
};

fn toFullRange(depth: u8, sample: u16) u16 {
    const step = @as(i32, 1) << @intCast(depth - 8);
    const most = (@as(i32, 1) << @intCast(depth)) - 1;
    const range = 219 * step;
    return @intCast(std.math.clamp(@divTrunc((@as(i32, sample) - 16 * step) * most + @divTrunc(range, 2), range), 0, most));
}

const lanes = 16;

/// LLVM's names for x86's instructions, which it does not find in what stands
/// here in their place for every other target.
const x86 = struct {
    const named = builtin.cpu.arch == .x86_64 and builtin.zig_backend == .stage2_llvm;
    extern fn @"llvm.x86.sse2.pmulhu.w"(@Vector(8, u16), @Vector(8, u16)) @Vector(8, u16);
    extern fn @"llvm.x86.sse2.packuswb.128"(@Vector(8, i16), @Vector(8, i16)) @Vector(16, u8);
};

/// A row of half the width as one of the whole: each pixel has 3 parts of its own
/// sample and 1 of the next, and with `far` 3 parts of that and 1 of `far`'s.
fn widen(comptime Sample: type, near: []const Sample, far: ?[]const Sample, out: []Sample) void {
    if (far) |row| widenRows(Sample, 2, .{ near, row }, out) else widenRows(Sample, 1, .{near}, out);
}

fn widenRows(comptime Sample: type, comptime count: usize, rows: [count][]const Sample, out: []Sample) void {
    const last = rows[0].len - 1;
    out[0] = edge(rows[0][0], if (count == 2) rows[1][0] else null);
    const pairs = (out.len - 1) / 2;
    var x: usize = 0;
    while (x + lanes <= pairs) : (x += lanes) out[1 + 2 * x ..][0 .. 2 * lanes].* = between(Sample, count, lanes, rows, x);
    if (x < pairs and pairs >= lanes) {
        // The last ones, with some of those before them again.
        x = pairs - lanes;
        out[1 + 2 * x ..][0 .. 2 * lanes].* = between(Sample, count, lanes, rows, x);
    } else while (x < pairs) : (x += 1) out[1 + 2 * x ..][0..2].* = between(Sample, count, 1, rows, x);
    // A width that is odd ends in the middle of a pair, which this undoes.
    out[out.len - 1] = edge(rows[0][last], if (count == 2) rows[1][last] else null);
}

/// The two pixels between each of `n` samples, from `x` on, and the next one.
inline fn between(comptime Sample: type, comptime count: usize, comptime n: usize, rows: [count][]const Sample, x: usize) [2 * n]Sample {
    const Words = @Vector(n, u16);
    var left: Words = undefined;
    var right: Words = undefined;
    inline for (rows, 0..) |row, i| {
        const a: Words = @as(@Vector(n, Sample), row[x..][0..n].*);
        const b: Words = @as(@Vector(n, Sample), row[x + 1 ..][0..n].*);
        const three: Words = @splat(3);
        // Of 10 bits 16 times a sample is no more than 16 bits hold.
        left = if (i == 0) a *% three +% b else left *% three +% (a *% three +% b);
        right = if (i == 0) b *% three +% a else right *% three +% (b *% three +% a);
    }
    const shift = 2 * count;
    const half: Words = @splat(1 << (shift - 1));
    return std.simd.interlace(.{ @as(@Vector(n, Sample), @truncate((left +% half) >> @splat(shift))), @as(@Vector(n, Sample), @truncate((right +% half) >> @splat(shift))) });
}

fn edge(near: anytype, far: ?@TypeOf(near)) @TypeOf(near) {
    return if (far) |sample| @intCast((@as(u32, near) * 3 + sample + 2) >> 2) else near;
}

fn SampleOf(comptime depth: u8) type {
    return if (depth == 8) u8 else u16;
}

/// One row of luma, and Cb and Cr with a sample a pixel for a picture that is not
/// in grey, as opaque RGBA.
fn convertRow(comptime depth: u8, comptime planes: usize, fixed: *const Fixed, rows: [planes][]const SampleOf(depth), out: []u8) void {
    const many: Convert(depth, lanes) = .of(fixed);
    const count = rows[0].len;
    var x: usize = 0;
    while (x + lanes <= count) : (x += lanes) many.at(planes, rows, x, out);
    // The last ones, with some of those before them again.
    if (x < count and count >= lanes) return many.at(planes, rows, count - lanes, out);
    const one: Convert(depth, 1) = .of(fixed);
    while (x < count) : (x += 1) one.at(planes, rows, x, out);
}

/// `n` pixels at once.
fn Convert(comptime depth: u8, comptime n: usize) type {
    return struct {
        const Self = @This();
        const Samples = @Vector(n, SampleOf(depth));
        const Signed = @Vector(n, i16);
        const Long = @Vector(n, u32);
        const Pairs = @Vector(n, u16);

        luma: Pairs,
        bias: Signed,
        blue: Signed,
        green: [2]Signed,
        red: Signed,

        fn of(fixed: *const Fixed) Self {
            return .{
                .luma = @splat(fixed.luma),
                .bias = @splat(fixed.bias),
                .blue = @splat(fixed.blue),
                .green = .{ @splat(fixed.green[0]), @splat(fixed.green[1]) },
                .red = @splat(fixed.red),
            };
        }

        inline fn at(self: *const Self, comptime planes: usize, rows: [planes][]const SampleOf(depth), x: usize, out: []u8) void {
            var samples: [planes]Samples = undefined;
            inline for (&samples, rows) |*some, row| some.* = row[x..][0..n].*;
            out[x * 4 ..][0 .. n * 4].* = self.pixels(planes, samples);
        }

        inline fn pixels(self: *const Self, comptime planes: usize, samples: [planes]Samples) [n * 4]u8 {
            // As 16 bits, the highest ones again in the lowest.
            const wide: Pairs = samples[0];
            const filled: Pairs = if (depth == 8) @bitCast(std.simd.interlace(.{ samples[0], samples[0] })) else wide << @splat(16 - depth) | wide >> @splat(2 * depth - 16);
            const light = @as(Signed, @bitCast(upper(filled, self.luma))) +% self.bias;
            if (planes == 1) return woven(narrow(light), narrow(light), narrow(light));
            const u = centred(samples[1]);
            const v = centred(samples[2]);
            return woven(
                narrow(light +| v *% self.red),
                narrow(light -| (u *% self.green[0] +% v *% self.green[1])),
                narrow(light +| u *% self.blue),
            );
        }

        /// A chroma sample of 8 bits, around zero.
        inline fn centred(sample: Samples) Signed {
            const byte: Pairs = if (depth == 8) sample else @min(sample >> @splat(depth - 8), @as(Pairs, @splat(255)));
            return @as(Signed, @bitCast(byte)) -% @as(Signed, @splat(128));
        }

        /// The upper halves of the products.
        inline fn upper(a: Pairs, b: Pairs) Pairs {
            if (x86.named and n == lanes) return std.simd.join(
                x86.@"llvm.x86.sse2.pmulhu.w"(std.simd.extract(a, 0, n / 2), std.simd.extract(b, 0, n / 2)),
                x86.@"llvm.x86.sse2.pmulhu.w"(std.simd.extract(a, n / 2, n / 2), std.simd.extract(b, n / 2, n / 2)),
            );
            return @truncate((@as(Long, a) *% @as(Long, b)) >> @splat(16));
        }

        inline fn narrow(value: Signed) @Vector(n, u8) {
            const whole = value >> @splat(6);
            if (x86.named and n == lanes) return x86.@"llvm.x86.sse2.packuswb.128"(std.simd.extract(whole, 0, n / 2), std.simd.extract(whole, n / 2, n / 2));
            return @min(@max(whole, @as(Signed, @splat(0))), @as(Signed, @splat(255)));
        }

        /// By twos and not by four, which LLVM would do byte by byte, as it does two
        /// for x86 where one of them is the same everywhere.
        inline fn woven(red: @Vector(n, u8), green: @Vector(n, u8), blue: @Vector(n, u8)) [n * 4]u8 {
            const red_green: Pairs = @bitCast(std.simd.interlace(.{ red, green }));
            const blue_opaque: Pairs = if (x86.named)
                @as(Pairs, blue) | @as(Pairs, @splat(0xff00))
            else
                @bitCast(std.simd.interlace(.{ blue, @as(@Vector(n, u8), @splat(255)) }));
            return @as(@Vector(4 * n, u8), @bitCast(std.simd.interlace(.{ red_green, blue_opaque })));
        }
    };
}

const testing = std.testing;

test "a chroma row is weighed as libyuv weighs it, at every width" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    inline for (.{ u8, u16 }) |Sample| {
        var near: [70]Sample = undefined;
        var far: [70]Sample = undefined;
        for (1..140) |width| {
            const half = (width + 1) / 2;
            for (near[0..half], far[0..half]) |*a, *b| {
                a.* = random.int(if (Sample == u8) u8 else u10);
                b.* = random.int(if (Sample == u8) u8 else u10);
            }
            var one: [140]Sample = undefined;
            var two: [140]Sample = undefined;
            widen(Sample, near[0..half], null, one[0..width]);
            widen(Sample, near[0..half], far[0..half], two[0..width]);
            for (0..width) |x| {
                // Pixel x stands at (x - 0.5) / 2 between the samples.
                const own = x / 2;
                const next = if (x == 0 or (x + 1 == width and x % 2 == 1)) own else if (x % 2 == 1) own + 1 else own - 1;
                const n: [2]u32 = .{ near[own], near[next] };
                const f: [2]u32 = .{ far[own], far[next] };
                // ScaleRowUp2's ends have only one neighbour, with its own rounding.
                const ends = x == 0 or x + 1 == width;
                const linear = if (ends) n[0] else (n[0] * 3 + n[1] + 2) >> 2;
                const bilinear = if (ends) (n[0] * 3 + f[0] + 2) >> 2 else (n[0] * 9 + n[1] * 3 + f[0] * 3 + f[1] + 8) >> 4;
                try testing.expectEqual(linear, one[x]);
                try testing.expectEqual(bilinear, two[x]);
            }
        }
    }
}

test "a pixel of each matrix and range is the one that its equations give, within the fixed point's step" {
    const shares = [_]struct { Known, f32, f32 }{ .{ .bt601, 0.299, 0.114 }, .{ .bt709, 0.2126, 0.0722 }, .{ .bt2020, 0.2627, 0.0593 } };
    var luma: [32]u8 = undefined;
    var blue: [32]u8 = undefined;
    var red: [32]u8 = undefined;
    var out: [128]u8 = undefined;
    for (shares) |of| for ([_]bool{ false, true }) |full| {
        const fixed: Fixed = .of(of[0], full);
        var at: u32 = 0;
        while (at < 1 << 15) : (at += 32) {
            for (0..32) |i| {
                const value = at + @as(u32, @intCast(i));
                luma[i] = @intCast((value & 31) * 8 + 4);
                blue[i] = @intCast(((value >> 5) & 31) * 4 + 66);
                red[i] = @intCast((value >> 10) * 4 + 66);
            }
            convertRow(8, 3, &fixed, .{ &luma, &blue, &red }, &out);
            for (0..32) |i| {
                const black: f32 = if (full) 0 else 16;
                const light = (@as(f32, @floatFromInt(luma[i])) - black) / @as(f32, if (full) 255 else 219);
                const cb = (@as(f32, @floatFromInt(blue[i])) - 128) / @as(f32, if (full) 255 else 224);
                const cr = (@as(f32, @floatFromInt(red[i])) - 128) / @as(f32, if (full) 255 else 224);
                const rest = 1 - of[1] - of[2];
                const want = [3]f32{
                    light + 2 * (1 - of[1]) * cr,
                    light - (2 * (of[1] * (1 - of[1]) * cr + of[2] * (1 - of[2]) * cb)) / rest,
                    light + 2 * (1 - of[2]) * cb,
                };
                for (want, out[i * 4 ..][0..3], 0..) |value, sample, channel| {
                    const byte = std.math.clamp(value * 255, 0, 255);
                    // Blue in the limited range is 2 where it should be up to 2.14.
                    const allowed: f32 = if (channel == 2 and !full) 10 else 2;
                    try testing.expect(@abs(byte - @as(f32, @floatFromInt(sample))) <= allowed);
                }
                try testing.expectEqual(255, out[i * 4 + 3]);
            }
        }
    };
}

test "one pixel alone and sixteen at once are the same, 8 bits, 10 and 12" {
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    inline for (.{ 8, 10, 12 }) |depth| for ([_]Known{ .bt601, .bt709, .bt2020 }) |matrix| for ([_]bool{ false, true }) |full| {
        const fixed: Fixed = .of(matrix, full);
        for (0..200) |_| {
            var planes: [3][16]SampleOf(depth) = undefined;
            for (&planes) |*plane| for (plane) |*sample| {
                sample.* = random.int(@Int(.unsigned, depth));
            };
            const all = Convert(depth, 16).of(&fixed).pixels(3, .{ planes[0], planes[1], planes[2] });
            for (0..16) |i| {
                const one = Convert(depth, 1).of(&fixed).pixels(3, .{ planes[0][i..][0..1].*, planes[1][i..][0..1].*, planes[2][i..][0..1].* });
                try testing.expectEqualSlices(u8, &one, all[i * 4 ..][0..4]);
            }
        }
    };
}

//! The pictures that nearly every JPEG is, read in one go: of brightness alone
//! or with two colours, 8 bits to a sample, Huffman coded (ITU-T T.81, F.2.2)
//! in one scan, a colour's sample for one, two or four of the picture's pixels.
//! libjpeg-turbo has read the header (jpeg.c), and does every other picture.
//!
//! IT SAYS NO RATHER THAN GUESS. Where the numbers of a file are not as an
//! encoder writes them - a code that is none, a block with too many numbers, a
//! marker where none belongs, an end that is not where the last block ends -
//! `decode` answers false, and the library begins again and says what the
//! picture is and how much of it came. So the pixels, the rows and the answer
//! of a damaged file are the library's; the test below holds the two together.
//!
//! WHERE THE TIME GOES. The library asks for one unit of blocks at a time
//! through four functions, clears all their numbers and looks at each code and
//! each number behind it alone, with every check that C needs: a quarter of its
//! instructions here. This reads a number and its code with one look (`Codes`),
//! from bytes that hold nothing but them (`Bits.more` takes out the zeros behind
//! each 0xFF, and stops at a marker), and clears what a block had.

const std = @import("std");
const hot = @import("invariant").hot;
const Allocator = std.mem.Allocator;

/// What a scan needs of the header: `struct crane_jpeg_plan` (image_codecs.h).
pub const Plan = extern struct {
    /// The file from the scan's first byte on.
    data: [*]const u8,
    length: usize,
    width: u32,
    height: u32,
    /// So many units, and then a marker; 0 for none.
    restart_interval: u32,
    /// 1, or 3.
    components: u32,
    /// Samples of brightness for one of a colour: 1 x 1, 2 x 1 or 2 x 2.
    across: u32,
    down: u32,
    parts: [3]Part,
    kernels: *const Kernels,

    const Part = extern struct {
        /// How much each number of a block counts, by rows.
        table: *const [64]u16,
        dc: Huffman,
        ac: Huffman,
    };

    /// How many codes there are of each length (from the second on), and what each says.
    const Huffman = extern struct { lengths: *const [17]u8, symbols: *const [256]u8 };
};

/// `struct crane_jpeg_kernels` (jpeg_kernels.h).
pub const Kernels = extern struct {
    transform: *const fn (*const [64]i16, *const [64]i16, *const [8][*]u8, u32) callconv(.c) void,
    across: *const fn ([*]const u8, u32, [*]u8) callconv(.c) void,
    between: *const fn ([*]const u8, [*]const u8, u32, [*]u8) callconv(.c) void,
    colors: *const fn ([*]const u8, [*]const u8, [*]const u8, u32, [*]u8) callconv(.c) void,
    grays: *const fn ([*]const u8, u32, [*]u8) callconv(.c) void,
};

/// The places of a block's numbers in the order that a file has them (figure A.6).
const places = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

// ----------------------------------------------------------------------------
// The codes.

/// A code's symbol says how many bits follow it with a number, and an AC one's
/// how many zeros come before that. All of it is one `Entry` where it has no
/// more than `look` bits together.
const Codes = struct {
    /// By the next `look` bits.
    entries: [1 << look]Entry,
    /// For the longer ones (F.2.2.3): the last code of each length, and what makes one a place in `symbols`; no code has 17 bits.
    last: [17]i32,
    offset: [17]i32,
    symbols: *const [256]u8,

    const look = 10;

    const Entry = packed struct(u32) {
        /// Of the code, and of its number where that is here too. 0: a longer code, or none.
        bits: u6,
        /// The number is not here: it is so many more bits.
        more: bool,
        _: bool = false,
        /// Zeros before it.
        zeros: u8,
        /// The number, or with `more` how many bits it has.
        value: i16,
    };

    /// More zeros than a block has: the rest of it.
    const the_rest = 128;

    /// jpeg_make_d_derived_tbl's checks: false for what is no table of codes.
    fn init(self: *Codes, from: Plan.Huffman, comptime is_dc: bool) bool {
        self.symbols = from.symbols;
        @memset(&self.entries, .{ .bits = 0, .more = false, .zeros = 0, .value = 0 });
        var code: u32 = 0;
        var at: u32 = 0;
        for (1..17) |length| {
            const count = from.lengths[length];
            self.offset[length] = @as(i32, @intCast(at)) - @as(i32, @intCast(code));
            // No code has ones alone.
            if (at + count > 256 or code + count >= @as(u32, 1) << @intCast(length)) return false;
            for (from.symbols[at..][0..count]) |symbol| {
                if (is_dc and symbol > 15) return false;
                if (length <= look) self.enter(code, @intCast(length), symbol, is_dc);
                code += 1;
            }
            at += count;
            self.last[length] = if (count > 0) @as(i32, @intCast(code)) - 1 else -1;
            code <<= 1;
        }
        return true;
    }

    /// One code of no more than `look` bits, and all that can follow it there.
    fn enter(self: *Codes, code: u32, length: u5, symbol: u8, is_dc: bool) void {
        const size: u5 = @intCast(symbol & 15);
        const zeros = zerosOf(symbol, is_dc);
        const rest: u5 = look - length;
        const all = self.entries[code << rest ..][0 .. @as(usize, 1) << rest];
        for (all, 0..) |*entry, next| entry.* = if (size > rest)
            .{ .bits = length, .more = true, .zeros = zeros, .value = size }
        else
            .{ .bits = length + size, .more = false, .zeros = zeros, .value = extended(@as(u64, next) << @as(u6, 63 - @as(u6, rest)) << 1, size) };
    }

    /// How long the code is that the bits begin with, and its symbol: of one longer than `look`. Null where there is none (the library warns, and goes on with a
    /// zero).
    noinline fn long(self: *const Codes, bits: u64) ?struct { u5, u8 } {
        for (look + 1..17) |length| {
            const code: i32 = @intCast(bits >> @intCast(64 - length));
            if (code > self.last[length]) continue;
            const place = code + self.offset[length];
            if (place < 0 or place > 255) return null;
            return .{ @intCast(length), self.symbols[@intCast(place)] };
        }
        return null;
    }

    fn zerosOf(symbol: u8, is_dc: bool) u8 {
        if (is_dc) return 0;
        return if (symbol & 15 == 0 and symbol != 0xf0) the_rest else symbol >> 4;
    }
};

/// The number in the first `size` bits, 15 at most (F.2.2.1, EXTEND): one that begins with a 0 is negative.
fn extended(bits: u64, size: u5) callconv(hot) i16 {
    const own: u32 = @truncate(bits >> 1 >> @as(u6, 63 - @as(u6, size)));
    const least = (@as(u32, 1) << size) -% 1;
    const is_negative = (@as(u32, @truncate(bits >> 63)) ^ 1) *% 0xffff_ffff;
    return @bitCast(@as(u16, @truncate(own -% (least & is_negative))));
}

// ----------------------------------------------------------------------------
// The bits.

/// No more bytes than this are looked at for one unit: six blocks of 64 numbers, each with a code of 16 bits and 15 of its own, and two loads.
const most_of_a_unit = 6 * 64 * 31 / 8 + 16;

const Bits = struct {
    data: []const u8,
    /// Where the bytes are that have not come into `window`.
    at: usize = 0,
    /// A marker is there, and after `filled` zeros stand in the window.
    has_ended: bool = false,
    window: *[window_size]u8,
    filled: usize = 0,
    /// The next byte of `window` that is not in `buffer`, whose upper `count` bits are the next ones.
    next: usize = 0,
    buffer: u64 = 0,
    count: u32 = 0,

    /// It is filled up to here, or by less than a chunk more, behind which there is room for the zeros: all that a unit past the end reads.
    const full = 1 << 13;
    const chunk = 16;
    const window_size = full + chunk + most_of_a_unit;

    /// Has a whole unit of bits at hand, or all there are before a marker. False where the data ends without one, or where the last unit had more than there were.
    fn ready(self: *Bits) callconv(hot) bool {
        if (self.has_ended) return self.read() <= self.filled * 8;
        return self.filled - self.next >= most_of_a_unit or self.more();
    }

    /// How many bits of the window were taken.
    fn read(self: *const Bits) callconv(hot) usize {
        return self.next * 8 - self.count;
    }

    /// Fills the window with the data's bytes: a 0xFF of them has a zero behind it (B.1.1.5), which goes, or it begins a marker.
    noinline fn more(self: *Bits) bool {
        // (The bytes whose bits are still in the buffer stay before the next one: `read` counts them.)
        const start = self.next -| 8;
        const left = self.filled - start;
        std.mem.copyForwards(u8, self.window[0..left], self.window[start..self.filled]);
        self.next -= start;
        var to = left;
        var from = self.at;
        const all_set: @Vector(chunk, u8) = @splat(0xff);
        while (to < full) {
            if (from + chunk <= self.data.len) {
                const bytes: @Vector(chunk, u8) = self.data[from..][0..chunk].*;
                self.window[to..][0..chunk].* = bytes;
                if (@reduce(.Max, bytes) != 0xff) {
                    from += chunk;
                    to += chunk;
                    continue;
                }
                const first = std.simd.firstTrue(bytes == all_set).?;
                from += first;
                to += first;
            }
            if (from + 1 >= self.data.len) return false;
            const byte = self.data[from];
            if (byte == 0xff and self.data[from + 1] != 0) {
                self.has_ended = true;
                @memset(self.window[to..][0..most_of_a_unit], 0);
                break;
            }
            self.window[to] = byte;
            to += 1;
            from += if (byte == 0xff) 2 else 1;
        }
        self.at = from;
        self.filled = to;
        return true;
    }

    /// 56 bits and more.
    fn refill(self: *Bits) callconv(hot) void {
        const eight = std.mem.readInt(u64, self.window[self.next..][0..8], .big);
        self.buffer |= eight >> @as(u6, @truncate(self.count));
        self.next += (63 - self.count) >> 3;
        self.count |= 56;
    }

    fn skip(self: *Bits, bits: u6) callconv(hot) void {
        self.buffer <<= bits;
        self.count -%= bits;
    }

    /// The next symbol and its number: no more than 31 bits, which there are.
    fn number(self: *Bits, codes: *const Codes, comptime is_dc: bool) callconv(hot) ?struct { u8, i16 } {
        const entry = codes.entries[self.buffer >> (64 - Codes.look)];
        if (entry.bits != 0 and !entry.more) {
            self.skip(entry.bits);
            return .{ entry.zeros, entry.value };
        }
        if (entry.bits != 0) {
            self.skip(entry.bits);
            const size: u5 = @intCast(entry.value);
            const value = extended(self.buffer, size);
            self.skip(size);
            return .{ entry.zeros, value };
        }
        const length, const symbol = codes.long(self.buffer) orelse return null;
        self.skip(length);
        const size: u5 = @intCast(symbol & 15);
        const value = extended(self.buffer, size);
        self.skip(size);
        return .{ Codes.zerosOf(symbol, is_dc), value };
    }

    /// Whether what was read ends in the last byte before the marker. If so, the marker's own byte, behind which the next bits begin.
    fn end(self: *Bits) ?u8 {
        // The marker has to come into view; where it does not, a window's bytes are left.
        if (!self.has_ended and !(self.more() and self.has_ended)) return null;
        if (self.read() > self.filled * 8 or self.read() + 8 <= self.filled * 8) return null;
        const marker = self.data[self.at + 1];
        self.at += 2;
        self.has_ended = false;
        self.next = 0;
        self.filled = 0;
        self.buffer = 0;
        self.count = 0;
        return marker;
    }
};

// ----------------------------------------------------------------------------
// The picture.

/// One component's samples: two rows of units by turns, so that a colour's row has the one after it and the one before it at hand.
const Plane = struct {
    /// Blocks of a unit.
    across: u32,
    down: u32,
    stride: usize,
    samples: []u8,
    /// The rows of each row of blocks, of both rows of units.
    rows: [4][8][*]u8,
    table: [64]i16,
    dc: *const Codes,
    ac: *const Codes,
    last: i32,

    fn row(self: *const Plane, y: usize) []const u8 {
        return self.samples[(y & (2 * 8 * self.down - 1)) * self.stride ..][0..self.stride];
    }
};

/// All that a decode holds besides the picture.
const Work = struct {
    planes: [3]Plane,
    dc: [3]Codes,
    ac: [3]Codes,
    window: [Bits.window_size]u8,
};

/// The picture's pixels, RGBA8: every one of them, or false.
pub fn decode(allocator: Allocator, plan: *const Plan, pixels: []u8) Allocator.Error!bool {
    const work = try allocator.create(Work);
    defer allocator.destroy(work);
    const planes = work.planes[0..plan.components];
    const units_across = (plan.width + 8 * plan.across - 1) / (8 * plan.across);
    const units_down = (plan.height + 8 * plan.down - 1) / (8 * plan.down);
    const color_width = (plan.width + plan.across - 1) / plan.across;

    var room: usize = 0;
    for (planes, 0..) |*plane, i| {
        const part = &plan.parts[i];
        // Both colours mostly have the same codes.
        const has_own = i != 2 or !std.meta.eql(part.dc, plan.parts[1].dc) or !std.meta.eql(part.ac, plan.parts[1].ac);
        const codes = if (has_own) i else 1;
        if (has_own and (!work.dc[i].init(part.dc, true) or !work.ac[i].init(part.ac, false))) return false;
        plane.dc = &work.dc[codes];
        plane.ac = &work.ac[codes];
        for (&plane.table, part.table) |*to, from| to.* = @bitCast(from);
        plane.across = if (i == 0) plan.across else 1;
        plane.down = if (i == 0) plan.down else 1;
        plane.stride = @as(usize, units_across) * plane.across * 8;
        plane.last = 0;
        room += plane.stride * plane.down * 16;
    }
    const wide = @as(usize, 2) * color_width;
    const samples = try allocator.alloc(u8, room + 2 * wide);
    defer allocator.free(samples);
    var given: usize = 0;
    for (planes) |*plane| {
        plane.samples = samples[given..][0 .. plane.stride * plane.down * 16];
        given += plane.samples.len;
        for (plane.rows[0 .. 2 * plane.down], 0..) |*eight, i| for (eight, 0..) |*row, y| {
            row.* = plane.samples[(8 * i + y) * plane.stride ..].ptr;
        };
    }
    var picture: Picture = .{ .plan = plan, .planes = planes, .color_width = color_width, .widened = .{ samples[given..][0..wide], samples[given + wide ..][0..wide] }, .pixels = pixels };

    var bits: Bits = .{ .data = plan.data[0..plan.length], .window = &work.window };
    var numbers: [64]i16 align(32) = @splat(0);
    var until_restart = plan.restart_interval;
    var restarts: u8 = 0;
    for (0..units_down) |unit_row| {
        for (0..units_across) |unit| {
            if (plan.restart_interval != 0) {
                if (until_restart == 0) {
                    if (bits.end() != 0xd0 + (restarts & 7)) return false;
                    restarts +%= 1;
                    until_restart = plan.restart_interval;
                    for (planes) |*plane| plane.last = 0;
                }
                until_restart -= 1;
            }
            if (!bits.ready()) return false;
            var own = bits;
            for (planes) |*plane| {
                for (0..plane.down) |y| {
                    const rows = &plane.rows[(unit_row & 1) * plane.down + y];
                    for (0..plane.across) |x| {
                        if (!block(&own, plane, plan.kernels, &numbers, rows, @intCast((unit * plane.across + x) * 8))) return false;
                    }
                }
            }
            bits = own;
        }
        picture.put(unit_row, unit_row + 1 == units_down);
    }
    // The end of the picture, and nothing between (jpeg_finish_decompress warns of what is).
    return bits.end() == 0xd9;
}

/// One block's samples in `rows` from `column` on. `numbers` are 0 before and after.
fn block(bits: *Bits, plane: *Plane, kernels: *const Kernels, numbers: *align(32) [64]i16, rows: *const [8][*]u8, column: u32) callconv(hot) bool {
    if (bits.count < 32) bits.refill();
    _, const difference = bits.number(plane.dc, true) orelse return false;
    // A damaged file's sum may leave its 32 bits, and the block has the lower 16.
    plane.last +%= difference;
    const first: i16 = @truncate(plane.last);
    var k: usize = 1;
    while (k < 64) {
        if (bits.count < 32) bits.refill();
        const zeros, const value = bits.number(plane.ac, false) orelse return false;
        k += zeros;
        if (k > 63) {
            if (zeros != Codes.the_rest) return false;
            if (k == 1 + Codes.the_rest) {
                flat(first *% plane.table[0], rows, column);
                return true;
            }
            break;
        }
        numbers[places[k]] = value;
        k += 1;
    }
    numbers[0] = first;
    kernels.transform(numbers, &plane.table, rows, column);
    numbers.* = @splat(0);
    return true;
}

/// A block of one brightness, which a sky and most of a picture's colour is: what the transform's two passes come to for it (jpeg_kernels.zig `transform`).
fn flat(first: i16, rows: *const [8][*]u8, column: u32) callconv(hot) void {
    const sample: u8 = @intCast(std.math.clamp(((@as(i32, first) + 4) >> 3) + 128, 0, 255));
    for (rows) |row| row[column..][0..8].* = @bitCast(@as(u64, sample) * 0x0101_0101_0101_0101);
}

const Picture = struct {
    plan: *const Plan,
    planes: []const Plane,
    color_width: u32,
    /// A row of each colour as wide as the picture.
    widened: [2][]u8,
    pixels: []u8,

    /// The rows that can be made once this row of units is there. A colour with one row for two of the picture's needs the next one for its last.
    fn put(self: *Picture, unit_row: usize, is_last: bool) void {
        const plan = self.plan;
        const width: usize = plan.width;
        const high = 8 * plan.down;
        const wait: usize = if (plan.down == 2) 1 else 0;
        const first = unit_row * high -| wait;
        const end = if (is_last) plan.height else (unit_row + 1) * high - wait;
        for (first..end) |y| {
            const luma = self.planes[0].row(y)[0..width];
            const to = self.pixels[y * width * 4 ..][0 .. width * 4];
            if (self.planes.len == 1) {
                plan.kernels.grays(luma.ptr, plan.width, to.ptr);
                continue;
            }
            var colors: [2][*]const u8 = undefined;
            for (&colors, self.planes[1..3], self.widened) |*color, *plane, widened| {
                const near = plane.row(y / plan.down);
                if (plan.across == 1) {
                    color.* = near.ptr;
                    continue;
                }
                if (plan.down == 1) {
                    plan.kernels.across(near.ptr, self.color_width, widened.ptr);
                } else {
                    const last = (plan.height + 1) / 2 - 1;
                    const far = if (y & 1 == 0) y / 2 -| 1 else @min(y / 2 + 1, last);
                    plan.kernels.between(near.ptr, plane.row(far).ptr, self.color_width, widened.ptr);
                }
                color.* = widened.ptr;
            }
            plan.kernels.colors(luma.ptr, colors[0], colors[1], plan.width, to.ptr);
        }
    }
};

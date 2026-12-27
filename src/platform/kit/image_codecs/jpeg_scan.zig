//! The pictures that nearly every JPEG is, read in one go: of brightness alone
//! or with two colours, 8 bits to a sample, Huffman coded, in one scan (ITU-T
//! T.81, F.2.2) or in many (G), a colour's sample for one, two or four of the
//! picture's pixels. libjpeg-turbo has read the header (jpeg.c), and does every
//! other picture.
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
    /// The picture is in many scans, each with more of its numbers (T.81, G), and this is of the first: how many components it is of, and which; from which number to
    /// which; down to which bit those before it went, and it goes.
    is_progressive: u32,
    scan_components: u32,
    scan_parts: [3]u32,
    scan_first: u32,
    scan_last: u32,
    scan_high: u32,
    scan_low: u32,
    parts: [3]Part,
    /// By the numbers that a scan has for them. Of a picture in one scan those are there that it needs.
    dc: [4]Huffman,
    ac: [4]Huffman,
    kernels: *const Kernels,

    const Part = extern struct {
        /// How much each number of a block counts, by rows.
        table: *const [64]u16,
        /// What the file calls the component.
        id: u32,
        /// Its codes' numbers in the first scan.
        dc: u32,
        ac: u32,
    };

    /// How many codes there are of each length (from the second on), and what each says. Null: nothing was said of them yet.
    const Huffman = extern struct { lengths: ?*const [17]u8, symbols: ?*const [256]u8 };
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

    /// More zeros than a block has: the rest of it. In a picture of many scans, and more by r than that: so are the next blocks, 2^r of them and as many as r more
    /// bits say, this one among them (G.1.2.2).
    const the_rest = 128;

    const Kind = enum { dc, ac, ac_of_many };

    /// jpeg_make_d_derived_tbl's checks: false for what is no table of codes.
    fn init(self: *Codes, from: *const Plan.Huffman, comptime kind: Kind) bool {
        const lengths = from.lengths orelse return false;
        const symbols = from.symbols orelse return false;
        self.symbols = symbols;
        @memset(&self.entries, .{ .bits = 0, .more = false, .zeros = 0, .value = 0 });
        var code: u32 = 0;
        var at: u32 = 0;
        for (1..17) |length| {
            const count = lengths[length];
            self.offset[length] = @as(i32, @intCast(at)) - @as(i32, @intCast(code));
            // No code has ones alone.
            if (at + count > 256 or code + count >= @as(u32, 1) << @intCast(length)) return false;
            for (symbols[at..][0..count]) |symbol| {
                if (kind == .dc and symbol > 15) return false;
                if (length <= look) self.enter(code, @intCast(length), symbol, kind);
                code += 1;
            }
            at += count;
            self.last[length] = if (count > 0) @as(i32, @intCast(code)) - 1 else -1;
            code <<= 1;
        }
        return true;
    }

    /// One code of no more than `look` bits, and all that can follow it there.
    fn enter(self: *Codes, code: u32, length: u5, symbol: u8, kind: Kind) void {
        const size: u5 = @intCast(symbol & 15);
        const zeros = zerosOf(symbol, kind);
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

    fn zerosOf(symbol: u8, kind: Kind) u8 {
        if (kind == .dc) return 0;
        if (symbol & 15 != 0 or symbol == 0xf0) return symbol >> 4;
        return if (kind == .ac) the_rest else the_rest + (symbol >> 4);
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

    /// The next `n` bits, 32 at most, which there are.
    fn take(self: *Bits, n: u6) callconv(hot) u32 {
        const own: u32 = @intCast(self.buffer >> 1 >> (63 - n));
        self.skip(n);
        return own;
    }

    /// The next symbol and its number: no more than 31 bits, which there are.
    fn number(self: *Bits, codes: *const Codes, comptime kind: Codes.Kind) callconv(hot) ?struct { u8, i16 } {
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
        return .{ Codes.zerosOf(symbol, kind), value };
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
    numbers: [64]i16 align(32),
    window: [Bits.window_size]u8,
};

/// The picture's pixels, RGBA8: every one of them, or false.
pub fn decode(allocator: Allocator, plan: *const Plan, pixels: []u8) Allocator.Error!bool {
    const work = try allocator.create(Work);
    defer allocator.destroy(work);
    work.numbers = @splat(0);
    const planes = work.planes[0..plan.components];
    const units: [2]u32 = .{ (plan.width + 8 * plan.across - 1) / (8 * plan.across), (plan.height + 8 * plan.down - 1) / (8 * plan.down) };
    const color_width = (plan.width + plan.across - 1) / plan.across;

    var room: usize = 0;
    for (planes, 0..) |*plane, i| {
        for (&plane.table, plan.parts[i].table) |*to, from| to.* = @bitCast(from);
        plane.across = if (i == 0) plan.across else 1;
        plane.down = if (i == 0) plan.down else 1;
        plane.stride = @as(usize, units[0]) * plane.across * 8;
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
    var picture: Picture = .{ .plan = plan, .planes = planes, .units = units, .color_width = color_width, .widened = .{ samples[given..][0..wide], samples[given + wide ..][0..wide] }, .pixels = pixels };
    return if (plan.is_progressive != 0) decodeMany(allocator, work, &picture) else decodeOne(work, &picture);
}

/// Restart markers (T.81, E.2.4): after how many units the next one is, and which.
const Restarts = struct {
    interval: u32,
    left: u32,
    next: u8 = 0,

    fn init(interval: u32) Restarts {
        return .{ .interval = interval, .left = interval };
    }

    /// Before a unit. Null: the marker that has to be here is not; true: it was.
    fn unit(self: *Restarts, bits: *Bits) ?bool {
        if (self.interval == 0) return false;
        if (self.left != 0) {
            self.left -= 1;
            return false;
        }
        if (bits.end() != 0xd0 + (self.next & 7)) return null;
        self.next +%= 1;
        self.left = self.interval - 1;
        return true;
    }
};

/// A picture in one scan: its rows are made as the units come.
fn decodeOne(work: *Work, picture: *Picture) bool {
    const plan = picture.plan;
    const planes = picture.planes;
    for (planes, plan.parts[0..planes.len], 0..) |*plane, *part, i| {
        // Both colours mostly have the same codes.
        const has_own = i != 2 or part.dc != plan.parts[1].dc or part.ac != plan.parts[1].ac;
        const codes = if (has_own) i else 1;
        if (has_own and (!work.dc[i].init(&plan.dc[part.dc], .dc) or !work.ac[i].init(&plan.ac[part.ac], .ac))) return false;
        plane.dc = &work.dc[codes];
        plane.ac = &work.ac[codes];
    }
    var bits: Bits = .{ .data = plan.data[0..plan.length], .window = &work.window };
    var restarts: Restarts = .init(plan.restart_interval);
    for (0..picture.units[1]) |unit_row| {
        for (0..picture.units[0]) |unit| {
            if (restarts.unit(&bits) orelse return false) for (planes) |*plane| {
                plane.last = 0;
            };
            if (!bits.ready()) return false;
            var own = bits;
            for (planes) |*plane| {
                for (0..plane.down) |y| {
                    const rows = &plane.rows[(unit_row & 1) * plane.down + y];
                    for (0..plane.across) |x| {
                        if (!block(&own, plane, plan.kernels, &work.numbers, rows, @intCast((unit * plane.across + x) * 8))) return false;
                    }
                }
            }
            bits = own;
        }
        picture.put(unit_row);
    }
    // The end of the picture, and nothing between (jpeg_finish_decompress warns of what is).
    return bits.end() == 0xd9;
}

/// One block's samples in `rows` from `column` on. `numbers` are 0 before and after.
fn block(bits: *Bits, plane: *Plane, kernels: *const Kernels, numbers: *align(32) [64]i16, rows: *const [8][*]u8, column: u32) callconv(hot) bool {
    if (bits.count < 32) bits.refill();
    _, const difference = bits.number(plane.dc, .dc) orelse return false;
    // A damaged file's sum may leave its 32 bits, and the block has the lower 16.
    plane.last +%= difference;
    const first: i16 = @truncate(plane.last);
    var k: usize = 1;
    while (k < 64) {
        if (bits.count < 32) bits.refill();
        const zeros, const value = bits.number(plane.ac, .ac) orelse return false;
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

// ----------------------------------------------------------------------------
// Many scans (T.81, G): the numbers of all blocks are there at once, and each
// scan has some of them, or one more bit of some. jdphuff.c goes through them
// one by one; here every block also says in 64 bits which of its numbers are
// something (`Stored.set`), so that a scan with one bit more goes from one of
// those to the next, and over what is nothing in one step.

/// The numbers of one component.
const Stored = struct {
    /// Blocks in a row, those of whole units; and how many of them, and of the rows, are the component's own: a scan of it alone has no others.
    stride: usize,
    own: [2]usize,
    /// By rows, as the transform wants them.
    numbers: [][64]i16,
    /// Bit k: number k, in a file's order, is something. The first one's is never set.
    set: []u64,
    /// Down to which bit each number is known. -1: nothing is.
    known: [64]i8,

    /// Bits `from` to `to` of `set`, both of them too.
    fn between(from: u32, to: u32) callconv(hot) u64 {
        return (@as(u64, std.math.maxInt(u64)) >> @intCast(63 - to)) & (@as(u64, std.math.maxInt(u64)) << @intCast(from));
    }
};

/// What a scan says before its data (B.2.3).
const Scan = struct {
    /// Which components, by their places.
    parts: []const u8,
    first: u32,
    last: u32,
    /// Down to which bit the scans before it went, and it goes.
    high: u4,
    low: u4,
};

/// A picture in many scans.
fn decodeMany(allocator: Allocator, work: *Work, picture: *Picture) Allocator.Error!bool {
    const plan = picture.plan;
    const planes = picture.planes;
    var blocks: usize = 0;
    for (planes) |*plane| blocks += @as(usize, picture.units[0]) * plane.across * picture.units[1] * plane.down;
    // (Nothing is written into them before they are cleared, as the allocator's `alloc` would.)
    const numbers = @as([*][64]i16, @ptrCast(@alignCast(allocator.rawAlloc(blocks * 128, .@"32", @returnAddress()) orelse return error.OutOfMemory)))[0..blocks];
    defer allocator.rawFree(std.mem.sliceAsBytes(numbers), .@"32", @returnAddress());
    @memset(std.mem.sliceAsBytes(numbers), 0);
    const set = try allocator.alloc(u64, blocks);
    defer allocator.free(set);
    @memset(set, 0);
    var parts: [3]Stored = undefined;
    var given: usize = 0;
    for (parts[0..planes.len], planes) |*part, *plane| {
        const stride = @as(usize, picture.units[0]) * plane.across;
        const count = stride * picture.units[1] * plane.down;
        // Of a colour, half as many samples and as many blocks as those need.
        const width = if (plane == &planes[0]) plan.width else picture.color_width;
        const height = if (plane == &planes[0]) plan.height else (plan.height + plan.down - 1) / plan.down;
        part.* = .{ .stride = stride, .own = .{ (width + 7) / 8, (height + 7) / 8 }, .numbers = numbers[given..][0..count], .set = set[given..][0..count], .known = @splat(-1) };
        given += count;
    }

    var header: Header = .{ .plan = plan, .data = plan.data[0..plan.length], .restart_interval = plan.restart_interval, .dc = plan.dc, .ac = plan.ac };
    for (&header.selectors, plan.parts) |*own, part| own.* = .{ part.dc, part.ac };
    var scan = header.first();
    var bits: Bits = .{ .data = header.data, .window = &work.window };
    // The library gives up at the hundredth (jpeg.c `progress`).
    for (0..99) |_| {
        if (!isNext(&scan, parts[0..planes.len])) return false;
        const is_done = if (scan.first != 0)
            scanNumbers(work, &header, &bits, &scan, &parts[scan.parts[0]])
        else
            scanFirsts(work, &header, &bits, &scan, picture, parts[0..planes.len]);
        if (!is_done) return false;
        // Between two scans there may be other codes for the next.
        const marker = bits.end() orelse return false;
        if (marker == 0xd9) break;
        scan = header.next(marker, &bits.at) orelse return false;
    } else return false;
    // Where some of it never came the library makes up for that (jdcoefct.c, "block smoothing").
    for (parts[0..planes.len]) |*part| for (part.known) |bit| if (bit != 0) return false;

    for (0..picture.units[1]) |unit_row| {
        for (planes, parts[0..planes.len]) |*plane, *part| for (0..plane.down) |y| {
            const rows = &plane.rows[(unit_row & 1) * plane.down + y];
            const from = (unit_row * plane.down + y) * part.stride;
            for (part.numbers[from..][0..part.stride], part.set[from..][0..part.stride], 0..) |*own, others, x| {
                if (others == 0) flat(own[0] *% plane.table[0], rows, @intCast(x * 8)) else plan.kernels.transform(own, &plane.table, rows, @intCast(x * 8));
            }
        };
        picture.put(unit_row);
    }
    return true;
}

/// Whether the scan goes on where those before it ended (start_pass_phuff_decoder, which only warns, or gives up).
fn isNext(scan: *const Scan, parts: []Stored) bool {
    if (scan.first > scan.last or scan.last > 63 or scan.low > 13) return false;
    if (scan.first == 0 and scan.last != 0) return false;
    if (scan.first != 0 and scan.parts.len != 1) return false;
    if (scan.high != 0 and scan.low != scan.high - 1) return false;
    for (scan.parts) |place| {
        const known = &parts[place].known;
        if (scan.first != 0 and known[0] < 0) return false;
        for (known[scan.first .. scan.last + 1]) |*bit| {
            if (@max(bit.*, 0) != scan.high) return false;
            // (One that says again what is known.)
            if (bit.* >= 0 and scan.high == 0) return false;
            bit.* = scan.low;
        }
    }
    return true;
}

/// The first numbers of blocks: of some components together in units, or of one, in rows of its own (G.1.2.1).
fn scanFirsts(work: *Work, header: *const Header, bits: *Bits, scan: *const Scan, picture: *const Picture, parts: []Stored) bool {
    const is_new = scan.high == 0;
    if (is_new) for (scan.parts) |place| {
        if (!work.dc[place].init(&header.dc[header.selectors[place][0]], .dc)) return false;
    };
    var last: [3]i32 = @splat(0);
    var restarts: Restarts = .init(header.restart_interval);
    const alone = if (scan.parts.len == 1) &parts[scan.parts[0]] else null;
    const across = if (alone) |part| part.own[0] else picture.units[0];
    const down = if (alone) |part| part.own[1] else picture.units[1];
    for (0..down) |unit_row| for (0..across) |unit| {
        if (restarts.unit(bits) orelse return false) last = @splat(0);
        if (!bits.ready()) return false;
        for (scan.parts) |place| {
            const part = &parts[place];
            const plane = &picture.planes[place];
            const wide: usize = if (alone == null) plane.across else 1;
            const high: usize = if (alone == null) plane.down else 1;
            for (0..high) |y| for (part.numbers[(unit_row * high + y) * part.stride + unit * wide ..][0..wide]) |*own| {
                if (bits.count < 32) bits.refill();
                if (is_new) {
                    _, const difference = bits.number(&work.dc[place], .dc) orelse return false;
                    last[place] += difference;
                    // (More than any picture has; the library counts on, or gives up.)
                    if (@abs(last[place]) > 1 << 20) return false;
                    own[0] = @truncate(last[place] << scan.low);
                } else if (bits.take(1) != 0) own[0] |= @as(i16, 1) << scan.low;
            };
        }
    };
    return true;
}

/// Other numbers of one component's blocks, from `scan.first` to `scan.last`: new ones (G.1.2.2), or one more bit of those that are there and new ones of one bit (G.1.2.3).
fn scanNumbers(work: *Work, header: *const Header, from: *Bits, scan: *const Scan, part: *Stored) bool {
    const codes = &work.ac[0];
    if (!codes.init(&header.ac[header.selectors[scan.parts[0]][1]], .ac_of_many)) return false;
    var restarts: Restarts = .init(header.restart_interval);
    // So many more blocks have nothing new.
    var run: u32 = 0;
    for (0..part.own[1]) |y| {
        const numbers = part.numbers[y * part.stride ..][0..part.own[0]];
        const set = part.set[y * part.stride ..][0..part.own[0]];
        for (numbers, set) |*own, *some| {
            if (restarts.unit(from) orelse return false) run = 0;
            if (!from.ready()) return false;
            var bits = from.*;
            const is_good = if (scan.high == 0) newNumbers(&bits, codes, scan, &run, own, some) else betterNumbers(&bits, codes, scan, &run, own, some);
            if (!is_good) return false;
            from.* = bits;
        }
    }
    return true;
}

/// How many blocks have nothing more, this one among them: `zeros` said so (`Codes.the_rest`).
fn runOf(bits: *Bits, zeros: u8) callconv(hot) u32 {
    const size: u6 = @intCast(zeros - Codes.the_rest);
    if (bits.count < 32) bits.refill();
    return (@as(u32, 1) << @intCast(size)) + bits.take(size);
}

fn newNumbers(bits: *Bits, codes: *const Codes, scan: *const Scan, run: *u32, own: *[64]i16, some: *u64) callconv(hot) bool {
    if (run.* != 0) {
        run.* -= 1;
        return true;
    }
    var k = scan.first;
    var set = some.*;
    while (k <= scan.last) {
        if (bits.count < 32) bits.refill();
        const zeros, const value = bits.number(codes, .ac_of_many) orelse return false;
        if (zeros >= Codes.the_rest) {
            run.* = runOf(bits, zeros) - 1;
            break;
        }
        k += zeros;
        if (k > scan.last) return false;
        const shifted = @as(i32, value) << scan.low;
        // (Sixteen zeros are said with a number that is none.)
        if (value != 0) {
            own[places[k]] = std.math.cast(i16, shifted) orelse return false;
            set |= @as(u64, 1) << @intCast(k);
        }
        k += 1;
    }
    some.* = set;
    return true;
}

fn betterNumbers(bits: *Bits, codes: *const Codes, scan: *const Scan, run: *u32, own: *[64]i16, some: *u64) callconv(hot) bool {
    const bit = @as(i16, 1) << scan.low;
    var k = scan.first;
    const set = some.*;
    var added: u64 = 0;
    if (run.* == 0) while (k <= scan.last) {
        if (bits.count < 32) bits.refill();
        const zeros, const value = bits.number(codes, .ac_of_many) orelse return false;
        if (zeros >= Codes.the_rest) {
            run.* = runOf(bits, zeros);
            break;
        }
        // A new number is one bit, whose sign is the whole of what it says.
        if (value < -1 or value > 1) return false;
        // Where it goes: behind so many that are nothing. Those that are something on the way have a bit each.
        var free = ~set & Stored.between(k, scan.last);
        for (0..zeros) |_| free &= free -% 1;
        const to: u32 = if (free != 0) @ctz(free) else scan.last + 1;
        if (to > k) correct(bits, own, set & Stored.between(k, to - 1), bit);
        k = to + 1;
        if (value == 0) continue;
        if (free == 0) return false;
        own[places[to]] = value * bit;
        added |= @as(u64, 1) << @intCast(to);
    };
    if (run.* != 0) {
        if (k <= scan.last) correct(bits, own, set & Stored.between(k, scan.last), bit);
        run.* -= 1;
    }
    some.* = set | added;
    return true;
}

/// One bit for each of the numbers in `which`, the first one's first: whether it has `bit` too, away from 0.
fn correct(bits: *Bits, own: *[64]i16, which: u64, bit: i16) callconv(hot) void {
    var left = which;
    while (left != 0) {
        bits.refill();
        // (Of 56 bits that there are.)
        const count = @min(@popCount(left), 32);
        var says: u32 = bits.take(@intCast(count)) << @intCast(32 - count);
        for (0..count) |_| {
            if (says >> 31 != 0) {
                const number = &own[places[@ctz(left)]];
                // (Not one that has it: a scan again, which the library lets be.)
                if (number.* & bit == 0) number.* +%= if (number.* >= 0) bit else -bit;
            }
            says <<= 1;
            left &= left - 1;
        }
    }
}

/// What stands between scans, and what each is of.
const Header = struct {
    plan: *const Plan,
    data: []const u8,
    restart_interval: u32,
    dc: [4]Plan.Huffman,
    ac: [4]Plan.Huffman,
    /// Which codes each component has: DC, AC.
    selectors: [3][2]u32 = undefined,
    /// Codes that came between scans.
    lengths: [8][17]u8 = undefined,
    symbols: [8][256]u8 = undefined,
    scan_parts: [3]u8 = undefined,

    fn first(self: *Header) Scan {
        const plan = self.plan;
        for (self.scan_parts[0..plan.scan_components], plan.scan_parts[0..plan.scan_components]) |*to, from| to.* = @intCast(from);
        return .{ .parts = self.scan_parts[0..plan.scan_components], .first = plan.scan_first, .last = plan.scan_last, .high = @intCast(plan.scan_high), .low = @intCast(plan.scan_low) };
    }

    /// The next scan, whose data begins at `at` then: `marker` stands before that now. Null: something is there that is not as it is written mostly.
    fn next(self: *Header, given: u8, at: *usize) ?Scan {
        var marker = given;
        while (true) {
            const rest = self.data[at.*..];
            if (rest.len < 2) return null;
            const length: usize = std.mem.readInt(u16, rest[0..2], .big);
            if (length < 2 or length + 2 > rest.len) return null;
            const own = rest[2..length];
            switch (marker) {
                0xc4 => if (!self.codes(own)) return null,
                0xdd => {
                    if (own.len != 2) return null;
                    self.restart_interval = std.mem.readInt(u16, own[0..2], .big);
                },
                0xda => {
                    at.* += length;
                    return self.scanOf(own);
                },
                // A comment, and what an application says.
                0xfe, 0xe0...0xef => {},
                else => return null,
            }
            at.* += length;
            if (rest[length] != 0xff) return null;
            marker = rest[length + 1];
            at.* += 2;
        }
    }

    /// DHT (B.2.4.2).
    fn codes(self: *Header, given: []const u8) bool {
        var rest = given;
        while (rest.len != 0) {
            if (rest.len < 17) return false;
            const class = rest[0] >> 4;
            const which = rest[0] & 15;
            if (class > 1 or which > 3) return false;
            const place = class * 4 + which;
            var count: usize = 0;
            for (rest[1..17]) |some| count += some;
            if (count > 256 or rest.len < 17 + count) return false;
            self.lengths[place] = rest[0..17].*;
            self.symbols[place] = @splat(0);
            @memcpy(self.symbols[place][0..count], rest[17..][0..count]);
            const own: Plan.Huffman = .{ .lengths = &self.lengths[place], .symbols = &self.symbols[place] };
            if (class == 0) self.dc[which] = own else self.ac[which] = own;
            rest = rest[17 + count ..];
        }
        return true;
    }

    /// SOS (B.2.3).
    fn scanOf(self: *Header, own: []const u8) ?Scan {
        if (own.len < 1) return null;
        const count = own[0];
        if (count < 1 or count > self.plan.components or own.len != 4 + 2 * @as(usize, count)) return null;
        var before: ?u8 = null;
        for (self.scan_parts[0..count], 0..) |*part, i| {
            const id, const selectors = own[1 + 2 * i ..][0..2].*;
            part.* = for (0..self.plan.components) |place| {
                if (self.plan.parts[place].id == id) break @intCast(place);
            } else return null;
            // In the picture's own order, each once.
            if (before) |other| if (part.* <= other) return null;
            before = part.*;
            if (selectors >> 4 > 3 or selectors & 15 > 3) return null;
            self.selectors[part.*] = .{ selectors >> 4, selectors & 15 };
        }
        const range = own[1 + 2 * @as(usize, count) ..][0..3];
        return .{ .parts = self.scan_parts[0..count], .first = range[0], .last = range[1], .high = @intCast(range[2] >> 4), .low = @intCast(range[2] & 15) };
    }
};

const Picture = struct {
    plan: *const Plan,
    planes: []Plane,
    /// So many units across, and down.
    units: [2]u32,
    color_width: u32,
    /// A row of each colour as wide as the picture.
    widened: [2][]u8,
    pixels: []u8,

    /// The rows that can be made once this row of units is there. A colour with one row for two of the picture's needs the next one for its last.
    fn put(self: *const Picture, unit_row: usize) void {
        const plan = self.plan;
        const width: usize = plan.width;
        const high = 8 * plan.down;
        const wait: usize = if (plan.down == 2) 1 else 0;
        const first = unit_row * high -| wait;
        const end = if (unit_row + 1 == self.units[1]) plan.height else (unit_row + 1) * high - wait;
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

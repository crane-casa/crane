//! kit/inflate: a zlib inflater (RFC 1950's container around RFC 1951's
//! DEFLATE), for kit/image_decoding's png.zig and kit/sfnt's WOFF tables.
//! `zlib` decodes as far as its input
//! goes and stops exactly there: every symbol whose bits are all present is
//! decoded and none is guessed, as zlib's own inflate leaves a truncated
//! stream - which is how libpng, under Gecko, decodes a truncated PNG's
//! rows. std.compress.flate in Zig 0.16 cannot be handed input that simply
//! stops (its short-input paths assert or overflow: tossBitsShort,
//! peekBitsEnding - docs/lessons/debugging-a-pull-inflater-needs-short-input-
//! and-block-transition-tests.md), and with padding in their place it
//! consumes the next symbol before returning the one asked for, so where the
//! real input ends it cannot say.
//!
//! What is invalid is what zlib's inflate rejects: a bad header (method 8,
//! a window of at most 32 KiB, the FCHECK bits, no preset dictionary), block
//! type 3, a stored block whose LEN and NLEN disagree, a dynamic header with
//! more than 286 literal/length or 30 distance codes, a repeat with nothing
//! to repeat or past the end of the lengths, no end-of-block code, an
//! over-subscribed code, an incomplete one other than a single 1-bit code
//! (and an incomplete code-length code), length symbols 286 and 287,
//! distance symbols 30 and 31, and a distance past the start of the output.
//! `zlib`'s caller asks for exactly the bytes it needs, and the stream's end
//! is never reached for a whole image, so it reads no Adler-32. `zlibWhole`
//! is zlib's uncompress() instead, as OTS uses it for a WOFF table: the
//! stream must end, with its Adler-32 matching, after exactly `out.len`
//! bytes.
//!
//! Two ways through a block give the same bytes and the same ends (the test
//! below). A symbol is read carefully, a bit at a time, where the input or the
//! output may end inside it; everywhere else `Tables` gives it, one or two to a
//! look-up and several look-ups to a load of the input (GitHub #660).

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;

/// zlib's own inflate, for the platform's deflate_decoding capability (HTTP
/// content codings; why it sits beside this one: zlib.zig's comment).
pub const zlib_inflate = @import("zlib.zig");

/// The checksum of PNG's chunks.
pub const crc32 = @import("crc32.zig").crc32;

/// Why `zlib` stopped.
pub const End = enum {
    /// `out` is full.
    complete,
    /// The input ended first.
    ran_out,
    /// The stream is invalid.
    invalid,
    /// The stream's final block ended first.
    ended,
};

pub const Result = struct {
    /// The bytes of `out` written.
    len: usize,
    end: End,
};

/// Inflate the zlib stream `input` into `out`, as far as it goes.
pub fn zlib(out: []u8, input: []const u8) Result {
    return inflateInto(out, input, .tables);
}

/// How a Huffman block is read: carefully throughout, or by `Tables` where
/// neither end is near.
const Way = enum { carefully, tables };

fn inflateInto(out: []u8, input: []const u8, comptime way: Way) Result {
    var inflater: Inflater = .{ .out = out, .bits = .{ .input = input }, .way = way };
    const end = inflater.run();
    return .{ .len = inflater.written, .end = end };
}

/// zlib's uncompress() into `out`: true when the stream `input` inflates to
/// exactly `out.len` bytes, its final block ends there, and its Adler-32
/// matches them. Input after the checksum is not read, as uncompress() does
/// not read it.
pub fn zlibWhole(out: []u8, input: []const u8) bool {
    var inflater: Inflater = .{ .out = out, .bits = .{ .input = input }, .whole = true };
    if (inflater.run() != .ended or inflater.written != out.len) return false;
    inflater.bits.alignToByte();
    var adler: u32 = 0;
    for (0..4) |_| adler = adler << 8 | (inflater.bits.byte() catch return false);
    return adler == std.hash.Adler32.hash(out);
}

const Error = error{ RanOut, Invalid, Full, Ended };

/// The input's bits, least significant first (RFC 1951 3.1.1).
const Bits = struct {
    input: []const u8,
    pos: usize = 0,
    /// The next `count` bits, at most 63; above them it is all zero.
    buffer: u64 = 0,
    count: u7 = 0,

    fn take(self: *Bits, n: u6) Error!u32 {
        if (n == 0) return 0;
        while (self.count < n) {
            if (self.pos == self.input.len) return error.RanOut;
            self.buffer |= @as(u64, self.input[self.pos]) << @intCast(self.count);
            self.pos += 1;
            self.count += 8;
        }
        const value: u32 = @intCast(self.buffer & ((@as(u64, 1) << n) - 1));
        self.buffer >>= n;
        self.count -= n;
        return value;
    }

    /// Skip to the next byte boundary (a stored block's LEN).
    fn alignToByte(self: *Bits) void {
        const drop: u6 = @intCast(self.count % 8);
        self.buffer >>= drop;
        self.count -= drop;
    }

    /// The next whole byte, after `alignToByte`.
    fn byte(self: *Bits) Error!u8 {
        return @intCast(try self.take(8));
    }
};

const max_bits = 15;

/// A canonical Huffman code (RFC 1951 3.2.2), decoded a bit at a time.
const Huffman = struct {
    /// How many codes there are of each length.
    count: [max_bits + 1]u16 = @splat(0),
    /// The symbols, in code order.
    symbol: [288]u16 = @splat(0),

    const Kind = enum { code_lengths, other };

    /// Build the code from each symbol's code length (0: unused), refusing
    /// what zlib's inflate_table refuses: an over-subscribed code, and an
    /// incomplete one - except, for a literal/length or distance code, a
    /// single 1-bit code. No codes at all is allowed (decoding then fails).
    fn build(self: *Huffman, lengths: []const u4, kind: Kind) Error!void {
        self.count = @splat(0);
        for (lengths) |len| self.count[len] += 1;
        self.count[0] = 0;
        var longest: usize = max_bits;
        while (longest > 0 and self.count[longest] == 0) longest -= 1;
        if (longest == 0) return;
        var left: i32 = 1;
        for (1..max_bits + 1) |len| {
            left <<= 1;
            left -= self.count[len];
            if (left < 0) return error.Invalid;
        }
        if (left > 0 and (kind == .code_lengths or longest != 1)) return error.Invalid;
        var offsets: [max_bits + 1]u16 = undefined;
        offsets[1] = 0;
        for (1..max_bits) |len| offsets[len + 1] = offsets[len] + self.count[len];
        for (lengths, 0..) |len, symbol| {
            if (len == 0) continue;
            self.symbol[offsets[len]] = @intCast(symbol);
            offsets[len] += 1;
        }
    }

    /// The next symbol: the first code, a bit at a time, that the lengths
    /// so far place it in.
    fn decode(self: *const Huffman, bits: *Bits) Error!u16 {
        var code: i32 = 0;
        var first: i32 = 0;
        var index: i32 = 0;
        for (1..max_bits + 1) |len| {
            code |= @intCast(try bits.take(1));
            const count: i32 = self.count[len];
            if (code - count < first) return self.symbol[@intCast(index + (code - first))];
            index += count;
            first += count;
            first <<= 1;
            code <<= 1;
        }
        return error.Invalid;
    }
};

/// A block's two codes as tables, for where neither the input nor the output
/// ends soon: the next bits of the input are the index of what they mean.
///
/// That one look-up gives two literals where both fit is Fabian Giesen's idea,
/// as the fdeflate crate has it under Chrome's and Firefox's PNG decoders; that
/// a length's or a distance's extra bits leave with its code is libdeflate's.
///
/// An entry's lowest byte is how many bits it takes, 0 for one that the tables
/// do not have: a code longer than an index, the block's end, and a code that
/// means nothing. The careful way reads those.
const Tables = struct {
    /// Literals: how many in bits 30 and 31, the first in bits 8 to 15 and the
    /// second in bits 16 to 23. A length: as a distance, with nothing up there.
    literals: [1 << literal_bits]u32,
    /// The least that it can be in bits 16 to 31; the length of its code in
    /// bits 8 to 15, so that its extra bits are those of the lowest byte above
    /// that many.
    distances: [1 << distance_bits]u32,

    const literal_bits = 12;
    const distance_bits = 10;
    const one_literal = 1 << 30;
    const two_literals = 2 << 30;

    /// Reads the codes that `Huffman.build` accepted.
    fn build(self: *Tables, literals: *const Huffman, distances: *const Huffman) void {
        // A table of codes of up to n bits is two of n - 1, and the codes of n.
        self.literals[0] = 0;
        self.distances[0] = 0;
        var codes: [256]u16 = undefined;
        // The literals of each length: their codes above, and how many.
        var first: [literal_bits + 1]u16 = undefined;
        var many: [literal_bits + 1]u16 = undefined;
        var known: u16 = 0;
        var code: u16 = 0;
        var symbols: u16 = 0;
        for (1..literal_bits + 1) |len_| {
            const len: u5 = @intCast(len_);
            const half = @as(usize, 1) << (len - 1);
            @memcpy(self.literals[half..][0..half], self.literals[0..half]);
            code <<= 1;
            first[len] = known;
            for (literals.symbol[symbols..][0..literals.count[len]]) |symbol| {
                const bits = reversed(code, len);
                code += 1;
                self.literals[bits] = if (symbol < 256) single: {
                    codes[known] = bits;
                    known += 1;
                    break :single @as(u32, one_literal) | @as(u32, symbol) << 8 | len;
                } else if (symbol == 256 or symbol - 257 >= length_base.len)
                    0
                else
                    entryOf(length_base[symbol - 257], length_extra[symbol - 257], len);
            }
            symbols += literals.count[len];
            many[len] = known - first[len];
            // Two literals that take so many bits together. Symbols of one
            // length are in order, so the literals among them come first.
            for (1..len) |a_len| {
                const b_len = len - a_len;
                if (many[a_len] == 0 or many[b_len] == 0) continue;
                const b_codes = codes[first[b_len]..][0..many[b_len]];
                const b_symbols = literals.symbol[startOf(literals, b_len)..][0..many[b_len]];
                for (codes[first[a_len]..][0..many[a_len]], literals.symbol[startOf(literals, a_len)..][0..many[a_len]]) |a_code, a| {
                    const both = @as(u32, two_literals) | @as(u32, a) << 8 | len;
                    for (b_codes, b_symbols) |b_code, b|
                        self.literals[a_code | @as(usize, b_code) << @intCast(a_len)] = both | @as(u32, b) << 16;
                }
            }
        }
        code = 0;
        symbols = 0;
        for (1..distance_bits + 1) |len_| {
            const len: u5 = @intCast(len_);
            const half = @as(usize, 1) << (len - 1);
            @memcpy(self.distances[half..][0..half], self.distances[0..half]);
            code <<= 1;
            for (distances.symbol[symbols..][0..distances.count[len]]) |symbol| {
                self.distances[reversed(code, len)] = if (symbol < distance_base.len) entryOf(distance_base[symbol], distance_extra[symbol], len) else 0;
                code += 1;
            }
            symbols += distances.count[len];
        }
    }

    /// What the next bits, the lowest of `buffer`, mean.
    fn next(self: *const Tables, buffer: u64) callconv(hot) u32 {
        return self.literals[@as(usize, @truncate(buffer)) & (self.literals.len - 1)];
    }

    /// Where the symbols whose codes have `len` bits begin.
    fn startOf(huffman: *const Huffman, len: usize) usize {
        var start: usize = 0;
        for (huffman.count[1..len]) |count| start += count;
        return start;
    }

    fn entryOf(base: u16, extra: u6, len: u5) u32 {
        return @as(u32, base) << 16 | @as(u32, len) << 8 | (@as(u32, len) + extra);
    }

    /// `code`, of `len` bits, as the input has it: its first bit lowest.
    fn reversed(code: u16, len: u5) u16 {
        return @bitReverse(code) >> @intCast(16 - @as(u32, len));
    }

    /// What an entry of a length or a distance says, with its extra bits in
    /// `buffer`.
    inline fn valueOf(entry: u32, buffer: u64) usize {
        const taken = buffer & ((@as(u64, 1) << @truncate(entry)) - 1);
        return (entry >> 16) + @as(usize, @intCast(taken >> @truncate(entry >> 8)));
    }
};

/// RFC 1951 3.2.5.
const length_base = [29]u16{ 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
const length_extra = [29]u6{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
const distance_base = [30]u16{ 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 };
const distance_extra = [30]u6{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

/// RFC 1951 3.2.7: the order of the code-length code's lengths.
const code_length_order = [19]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

const Inflater = struct {
    out: []u8,
    written: usize = 0,
    /// `zlibWhole`: output past `out` is an overflow, and filling `out` does
    /// not stop the stream.
    whole: bool = false,
    way: Way = .tables,
    bits: Bits,
    literals: Huffman = .{},
    distances: Huffman = .{},

    fn run(self: *Inflater) End {
        self.stream() catch |err| return switch (err) {
            error.RanOut => .ran_out,
            error.Invalid => .invalid,
            error.Full => .complete,
            error.Ended => .ended,
        };
        invariant.fail(@src(), "stream returns only through one of Error's ends");
    }

    /// The stream, until one of `Error`'s ends: it returns no other way.
    fn stream(self: *Inflater) Error!void {
        if (self.out.len == 0 and !self.whole) return error.Full;
        // RFC 1950 2.2: CMF and FLG.
        const cmf = try self.bits.byte();
        const flg = try self.bits.byte();
        if (cmf & 0x0f != 8 or cmf >> 4 > 7 or (@as(u16, cmf) << 8 | flg) % 31 != 0 or flg & 0x20 != 0) return error.Invalid;
        // RFC 1951 3.2.3: blocks until the final one.
        while (true) {
            const final = try self.bits.take(1) == 1;
            switch (try self.bits.take(2)) {
                0 => try self.storedBlock(),
                1 => {
                    var lengths: [288]u4 = undefined;
                    @memset(lengths[0..144], 8);
                    @memset(lengths[144..256], 9);
                    @memset(lengths[256..280], 7);
                    @memset(lengths[280..288], 8);
                    try self.literals.build(&lengths, .other);
                    // All 32 five-bit codes: 30 and 31 decode, and are
                    // invalid (3.2.6).
                    const distance_lengths: [32]u4 = @splat(5);
                    try self.distances.build(&distance_lengths, .other);
                    try self.huffmanBlock();
                },
                2 => {
                    try self.dynamicHeader();
                    try self.huffmanBlock();
                },
                else => return error.Invalid,
            }
            if (final) return error.Ended;
        }
    }

    fn put(self: *Inflater, value: u8) Error!void {
        if (self.whole and self.written == self.out.len) return error.Full;
        self.out[self.written] = value;
        self.written += 1;
        if (!self.whole and self.written == self.out.len) return error.Full;
    }

    /// 3.2.4: LEN, NLEN, and LEN bytes - copied as far as they arrived.
    fn storedBlock(self: *Inflater) Error!void {
        self.bits.alignToByte();
        const len_low = try self.bits.byte();
        const len_high = try self.bits.byte();
        const nlen_low = try self.bits.byte();
        const nlen_high = try self.bits.byte();
        const len = @as(u16, len_high) << 8 | len_low;
        const nlen = @as(u16, nlen_high) << 8 | nlen_low;
        if (len != ~nlen) return error.Invalid;
        for (0..len) |_| try self.put(try self.bits.byte());
    }

    /// 3.2.7: the code lengths, Huffman-coded themselves.
    fn dynamicHeader(self: *Inflater) Error!void {
        const literal_count = try self.bits.take(5) + 257;
        const distance_count = try self.bits.take(5) + 1;
        const code_length_count = try self.bits.take(4) + 4;
        if (literal_count > 286 or distance_count > 30) return error.Invalid;
        var code_lengths: [19]u4 = @splat(0);
        for (code_length_order[0..code_length_count]) |symbol| code_lengths[symbol] = @intCast(try self.bits.take(3));
        var code_length_code: Huffman = .{};
        try code_length_code.build(&code_lengths, .code_lengths);

        var lengths: [286 + 30]u4 = @splat(0);
        const total = literal_count + distance_count;
        var i: usize = 0;
        while (i < total) {
            const symbol = try code_length_code.decode(&self.bits);
            if (symbol < 16) {
                lengths[i] = @intCast(symbol);
                i += 1;
                continue;
            }
            // 16: the previous length 3 to 6 times; 17 and 18: zero, 3 to
            // 10 and 11 to 138 times.
            var repeated: u4 = 0;
            var times: u32 = undefined;
            switch (symbol) {
                16 => {
                    if (i == 0) return error.Invalid;
                    repeated = lengths[i - 1];
                    times = 3 + try self.bits.take(2);
                },
                17 => times = 3 + try self.bits.take(3),
                else => times = 11 + try self.bits.take(7),
            }
            if (i + times > total) return error.Invalid;
            @memset(lengths[i..][0..times], repeated);
            i += times;
        }
        // The end-of-block code must be there.
        if (lengths[256] == 0) return error.Invalid;
        try self.literals.build(lengths[0..literal_count], .other);
        try self.distances.build(lengths[literal_count..total], .other);
    }

    /// 3.2.5: literals, and lengths with their distances, to the end of the
    /// block.
    fn huffmanBlock(self: *Inflater) Error!void {
        // The tables cost what a few hundred symbols cost without them.
        if (self.way == .tables and self.bits.input.len - self.bits.pos >= 512 and self.out.len - self.written >= 1024) return self.longBlock();
        while (!try self.oneCarefully()) {}
    }

    /// `huffmanBlock` with tables: by them as far as they go, and what they do
    /// not have carefully.
    noinline fn longBlock(self: *Inflater) Error!void {
        var tables: Tables = undefined;
        tables.build(&self.literals, &self.distances);
        while (true) {
            self.byTables(&tables);
            if (try self.oneCarefully()) return;
        }
    }

    /// A literal, or a length with its distance, a bit at a time: written only
    /// once all of its bits have arrived. True: it was the block's end.
    fn oneCarefully(self: *Inflater) Error!bool {
        const symbol = try self.literals.decode(&self.bits);
        if (symbol < 256) {
            try self.put(@intCast(symbol));
            return false;
        }
        if (symbol == 256) return true;
        const length_symbol = symbol - 257;
        if (length_symbol >= length_base.len) return error.Invalid;
        const length = length_base[length_symbol] + try self.bits.take(length_extra[length_symbol]);
        const distance_symbol = try self.distances.decode(&self.bits);
        if (distance_symbol >= distance_base.len) return error.Invalid;
        const distance = distance_base[distance_symbol] + try self.bits.take(distance_extra[distance_symbol]);
        if (distance > self.written) return error.Invalid;
        // Byte by byte: a copy may overlap what it writes.
        for (0..length) |_| try self.put(self.out[self.written - distance]);
        return false;
    }

    /// What one turn of `byTables` writes at most: literals of a bit or more each
    /// for all the bits that it has, one byte beyond the last of them, and the
    /// longest copy; and what `copyBack` writes beyond the end of one.
    const turn_room = turn_literals + 1 + 258 + copy_step;
    const turn_literals = 64;
    const copy_step = 16;

    /// Symbols by `tables`, until one that they do not have, or until the input
    /// or the output has no room for another turn. It stops before a symbol,
    /// never inside one.
    fn byTables(self: *Inflater, tables: *const Tables) void {
        const input = self.bits.input;
        const out = self.out;
        var pos = self.bits.pos;
        var buffer = self.bits.buffer;
        var count: u32 = self.bits.count;
        var written = self.written;
        while (input.len - pos >= 16 and out.len - written >= turn_room) {
            const room = out[written..][0..turn_room];
            refill(input[pos..][0..8], &buffer, &pos, &count);
            // Literals for as long as there are bits for a whole index: for four of
            // them there always are. (A release asks every sum whether it goes over,
            // and there are a million of these in a photograph: those that cannot
            // are said to wrap.)
            var literals: usize = 0;
            var entry: u32 = 0;
            turn: {
                inline for (0..4) |_| {
                    entry = tables.next(buffer);
                    if (entry >> 30 == 0) break :turn;
                    writeLiterals(room, &literals, entry, &buffer, &count);
                }
                while (count >= Tables.literal_bits) {
                    entry = tables.next(buffer);
                    if (entry >> 30 == 0) break :turn;
                    writeLiterals(room, &literals, entry, &buffer, &count);
                }
                written += literals;
                continue;
            }
            written += literals;
            if (entry == 0) break;
            // A length takes up to 17 bits, and a distance up to 23.
            if (count < 40) refill(input[pos..][0..8], &buffer, &pos, &count);
            // Nothing of it is taken before all of it is known to be good.
            const before_it = .{ buffer, count };
            const length = Tables.valueOf(entry, buffer);
            buffer >>= @truncate(entry);
            count -%= entry & 0xff;
            const distance_entry = tables.distances[@as(usize, @truncate(buffer)) & (tables.distances.len - 1)];
            const distance = Tables.valueOf(distance_entry, buffer);
            if (distance_entry == 0 or distance > written) {
                buffer, count = before_it;
                break;
            }
            buffer >>= @truncate(distance_entry);
            count -%= distance_entry & 0xff;
            const to = out[written..][0 .. 258 + copy_step];
            const from = out[written - distance ..][0 .. 258 + copy_step];
            // Most of them are short.
            if (distance >= copy_step) {
                to[0..copy_step].* = from[0..copy_step].*;
                if (length > copy_step) copyBack(to[copy_step..], from[copy_step..], distance, length - copy_step);
            } else copyBack(to, from, distance, length);
            written += length;
        }
        self.bits.pos = pos;
        self.bits.count = @intCast(count);
        self.bits.buffer = buffer & ((@as(u64, 1) << @intCast(count)) - 1);
        self.written = written;
    }

    /// The literals of `entry`: two bytes, of which the second may be nothing yet.
    fn writeLiterals(room: *[turn_room]u8, literals: *usize, entry: u32, buffer: *u64, count: *u32) callconv(hot) void {
        const to: *align(1) u16 = @ptrCast(room[literals.* & (turn_literals - 1) ..][0..2]);
        to.* = std.mem.nativeToLittle(u16, @truncate(entry >> 8));
        literals.* +%= entry >> 30;
        buffer.* >>= @truncate(entry);
        count.* -%= entry & 0xff;
    }

    /// Bits for a turn, 56 at least: whole bytes, the last of them perhaps loaded
    /// again by the next one, over the same bits.
    fn refill(next: *const [8]u8, buffer: *u64, pos: *usize, count: *u32) callconv(hot) void {
        buffer.* |= std.mem.readInt(u64, next, .little) << @truncate(count.*);
        pos.* += (63 - (count.* & 63)) >> 3;
        count.* |= 56;
    }

    /// Copies `length` bytes from `from` to `to`, which begins `distance`
    /// bytes after it, as if one after the other. It writes whole steps, the
    /// last of them perhaps beyond the end.
    fn copyBack(to: []u8, from: []const u8, distance: usize, length: usize) void {
        if (distance >= copy_step) {
            var at: usize = 0;
            while (at < length) : (at += copy_step) to[at..][0..copy_step].* = from[at..][0..copy_step].*;
            return;
        }
        // What repeats, as often as it is whole in a step.
        var pattern: [copy_step]u8 = undefined;
        for (&pattern, 0..) |*byte, i| byte.* = from[i % distance];
        const step = copy_step - copy_step % distance;
        var at: usize = 0;
        while (at < length) : (at += step) to[at..][0..copy_step].* = pattern;
    }
};

/// Bytes of one of the kinds that images are made of.
fn fillLikeAnImage(random: std.Random, out: []u8, kind: u8) void {
    switch (kind) {
        // Noise beside opaque alpha, as a canvas writes it.
        0 => for (out, 0..) |*byte, i| {
            byte.* = if (i % 4 == 3) 255 else random.int(u8) & if (i % 4 == 0) @as(u8, 31) else 255;
        },
        // Flat areas: long copies, near and far.
        1 => {
            var at: usize = 0;
            while (at < out.len) {
                const len = @min(out.len - at, random.uintAtMost(usize, 700) + 1);
                if (at > 0 and random.uintAtMost(u8, 3) > 0) {
                    const back = random.uintLessThan(usize, @min(at, @as(usize, if (random.boolean()) 32768 else 20))) + 1;
                    for (out[at..][0..len], 0..) |*byte, i| byte.* = out[at + i - back];
                } else @memset(out[at..][0..len], random.int(u8));
                at += len;
            }
        },
        // Few values, some of them much rarer than others: codes of every length.
        2 => for (out) |*byte| {
            byte.* = @as(u8, @ctz(random.int(u64) | 1 << 40)) * 5;
        },
        // Copies of every length between literals of few bits, so that each comes at any place of a load.
        3 => {
            var at: usize = 0;
            while (at < out.len) {
                for (0..random.uintAtMost(usize, 9)) |_| {
                    if (at == out.len) return;
                    out[at] = @ctz(random.int(u16) | 1 << 9);
                    at += 1;
                }
                const len = @min(out.len - at, random.uintAtMost(usize, 255) + 3);
                if (at == 0) continue;
                const back = random.uintLessThan(usize, @min(at, 32768)) + 1;
                for (out[at..][0..len], 0..) |*byte, i| byte.* = out[at + i - back];
                at += len;
            }
        },
        // A gradient's filtered rows, with noise now and then.
        else => for (out, 0..) |*byte, i| {
            byte.* = if (random.uintLessThan(u8, 9) == 0) random.int(u8) else @truncate(i / 640);
        },
    }
}

test "a block read by tables gives what one read a bit at a time does: whole, cut anywhere, damaged, and into any room" {
    const allocator = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    const flate = std.compress.flate;
    const data = try allocator.alloc(u8, 90_000);
    defer allocator.free(data);
    const quick = try allocator.alloc(u8, data.len);
    defer allocator.free(quick);
    const slow = try allocator.alloc(u8, data.len);
    defer allocator.free(slow);
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);
    const compress = try allocator.create(flate.Compress);
    defer allocator.destroy(compress);
    for (0..15) |round| {
        fillLikeAnImage(random, data, @intCast(round % 5));
        var stream: std.Io.Writer.Allocating = try .initCapacity(allocator, 1 << 16);
        defer stream.deinit();
        compress.* = try .init(&stream.writer, window, .zlib, if (round < 5) .default else if (round < 10) .fastest else .best);
        // Several blocks now and then: a flush ends one.
        var from: usize = 0;
        while (from < data.len) {
            const len = @min(data.len - from, random.uintAtMost(usize, 60_000) + 1);
            try compress.writer.writeAll(data[from..][0..len]);
            from += len;
        }
        try compress.finish();
        const whole = stream.written();
        try std.testing.expectEqual(Result{ .len = data.len, .end = .complete }, zlib(quick, whole));
        try std.testing.expectEqualSlices(u8, data, quick);
        for (0..40) |turn| {
            const cut = whole[0..random.uintAtMost(usize, whole.len)];
            const room = random.uintAtMost(usize, data.len);
            const damaged: ?*u8 = if (turn % 2 == 1 and cut.len > 0) &cut[random.uintLessThan(usize, cut.len)] else null;
            const bit = @as(u8, 1) << random.int(u3);
            if (damaged) |byte| byte.* ^= bit;
            defer if (damaged) |byte| {
                byte.* ^= bit;
            };
            const expected = inflateInto(slow[0..room], cut, .carefully);
            const got = inflateInto(quick[0..room], cut, .tables);
            try std.testing.expectEqual(expected, got);
            try std.testing.expectEqualSlices(u8, slow[0..expected.len], quick[0..got.len]);
        }
    }
}

test "zlibWhole: exactly out.len bytes, the stream ended, the Adler-32 matching" {
    // zlib.compress(b"hello hello hello hello").
    const stream = [_]u8{ 0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x27, 0x01, 0x68, 0x03, 0x08, 0xb1 };
    var out: [23]u8 = undefined;
    try std.testing.expect(zlibWhole(&out, &stream));
    try std.testing.expectEqualStrings("hello hello hello hello", &out);
    // Trailing input after the checksum is not read.
    try std.testing.expect(zlibWhole(&out, &stream ++ [_]u8{0xff}));
    // More output than asked for, or less.
    var short: [22]u8 = undefined;
    try std.testing.expect(!zlibWhole(&short, &stream));
    var long: [24]u8 = undefined;
    try std.testing.expect(!zlibWhole(&long, &stream));
    // A wrong checksum, or none.
    var bad = stream;
    bad[bad.len - 1] ^= 1;
    try std.testing.expect(!zlibWhole(&out, &bad));
    try std.testing.expect(!zlibWhole(&out, stream[0 .. stream.len - 2]));
}

test {
    _ = zlib_inflate;
    _ = @import("crc32.zig");
}

//! A zlib stream (RFC 1950) of deflated data (RFC 1951) for pictures: what
//! png.zig gives its filtered rows to. std.compress.flate packs as well, and
//! took 40 instructions and more for each byte of a page's picture, most of
//! which is zeros after the filter; here a run costs what its matches cost.
//!
//! The way is the usual one: the text is matched against the 32 KiB before it
//! by chains of places with the same four bytes (`search`), and each block of
//! `tokens_max` literals and matches has Huffman codes of its own (3.2.7). A
//! match does not wait for a longer one that begins a byte later: on pages that
//! is a seventh of the work, for less than a hundredth of the size.
//! What is particular to pictures: a long match, as the runs are that empty
//! rows make, has the places at its ends in the chains alone, and in noise not
//! every place is looked at.
//!
//! It is written to in pieces of any size (`write`), and holds `buffer_len`
//! bytes of them, its tables and one block of tokens: 0.7 MiB whatever the
//! picture's size.

const std = @import("std");
const hot = @import("invariant").hot;
const sorting = @import("sorting");
const Allocator = std.mem.Allocator;

/// RFC 1951: a match lies at most 32,768 bytes back, and is 3 to 258 long.
const window_len = 1 << 15;
const window_mask = window_len - 1;
const match_max = 258;
/// Four bytes are what the chains go by.
const match_min = 4;
/// A place's match may begin where this many bytes follow it: what `search`
/// and `matchLength` read at once.
const margin = match_max + 32;

/// How much of the text is held: the window behind and what is new.
const buffer_len = 1 << 18;
const hash_bits = 15;
/// How many places of a chain are looked at, and a match so long that no
/// better one is looked for.
const depth_max = 12;
const good_enough = 64;
/// A match longer than this has the places at its ends in the chains alone.
const insert_all_below = 48;
/// After so many literals in a row every second place is looked at, after as
/// many more every third, up to every `step_max`th.
const patience = 48;
const step_max = 8;
/// Literals and matches of one block.
const tokens_max = 1 << 14;

const literal_symbols = 286;
const distance_symbols = 30;
const end_of_block = 256;

pub const Deflate = struct {
    allocator: Allocator,
    out: *std.ArrayList(u8),
    /// The text's bytes [base, base + filled).
    buffer: *[buffer_len + margin]u8,
    filled: usize = 0,
    /// Where in `buffer` the next match is looked for.
    at: usize = 0,
    /// The place in the whole text of the buffer's first byte, modulo 2^32: a
    /// distance is a difference, which is right with any wrap.
    base: u32 = 0,
    /// For each hash the last place that has it, and for each place the one
    /// before it with the same hash: places in the text.
    head: *[1 << hash_bits]u32,
    previous: *[window_len]u32,
    tokens: *[tokens_max]Token,
    token_count: usize = 0,
    literal_counts: [literal_symbols]u32 = @splat(0),
    distance_counts: [distance_symbols]u32 = @splat(0),
    /// Bits that are not a whole byte yet, the first of them lowest (3.1.1).
    bits: u64 = 0,
    bit_count: u6 = 0,
    adler: Adler = .{},

    /// A literal is its byte. A match has its length above the 16 bits of its
    /// distance, which is never 0.
    const Token = u32;

    /// `out` takes the stream, whose beginning is written now.
    pub fn init(allocator: Allocator, out: *std.ArrayList(u8)) Allocator.Error!Deflate {
        const buffer = try allocator.create([buffer_len + margin]u8);
        errdefer allocator.destroy(buffer);
        const head = try allocator.create([1 << hash_bits]u32);
        errdefer allocator.destroy(head);
        const previous = try allocator.create([window_len]u32);
        errdefer allocator.destroy(previous);
        const tokens = try allocator.create([tokens_max]Token);
        errdefer allocator.destroy(tokens);
        // RFC 1950 2.2: deflate with a window of 32 KiB, the default way (as
        // zlib's level 6 says), no dictionary.
        try out.appendSlice(allocator, &.{ 0x78, 0x9c });
        // No place: far behind the first one.
        @memset(head, 0);
        @memset(previous, 0);
        return .{ .allocator = allocator, .out = out, .buffer = buffer, .head = head, .previous = previous, .tokens = tokens, .base = window_len + 1 };
    }

    pub fn deinit(self: *Deflate) void {
        self.allocator.destroy(self.buffer);
        self.allocator.destroy(self.head);
        self.allocator.destroy(self.previous);
        self.allocator.destroy(self.tokens);
        self.* = undefined;
    }

    pub fn write(self: *Deflate, text: []const u8) Allocator.Error!void {
        self.adler.update(text);
        var rest = text;
        while (rest.len > 0) {
            if (self.filled == buffer_len) {
                try self.pack(self.filled - margin);
                self.slide();
            }
            const n = @min(rest.len, buffer_len - self.filled);
            @memcpy(self.buffer[self.filled..][0..n], rest[0..n]);
            self.filled += n;
            rest = rest[n..];
        }
    }

    /// The text is over: its last block, and its sum (RFC 1950 2.2).
    pub fn finish(self: *Deflate) Allocator.Error!void {
        // What is read past the end is there, and is in no match (`matchLength`).
        @memset(self.buffer[self.filled..][0..margin], 0);
        try self.pack(self.filled);
        try self.writeBlock(true);
        try self.align8();
        var sum: [4]u8 = undefined;
        std.mem.writeInt(u32, &sum, self.adler.final(), .big);
        try self.out.appendSlice(self.allocator, &sum);
    }

    /// The window behind `at` stays, at the buffer's beginning.
    fn slide(self: *Deflate) void {
        const from = self.at -| window_len;
        std.mem.copyForwards(u8, self.buffer[0 .. self.filled - from], self.buffer[from..self.filled]);
        self.base +%= @intCast(from);
        self.filled -= from;
        self.at -= from;
    }

    /// The text up to `end`, or a little more, as tokens.
    fn pack(self: *Deflate, end: usize) Allocator.Error!void {
        var at = self.at;
        // How many literals there were since the last match: in noise it is
        // enough to look at some of the places.
        var alone: usize = 0;
        while (at < end) {
            const found = self.search(at);
            if (found.length < match_min) {
                const step = @min(1 + alone / patience, step_max, end - at);
                for (self.buffer[at..][0..step]) |byte| try self.literal(byte);
                at += step;
                alone += step;
                continue;
            }
            alone = 0;
            try self.match(found);
            self.insertWithin(at, found.length);
            at += found.length;
            // The same again: the run that a picture's empty rows are.
            while (found.length == match_max and at < end) {
                const length = self.matchLength(at, found.distance);
                if (length < match_max) break;
                try self.match(found);
                at += match_max;
            }
        }
        self.at = at;
    }

    const Match = struct { length: u32 = 0, distance: u32 = 0 };

    /// The four bytes at `at`, the first one lowest.
    fn four(self: *const Deflate, at: usize) callconv(hot) u32 {
        return std.mem.readInt(u32, self.buffer[at..][0..4], .little);
    }

    fn hashAt(self: *const Deflate, at: usize) usize {
        return (self.four(at) *% 0x9E3779B1) >> (32 - hash_bits);
    }

    /// `at` is in the chains, and what was the last of its own is given.
    fn insert(self: *Deflate, at: usize) callconv(hot) u32 {
        const place = self.base +% @as(u32, @intCast(at));
        const h = self.hashAt(at);
        const last = self.head[h];
        self.head[h] = place;
        self.previous[place & window_mask] = last;
        return last;
    }

    /// The places of a match that `search` has not seen.
    fn insertWithin(self: *Deflate, at: usize, length: u32) void {
        if (length < insert_all_below) {
            for (at + 1..at + length) |i| _ = self.insert(i);
        } else {
            for (at + length - 4..at + length) |i| _ = self.insert(i);
        }
    }

    /// The longest match at `at` among the last few places with the same four
    /// bytes, or one that is too short. The nearest is asked first, which
    /// is the byte or the pixel before in a run.
    fn search(self: *Deflate, at: usize) Match {
        var best: Match = .{ .length = match_min - 1 };
        var place = self.insert(at);
        const here = self.base +% @as(u32, @intCast(at));
        const wanted = self.four(at);
        for (0..depth_max) |_| {
            const distance = here -% place;
            if (distance == 0 or distance > window_len or distance > at) break;
            const there = at - distance;
            // Only one that can be longer: it has the byte behind the best one's end.
            if (self.four(there + best.length - 3) == self.four(at + best.length - 3) and self.four(there) == wanted) {
                const length = self.matchLength(at, distance);
                if (length > best.length) {
                    best = .{ .length = length, .distance = distance };
                    if (length >= good_enough) break;
                }
            }
            const before = self.previous[place & window_mask];
            // Older than the window: what stands there now is another place's.
            if (here -% before <= distance) break;
            place = before;
        }
        return best;
    }

    /// How many bytes at `at` are those `distance` before them, no further
    /// than the text goes.
    fn matchLength(self: *const Deflate, at: usize, distance: u32) u32 {
        const there = at - distance;
        const most: u32 = @intCast(@min(match_max, self.filled - at));
        const V = @Vector(16, u8);
        var n: u32 = 0;
        while (n < match_max) : (n += 16) {
            const a: V = self.buffer[at + n ..][0..16].*;
            const b: V = self.buffer[there + n ..][0..16].*;
            const same: u16 = @bitCast(a == b);
            if (same != 0xffff) return @min(most, n + @ctz(~same));
        }
        return most;
    }

    fn literal(self: *Deflate, byte: u8) Allocator.Error!void {
        self.literal_counts[byte] += 1;
        try self.token(byte);
    }

    fn match(self: *Deflate, found: Match) Allocator.Error!void {
        self.literal_counts[257 + @as(usize, length_codes.symbol[found.length - 3])] += 1;
        self.distance_counts[distanceSymbol(found.distance)] += 1;
        try self.token(found.length << 16 | found.distance);
    }

    fn token(self: *Deflate, t: Token) callconv(hot) Allocator.Error!void {
        self.tokens[self.token_count] = t;
        self.token_count += 1;
        if (self.token_count == tokens_max) try self.writeBlock(false);
    }

    // ------------------------------------------------------------------
    // A block (3.2.3, 3.2.7)
    // ------------------------------------------------------------------

    fn writeBlock(self: *Deflate, last: bool) Allocator.Error!void {
        self.literal_counts[end_of_block] += 1;
        const literals: Code(literal_symbols) = .of(&self.literal_counts, 15);
        const distances: Code(distance_symbols) = .of(&self.distance_counts, 15);
        // Each token is 48 bits at most, and the codes are 320 bytes at most.
        try self.out.ensureUnusedCapacity(self.allocator, self.token_count * 6 + 400);
        self.put(@intFromBool(last), 1);
        self.put(2, 2);
        self.writeCodes(&literals.lengths, &distances.lengths);
        for (self.tokens[0..self.token_count]) |t| {
            if (t < 256) {
                self.put(literals.codes[t], literals.lengths[t]);
                continue;
            }
            const length = t >> 16;
            const distance = t & 0xffff;
            const l = length_codes.symbol[length - 3];
            const d = distanceSymbol(distance);
            self.put(literals.codes[257 + @as(usize, l)], literals.lengths[257 + @as(usize, l)]);
            self.put(length - length_codes.first[l], length_codes.extra[l]);
            self.put(distances.codes[d], distances.lengths[d]);
            self.put(distance - distance_first[d], distance_extra[d]);
        }
        self.put(literals.codes[end_of_block], literals.lengths[end_of_block]);
        self.token_count = 0;
        @memset(&self.literal_counts, 0);
        @memset(&self.distance_counts, 0);
    }

    /// The two codes' lengths, themselves in a Huffman code (3.2.7).
    fn writeCodes(self: *Deflate, literal_lengths: *const [literal_symbols]u4, distance_lengths: *const [distance_symbols]u4) void {
        var literal_count: usize = literal_symbols;
        while (literal_count > 257 and literal_lengths[literal_count - 1] == 0) literal_count -= 1;
        var distance_count: usize = distance_symbols;
        while (distance_count > 1 and distance_lengths[distance_count - 1] == 0) distance_count -= 1;
        var all: [literal_symbols + distance_symbols]u4 = undefined;
        @memcpy(all[0..literal_count], literal_lengths[0..literal_count]);
        @memcpy(all[literal_count..][0..distance_count], distance_lengths[0..distance_count]);
        const lengths = all[0 .. literal_count + distance_count];

        // Runs of them: 16 is the last once more, 3 to 6 times; 17 is 3 to 10
        // zeros, 18 is 11 to 138.
        const Run = struct { symbol: u5, extra: u8 };
        var runs: [lengths_max]Run = undefined;
        var run_count: usize = 0;
        var counts: [19]u32 = @splat(0);
        var i: usize = 0;
        while (i < lengths.len) {
            var n: usize = 1;
            while (i + n < lengths.len and lengths[i + n] == lengths[i]) n += 1;
            i += n;
            const value = lengths[i - 1];
            if (value != 0) {
                runs[run_count] = .{ .symbol = value, .extra = 0 };
                run_count += 1;
                n -= 1;
            }
            while (n > 0) {
                var taken = n;
                var run: Run = undefined;
                if (value == 0 and n >= 11) {
                    taken = @min(n, 138);
                    run = .{ .symbol = 18, .extra = @intCast(taken - 11) };
                } else if (value == 0 and n >= 3) {
                    run = .{ .symbol = 17, .extra = @intCast(n - 3) };
                } else if (value != 0 and n >= 3) {
                    taken = @min(n, 6);
                    run = .{ .symbol = 16, .extra = @intCast(taken - 3) };
                } else {
                    taken = 1;
                    run = .{ .symbol = value, .extra = 0 };
                }
                runs[run_count] = run;
                run_count += 1;
                n -= taken;
            }
        }
        for (runs[0..run_count]) |run| counts[run.symbol] += 1;
        const code: Code(19) = .of(&counts, 7);
        const order = [19]u5{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };
        var order_count: usize = 19;
        while (order_count > 4 and code.lengths[order[order_count - 1]] == 0) order_count -= 1;
        self.put(@intCast(literal_count - 257), 5);
        self.put(@intCast(distance_count - 1), 5);
        self.put(@intCast(order_count - 4), 4);
        for (order[0..order_count]) |symbol| self.put(code.lengths[symbol], 3);
        for (runs[0..run_count]) |run| {
            self.put(code.codes[run.symbol], code.lengths[run.symbol]);
            switch (run.symbol) {
                16 => self.put(run.extra, 2),
                17 => self.put(run.extra, 3),
                18 => self.put(run.extra, 7),
                else => {},
            }
        }
    }

    const lengths_max = literal_symbols + distance_symbols;

    /// `count` bits, 15 at most, the lowest first. There is room for them.
    fn put(self: *Deflate, value: u32, count: u5) callconv(hot) void {
        self.bits |= @as(u64, value) << self.bit_count;
        const total = @as(u32, self.bit_count) + count;
        if (total >= 32) {
            std.mem.writeInt(u32, self.out.unusedCapacitySlice()[0..4], @truncate(self.bits), .little);
            self.out.items.len += 4;
            self.bits >>= 32;
            self.bit_count = @intCast(total - 32);
        } else self.bit_count = @intCast(total);
    }

    /// The rest of a byte that has begun is zero.
    fn align8(self: *Deflate) Allocator.Error!void {
        while (self.bit_count > 0) {
            try self.out.append(self.allocator, @truncate(self.bits));
            self.bits >>= 8;
            self.bit_count -|= 8;
        }
    }
};

// ============================================================================
// Lengths and distances (3.2.5)
// ============================================================================

const length_codes = codes: {
    @setEvalBranchQuota(10_000);
    var extra: [29]u5 = undefined;
    var first: [29]u32 = undefined;
    var symbol: [256]u8 = undefined;
    var length: u32 = 3;
    for (0..28) |i| {
        extra[i] = if (i < 8) 0 else i / 4 - 1;
        first[i] = length;
        for (0..@as(usize, 1) << extra[i]) |_| {
            if (length < 259) symbol[length - 3] = i;
            length += 1;
        }
    }
    // The longest has a symbol of its own.
    extra[28] = 0;
    first[28] = 258;
    symbol[255] = 28;
    const Codes = struct { extra: [29]u5, first: [29]u32, symbol: [256]u8 };
    break :codes Codes{ .extra = extra, .first = first, .symbol = symbol };
};

const distance_extra = extra: {
    var table: [distance_symbols]u5 = undefined;
    for (&table, 0..) |*e, i| e.* = if (i < 4) 0 else i / 2 - 1;
    break :extra table;
};
const distance_first = first: {
    var table: [distance_symbols]u32 = undefined;
    var distance: u32 = 1;
    for (&table, distance_extra) |*f, e| {
        f.* = distance;
        distance += @as(u32, 1) << e;
    }
    break :first table;
};

fn distanceSymbol(distance: u32) callconv(hot) u32 {
    const d = distance - 1;
    if (d < 4) return d;
    // Two symbols for each power of two: which half of it.
    const top: u32 = 31 - @clz(d);
    return 2 * top + (d >> @intCast(top - 1) & 1);
}

// ============================================================================
// Huffman codes (3.2.2)
// ============================================================================

/// A code of at most `max` bits for the symbols that `counts` counts. Where
/// none or one is used, a second has a length as well: a code of one symbol is
/// refused by some readers.
fn Code(comptime n: usize) type {
    return struct {
        lengths: [n]u4,
        /// Each as it is written: its first bit lowest.
        codes: [n]u16,

        fn of(counts: *const [n]u32, max: u4) @This() {
            var self: @This() = .{ .lengths = @splat(0), .codes = @splat(0) };
            // The symbols that are used, the rarest first.
            var used: [n]u16 = undefined;
            var m: usize = 0;
            for (counts, 0..) |count, i| if (count > 0) {
                used[m] = @intCast(i);
                m += 1;
            };
            for (0..n) |i| {
                if (m >= 2) break;
                if (counts[i] == 0) {
                    used[m] = @intCast(i);
                    m += 1;
                }
            }
            const Rarer = struct {
                fn than(c: *const [n]u32, a: u16, b: u16) bool {
                    return if (c[a] == c[b]) a < b else c[a] < c[b];
                }
            };
            sorting.unstable(u16, used[0..m], counts, Rarer.than);

            // Two queues: the symbols, and the pairs in the order in which they
            // are made, which is that of their weights.
            var weight: [2 * n]u64 = undefined;
            var parent: [2 * n]u16 = undefined;
            for (used[0..m], 0..) |symbol, i| weight[i] = @max(counts[symbol], 1);
            var leaf: usize = 0;
            var pair: usize = m;
            for (m..2 * m - 1) |made| {
                var sum: u64 = 0;
                for (0..2) |_| {
                    const taken = if (leaf < m and (pair == made or weight[leaf] <= weight[pair])) leaf else pair;
                    if (taken == leaf and taken < m) leaf += 1 else pair += 1;
                    sum += weight[taken];
                    parent[taken] = @intCast(made);
                }
                weight[made] = sum;
            }
            // How many have which length, none longer than `max`.
            var depth: [2 * n]u8 = undefined;
            depth[2 * m - 2] = 0;
            var of_length: [16]u32 = @splat(0);
            var i = 2 * m - 2;
            while (i > 0) {
                i -= 1;
                depth[i] = depth[parent[i]] + 1;
                if (i < m) of_length[@min(depth[i], max)] += 1;
            }
            // What was shortened has taken more than there is: a shorter one
            // gives half of its place away until it is even.
            var over: u64 = 0;
            for (1..@as(usize, max) + 1) |l| over += @as(u64, of_length[l]) << @intCast(max - l);
            while (over > @as(u64, 1) << max) : (over -= 1) {
                var l: usize = max - 1;
                while (of_length[l] == 0) l -= 1;
                of_length[l] -= 1;
                of_length[l + 1] += 2;
                of_length[max] -= 1;
            }
            // The rarest have the longest.
            var next: usize = 0;
            var l: u5 = max;
            while (l > 0) : (l -= 1) for (0..of_length[l]) |_| {
                self.lengths[used[next]] = @intCast(l);
                next += 1;
            };
            var first: [17]u32 = @splat(0);
            for (1..16) |k| first[k + 1] = (first[k] + of_length[k]) << 1;
            for (&self.codes, self.lengths) |*code, length| if (length > 0) {
                code.* = @bitReverse(@as(u16, @intCast(first[length]))) >> @intCast(16 - @as(u5, length));
                first[length] += 1;
            };
            return self;
        }
    };
}

// ============================================================================
// The sum (RFC 1950 8.2)
// ============================================================================

const Adler = struct {
    a: u32 = 1,
    b: u32 = 0,

    const modulus = 65521;

    fn update(self: *Adler, text: []const u8) void {
        const V = @Vector(16, u8);
        const W = @Vector(16, u16);
        const S = @Vector(16, u32);
        const falling: S = .{ 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1 };
        var rest = text;
        while (rest.len >= 16) {
            // So many that a lane holds them: 16 bits for the bytes of a lane.
            const rounds: usize = @min(rest.len / 16, 256);
            var columns: W = @splat(0);
            var before: S = @splat(0);
            for (0..rounds) |i| {
                before += columns;
                columns += @as(V, rest[16 * i ..][0..16].*);
            }
            const sums: S = columns;
            const total: u64 = @reduce(.Add, sums);
            // Each byte counts once for each that follows it, itself with them.
            const weighted: u64 = @as(u64, @reduce(.Add, before)) * 16 + @reduce(.Add, sums * falling);
            self.b = @intCast((self.b + @as(u64, self.a) * 16 * rounds + weighted) % modulus);
            self.a = @intCast((self.a + total) % modulus);
            rest = rest[16 * rounds ..];
        }
        for (rest) |byte| {
            self.a += byte;
            self.b += self.a;
        }
        self.a %= modulus;
        self.b %= modulus;
    }

    fn final(self: *const Adler) u32 {
        return self.b << 16 | self.a;
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

/// `text` packed in pieces of `piece` bytes and unpacked by std's reader: the
/// same again. How long the stream is.
fn roundTrip(text: []const u8, piece: usize) !usize {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    {
        var deflate: Deflate = try .init(testing.allocator, &out);
        defer deflate.deinit();
        var rest = text;
        while (rest.len > 0) {
            const n = @min(piece, rest.len);
            try deflate.write(rest[0..n]);
            rest = rest[n..];
        }
        try deflate.finish();
    }
    var in: std.Io.Reader = .fixed(out.items);
    const window = try testing.allocator.alloc(u8, std.compress.flate.max_window_len);
    defer testing.allocator.free(window);
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
    const back = try inflate.reader.allocRemaining(testing.allocator, .unlimited);
    defer testing.allocator.free(back);
    try testing.expectEqualSlices(u8, text, back);
    // Nothing is behind the sum.
    try testing.expectEqual(0, in.bufferedLen());
    return out.items.len;
}

test "nothing, a byte and a few bytes" {
    _ = try roundTrip("", 1);
    _ = try roundTrip("a", 1);
    _ = try roundTrip("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", 7);
    _ = try roundTrip("abcabcabcabcabcabcabcabcabcabcabcabc, abcd", 5);
}

test "text of every kind comes back, whatever pieces it is written in" {
    var random: std.Random.DefaultPrng = .init(717);
    const r = random.random();
    const text = try testing.allocator.alloc(u8, 3 * buffer_len + 1234);
    defer testing.allocator.free(text);
    for (0..24) |round| {
        const kind = round % 6;
        for (text, 0..) |*byte, i| byte.* = switch (kind) {
            // Noise, few values, runs, what stood 1 to 40,000 before, a mix.
            0 => r.int(u8),
            1 => r.uintLessThan(u8, 3),
            2 => if (i == 0 or r.uintLessThan(u16, 300) == 0) r.int(u8) else text[i - 1],
            3 => if (i < 4 or r.uintLessThan(u16, 90) == 0) r.int(u8) else text[i - 4],
            4 => if (i < 40_000 or r.uintLessThan(u16, 60) == 0) r.int(u8) else text[i - 32_768],
            else => if (r.uintLessThan(u8, 40) == 0) r.int(u8) else 0,
        };
        // Copies of what stands anywhere before.
        if (kind == 5) for (0..200) |_| {
            const n = r.uintLessThan(usize, 900) + 1;
            const to = r.uintLessThan(usize, text.len - n);
            std.mem.copyForwards(u8, text[to..][0..n], text[r.uintAtMost(usize, to)..][0..n]);
        };
        const len = if (round < 6) text.len else r.uintLessThan(usize, text.len);
        _ = try roundTrip(text[0..len], r.uintLessThan(usize, 9000) + 1);
    }
}

test "a run of any length costs next to nothing" {
    const text = try testing.allocator.alloc(u8, 3_000_000);
    defer testing.allocator.free(text);
    @memset(text, 0);
    try testing.expect(try roundTrip(text, 5121) < 3500);
}

test "a code is never longer than it may be, and is full" {
    // Weights as Fibonacci's have the deepest tree there is.
    var counts: [literal_symbols]u32 = @splat(0);
    var a: u32 = 1;
    var b: u32 = 1;
    for (counts[0..40]) |*count| {
        count.* = a;
        const sum = a + b;
        a = b;
        b = sum;
    }
    inline for (.{ 7, 15 }) |max| {
        const code: Code(literal_symbols) = .of(&counts, max);
        var place: u32 = 0;
        for (code.lengths[0..40]) |length| {
            try testing.expect(length > 0 and length <= max);
            place += @as(u32, 1) << @intCast(max - length);
        }
        try testing.expectEqual(@as(u32, 1) << max, place);
    }
}

test "the sum is the one that std counts" {
    var random: std.Random.DefaultPrng = .init(1);
    var text: [20_000]u8 = undefined;
    random.random().bytes(&text);
    @memset(text[5000..9000], 0xff);
    var ours: Adler = .{};
    var at: usize = 0;
    while (at < text.len) {
        const n = @min(text.len - at, 1 + random.random().uintLessThan(usize, 7000));
        ours.update(text[at..][0..n]);
        at += n;
        try testing.expectEqual(std.hash.Adler32.hash(text[0..at]), ours.final());
    }
}

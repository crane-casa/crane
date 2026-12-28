//! Crane's decoder beside Google's (c/dec), which says what every input means: of streams that Google's encoder made in all its ways, and of the same with
//! something wrong in them. (Millions of each went through both when the decoder was written.)

const std = @import("std");
const testing = std.testing;
const decode = @import("kit_brotli_decode");
const c = @import("brotli_c");

const Outcome = enum { finished, need_input, need_output, invalid };
const Answer = struct { outcome: Outcome, consumed: usize, produced: usize };

/// By Google's decoder, in one go: what is `in`, unpacked into `out`?
fn byGoogle(in: []const u8, out: []u8) !Answer {
    const state = c.BrotliDecoderCreateInstance(null, null, null) orelse return error.OutOfMemory;
    defer c.BrotliDecoderDestroyInstance(state);
    var in_left = in.len;
    var next_in: [*c]const u8 = in.ptr;
    var out_left = out.len;
    var next_out: [*c]u8 = out.ptr;
    const outcome: Outcome = switch (c.BrotliDecoderDecompressStream(state, &in_left, &next_in, &out_left, &next_out, null)) {
        c.BROTLI_DECODER_RESULT_SUCCESS => .finished,
        c.BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT => .need_input,
        c.BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT => .need_output,
        else => .invalid,
    };
    return .{ .outcome = outcome, .consumed = in.len - in_left, .produced = out.len - out_left };
}

/// By Crane's: in one go, or (`random`) from pieces of any size and into rooms of any size.
fn byCrane(in: []const u8, out: []u8, random: ?std.Random) !Answer {
    var decoder: decode.Decoder = try .init(testing.allocator);
    defer decoder.deinit();
    var consumed: usize = 0;
    var produced: usize = 0;
    while (true) {
        const piece = in[consumed..][0..if (random) |r| @min(in.len - consumed, r.uintAtMost(usize, @max(1, in.len / 3))) else in.len - consumed];
        const room = out[produced..][0..if (random) |r| @min(out.len - produced, r.uintAtMost(usize, @max(1, out.len / 9))) else out.len - produced];
        const progress = decoder.decompress(piece, room) catch |err| switch (err) {
            error.InvalidData => return .{ .outcome = .invalid, .consumed = consumed, .produced = produced },
            error.OutOfMemory => return err,
        };
        consumed += progress.consumed;
        produced += progress.produced;
        const outcome: Outcome = switch (progress.status) {
            .finished => .finished,
            .need_input => input: {
                try testing.expectEqual(piece.len, progress.consumed);
                if (consumed != in.len) continue;
                break :input .need_input;
            },
            .need_output => output: {
                try testing.expectEqual(room.len, progress.produced);
                if (produced != out.len) continue;
                break :output .need_output;
            },
        };
        return .{ .outcome = outcome, .consumed = consumed, .produced = produced };
    }
}

/// Bytes of a kind that the encoder has a way for.
fn make(random: std.Random, data: []u8) void {
    switch (random.uintLessThan(u8, 7)) {
        0 => random.bytes(data),
        1 => @memset(data, random.int(u8)),
        // A few letters, some more often than others.
        2 => for (data) |*byte| {
            byte.* = 'a' + @min(random.uintLessThan(u8, 26), random.uintLessThan(u8, 26));
        },
        // Copies of every length from every distance, between few new bytes.
        3 => {
            var at: usize = 0;
            while (at < data.len) {
                const new = @min(1 + random.uintAtMost(usize, 9), data.len - at);
                random.bytes(data[at..][0..new]);
                at += new;
                const distance = 1 + random.uintLessThan(usize, @min(at, @as(usize, 1) << random.uintAtMost(u4, 15)));
                const many = @min(random.uintAtMost(usize, @as(usize, 1) << random.uintAtMost(u4, 11)), data.len - at);
                for (at..at + many) |i| data[i] = data[i - distance];
                at += many;
            }
        },
        // Numbers that grow, as those of a table.
        4 => {
            var value: u32 = random.int(u16);
            for (data, 0..) |*byte, i| {
                if (i % 4 == 0) value +%= random.uintAtMost(u32, 9);
                byte.* = @truncate(value >> @intCast(i % 4 * 8));
            }
        },
        // Text, which has words of the dictionary.
        else => {
            const text = @embedFile("decode.zig") ++ @embedFile("LICENSE") ++ @embedFile("README.md");
            var at: usize = 0;
            while (at < data.len) {
                const from = random.uintLessThan(usize, text.len);
                const many = @min(data.len - at, text.len - from, if (random.boolean()) data.len else 1 + random.uintAtMost(usize, 4000));
                @memcpy(data[at..][0..many], text[from..][0..many]);
                at += many;
            }
        },
    }
}

/// `room[0..len]` with something wrong: a byte or a bit another, one gone, one too many, or its end gone.
fn damage(random: std.Random, room: []u8, len: usize) usize {
    // Most of what can go wrong is in the head of a meta-block.
    const at = random.uintLessThan(usize, if (random.boolean()) len else @min(len, 60));
    switch (random.uintLessThan(u8, 8)) {
        0 => room[at] = random.int(u8),
        1, 2 => room[at] ^= @as(u8, 1) << random.int(u3),
        3 => room[at] = 0xff,
        4 => room[at] = 0,
        5 => {
            std.mem.copyForwards(u8, room[at .. len - 1], room[at + 1 .. len]);
            return len - 1;
        },
        6 => {
            std.mem.copyBackwards(u8, room[at + 1 .. len + 1], room[at..len]);
            room[at] = random.int(u8);
            return len + 1;
        },
        else => return at,
    }
    return len;
}

/// What the two decoders say of `small`, one stream or none: the same, of all of it at once, and Crane's of pieces of it too.
fn compare(random: std.Random, small: []const u8, by_google: []u8, by_crane: []u8) !Answer {
    var google = try byGoogle(small, by_google);
    const crane = try byCrane(small, by_crane, null);
    errdefer std.debug.print("of {d} bytes: Google's {t} after {d} for {d}, Crane's {t} after {d} for {d}\n", .{ small.len, google.outcome, google.consumed, google.produced, crane.outcome, crane.consumed, crane.produced });
    // Google's asks for input first where it has more to give too.
    if (google.outcome == .need_input and crane.outcome == .need_output and google.produced == by_google.len) google.outcome = .need_output;
    // It gives more than there is room for: the one may have come to what is wrong behind that, and the other not.
    if (google.outcome == .need_output and crane.outcome == .invalid or google.outcome == .invalid and crane.outcome == .need_output) return crane;
    // Of a stream that ends too early the one may see that it is wrong before the other does.
    if (@intFromBool(google.outcome == .invalid) + @as(u2, @intFromBool(crane.outcome == .invalid)) == 1) {
        try testing.expect(google.outcome == .need_input or crane.outcome == .need_input);
        return crane;
    }
    try testing.expectEqual(google.outcome, crane.outcome);
    if (crane.outcome != .invalid) {
        try testing.expectEqual(google.produced, crane.produced);
        try testing.expectEqualSlices(u8, by_google[0..google.produced], by_crane[0..crane.produced]);
        if (crane.outcome == .finished) try testing.expectEqual(google.consumed, crane.consumed);
    }
    // The same in pieces: how far it came before it found it wrong is by chance.
    const in_pieces = try byCrane(small, by_google, random);
    if (crane.outcome == .invalid and in_pieces.outcome == .need_output) return crane;
    try testing.expectEqual(crane.outcome, in_pieces.outcome);
    if (crane.outcome != .invalid) {
        try testing.expectEqual(crane.produced, in_pieces.produced);
        try testing.expectEqualSlices(u8, by_crane[0..crane.produced], by_google[0..in_pieces.produced]);
    }
    return crane;
}

test "Crane's decoder says of each stream what Google's says, damaged ones too" {
    const seed = testing.random_seed;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const most = 1 << 16;
    const rooms = try testing.allocator.alloc(u8, most * 8);
    defer testing.allocator.free(rooms);
    const data = rooms[0..most];
    // (What a damaged stream gives may be longer than what it was made of.)
    const by_google = rooms[most..][0 .. most * 2];
    const by_crane = rooms[most * 3 ..][0 .. most * 2];
    const small_room = rooms[most * 5 ..][0 .. most * 3];
    var invalid: usize = 0;
    for (0..300) |turn| {
        const original = data[0..random.uintAtMost(usize, @as(usize, 1) << random.uintAtMost(u5, 16))];
        make(random, original);
        const quality = random.intRangeAtMost(c_int, 0, 11);
        const window_bits = random.intRangeAtMost(c_int, 10, 24);
        var len = small_room.len / 2;
        try testing.expect(c.BrotliEncoderCompress(quality, window_bits, random.intRangeAtMost(c_uint, 0, 2), original.len, original.ptr, &len, small_room.ptr) == 1);
        for (0..5) |round| {
            errdefer std.debug.print("seed {d}, turn {d}, round {d}: {d} bytes of quality {d}, window {d}\n", .{ seed, turn, round, original.len, quality, window_bits });
            if (round != 0 and len != 0) len = damage(random, small_room, len);
            // What comes after the stream is somebody else's.
            const after = random.uintAtMost(usize, 20);
            random.bytes(small_room[len..][0..after]);
            const crane = try compare(random, small_room[0 .. len + after], by_google, by_crane);
            if (round == 0) try testing.expectEqual(Answer{ .outcome = .finished, .consumed = len, .produced = original.len }, crane);
            if (round == 0) try testing.expectEqualSlices(u8, original, by_crane[0..original.len]);
            if (crane.outcome == .invalid) invalid += 1;
        }
    }
    // Damage is seen, most often.
    try testing.expect(invalid > 300);
}

/// Which symbols of an alphabet are taken more often than the others: those from `from` on and before `to`, one time in `other` not.
const Often = struct {
    from: u32 = 0,
    to: u32,
    other: u8 = 2,

    fn pick(self: Often, random: std.Random, alphabet: u32) u32 {
        return if (random.uintLessThan(u8, self.other) == 0) random.uintLessThan(u32, alphabet) else random.intRangeLessThan(u32, self.from, @min(self.to, alphabet));
    }
};

/// A stream as it is written, bit for bit.
const Bits = struct {
    bytes: [32 * 1024]u8 = @splat(0),
    len: usize = 0,

    fn put(self: *Bits, value: u32, many: u5) void {
        for (0..many) |i| {
            self.bytes[self.len / 8] |= @as(u8, @intCast(value >> @intCast(i) & 1)) << @intCast(self.len % 8);
            self.len += 1;
        }
    }

    fn stream(self: *const Bits) []const u8 {
        return self.bytes[0 .. (self.len + 7) / 8];
    }

    /// 9.2: a number from 1 to 256, of block types or of trees.
    fn putCount(self: *Bits, count: u32) void {
        if (count == 1) return self.put(0, 1);
        const bits: u5 = @intCast(std.math.log2_int(u32, count - 1));
        self.put(1 | @as(u32, bits) << 1, 4);
        self.put(count - 1 - (@as(u32, 1) << bits), bits);
    }

    /// 3.4: one to four symbols of an alphabet.
    fn putSimpleCode(self: *Bits, random: std.Random, alphabet: u32, often: Often, many: u32) void {
        const width: u5 = @intCast(std.math.log2_int_ceil(u32, alphabet));
        self.put(1 | (many - 1) << 2, 4);
        var symbols: [4]u32 = undefined;
        for (symbols[0..many], 0..) |*symbol, i| while (true) {
            symbol.* = often.pick(random, alphabet);
            if (std.mem.indexOfScalar(u32, symbols[0..i], symbol.*) == null) break;
        };
        for (symbols[0..many]) |symbol| self.put(symbol, width);
        if (many == 4) self.put(random.int(u1), 1);
    }

    /// 3.5: codes of lengths up to 15, for up to 256 symbols of an alphabet.
    fn putCode(self: *Bits, random: std.Random, alphabet: u32, often: Often) void {
        if (random.uintLessThan(u8, 3) != 0) return self.putSimpleCode(random, alphabet, often, random.intRangeAtMost(u32, 1, 4));
        // A tree whose leaves are split by chance, often one of the last: then it is deep.
        var leaves: [256]u4 = undefined;
        leaves[0..2].* = .{ 1, 1 };
        var many: usize = 2;
        const wanted = random.intRangeAtMost(usize, 3, @min(alphabet, 256));
        for (0..2000) |_| {
            if (many == wanted) break;
            const leaf = &leaves[if (random.boolean()) many - 1 else random.uintLessThan(usize, many)];
            if (leaf.* == 15) continue;
            leaf.* += 1;
            leaves[many] = leaf.*;
            many += 1;
        }
        var lengths: [704]u4 = @splat(0);
        for (leaves[0..many]) |length| while (true) {
            const symbol = if (random.uintLessThan(u8, 4) == 0) often.pick(random, alphabet) else random.uintLessThan(u32, alphabet);
            if (lengths[symbol] == 0) {
                lengths[symbol] = length;
                break;
            }
        };
        // The lengths' own codes: four bits for each of the lengths 0 to 15, and none for what repeats one. In the order of 3.5, 17 and 16 beside them.
        self.put(0, 2);
        for ([_]u5{ 1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15 }) |length| self.put(if (length < 16) 1 else 0, 2);
        var space: u32 = 1 << 15;
        for (lengths[0..alphabet]) |length| {
            self.put(@bitReverse(length), 4);
            if (length != 0) space -= @as(u32, 1 << 15) >> length;
            if (space == 0) break;
        }
    }
};

/// A stream of a kind that no encoder writes: some bytes as they are, then a meta-block with everything that one can have in its head (9.2), and behind it bits by
/// chance, each of which is part of some command.
fn makeStream(random: std.Random, bits: *Bits) void {
    bits.len = 0;
    @memset(&bits.bytes, 0);
    // 9.1: windows of 2^10 to 2^15 bytes, or of 2^16.
    const window = random.uintAtMost(u32, 6);
    if (window == 6) bits.put(0, 1) else bits.put(0x21 + window * 0x10, 7);
    const plain = random.uintAtMost(u32, 5000);
    if (plain != 0) {
        bits.put(0, 1 + 2);
        bits.put(plain - 1, 16);
        bits.put(1, 1);
        bits.len = std.mem.alignForward(usize, bits.len, 8);
        for (0..plain) |i| bits.put(if (i % 3 == 0) random.int(u8) else 'a' + random.uintLessThan(u8, 9), 8);
    }
    bits.put(1, 2);
    bits.put(1, 2);
    bits.put(random.intRangeAtMost(u32, 1 << 16, (1 << 20) - 1), 20);
    // Of literals, commands and distances: how many types of blocks, and what is said of them where there are several. (Their lengths have one symbol, so that it
    // takes no bits: 6.)
    var types: [3]u32 = undefined;
    for (&types) |*count| {
        count.* = if (random.boolean()) 1 else random.intRangeAtMost(u32, 2, 5);
        bits.putCount(count.*);
        if (count.* == 1) continue;
        bits.putCode(random, count.* + 2, .{ .to = count.* + 2 });
        const extra = [26]u5{ 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24 };
        const length = random.uintLessThan(u32, 26);
        bits.put(1, 4);
        bits.put(length, 5);
        bits.put(random.int(u32) & (@as(u32, 1) << extra[length]) - 1, extra[length]);
    }
    const postfix_bits = random.int(u2);
    const direct = random.int(u4);
    bits.put(postfix_bits, 2);
    bits.put(direct, 4);
    for (0..types[0]) |_| bits.put(random.int(u2), 2);
    // 7.3: which tree each context has, by a code with one symbol or two.
    var trees = [3]u32{ 1, types[1], 1 };
    for ([_]usize{ 0, 2 }, [_]u32{ 64, 4 }) |kind, contexts| {
        trees[kind] = if (random.boolean()) 1 else random.intRangeAtMost(u32, 2, 6);
        bits.putCount(trees[kind]);
        if (trees[kind] == 1) continue;
        const runs = random.uintAtMost(u32, 3);
        if (runs == 0) bits.put(0, 1) else bits.put(1 | (runs - 1) << 1, 5);
        // Without a symbol for runs: those are the encoder's (the test above).
        const width: u5 = @intCast(std.math.log2_int_ceil(u32, trees[kind] + runs));
        const other = random.intRangeAtMost(u32, 1, trees[kind] - 1);
        bits.put(1 | 1 << 2, 4);
        if (runs == 0) {
            bits.put(0, width);
            bits.put(other, width);
        } else {
            bits.put(runs + other, width);
            bits.put(0, width);
        }
        for (0..contexts * types[kind]) |_| bits.put(random.int(u1), 1);
        bits.put(random.int(u1), 1);
    }
    const alphabets = [3]u32{ 256, 704, 16 + @as(u32, direct) + (@as(u32, 48) << postfix_bits) };
    // Distances that are short, and commands of few literals: of others, words of the dictionary and long lengths, a few end a stream. Or, one time in three,
    // hardly anything else than words: copies of 2 to 70 bytes, from a little further back than the window goes.
    const plainly = 16 + @as(u32, direct);
    const beyond = plainly + (2 * (window + 10 - 2) << postfix_bits);
    const often: [3]Often = if (random.uintLessThan(u8, 3) == 0)
        .{ .{ .to = 256 }, .{ .from = 128, .to = 256, .other = 20 }, .{ .from = beyond, .to = beyond + (@as(u32, 4) << postfix_bits), .other = 20 } }
    else
        .{ .{ .to = 256 }, .{ .to = 128 }, .{ .to = plainly + (@as(u32, 14) << postfix_bits) } };
    for (trees, alphabets, often) |count, alphabet, which| for (0..count) |_| bits.putCode(random, alphabet, which);
    const from = (bits.len + 7) / 8;
    const rest = random.uintAtMost(usize, @min(bits.bytes.len - from, 4000));
    random.bytes(bits.bytes[from..][0..rest]);
    bits.len = (from + rest) * 8;
}

test "streams that no encoder writes" {
    const seed = testing.random_seed;
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const room = 1 << 17;
    const rooms = try testing.allocator.alloc(u8, room * 2);
    defer testing.allocator.free(rooms);
    const bits = try testing.allocator.create(Bits);
    defer testing.allocator.destroy(bits);
    var beyond_head: usize = 0;
    for (0..300) |turn| {
        errdefer std.debug.print("seed {d}, turn {d}\n", .{ seed, turn });
        makeStream(random, bits);
        const google = try byGoogle(bits.stream(), rooms[0..room]);
        const crane = try compare(random, bits.stream(), rooms[0..room], rooms[room..]);
        if (google.produced > 5000 or crane.outcome != .invalid) beyond_head += 1;
    }
    // The heads are what they are meant to be: a good part of the streams gives something behind its plain bytes.
    try testing.expect(beyond_head > 30);
}

test "words of the dictionary, one after another, as the room for them ends" {
    // No encoder writes such a stream: one command, over and over, that has no literals and copies 24 bytes from further back than there are any.
    const rooms = try testing.allocator.alloc(u8, 2 * 60_000);
    defer testing.allocator.free(rooms);
    // By transform, once as much has come out as a window of 1,008 bytes has: before that it is one of the next 31, and there are 121.
    for (0..90) |transform| {
        errdefer std.debug.print("transform {d}\n", .{transform});
        const distance = 1008 + 1 + (@as(u32, @intCast(transform)) << 5) + 7;
        var stream: Bits = .{};
        // A window of 2^10; the last meta-block, of 2^20 bytes; one type of blocks each, no direct distances, one context mode, and one tree each, of one symbol.
        stream.put(0x21, 7);
        stream.put(1, 1);
        stream.put(0, 1);
        stream.put(1, 2);
        stream.put((1 << 20) - 1, 20);
        stream.put(0, 3 + 6 + 2 + 2);
        stream.put(1, 4);
        stream.put('a', 8);
        stream.put(1, 4);
        stream.put(192 + 4, 10);
        // 4: distance symbols from the 16th on have 1 + half of their number more bits.
        var half: u5 = 0;
        while (((@as(u32, 2) << (half + 2)) - 4) + 1 <= distance) half += 1;
        const extra = half + 1;
        const is_upper = distance >= (@as(u32, 3) << extra) - 4 + 1;
        stream.put(1, 4);
        stream.put(16 + @as(u32, half) * 2 + @intFromBool(is_upper), 6);
        while (stream.len < 16 * 1024 * 8) {
            stream.put(2, 3);
            stream.put(distance - 1 - ((@as(u32, if (is_upper) 3 else 2) << extra) - 4), extra);
        }
        const small = stream.stream();
        const google = try byGoogle(small, rooms[0..60_000]);
        const crane = try byCrane(small, rooms[60_000..], null);
        try testing.expectEqual(Outcome.need_output, google.outcome);
        try testing.expectEqual(google.outcome, crane.outcome);
        try testing.expectEqualSlices(u8, rooms[0..60_000], rooms[60_000..]);
    }
}

test "a stream that fills its room exactly is whole, and no other" {
    const foo = [_]u8{ 0x21, 0x08, 0x00, 0x04, 'f', 'o', 'o', 0x03 };
    var room: [4]u8 = undefined;
    try testing.expect(decode.whole(testing.allocator, &foo, room[0..3]));
    try testing.expectEqualStrings("foo", room[0..3]);
    try testing.expect(!decode.whole(testing.allocator, &foo, &room));
    try testing.expect(!decode.whole(testing.allocator, &foo, room[0..2]));
    try testing.expect(!decode.whole(testing.allocator, foo[0..7], room[0..3]));
}

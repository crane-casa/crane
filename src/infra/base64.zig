//! WHATWG Infra Base64 Operations
//!
//! Spec: https://infra.spec.whatwg.org/#forgiving-base64
//!
//! Forgiving Base64 encode and decode operations. The "forgiving" decode
//! algorithm strips ASCII whitespace before decoding.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub const Base64Error = error{
    InvalidBase64,
    OutOfMemory,
};

pub fn forgivingBase64Encode(allocator: Allocator, data: []const u8) ![]const u8 {
    const result = try allocator.alloc(u8, encodedLength(data.len));
    encodeInto(result, data);
    return result;
}

/// How many characters `length` bytes are encoded in: four for each three, the last of them "=" where a byte or two is missing.
pub fn encodedLength(length: usize) usize {
    return std.base64.standard.Encoder.calcSize(length);
}

/// `data` encoded into `output`, which is `encodedLength(data.len)` long (RFC 4648, section 4).
pub fn encodeInto(output: []u8, data: []const u8) void {
    invariant.assert(output.len == encodedLength(data.len), @src());
    var in: usize = 0;
    var out: usize = 0;
    // Twelve bits at a time, by the two characters they are: the eight characters of six bytes are four loads.
    while (in + 8 <= data.len) : (in += 6) {
        const bits = std.mem.readInt(u64, data[in..][0..8], .big);
        inline for (0..4) |i| output[out + 2 * i ..][0..2].* = pairs[@as(u12, @truncate(bits >> (52 - 12 * i)))];
        out += 8;
    }
    while (in + 3 <= data.len) : (in += 3) {
        const bits = std.mem.readInt(u24, data[in..][0..3], .big);
        output[out..][0..2].* = pairs[bits >> 12];
        output[out + 2 ..][0..2].* = pairs[@as(u12, @truncate(bits))];
        out += 4;
    }
    switch (data.len - in) {
        0 => {},
        1 => {
            output[out..][0..2].* = pairs[@as(u12, data[in]) << 4];
            output[out + 2 ..][0..2].* = "==".*;
        },
        else => {
            const bits = std.mem.readInt(u16, data[in..][0..2], .big);
            output[out..][0..2].* = pairs[bits >> 4];
            output[out + 2 ..][0..2].* = .{ alphabet[@as(u4, @truncate(bits)) * @as(u6, 4)], '=' };
        },
    }
}

/// RFC 4648 Table 1: The Base 64 Alphabet.
const alphabet = std.base64.standard_alphabet_chars;

/// The two characters of each twelve bits.
const pairs: [1 << 12][2]u8 = blk: {
    @setEvalBranchQuota(10_000);
    // Each pair as one number: the compiler goes through the whole of an array of arrays for each one that is put into it (0.6 s, GitHub #2611).
    var made: [1 << 12]u16 = undefined;
    for (&made, 0..) |*pair, bits| pair.* = @bitCast([2]u8{ alphabet[bits >> 6], alphabet[bits & 63] });
    break :blk @bitCast(made);
};

/// Infra "forgiving-base64 decode": the bytes `data` encodes, or
/// error.InvalidBase64 for "failure".
///
/// Not RFC 4648 decoding, which std.base64 does: that demands padding and
/// rejects set bits past the last whole byte, where this allows the padding
/// to be missing and discards the extra bits (step 9).
pub fn forgivingBase64Decode(allocator: Allocator, data: []const u8) Base64Error![]u8 {
    const output = try allocator.alloc(u8, mostDecoded(data.len));
    errdefer allocator.free(output);
    const decoded = try decodeInto(output, data);
    // `free` is told the length that was asked for.
    return allocator.realloc(output, decoded.len);
}

/// The most bytes that `length` characters decode to, and `decodeInto` writes.
pub fn mostDecoded(length: usize) usize {
    return length / 4 * 3 + 3;
}

/// `forgivingBase64Decode` into `output`, which has room for `mostDecoded(data.len)` bytes: the part of it that is written.
///
/// One pass over what steps 1 to 10 pass over one after the other. Without its whitespace (step 1) a text that decodes is characters of the
/// alphabet, four to each three bytes and at the end two or three of them or none (step 3: not one), and "=" for each that is missing there,
/// or none (step 2 takes them away where the length divides by four, and any other "=" is no character of the alphabet: step 4).
pub fn decodeInto(output: []u8, data: []const u8) error{InvalidBase64}![]u8 {
    invariant.assert(output.len >= mostDecoded(data.len), @src());
    var in: usize = 0;
    var out: usize = 0;
    // The characters since the last whole three bytes, and their bits.
    var count: u32 = 0;
    var bits: u32 = 0;
    while (true) {
        // Steps 5 to 8 of what most of a text is: characters side by side. Of a long one sixty-four are asked about once, and where one of
        // them is none of the alphabet what was written of them is written over.
        while (in + 64 <= data.len) : (in += 64) {
            const from = data[in..][0..64];
            const to = output[out..][0 .. 48 + 1];
            var of_all: u32 = 0;
            inline for (0..16) |i| {
                const four = threeBytes(from[4 * i ..][0..4]);
                std.mem.writeInt(u32, to[3 * i ..][0..4], four, .little);
                of_all |= four;
            }
            if (of_all & no_character != 0) break;
            out += 48;
        }
        while (in + 4 <= data.len) : (in += 4) {
            const four = threeBytes(data[in..][0..4]);
            if (four & no_character != 0) break;
            std.mem.writeInt(u32, output[out..][0..4], four, .little);
            out += 3;
        }
        // The next ones by themselves, until the bytes are whole again.
        while (in < data.len) {
            const byte = data[in];
            in += 1;
            if (isAsciiWhitespace(byte)) continue;
            if (byte == '=') {
                if (!endsWithPadding(count, data[in..])) return error.InvalidBase64;
                in = data.len;
                break;
            }
            const value = places[3][byte];
            if (value & no_character != 0) return error.InvalidBase64;
            bits = bits << 6 | value >> 16;
            count += 1;
            if (count == 4) {
                std.mem.writeInt(u24, output[out..][0..3], @truncate(bits), .big);
                out += 3;
                count = 0;
                bits = 0;
                break;
            }
        }
        if (in == data.len) break;
    }
    // Step 9: "If it contains 12 bits, then discard the last four and interpret the remaining eight as an 8-bit big-endian number"; of 18
    // the last two are discarded.
    switch (count) {
        0 => {},
        1 => return error.InvalidBase64,
        2 => {
            output[out] = @truncate(bits >> 4);
            out += 1;
        },
        else => {
            std.mem.writeInt(u16, output[out..][0..2], @truncate(bits >> 2), .big);
            out += 2;
        },
    }
    return output[0..out];
}

/// Step 2, at the first "=", `count` characters into its four: whether the rest is the other "=" these lack, and whitespace.
fn endsWithPadding(count: u32, rest: []const u8) bool {
    if (count < 2) return false;
    var missing = 4 - count - 1;
    for (rest) |byte| {
        if (isAsciiWhitespace(byte)) continue;
        if (byte != '=' or missing == 0) return false;
        missing -= 1;
    }
    return missing == 0;
}

/// The three bytes that four characters stand for, the first of them lowest; `no_character` above them when one is none of the alphabet.
inline fn threeBytes(four: *const [4]u8) u32 {
    return places[0][four[0]] | places[1][four[1]] | places[2][four[2]] | places[3][four[3]];
}

/// The six bits a character stands for, where each of four has them in the three bytes, the first byte lowest: a text is written with no
/// byte moved.
const places: [4][256]u32 = blk: {
    @setEvalBranchQuota(10_000);
    var made: [4][256]u32 = @splat(@splat(no_character));
    for (alphabet, 0..) |character, value| for (0..4) |place| {
        made[place][character] = @byteSwap(@as(u32, value) << (18 - 6 * place) << 8);
    };
    break :blk made;
};
const no_character: u32 = 1 << 24;

const ascii_whitespace_table = blk: {
    var table: [256]bool = @as([256]bool, @splat(false));
    table[0x09] = true;
    table[0x0A] = true;
    table[0x0C] = true;
    table[0x0D] = true;
    table[0x20] = true;
    break :blk table;
};

inline fn isAsciiWhitespace(c: u8) bool {
    return ascii_whitespace_table[c];
}

/// WPT's own vectors, fetch/data-urls/resources/base64.json: the input, and
/// the decoded bytes or null for failure.
const Vector = struct { input: []const u8, output: ?[]const u8 };
const wpt_vectors = [_]Vector{
    .{ .input = "", .output = &[_]u8{} },
    .{ .input = "abcd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = " abcd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "abcd ", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = " abcd===", .output = null },
    .{ .input = "abcd=== ", .output = null },
    .{ .input = "abcd ===", .output = null },
    .{ .input = "a", .output = null },
    .{ .input = "ab", .output = &[_]u8{105} },
    .{ .input = "abc", .output = &[_]u8{ 105, 183 } },
    .{ .input = "abcde", .output = null },
    .{ .input = "\xf0\x90\x80\x80", .output = null },
    .{ .input = "=", .output = null },
    .{ .input = "==", .output = null },
    .{ .input = "===", .output = null },
    .{ .input = "====", .output = null },
    .{ .input = "=====", .output = null },
    .{ .input = "a=", .output = null },
    .{ .input = "a==", .output = null },
    .{ .input = "a===", .output = null },
    .{ .input = "a====", .output = null },
    .{ .input = "a=====", .output = null },
    .{ .input = "ab=", .output = null },
    .{ .input = "ab==", .output = &[_]u8{105} },
    .{ .input = "ab===", .output = null },
    .{ .input = "ab====", .output = null },
    .{ .input = "ab=====", .output = null },
    .{ .input = "abc=", .output = &[_]u8{ 105, 183 } },
    .{ .input = "abc==", .output = null },
    .{ .input = "abc===", .output = null },
    .{ .input = "abc====", .output = null },
    .{ .input = "abc=====", .output = null },
    .{ .input = "abcd=", .output = null },
    .{ .input = "abcd==", .output = null },
    .{ .input = "abcd===", .output = null },
    .{ .input = "abcd====", .output = null },
    .{ .input = "abcd=====", .output = null },
    .{ .input = "abcde=", .output = null },
    .{ .input = "abcde==", .output = null },
    .{ .input = "abcde===", .output = null },
    .{ .input = "abcde====", .output = null },
    .{ .input = "abcde=====", .output = null },
    .{ .input = "=a", .output = null },
    .{ .input = "=a=", .output = null },
    .{ .input = "a=b", .output = null },
    .{ .input = "a=b=", .output = null },
    .{ .input = "ab=c", .output = null },
    .{ .input = "ab=c=", .output = null },
    .{ .input = "abc=d", .output = null },
    .{ .input = "abc=d=", .output = null },
    .{ .input = "ab\x0bcd", .output = null },
    .{ .input = "ab\xe3\x80\x80cd", .output = null },
    .{ .input = "ab\xe3\x80\x81cd", .output = null },
    .{ .input = "ab\x09cd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab\x0acd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab\x0ccd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab\x0dcd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab cd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab\xc2\xa0cd", .output = null },
    .{ .input = "ab\x09\x0a\x0c\x0d cd", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = " \x09\x0a\x0c\x0d ab\x09\x0a\x0c\x0d cd\x09\x0a\x0c\x0d ", .output = &[_]u8{ 105, 183, 29 } },
    .{ .input = "ab\x09\x0a\x0c\x0d =\x09\x0a\x0c\x0d =\x09\x0a\x0c\x0d ", .output = &[_]u8{105} },
    .{ .input = "A", .output = null },
    .{ .input = "/A", .output = &[_]u8{252} },
    .{ .input = "//A", .output = &[_]u8{ 255, 240 } },
    .{ .input = "///A", .output = &[_]u8{ 255, 255, 192 } },
    .{ .input = "////A", .output = null },
    .{ .input = "/", .output = null },
    .{ .input = "A/", .output = &[_]u8{3} },
    .{ .input = "AA/", .output = &[_]u8{ 0, 15 } },
    .{ .input = "AAAA/", .output = null },
    .{ .input = "AAA/", .output = &[_]u8{ 0, 0, 63 } },
    .{ .input = "\x00nonsense", .output = null },
    .{ .input = "abcd\x00nonsense", .output = null },
    .{ .input = "YQ", .output = &[_]u8{97} },
    .{ .input = "YR", .output = &[_]u8{97} },
    .{ .input = "~~", .output = null },
    .{ .input = "..", .output = null },
    .{ .input = "--", .output = null },
    .{ .input = "__", .output = null },
};

test "forgiving-base64 decode matches WPT's vectors" {
    for (wpt_vectors) |vector| {
        const decoded = forgivingBase64Decode(std.testing.allocator, vector.input) catch |err| switch (err) {
            error.InvalidBase64 => {
                if (vector.output != null) {
                    std.debug.print("failed to decode \"{s}\"\n", .{vector.input});
                    return error.TestUnexpectedResult;
                }
                continue;
            },
            else => return err,
        };
        defer std.testing.allocator.free(decoded);
        const expected = vector.output orelse {
            std.debug.print("decoded \"{s}\", which is not base64\n", .{vector.input});
            return error.TestUnexpectedResult;
        };
        try std.testing.expectEqualSlices(u8, expected, decoded);
    }
}

test "forgiving-base64 encode pads to a multiple of four" {
    const cases = [_][2][]const u8{
        .{ "", "" },
        .{ "f", "Zg==" },
        .{ "fo", "Zm8=" },
        .{ "foo", "Zm9v" },
        .{ "\xff\xfe", "//4=" },
    };
    for (cases) |case| {
        const encoded = try forgivingBase64Encode(std.testing.allocator, case[0]);
        defer std.testing.allocator.free(encoded);
        try std.testing.expectEqualStrings(case[1], encoded);
    }
}

//! UTF-8 validation that goes over a run of ASCII sixteen bytes at a time, wherever in the text it is. (std.unicode.utf8ValidateSlice does so up to the first
//! byte that is not ASCII, and takes everything after that byte by byte: a script of a megabyte with one "…" near its start cost five instructions a byte.)

const std = @import("std");
const hot = @import("invariant").hot;
const ascii = @import("ascii.zig");

/// Whether `bytes` are valid UTF-8: std.unicode.utf8ValidateSlice's answer.
pub fn utf8ValidateSlice(bytes: []const u8) bool {
    return utf8PrefixLength(bytes) == bytes.len;
}

/// How many of `bytes` are valid UTF-8 before the first character that is not whole or not valid.
pub fn utf8PrefixLength(bytes: []const u8) usize {
    var i: usize = 0;
    while (true) {
        i += ascii.countAsciiPrefix(bytes[i..]);
        if (i == bytes.len) return i;
        // Until there is ASCII again.
        while (i < bytes.len and bytes[i] >= 0x80) i += sequenceLength(bytes[i..]) orelse return i;
    }
}

/// The length of the sequence of two to four bytes that `bytes` begin with (Unicode, table 3-7, "Well-Formed UTF-8 Byte Sequences"); null where it is not one.
fn sequenceLength(bytes: []const u8) callconv(hot) ?usize {
    const lead = bytes[0];
    const length: usize, const lowest: u8, const highest: u8 = switch (lead) {
        0xC2...0xDF => .{ 2, 0x80, 0xBF },
        0xE0 => .{ 3, 0xA0, 0xBF },
        0xE1...0xEC, 0xEE...0xEF => .{ 3, 0x80, 0xBF },
        0xED => .{ 3, 0x80, 0x9F },
        0xF0 => .{ 4, 0x90, 0xBF },
        0xF1...0xF3 => .{ 4, 0x80, 0xBF },
        0xF4 => .{ 4, 0x80, 0x8F },
        else => return null,
    };
    if (bytes.len < length or bytes[1] < lowest or bytes[1] > highest) return null;
    for (bytes[2..length]) |byte| if (byte & 0xC0 != 0x80) return null;
    return length;
}

test "it says what the standard library says" {
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    var buffer: [200]u8 = undefined;
    // Sequences that are valid, and what is at their edges, among runs of ASCII of any length.
    const parts = [_][]const u8{ "\u{80}", "\u{7ff}", "\u{800}", "\u{ffff}", "\u{10000}", "\u{10ffff}", "\u{d7ff}", "\u{e000}", "\xc1\xbf", "\xe0\x9f\xbf", "\xed\xa0\x80", "\xf0\x8f\xbf\xbf", "\xf4\x90\x80\x80", "\xf5", "\x80", "\xff" };
    var valid: usize = 0;
    for (0..20_000) |_| {
        var length: usize = 0;
        while (length < 120) {
            const run = random.uintLessThan(usize, 40);
            @memset(buffer[length..][0..run], 'a');
            length += run;
            const part = parts[if (random.uintLessThan(u8, 8) == 0) random.uintLessThan(usize, parts.len) else random.uintLessThan(usize, 8)];
            @memcpy(buffer[length..][0..part.len], part);
            length += part.len;
        }
        // And one that the end cuts.
        const text = buffer[0 .. length - random.uintLessThan(usize, 3)];
        const expected = std.unicode.utf8ValidateSlice(text);
        valid += @intFromBool(expected);
        try std.testing.expectEqual(expected, utf8ValidateSlice(text));
    }
    try std.testing.expect(valid > 1_000 and valid < 19_000);
}

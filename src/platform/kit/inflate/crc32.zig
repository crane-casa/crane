//! CRC-32 as PNG (5.5, annex D), zlib and gzip have it: the reflected
//! polynomial 0xEDB88320. std.hash.Crc32 takes a byte at a time; this takes 16,
//! each through a table of its own (Kounavis and Berry, "A Systematic Approach
//! to Building High Performance, Software-based, CRC Generators", 2005), on
//! every processor and with nothing asked of it.

const std = @import("std");

/// `tables[n][b]`: the byte b, and n zero bytes after it.
const tables: [16][256]u32 = tables: {
    @setEvalBranchQuota(200_000);
    var made: [16][256]u32 = undefined;
    for (&made[0], 0..) |*entry, byte| {
        var crc: u32 = byte;
        for (0..8) |_| crc = if (crc & 1 != 0) 0xedb8_8320 ^ crc >> 1 else crc >> 1;
        entry.* = crc;
    }
    for (1..16) |n| for (&made[n], made[n - 1]) |*entry, before| {
        entry.* = before >> 8 ^ made[0][before & 0xff];
    };
    break :tables made;
};

/// The CRC-32 of `parts`, one after the other.
pub fn crc32(parts: []const []const u8) u32 {
    var crc: u32 = 0xffff_ffff;
    for (parts) |part| crc = update(crc, part);
    return ~crc;
}

fn update(before: u32, bytes: []const u8) u32 {
    var crc = before;
    var rest = bytes;
    while (rest.len >= 16) : (rest = rest[16..]) {
        var next: u32 = 0;
        inline for (0..4) |word| {
            const four = std.mem.readInt(u32, rest[word * 4 ..][0..4], .little) ^ if (word == 0) crc else 0;
            inline for (0..4) |byte| next ^= tables[15 - word * 4 - byte][four >> (8 * byte) & 0xff];
        }
        crc = next;
    }
    for (rest) |byte| crc = crc >> 8 ^ tables[0][(crc ^ byte) & 0xff];
    return crc;
}

test "crc32: the check value, and the standard library's answer for any length, in one part or several" {
    try std.testing.expectEqual(0xcbf4_3926, crc32(&.{"123456789"}));
    try std.testing.expectEqual(0, crc32(&.{""}));
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    var bytes: [200]u8 = undefined;
    random.bytes(&bytes);
    for (0..bytes.len + 1) |len| {
        const cut = random.uintAtMost(usize, len);
        const expected = std.hash.Crc32.hash(bytes[0..len]);
        try std.testing.expectEqual(expected, crc32(&.{bytes[0..len]}));
        try std.testing.expectEqual(expected, crc32(&.{ bytes[0..cut], bytes[cut..len] }));
    }
}

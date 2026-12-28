//! CRC-32 as PNG (5.5, annex D), zlib and gzip have it: the reflected
//! polynomial 0xEDB88320. std.hash.Crc32 takes a byte at a time; this takes 16,
//! each through a table of its own (Kounavis and Berry, "A Systematic Approach
//! to Building High Performance, Software-based, CRC Generators", 2005), on
//! every processor and with nothing asked of it.
//!
//! Where the processor multiplies without carries (x86's PCLMULQDQ), a long
//! part is folded 64 bytes at a time instead, a tenth of the work (Gopal and
//! others, "Fast CRC Computation for Generic Polynomials Using PCLMULQDQ
//! Instruction", Intel, 2009); and where the program is built for one that has
//! the sum itself as an instruction (ARM's CRC32X), that is asked.

const std = @import("std");
const builtin = @import("builtin");
const hot = @import("invariant").hot;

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
    if (comptime by_instruction) return updateByInstruction(before, bytes);
    // (To ask the processor what it is costs as much as some hundred bytes do.)
    if (comptime can_fold) if (bytes.len >= 1024 and multipliesWithoutCarries()) {
        const whole = bytes.len - bytes.len % 16;
        return updateByTables(folded(before, bytes[0..whole]), bytes[whole..]);
    };
    return updateByTables(before, bytes);
}

fn updateByTables(before: u32, bytes: []const u8) u32 {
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

const by_instruction = builtin.cpu.arch == .aarch64 and std.Target.aarch64.featureSetHas(builtin.cpu.features, .crc);

fn updateByInstruction(before: u32, bytes: []const u8) u32 {
    var crc = before;
    const eights = @as([*]align(1) const [8]u8, @ptrCast(bytes.ptr))[0 .. bytes.len / 8];
    for (eights) |eight| crc = asm ("crc32x %[out:w], %[crc:w], %[data:x]"
        : [out] "=r" (-> u32),
        : [crc] "r" (crc),
          [data] "r" (std.mem.readInt(u64, &eight, .little)),
    );
    for (bytes[eights.len * 8 ..]) |byte| crc = crc >> 8 ^ tables[0][(crc ^ byte) & 0xff];
    return crc;
}

const can_fold = builtin.cpu.arch == .x86_64;

const Two = @Vector(2, u64);

/// Whether this processor has PCLMULQDQ (CPUID's leaf 1, bit 1 of ECX).
fn multipliesWithoutCarries() bool {
    var leaf: u32 = 1;
    var features: u32 = 0;
    var second: u32 = undefined;
    var fourth: u32 = undefined;
    asm volatile ("cpuid"
        : [eax] "={eax}" (leaf),
          [ebx] "={ebx}" (second),
          [ecx] "={ecx}" (features),
          [edx] "={edx}" (fourth),
        : [leaf] "{eax}" (leaf),
          [subleaf] "{ecx}" (features),
    );
    return features & 2 != 0;
}

/// One number of `a` times one of `b`: the low ones for 0x00, the high ones for
/// 0x11, the high one of `a` and the low one of `b` for 0x01.
fn times(comptime which: u8, a: Two, b: Two) callconv(hot) Two {
    return asm (std.fmt.comptimePrint("pclmulqdq $0x{x:0>2}, %[b], %[out]", .{which})
        : [out] "=x" (-> Two),
        : [a] "0" (a),
          [b] "x" (b),
    );
}

/// `bytes`, 64 or more and whole sixteens of them. The numbers are the powers of
/// x that the paper names, of this polynomial with its bits the other way round.
fn folded(before: u32, bytes: []const u8) u32 {
    const by_64: Two = .{ 0x1_5444_2bd4, 0x1_c6e4_1596 };
    const by_16: Two = .{ 0x1_7519_97d0, 0x0_ccaa_009e };
    const sixteens = @as([*]align(1) const Two, @ptrCast(bytes.ptr))[0 .. bytes.len / 16];
    var four: [4]Two = sixteens[0..4].*;
    four[0] ^= .{ before, 0 };
    var rest = sixteens[4..];
    while (rest.len >= 4) : (rest = rest[4..]) {
        for (&four, rest[0..4]) |*one, next| one.* = times(0x00, one.*, by_64) ^ times(0x11, one.*, by_64) ^ next;
    }
    var last = four[0];
    for (four[1..]) |next| last = times(0x00, last, by_16) ^ times(0x11, last, by_16) ^ next;
    for (rest) |next| last = times(0x00, last, by_16) ^ times(0x11, last, by_16) ^ next;
    // 128 bits to 64, those to 32, by the same tables as everything else: no more is left of the paper to do.
    const bits: [16]u8 = @bitCast(last);
    return updateByTables(0, &bits);
}

test "crc32: the check value, and the standard library's answer for any length, in one part or several" {
    try std.testing.expectEqual(0xcbf4_3926, crc32(&.{"123456789"}));
    try std.testing.expectEqual(0, crc32(&.{""}));
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();
    var bytes: [5000]u8 = undefined;
    random.bytes(&bytes);
    for (0..400) |turn| {
        const len = if (turn < 200) turn else random.uintAtMost(usize, bytes.len);
        const cut = random.uintAtMost(usize, len);
        const expected = std.hash.Crc32.hash(bytes[0..len]);
        try std.testing.expectEqual(expected, crc32(&.{bytes[0..len]}));
        try std.testing.expectEqual(expected, crc32(&.{ bytes[0..cut], bytes[cut..len] }));
        try std.testing.expectEqual(expected, ~updateByTables(0xffff_ffff, bytes[0..len]));
    }
}

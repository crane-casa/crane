//! ASCII fast path optimizations

const std = @import("std");
const invariant = @import("invariant");
const builtin = @import("builtin");
const hot = invariant.hot;

/// How many of `bytes` are ASCII before the first that is not.
pub fn countAsciiPrefix(bytes: []const u8) usize {
    const Lanes = @Vector(16, u8);
    var i: usize = 0;
    while (bytes.len - i >= 64) : (i += 64) {
        const at = bytes.ptr[i..];
        const a: Lanes, const b: Lanes, const c: Lanes, const d: Lanes = .{ at[0..16].*, at[16..32].*, at[32..48].*, at[48..64].* };
        if (!allAscii(a | b | c | d)) break;
    }
    while (bytes.len - i >= 16) : (i += 16) {
        const lanes: Lanes = bytes.ptr[i..][0..16].*;
        if (!allAscii(lanes)) return i + @ctz(@as(u16, @bitCast(lanes >= @as(Lanes, @splat(0x80)))));
    }
    while (i < bytes.len and bytes[i] < 0x80) i += 1;
    return i;
}

/// Whether sixteen bytes are all ASCII, by the shortest way that the processor has: the bits of their signs in a register, or the largest of them.
pub fn allAscii(lanes: @Vector(16, u8)) callconv(hot) bool {
    const high: @Vector(16, u8) = @splat(0x80);
    return if (comptime builtin.cpu.arch == .x86_64) @as(u16, @bitCast(lanes >= high)) == 0 else @reduce(.Max, lanes) < 0x80;
}

pub inline fn isAscii(bytes: []const u8) bool {
    return countAsciiPrefix(bytes) == bytes.len;
}

pub fn copyAsciiToUtf16(input: []const u8, output: []u16) usize {
    const len = @min(input.len, output.len);

    for (input[0..len], 0..) |byte, i| {
        invariant.assert(byte < 0x80, @src());
        output[i] = byte;
    }

    return len;
}

pub fn copyUtf16ToAscii(input: []const u16, output: []u8) usize {
    const len = @min(input.len, output.len);

    for (input[0..len], 0..) |code_unit, i| {
        invariant.assert(code_unit < 0x80, @src());
        output[i] = @intCast(code_unit);
    }

    return len;
}

pub fn countAsciiPrefixUtf16(code_units: []const u16) usize {
    var i: usize = 0;

    while (i < code_units.len and code_units[i] < 0x80) : (i += 1) {}

    return i;
}

// Tests

//! Lane bind621 (GitHub #621): base64 is encoded and decoded in one pass, into one block (src/infra/base64.zig). `atob(text)` and a "data:"
//! URL's body went through a copy without the whitespace and then a character at a time: 48 instructions a character, where Chrome 160
//! takes 6.5.
const std = @import("std");
const testing = std.testing;
const base64 = @import("infra").base64;
const A = testing.allocator;

test "a text is encoded, and decoded, in one block of the heap" {
    inline for (.{ base64.forgivingBase64Encode, base64.forgivingBase64Decode }) |algorithm| {
        for ([_][]const u8{ "aGVsbG8gd29ybGQ=", " aGVs\nbG8gd29y bGQ ", &@as([400]u8, @splat('a')) }) |text| {
            var counting = testing.FailingAllocator.init(A, .{});
            const made = try algorithm(counting.allocator(), text);
            defer counting.allocator().free(made);
            try testing.expectEqual(1, counting.alloc_index);
        }
    }
}

/// Infra's "forgiving-base64 decode", step by step.
fn bySteps(data: []const u8, output: *std.ArrayList(u8)) error{ Failure, OutOfMemory }!void {
    output.clearRetainingCapacity();
    // 1. "Remove all ASCII whitespace from data."
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(A);
    for (data) |byte| switch (byte) {
        '\t', '\n', 0x0c, '\r', ' ' => {},
        else => try text.append(A, byte),
    };
    // 2. "If data's code point length divides by 4 leaving no remainder, then: if data ends with one or two U+003D (=) code points, then
    // remove them from data."
    if (text.items.len % 4 == 0) for (0..2) |_| {
        if (text.items.len != 0 and text.getLast() == '=') _ = text.pop();
    };
    // 3. "If data's code point length divides by 4 leaving a remainder of 1, then return failure."
    if (text.items.len % 4 == 1) return error.Failure;
    // 4. "If data contains a code point that is not one of [...] return failure." 5 to 8: its bits, each 24 of them three bytes.
    var bits: u64 = 0;
    var count: usize = 0;
    for (text.items) |byte| {
        const value = std.mem.indexOfScalar(u8, &std.base64.standard_alphabet_chars, byte) orelse return error.Failure;
        bits = bits << 6 | value;
        count += 6;
        if (count < 8) continue;
        count -= 8;
        try output.append(A, @truncate(bits >> @intCast(count)));
        bits &= (@as(u64, 1) << @intCast(count)) - 1;
    }
    // 9. What is left over is less than a byte, and discarded.
}

test "over generated texts the bytes are those of the standard's steps, and so is failure" {
    var random = std.Random.DefaultPrng.init(0x621);
    const r = random.random();
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(A);
    var text: [300]u8 = undefined;
    var decoded_texts: usize = 0;
    var long_ones: usize = 0;
    for (0..60_000) |round| {
        // One in four is longer than what is decoded at a time, and most of those have nothing else within.
        const length = r.uintAtMost(usize, if (round % 4 == 0) text.len else 64);
        // Characters of the alphabet, with now and then whitespace, a "=" or any byte; and one or two "=" at the end of most.
        for (text[0..length]) |*byte| byte.* = switch (r.uintLessThan(u32, if (round % 4 == 0) 2_000 else if (round % 3 == 0) 20 else 200)) {
            0 => " \t\n\x0c\r"[r.uintLessThan(usize, 5)],
            1 => if (round % 2 == 0) '=' else 'A',
            2 => if (round % 5 == 0) r.int(u8) else '/',
            else => std.base64.standard_alphabet_chars[r.uintLessThan(usize, 64)],
        };
        for (0..r.uintLessThan(usize, 3)) |back| if (length > back) {
            text[length - 1 - back] = '=';
        };
        const given = text[0..length];
        errdefer std.debug.print("of '{s}' {x}\n", .{ given, given });
        const fails = if (bySteps(given, &expected)) |_| false else |err| if (err == error.Failure) true else return err;
        if (base64.forgivingBase64Decode(A, given)) |decoded| {
            defer A.free(decoded);
            try testing.expect(!fails);
            try testing.expectEqualSlices(u8, expected.items, decoded);
            decoded_texts += 1;
            long_ones += @intFromBool(decoded.len > 48);
        } else |err| {
            try testing.expectEqual(error.InvalidBase64, err);
            try testing.expect(fails);
        }
    }
    try testing.expect(decoded_texts > 10_000 and long_ones > 2_000);
}

test "bytes of every length are encoded as RFC 4648 has it, and decoded again" {
    var random = std.Random.DefaultPrng.init(0x829);
    var bytes: [300]u8 = undefined;
    random.random().bytes(&bytes);
    // Each six bits there are, too.
    for (bytes[0..256], 0..) |*byte, i| byte.* = @truncate(i *% 57);
    var expected: [400]u8 = undefined;
    for (0..bytes.len + 1) |length| {
        errdefer std.debug.print("{d} bytes\n", .{length});
        const encoded = try base64.forgivingBase64Encode(A, bytes[0..length]);
        defer A.free(encoded);
        try testing.expectEqualStrings(std.base64.standard.Encoder.encode(&expected, bytes[0..length]), encoded);
        const decoded = try base64.forgivingBase64Decode(A, encoded);
        defer A.free(decoded);
        try testing.expectEqualSlices(u8, bytes[0..length], decoded);
    }
}

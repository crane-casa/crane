//! infra.wtf8.order: strings in the order of their UTF-16 code units, which is what "code unit less than" (Infra 4.6) and
//! URL's sort ask for, from their bytes (lane ins653, GitHub #302: URLSearchParams.sort() decoded both names of every
//! comparison).

const std = @import("std");
const testing = std.testing;
const infra = @import("infra");
const instruction_count = @import("instruction_count");

const order = infra.wtf8.order;

/// WTF-8 of `units`, a surrogate pair as one sequence.
fn encode(units: []const u16, out: []u8) []const u8 {
    var len: usize = 0;
    var i: usize = 0;
    while (i < units.len) : (i += 1) {
        var code_point: u21 = units[i];
        if (std.unicode.utf16IsHighSurrogate(units[i]) and i + 1 < units.len and std.unicode.utf16IsLowSurrogate(units[i + 1])) {
            code_point = 0x10000 + ((code_point - 0xD800) << 10) + (units[i + 1] - 0xDC00);
            i += 1;
        }
        len += std.unicode.wtf8Encode(code_point, out[len..]) catch unreachable;
    }
    return out[0..len];
}

test "every pair of a few hundred strings is in the order of its code units" {
    // Each side of every edge in the encoding, and the surrogates by themselves.
    const edges = [_]u16{ 0, 'a', 'b', 0x7F, 0x80, 0x7FF, 0x800, 0xCFFF, 0xD000, 0xD7FF, 0xD800, 0xD801, 0xDBFF, 0xDC00, 0xDC01, 0xDFFF, 0xE000, 0xEFFF, 0xF000, 0xFB03, 0xFFFF };
    var random: std.Random.DefaultPrng = .init(20261222);
    var units: [240][8]u16 = undefined;
    var lengths: [240]usize = undefined;
    var bytes: [240][32]u8 = undefined;
    var texts: [240][]const u8 = undefined;
    for (&units, &lengths, &bytes, &texts) |*of, *len, *room, *text| {
        len.* = random.random().uintAtMost(usize, 6);
        // Few values, so that many begin alike.
        const start = random.random().uintLessThan(usize, edges.len - 5);
        for (of[0..len.*]) |*unit| unit.* = edges[start + random.random().uintLessThan(usize, 6)];
        text.* = encode(of[0..len.*], room);
    }
    for (units, lengths, texts) |a, a_len, a_text| for (units, lengths, texts) |b, b_len, b_text| {
        errdefer std.log.err("{any} and {any}", .{ a[0..a_len], b[0..b_len] });
        try testing.expectEqual(std.mem.order(u16, a[0..a_len], b[0..b_len]), order(a_text, b_text));
    };
}

test "bytes that are no WTF-8 are read inside the strings, and have one order" {
    var random: std.Random.DefaultPrng = .init(20261223);
    const leads = [_]u8{ 'a', 0x80, 0xBF, 0xED, 0xEE, 0xEF, 0xF0, 0xF4, 0xFF };
    for (0..20_000) |_| {
        // Each at the end of an allocation, where a read past it is caught.
        const a = try testing.allocator.alloc(u8, random.random().uintAtMost(usize, 5));
        defer testing.allocator.free(a);
        const b = try testing.allocator.alloc(u8, random.random().uintAtMost(usize, 5));
        defer testing.allocator.free(b);
        for (a) |*byte| byte.* = leads[random.random().uintLessThan(usize, leads.len)];
        for (b) |*byte| byte.* = leads[random.random().uintLessThan(usize, leads.len)];
        const answer = order(a, b);
        try testing.expectEqual(answer.invert(), order(b, a));
        try testing.expectEqual(std.mem.eql(u8, a, b), answer == .eq);
    }
}

fn compareLong(a: []const u8, b: []const u8) void {
    std.mem.doNotOptimizeAway(order(a, b));
}

test "a long beginning that two strings share costs what its bytes do, whatever characters they are" {
    const a: [4098]u8 = @splat('n');
    var b = a;
    b[a.len - 1] = 'o';
    // As many bytes and a third of the characters: decoded one by one, the first pair costs three times the second.
    var c: [a.len]u8 = undefined;
    for (&c, 0..) |*byte, i| byte.* = "\u{20AC}"[i % 3];
    var d = c;
    d[c.len - 1] += 1;
    const one_byte = try instruction_count.perCall(20, 3, compareLong, .{ &a, &b });
    const three_bytes = try instruction_count.perCall(20, 3, compareLong, .{ &c, &d });
    errdefer std.log.err("{d} instructions for one-byte characters, {d} for three-byte ones", .{ one_byte, three_bytes });
    try testing.expect(@max(one_byte, three_bytes) < 2 * @min(one_byte, three_bytes));
}

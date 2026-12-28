//! Encoding "decode" to UTF-8 (src/encoding/text.zig): what is ASCII, most of any page's scripts and markup, is not looked at byte by byte.
//!
//! - Counted: a megabyte of a script in windows-1252, the encoding of a page that names none, took eighty instructions a byte in the release build, and as many
//!   once more where another thread had parsed the script ahead of its element.
//! - Guarded: in every encoding, cut anywhere, the text is what the decoder's UTF-16 units give, character by character.
const std = @import("std");
const testing = std.testing;
const encoding = @import("encoding");
const instruction_count = @import("instruction_count");

const Encoding = encoding.Encoding;
const all = blk: {
    var list: []const *const Encoding = &.{};
    for (@typeInfo(encoding.encoding).@"struct".decl_names) |name| {
        const value = &@field(encoding.encoding, name);
        if (@TypeOf(value) == *const Encoding) list = list ++ .{value};
    }
    break :blk list;
};

test "all encodings are here" {
    try testing.expect(all.len >= 38);
}

/// The text by the decoder's UTF-16 units.
fn byUnits(allocator: std.mem.Allocator, bytes: []const u8, of: *const Encoding) ![]u8 {
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(allocator);
    var decoder = of.newDecoder();
    var buffer: [64]u16 = undefined;
    var rest = bytes;
    while (true) {
        const result = decoder.decodeReplacement(rest, &buffer, true);
        try units.appendSlice(allocator, buffer[0..result.code_units_written]);
        rest = rest[result.bytes_consumed..];
        if (result.status != .output_full) break;
    }
    return std.unicode.utf16LeToUtf8Alloc(allocator, units.items);
}

test "a text is the same whether it is decoded whole, in pieces, or unit by unit" {
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var bytes: [300]u8 = undefined;
    for (all) |of| for (0..300) |turn| {
        // ASCII with something else in it, of the kinds that begin, go on and end a sequence.
        var length: usize = 0;
        while (length < 200) {
            const run = random.uintLessThan(usize, if (turn % 3 == 0) 4 else 60);
            for (bytes[length..][0..run]) |*byte| byte.* = random.intRangeAtMost(u8, 0x20, 0x7e);
            length += run;
            const other = random.uintLessThan(usize, 6);
            for (bytes[length..][0..other]) |*byte| byte.* = if (random.boolean()) random.intRangeAtMost(u8, 0x80, 0xff) else random.int(u8);
            length += other;
        }
        const input = bytes[0..length];
        const expected = try byUnits(allocator, input, of);
        defer allocator.free(expected);
        errdefer std.debug.print("{s}: {x}\n", .{ of.name, input });

        const whole = try encoding.text.withoutBom(allocator, input, of);
        defer whole.deinit(allocator);
        try testing.expectEqualStrings(expected, whole.chars);

        var pieces: std.ArrayList(u8) = .empty;
        defer pieces.deinit(allocator);
        var stream: encoding.text.Stream = .init(of);
        var at: usize = 0;
        while (at < input.len) {
            const next = @min(input.len, at + 1 + random.uintLessThan(usize, 70));
            try stream.decodeInto(allocator, &pieces, input[at..next], next == input.len);
            at = next;
        }
        try testing.expectEqualStrings(expected, pieces.items);

        // And where there is little room for it at a time.
        var decoder = of.newDecoder();
        var small: std.ArrayList(u8) = .empty;
        defer small.deinit(allocator);
        var room: [40]u8 = undefined;
        at = 0;
        while (true) {
            const result = decoder.decodeToUtf8Replacement(input[at..], room[0 .. 6 + random.uintLessThan(usize, 34)], true);
            try small.appendSlice(allocator, room[0..result.bytes_written]);
            at += result.bytes_consumed;
            if (result.status != .output_full) break;
        }
        try testing.expectEqualStrings(expected, small.items);
    };
}

test "a text that is UTF-8 already is not copied" {
    const allocator = testing.allocator;
    const windows_1252 = encoding.getEncoding("windows-1252").?;
    const Case = struct { bytes: []const u8, of: *const Encoding, same: ?[]const u8 };
    const cases = [_]Case{
        .{ .bytes = "", .of = windows_1252, .same = "" },
        .{ .bytes = "var a = 1;", .of = windows_1252, .same = "var a = 1;" },
        .{ .bytes = "var a = '\xe9';", .of = windows_1252, .same = null },
        .{ .bytes = "var a = '\u{e9}\u{4e2d}';", .of = encoding.UTF_8, .same = "var a = '\u{e9}\u{4e2d}';" },
        .{ .bytes = "var a = '\xe9';", .of = encoding.UTF_8, .same = null },
        // A byte order mark says what follows it.
        .{ .bytes = "\u{feff}var a = '\u{e9}';", .of = windows_1252, .same = "var a = '\u{e9}';" },
        .{ .bytes = "\xff\xfea\x00", .of = windows_1252, .same = null },
        // ASCII bytes that are something else.
        .{ .bytes = "ab", .of = &encoding.encoding.UTF_16LE, .same = null },
        .{ .bytes = "\x1b(J~", .of = &encoding.encoding.ISO_2022_JP, .same = null },
        .{ .bytes = "a", .of = &encoding.encoding.REPLACEMENT, .same = null },
    };
    for (cases) |case| {
        const same = encoding.text.asItIs(case.bytes, case.of);
        const text = try encoding.text.of(allocator, case.bytes, case.of);
        defer text.deinit(allocator);
        try testing.expectEqual(case.same == null, text.owned);
        try testing.expectEqual(case.same == null, same == null);
        if (case.same) |expected| {
            try testing.expectEqualStrings(expected, text.chars);
            try testing.expectEqual(same.?.ptr, text.chars.ptr);
        }
    }
}

fn decodeOnce(bytes: []const u8, of: *const Encoding) !void {
    const text = try encoding.text.of(testing.allocator, bytes, of);
    text.deinit(testing.allocator);
}

test "ASCII is not decoded byte by byte, whatever comes between" {
    const allocator = testing.allocator;
    const size = 1 << 20;
    const bytes = try allocator.alloc(u8, size);
    defer allocator.free(bytes);
    for ([_]*const Encoding{ encoding.UTF_8, encoding.getEncoding("windows-1252").?, &encoding.encoding.GBK, &encoding.encoding.SHIFT_JIS }) |of| {
        for ([_]usize{ 0, 1, 256 }) |others| {
            @memset(bytes, 'a');
            // One in the first bytes, or some in all of it: two bytes that are a character in each of these.
            for (0..others) |i| bytes[i * (size / 256) ..][100..102].* = "\u{e9}".*;
            const count = try instruction_count.ofThisThread(decodeOnce, .{ bytes, of });
            for (0..size / 2) |i| bytes[2 * i ..][0..2].* = "\u{e9}".*;
            const without_ascii = try instruction_count.ofThisThread(decodeOnce, .{ bytes, of });
            std.debug.print("{s}, {d} characters that are not ASCII: {d} instructions for 100 bytes, where all are not {d}\n", .{ of.name, others, count * 100 / size, without_ascii * 100 / size });
            try testing.expect(count < without_ascii / 4);
        }
    }
}

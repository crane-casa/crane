//! Lane bind621 (GitHub #621): the part of a text that `document.title` and an option's text answer with where no whitespace within has to go
//! (src/infra/string.zig `strippedAndCollapsed`), read sixteen bytes at a time.
const std = @import("std");
const testing = std.testing;
const strippedAndCollapsed = @import("infra").string.strippedAndCollapsed;

fn isWhitespace(byte: u8) bool {
    return switch (byte) {
        '\t', '\n', 0x0c, '\r', ' ' => true,
        else => false,
    };
}

/// Infra's "strip and collapse ASCII whitespace": "replace any sequence of one or more consecutive code points that are ASCII whitespace in
/// the string with a single U+0020 SPACE code point, and then remove any leading and trailing ASCII whitespace". Null when the text between
/// the whitespace around it is another.
fn bySteps(text: []const u8, room: []u8) ?[]const u8 {
    var count: usize = 0;
    var pending = false;
    for (text) |byte| {
        if (isWhitespace(byte)) {
            pending = count != 0;
            continue;
        }
        if (pending) {
            room[count] = ' ';
            count += 1;
            pending = false;
        }
        room[count] = byte;
        count += 1;
    }
    const collapsed = room[0..count];
    return if (std.mem.indexOf(u8, text, collapsed) != null) collapsed else null;
}

test "over generated texts the answer is the text with its whitespace stripped and collapsed, or none" {
    var random = std.Random.DefaultPrng.init(0x7171);
    const r = random.random();
    var text: [80]u8 = undefined;
    var room: [80]u8 = undefined;
    var some: usize = 0;
    var none: usize = 0;
    for (0..60_000) |round| {
        const length = r.uintAtMost(usize, text.len);
        // Words apart by a space, with now and then another whitespace, a second space, the vertical tab, which is none, or more than ASCII.
        for (text[0..length], 0..) |*byte, i| byte.* = switch (r.uintLessThan(u8, 200)) {
            0 => if (round % 2 == 0) "\t\n\x0c\r"[r.uintLessThan(usize, 4)] else 'w',
            1 => if (round % 3 == 0) ' ' else 'v',
            2 => 0x0b,
            3 => 0xc3,
            4...40 => if (i != 0 and text[i - 1] == ' ') 'x' else ' ',
            else => 'a',
        };
        for (0..r.uintLessThan(usize, 3)) |i| if (length > 2 * i) {
            text[i] = ' ';
            text[length - 1 - i] = '\n';
        };
        const given = text[0..length];
        errdefer std.debug.print("of '{s}' {x}\n", .{ given, given });
        const answer = strippedAndCollapsed(given);
        if (bySteps(given, &room)) |expected| {
            try testing.expectEqualStrings(expected, answer orelse return error.TestUnexpectedResult);
            some += 1;
        } else {
            try testing.expectEqual(null, answer);
            none += 1;
        }
    }
    try testing.expect(some > 5_000 and none > 5_000);
}

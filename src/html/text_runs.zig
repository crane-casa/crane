//! A text as CSS white-space processing goes over it (CSS Text 4 4.3): what
//! stands in the answer as it is written, and the white space between. A page's
//! source is written in lines, so most of the characters of its texts are
//! indentation, which collapses to nothing or to one space: sixteen bytes are
//! looked at together (GitHub #1147).
//!
//! In the browsers this is done once, when a text is laid out, and innerText
//! reads the collapsed text back (Blink's OffsetMapping, core/editing/
//! element_inner_text.cc; WebKit's text boxes; Gecko's nsTextFrame::
//! GetRenderedText). Crane keeps no text of a page beside the page, so its walk
//! has to be as cheap as that.
const std = @import("std");

const Block = @Vector(16, u8);

inline fn each(byte: u8) Block {
    return @splat(byte);
}

/// A bit for each of the sixteen bytes that `condition` holds for.
inline fn bits(condition: @Vector(16, bool)) u32 {
    return @as(u16, @bitCast(condition));
}

/// The sixteen bytes of `text` from `at` on, zeros where it has fewer.
inline fn blockAt(text: []const u8, at: usize) Block {
    return if (text.len - at >= 16) text[at..][0..16].* else shortBlock(text[at..]);
}

/// `text`, fewer than sixteen bytes, by two reads that overlap: most texts of a
/// page are as short.
inline fn shortBlock(text: []const u8) Block {
    const len = text.len;
    const whole: [2]u64 = if (len >= 8) both: {
        const last = std.mem.readInt(u64, text[len - 8 ..][0..8], .little);
        break :both .{ std.mem.readInt(u64, text[0..8], .little), last >> @intCast(8 * (15 - len)) >> 8 };
    } else if (len >= 4) one: {
        const last: u64 = std.mem.readInt(u32, text[len - 4 ..][0..4], .little);
        break :one .{ std.mem.readInt(u32, text[0..4], .little) | last << @intCast(8 * (len - 4)), 0 };
    } else if (len != 0) few: {
        const middle = @as(u64, text[len / 2]) << @intCast(8 * (len / 2));
        break :few .{ text[0] | middle | @as(u64, text[len - 1]) << @intCast(8 * (len - 1)), 0 };
    } else .{ 0, 0 };
    return @bitCast(whole);
}

/// The bytes that begin a character which is looked at by itself: a
/// bidirectional control (U+061C, U+200E, U+200F, U+202A to U+202E, U+2066 to
/// U+2069), which no white space sees, and half of a surrogate pair, which may
/// meet its other half. No byte inside a character is one of them.
inline fn aloneBits(block: Block) u32 {
    return bits(block == each(0xd8)) | bits(block == each(0xe2)) | bits(block == each(0xed));
}

/// How many bytes at the start of `text` stand in the answer as they are
/// written, whatever comes before them: characters that are no white space, and
/// single spaces between two of them. None where `text` begins with white space,
/// with one of the controls beside the tab and the line break, or with a
/// character that is looked at by itself (`aloneBits`).
pub inline fn written(text: []const u8) usize {
    var at: usize = 0;
    // The first one is as behind a space: it is no single one.
    var behind_space: u32 = 1;
    while (true) : (at += 16) {
        const block = blockAt(text, at);
        const spaces = bits(block == each(' '));
        // (Tab, line feed, vertical tab, form feed and carriage return.)
        var stops = bits(block -% each('\t') <= each('\r' - '\t')) | (spaces & (spaces << 1 | behind_space));
        if (bits(block >= each(0x80)) != 0) stops |= aloneBits(block);
        if (text.len - at < 16) stops |= @as(u32, 0xffff) << @intCast(text.len - at);
        if (stops & 0xffff != 0) {
            at += @ctz(stops);
            break;
        }
        behind_space = spaces >> 15;
    }
    return if (at != 0 and text[at - 1] == ' ') at - 1 else at;
}

/// How many bytes at the start of `text` are white space that collapses: spaces,
/// tabs, line breaks, and a carriage return that a script put there.
pub inline fn collapsible(text: []const u8) usize {
    var at: usize = 0;
    while (true) : (at += 16) {
        const block = blockAt(text, at);
        const others = ~(bits(block == each(' ')) | bits(block == each('\n')) | bits(block == each('\t')) | bits(block == each('\r'))) & 0xffff;
        if (others != 0) return at + @ctz(others);
    }
}

/// How many bytes at the start of `text` stand in a line whose white space is
/// preserved: up to its end, or to a character that is looked at by itself.
pub inline fn ofLine(text: []const u8) usize {
    var at: usize = 0;
    while (true) : (at += 16) {
        const block = blockAt(text, at);
        var stops = bits(block == each('\n')) | bits(block == each('\r'));
        if (bits(block >= each(0x80)) != 0) stops |= aloneBits(block);
        if (text.len - at < 16) stops |= @as(u32, 0xffff) << @intCast(text.len - at);
        if (stops & 0xffff != 0) return at + @ctz(stops);
    }
}

/// How many bytes the bidirectional control has that `text` begins with; 0 where
/// it begins with none.
pub inline fn markAt(text: []const u8) usize {
    if (text.len < 2 or (text[0] != 0xd8 and text[0] != 0xe2)) return 0;
    if (text[0] == 0xd8) return if (text[1] == 0x9c) 2 else 0;
    return if (text.len >= 3 and isMark(text[1], text[2])) 3 else 0;
}

/// How many bytes the bidirectional control has that `text` ends with; 0 where it
/// ends with none.
pub inline fn markBefore(text: []const u8) usize {
    if (text.len < 2 or text[text.len - 1] < 0x80) return 0;
    if (std.mem.endsWith(u8, text, "\xd8\x9c")) return 2;
    return if (text.len >= 3 and text[text.len - 3] == 0xe2 and isMark(text[text.len - 2], text[text.len - 1])) 3 else 0;
}

/// Whether the character of the bytes E2, `second` and `third` is one of them.
fn isMark(second: u8, third: u8) bool {
    return switch (second) {
        // U+200E, U+200F, and U+202A to U+202E.
        0x80 => third == 0x8e or third == 0x8f or (third >= 0xaa and third <= 0xae),
        // U+2066 to U+2069.
        0x81 => third >= 0xa6 and third <= 0xa9,
        else => false,
    };
}

/// Whether `text` is ASCII, and has none of `letter`, in either case.
pub inline fn isAsciiWithout(text: []const u8, letter: u8) bool {
    var at: usize = 0;
    while (at < text.len) : (at += 16) {
        const block = blockAt(text, at);
        if (bits(block >= each(0x80)) | bits(block | each(0x20) == each(letter | 0x20)) != 0) return false;
    }
    return true;
}

/// Whether `text` is ASCII.
pub inline fn isAscii(text: []const u8) bool {
    var at: usize = 0;
    while (at < text.len) : (at += 16) if (bits(blockAt(text, at) >= each(0x80)) != 0) return false;
    return true;
}

const testing = std.testing;

fn slowWritten(text: []const u8) usize {
    var at: usize = 0;
    while (at < text.len) : (at += 1) switch (text[at]) {
        '\t', '\n', 0x0b, 0x0c, '\r', 0xd8, 0xe2, 0xed => break,
        ' ' => if (at == 0 or text[at - 1] == ' ') break,
        else => {},
    };
    return if (at != 0 and text[at - 1] == ' ') at - 1 else at;
}

test "the runs of random texts end where a look at each byte ends them" {
    var random: std.Random.DefaultPrng = .init(1147);
    const next = random.random();
    const kinds = "abcxyzABCiI019-_ .,    \t\n\r\x0b\x0c\x00" ++ "\xc3\xa9\xe4\xb8\xad\xe2\x80\x9c\xd8\x9c\xed\xa0\xbd\xf0\x9f\x98\x80";
    var buffer: [80]u8 = undefined;
    for (0..20_000) |turn| {
        // Texts of one kind mostly, of each length.
        const text = buffer[0 .. turn % buffer.len];
        const few = 1 + next.uintLessThan(usize, kinds.len);
        for (text) |*byte| byte.* = if (next.uintLessThan(u8, 8) == 0) kinds[next.uintLessThan(usize, few)] else if (turn % 3 == 0) ' ' else 'w';
        errdefer std.debug.print("{x}\n", .{text});
        try testing.expectEqual(slowWritten(text), written(text));
        try testing.expectEqual(std.mem.indexOfNone(u8, text, " \t\n\r") orelse text.len, collapsible(text));
        try testing.expectEqual(std.mem.indexOfAny(u8, text, "\n\r\xd8\xe2\xed") orelse text.len, ofLine(text));
        const ascii = for (text) |byte| {
            if (byte >= 0x80) break false;
        } else true;
        try testing.expectEqual(ascii, isAscii(text));
        try testing.expectEqual(ascii and std.mem.indexOfAny(u8, text, "iI") == null, isAsciiWithout(text, 'i'));
    }
}

test "a character that is looked at by itself begins with a byte that no character has inside" {
    // The leads of U+0600 to U+063F, U+2000 to U+2FFF and U+D000 to U+DFFF.
    for ([_]u21{ 0x61c, 0x200e, 0x202a, 0x2066, 0xd83d, 0xde00 }) |point| {
        var bytes: [4]u8 = undefined;
        const len = try std.unicode.wtf8Encode(point, &bytes);
        try testing.expectEqual(@as(usize, 0), written(bytes[0..len]));
        try testing.expectEqual(@as(usize, 0), ofLine(bytes[0..len]));
    }
    for ([_]u8{ 0xd8, 0xe2, 0xed }) |lead| try testing.expect(lead & 0xc0 == 0xc0);
}

test "the bidirectional controls are Unicode's, and no other character is one" {
    for (0x80..0x3000) |point| {
        var bytes: [8]u8 = "xxxx\x00\x00\x00\x00".*;
        const len = try std.unicode.wtf8Encode(@intCast(point), bytes[4..]);
        const control = point == 0x61c or point == 0x200e or point == 0x200f or (point >= 0x202a and point <= 0x202e) or (point >= 0x2066 and point <= 0x2069);
        try testing.expectEqual(if (control) len else 0, markAt(bytes[4..]));
        try testing.expectEqual(if (control) len else 0, markBefore(bytes[0 .. 4 + len]));
        if (control) try testing.expectEqual(@as(usize, 0), written(bytes[4..]));
    }
    for ([_][]const u8{ "", "a", "\xe2", "\xe2\x80", "\xd8" }) |short| try testing.expect(markAt(short) == 0 and markBefore(short) == 0);
}

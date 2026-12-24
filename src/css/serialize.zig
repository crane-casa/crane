//! CSSOM §2.1 "Common Serializing Idioms": serialize an identifier - the
//! algorithm behind CSS.escape().
//!
//! https://drafts.csswg.org/cssom/#serialize-an-identifier

const std = @import("std");
const invariant = @import("invariant");

/// "To serialize an identifier means to create a string represented by the
/// concatenation of, for each character of the identifier:" the steps below.
/// `ident` is UTF-8 (a DOMString as Crane holds it; an ill-formed sequence is
/// taken as U+FFFD, as a lone surrogate would have become). Owned by the
/// caller.
pub fn serializeIdentifier(allocator: std.mem.Allocator, ident: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendIdentifier(&out, allocator, ident);
    return out.toOwnedSlice(allocator);
}

/// Append CSSOM §2.1's serialized identifier to caller-owned output.
/// Character positions are relative to `ident`, independent of `out`'s prefix.
pub fn appendIdentifier(out: *std.ArrayList(u8), allocator: std.mem.Allocator, ident: []const u8) std.mem.Allocator.Error!void {
    // CSSOM §2.1: emit valid UTF-8 unchanged only when no rule escapes it.
    unescaped: {
        var j: usize = 0;
        while (j < ident.len) {
            const cp = codePointAt(ident, j);
            const c = cp.value;
            // A non-ASCII result of length one is a malformed-byte replacement.
            if (c >= 0x80 and cp.len == 1) break :unescaped;
            if ((j == 0 and isDigit(c)) or
                (j == 1 and ident[0] == '-' and isDigit(c)) or
                (ident.len == 1 and c == '-')) break :unescaped;
            if (!(c >= 0x80 or c == '-' or c == '_' or isDigit(c) or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z'))) break :unescaped;
            j += cp.len;
        }
        return out.appendSlice(allocator, ident);
    }

    // The code points, for the "first" and "second character" tests.
    var first: ?u21 = null;
    var index: usize = 0;
    var i: usize = 0;
    var count: usize = 0;
    {
        var j: usize = 0;
        while (j < ident.len) : (count += 1) j += codePointAt(ident, j).len;
    }

    while (i < ident.len) : (index += 1) {
        const cp = codePointAt(ident, i);
        const c = cp.value;
        i += cp.len;
        if (index == 0) first = c;

        if (c == 0) {
            // "If the character is NULL (U+0000), then the REPLACEMENT
            // CHARACTER (U+FFFD)."
            try appendCodePoint(allocator, out, 0xFFFD);
        } else if ((c >= 0x01 and c <= 0x1F) or c == 0x7F) {
            // "If the character is in the range [\1-\1f] (U+0001 to U+001F)
            // or is U+007F, then the character escaped as code point."
            try escapeAsCodePoint(allocator, out, c);
        } else if (index == 0 and isDigit(c)) {
            // "If the character is the first character and is in the range
            // [0-9] (U+0030 to U+0039), then the character escaped as code
            // point."
            try escapeAsCodePoint(allocator, out, c);
        } else if (index == 1 and isDigit(c) and first.? == '-') {
            // "If the character is the second character and is in the range
            // [0-9] (U+0030 to U+0039) and the first character is a "-"
            // (U+002D), then the character escaped as code point."
            try escapeAsCodePoint(allocator, out, c);
        } else if (index == 0 and c == '-' and count == 1) {
            // "If the character is the first character and is a "-"
            // (U+002D), and there is no second character, then the escaped
            // character."
            try out.appendSlice(allocator, "\\-");
        } else if (c >= 0x80 or c == '-' or c == '_' or isDigit(c) or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z')) {
            // "If the character is not handled by one of the above rules and
            // is greater than or equal to U+0080, is "-" (U+002D) or "_"
            // (U+005F), or is in one of the ranges [0-9], [A-Z] or [a-z],
            // then the character itself."
            try appendCodePoint(allocator, out, c);
        } else {
            // "Otherwise, the escaped character."
            try out.append(allocator, '\\');
            try appendCodePoint(allocator, out, c);
        }
    }
}

/// `serializeIdentifier` of a text whose characters are each below U+0100, one byte here: the serialized identifier writes itself, in the
/// same characters, where its reader has room (CSS.escape() in the binding, dom.CallCharacters; GitHub #971).
pub const Escaped = struct {
    characters: []const u8,

    /// What the steps do with a character that is neither the first one nor the second.
    const Step = enum { itself, escaped, code_point, null };

    const steps: [256]Step = table: {
        var table: [256]Step = undefined;
        for (&table, 0..) |*step, c| step.* = switch (c) {
            0 => .null,
            0x01...0x1F, 0x7F => .code_point,
            0x80...0xFF, '-', '_', '0'...'9', 'A'...'Z', 'a'...'z' => .itself,
            else => .escaped,
        };
        break :table table;
    };

    /// The longest that one character becomes: a "\", two digits and a space.
    pub fn most(self: Escaped) usize {
        return 4 * self.characters.len;
    }

    /// The characters it wrote; null where there is a NULL, which becomes U+FFFD, no character of theirs.
    pub fn write(self: Escaped, room: []u8) ?[]const u8 {
        const ident = self.characters;
        var to: usize = 0;
        for (ident, 0..) |c, i| {
            const first_digit = isDigit(c) and (i == 0 or (i == 1 and ident[0] == '-'));
            const step: Step = if (first_digit) .code_point else if (c == '-' and ident.len == 1) .escaped else steps[c];
            switch (step) {
                .itself => {
                    room[to] = c;
                    to += 1;
                },
                .escaped => {
                    room[to..][0..2].* = .{ '\\', c };
                    to += 2;
                },
                .code_point => {
                    room[to] = '\\';
                    to += 1;
                    if (c >= 0x10) {
                        room[to] = hex[c >> 4];
                        to += 1;
                    }
                    room[to..][0..2].* = .{ hex[c & 0xF], ' ' };
                    to += 2;
                },
                .null => return null,
            }
        }
        return room[0..to];
    }

    const hex = "0123456789abcdef";
};

fn isDigit(c: u21) bool {
    return c >= '0' and c <= '9';
}

/// "To escape a character as code point means to create a string of "\"
/// (U+005C), followed by the Unicode code point as the smallest possible
/// number of hexadecimal digits in the range 0-9 a-f (U+0030 to U+0039 and
/// U+0061 to U+0066) to represent the code point in base 16, followed by a
/// single SPACE (U+0020)."
fn escapeAsCodePoint(allocator: std.mem.Allocator, out: *std.ArrayList(u8), c: u21) !void {
    var buf: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "\\{x} ", .{c}) catch |err| invariant.unexpected(err, @src());
    try out.appendSlice(allocator, text);
}

fn appendCodePoint(allocator: std.mem.Allocator, out: *std.ArrayList(u8), c: u21) !void {
    // A lone surrogate - the DOMString's own, kept as WTF-8 - is "the
    // character itself" too: its three-byte encoding.
    if (c >= 0xD800 and c <= 0xDFFF) return out.appendSlice(allocator, &.{ 0xED, 0x80 | @as(u8, @intCast((c >> 6) & 0x3F)), 0x80 | @as(u8, @intCast(c & 0x3F)) });
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(c, &buf) catch std.unicode.utf8Encode(0xFFFD, &buf) catch |err| invariant.unexpected(err, @src());
    try out.appendSlice(allocator, buf[0..n]);
}

const CodePoint = struct { value: u21, len: usize };

/// The code point at `i`; an ill-formed sequence is U+FFFD, one byte long.
fn codePointAt(s: []const u8, i: usize) CodePoint {
    const len = std.unicode.utf8ByteSequenceLength(s[i]) catch return .{ .value = 0xFFFD, .len = 1 };
    if (i + len > s.len) return .{ .value = 0xFFFD, .len = 1 };
    const value = std.unicode.utf8Decode(s[i .. i + len]) catch return surrogateAt(s[i .. i + len]) orelse .{ .value = 0xFFFD, .len = 1 };
    return .{ .value = value, .len = len };
}

/// A lone surrogate in WTF-8 (ED A0..BF xx), as a DOMString converted from
/// JavaScript keeps one: a code point of its own, which CSSOM's serialize an
/// identifier leaves as itself. Read as ill-formed UTF-8 it became three
/// U+FFFD (css/cssom/escape.html "Surrogates": CSS.escape('\uDF06') is
/// '\uDF06' in Chrome 157, Firefox 160 and Safari 27.2).
fn surrogateAt(bytes: []const u8) ?CodePoint {
    if (bytes.len != 3 or bytes[0] != 0xED or bytes[1] < 0xA0 or bytes[1] > 0xBF or bytes[2] & 0xC0 != 0x80) return null;
    const value = (@as(u21, bytes[0] & 0x0F) << 12) | (@as(u21, bytes[1] & 0x3F) << 6) | @as(u21, bytes[2] & 0x3F);
    return .{ .value = value, .len = 3 };
}

fn expectSerialized(input: []const u8, expected: []const u8) !void {
    const got = try serializeIdentifier(std.testing.allocator, input);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

test "a lone surrogate (WTF-8) is the character itself" {
    try expectSerialized("\xED\xBC\x86", "\xED\xBC\x86");
    try expectSerialized("\xED\xA0\xB4", "\xED\xA0\xB4");
    // Through the escaping path too: after a leading digit.
    try expectSerialized("1\xED\xBC\x86", "\\31 \xED\xBC\x86");
    // Truly ill-formed bytes are still U+FFFD each.
    try expectSerialized("\xED\x80", "\u{FFFD}\u{FFFD}");
}

test "NULL becomes U+FFFD" {
    try expectSerialized("\x00", "\u{FFFD}");
    try expectSerialized("a\x00", "a\u{FFFD}");
    try expectSerialized("\x00b", "\u{FFFD}b");
}

test "a leading digit, and a digit after a leading -, are escaped as code points" {
    try expectSerialized("0a", "\\30 a");
    try expectSerialized("1a2b3c", "\\31 a2b3c");
    try expectSerialized("-0a", "-\\30 a");
    try expectSerialized("-1a2b3c", "-\\31 a2b3c");
    // Only right after a leading '-'.
    try expectSerialized("--a", "--a");
    try expectSerialized("a0", "a0");
}

test "a lone - is escaped as a character; - with more is not" {
    try expectSerialized("-", "\\-");
    try expectSerialized("-a", "-a");
    try expectSerialized("--", "--");
}

test "control characters and U+007F are escaped as code points, in lower-case hex with a trailing space" {
    try expectSerialized("\x01\x02\x1E\x1F", "\\1 \\2 \\1e \\1f ");
    try expectSerialized("\x7F", "\\7f ");
}

test "U+0080 and above, -, _, and ASCII letters and digits are themselves" {
    try expectSerialized("\u{80}\u{2D}\u{5F}\u{A9}", "\u{80}-_\u{A9}");
    try expectSerialized("\u{A0}\u{A1}\u{A2}", "\u{A0}\u{A1}\u{A2}");
    try expectSerialized("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789");
    try expectSerialized("\u{1D306}", "\u{1D306}");
}

test "every other character is escaped as itself" {
    try expectSerialized(" !xy", "\\ \\!xy");
    try expectSerialized("&", "\\&");
    try expectSerialized("a#b.c", "a\\#b\\.c");
    try expectSerialized("\\", "\\\\");
}

test "the empty string serializes to the empty string" {
    try expectSerialized("", "");
}

/// `characters` escaped a byte a character, beside the same text's in UTF-8.
fn expectAsSerialized(characters: []const u8) !void {
    const allocator = std.testing.allocator;
    const escaped: Escaped = .{ .characters = characters };
    const room = try allocator.alloc(u8, escaped.most());
    defer allocator.free(room);
    var utf8: std.ArrayList(u8) = .empty;
    defer utf8.deinit(allocator);
    for (characters) |c| try appendCodePoint(allocator, &utf8, c);
    const expected = try serializeIdentifier(allocator, utf8.items);
    defer allocator.free(expected);
    const got = escaped.write(room) orelse return std.testing.expect(std.mem.indexOfScalar(u8, characters, 0) != null);
    var got_utf8: std.ArrayList(u8) = .empty;
    defer got_utf8.deinit(allocator);
    for (got) |c| try appendCodePoint(allocator, &got_utf8, c);
    try std.testing.expectEqualStrings(expected, got_utf8.items);
}

test "a text of one byte a character is escaped as its UTF-8 is: each character by itself, first, second after a dash and later, and texts drawn at random" {
    for (0..256) |c| {
        const byte: u8 = @intCast(c);
        for ([_][]const u8{ &.{byte}, &.{ '-', byte }, &.{ 'a', byte }, &.{ byte, '1' }, &.{ '-', '-', byte }, &.{ byte, byte, byte } }) |text| try expectAsSerialized(text);
    }
    var draw: std.Random.DefaultPrng = .init(std.testing.random_seed);
    for (0..2000) |_| {
        var text: [40]u8 = undefined;
        const length = draw.random().uintLessThan(usize, text.len);
        draw.random().bytes(text[0..length]);
        // Most of a page's are ASCII.
        if (draw.random().boolean()) for (text[0..length]) |*c| {
            c.* &= 0x7F;
        };
        try expectAsSerialized(text[0..length]);
    }
}

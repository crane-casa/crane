//! HTML Input Stream
//!
//! Spec: https://html.spec.whatwg.org/multipage/parsing.html#preprocessing-the-input-stream
//! HTML Standard §13.2.3.5 "Preprocessing the input stream"
//!
//! The input stream consists of the characters pushed into it as the input
//! byte stream is decoded or from the various APIs that directly manipulate
//! the input stream.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const infra = @import("infra");
const ParseError = @import("parse_errors.zig").ParseError;
const ParseErrorCode = @import("parse_errors.zig").ParseErrorCode;
const ParseErrorCallback = @import("parse_errors.zig").ParseErrorCallback;

// === Character Class Lookup Table ===
// 128-byte precomputed table mapping ASCII codepoints to character class bitmask.
// Single array index + bitwise AND replaces method calls for faster classification.

/// Character class flags for lookup table.
pub const CharClass = struct {
    pub const ALPHA_UPPER: u8 = 0x01; // A-Z
    pub const ALPHA_LOWER: u8 = 0x02; // a-z
    pub const DIGIT: u8 = 0x04; // 0-9
    pub const HEX_UPPER: u8 = 0x08; // A-F (hex upper)
    pub const HEX_LOWER: u8 = 0x10; // a-f (hex lower)
    pub const WHITESPACE: u8 = 0x20; // tab, LF, FF, CR, space
    pub const HTML_WS: u8 = 0x40; // tab, LF, FF, space (no CR after preprocessing)

    // Computed masks
    pub const ALPHA: u8 = ALPHA_UPPER | ALPHA_LOWER;
    pub const ALPHANUMERIC: u8 = ALPHA | DIGIT;
    pub const HEX_DIGIT: u8 = DIGIT | HEX_UPPER | HEX_LOWER;
};

/// Precomputed character class lookup table for ASCII (0-127).
/// Each byte contains flags indicating which classes the character belongs to.
pub const char_class_table: [128]u8 = blk: {
    var table: [128]u8 = @as([128]u8, @splat(0));

    // Whitespace: tab (0x09), LF (0x0A), FF (0x0C), CR (0x0D), space (0x20)
    table[0x09] = CharClass.WHITESPACE | CharClass.HTML_WS; // tab
    table[0x0A] = CharClass.WHITESPACE | CharClass.HTML_WS; // LF
    table[0x0C] = CharClass.WHITESPACE | CharClass.HTML_WS; // FF
    table[0x0D] = CharClass.WHITESPACE; // CR (not HTML_WS)
    table[0x20] = CharClass.WHITESPACE | CharClass.HTML_WS; // space

    // Digits 0-9
    for ('0'..'9' + 1) |c| {
        table[c] = CharClass.DIGIT;
    }

    // Uppercase A-Z
    for ('A'..'Z' + 1) |c| {
        table[c] = CharClass.ALPHA_UPPER;
    }

    // Uppercase hex A-F
    for ('A'..'F' + 1) |c| {
        table[c] |= CharClass.HEX_UPPER;
    }

    // Lowercase a-z
    for ('a'..'z' + 1) |c| {
        table[c] = CharClass.ALPHA_LOWER;
    }

    // Lowercase hex a-f
    for ('a'..'f' + 1) |c| {
        table[c] |= CharClass.HEX_LOWER;
    }

    break :blk table;
};

/// Fast character class lookup. Returns 0 for non-ASCII or EOF.
pub fn getCharClass(cp: u21) u8 {
    if (cp < 128) {
        return char_class_table[cp];
    }
    return 0;
}

/// Represents a Unicode code point or EOF.
pub const InputCharacter = union(enum) {
    /// A Unicode code point.
    codepoint: u21,

    /// End of file.
    eof,

    /// Get the codepoint value, or null for EOF.
    pub fn getCodepoint(self: InputCharacter) ?u21 {
        return switch (self) {
            .codepoint => |cp| cp,
            .eof => null,
        };
    }

    /// Check if this is EOF.
    pub fn isEof(self: InputCharacter) bool {
        return self == .eof;
    }

    /// Check if this is a specific character.
    pub fn is(self: InputCharacter, char: u21) bool {
        return switch (self) {
            .codepoint => |cp| cp == char,
            .eof => false,
        };
    }

    /// Check if this is ASCII alpha (A-Z or a-z).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiAlpha(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.ALPHA) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII upper alpha (A-Z).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiUpperAlpha(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.ALPHA_UPPER) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII lower alpha (a-z).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiLowerAlpha(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.ALPHA_LOWER) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII digit (0-9).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiDigit(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.DIGIT) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII alphanumeric.
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiAlphanumeric(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.ALPHANUMERIC) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII hex digit.
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiHexDigit(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.HEX_DIGIT) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII upper hex digit (A-F).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiUpperHexDigit(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.HEX_UPPER) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII lower hex digit (a-f).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiLowerHexDigit(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.HEX_LOWER) != 0,
            .eof => false,
        };
    }

    /// Check if this is ASCII whitespace (tab, LF, FF, CR, space).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isAsciiWhitespace(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.WHITESPACE) != 0,
            .eof => false,
        };
    }

    /// Check if this is HTML whitespace (tab, LF, FF, space - no CR after preprocessing).
    /// Optimized: uses lookup table for O(1) classification.
    pub fn isHtmlWhitespace(self: InputCharacter) bool {
        return switch (self) {
            .codepoint => |cp| (getCharClass(cp) & CharClass.HTML_WS) != 0,
            .eof => false,
        };
    }

    /// Convert to lowercase if ASCII upper alpha.
    pub fn toLowercase(self: InputCharacter) InputCharacter {
        return switch (self) {
            .codepoint => |cp| if (cp >= 'A' and cp <= 'Z')
                InputCharacter{ .codepoint = cp + 0x20 }
            else
                self,
            .eof => self,
        };
    }

    /// Get as u8 if it fits, otherwise null.
    pub fn toU8(self: InputCharacter) ?u8 {
        return switch (self) {
            .codepoint => |cp| if (cp <= 0xFF) @as(u8, @intCast(cp)) else null,
            .eof => null,
        };
    }
};

/// Input stream for the HTML tokenizer.
///
/// HTML Standard §13.2.3.5:
/// "The input stream consists of the characters pushed into it as the input
/// byte stream is decoded or from the various APIs that directly manipulate
/// the input stream."
pub const InputStream = struct {
    /// The input data (UTF-8 encoded).
    data: []const u8,

    /// Current byte position in the input.
    position: usize,

    /// The last place whose line and column were asked for (`locationAt`).
    located: Location = .{},

    /// Error callback for reporting parse errors.
    error_callback: ?ParseErrorCallback,

    /// Context for error callback.
    error_context: ?*anyopaque,

    /// A place in the input: a byte offset, and the line and column of the character there,
    /// both 1-based, counted in the characters `consume` gives.
    pub const Location = struct { offset: usize = 0, line: u32 = 1, column: u32 = 1 };

    /// Initialize an input stream from UTF-8 data.
    pub fn init(data: []const u8) InputStream {
        return InputStream{
            .data = data,
            .position = 0,
            .error_callback = null,
            .error_context = null,
        };
    }

    /// Set error callback for parse error reporting.
    pub fn setErrorCallback(self: *InputStream, callback: ParseErrorCallback, context: ?*anyopaque) void {
        self.error_callback = callback;
        self.error_context = context;
    }

    /// Report a parse error at the current position.
    pub fn reportError(self: *InputStream, code: ParseErrorCode) void {
        self.reportErrorAt(code, self.position);
    }

    /// Report a parse error with the line and column of the character at `at`.
    fn reportErrorAt(self: *InputStream, code: ParseErrorCode, at: usize) void {
        const callback = self.error_callback orelse return;
        const place = self.locationAt(at);
        callback(ParseError{
            .code = code,
            .line = place.line,
            .column = place.column,
            .offset = self.position,
        }, self.error_context);
    }

    /// The line and column of the next input character.
    ///
    /// Counted when asked for, from the input itself: a script's or a style sheet's start and
    /// a parse error someone hears are all that ask, a few times a document, while every
    /// character consumed would keep them. Blink and WebKit count lines as they consume
    /// (SegmentedString), Gecko in each bulk step (nsHtml5Tokenizer's line and column).
    pub fn location(self: *InputStream) Location {
        return self.locationAt(self.position);
    }

    /// The line and column of the character at `offset`, no further than the position has
    /// been: counted on from the last place asked for, so asking in input order reads the
    /// input once. What is before the position never changes: document.write() inserts at or
    /// after it.
    pub fn locationAt(self: *InputStream, offset: usize) Location {
        var place = if (offset >= self.located.offset) self.located else Location{};
        const data = self.data[0..offset];
        while (place.offset < offset) {
            if (place.offset + 16 <= offset) {
                const block: @Vector(16, u8) = data[place.offset..][0..16].*;
                const apart: u16 = @bitCast((block >= @as(@Vector(16, u8), @splat(0x80))) | (block == @as(@Vector(16, u8), @splat('\r'))));
                const newlines: u16 = @bitCast(block == @as(@Vector(16, u8), @splat('\n')));
                // ASCII with no CR in it or before it: a character a byte.
                if (apart == 0 and !(newlines & 1 != 0 and place.offset > 0 and data[place.offset - 1] == '\r')) {
                    place.offset += 16;
                    if (newlines == 0) {
                        place.column += 16;
                    } else {
                        place.line += @popCount(newlines);
                        place.column = 1 + @as(u32, @clz(newlines));
                    }
                    continue;
                }
            }
            const byte = data[place.offset];
            if (byte == '\r' or byte == '\n') {
                // The LF of a CRLF is no character of its own: its CR became the LF.
                if (byte == '\r' or place.offset == 0 or data[place.offset - 1] != '\r') {
                    place.line += 1;
                    place.column = 1;
                }
                place.offset += 1;
                continue;
            }
            place.offset += decode(self.data, place.offset).bytes_consumed;
            place.column += 1;
        }
        self.located = place;
        return place;
    }

    /// Whether the last character consumed was a CR: an LF next to it is no character of its
    /// own (CRLF is one LF).
    pub fn afterCr(self: *const InputStream) bool {
        return self.position > 0 and self.data[self.position - 1] == '\r';
    }

    /// Consume the next input character.
    ///
    /// HTML Standard §13.2.3.5:
    /// "Before the tokenization stage, the input stream must be preprocessed
    /// by normalizing newlines. Thus, newlines in HTML DOMs are represented
    /// by U+000A LF characters, and there are never any U+000D CR characters
    /// in the input to the tokenization stage."
    pub fn consume(self: *InputStream) InputCharacter {
        if (self.position >= self.data.len) {
            return .eof;
        }

        // Printable ASCII - most of any document: one byte, one code point, no newline to
        // normalize, nothing to report (lane parse2).
        const byte = self.data[self.position];
        if (byte >= 0x20 and byte < 0x7F) {
            self.position += 1;
            return .{ .codepoint = byte };
        }

        // An LF after a CR is dropped: the CR became the LF.
        if (byte == 0x0A and self.afterCr()) {
            self.position += 1;
            return self.consume();
        }

        // Decode UTF-8
        const at = self.position;
        const result = decode(self.data, at);
        self.position += result.bytes_consumed;
        // Invalid UTF-8: a replacement character.
        const cp = result.codepoint orelse return .{ .codepoint = 0xFFFD };
        // Preprocess: a CR, alone or before an LF, becomes an LF.
        if (cp == 0x0D) return .{ .codepoint = 0x0A };
        // Check for parse errors in input stream
        self.checkInputStreamErrors(cp, at);
        return .{ .codepoint = cp };
    }

    /// Check for parse errors in the input stream: the character `cp`, consumed at `at`.
    fn checkInputStreamErrors(self: *InputStream, cp: u21, at: usize) void {
        // Surrogate check (should not appear in valid UTF-8, but check anyway)
        if (cp >= 0xD800 and cp <= 0xDFFF) {
            self.reportErrorAt(.surrogate_in_input_stream, at);
        }
        // Noncharacter check
        else if ((cp >= 0xFDD0 and cp <= 0xFDEF) or
            (cp & 0xFFFF == 0xFFFE) or (cp & 0xFFFF == 0xFFFF))
        {
            self.reportErrorAt(.noncharacter_in_input_stream, at);
        }
        // Control character check (except ASCII whitespace and NULL)
        else if (cp != 0x00 and cp != 0x09 and cp != 0x0A and cp != 0x0C and cp != 0x0D and cp != 0x20) {
            if ((cp >= 0x01 and cp <= 0x08) or
                (cp >= 0x0E and cp <= 0x1F) or
                (cp >= 0x7F and cp <= 0x9F))
            {
                self.reportErrorAt(.control_character_in_input_stream, at);
            }
        }
    }

    const Decoded = struct { codepoint: ?u21, bytes_consumed: usize };

    /// The UTF-8 character at `data[at]`: its code point, or null for bad UTF-8, and its bytes.
    fn decode(data: []const u8, at: usize) Decoded {
        const first = data[at];

        // Single byte (ASCII)
        if (first & 0x80 == 0) {
            return .{ .codepoint = first, .bytes_consumed = 1 };
        }

        // Multi-byte sequence
        const len: usize = if (first & 0xE0 == 0xC0)
            2
        else if (first & 0xF0 == 0xE0)
            3
        else if (first & 0xF8 == 0xF0)
            4
        else
            // Invalid leading byte
            return .{ .codepoint = null, .bytes_consumed = 1 };

        if (at + len > data.len) {
            // Not enough bytes
            return .{ .codepoint = null, .bytes_consumed = 1 };
        }

        // Decode based on length
        var cp: u21 = switch (len) {
            2 => @as(u21, first & 0x1F),
            3 => @as(u21, first & 0x0F),
            4 => @as(u21, first & 0x07),
            else => invariant.fail(@src(), "a UTF-8 sequence is 2, 3 or 4 bytes here"),
        };

        for (1..len) |i| {
            const byte = data[at + i];
            if (byte & 0xC0 != 0x80) {
                // Invalid continuation byte
                return .{ .codepoint = null, .bytes_consumed = 1 };
            }
            cp = (cp << 6) | @as(u21, byte & 0x3F);
        }

        // Check for overlong encoding
        const min_cp: u21 = switch (len) {
            2 => 0x80,
            3 => 0x800,
            4 => 0x10000,
            else => invariant.fail(@src(), "a UTF-8 sequence is 2, 3 or 4 bytes here"),
        };

        if (cp < min_cp or cp > 0x10FFFF) {
            return .{ .codepoint = null, .bytes_consumed = len };
        }

        return .{ .codepoint = cp, .bytes_consumed = len };
    }

    /// Peek at the next character without consuming it.
    pub fn peek(self: *InputStream) InputCharacter {
        const saved_pos = self.position;

        const char = self.consume();

        self.position = saved_pos;

        return char;
    }

    /// Peek at N characters ahead without consuming.
    pub fn peekAhead(self: *InputStream, n: usize) InputCharacter {
        const saved_pos = self.position;

        var char: InputCharacter = .eof;
        var i: usize = 0;
        while (i <= n) : (i += 1) {
            char = self.consume();
            if (char.isEof()) break;
        }

        self.position = saved_pos;

        return char;
    }

    /// Check if the next characters match a string (case-insensitive).
    pub fn matchesAsciiCaseInsensitive(self: *InputStream, expected: []const u8) bool {
        const saved_pos = self.position;

        var matches = true;
        for (expected) |expected_char| {
            const char = self.consume();
            if (char.isEof()) {
                matches = false;
                break;
            }
            const cp = char.getCodepoint().?;
            const lower_cp: u8 = if (cp <= 0x7F) @intCast(cp) else 0;
            const lower_expected = if (expected_char >= 'A' and expected_char <= 'Z')
                expected_char + 0x20
            else
                expected_char;
            const lower_actual = if (lower_cp >= 'A' and lower_cp <= 'Z')
                lower_cp + 0x20
            else
                lower_cp;

            if (lower_actual != lower_expected) {
                matches = false;
                break;
            }
        }

        self.position = saved_pos;

        return matches;
    }

    /// Check if the next characters match a string exactly (case-sensitive).
    pub fn matchesCaseSensitive(self: *InputStream, expected: []const u8) bool {
        const saved_pos = self.position;
        defer {
            self.position = saved_pos;
        }

        for (expected) |expected_char| {
            const cp = self.consume().getCodepoint() orelse return false;
            if (cp != expected_char) return false;
        }
        return true;
    }

    /// Consume characters that match a string (case-insensitive).
    /// Returns true if consumed, false if not matched.
    pub fn consumeAsciiCaseInsensitive(self: *InputStream, expected: []const u8) bool {
        if (!self.matchesAsciiCaseInsensitive(expected)) {
            return false;
        }

        // Actually consume
        for (expected) |_| {
            _ = self.consume();
        }

        return true;
    }

    /// Check if at end of input.
    pub fn isAtEnd(self: *const InputStream) bool {
        return self.position >= self.data.len;
    }

    /// Get remaining bytes count.
    pub fn remaining(self: *const InputStream) usize {
        if (self.position >= self.data.len) return 0;
        return self.data.len - self.position;
    }
};

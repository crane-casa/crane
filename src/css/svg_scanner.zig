//! The tokens of SVG's attributes (SVG 2 types.html 4.2: "parsing the attribute's value according to the grammar ... CSS syntax"): a
//! cursor over an attribute's text, its white space and its numbers. dom.svg_values reads every typed attribute with it.
const std = @import("std");

/// CSS whitespace (CSS Syntax 4.2: space, tab, newline; the preprocessed
/// CR and FF are newlines).
pub const whitespace = " \t\n\r\x0c";

fn isWhitespace(c: u8) bool {
    return std.mem.indexOfScalar(u8, whitespace, c) != null;
}

pub fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

pub fn isNameStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_' or c >= 0x80;
}

/// A cursor over attribute text.
pub const Scanner = struct {
    text: []const u8,
    pos: usize = 0,

    pub fn init(text: []const u8) Scanner {
        return .{ .text = text };
    }

    pub fn atEnd(self: *const Scanner) bool {
        return self.pos >= self.text.len;
    }

    pub fn peek(self: *const Scanner) ?u8 {
        return if (self.atEnd()) null else self.text[self.pos];
    }

    pub fn skipWhitespace(self: *Scanner) void {
        while (self.peek()) |c| {
            if (!isWhitespace(c)) break;
            self.pos += 1;
        }
    }

    /// SVG's comma-wsp between list items: whitespace, or whitespace, one
    /// comma and whitespace. Whether one was there.
    pub fn skipCommaWhitespace(self: *Scanner) bool {
        const start = self.pos;
        self.skipWhitespace();
        if (self.peek() == ',') {
            self.pos += 1;
            self.skipWhitespace();
        }
        return self.pos > start;
    }

    /// A CSS <number>'s characters at the cursor (CSS Syntax 4.3.12
    /// "consume a number"), as a double; null, the cursor unmoved, when no
    /// number starts here.
    pub fn number(self: *Scanner) ?f64 {
        const start = self.pos;
        var i = self.pos;
        const text = self.text;
        if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
        const int_start = i;
        while (i < text.len and isDigit(text[i])) i += 1;
        var digits = i - int_start;
        if (i + 1 < text.len and text[i] == '.' and isDigit(text[i + 1])) {
            i += 1;
            while (i < text.len and isDigit(text[i])) i += 1;
            digits += 1;
        }
        if (digits == 0) return null;
        // An exponent only when digits follow the e and its sign (4.3.12
        // step 5); "1e" is the number 1 and an identifier.
        if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
            var j = i + 1;
            if (j < text.len and (text[j] == '+' or text[j] == '-')) j += 1;
            if (j < text.len and isDigit(text[j])) {
                while (j < text.len and isDigit(text[j])) j += 1;
                i = j;
            }
        }
        const value = std.fmt.parseFloat(f64, text[start..i]) catch return null;
        self.pos = i;
        return value;
    }

    /// A float at the cursor that is a whole number token: a <number> not
    /// followed by a unit or a percent sign (which would make it a dimension
    /// or a percentage token).
    pub fn plainNumber(self: *Scanner) ?f32 {
        const start = self.pos;
        const value = self.number() orelse return null;
        if (self.peek()) |c| {
            if (c == '%' or isNameStart(c) or c == '\\' or c == '-' or c == '.' or isDigit(c)) {
                self.pos = start;
                return null;
            }
        }
        return toFloat(value) orelse {
            self.pos = start;
            return null;
        };
    }

    /// An ASCII identifier (unit) at the cursor: letters only.
    pub fn letters(self: *Scanner) []const u8 {
        const start = self.pos;
        while (self.peek()) |c| {
            if (!((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z'))) break;
            self.pos += 1;
        }
        return self.text[start..self.pos];
    }

    /// The rest of the text is whitespace (the cursor moves past it).
    pub fn onlyWhitespaceLeft(self: *Scanner) bool {
        self.skipWhitespace();
        return self.atEnd();
    }
};

/// The smallest double that rounds to float infinity: halfway between the
/// largest float and the next power of two (2^128 - 2^103).
const float_overflow: f64 = 3.4028235677973366e38;

/// `value` rounded to the nearest float, or null when that is infinite: a
/// value outside float's range. Rounding first, so the shortest text of the
/// largest float ("3.4028235e38", above it as a double) reads back.
pub fn toFloat(value: f64) ?f32 {
    if (!std.math.isFinite(value)) return null;
    if (value >= float_overflow or value <= -float_overflow) return null;
    return @floatCast(value);
}

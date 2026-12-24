//! CSS Syntax Module Level 3 Tokenizer
//!
//! Implements tokenization per CSS Syntax Module Level 3 section 4.3: every
//! token type, for property values (color, length, property_parser) and for
//! a style sheet's rules (import_rules).
//!
//! ## W3C Specification
//!
//! - CSS Syntax Module Level 3 §4: https://drafts.csswg.org/css-syntax-3/#tokenization
//!
//! ## Token Types
//!
//! - `ident` - Identifiers (red, auto, inherit)
//! - `function` - Function names (rgb, url)
//! - `at_keyword` - `@` and a name (@import, @media)
//! - `hash` - Hash tokens (#fff, #selector)
//! - `string`, `bad_string` - Quoted strings ("hello", 'world')
//! - `url`, `bad_url` - Unquoted url(...) arguments
//! - `number` - Numbers (42, 3.14, -1)
//! - `dimension` - Number with unit (10px, 1.5em)
//! - `percentage` - Percentage (50%)
//! - `delim` - Any other single code point (+, -, /, !)
//! - `whitespace` - Whitespace sequences
//! - `cdo`, `cdc` - `<!--` and `-->`
//! - `colon`, `semicolon`, `comma`, `left_bracket`, `right_bracket`,
//!   `left_paren`, `right_paren`, `left_brace`, `right_brace`
//! - `eof` - End of input
//!
//! ## Design
//!
//! - Zero-copy: Tokens are slices into the original input, escapes as
//!   written; `decode` gives a token's value as the spec defines it.
//! - Preprocessing (section 3.3) happens as the input is read, not as a
//!   copy: CR, CRLF and FF each count as one newline, and NUL - and a
//!   surrogate, which UTF-8 cannot encode anyway - is U+FFFD, an ident code
//!   point, and decodes as U+FFFD.
//! - Two shapes differ from the spec's tokens, kept for this module's value
//!   parsers: a `function` token does not consume its `(` - the next token
//!   is `left_paren` - and a `string` token's value keeps its quotes
//!   (`stringContents` is the text between them).
//! - The input is UTF-8 bytes; a byte at or above 0x80 is part of a
//!   non-ASCII code point, which CSS treats as an ident code point.
//! - Position tracking: Line/column for error messages

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");

/// CSS token types per CSS Syntax Module Level 3.
pub const TokenType = enum {
    /// Identifier: color names, keywords (red, auto, inherit)
    ident,

    /// Function: identifier followed by '(' (rgb, url). The '(' is the next
    /// token.
    function,

    /// At-keyword: '@' followed by a name (@import). The value is the name.
    at_keyword,

    /// Hash: '#' followed by name (#fff, #id)
    hash,

    /// String: quoted text ("hello", 'world')
    string,

    /// A string cut off by a newline.
    bad_string,

    /// An unquoted url(...) argument. The value is the URL as written,
    /// without the whitespace around it.
    url,

    /// A url(...) with a quote, '(' , whitespace or a non-printable code
    /// point inside its unquoted argument.
    bad_url,

    /// Number: integer or decimal (42, 3.14, -1)
    number,

    /// Dimension: number with unit (10px, 1.5em)
    dimension,

    /// Percentage: number with '%' (50%)
    percentage,

    /// Single character delimiter (+, -, /, etc.)
    delim,

    /// Whitespace sequence (space, tab, newline)
    whitespace,

    /// `<!--`
    cdo,

    /// `-->`
    cdc,

    /// Colon
    colon,

    /// Semicolon
    semicolon,

    /// Comma separator
    comma,

    /// Left square bracket
    left_bracket,

    /// Right square bracket
    right_bracket,

    /// Left parenthesis
    left_paren,

    /// Right parenthesis
    right_paren,

    /// Left curly bracket
    left_brace,

    /// Right curly bracket
    right_brace,

    /// End of input
    eof,
};

/// CSS token with type and value.
pub const Token = struct {
    /// Token type.
    token_type: TokenType,

    /// Token value (slice into original input): the name of an ident,
    /// function or at-keyword; '#' and the name of a hash; a string with its
    /// quotes; a url's argument; a number, percentage or dimension as
    /// written; the code point of a delim. Escapes are as written.
    value: []const u8,

    /// Numeric value for number/dimension/percentage tokens.
    numeric_value: ?f64 = null,

    /// For number/dimension/percentage tokens: the number has the type flag
    /// "integer" (no fraction, no exponent).
    is_integer: bool = false,

    /// Unit string for dimension tokens (e.g., "px", "em").
    unit: ?[]const u8 = null,

    /// For hash tokens: is this an ID type hash (valid identifier)?
    is_id: bool = false,

    /// Check if this is a specific identifier.
    pub fn isIdent(self: *const Token, name: []const u8) bool {
        return self.token_type == .ident and
            std.ascii.eqlIgnoreCase(self.value, name);
    }

    /// Check if this is a specific function.
    pub fn isFunction(self: *const Token, name: []const u8) bool {
        return self.token_type == .function and
            std.ascii.eqlIgnoreCase(self.value, name);
    }

    /// Check if this is whitespace.
    pub fn isWhitespace(self: *const Token) bool {
        return self.token_type == .whitespace;
    }

    /// Check if this is end of input.
    pub fn isEof(self: *const Token) bool {
        return self.token_type == .eof;
    }

    /// A string token's text between its quotes, escapes as written. A
    /// string that ran to EOF has no closing quote.
    pub fn stringContents(self: *const Token) []const u8 {
        if (self.value.len == 0) return self.value;
        const quote = self.value[0];
        const end = if (self.value.len >= 2 and self.value[self.value.len - 1] == quote and !endsInEscape(self.value[1 .. self.value.len - 1]))
            self.value.len - 1
        else
            self.value.len;
        return self.value[1..end];
    }
};

/// Whether `text` ends in a backslash that escapes whatever follows it: an
/// odd run of trailing backslashes.
fn endsInEscape(text: []const u8) bool {
    var n: usize = 0;
    while (n < text.len and text[text.len - 1 - n] == '\\') n += 1;
    return n % 2 == 1;
}

/// CSS tokenizer.
pub const Tokenizer = struct {
    /// Input CSS text.
    input: []const u8,

    /// Current position in input.
    pos: usize = 0,

    const Self = @This();

    /// Create a new tokenizer.
    pub fn init(input: []const u8) Self {
        return .{
            .input = input,
        };
    }

    /// Reset tokenizer to beginning.
    pub fn reset(self: *Self) void {
        self.pos = 0;
    }

    /// "Consume a token".
    pub fn next(self: *Self) Token {
        // "Consume comments."
        self.consumeComments();
        return self.consumeToken();
    }

    /// "Consume a token", after the comments.
    fn consumeToken(self: *Self) Token {
        const start = self.pos;
        if (self.atEnd(0)) return .{ .token_type = .eof, .value = "" };
        switch (self.input[self.pos]) {
            ' ', '\t', '\n', '\r', 0x0C => {
                while (!self.atEnd(0) and isWhitespace(self.input[self.pos])) self.advance();
                return self.spanned(start, .whitespace);
            },
            '"', '\'' => return self.consumeString(),
            '#' => {
                // "If the next input code point is an ident code point or
                // the next two input code points are a valid escape": a hash
                // token, of type "id" if the next three would start an ident
                // sequence.
                if ((isNameChar(self.peekByte(1)) and !self.atEnd(1)) or self.validEscape(1)) {
                    const is_id = self.startsIdent(1);
                    self.advance();
                    self.consumeName();
                    var token = self.spanned(start, .hash);
                    token.is_id = is_id;
                    return token;
                }
                return self.single(.delim);
            },
            '(' => return self.single(.left_paren),
            ')' => return self.single(.right_paren),
            '+', '.' => return if (self.startsNumber(0)) self.consumeNumeric() else self.single(.delim),
            ',' => return self.single(.comma),
            '-' => {
                if (self.startsNumber(0)) return self.consumeNumeric();
                if (self.peekByte(1) == '-' and self.peekByte(2) == '>' and !self.atEnd(2)) {
                    self.advanceBy(3);
                    return self.spanned(start, .cdc);
                }
                if (self.startsIdent(0)) return self.consumeIdentLike();
                return self.single(.delim);
            },
            ':' => return self.single(.colon),
            ';' => return self.single(.semicolon),
            '<' => {
                if (self.peekByte(1) == '!' and self.peekByte(2) == '-' and self.peekByte(3) == '-' and !self.atEnd(3)) {
                    self.advanceBy(4);
                    return self.spanned(start, .cdo);
                }
                return self.single(.delim);
            },
            '@' => {
                if (self.startsIdent(1)) {
                    self.advance();
                    const name_start = self.pos;
                    self.consumeName();
                    return .{ .token_type = .at_keyword, .value = self.input[name_start..self.pos] };
                }
                return self.single(.delim);
            },
            '[' => return self.single(.left_bracket),
            '\\' => return if (self.validEscape(0)) self.consumeIdentLike() else self.single(.delim),
            ']' => return self.single(.right_bracket),
            '{' => return self.single(.left_brace),
            '}' => return self.single(.right_brace),
            '0'...'9' => return self.consumeNumeric(),
            else => |c| return if (isIdentStart(c)) self.consumeIdentLike() else self.single(.delim),
        }
    }

    /// Peek at the next token without consuming it.
    pub fn peek(self: *Self) Token {
        const saved = self.pos;
        defer self.pos = saved;
        return self.next();
    }

    /// Skip whitespace, and the comments between it.
    pub fn skipWhitespace(self: *Self) void {
        while (true) {
            self.consumeComments();
            if (self.atEnd(0) or !isWhitespace(self.input[self.pos])) return;
            while (!self.atEnd(0) and isWhitespace(self.input[self.pos])) self.advance();
        }
    }

    // ========================================================================
    // Private Helpers
    // ========================================================================

    fn atEnd(self: *const Self, offset: usize) bool {
        return self.pos + offset >= self.input.len;
    }

    /// The byte `offset` past the current position; 0 past the end (check
    /// `atEnd`: a NUL in the input is U+FFFD, not EOF).
    fn peekByte(self: *const Self, offset: usize) u8 {
        const i = self.pos + offset;
        return if (i < self.input.len) self.input[i] else 0;
    }

    /// Consume one byte, or nothing at the end.
    fn advance(self: *Self) void {
        if (self.pos < self.input.len) self.pos += 1;
    }

    fn advanceBy(self: *Self, n: usize) void {
        self.pos = @min(self.pos + n, self.input.len);
    }

    /// Consume one code point: a UTF-8 sequence, or one byte that starts
    /// none.
    fn advanceCodePoint(self: *Self) void {
        const len = std.unicode.utf8ByteSequenceLength(self.input[self.pos]) catch 1;
        self.advanceBy(@min(len, self.input.len - self.pos));
    }

    /// A token of the one ASCII code point at the current position.
    fn single(self: *Self, token_type: TokenType) Token {
        const start = self.pos;
        self.advance();
        return self.spanned(start, token_type);
    }

    /// A token whose value is the input from `start` to here.
    fn spanned(self: *const Self, start: usize, token_type: TokenType) Token {
        return .{ .token_type = token_type, .value = self.input[start..self.pos] };
    }

    /// "Consume comments": each `/*` through the next `*/`, or to EOF.
    fn consumeComments(self: *Self) void {
        while (self.peekByte(0) == '/' and self.peekByte(1) == '*' and !self.atEnd(1)) {
            self.advanceBy(2);
            while (!self.atEnd(0)) {
                if (self.input[self.pos] == '*' and self.peekByte(1) == '/' and !self.atEnd(1)) {
                    self.advanceBy(2);
                    break;
                }
                self.advance();
            }
        }
    }

    /// "Consume a string token", its opening quote the current code point.
    /// The value keeps the quotes.
    fn consumeString(self: *Self) Token {
        const start = self.pos;
        const quote = self.input[self.pos];
        self.advance();
        while (!self.atEnd(0)) {
            const c = self.input[self.pos];
            if (c == quote) {
                self.advance();
                return self.spanned(start, .string);
            }
            // A newline: a parse error; reconsume it, and the string is bad.
            if (isNewline(c)) return self.spanned(start, .bad_string);
            if (c == '\\') {
                self.advance();
                if (self.atEnd(0)) break;
                // An escaped newline is consumed; anything else is an
                // escaped code point.
                if (self.input[self.pos] == '\r' and self.peekByte(1) == '\n') self.advance();
                if (isNewline(self.input[self.pos])) {
                    self.advance();
                } else {
                    self.consumeEscapedCodePoint();
                }
                continue;
            }
            self.advanceCodePoint();
        }
        // EOF: a parse error; the string as it stands.
        return self.spanned(start, .string);
    }

    /// "Consume a numeric token".
    fn consumeNumeric(self: *Self) Token {
        const start = self.pos;
        var is_integer: bool = undefined;
        var numeric_value: f64 = undefined;
        if (Decimal.at(self.input[start..])) |decimal| {
            self.pos += decimal.len;
            is_integer = decimal.is_integer;
            numeric_value = decimal.value;
            if (builtin.mode == .debug) self.checkDecimal(start, decimal);
        } else {
            is_integer = self.consumeNumber();
            numeric_value = std.fmt.parseFloat(f64, self.input[start..self.pos]) catch 0.0;
        }
        const number_text = self.input[start..self.pos];

        // "If the next 3 input code points would start an ident sequence":
        // a dimension, its unit the ident sequence.
        if (self.startsIdent(0)) {
            const unit_start = self.pos;
            self.consumeName();
            return .{
                .token_type = .dimension,
                .value = self.input[start..self.pos],
                .numeric_value = numeric_value,
                .is_integer = is_integer,
                .unit = self.input[unit_start..self.pos],
            };
        }
        if (self.peekByte(0) == '%' and !self.atEnd(0)) {
            self.advance();
            return .{
                .token_type = .percentage,
                .value = self.input[start..self.pos],
                .numeric_value = numeric_value,
                .is_integer = is_integer,
            };
        }
        return .{
            .token_type = .number,
            .value = number_text,
            .numeric_value = numeric_value,
            .is_integer = is_integer,
        };
    }

    /// "Consume a number". Returns whether its type is "integer".
    fn consumeNumber(self: *Self) bool {
        var is_integer = true;
        if (self.peekByte(0) == '+' or self.peekByte(0) == '-') self.advance();
        while (self.digitAt(0)) self.advance();
        if (self.peekByte(0) == '.' and self.digitAt(1)) {
            self.advance();
            is_integer = false;
            while (self.digitAt(0)) self.advance();
        }
        const e = self.peekByte(0);
        if ((e == 'e' or e == 'E') and !self.atEnd(0)) {
            const sign: usize = if (self.peekByte(1) == '+' or self.peekByte(1) == '-') 1 else 0;
            if (self.digitAt(1 + sign)) {
                self.advanceBy(1 + sign);
                is_integer = false;
                while (self.digitAt(0)) self.advance();
            }
        }
        return is_integer;
    }

    fn digitAt(self: *const Self, offset: usize) bool {
        return !self.atEnd(offset) and isDigit(self.peekByte(offset));
    }

    /// Debug: `decimal`, just consumed at `start`, is what "consume a number"
    /// makes of the text there.
    fn checkDecimal(self: *const Self, start: usize, decimal: Decimal) void {
        var whole: Self = .{ .input = self.input, .pos = start };
        const is_integer = whole.consumeNumber();
        const value = std.fmt.parseFloat(f64, self.input[start..whole.pos]) catch 0.0;
        if (whole.pos != self.pos or is_integer != decimal.is_integer or @as(u64, @bitCast(value)) != @as(u64, @bitCast(decimal.value)))
            std.debug.panic("a number read digit by digit is not what it is: {s}", .{self.input[start..whole.pos]});
    }

    /// "Consume an ident-like token": an ident, a function, or a url.
    fn consumeIdentLike(self: *Self) Token {
        const start = self.pos;
        self.consumeName();
        const name = self.input[start..self.pos];
        if (self.peekByte(0) != '(' or self.atEnd(0)) return .{ .token_type = .ident, .value = name };

        if (nameEql(name, "url")) {
            // "While the next two input code points are whitespace, consume
            // the next input code point. If the next one or two input code
            // points are a quote, or whitespace followed by a quote": a
            // function token. Otherwise a url token.
            var i: usize = 1;
            while (isWhitespace(self.peekByte(i)) and isWhitespace(self.peekByte(i + 1)) and !self.atEnd(i + 1)) i += 1;
            const first = self.peekByte(i);
            const quoted = !self.atEnd(i) and (first == '"' or first == '\'' or
                (isWhitespace(first) and !self.atEnd(i + 1) and (self.peekByte(i + 1) == '"' or self.peekByte(i + 1) == '\'')));
            if (!quoted) {
                // Consume the "(" and the url.
                self.advance();
                return self.consumeUrl(start);
            }
        }
        // A function token: the "(" is left for the next token.
        return .{ .token_type = .function, .value = name };
    }

    /// "Consume a url token", after `url(`; `token_start` is where `url`
    /// began. A bad url's value is all of it.
    fn consumeUrl(self: *Self, token_start: usize) Token {
        while (!self.atEnd(0) and isWhitespace(self.input[self.pos])) self.advance();
        const start = self.pos;
        while (!self.atEnd(0)) {
            const c = self.input[self.pos];
            switch (c) {
                ')' => {
                    const end = self.pos;
                    self.advance();
                    return .{ .token_type = .url, .value = self.input[start..end] };
                },
                ' ', '\t', '\n', '\r', 0x0C => {
                    const end = self.pos;
                    while (!self.atEnd(0) and isWhitespace(self.input[self.pos])) self.advance();
                    if (self.atEnd(0)) return .{ .token_type = .url, .value = self.input[start..end] };
                    if (self.input[self.pos] == ')') {
                        self.advance();
                        return .{ .token_type = .url, .value = self.input[start..end] };
                    }
                    self.consumeBadUrlRemnants();
                    return self.spanned(token_start, .bad_url);
                },
                '"', '\'', '(' => {
                    self.consumeBadUrlRemnants();
                    return self.spanned(token_start, .bad_url);
                },
                '\\' => {
                    if (!self.validEscape(0)) {
                        self.consumeBadUrlRemnants();
                        return self.spanned(token_start, .bad_url);
                    }
                    self.advance();
                    self.consumeEscapedCodePoint();
                },
                else => {
                    if (isNonPrintable(c)) {
                        self.consumeBadUrlRemnants();
                        return self.spanned(token_start, .bad_url);
                    }
                    self.advanceCodePoint();
                },
            }
        }
        // EOF: a parse error; the url as it stands.
        return .{ .token_type = .url, .value = self.input[start..self.pos] };
    }

    /// "Consume the remnants of a bad url": through the next ")" that is not
    /// escaped, or to EOF.
    fn consumeBadUrlRemnants(self: *Self) void {
        while (!self.atEnd(0)) {
            if (self.input[self.pos] == ')') {
                self.advance();
                return;
            }
            if (self.validEscape(0)) {
                self.advance();
                self.consumeEscapedCodePoint();
                continue;
            }
            self.advanceCodePoint();
        }
    }

    /// "Consume an ident sequence".
    fn consumeName(self: *Self) void {
        // Most names are plain, and in one step.
        var end = self.pos;
        while (end < self.input.len and plain_name_bytes[self.input[end]]) end += 1;
        self.pos = end;
        while (!self.atEnd(0)) {
            if (isNameChar(self.input[self.pos])) {
                self.advance();
            } else if (self.validEscape(0)) {
                self.advance();
                self.consumeEscapedCodePoint();
            } else break;
        }
    }

    /// "Consume an escaped code point", after its backslash: up to six hex
    /// digits and one whitespace after them, or one code point; nothing at
    /// EOF.
    fn consumeEscapedCodePoint(self: *Self) void {
        if (self.atEnd(0)) return;
        if (isHexDigit(self.input[self.pos])) {
            var n: usize = 0;
            while (n < 6 and !self.atEnd(0) and isHexDigit(self.input[self.pos])) : (n += 1) self.advance();
            if (!self.atEnd(0) and isWhitespace(self.input[self.pos])) {
                if (self.input[self.pos] == '\r' and self.peekByte(1) == '\n') self.advance();
                self.advance();
            }
            return;
        }
        self.advanceCodePoint();
    }

    /// "Check if two code points are a valid escape", starting `offset` past
    /// the current position.
    fn validEscape(self: *const Self, offset: usize) bool {
        if (self.atEnd(offset) or self.peekByte(offset) != '\\') return false;
        if (self.atEnd(offset + 1)) return true;
        return !isNewline(self.peekByte(offset + 1));
    }

    /// "Check if three code points would start an ident sequence", starting
    /// `offset` past the current position.
    fn startsIdent(self: *const Self, offset: usize) bool {
        if (self.atEnd(offset)) return false;
        const c = self.peekByte(offset);
        if (c == '-') {
            if (self.atEnd(offset + 1)) return false;
            const d = self.peekByte(offset + 1);
            return isIdentStart(d) or d == '-' or self.validEscape(offset + 1);
        }
        if (isIdentStart(c)) return true;
        return self.validEscape(offset);
    }

    /// "Check if three code points would start a number", starting `offset`
    /// past the current position.
    fn startsNumber(self: *const Self, offset: usize) bool {
        if (self.atEnd(offset)) return false;
        const c = self.peekByte(offset);
        if (c == '+' or c == '-') {
            if (self.digitAt(offset + 1)) return true;
            return self.peekByte(offset + 1) == '.' and self.digitAt(offset + 2);
        }
        if (c == '.') return self.digitAt(offset + 1);
        return isDigit(c);
    }
};

// ============================================================================
// Numbers
// ============================================================================

/// The number at the start of a text, when it is written with no exponent in 15
/// digits at most, as nearly every one is. A double holds an integer of so many
/// digits, and the power of ten of its fraction: their quotient is the number,
/// rounded once, as std.fmt.parseFloat rounds it.
pub const Decimal = struct {
    value: f64,
    /// How many bytes it takes, its sign among them.
    len: usize,
    /// Its type is "integer": it has no point.
    is_integer: bool,

    /// `at` of a few digits with no sign, no point and no exponent, as `10px` and `100%` have: nearly every
    /// length that a script writes. Null says nothing about another text.
    pub inline fn ofDigits(text: []const u8) ?Decimal {
        var digits: u32 = 0;
        for (text, 0..) |byte, i| {
            const digit = byte -% '0';
            if (digit > 9) {
                if (i == 0 or byte == '.' or byte | 0x20 == 'e') return null;
                return .{ .value = @floatFromInt(digits), .len = i, .is_integer = true };
            }
            // Eight of them are less than 2^32.
            if (i == 8) return null;
            digits = digits *% 10 +% digit;
        }
        return if (text.len == 0) null else .{ .value = @floatFromInt(digits), .len = text.len, .is_integer = true };
    }

    pub fn at(text: []const u8) ?Decimal {
        if (text.len == 0) return null;
        var i: usize = @intFromBool(text[0] == '-' or text[0] == '+');
        var digits: u64 = 0;
        const whole = i;
        while (i < text.len and text[i] -% '0' < 10) : (i += 1) digits = digits *% 10 +% (text[i] - '0');
        var count = i - whole;
        var fraction: usize = 0;
        // A point is the number's when a digit follows (CSS Syntax 3 4.3.12).
        if (i + 1 < text.len and text[i] == '.' and text[i + 1] -% '0' < 10) {
            i += 1;
            const first = i;
            while (i < text.len and text[i] -% '0' < 10) : (i += 1) digits = digits *% 10 +% (text[i] - '0');
            fraction = i - first;
            count += fraction;
        }
        if (count == 0 or count > 15) return null;
        // An `e` with a digit after it, or a sign and one, is an exponent.
        if (i + 1 < text.len and text[i] | 0x20 == 'e') {
            const next = if ((text[i + 1] == '+' or text[i + 1] == '-') and i + 2 < text.len) text[i + 2] else text[i + 1];
            if (next -% '0' < 10) return null;
        }
        var value: f64 = @floatFromInt(digits);
        if (fraction != 0) value /= powers_of_ten[fraction];
        return .{ .value = if (text[0] == '-') -value else value, .len = i, .is_integer = fraction == 0 };
    }

    const powers_of_ten = blk: {
        var out: [16]f64 = undefined;
        var power: f64 = 1;
        for (&out) |*slot| {
            slot.* = power;
            power *= 10;
        }
        break :blk out;
    };
};

// ============================================================================
// A text that is one plain token
// ============================================================================

/// The one token of a text, and where it stands in it.
pub const Only = struct { token: Token, start: usize, end: usize };

/// The token `text` is, when that is one word (`red`), number (`1.5`, `50%`,
/// `10px`) or `#` name (`#0af`) with nothing but white space around it: the
/// token `Tokenizer.next` makes of it, and no other follows. Null for any
/// other text: a tokenizer reads that.
///
/// Most declared values are one plain token, and what a declaration's parse
/// asks of a text - is it a CSS-wide keyword, does it hold a function no
/// property takes, does it match the grammar - is asked of its tokens, one
/// tokenizer after another. This answers from one look at the bytes (GitHub
/// #766). Blink asks the bytes too, before its tokenizer (CSSParserFastPaths::
/// MaybeParseValue), but with a second, smaller grammar for each kind of value;
/// here the grammars stay the only ones, and only the token's making is new.
pub fn onlyToken(text: []const u8) ?Only {
    var start: usize = 0;
    while (start < text.len and isWhitespace(text[start])) start += 1;
    var end = text.len;
    while (end > start and isWhitespace(text[end - 1])) end -= 1;
    if (start == end) return null;
    const word = text[start..end];
    const token: Token = switch (word[0]) {
        'a'...'z', 'A'...'Z', '_' => if (isPlainName(word)) .{ .token_type = .ident, .value = word } else return null,
        '#' => if (word.len > 1 and isPlainName(word[1..])) .{ .token_type = .hash, .value = word, .is_id = startsPlainIdent(word[1..]) } else return null,
        '0'...'9', '.', '+', '-' => number: {
            var numeric: Tokenizer = .{ .input = text, .pos = start };
            if (!numeric.startsNumber(0)) {
                // `-moz-initial`, `--x`; never `-->`, whose `>` no name has.
                if (!startsPlainIdent(word) or !isPlainName(word)) return null;
                break :number .{ .token_type = .ident, .value = word };
            }
            const made = numeric.consumeNumeric();
            if (numeric.pos != end) return null;
            break :number made;
        },
        else => return null,
    };
    if (builtin.mode == .debug) checkOnly(text, token);
    return .{ .token = token, .start = start, .end = end };
}

/// Whether `word` is all ASCII ident code points: a name with no escape in it.
pub fn isPlainName(word: []const u8) bool {
    for (word) |c| if (!plain_name_bytes[c]) return false;
    return true;
}

/// The ASCII ident code points.
const plain_name_bytes: [256]bool = blk: {
    var out: [256]bool = undefined;
    for (&out, 0..) |*is, c| is.* = isLetter(c) or isDigit(c) or c == '-' or c == '_';
    break :blk out;
};

/// "Check if three code points would start an ident sequence", of a plain name.
pub fn startsPlainIdent(word: []const u8) bool {
    if (word[0] == '-') return word.len > 1 and (isLetter(word[1]) or word[1] == '_' or word[1] == '-');
    return isLetter(word[0]) or word[0] == '_';
}

/// Debug: `text`'s only token is the one a tokenizer reads, and it ends the
/// text.
fn checkOnly(text: []const u8, token: Token) void {
    var full = Tokenizer.init(text);
    full.skipWhitespace();
    const read = full.next();
    full.skipWhitespace();
    if (!full.atEnd(0) or !std.meta.eql(read, token)) std.debug.panic("onlyToken read {any} where the tokenizer reads {any}", .{ token, read });
}

// ============================================================================
// Token values, as the spec defines them
// ============================================================================

/// `raw` - a name, a string's contents or a url, as written - as the spec's
/// token value: escapes decoded (`\` and up to six hex digits and one
/// whitespace is that code point, U+FFFD for zero, a surrogate or one past
/// U+10FFFF; `\` and a newline is nothing; `\` and anything else is that
/// code point; `\` at EOF is U+FFFD), and NUL - and an encoded surrogate -
/// U+FFFD. Owned by the caller.
pub fn decode(allocator: std.mem.Allocator, raw: []const u8) std.mem.Allocator.Error![]u8 {
    // As nearly every name is written: in one copy, where a list that is filled a byte at a time was 1,300 instructions of `grid`.
    if (isDecoded(raw)) return allocator.dupe(u8, raw);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    // No input byte decodes to more than three output bytes (NUL, an
    // escape at EOF), so this never grows.
    try out.ensureTotalCapacityPrecise(allocator, raw.len * 3 + 3);
    var i: usize = 0;
    while (i < raw.len) {
        var buffer: [4]u8 = undefined;
        try out.appendSlice(allocator, decodedPart(raw, &i, &buffer));
    }
    return out.toOwnedSlice(allocator);
}

/// Whether `raw` is its own token value, whatever is written in it: no escape, no NUL and no lead byte of a surrogate, all that `decodedPart`
/// changes.
pub fn isDecoded(raw: []const u8) bool {
    for (raw) |c| if (c == '\\' or c == 0 or c == 0xED) return false;
    return true;
}

/// The existing token-value decoder's one step, shared by owned decoding
/// and keyword comparison. Syntax 3 §4.3.7 consumes up to six hex digits
/// and one whitespace; §4.3.12 appends the escaped code point to the ident.
/// The result borrows raw or buffer; an escaped newline returns empty.
fn decodedPart(raw: []const u8, index: *usize, buffer: *[4]u8) []const u8 {
    var i = index.*;
    defer index.* = i;
    const c = raw[i];
    if (c == 0) {
        i += 1;
        return "\u{FFFD}";
    }
    if (c == 0xED and i + 2 < raw.len and raw[i + 1] >= 0xA0 and raw[i + 1] <= 0xBF) {
        // A surrogate, encoded as if it were a code point.
        i += 3;
        return "\u{FFFD}";
    }
    if (c != '\\') {
        i += 1;
        return raw[i - 1 .. i];
    }
    i += 1;
    if (i >= raw.len) {
        return "\u{FFFD}";
    }
    if (isNewline(raw[i])) {
        if (raw[i] == '\r' and i + 1 < raw.len and raw[i + 1] == '\n') i += 1;
        i += 1;
        return "";
    }
    if (isHexDigit(raw[i])) {
        var value: u32 = 0;
        var n: usize = 0;
        while (n < 6 and i < raw.len and isHexDigit(raw[i])) : (n += 1) {
            value = value * 16 + (std.fmt.charToDigit(raw[i], 16) catch 0);
            i += 1;
        }
        if (i < raw.len and isWhitespace(raw[i])) {
            if (raw[i] == '\r' and i + 1 < raw.len and raw[i + 1] == '\n') i += 1;
            i += 1;
        }
        const code_point: u21 = if (value == 0 or value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF))
            0xFFFD
        else
            @intCast(value);
        const len = std.unicode.utf8Encode(code_point, buffer) catch |err| invariant.unexpected(err, @src());
        return buffer[0..len];
    }
    const len = @min(std.unicode.utf8ByteSequenceLength(raw[i]) catch 1, raw.len - i);
    i += len;
    return raw[i - len .. i];
}

/// Whether the name `raw` (an ident, function or at-keyword value, escapes
/// as written) is `name`, ASCII case-insensitively: `@\69mport` is
/// `@import`.
///
/// `name` is one of CSS's own, ASCII with no escape in it. A grammar asks this
/// of one name after another, and most differ from it in their length or their
/// first letter: a name as long as its text has no escape in it, and one with
/// an escape is longer than what it stands for.
pub fn nameEql(raw: []const u8, name: []const u8) bool {
    if (builtin.mode == .debug) for (name) |c| if (c == '\\' or c == 0 or c >= 0x80) std.debug.panic("nameEql is asked for a name that CSS has not: {s}", .{name});
    if (raw.len == name.len) return std.ascii.eqlIgnoreCase(raw, name);
    if (raw.len < name.len) return false;
    if (raw[0] != '\\' and (name.len == 0 or raw[0] | 0x20 != name[0] | 0x20)) return false;
    return std.mem.indexOfScalar(u8, raw, '\\') != null and escapedNameEql(raw, name);
}

/// The names of `Named`'s fields, for a `NameTable`.
pub fn namesOf(comptime Named: type) [@typeInfo(Named).@"enum".field_names.len]struct { []const u8, Named } {
    comptime {
        var list: [@typeInfo(Named).@"enum".field_names.len]struct { []const u8, Named } = undefined;
        for (&list, @typeInfo(Named).@"enum".field_names) |*entry, name| entry.* = .{ name, @field(Named, name) };
        return list;
    }
}

/// What each of a list of CSS's own names stands for - functions, units -
/// asked as `nameEql` compares: in any ASCII case, an escape read. A grammar
/// asks each function and each unit of a value what it is, among twenty or fifty.
pub fn NameTable(comptime V: type, comptime names: []const struct { []const u8, V }) type {
    return struct {
        const longest = blk: {
            var most: usize = 0;
            for (names) |entry| most = @max(most, entry[0].len);
            break :blk most;
        };

        const by_name = blk: {
            @setEvalBranchQuota(200_000);
            var lower: [names.len]struct { []const u8, V } = undefined;
            for (&lower, names) |*entry, named| {
                var spelled: [named[0].len]u8 = undefined;
                _ = std.ascii.lowerString(&spelled, named[0]);
                const kept = spelled;
                entry.* = .{ &kept, named[1] };
            }
            break :blk std.StaticStringMap(V).initComptime(lower);
        };

        pub fn get(name: []const u8) ?V {
            if (name.len <= longest) {
                var buffer: [longest]u8 = undefined;
                if (by_name.get(std.ascii.lowerString(&buffer, name))) |value| return value;
            }
            if (std.mem.indexOfScalar(u8, name, '\\') == null) return null;
            return ofEscaped(name);
        }

        noinline fn ofEscaped(name: []const u8) ?V {
            for (names) |entry| if (escapedNameEql(name, entry[0])) return entry[1];
            return null;
        }
    };
}

noinline fn escapedNameEql(raw: []const u8, name: []const u8) bool {
    // Compare decoded output with the expected name, not escape spelling
    // length (Syntax 3 §4.3.12).
    var raw_index: usize = 0;
    var name_index: usize = 0;
    while (raw_index < raw.len) {
        var buffer: [4]u8 = undefined;
        const part = decodedPart(raw, &raw_index, &buffer);
        if (part.len > name.len - name_index) return false;
        if (!std.ascii.eqlIgnoreCase(part, name[name_index .. name_index + part.len])) return false;
        name_index += part.len;
    }
    return name_index == name.len;
}

// ============================================================================
// Character Classification
// ============================================================================

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or isNewline(c);
}

/// A newline after preprocessing: LF, and the CR and FF that become one.
fn isNewline(c: u8) bool {
    return c == '\n' or c == '\r' or c == 0x0C;
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isHexDigit(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn isLetter(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z');
}

/// "Ident-start code point": a letter, a non-ASCII code point, or '_'. NUL
/// is U+FFFD after preprocessing, a non-ASCII code point.
/// CSSWG #7129 reopened the restricted ranges on 2026-10-12 (Agenda+):
/// https://github.com/w3c/csswg-drafts/issues/7129
/// Keep the all-browser behavior while that question is unsettled. The
/// corrected cp1-non-ascii-codepoints.html probe (2026-10-27) gives Crane,
/// Chrome 156, Firefox 158 and Safari 27 the same 35/58 passing names.
fn isIdentStart(c: u8) bool {
    return isLetter(c) or c == '_' or c >= 0x80 or c == 0;
}

/// "Ident code point".
fn isNameChar(c: u8) bool {
    return isIdentStart(c) or isDigit(c) or c == '-';
}

/// "Non-printable code point". NUL is U+FFFD after preprocessing, which is
/// printable.
fn isNonPrintable(c: u8) bool {
    return (c >= 0x01 and c <= 0x08) or c == 0x0B or (c >= 0x0E and c <= 0x1F) or c == 0x7F;
}

/// Check if a string is a valid hex color (3 or 6 hex digits).
pub fn isHexColor(s: []const u8) bool {
    if (s.len != 3 and s.len != 6) return false;
    for (s) |c| {
        if (!isHexDigit(c)) return false;
    }
    return true;
}

// ============================================================================
// Tests
// ============================================================================

test "Tokenizer - whitespace" {
    var tokenizer_inst = Tokenizer.init("  \t\n  ");
    const token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.whitespace, token.token_type);
    try std.testing.expectEqual(TokenType.eof, tokenizer_inst.next().token_type);
}

test "Tokenizer - identifiers" {
    var tokenizer_inst = Tokenizer.init("red auto inherit");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.ident, token.token_type);
    try std.testing.expectEqualStrings("red", token.value);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.ident, token.token_type);
    try std.testing.expectEqualStrings("auto", token.value);
}

test "Tokenizer - hash" {
    var tokenizer_inst = Tokenizer.init("#fff #123456");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.hash, token.token_type);
    try std.testing.expectEqualStrings("#fff", token.value);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.hash, token.token_type);
    try std.testing.expectEqualStrings("#123456", token.value);
}

test "Tokenizer - numbers" {
    var tokenizer_inst = Tokenizer.init("42 3.14 -1");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.number, token.token_type);
    try std.testing.expectEqual(@as(f64, 42), token.numeric_value.?);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.number, token.token_type);
    try std.testing.expectApproxEqAbs(@as(f64, 3.14), token.numeric_value.?, 0.001);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.number, token.token_type);
    try std.testing.expectEqual(@as(f64, -1), token.numeric_value.?);
}

test "Tokenizer - dimensions" {
    var tokenizer_inst = Tokenizer.init("10px 1.5em");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.dimension, token.token_type);
    try std.testing.expectEqual(@as(f64, 10), token.numeric_value.?);
    try std.testing.expectEqualStrings("px", token.unit.?);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.dimension, token.token_type);
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), token.numeric_value.?, 0.001);
    try std.testing.expectEqualStrings("em", token.unit.?);
}

test "Tokenizer - percentage" {
    var tokenizer_inst = Tokenizer.init("50% 100%");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.percentage, token.token_type);
    try std.testing.expectEqual(@as(f64, 50), token.numeric_value.?);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.percentage, token.token_type);
    try std.testing.expectEqual(@as(f64, 100), token.numeric_value.?);
}

test "Tokenizer - function" {
    var tokenizer_inst = Tokenizer.init("rgb(255, 0, 0)");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.function, token.token_type);
    try std.testing.expectEqualStrings("rgb", token.value);

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.left_paren, token.token_type);

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.number, token.token_type);
    try std.testing.expectEqual(@as(f64, 255), token.numeric_value.?);
}

test "Tokenizer - string" {
    var tokenizer_inst = Tokenizer.init("\"hello\" 'world'");

    var token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.string, token.token_type);
    try std.testing.expectEqualStrings("\"hello\"", token.value);

    _ = tokenizer_inst.next(); // whitespace

    token = tokenizer_inst.next();
    try std.testing.expectEqual(TokenType.string, token.token_type);
    try std.testing.expectEqualStrings("'world'", token.value);
}

test "isHexColor" {
    try std.testing.expect(isHexColor("fff"));
    try std.testing.expect(isHexColor("FFF"));
    try std.testing.expect(isHexColor("123456"));
    try std.testing.expect(isHexColor("abcdef"));
    try std.testing.expect(!isHexColor("ff"));
    try std.testing.expect(!isHexColor("ffff"));
    try std.testing.expect(!isHexColor("gggggg"));
}

// ============================================================================
// CSS Syntax 4.3: every token type, from the spec's definitions
// ============================================================================

fn expectTokens(input: []const u8, expected: []const TokenType) !void {
    var t = Tokenizer.init(input);
    for (expected) |want| {
        const got = t.next();
        std.testing.expectEqual(want, got.token_type) catch |err| {
            std.debug.print("input {s}: got {s} \"{s}\"\n", .{ input, @tagName(got.token_type), got.value });
            return err;
        };
    }
    try std.testing.expectEqual(TokenType.eof, t.next().token_type);
}

test "comments are consumed before every token, an unterminated one to EOF" {
    try expectTokens("/* a 'quote */red", &.{.ident});
    try expectTokens("red/**/ /* x */blue", &.{ .ident, .whitespace, .ident });
    try expectTokens("red /* unterminated 'x", &.{ .ident, .whitespace });
    var t = Tokenizer.init("/*x*/ /*y*/ 10px");
    t.skipWhitespace();
    try std.testing.expectEqual(TokenType.dimension, t.next().token_type);
}

test "the single-code-point tokens" {
    try expectTokens(":;,()[]{}", &.{ .colon, .semicolon, .comma, .left_paren, .right_paren, .left_bracket, .right_bracket, .left_brace, .right_brace });
}

test "at-keyword: @ followed by an ident sequence, else a delim" {
    var t = Tokenizer.init("@import @-x @\\69mport @ @1");
    var token = t.next();
    try std.testing.expectEqual(TokenType.at_keyword, token.token_type);
    try std.testing.expectEqualStrings("import", token.value);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(TokenType.at_keyword, token.token_type);
    try std.testing.expectEqualStrings("-x", token.value);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(TokenType.at_keyword, token.token_type);
    try std.testing.expect(nameEql(token.value, "import"));
    _ = t.next();
    try std.testing.expectEqual(TokenType.delim, t.next().token_type);
    _ = t.next();
    try std.testing.expectEqual(TokenType.delim, t.next().token_type);
    try std.testing.expectEqual(TokenType.number, t.next().token_type);
}

test "CDO and CDC" {
    try expectTokens("<!-- -->", &.{ .cdo, .whitespace, .cdc });
    try expectTokens("<!-", &.{ .delim, .delim, .delim });
    try expectTokens("-->x", &.{ .cdc, .ident });
}

test "url token: unquoted url( is one token, quoted url( a function" {
    var t = Tokenizer.init("url(  a.css  )");
    var token = t.next();
    try std.testing.expectEqual(TokenType.url, token.token_type);
    try std.testing.expectEqualStrings("a.css", token.value);
    try std.testing.expectEqual(TokenType.eof, t.next().token_type);

    t = Tokenizer.init("URL(a\\)b)");
    token = t.next();
    try std.testing.expectEqual(TokenType.url, token.token_type);
    const decoded = try decode(std.testing.allocator, token.value);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualStrings("a)b", decoded);

    // A quoted argument keeps the function shape: the name, then "(".
    try expectTokens("url( \"a.css\" )", &.{ .function, .left_paren, .whitespace, .string, .whitespace, .right_paren });
    try expectTokens("url('a')", &.{ .function, .left_paren, .string, .right_paren });
    // Unterminated at EOF is still a url token.
    try expectTokens("url(a.css", &.{.url});
}

test "bad url: a quote, paren, non-printable or inner whitespace" {
    try expectTokens("url(a b) x", &.{ .bad_url, .whitespace, .ident });
    try expectTokens("url(a\"b) x", &.{ .bad_url, .whitespace, .ident });
    try expectTokens("url(a(b) x", &.{ .bad_url, .whitespace, .ident });
    try expectTokens("url(a\x01b) x", &.{ .bad_url, .whitespace, .ident });
    // The remnants run to ")" past escapes, or to EOF.
    try expectTokens("url(a b\\)c) x", &.{ .bad_url, .whitespace, .ident });
    try expectTokens("url(a b", &.{.bad_url});
}

test "strings: a newline makes a bad string, an escaped newline does not" {
    try expectTokens("'a\nb'", &.{ .bad_string, .whitespace, .ident, .string });
    try expectTokens("\"a\\\nb\"", &.{.string});
    try expectTokens("'unterminated", &.{.string});
    var t = Tokenizer.init("'a\\'b'");
    const token = t.next();
    try std.testing.expectEqualStrings("'a\\'b'", token.value);
    try std.testing.expectEqualStrings("a\\'b", token.stringContents());
}

test "escapes start and continue ident-like tokens" {
    var t = Tokenizer.init("\\31 a b\\{c");
    var token = t.next();
    try std.testing.expectEqual(TokenType.ident, token.token_type);
    const first = try decode(std.testing.allocator, token.value);
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualStrings("1a", first);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(TokenType.ident, token.token_type);
    try std.testing.expectEqualStrings("b\\{c", token.value);
    // A backslash before a newline is not an escape: a delim.
    try expectTokens("\\\n", &.{ .delim, .whitespace });
}

test "hash: # with a name, else a delim; the id flag" {
    var t = Tokenizer.init("#fff #1a # x");
    var token = t.next();
    try std.testing.expectEqual(TokenType.hash, token.token_type);
    try std.testing.expect(token.is_id);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(TokenType.hash, token.token_type);
    try std.testing.expect(!token.is_id);
    _ = t.next();
    try std.testing.expectEqual(TokenType.delim, t.next().token_type);
}

test "minus: a number, CDC, an ident, or a delim" {
    try expectTokens("-1 -x -- - ", &.{ .number, .whitespace, .ident, .whitespace, .ident, .whitespace, .delim, .whitespace });
    // A unit must start an ident sequence: "10-" is a number and a delim.
    try expectTokens("10- 10-x", &.{ .number, .delim, .whitespace, .dimension });
}

test "numbers: the integer flag, exponents, and units" {
    var t = Tokenizer.init("12 1.5 1e3 1e+ .5%");
    var token = t.next();
    try std.testing.expect(token.is_integer);
    _ = t.next();
    token = t.next();
    try std.testing.expect(!token.is_integer);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(@as(f64, 1000), token.numeric_value.?);
    _ = t.next();
    // "1e+" has no exponent (no digit follows the sign): "e" starts an
    // ident sequence, so it is the dimension "1e", then the delim "+".
    token = t.next();
    try std.testing.expectEqual(TokenType.dimension, token.token_type);
    try std.testing.expectEqualStrings("e", token.unit.?);
    try std.testing.expectEqual(TokenType.delim, t.next().token_type);
    _ = t.next();
    token = t.next();
    try std.testing.expectEqual(TokenType.percentage, token.token_type);
}

test "preprocessing: CR, CRLF and FF are white space as a newline is; NUL decodes to U+FFFD" {
    var t = Tokenizer.init("a\r\nb\rc\x0Cd");
    for ([_]struct { TokenType, []const u8 }{ .{ .ident, "a" }, .{ .whitespace, "\r\n" }, .{ .ident, "b" }, .{ .whitespace, "\r" }, .{ .ident, "c" }, .{ .whitespace, "\x0C" }, .{ .ident, "d" }, .{ .eof, "" } }) |want| {
        const token = t.next();
        try std.testing.expectEqual(want[0], token.token_type);
        try std.testing.expectEqualStrings(want[1], token.value);
    }
    // NUL is U+FFFD, an ident code point.
    t = Tokenizer.init("a\x00b");
    const token = t.next();
    try std.testing.expectEqual(TokenType.ident, token.token_type);
    const decoded = try decode(std.testing.allocator, token.value);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualStrings("a\u{FFFD}b", decoded);
    // A string with a CRLF is a bad string ended at the CR.
    try expectTokens("'a\r\nb", &.{ .bad_string, .whitespace, .ident });
}

test "decode: escaped code points, their limits, and escaped newlines" {
    const cases = [_]struct { raw: []const u8, want: []const u8 }{
        .{ .raw = "\\41", .want = "A" },
        .{ .raw = "\\000041x", .want = "Ax" },
        .{ .raw = "\\41 B", .want = "AB" },
        .{ .raw = "\\0", .want = "\u{FFFD}" },
        .{ .raw = "\\D800", .want = "\u{FFFD}" },
        .{ .raw = "\\110000", .want = "\u{FFFD}" },
        .{ .raw = "a\\\nb", .want = "ab" },
        .{ .raw = "\\", .want = "\u{FFFD}" },
        .{ .raw = "\\é", .want = "é" },
    };
    for (cases) |case| {
        const got = try decode(std.testing.allocator, case.raw);
        defer std.testing.allocator.free(got);
        try std.testing.expectEqualStrings(case.want, got);
    }
}

test "a text that is one plain word, number or # name is read whole, and any other is not" {
    const plain = [_]struct { []const u8, TokenType, []const u8 }{
        .{ "red", .ident, "red" },
        .{ " \t Red \n", .ident, "Red" },
        .{ "\n\r\x0c red", .ident, "red" },
        .{ "-webkit-box", .ident, "-webkit-box" },
        .{ "--x", .ident, "--x" },
        .{ "_a", .ident, "_a" },
        .{ "#0af", .hash, "#0af" },
        .{ "#a-b", .hash, "#a-b" },
        .{ "12", .number, "12" },
        .{ "-1.5e3", .number, "-1.5e3" },
        .{ "+.5", .number, "+.5" },
        .{ "50%", .percentage, "50%" },
        .{ "10px", .dimension, "10px" },
        .{ "1e3em", .dimension, "1e3em" },
        .{ "1e", .dimension, "1e" },
    };
    for (plain) |row| {
        const only = onlyToken(row[0]) orelse return error.NotOneToken;
        try std.testing.expectEqual(row[1], only.token.token_type);
        try std.testing.expectEqualStrings(row[2], only.token.value);
        try std.testing.expectEqualStrings(row[2], row[0][only.start..only.end]);
    }
    try std.testing.expectEqual(@as(?f64, -1500), onlyToken("-1.5e3").?.token.numeric_value);
    try std.testing.expect(onlyToken("#a1").?.token.is_id and !onlyToken("#1a").?.token.is_id);
    for ([_][]const u8{ "", " ", "\n", "red blue", "red,", "rgb(0,0,0)", "url(x)", "'x'", "red/**/", "/**/red", "r\\65 d", "#", "-", "+", ".", "-->", "10px 0", "10px/2", "5%%", "1.5.5", "#a.b", "@x", "a:b", "caf\u{e9}", "a\x00b" }) |text|
        if (onlyToken(text) != null) return error.TestUnexpectedResult;
}

test "whatever the text, its only token is the tokenizer's, and every one of plain bytes is found" {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();
    const letters = "aeXp-_+.#%1059 \t\n(\"\\/*,>\x00\xc3";
    var found: usize = 0;
    for (0..20_000) |_| {
        var buffer: [8]u8 = undefined;
        const text = buffer[0..random.uintLessThan(usize, buffer.len + 1)];
        // Mostly the plain bytes, or nearly every text would hold another.
        for (text) |*c| c.* = letters[random.uintLessThan(usize, if (random.uintLessThan(u8, 8) == 0) letters.len else 16)];
        errdefer std.debug.print("the text: {any}\n", .{text});
        const only = onlyToken(text);
        if (only) |one| {
            // `onlyToken` compares it with the tokenizer's itself, in Debug.
            checkOnly(text, one.token);
            found += 1;
            continue;
        }
        // A comment is passed over as white space is (`.9/*#`), and is no plain byte's.
        if (std.mem.indexOf(u8, text, "/*") != null) continue;
        var tokens = Tokenizer.init(text);
        while (tokens.pos < text.len and isWhitespace(text[tokens.pos])) tokens.advance();
        const start = tokens.pos;
        const first = tokens.next();
        const end = tokens.pos;
        tokens.skipWhitespace();
        switch (first.token_type) {
            .ident, .hash => if (tokens.pos == text.len and end > start and isPlainName(std.mem.trimStart(u8, text[start..end], "#"))) return error.OneTokenMissed,
            // An escape in a unit takes the white space after it into the token (`1\a `): none of plain bytes.
            .number, .percentage, .dimension => if (tokens.pos == text.len and std.mem.indexOfScalar(u8, text, '\\') == null) return error.OneTokenMissed,
            else => {},
        }
    }
    try std.testing.expect(found > 1000);
}

test "a name is compared by its first letter and its length, and with its escapes decoded" {
    const names = [_][]const u8{ "a", "ab", "translate", "translate3d", "translatex", "-webkit-box", "--x", "url", "var", "v" };
    for (names) |name| for (names) |raw| {
        try std.testing.expectEqual(std.mem.eql(u8, name, raw), nameEql(raw, name));
        try std.testing.expectEqual(std.mem.eql(u8, name, raw), escapedNameEql(raw, name));
    };
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "TRANSLATE", "translate", true },         .{ "\\74ranslate", "translate", true },   .{ "tr\\61 nslate", "translate", true },
        .{ "translat\\65", "translate", true },      .{ "translat\\65x", "translate", false }, .{ "translate\\", "translate", false },
        .{ "", "a", false },                         .{ "a\x00", "a", false },                 .{ "\\0 ", "a", false },
        .{ "\\2d webkit-box", "-webkit-box", true }, .{ "va\\\nr", "var", true },              .{ "\\76\\61\\72", "var", true },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try std.testing.expectEqual(row[2], nameEql(row[0], row[1]));
    }
    // Any spelling is compared as it was when each was read for escapes first.
    const pieces = [_][]const u8{ "v", "V", "a", "A", "r", "R", "\\76 ", "\\61", "\\72 ", "\\", "\x00", "-", "3d", "\u{e9}" };
    var random = std.Random.DefaultPrng.init(std.testing.random_seed);
    var buffer: [64]u8 = undefined;
    for (0..20_000) |_| {
        var len: usize = 0;
        for (0..random.random().uintLessThan(usize, 7)) |_| {
            const piece = pieces[random.random().uintLessThan(usize, pieces.len)];
            @memcpy(buffer[len..][0..piece.len], piece);
            len += piece.len;
        }
        const raw = buffer[0..len];
        for ([_][]const u8{ "var", "a", "-", "3d" }) |name| {
            errdefer std.debug.print("{s} {s}\n", .{ raw, name });
            const plain = std.mem.indexOfAny(u8, raw, "\\\x00") == null;
            try std.testing.expectEqual(if (plain) std.ascii.eqlIgnoreCase(raw, name) else escapedNameEql(raw, name), nameEql(raw, name));
        }
    }
}

test "a number of up to 15 digits is the double its text says" {
    var random = std.Random.DefaultPrng.init(std.testing.random_seed);
    const bytes = "0123456789012345678901234567890123456789..++--eE%px ";
    var buffer: [24]u8 = undefined;
    for (0..100_000) |_| {
        const text = buffer[0..random.random().uintLessThan(usize, buffer.len + 1)];
        for (text) |*c| c.* = bytes[random.random().uintLessThan(usize, bytes.len)];
        // Debug builds compare each number read so with std.fmt.parseFloat's (Tokenizer.checkDecimal).
        var tokens = Tokenizer.init(text);
        while (tokens.next().token_type != .eof) {}
        const decimal = Decimal.at(text) orelse continue;
        errdefer std.debug.print("{s}\n", .{text});
        try std.testing.expectEqual(try std.fmt.parseFloat(f64, text[0..decimal.len]), decimal.value);
    }
    try std.testing.expectEqual(@as(?Decimal, null), Decimal.at("1234567890123456"));
    try std.testing.expectEqual(@as(?Decimal, null), Decimal.at("1e3"));
    try std.testing.expectEqual(@as(?Decimal, null), Decimal.at("1e-3"));
    try std.testing.expectEqual(@as(usize, 1), Decimal.at("1em").?.len);
    try std.testing.expectEqual(@as(usize, 1), Decimal.at("1.").?.len);
    try std.testing.expectEqual(@as(usize, 3), Decimal.at("-.5e").?.len);
}

test "a table of names answers as each name compared does" {
    const table = NameTable(u8, &.{ .{ "rgb", 1 }, .{ "translateX", 2 }, .{ "-webkit-gradient", 3 }, .{ "x", 4 } });
    for ([_]struct { []const u8, ?u8 }{
        .{ "rgb", 1 },
        .{ "RGB", 1 },
        .{ "translatex", 2 },
        .{ "TranslateX", 2 },
        .{ "-webkit-gradient", 3 },
        .{ "X", 4 },
        .{ "r\\67 b", 1 },
        .{ "\\72gb", 1 },
        .{ "\\78", 4 },
        .{ "-webkit-gradien\\74", 3 },
        .{ "rgba", null },
        .{ "", null },
        .{ "translateXY", null },
        .{ "a-name-longer-than-any-of-them", null },
        .{ "r\\67 ba", null },
        .{ "\u{e9}", null },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try std.testing.expectEqual(row[1], table.get(row[0]));
    }
}

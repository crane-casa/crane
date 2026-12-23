//! application/x-www-form-urlencoded Parser
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#urlencoded-parsing
//! Spec Reference: Lines 1673-1701
//!
//! The application/x-www-form-urlencoded format is used for encoding
//! name-value pairs in URL query strings and HTML form submissions.

const std = @import("std");
const invariant = @import("invariant");
const infra = @import("infra");

/// A name-value tuple (spec line 1686)
pub const Tuple = struct {
    name: []const u8,
    value: []const u8,

    pub fn deinit(self: Tuple, allocator: std.mem.Allocator) void {
        allocator.free(self.name);
        allocator.free(self.value);
    }
};

/// The application/x-www-form-urlencoded parser (5.1): the tuples of `input`. OWNED, each and the slice.
///
/// ```
/// "key1=value1&key2=value2" -> [("key1", "value1"), ("key2", "value2")]
/// "a=b+c" -> [("a", "b c")]  // + becomes space
/// ```
pub fn parse(allocator: std.mem.Allocator, input: []const u8) ![]Tuple {
    var output = infra.List(Tuple).init(allocator);
    errdefer {
        for (output.toSlice()) |tuple| tuple.deinit(allocator);
        output.deinit();
    }
    try parseInto(allocator, &output, input);
    return output.toOwnedSlice();
}

/// `parse`, onto the end of `output`, whose tuples are `allocator`'s. Where memory fails it has the tuples up to there.
pub fn parseInto(allocator: std.mem.Allocator, output: *infra.List(Tuple), input: []const u8) !void {
    // 1. "Let sequences be the result of splitting input on 0x26 (&)."
    var sequences = std.mem.splitScalar(u8, input, '&');
    // 3. "For each byte sequence bytes in sequences:"
    while (sequences.next()) |bytes| {
        // 3.1. "If bytes is the empty byte sequence, then continue."
        if (bytes.len == 0) continue;
        // 3.2. "If bytes contains a 0x3D (=), then let name be the bytes from the start of bytes up to but excluding its first 0x3D (=),
        // and let value be the bytes, if any, after the first 0x3D (=) up to the end of bytes." 3.3. "Otherwise, let name have the value of
        // bytes and let value be the empty byte sequence."
        const equals = std.mem.indexOfScalar(u8, bytes, '=') orelse bytes.len;
        const name = try decoded(allocator, bytes[0..equals]);
        errdefer allocator.free(name);
        const value = try decoded(allocator, bytes[@min(equals + 1, bytes.len)..]);
        errdefer allocator.free(value);
        // 3.6. "Append (nameString, valueString) to output."
        try output.append(.{ .name = name, .value = value });
    }
}

/// 3.4. "Replace any 0x2B (+) in name and value with 0x20 (SP)." 3.5. "Let nameString and valueString be the result of running UTF-8 decode
/// without BOM on the percent-decoding of name and value, respectively." OWNED, one block: most names and values are what they say, and
/// each step made a copy of them.
fn decoded(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}![]u8 {
    // What of it is itself, and whether all is.
    var at: usize = 0;
    while (at < bytes.len and isItself(bytes[at])) at += 1;
    if (at == bytes.len) return allocator.dupe(u8, bytes);

    var length = at;
    var i = at;
    while (i < bytes.len) : (length += 1) i += if (escapeAt(bytes, i) == null) 1 else "%XX".len;
    const text = try allocator.alloc(u8, length);
    @memcpy(text[0..at], bytes[0..at]);
    i = at;
    for (text[at..]) |*byte| {
        const escaped = escapeAt(bytes, i);
        byte.* = escaped orelse if (bytes[i] == '+') ' ' else bytes[i];
        i += if (escaped == null) 1 else "%XX".len;
    }
    if (std.unicode.utf8ValidateSlice(text)) return text;
    defer allocator.free(text);
    return utf8Decoded(allocator, text);
}

/// Whether `byte` is a character of its own that stands for itself.
inline fn isItself(byte: u8) bool {
    return byte != '%' and byte != '+' and byte < 0x80;
}

/// The byte that "%" and two hexadecimal digits at `i` stand for, or null where they do not stand there.
inline fn escapeAt(bytes: []const u8, i: usize) ?u8 {
    if (bytes[i] != '%' or bytes.len - i < "%XX".len) return null;
    const high = std.fmt.charToDigit(bytes[i + 1], 16) catch return null;
    const low = std.fmt.charToDigit(bytes[i + 2], 16) catch return null;
    return high << 4 | low;
}

/// Encoding Standard "UTF-8 decode without BOM": the UTF-8 decoder run over
/// `bytes` in replacement mode, with no BOM sniffed or stripped. Returns the
/// scalar values as UTF-8, owned by `allocator`.
///
/// The decoder's error handling is "replacement": each maximal subpart of an
/// ill-formed sequence is one U+FFFD, and the byte that ended it is decoded
/// again as the start of what follows. So it never fails - a strict
/// validation here made `new URL("http://h/?a=%ff")` throw.
///
/// Spec: https://encoding.spec.whatwg.org/#utf-8-decode-without-bom
///       https://encoding.spec.whatwg.org/#utf-8-decoder
///
/// For bytes that are not UTF-8: what is decodes to itself (`decoded`).
fn utf8Decoded(allocator: std.mem.Allocator, bytes: []const u8) error{OutOfMemory}![]u8 {
    const replacement = "\u{FFFD}";
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    // UTF-8 code point, bytes seen, bytes needed, lower and upper boundary.
    var code_point: u21 = 0;
    var bytes_seen: u3 = 0;
    var bytes_needed: u3 = 0;
    var lower: u8 = 0x80;
    var upper: u8 = 0xBF;
    var i: usize = 0;
    while (i < bytes.len) {
        const byte = bytes[i];
        if (bytes_needed == 0) {
            i += 1;
            switch (byte) {
                0x00...0x7F => try out.append(allocator, byte),
                0xC2...0xDF => {
                    bytes_needed = 1;
                    code_point = byte & 0x1F;
                },
                0xE0...0xEF => {
                    if (byte == 0xE0) lower = 0xA0;
                    if (byte == 0xED) upper = 0x9F;
                    bytes_needed = 2;
                    code_point = byte & 0xF;
                },
                0xF0...0xF4 => {
                    if (byte == 0xF0) lower = 0x90;
                    if (byte == 0xF4) upper = 0x8F;
                    bytes_needed = 3;
                    code_point = byte & 0x7;
                },
                else => try out.appendSlice(allocator, replacement),
            }
            continue;
        }
        if (byte < lower or byte > upper) {
            // Not a continuation here: the sequence so far is one U+FFFD,
            // and the byte is decoded again ("restore byte to ioQueue").
            code_point = 0;
            bytes_needed = 0;
            bytes_seen = 0;
            lower = 0x80;
            upper = 0xBF;
            try out.appendSlice(allocator, replacement);
            continue;
        }
        i += 1;
        lower = 0x80;
        upper = 0xBF;
        code_point = (code_point << 6) | (byte & 0x3F);
        bytes_seen += 1;
        if (bytes_seen != bytes_needed) continue;
        var buffer: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(code_point, &buffer) catch |err| invariant.unexpected(err, @src());
        try out.appendSlice(allocator, buffer[0..len]);
        code_point = 0;
        bytes_needed = 0;
        bytes_seen = 0;
    }
    // End of queue with a sequence unfinished: one U+FFFD.
    if (bytes_needed != 0) try out.appendSlice(allocator, replacement);
    return out.toOwnedSlice(allocator);
}

/// application/x-www-form-urlencoded string parser (spec line 1729)
///
/// Takes a scalar value string, UTF-8 encodes it, and parses it.
pub fn parseString(allocator: std.mem.Allocator, input: []const u8) ![]Tuple {
    // Input is already UTF-8 in Zig, so just parse it
    return parse(allocator, input);
}

// ============================================================================
// Tests
// ============================================================================

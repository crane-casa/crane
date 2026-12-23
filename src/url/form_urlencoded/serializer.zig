//! application/x-www-form-urlencoded Serializer
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#urlencoded-serializing
//! Spec Reference: Lines 1706-1724
//!
//! Serializes a list of name-value tuples into application/x-www-form-urlencoded format.

const std = @import("std");
const Tuple = @import("form_parser").Tuple;

/// application/x-www-form-urlencoded serializing (spec lines 1706-1724)
///
/// Takes a list of name-value tuples and returns an ASCII string.
///
/// Steps:
/// 1. Get output encoding (UTF-8)
/// 2. Create empty output string
/// 3. For each tuple:
///    - Percent-encode name with form_urlencoded encode set and space_as_plus=true
///    - Percent-encode value with form_urlencoded encode set and space_as_plus=true
///    - Append "&" if output not empty
///    - Append "name=value"
/// 4. Return output
///
/// Example:
/// ```
/// [("key", "value")] → "key=value"
/// [("a", "b c")] → "a=b+c"  // space becomes +
/// ```
///
/// How long the text is comes first, so it is one allocation, written once.
pub fn serialize(allocator: std.mem.Allocator, tuples: []const Tuple) ![]u8 {
    if (tuples.len == 0) return &.{};
    // Step 3.5's "=" of each tuple, and step 3.4's "&" before each but the first: the output is not empty once one is written.
    var length = 2 * tuples.len - 1;
    for (tuples) |tuple| length += encodedLength(tuple.name) + encodedLength(tuple.value);
    const text = try allocator.alloc(u8, length);
    var at: usize = 0;
    for (tuples, 0..) |tuple, i| {
        if (i != 0) {
            text[at] = '&';
            at += 1;
        }
        at = encode(text, at, tuple.name);
        text[at] = '=';
        at = encode(text, at + 1, tuple.value);
    }
    return text;
}

/// What each byte is in the text: itself, "+" for a space, and 0 for one that is percent-encoded - all but ASCII alphanumeric, "*", "-",
/// "." and "_" (the application/x-www-form-urlencoded percent-encode set, with spaceAsPlus).
const written: [256]u8 = table: {
    var bytes: [256]u8 = @splat(0);
    for (0..256) |byte| switch (byte) {
        'A'...'Z', 'a'...'z', '0'...'9', '*', '-', '.', '_' => bytes[byte] = byte,
        ' ' => bytes[byte] = '+',
        else => {},
    };
    break :table bytes;
};

fn encodedLength(input: []const u8) usize {
    var length = input.len;
    for (input) |byte| length += 2 * @as(usize, @intFromBool(written[byte] == 0));
    return length;
}

/// Write `input` to `text` from `start` on, and answer where it ends.
fn encode(text: []u8, start: usize, input: []const u8) usize {
    var at = start;
    for (input) |byte| {
        if (written[byte] != 0) {
            text[at] = written[byte];
            at += 1;
            continue;
        }
        const hex = "0123456789ABCDEF";
        text[at..][0..3].* = .{ '%', hex[byte >> 4], hex[byte & 0x0F] };
        at += 3;
    }
    return at;
}

// ============================================================================
// Tests
// ============================================================================

//! HTML §8.3 Base64 utility methods: the steps of atob() and btoa(), on
//! strings held as UTF-8 (the engine's DOMString representation).
//!
//! Every global that includes WindowOrWorkerGlobalScope answers these - the
//! Window, the WorkerGlobalScope, and the native worker global - so the steps
//! live here, once, rather than in any one of their impls.
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#atob

const std = @import("std");
const infra = @import("infra");

pub const Error = error{ InvalidCharacterError, OutOfMemory };

/// atob(data): the decoded bytes, isomorphic-decoded to a string and held
/// as UTF-8. The caller owns the result.
pub fn atob(allocator: std.mem.Allocator, data: []const u8) Error![]u8 {
    const decoded = try atobBytes(allocator, data);
    defer allocator.free(decoded);
    return infra.bytes.isomorphicDecodeToUtf8(allocator, decoded) catch return error.OutOfMemory;
}

/// HTML atob's IDL ByteString result: each decoded byte is one code unit.
/// Native callers that need UTF-8 text use atob above. Both results are owned.
pub fn atobBytes(allocator: std.mem.Allocator, data: []const u8) Error![]u8 {
    // Step 1: Let decodedData be the result of running forgiving-base64
    // decode on data.
    const decoded = infra.base64.forgivingBase64Decode(allocator, data) catch |err| switch (err) {
        // Step 2: If decodedData is failure, then throw an
        // "InvalidCharacterError" DOMException.
        error.InvalidBase64 => return error.InvalidCharacterError,
        error.OutOfMemory => return error.OutOfMemory,
    };
    // Step 3: Return decodedData - bytes, which script sees as the code
    // units 0x00-0xFF.
    return decoded;
}

/// btoa(data): the base64 of data's code points as bytes. The caller owns
/// the result.
pub fn btoa(allocator: std.mem.Allocator, data: []const u8) Error![]u8 {
    // An ASCII text is its own bytes.
    if (infra.bytes.isAsciiByteSequence(data)) return @constCast(try infra.base64.forgivingBase64Encode(allocator, data));
    // "throw an "InvalidCharacterError" DOMException if data contains any
    // character whose code point is greater than U+00FF. Otherwise ...
    // convert data to a byte sequence whose nth byte is the eight-bit
    // representation of the nth code point of data"
    const bytes = infra.bytes.isomorphicEncodeUtf8(allocator, data) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidCharacterError,
    };
    defer allocator.free(bytes);
    // "and then must apply forgiving-base64 encode to that byte sequence
    // and return the result."
    const encoded = try infra.base64.forgivingBase64Encode(allocator, bytes);
    return @constCast(encoded);
}

/// What btoa() answers for `characters`, each below U+0100 and one byte: written where the binding makes a String of it, the result of a
/// direct member that reads characters (dom.CallCharacters).
pub const Encoded = struct {
    characters: []const u8,

    pub fn most(self: Encoded) usize {
        return infra.base64.encodedLength(self.characters.len);
    }

    pub fn write(self: Encoded, room: []u8) ?[]const u8 {
        const encoded = room[0..self.most()];
        infra.base64.encodeInto(encoded, self.characters);
        return encoded;
    }
};

/// The same of atob(): null for characters that are not base64, for which it throws.
pub const Decoded = struct {
    characters: []const u8,

    pub fn most(self: Decoded) usize {
        return infra.base64.mostDecoded(self.characters.len);
    }

    pub fn write(self: Decoded, room: []u8) ?[]const u8 {
        return infra.base64.decodeInto(room, self.characters) catch null;
    }
};

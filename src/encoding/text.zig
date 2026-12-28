//! Encoding "decode" of whole texts and of byte streams to UTF-8, which is what every text of Crane's is in: documents, scripts, and what Fetch reads as one.
//!
//! Spec: https://encoding.spec.whatwg.org/#decode
//!
//! Most texts of the web are the same in UTF-8 as they came: in UTF-8 already, or in ASCII under whatever name. `of` says so instead of making a copy, and what
//! is ASCII in any other is copied by the vector (Decoder.decodeByRuns).

const std = @import("std");
const encodings = @import("encoding.zig");
const bom = @import("bom.zig");
const ascii = @import("utf8/ascii.zig");
const validation = @import("utf8/simd_validation.zig");
const Encoding = encodings.Encoding;

/// A text in UTF-8: the bytes that it was decoded from, where they are it already, or memory of its own.
pub const Text = struct {
    chars: []const u8,
    owned: bool,

    pub fn deinit(self: Text, allocator: std.mem.Allocator) void {
        if (self.owned) allocator.free(self.chars);
    }

    /// The text in memory of `allocator`'s, which is the caller's; this has gone.
    pub fn toOwned(self: Text, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        return if (self.owned) @constCast(self.chars) else allocator.dupe(u8, self.chars);
    }
};

/// "Decode" `bytes` with `fallback`: a byte order mark chooses the encoding and is removed; errors become U+FFFD (the "replacement" error mode).
pub fn of(allocator: std.mem.Allocator, bytes: []const u8, fallback: *const Encoding) std.mem.Allocator.Error!Text {
    // 1-2. BOM sniffing.
    const rest, const encoding = afterBom(bytes, fallback);
    // 3. Process a queue with an instance of encoding's decoder, ioQueue, output, and "replacement".
    return withoutBom(allocator, rest, encoding);
}

/// `of` where that is no work: the text is a part of `bytes`. Null where they have to be decoded.
pub fn asItIs(bytes: []const u8, fallback: *const Encoding) ?[]const u8 {
    const rest, const encoding = afterBom(bytes, fallback);
    return if (isItself(rest, encoding)) rest else null;
}

/// What follows the byte order mark, and the encoding that it says; or all of `bytes`, and `fallback`.
fn afterBom(bytes: []const u8, fallback: *const Encoding) struct { []const u8, *const Encoding } {
    const found = bom.sniff(bytes) orelse return .{ bytes, fallback };
    return .{ bytes[bom.length(found)..], switch (found) {
        .utf8 => &encodings.UTF_8,
        .utf16be => &encodings.UTF_16BE,
        .utf16le => &encodings.UTF_16LE,
    } };
}

/// "UTF-8 decode" `bytes`: a UTF-8 byte order mark is dropped, no other and no label changes the encoding.
pub fn ofUtf8(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!Text {
    return withoutBom(allocator, if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes, &encodings.UTF_8);
}

/// All of `bytes` through the decoder of `encoding`, whatever they begin with.
pub fn withoutBom(allocator: std.mem.Allocator, bytes: []const u8, encoding: *const Encoding) std.mem.Allocator.Error!Text {
    if (isItself(bytes, encoding)) return .{ .chars = bytes, .owned = false };
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacityPrecise(allocator, bytes.len + Stream.room);
    var stream: Stream = .init(encoding);
    try stream.decodeInto(allocator, &out, bytes, true);
    return .{ .chars = try out.toOwnedSlice(allocator), .owned = true };
}

/// Whether `bytes` are the same in UTF-8: valid UTF-8 is, and so is ASCII in nearly any other encoding.
fn isItself(bytes: []const u8, encoding: *const Encoding) bool {
    return switch (encoding.ascii) {
        .itself_seen_to => validation.utf8ValidateSlice(bytes),
        .itself => ascii.isAscii(bytes),
        .something_else => false,
    };
}

/// The decode of a byte stream that arrives in pieces, without BOM sniffing. A byte sequence, or a UTF-16 surrogate pair, split between two pieces decodes as one:
/// the decoder keeps what it has not finished until the next piece ("decode" step 3's "ioQueue", read as items arrive; Blink's TextResourceDecoder::Decode feeds
/// its codec each received chunk the same way, flushing at the end).
pub const Stream = struct {
    decoder: encodings.Decoder,

    /// What a character can need that has not been written: a decoder may ask for six bytes (Decoder.decodeToUtf8Fallback).
    const room = 16;

    pub fn init(encoding: *const Encoding) Stream {
        return .{ .decoder = encoding.newDecoder() };
    }

    /// Decode `input`, the stream's next bytes, appending UTF-8 to `out`. `last`: the stream ends with them, and an unfinished sequence is an error (U+FFFD)
    /// rather than kept for more.
    pub fn decodeInto(self: *Stream, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), input: []const u8, last: bool) std.mem.Allocator.Error!void {
        var rest = input;
        while (true) {
            // (Most texts are as long in UTF-8. One that is longer comes back here for more.)
            try out.ensureUnusedCapacity(allocator, rest.len + room);
            const result = self.decoder.decodeToUtf8Replacement(rest, out.unusedCapacitySlice(), last);
            out.items.len += result.bytes_written;
            rest = rest[result.bytes_consumed..];
            // (Malformed: a handler that can make no progress. What it has decoded stands.)
            if (result.status != .output_full) return;
        }
    }
};

//! The linked Brotli decoder must carry the CVE-2026-111497 fix, and must
//! treat damaged compressed input as data, never as a crash.
//!
//! CVE-2026-111497 (GHSA-9v8h-qqgm-4m35) is an out-of-bounds write in the
//! Brotli decoder, present in 1.0.3 through 1.2.0 and fixed in 1.2.1. A page
//! reaches this decoder along every path that accepts an outside compressed
//! stream: a `Content-Encoding: br` response body, a WOFF2 font, the
//! brotli-compressed certificate chain a TLS server may send, and
//! `DecompressionStream("brotli")`. None of those is privileged, so the
//! library Crane links must be at or past the fix, and the adapter must keep
//! turning malformed streams into a clean rejection.
const std = @import("std");
const platform = @import("platform");
const testing = std.testing;

/// A valid Brotli stream whose contents are "foo" (RFC 7932 literal block).
const foo = [_]u8{ 0x21, 0x08, 0x00, 0x04, 0x66, 0x6f, 0x6f, 0x03 };

/// `BrotliDecoderVersion()` from the linked Brotli C library (c/dec/decode.c).
/// Read the version the code that actually runs reports, not a string in a
/// doc or in the pin file. The platform's brotli kit links this symbol
/// wherever this suite compiles, because its codec calls are gated on
/// `platform.capabilities.brotli` and so is the reference below.
extern fn BrotliDecoderVersion() callconv(.c) u32;

test "the linked Brotli decoder is at or past 1.2.1 (CVE-2026-111497 fixed)" {
    if (comptime platform.capabilities.brotli == .unsupported) return;
    // Brotli encodes its version as (MAJOR << 24) | (MINOR << 12) | PATCH,
    // so 1.2.0 is 0x1002000 and the fixed 1.2.1 is 0x1002001.
    const fixed: u32 = (1 << 24) | (2 << 12) | 1;
    const linked = BrotliDecoderVersion();
    testing.expect(linked >= fixed) catch |err| {
        std.debug.print(
            "linked Brotli decoder is 0x{x}, needs >= 0x{x} (1.2.1) for CVE-2026-111497\n",
            .{ linked, fixed },
        );
        return err;
    };
}

const Outcome = enum { finished, rejected, incomplete };

/// Decode `stream` into a small scratch buffer with the step count and the
/// output bounded, so a malformed stream can neither run away nor read past
/// the buffers. `error.InvalidData` is the adapter's clean rejection and maps
/// to `.rejected`; `OutOfMemory`/`NotSupported` would be unexpected and bubble
/// up as a test failure. A crash or an unbounded loop fails the test by
/// killing or hanging the process, which is the property under test.
fn decodeBounded(allocator: std.mem.Allocator, stream: []const u8) !Outcome {
    const decoder = try platform.createBrotliDecoder(allocator);
    defer platform.destroyBrotliDecoder(decoder);
    var scratch: [256]u8 = undefined;
    var offset: usize = 0;
    var steps: usize = 0;
    while (steps < 4096) : (steps += 1) {
        const result = platform.decompressBrotli(decoder, .from(stream[offset..]), &scratch) catch |err| switch (err) {
            error.InvalidData => return .rejected,
            else => return err,
        };
        offset += result.consumed;
        switch (result.status) {
            .finished => return .finished,
            .need_output => {},
            .need_input => if (offset >= stream.len) return .incomplete,
        }
        // No input consumed and no output produced: the stream cannot advance.
        if (result.consumed == 0 and result.produced == 0) return .incomplete;
    }
    return .incomplete;
}

test "the Brotli decoder turns truncated and corrupted streams into data, never a crash" {
    if (comptime platform.capabilities.brotli == .unsupported) return;
    const allocator = testing.allocator;

    // A short stream and a longer round trip give varied internal structure
    // (block types, length codes) for the damage below to land on.
    var long_buf: [256]u8 = undefined;
    const long = long: {
        const encoder = try platform.createBrotliEncoder(allocator);
        defer platform.destroyBrotliEncoder(encoder);
        const r = try platform.compressBrotli(
            encoder,
            .from("Brotli robustness: repeated runs, runs, runs, and a tail."),
            &long_buf,
            true,
        );
        try testing.expectEqual(platform.CodecStatus.finished, r.status);
        break :long long_buf[0..r.produced];
    };

    const valids = [_][]const u8{ &foo, long };

    // The intact streams still decode.
    for (valids) |v| try testing.expectEqual(Outcome.finished, try decodeBounded(allocator, v));

    // Every single-byte truncation: decoded, rejected, or reported incomplete,
    // and in every case no crash, no leak, no unexpected error.
    for (valids) |v| {
        var cut: usize = 0;
        while (cut < v.len) : (cut += 1) {
            _ = try decodeBounded(allocator, v[0..cut]);
        }
    }

    // A bounded set of single-byte corruptions: flip low, mid, and all bits at
    // each position in turn and require the same clean handling.
    const masks = [_]u8{ 0x01, 0x40, 0xff };
    for (valids) |v| {
        var buf: [256]u8 = undefined;
        @memcpy(buf[0..v.len], v);
        for (0..v.len) |i| {
            for (masks) |m| {
                buf[i] = v[i] ^ m;
                _ = try decodeBounded(allocator, buf[0..v.len]);
                buf[i] = v[i];
            }
        }
    }
}

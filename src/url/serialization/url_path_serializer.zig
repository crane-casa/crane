//! URL Path Serializer
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-path-serializer
//! Spec Reference: Lines 1573-1581
//!
//! The URL path serializer takes a URL and returns an ASCII string
//! representing the serialized path.

const std = @import("std");
const URLRecord = @import("url_record").URLRecord;

/// URL Path Serializer (spec lines 1573-1581)
///
/// Steps:
/// 1. If url has an opaque path, then return url's path
/// 2. Let output be the empty string
/// 3. For each segment of url's path: append U+002F (/) followed by segment to output
/// 4. Return output
///
/// Examples:
/// - Opaque path "user@example.com" → "user@example.com"
/// - Segments ["path", "to", "file"] → "/path/to/file"
/// - Empty segments [] → ""
///
/// A record has the text already (url_record.zig).
pub fn serializePath(allocator: std.mem.Allocator, url: *const URLRecord) ![]const u8 {
    return allocator.dupe(u8, url.at.get(url.text, .pathname));
}

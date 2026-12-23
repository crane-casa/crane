//! URL Path Types
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-path-segment
//! Spec Reference: Lines 811-840
//!
//! A URL path is either:
//! - Opaque path (single string, no segments)
//! - List of path segments (array of strings)

const std = @import("std");
const invariant = @import("invariant");

/// A URL path is either a URL path segment or a list of zero or more URL path segments. What a url record is made of (url_record.zig
/// `Pieces`): its texts are another record's, or whoever's makes one of it.
pub const Path = union(enum) {
    /// An opaque path: "a URL path segment ... usually refers to a directory or a file" of no list.
    opaque_path: []const u8,
    segments: []const []const u8,
    /// A list as the serializer writes it (`Segments`).
    written: []const u8,
};

/// The URL path segments of a list, read off what the URL path serializer writes of it: "for each segment of url's path: append U+002F (/)
/// followed by segment to output". None has a "/" of its own, which ends one.
pub const Segments = struct {
    rest: []const u8,

    pub fn next(self: *Segments) ?[]const u8 {
        if (self.rest.len == 0) return null;
        invariant.assert(self.rest[0] == '/', @src());
        const end = std.mem.indexOfScalarPos(u8, self.rest, 1, '/') orelse self.rest.len;
        defer self.rest = self.rest[end..];
        return self.rest[1..end];
    }

    /// `list` without its last segment, if it has one: "shorten a url's path" of a list the serializer wrote.
    pub fn withoutLast(list: []const u8) []const u8 {
        return list[0 .. std.mem.lastIndexOfScalar(u8, list, '/') orelse 0];
    }
};

/// Check if path segment is single-dot (spec line 838)
///
/// Returns true if segment is:
/// - "." (literal dot)
/// - "%2e" or "%2E" (percent-encoded dot, case-insensitive)
pub fn isSingleDotPathSegment(segment: []const u8) bool {
    if (std.mem.eql(u8, segment, ".")) return true;
    if (std.ascii.eqlIgnoreCase(segment, "%2e")) return true;
    return false;
}

/// Check if path segment is double-dot (spec line 840)
///
/// Returns true if segment is:
/// - ".." (literal double-dot)
/// - ".%2e", "%2e.", or "%2e%2e" (percent-encoded variations, case-insensitive)
pub fn isDoubleDotPathSegment(segment: []const u8) bool {
    if (std.mem.eql(u8, segment, "..")) return true;
    if (std.ascii.eqlIgnoreCase(segment, ".%2e")) return true;
    if (std.ascii.eqlIgnoreCase(segment, "%2e.")) return true;
    if (std.ascii.eqlIgnoreCase(segment, "%2e%2e")) return true;
    return false;
}

//! URL Path Types
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-path-segment
//! Spec Reference: Lines 811-840
//!
//! A URL path is either:
//! - Opaque path (single string, no segments)
//! - List of path segments (array of strings)

const std = @import("std");

/// A URL path is either a URL path segment or a list of zero or more URL path segments. Its texts are another's: a url record's
/// (url_record.zig), or whoever's makes one of it.
pub const Path = union(enum) {
    /// An opaque path: "a URL path segment ... usually refers to a directory or a file" of no list.
    opaque_path: []const u8,
    segments: Segments,
};

/// A list of URL path segments.
pub const Segments = struct {
    items: []const []const u8 = &.{},

    pub inline fn toSlice(self: Segments) []const []const u8 {
        return self.items;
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

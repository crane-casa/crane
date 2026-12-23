//! URL Serializer
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#url-serialization
//! Spec Reference: Lines 1541-1571
//!
//! The URL serializer takes a URL and returns an ASCII string. If that string
//! is then parsed, the result will equal the URL that was serialized.

const std = @import("std");
const url_record = @import("url_record");
const URLRecord = url_record.URLRecord;

/// URL Serializer (spec lines 1541-1571)
///
/// Takes a URL and optional exclude_fragment flag (default false).
/// Returns an ASCII string.
///
/// The steps are `URLRecord.make`'s: a record is its serialization, and this is a copy of it.
///
/// Steps:
/// 1. Let output be url's scheme and U+003A (:) concatenated
/// 2. If url's host is non-null:
///    a. Append "//" to output
///    b. If url includes credentials:
///       i. Append url's username to output
///       ii. If url's password is not empty, append ":" followed by password
///       iii. Append "@" to output
///    c. Append url's host (serialized) to output
///    d. If url's port is non-null, append ":" followed by port to output
/// 3. If url's host is null, url does not have opaque path, url's path size > 1,
///    and url's path[0] is empty string, then append "/." to output
/// 4. Append the result of URL path serializing url to output
/// 5. If url's query is non-null, append "?" followed by query to output
/// 6. If exclude_fragment is false and url's fragment is non-null,
///    append "#" followed by fragment to output
/// 7. Return output
pub fn serialize(allocator: std.mem.Allocator, url: *const URLRecord, exclude_fragment: bool) ![]const u8 {
    return allocator.dupe(u8, if (exclude_fragment) url.withoutFragment() else url.text);
}

pub const Part = url_record.Part;

/// A url's text and where its parts are in it, for one that keeps no record: each part but an origin is a stretch of the text, so that
/// a getter puts nothing together.
pub const Text = struct {
    /// The url, serialized, with its fragment. OWNED: `deinit`.
    href: []const u8,
    at: url_record.Places,
    origin: url_record.Origin,

    pub fn of(allocator: std.mem.Allocator, url: *const URLRecord) !Text {
        return .{ .href = try allocator.dupe(u8, url.text), .at = url.at, .origin = url.origin() };
    }

    pub fn deinit(self: *const Text, allocator: std.mem.Allocator) void {
        allocator.free(self.href);
    }

    /// `part` of the url, BORROWED from the text; null for an origin origin.zig has to say.
    pub inline fn get(self: *const Text, comptime part: Part) ?[]const u8 {
        if (part != .origin) return self.at.get(self.href, part);
        return switch (self.origin) {
            .beginning => self.href[0..self.at.host_end],
            .none => "null",
            .elsewhere => null,
        };
    }
};

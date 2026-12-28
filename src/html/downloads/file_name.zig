//! The name of a file that a response is saved in: HTML "get the suggested filename"
//! (4.6.6 Downloading resources), and what a file system takes of it.
//!
//! Where the steps leave a choice, Chrome's, asked of Chrome 160.0.8195.19
//! (wpt-results/lanes/cmds1/evidence/downloads/; net/base/filename_util_internal.cc,
//! BSD-3, reproduced, not copied): an extension of the type where the name has none, or
//! where a program made the response (its URL has a query) and named it by nothing else.
//! A path is its last segment (RFC 6266 4.3), where Chrome puts "_" for each separator
//! (docs/deviations.md).
//!
//! The name comes from whoever made the page or the response, and is one in a folder of
//! the user's: it has no separator, no control character, no dot at its beginning - no
//! name of its own is hidden, "." or ".." - and no mark that turns the direction of a
//! text, with which "gpj.exe" reads "exe.jpg".

const std = @import("std");
const Allocator = std.mem.Allocator;
const content_disposition = @import("fetch").algorithms.content_disposition;
const file_selection = @import("../file_selection.zig");

/// A response that is saved, and who asked for it.
pub const Saved = struct {
    /// The response's URL, serialized.
    url: []const u8,
    /// Its Content-Disposition, all of its values as one, or null.
    content_disposition: ?[]const u8 = null,
    /// The essence of its type.
    mime_type: []const u8 = "",
    /// The `download` attribute of the hyperlink that was followed, or null.
    proposed: ?[]const u8 = null,
    /// "trusted operation": the document that asked, if one did, has the response's
    /// origin.
    trusted: bool = true,
};

/// What a name may have at the most, in bytes: file systems take 255, and a partial file
/// adds its extension, one of several its number.
const max_bytes = 230;

pub const nameless = "download";

/// "Get the suggested filename" for `saved`. OWNED.
pub fn suggested(allocator: Allocator, saved: Saved) Allocator.Error![]u8 {
    // 1.
    var field: content_disposition.Disposition = if (saved.content_disposition) |text| try content_disposition.parse(allocator, text) else .{};
    defer field.deinit(allocator);
    const proposed = if (saved.proposed) |name| if (name.len == 0) null else name else null;
    // 2-6: the header's name. Where it is neither an attachment's nor of the document's
    // origin it is 12's "filename selected by the user agent": the server's own, as in Chrome.
    // 7-10: the hyperlink's, for an attachment and for what is of its origin.
    const named = field.filename orelse if (field.attachment or saved.trusted) proposed else null;
    if (named) |name| if (try suitable(allocator, name)) |taken| return withExtension(allocator, taken, saved.mime_type, false);
    // A header that gives a name which no file can have gives this one, as in Chrome.
    if (named != null) return withExtension(allocator, try allocator.dupe(u8, nameless), saved.mime_type, false);
    // 11, and 12's "filename selected by the user agent": the URL is the response's own.
    const from_url = try nameOfUrl(allocator, saved.url);
    defer if (from_url.name) |name| allocator.free(name);
    if (from_url.name) |name| if (try suitable(allocator, name)) |taken| return withExtension(allocator, taken, saved.mime_type, from_url.made);
    return withExtension(allocator, try allocator.dupe(u8, nameless), saved.mime_type, false);
}

/// The last segment of the path of `url`, decoded (OWNED), or null; and whether a program
/// made what is there, to which a query was given.
fn nameOfUrl(allocator: Allocator, url: []const u8) Allocator.Error!struct { name: ?[]u8, made: bool } {
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return .{ .name = null, .made = false };
    const scheme = url[0..colon];
    // These have no path of names.
    if (std.mem.eql(u8, scheme, "data") or std.mem.eql(u8, scheme, "about")) return .{ .name = null, .made = false };
    const end = std.mem.indexOfAny(u8, url, "?#") orelse url.len;
    const made = end < url.len and url[end] == '?';
    const slash = std.mem.lastIndexOfScalar(u8, url[0..end], '/') orelse colon;
    const segment = url[slash + 1 .. end];
    // The authority is none: "https://a.test" has a path in its serialization.
    if (segment.len == 0) return .{ .name = null, .made = made };
    const decoded = try content_disposition.percentDecoded(allocator, segment);
    if (std.unicode.utf8ValidateSlice(decoded.bytes)) return .{ .name = decoded.bytes, .made = made };
    allocator.free(decoded.bytes);
    return .{ .name = try allocator.dupe(u8, segment), .made = made };
}

/// 14: `name` as a file system of any kind takes it, or null when nothing of it is left.
/// OWNED.
pub fn suitable(allocator: Allocator, name: []const u8) Allocator.Error!?[]u8 {
    const separator = std.mem.lastIndexOfAny(u8, name, "/\\");
    const segment = if (separator) |at| name[at + 1 ..] else name;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, segment.len);
    var at: usize = 0;
    while (at < segment.len) {
        const length = std.unicode.utf8ByteSequenceLength(segment[at]) catch 1;
        const bytes = segment[at..@min(at + length, segment.len)];
        at += bytes.len;
        const character = std.unicode.utf8Decode(bytes) catch {
            out.appendAssumeCapacity('_');
            continue;
        };
        switch (kindOf(character)) {
            .name => out.appendSliceAssumeCapacity(bytes),
            .illegal => out.appendAssumeCapacity('_'),
            .nothing => {},
        }
    }
    const taken = std.mem.trim(u8, out.items, " .");
    if (taken.len == 0) return null;
    return try shortened(allocator, taken);
}

/// Whether `name` can be what `suggested` gives: another process says that it is
/// (away.zig).
pub fn isSuitable(name: []const u8) bool {
    if (name.len == 0 or name.len > max_bytes + 32 or std.mem.trim(u8, name, " .").len != name.len) return false;
    // utf-8: `suitable` leaves nothing in a name that is none.
    const text = std.unicode.Utf8View.init(name) catch return false;
    var characters = text.iterator();
    while (characters.nextCodepoint()) |character| if (kindOf(character) != .name) return false;
    return true;
}

const Kind = enum { name, illegal, nothing };

fn kindOf(character: u21) Kind {
    return switch (character) {
        // Control characters, and the ends of a line and of a paragraph.
        0...0x1f, 0x7f...0x9f, 0x2028, 0x2029 => .nothing,
        // The marks, embeddings, overrides and isolates of UAX #9, and what no reader
        // sees: a zero-width space and a byte order mark.
        0x061c, 0x200b, 0x200e, 0x200f, 0x202a...0x202e, 0x2066...0x2069, 0xfeff => .nothing,
        // What some file system has a meaning for (base::i18n::
        // ReplaceIllegalCharactersInPath).
        '"', '*', '/', ':', '<', '>', '?', '\\', '|' => .illegal,
        else => .name,
    };
}

/// `name` within `max_bytes`: what is before its extension is cut, before a character.
/// OWNED.
fn shortened(allocator: Allocator, name: []const u8) Allocator.Error![]u8 {
    if (name.len <= max_bytes) return allocator.dupe(u8, name);
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse name.len;
    // What is longer is no extension.
    const extension = if (name.len - dot <= 16) name[dot..] else "";
    var end = max_bytes - extension.len;
    while (end != 0 and name[end] & 0xc0 == 0x80) end -= 1;
    return std.mem.concat(allocator, u8, &.{ name[0..end], extension });
}

/// 15-20: `name` (taken here), with the extension of `mime_type` where it has none. OWNED.
fn withExtension(allocator: Allocator, name: []u8, mime_type: []const u8, made: bool) Allocator.Error![]u8 {
    errdefer allocator.free(name);
    const dot = std.mem.lastIndexOfScalar(u8, name, '.');
    const extension = if (dot) |at| name[at + 1 ..] else "";
    if (extension.len != 0 and !made) return name;
    const wanted = file_selection.extensionOfType(mime_type) orelse return name;
    if (extension.len != 0 and file_selection.isExtensionOfType(extension, mime_type)) return name;
    const base = name[0 .. dot orelse name.len];
    const whole = try std.mem.concat(allocator, u8, &.{ base, ".", wanted });
    allocator.free(name);
    return whole;
}

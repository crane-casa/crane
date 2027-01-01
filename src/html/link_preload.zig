//! What a preload asks for (HTML 4.6.8.20): the address and the destination that its attributes give in an environment. One rule for a link element, for the
//! speculative parser, which runs ahead of it, and for a `Link` header, so that none of them fetches what another does not.

const std = @import("std");
const css = @import("css");
const link_types = @import("link_types.zig");
const image_source_selection = @import("image_source_selection.zig");

const MediaValues = css.media_queries.MediaValues;
const Destination = link_types.Destination;

/// The attributes of a link element, or the parameters of a link in a header.
pub const Said = struct {
    href: ?[]const u8 = null,
    as: ?[]const u8 = null,
    type: ?[]const u8 = null,
    media: ?[]const u8 = null,
    imagesrcset: ?[]const u8 = null,
    imagesizes: ?[]const u8 = null,

    /// Whether the answer depends on the environment.
    pub fn asksEnvironment(self: *const Said) bool {
        return self.media != null or self.imagesrcset != null;
    }
};

/// What is fetched: `href`, not parsed yet, is a part of what was said.
pub const Wanted = struct { href: []const u8, destination: Destination };

/// Null where nothing is.
pub fn wanted(allocator: std.mem.Allocator, said: *const Said, environment: MediaValues) ?Wanted {
    // "Translate a preload destination"; "If destination is null, then return."
    const destination = link_types.preloadDestination(said.as) orelse return null;
    // 4.2.4.1: the media attribute "is prescriptive. The user agent must apply the external resource when the media attribute's value matches the environment [...], and must not
    // apply it otherwise".
    if (!matchesMedia(allocator, said.media, environment)) return null;
    // "Preload", step 1: "If options's type doesn't match options's destination, then return."
    if (!typeMatches(allocator, said.type, destination)) return null;
    const href = said.href orelse "";
    // Step 2: of a picture with a source set, the source that an img would take. Its href is the source set's default one.
    if (destination == .image) if (said.imagesrcset) |srcset| {
        const source = image_source_selection.selectFromAttributes(allocator, href, srcset, said.imagesizes orelse "", null, environment) orelse return null;
        return if (source.url.len == 0) null else .{ .href = source.url, .destination = destination };
    };
    return if (href.len == 0) null else .{ .href = href, .destination = destination };
}

/// Whether a media attribute with the value `text` matches: one that is not there does.
pub fn matchesMedia(allocator: std.mem.Allocator, text: ?[]const u8, environment: MediaValues) bool {
    const media = text orelse return true;
    return css.media_queries.MediaQueryList.matchesQuery(allocator, media, &environment) catch true;
}

/// A type "matches" a preload destination.
pub fn typeMatches(allocator: std.mem.Allocator, text: ?[]const u8, destination: Destination) bool {
    // Steps 1, 2, 4 and 6.
    if (!link_types.typeMatches(text, destination)) return false;
    const said = text orelse return true;
    if (said.len == 0) return true;
    // Steps 3 and 5: "If mimeTypeRecord is not supported by the user agent, then return false."
    return switch (destination) {
        .image => image_source_selection.sourceTypeSupported(allocator, said),
        .font => fontTypeSupported(said),
        // (The essence that is asked for is one that is supported.)
        else => true,
    };
}

fn fontTypeSupported(text: []const u8) bool {
    const essence = std.mem.trim(u8, text[0 .. std.mem.indexOfScalar(u8, text, ';') orelse text.len], " \t\n\x0C\r");
    inline for (.{
        "font/collection",       "font/otf",              "font/sfnt",            "font/ttf",             "font/woff", "font/woff2",
        "application/font-sfnt", "application/font-woff", "application/font-otf", "application/font-ttf",
    }) |known| {
        if (std.ascii.eqlIgnoreCase(essence, known)) return true;
    }
    return false;
}

const testing = std.testing;

fn hrefOf(said: Said) []const u8 {
    const narrow: MediaValues = .{ .width = 400, .resolution = 1 };
    return if (wanted(testing.allocator, &said, narrow)) |found| found.href else "nothing";
}

test "a preload asks for what its media, its type and its source set leave" {
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "image" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .href = "a" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .as = "image" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .href = "a", .as = "image", .media = "(min-width: 500px)" }));
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "image", .media = "(max-width: 500px)" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .href = "a", .as = "image", .type = "image/foobar" }));
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "image", .type = "image/svg+xml; charset=utf-8" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .href = "a", .as = "font", .type = "font/foobar" }));
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "font", .type = "font/WOFF2" }));
    try testing.expectEqualStrings("s", hrefOf(.{ .href = "a", .as = "image", .imagesrcset = "s 400w, l 1600w", .imagesizes = "100vw" }));
    try testing.expectEqualStrings("s", hrefOf(.{ .as = "image", .imagesrcset = "s 1x, l 2x" }));
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "image", .imagesrcset = "" }));
    try testing.expectEqualStrings("nothing", hrefOf(.{ .as = "image", .imagesrcset = "" }));
    try testing.expectEqualStrings("a", hrefOf(.{ .href = "a", .as = "script", .imagesrcset = "s 1x" }));
}

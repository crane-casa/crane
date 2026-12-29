//! Storage keys as the protocol writes them: Blink's StorageKey::Serialize and Deserialize
//! (third_party/blink/common/storage_key/storage_key.cc). The origin and a slash; then "^0" and
//! the site of the tab's page where that is another one, or "^31" where only a frame between the
//! two is. What Chrome 160 reads and what it refuses:
//! wpt-results/lanes/cmds1/evidence/clearsite1737/storagekey-chrome160.txt.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const origins = @import("fetch").internal.origins;
const StorageKey = @import("dom").storage_events.StorageKey;

const with_ancestor = "^31";
const with_site = "^0";

/// What a file has for an origin, and for a site (dom.global_settings.storageKeyOf).
const of_files: StorageKey = .initBorrowed("file://", "file://", false);

/// `arena` has what this and the others give, or `text` and `url` have.
pub fn write(arena: Allocator, key: StorageKey) Allocator.Error![]const u8 {
    if (!key.has_cross_site_ancestor) return std.fmt.allocPrint(arena, "{s}/", .{key.origin});
    if (cookiestore.sameSite(arena, key.origin, key.top_level_site) catch false) return std.fmt.allocPrint(arena, "{s}/" ++ with_ancestor, .{key.origin});
    return std.fmt.allocPrint(arena, "{s}/" ++ with_site ++ "{s}", .{ key.origin, key.top_level_site });
}

/// The key that `text` is, as `write` writes it; null for anything else.
pub fn read(arena: Allocator, text: []const u8) Allocator.Error!?StorageKey {
    const end = std.mem.indexOfScalar(u8, text, '^') orelse text.len;
    if (end == 0 or text[end - 1] != '/') return null;
    var key = (try ofUrl(arena, text[0..end])) orelse return null;
    if (!std.mem.eql(u8, key.origin, text[0 .. end - 1])) return null;
    const rest = text[end..];
    if (rest.len == 0) return key;
    key.has_cross_site_ancestor = true;
    if (std.mem.eql(u8, rest, with_ancestor)) return key;
    if (!std.mem.startsWith(u8, rest, with_site)) return null;
    const site = rest[with_site.len..];
    // One of the same site is the first form.
    if (std.mem.eql(u8, site, key.top_level_site)) return null;
    const above = (try ofUrl(arena, site)) orelse return null;
    if (!std.mem.eql(u8, above.origin, site) or !std.mem.eql(u8, above.top_level_site, site)) return null;
    key.top_level_site = site;
    return key;
}

/// The key of a page whose URL is `url`; null where its origin is opaque, or `url` is none.
pub fn ofUrl(arena: Allocator, url: []const u8) Allocator.Error!?StorageKey {
    if (std.ascii.startsWithIgnoreCase(url, "file:")) return of_files;
    const origin = origins.serializedOriginOf(arena, url) catch return error.OutOfMemory;
    const site = (cookiestore.siteOf(arena, origin) catch return error.OutOfMemory) orelse return null;
    return .initBorrowed(origin, site, false);
}

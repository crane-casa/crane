//! A hyperlink element's url, kept parsed between reads (GitHub #656).
//!
//! HTML 4.6.3 "API for a and area elements" (and HyperlinkElementUtils,
//! which SVG's and MathML's a include): every URL getter first runs
//! "reinitialize url", which re-runs "set the url" for every url but a blob:
//! one with an opaque path - so what a getter reads is always the href
//! content attribute encoding-parsed against the node document's CURRENT
//! document base URL and character encoding:
//!
//!   "set the url": 1. Set this element's url to null. 2. If this element's
//!   href content attribute is absent, then return. 3. Let url be the result
//!   of encoding-parsing a URL given this element's href content attribute's
//!   value, relative to this element's node document. 4. If url is not
//!   failure, then set this element's url to url.
//!
//! That parse is a function of three strings - the href, the document base
//! URL's serialization and the document's encoding - and of the blob URL
//! store, whose entry only the url's ORIGIN reads (dom.hyperlink_url_origin
//! keeps it, from "set the url" time). So a Browser keeps the records that
//! step 3 made last (`Recent`), each with its three strings and its blob URL
//! entry let go, and gives one back to a getter for as long as the three
//! strings are the ones it was parsed from: a change of href, a <base>
//! inserted, changed or removed, the document's URL changed (pushState, an
//! about: base), the encoding changed, the element adopted into another
//! document - each makes the next getter parse again, and nothing has to
//! say so. The key is the inputs themselves: Gecko keeps a link's parsed URI
//! on the link (Link::mCachedURI) and resets it on a base change only for the
//! links Document::RefreshLinkHrefs finds in mStyledLinks - those registered
//! for :visited - so an unregistered link can keep a stale URI
//! (dom/base/Link.cpp, Document.cpp at firefox ac8fd43fe1). Blink resolves on
//! every read through a per-document cache keyed by the base URL and the
//! relative string (Document::CompleteURLWithOverride, url_cache_,
//! core/dom/document.cc at chromium 215e11b8cc); WebKit parses on every read
//! (HTMLAnchorElement::href -> Document::encodingParseURL).
//!
//! NOT ON THE LINK, where the record was until GitHub #963. A page reads the
//! parts of a link's url one after another - its origin, its path, its search -
//! and then the next link's: a router's click, a list of links that is
//! filtered. Kept on each, a url was four allocations for one read, and an
//! element that owned something: a link that script made, asked and dropped
//! took 14,700 instructions, 11,400 of them for the url. Blink's cache is the
//! model; it is a Browser's here, for a url says nothing of whose it is.

const std = @import("std");
const runtime = @import("runtime");
const api_parser = @import("api_parser");
const node_base = @import("node_base.zig");
const encoding_parse = @import("encoding_parse.zig");
const document_internals = @import("document_internals.zig");

pub const URLRecord = api_parser.URLRecord;

/// The part of a url that a getter answers.
pub const Part = api_parser.URLPart;

/// How many urls a Browser keeps, each in one place (`placeOf`): a page's menu, or a screen of its list.
const kept_urls = 64;

/// The urls that a Browser's links were asked for last, parsed. A side table of its scope, of its window agent's thread.
pub const Recent = struct {
    allocator: std.mem.Allocator,
    urls: [kept_urls]?*Kept = @splat(null),

    pub fn init(allocator: std.mem.Allocator) Recent {
        return .{ .allocator = allocator };
    }

    /// How many urls there are, and how many bytes they have, for a test.
    pub fn count(self: *const Recent) usize {
        var urls: usize = 0;
        for (self.urls) |place| urls += @intFromBool(place != null);
        return urls;
    }

    pub fn bytes(self: *const Recent) usize {
        var all: usize = 0;
        for (self.urls) |place| if (place) |kept| {
            all += @sizeOf(Kept) + kept.key.len + kept.record.text.len;
        };
        return all;
    }

    pub fn deinit(self: *Recent) void {
        for (&self.urls) |*place| {
            const kept = place.* orelse continue;
            place.* = null;
            kept.destroy(self.allocator);
        }
    }
};

/// A parsed url and what it was parsed from.
const Kept = struct {
    record: URLRecord,
    /// The href, then the document base URL, then the encoding's name, in one block.
    key: []u8,
    href_len: usize,
    base_len: usize,

    fn matches(self: *const Kept, href: []const u8, base: []const u8, encoding: []const u8) bool {
        if (self.href_len != href.len or self.base_len != base.len or self.key.len != href.len + base.len + encoding.len) return false;
        return std.mem.eql(u8, self.key[0..href.len], href) and
            std.mem.eql(u8, self.key[href.len..][0..base.len], base) and
            std.mem.eql(u8, self.key[href.len + base.len ..], encoding);
    }

    fn destroy(self: *Kept, allocator: std.mem.Allocator) void {
        self.record.deinit();
        allocator.free(self.key);
        allocator.destroy(self);
    }
};

/// The url "set the url" gives `element` whose href is `href` (borrowed), as
/// a getter reads it after "reinitialize url": the record kept of the same
/// href, base URL and encoding, else parsed now, and kept. Null when the href
/// does not parse (failure: the url is null).
/// BORROWED until the next url of a link of the Browser is asked for.
pub fn of(element: *runtime.Instance, href: []const u8) error{OutOfMemory}!?*const URLRecord {
    const document = node_base.ofState(element.state).documentInstance() orelse element;
    const base = document_internals.ownBaseURL(document) orelse document_internals.documentBaseURL(document) orelse "";
    const encoding = document_internals.getEncoding(document) orelse "";
    const recent = try runtime.BrowserScope.ofInstance(element).table(.link_urls, Recent);
    const place = &recent.urls[placeOf(href)];
    if (place.*) |kept| if (kept.matches(href, base, encoding)) return &kept.record;
    return if (try parse(recent, place, element, href, base, encoding)) |kept| &kept.record else null;
}

/// `part` of the url of `of`, or null where `of` answers null. BORROWED as `of`'s record is; `error.Elsewhere` for an origin that
/// is not in the url's text.
pub inline fn partOf(element: *runtime.Instance, href: []const u8, comptime part: Part) error{ OutOfMemory, Elsewhere }!?[]const u8 {
    const url = (try of(element, href)) orelse return null;
    if (part != .origin) return url.at.get(url.text, part);
    return switch (url.origin()) {
        .beginning => url.text[0..url.at.host_end],
        .none => "null",
        .elsewhere => error.Elsewhere,
    };
}

/// Where the url of `href` is kept: by every byte of it, for the links of a page differ in their middle as often as in their end.
fn placeOf(href: []const u8) usize {
    const odd = 0x9E37_79B9_7F4A_7C15;
    var mixed: u64 = href.len;
    var at: usize = 0;
    while (at + 8 < href.len) : (at += 8) {
        mixed = (mixed ^ std.mem.readInt(u64, href[at..][0..8], .little)) *% odd;
        mixed ^= mixed >> 32;
    }
    var end: u64 = 0;
    if (href.len >= 8) end = std.mem.readInt(u64, href[href.len - 8 ..][0..8], .little) else for (href) |byte| end = end << 8 | byte;
    return @intCast(((mixed ^ end) *% odd) >> comptime (64 - @as(comptime_int, std.math.log2_int(usize, kept_urls))));
}

noinline fn parse(recent: *Recent, place: *?*Kept, element: *runtime.Instance, href: []const u8, base: []const u8, encoding: []const u8) error{OutOfMemory}!?*Kept {
    @import("work_counts.zig").add(.link_urls_parsed);
    const allocator = recent.allocator;
    // 3. Let url be the result of encoding-parsing a URL given this
    //    element's href content attribute's value, relative to this
    //    element's node document.
    var record = (try encoding_parse.encodingParse(allocator, element, href)) orelse return null;
    // The blob URL entry is the origin's alone, which "set the url" captured
    // (dom.hyperlink_url_origin): a kept record holds no Blob.
    if (record.blob_url_entry) |entry| {
        entry.release();
        record.blob_url_entry = null;
    }
    errdefer record.deinit();
    const key = try allocator.alloc(u8, href.len + base.len + encoding.len);
    errdefer allocator.free(key);
    const kept = try allocator.create(Kept);
    @memcpy(key[0..href.len], href);
    @memcpy(key[href.len..][0..base.len], base);
    @memcpy(key[href.len + base.len ..], encoding);
    kept.* = .{ .record = record, .key = key, .href_len = href.len, .base_len = base.len };
    if (place.*) |old| old.destroy(allocator);
    place.* = kept;
    return kept;
}

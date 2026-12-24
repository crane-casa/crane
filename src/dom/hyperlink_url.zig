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

/// How many urls a Browser keeps, and how many bytes they may have between them: the links of a long page, each asked for a part of its
/// url in turn, and then again. (Blink's cache is a document's, and keeps as many: of 500 links asked in turn it parses none again, of 520
/// each one.) A page's menu is some forty, a list of links that is filtered a few hundred.
const most_urls = 512;
const most_bytes = 256 * 1024;

/// The urls that a Browser's links were asked for last, parsed. A side table of its scope, of its window agent's thread.
///
/// A url is found by the hash of its href, and the first that was parsed is the first to go. Each hash had one place, of 64, when the
/// store was new: two links that met in a place pushed each other out, and of forty links that a page asked in turn four of five
/// questions parsed again (GitHub #963).
pub const Recent = struct {
    allocator: std.mem.Allocator,
    /// The urls of each hash's place, one after another (`Kept.next`).
    places: [most_urls]?*Kept = @splat(null),
    /// The url that was parsed first, and the last one (`Kept.younger`).
    oldest: ?*Kept = null,
    youngest: ?*Kept = null,
    urls: usize = 0,
    held: usize = 0,

    pub fn init(allocator: std.mem.Allocator) Recent {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Recent) void {
        while (self.oldest != null) self.dropOldest();
    }

    /// How many urls there are, and how many bytes they have, for a test.
    pub fn count(self: *const Recent) usize {
        return self.urls;
    }

    pub fn bytes(self: *const Recent) usize {
        return self.held;
    }

    /// `kept`, just parsed, is the last one; and the oldest go while there are too many. It stays itself, however long it is: its reader
    /// has it.
    fn keep(self: *Recent, kept: *Kept) void {
        const place = &self.places[placeOf(kept.hash)];
        kept.next = place.*;
        place.* = kept;
        if (self.youngest) |last| last.younger = kept else self.oldest = kept;
        self.youngest = kept;
        self.urls += 1;
        self.held += kept.size();
        while ((self.urls > most_urls or self.held > most_bytes) and self.oldest != kept) self.dropOldest();
    }

    fn dropOldest(self: *Recent) void {
        const kept = self.oldest.?;
        var at = &self.places[placeOf(kept.hash)];
        while (at.* != kept) at = &at.*.?.next;
        at.* = kept.next;
        self.oldest = kept.younger;
        if (self.oldest == null) self.youngest = null;
        self.urls -= 1;
        self.held -= kept.size();
        kept.record.deinit();
        kept.free(self.allocator);
    }
};

/// What a url is parsed from: BORROWED for a look-up.
const Source = struct {
    href: []const u8,
    /// The document base URL, and the name of the document's encoding.
    base: []const u8,
    encoding: []const u8,

    fn length(self: *const Source) usize {
        return self.href.len + self.base.len + self.encoding.len;
    }
};

/// A parsed url and what it was parsed from, in one block: `Kept`, the bytes of `source`, and the room that the record's text is in, if it
/// is no longer.
const Kept = struct {
    record: URLRecord,
    hash: u64,
    /// The next url in its place, and the one that was parsed after it.
    next: ?*Kept = null,
    younger: ?*Kept = null,
    source: Source,
    room: []u8,

    fn create(allocator: std.mem.Allocator, hash: u64, source: *const Source) error{OutOfMemory}!*Kept {
        // An absolute url is as long as its href, most often; another begins as the base does. A guess: a longer text has its own block.
        const room = source.href.len + if (beginsWithScheme(source.href)) 0 else source.base.len;
        const block = try allocator.alignedAlloc(u8, .of(Kept), @sizeOf(Kept) + source.length() + room);
        const kept: *Kept = @ptrCast(block.ptr);
        kept.* = .{ .record = undefined, .hash = hash, .source = undefined, .room = block[block.len - room ..] };
        var rest: []u8 = block[@sizeOf(Kept)..];
        inline for (.{ "href", "base", "encoding" }) |name| {
            const text = @field(source, name);
            @memcpy(rest[0..text.len], text);
            @field(kept.source, name) = rest[0..text.len];
            rest = rest[text.len..];
        }
        return kept;
    }

    fn free(self: *Kept, allocator: std.mem.Allocator) void {
        const block: [*]align(@alignOf(Kept)) u8 = @ptrCast(self);
        allocator.free(block[0..self.blockSize()]);
    }

    fn blockSize(self: *const Kept) usize {
        return @sizeOf(Kept) + self.source.length() + self.room.len;
    }

    fn size(self: *const Kept) usize {
        return self.blockSize() + if (self.record.owns_text) self.record.text.len else 0;
    }

    fn isOf(self: *const Kept, source: *const Source) bool {
        return std.mem.eql(u8, self.source.href, source.href) and std.mem.eql(u8, self.source.base, source.base) and std.mem.eql(u8, self.source.encoding, source.encoding);
    }
};

/// Whether `href` begins as an absolute url does, by its first bytes.
fn beginsWithScheme(href: []const u8) bool {
    for (href[0..@min(href.len, 16)]) |byte| switch (byte) {
        ':' => return true,
        '/', '?', '#' => return false,
        else => {},
    };
    return false;
}

/// The url "set the url" gives `element` whose href is `href` (borrowed), as
/// a getter reads it after "reinitialize url": the record kept of the same
/// href, base URL and encoding, else parsed now, and kept. Null when the href
/// does not parse (failure: the url is null).
/// BORROWED until the next url of a link of the Browser is asked for.
pub fn of(element: *runtime.Instance, href: []const u8) error{OutOfMemory}!?*const URLRecord {
    const document = node_base.ofState(element.state).documentInstance() orelse element;
    const source: Source = .{
        .href = href,
        .base = document_internals.ownBaseURL(document) orelse document_internals.documentBaseURL(document) orelse "",
        .encoding = document_internals.getEncoding(document) orelse "",
    };
    const recent = try runtime.BrowserScope.ofInstance(element).table(.link_urls, Recent);
    const hash = hashOf(href);
    var at = recent.places[placeOf(hash)];
    while (at) |kept| : (at = kept.next) if (kept.hash == hash and kept.isOf(&source)) return &kept.record;
    return parse(recent, element, hash, &source);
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

/// By every byte of `href`, for the links of a page differ in their middle as often as in their end.
fn hashOf(href: []const u8) u64 {
    const odd = 0x9E37_79B9_7F4A_7C15;
    var mixed: u64 = href.len;
    var at: usize = 0;
    while (at + 8 < href.len) : (at += 8) {
        mixed = (mixed ^ std.mem.readInt(u64, href[at..][0..8], .little)) *% odd;
        mixed ^= mixed >> 32;
    }
    var end: u64 = 0;
    if (href.len >= 8) end = std.mem.readInt(u64, href[href.len - 8 ..][0..8], .little) else for (href) |byte| end = end << 8 | byte;
    return (mixed ^ end) *% odd;
}

/// Where a url whose href's hash is `hash` is looked for.
fn placeOf(hash: u64) usize {
    return @intCast(hash >> comptime (64 - @as(comptime_int, std.math.log2_int(usize, most_urls))));
}

/// The url of `source`, parsed now, and kept.
noinline fn parse(recent: *Recent, element: *runtime.Instance, hash: u64, source: *const Source) error{OutOfMemory}!?*const URLRecord {
    @import("work_counts.zig").add(.link_urls_parsed);
    const kept: *Kept = try .create(recent.allocator, hash, source);
    // 3. Let url be the result of encoding-parsing a URL given this
    //    element's href content attribute's value, relative to this
    //    element's node document.
    const parsed = encoding_parse.encodingParse(&kept.record, .{ .allocator = recent.allocator, .room = kept.room }, element, source.href) catch |err| {
        kept.free(recent.allocator);
        return err;
    };
    if (!parsed) {
        kept.free(recent.allocator);
        return null;
    }
    // The blob URL entry is the origin's alone, which "set the url" captured
    // (dom.hyperlink_url_origin): a kept record holds no Blob.
    if (kept.record.blob_url_entry) |entry| {
        entry.release();
        kept.record.blob_url_entry = null;
    }
    recent.keep(kept);
    return &kept.record;
}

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
//! keeps it, from "set the url" time). So the record step 3 makes is kept
//! here, with its blob URL entry let go, and given back to a getter while
//! the three strings are the ones it was parsed from: a change of href, a
//! <base> inserted, changed or removed, the document's URL changed
//! (pushState, an about: base), the encoding changed, the element adopted
//! into another document - each makes the next getter parse again. The key
//! is the inputs themselves rather than a signal that they changed: Gecko
//! keeps a link's parsed URI the same way (Link::mCachedURI) but resets it on
//! a base change only for the links Document::RefreshLinkHrefs finds in
//! mStyledLinks - those registered for :visited - so an unregistered link can
//! keep a stale URI (dom/base/Link.cpp, Document.cpp at firefox ac8fd43fe1).
//! Blink resolves on every read through a per-document cache keyed by the
//! base URL and the relative string (Document::CompleteURLWithOverride,
//! url_cache_, core/dom/document.cc at chromium 215e11b8cc); WebKit parses
//! on every read (HTMLAnchorElement::href -> Document::encodingParseURL).
//!
//! The record lives in the element's rare block (`node_rare_data.Field.
//! hyperlink_url`), made by the first getter and freed with the element or
//! when the href changes ("set the url", `forget`).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const api_parser = @import("api_parser");
const rare_data = @import("node_rare_data.zig");
const encoding_parse = @import("encoding_parse.zig");
const document_internals = @import("document_internals.zig");

pub const URLRecord = api_parser.URLRecord;
pub const URLText = api_parser.URLText;

/// The element's parsed url and what it was parsed from.
pub const Kept = struct {
    allocator: std.mem.Allocator,
    record: URLRecord,
    /// `record`, serialized, once a getter has asked for a part of it (`textOf`).
    text: ?URLText = null,
    /// The href, then the document base URL, then the encoding's name, in
    /// one block: what `record` was parsed from.
    key: []u8,
    href_len: usize,
    base_len: usize,

    fn matches(self: *const Kept, href: []const u8, base: []const u8, encoding: []const u8) bool {
        if (self.href_len != href.len or self.base_len != base.len) return false;
        if (self.key.len != href.len + base.len + encoding.len) return false;
        return std.mem.eql(u8, self.key[0..href.len], href) and
            std.mem.eql(u8, self.key[href.len..][0..base.len], base) and
            std.mem.eql(u8, self.key[href.len + base.len ..], encoding);
    }

    pub fn destroy(self: *Kept) void {
        const allocator = self.allocator;
        if (self.text) |*text| text.deinit(allocator);
        self.record.deinit();
        allocator.free(self.key);
        allocator.destroy(self);
    }
};

/// The url "set the url" gives `element` whose href is `href` (borrowed), as
/// a getter reads it after "reinitialize url": the kept record when it was
/// parsed from the same href, base URL and encoding, else parsed now (and
/// kept). Null when the href does not parse (failure: the url is null).
/// BORROWED until the element's next getter or href change.
pub fn of(element: *runtime.Instance, href: []const u8) error{OutOfMemory}!?*const URLRecord {
    return &((try keptOf(element, href)) orelse return null).record;
}

/// The url of `of`, serialized, which a getter returns a part of. BORROWED as `of`'s record is.
pub fn textOf(element: *runtime.Instance, href: []const u8) !?*const URLText {
    const kept = (try keptOf(element, href)) orelse return null;
    if (kept.text == null) kept.text = try .of(kept.allocator, &kept.record);
    return &kept.text.?;
}

fn keptOf(element: *runtime.Instance, href: []const u8) error{OutOfMemory}!?*Kept {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse element;
    const base = document_internals.documentBaseURL(document) orelse "";
    const encoding = document_internals.getEncoding(document) orelse "";
    const access = rare_data.access(element);
    if (access) |a| {
        if (rare_data.get(a.holder.*, .hyperlink_url)) |kept| {
            if (kept.matches(href, base, encoding)) return kept;
        }
    }
    const allocator = element.ctx.allocator;
    // 3. Let url be the result of encoding-parsing a URL given this
    //    element's href content attribute's value, relative to this
    //    element's node document.
    var record = (try encoding_parse.encodingParse(allocator, element, href)) orelse {
        forget(element);
        return null;
    };
    // The blob URL entry is the origin's alone, which "set the url" captured
    // (dom.hyperlink_url_origin): a kept record holds no Blob.
    if (record.blob_url_entry) |entry| {
        entry.release();
        record.blob_url_entry = null;
    }
    const holder = (access orelse {
        // No rare block to keep it in (not an element): parsed, not kept.
        record.deinit();
        return error.OutOfMemory;
    }).holder;
    const kept = allocator.create(Kept) catch {
        record.deinit();
        return error.OutOfMemory;
    };
    const key = allocator.alloc(u8, href.len + base.len + encoding.len) catch {
        allocator.destroy(kept);
        record.deinit();
        return error.OutOfMemory;
    };
    @memcpy(key[0..href.len], href);
    @memcpy(key[href.len..][0..base.len], base);
    @memcpy(key[href.len + base.len ..], encoding);
    kept.* = .{ .allocator = allocator, .record = record, .key = key, .href_len = href.len, .base_len = base.len };
    // 4. If url is not failure, then set this element's url to url.
    if (rare_data.get(holder.*, .hyperlink_url)) |old| {
        rare_data.clear(holder, .hyperlink_url);
        old.destroy();
    }
    rare_data.put(rare_data.contextOf(element), holder, .hyperlink_url, kept) catch {
        kept.destroy();
        return error.OutOfMemory;
    };
    return kept;
}

/// "Set the url" step 1, for what is kept here: the element's url is null
/// until a getter parses its new href (the href changed, or went).
pub fn forget(element: *runtime.Instance) void {
    const access = rare_data.access(element) orelse return;
    const kept = rare_data.get(access.holder.*, .hyperlink_url) orelse return;
    rare_data.clear(access.holder, .hyperlink_url);
    kept.destroy();
}

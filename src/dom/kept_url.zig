//! A URL that many objects of one document have in common: the document's base URL, as each of its style sheets has it from when it was made
//! (CSSOM 6.2.1's "location", CSS Values 4's "style sheet base URL"; GitHub #1014).
//!
//! A page whose components have a sheet each, as a `<style>` or as a `new CSSStyleSheet()`, has hundreds of sheets with one base URL, and each
//! copied it. Here the document keeps the copy it gave last (dom.document_internals `keptBaseURL`), and the next sheet counts it. A document
//! whose base URL changed gives another from then on; the sheets that are there keep theirs, and so does one that outlives its document.
//!
//! Blink's sheets have the document's KURL, whose string is counted (CSSStyleSheet::base_url_, wtf::String); Gecko's and WebKit's are counted
//! objects of their own (URLExtraData; WTF::URL over a StringImpl).
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const KeptUrl = struct {
    allocator: Allocator,
    refs: usize = 1,
    /// A block of its own: a page's bytes are in none that has pointers in it.
    text: []const u8,

    /// A copy of `url`, whose one reference is the caller's.
    pub fn create(allocator: Allocator, url: []const u8) Allocator.Error!*KeptUrl {
        const self = try allocator.create(KeptUrl);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .text = try allocator.dupe(u8, url) };
        return self;
    }

    pub fn ref(self: *KeptUrl) *KeptUrl {
        self.refs += 1;
        return self;
    }

    pub fn unref(self: *KeptUrl) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        self.allocator.free(self.text);
        self.allocator.destroy(self);
    }

    /// Whether `text` is this one's text itself, and no other one like it.
    pub fn has(self: *const KeptUrl, text: []const u8) bool {
        return self.text.ptr == text.ptr and self.text.len == text.len;
    }
};

// Tests: tests/html/node650_sheet_url_test.zig.

//! The fast HTML fragment parser (lane parse1, GitHub #651, [rulings parse1-2] R1 and
//! [parse1-8]): for markup that is simple, a single pass over the input that VALIDATES it
//! into a flat list of nodes, so that the caller builds DOM nodes straight from the list -
//! no tokenizer state machine, no tree builder, no intermediate tree. Anything this parser
//! does not take, it rejects whole, before any node exists, and the caller runs the full
//! HTML fragment parsing algorithm instead: the tree this builds is always the one the full
//! parser builds (tests/html/parse1_fast_fragment_test.zig compares them over html5lib's
//! fragment cases and a seeded fuzzer).
//!
//! The engines:
//! - Blink's html_document_parser_fastpath.cc (and WebKit's port, HTMLDocumentParserFastPath
//!   .cpp) parse in ONE pass, building nodes as they go, and discard the fragment on a bail;
//!   they keep to 17 tags so that a discarded node did nothing observable (no img).
//! - Gecko's nsHtml5FragmentFastPath.cpp (Nightly; read, not copied - MPL) validates the whole
//!   input into a token array first (Tokenize) and creates nodes only after (Build), so a
//!   rejected input made nothing; it takes about 85 tags with content models instead of the
//!   tree builder's fix-ups.
//! Crane takes Gecko's two passes ([ruling parse1-2] R1): no partial work to undo, and a
//! rejection costs only the scan.
//!
//! What it takes - every rule keeps the tree builder's "in body" insertion mode from doing
//! anything but insert and pop (HTML 13.2.6.4.7):
//! - Element names from `supported` only, in the HTML namespace; no custom element (a hyphen
//!   ends the name and rejects it), no `is` or `customelementregistry` attribute.
//! - Content models instead of implied end tags: a phrasing element (and p, h1-h6) holds only
//!   text and phrasing elements, so no start tag ever has to "close a p element" or pop a
//!   heading; ul and ol hold only li and text, dl only dt, dd and text, so li, dt and dd never
//!   close an open one; no `a` inside an open `a` (the adoption agency's "a" start tag step).
//! - Every end tag names the current node (no implied end tags, no adoption agency: a
//!   formatting element is always on the stack while it is in the list of active formatting
//!   elements, so nothing is ever reconstructed), and the input ends with nothing open.
//! - Void elements (br, hr, wbr) take no end tag; "/>" only on a void element.
//! - Text with no NUL and no CR (newline normalization), character references only
//!   `&amp; &lt; &gt; &quot; &apos; &nbsp;` and numeric ones whose code point the tokenizer
//!   keeps as it is, each ending in ";"; an "&" followed by neither an alphanumeric nor "#" is
//!   itself (13.2.5.72 "anything else").
//! - Attributes: names of ASCII alphanumerics, "-", "_", ":" and "." (ASCII-lowercased, as the
//!   tag name state does), no duplicate, at most `max_attributes`; values quoted (no NUL, no
//!   CR) or unquoted from alphanumerics, "-", "_" and ".", whitespace between attributes.
//! - No comment, DOCTYPE, CDATA, processing instruction or "</" of anything but an open tag;
//!   at most `max_depth` open elements (the tree builder's bound is 512).
//! The caller allows it only for a context element whose insertion mode resets to "in body"
//! and whose tokenizer state is the data state (`allowedContext`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const tag_name_intern = @import("tag_name_intern.zig");
const TagId = tag_name_intern.TagId;

pub const max_depth = 128;
pub const max_attributes = 16;

pub const Node = struct {
    kind: enum(u8) { element, text },
    name: []const u8 = "",
    tag: TagId = tag_name_intern.unknown_tag,
    first_attribute: u32 = 0,
    attribute_count: u16 = 0,
    text: []const u8 = "",
    parent: u32,

    pub const top_level = std.math.maxInt(u32);
};

pub const Attribute = struct { name: []const u8, value: []const u8 };

/// TODO(parse1): the stub of the red commit - it takes nothing yet.
pub const supported_names = [_][]const u8{};

pub fn allowedContext(tag: TagId) bool {
    _ = tag;
    return false;
}

pub const Parser = struct {
    allocator: Allocator,
    nodes: std.ArrayListUnmanaged(Node) = .empty,
    attributes: std.ArrayListUnmanaged(Attribute) = .empty,

    pub fn init(allocator: Allocator) Parser {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Parser) void {
        self.nodes.deinit(self.allocator);
        self.attributes.deinit(self.allocator);
    }

    pub fn parse(self: *Parser, input: []const u8) Allocator.Error!bool {
        _ = self;
        _ = input;
        return false;
    }
};

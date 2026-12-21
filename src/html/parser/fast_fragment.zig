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
//! - Tables ([ruling parse2-14]): a table holds tbody, thead, tfoot and tr - a tr directly in
//!   it gets an implied tbody first ("in table", a "tr" start tag) - a section holds tr, a row
//!   holds td and th, and a cell holds flow content (a table too). Text directly in a table,
//!   a section or a row is whitespace only ("in table text" inserts it there; anything else
//!   is foster-parented). "</table>" closes an open section ("in table body"), so an implied
//!   tbody needs no end tag; every other end tag - "</td>", "</tr>" - names the current
//!   node. No caption, colgroup or col, no cell directly in a table, and no other element in
//!   a table, a section or a row (those are the "in table" fix-ups).
//! - Void elements (br, hr, wbr) take no end tag; "/>" only on a void element.
//! - Text with no NUL and no CR (newline normalization), character references each ending
//!   in ";": a named one whose name with its ";" is in the table - the longest match the
//!   tokenizer could make there (no name runs past a ";") - and numeric ones whose code point
//!   the tokenizer keeps as it is; an "&" followed by neither an alphanumeric nor "#" is
//!   itself (13.2.5.72 "anything else"). A reference with no ";" - the legacy names, whose
//!   match depends on what follows - rejects, and so does one that decodes longer than it is
//!   written ("&nGt;").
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
const entities = @import("html_entities");

/// The longest named character reference with its ";" ("&CounterClockwiseContourIntegral;").
const longest_reference_name = blk: {
    @setEvalBranchQuota(100_000);
    var longest: usize = 0;
    for (entities.entities) |entity| longest = @max(longest, entity.name.len);
    break :blk longest;
};

const TagId = tag_name_intern.TagId;

pub const max_depth = 128;

/// The bytes of scratch a caller lends the parser for a small fragment's lists (lane parse2,
/// GitHub #651 B2): dom_parser.fastFragment gives the parser a std.heap.BufferFirstAllocator
/// over this many bytes of its own stack, so that an insertAdjacentHTML-sized fragment - a
/// few nodes and attributes - validates with no allocation (the three lists were 6.9 k of
/// the 66 k an insertAdjacentHTML of one paragraph cost). Larger input falls back to the
/// caller's allocator.
pub const scratch_bytes = 4096;

const a_tag = tag_name_intern.knownTagId("a");
const li_tag = tag_name_intern.knownTagId("li");
const dt_tag = tag_name_intern.knownTagId("dt");
const dd_tag = tag_name_intern.knownTagId("dd");
const body_tag = tag_name_intern.knownTagId("body");
const table_tag = tag_name_intern.knownTagId("table");
const tbody_tag = tag_name_intern.knownTagId("tbody");
const thead_tag = tag_name_intern.knownTagId("thead");
const tfoot_tag = tag_name_intern.knownTagId("tfoot");
const tr_tag = tag_name_intern.knownTagId("tr");
const td_tag = tag_name_intern.knownTagId("td");
const th_tag = tag_name_intern.knownTagId("th");

/// A table, a section or a row: its text is whitespace only, its children table parts.
fn isTableModel(model: Model) bool {
    return model == .table or model == .section or model == .row;
}
pub const max_attributes = 16;

/// A node of the validated fragment, in tree order: its parent is the node at `parent`
/// (`top_level` for a child of the fragment).
pub const Node = struct {
    kind: enum(u8) { element, text },
    /// An element's local name (lower case) and its id.
    name: []const u8 = "",
    tag: TagId = tag_name_intern.unknown_tag,
    /// An element's attributes: `attributes[first_attribute..][0..attribute_count]`.
    first_attribute: u32 = 0,
    attribute_count: u16 = 0,
    /// A text node's data, its character references decoded.
    text: []const u8 = "",
    parent: u32,

    pub const top_level = std.math.maxInt(u32);
};

pub const Attribute = struct { name: []const u8, value: []const u8 };

const Model = enum { flow, phrasing, list_items, dl_items, table, section, row };
const Spec = struct { is_void: bool = false, phrasing: bool = false, model: Model = .flow };

/// The element names the fast path takes, with what they hold.
const supported = blk: {
    const flow_items = [_][]const u8{ "address", "article", "aside", "blockquote", "div", "figcaption", "figure", "footer", "header", "hgroup", "main", "nav", "section", "li", "dd", "dt" };
    const phrasing_holding_flow = [_][]const u8{ "p", "h1", "h2", "h3", "h4", "h5", "h6" };
    const phrasing_items = [_][]const u8{ "a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "dfn", "em", "i", "kbd", "mark", "q", "s", "samp", "small", "span", "strong", "sub", "sup", "time", "u", "var" };
    var entries: [64]struct { name: []const u8, spec: Spec } = undefined;
    var n: usize = 0;
    for (flow_items) |name| {
        entries[n] = .{ .name = name, .spec = .{} };
        n += 1;
    }
    for (phrasing_holding_flow) |name| {
        entries[n] = .{ .name = name, .spec = .{ .model = .phrasing } };
        n += 1;
    }
    for (phrasing_items) |name| {
        entries[n] = .{ .name = name, .spec = .{ .phrasing = true, .model = .phrasing } };
        n += 1;
    }
    entries[n] = .{ .name = "ul", .spec = .{ .model = .list_items } };
    entries[n + 1] = .{ .name = "ol", .spec = .{ .model = .list_items } };
    entries[n + 2] = .{ .name = "dl", .spec = .{ .model = .dl_items } };
    entries[n + 3] = .{ .name = "br", .spec = .{ .is_void = true, .phrasing = true } };
    entries[n + 4] = .{ .name = "wbr", .spec = .{ .is_void = true, .phrasing = true } };
    entries[n + 5] = .{ .name = "hr", .spec = .{ .is_void = true } };
    n += 6;
    // Tables ([ruling parse2-14]): what each part holds is its model; td and th hold flow.
    entries[n] = .{ .name = "table", .spec = .{ .model = .table } };
    entries[n + 1] = .{ .name = "tbody", .spec = .{ .model = .section } };
    entries[n + 2] = .{ .name = "thead", .spec = .{ .model = .section } };
    entries[n + 3] = .{ .name = "tfoot", .spec = .{ .model = .section } };
    entries[n + 4] = .{ .name = "tr", .spec = .{ .model = .row } };
    entries[n + 5] = .{ .name = "td", .spec = .{} };
    entries[n + 6] = .{ .name = "th", .spec = .{} };
    n += 7;
    const final = entries[0..n].*;
    break :blk final;
};

/// The names of every element kind the fast path makes (for the audit test: each must be in
/// dom.mutation.fast_parser_audited_kinds).
pub const supported_names = blk: {
    var names: [supported.len][]const u8 = undefined;
    for (supported, 0..) |entry, i| names[i] = entry.name;
    const final = names;
    break :blk final;
};

fn specOf(tag: TagId) ?Spec {
    inline for (supported) |entry| {
        if (tag == comptime tag_name_intern.knownTagId(entry.name)) return entry.spec;
    }
    return null;
}

/// Whether a fragment parse with an HTML context element of this tag may take the fast path:
/// a supported, non-void element (its insertion mode resets to "in body" and its tokenizer
/// starts in the data state), or body.
pub fn allowedContext(tag: TagId) bool {
    if (tag == body_tag) return true;
    // A table part's insertion mode is one of the "in table" ones, a cell's "in cell".
    if (tag == table_tag or tag == tbody_tag or tag == thead_tag or tag == tfoot_tag or tag == tr_tag or tag == td_tag or tag == th_tag) return false;
    const spec = specOf(tag) orelse return false;
    return !spec.is_void;
}

/// The parser's lists, reused from one parse to the next.
pub const Parser = struct {
    allocator: Allocator,
    nodes: std.ArrayListUnmanaged(Node) = .empty,
    attributes: std.ArrayListUnmanaged(Attribute) = .empty,
    /// Decoded text and lower-cased names: never longer than the input, so reserved once and
    /// never moved while the slices into it are alive.
    bytes: std.ArrayListUnmanaged(u8) = .empty,

    pub fn init(allocator: Allocator) Parser {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Parser) void {
        self.nodes.deinit(self.allocator);
        self.attributes.deinit(self.allocator);
        self.bytes.deinit(self.allocator);
    }

    /// Validate `input` into `nodes` and `attributes`: true when the fast path takes it,
    /// false when the full parser must (nothing is to be built then).
    pub fn parse(self: *Parser, input: []const u8) Allocator.Error!bool {
        self.nodes.clearRetainingCapacity();
        self.attributes.clearRetainingCapacity();
        self.bytes.clearRetainingCapacity();
        try self.bytes.ensureTotalCapacity(self.allocator, input.len);
        // The lists sized once for a small input - one allocation each from the caller's
        // scratch (scratch_bytes) instead of a growth step every few nodes; a large input
        // grows them as it goes.
        try self.nodes.ensureTotalCapacity(self.allocator, @min(input.len / 8 + 4, 512));
        try self.attributes.ensureTotalCapacity(self.allocator, @min(input.len / 16 + 2, 256));
        var stack: [max_depth]struct { node: u32, tag: TagId, spec: Spec } = undefined;
        var depth: usize = 0;
        var open_a: usize = 0;
        var at: usize = 0;
        var text_start: ?usize = null; // an open text node's start in `bytes`
        while (at < input.len) {
            const c = input[at];
            if (c == '<') {
                if (text_start) |start| {
                    try self.endText(start, if (depth == 0) Node.top_level else stack[depth - 1].node);
                    text_start = null;
                }
                if (at + 1 >= input.len) return false;
                if (input[at + 1] == '/') {
                    // An end tag: it must name the current node, and hold nothing else.
                    const name_end = nameEnd(input, at + 2) orelse return false;
                    var end = name_end;
                    while (end < input.len and isWhitespace(input[end])) end += 1;
                    if (end >= input.len or input[end] != '>') return false;
                    if (depth == 0) return false;
                    // The name compared with the current node's, ASCII case-insensitively (the
                    // tag name state lowercases), with no lookup: it must be that name.
                    const raw = input[at + 2 .. name_end];
                    // "In table body", a "table" end tag: the open section (an implied tbody
                    // included) is popped first.
                    if (stack[depth - 1].spec.model == .section and std.ascii.eqlIgnoreCase(raw, "table")) depth -= 1;
                    if (depth == 0) return false;
                    const tag = stack[depth - 1].tag;
                    if (!std.ascii.eqlIgnoreCase(raw, tag_name_intern.tree_tag_names[tag])) return false;
                    if (tag == a_tag) open_a -= 1;
                    depth -= 1;
                    at = end + 1;
                    continue;
                }
                // A start tag.
                const name_end = nameEnd(input, at + 1) orelse return false;
                const tag = self.lookup(input[at + 1 .. name_end]) orelse return false;
                const spec = specOf(tag) orelse return false;
                var parent_spec: Spec = if (depth == 0) .{} else stack[depth - 1].spec;
                // "In table", a "tr" start tag: insert an implied tbody, then the row in it.
                if (parent_spec.model == .table and tag == tr_tag) {
                    if (depth == max_depth) return false;
                    const implied: u32 = @intCast(self.nodes.items.len);
                    try self.nodes.append(self.allocator, .{
                        .kind = .element,
                        .name = tag_name_intern.tree_tag_names[tbody_tag],
                        .tag = tbody_tag,
                        .first_attribute = @intCast(self.attributes.items.len),
                        .attribute_count = 0,
                        .parent = stack[depth - 1].node,
                    });
                    const section_spec = specOf(tbody_tag).?;
                    stack[depth] = .{ .node = implied, .tag = tbody_tag, .spec = section_spec };
                    depth += 1;
                    parent_spec = section_spec;
                }
                switch (parent_spec.model) {
                    .flow => {},
                    .phrasing => if (!spec.phrasing) return false,
                    .list_items => if (tag != li_tag) return false,
                    .dl_items => if (tag != dt_tag and tag != dd_tag) return false,
                    .table => if (tag != tbody_tag and tag != thead_tag and tag != tfoot_tag) return false,
                    .section => if (tag != tr_tag) return false,
                    .row => if (tag != td_tag and tag != th_tag) return false,
                }
                // Table parts only in their places: never in flow content (a cell's included).
                if (!isTableModel(parent_spec.model) and spec.model != .table and (isTableModel(spec.model) or tag == td_tag or tag == th_tag)) return false;
                // li, dt and dd only directly in their list: never inside an open one.
                if (parent_spec.model != .list_items and tag == li_tag) return false;
                if (parent_spec.model != .dl_items and (tag == dt_tag or tag == dd_tag)) return false;
                const is_a = tag == a_tag;
                if (is_a and open_a != 0) return false;
                const index: u32 = @intCast(self.nodes.items.len);
                const first_attribute: u32 = @intCast(self.attributes.items.len);
                at = name_end;
                // Attributes, then ">" or "/>".
                while (true) {
                    const before = at;
                    while (at < input.len and isWhitespace(input[at])) at += 1;
                    if (at >= input.len) return false;
                    if (input[at] == '>') {
                        at += 1;
                        break;
                    }
                    if (input[at] == '/') {
                        if (!spec.is_void or at + 1 >= input.len or input[at + 1] != '>') return false;
                        at += 2;
                        break;
                    }
                    // Whitespace before every attribute.
                    if (at == before) return false;
                    at = try self.attribute(input, at, first_attribute) orelse return false;
                }
                const count = self.attributes.items.len - first_attribute;
                try self.nodes.append(self.allocator, .{
                    .kind = .element,
                    .name = tag_name_intern.tree_tag_names[tag],
                    .tag = tag,
                    .first_attribute = first_attribute,
                    .attribute_count = @intCast(count),
                    .parent = if (depth == 0) Node.top_level else stack[depth - 1].node,
                });
                if (!spec.is_void) {
                    if (depth == max_depth) return false;
                    stack[depth] = .{ .node = index, .tag = tag, .spec = spec };
                    depth += 1;
                    if (is_a) open_a += 1;
                }
                continue;
            }
            if (c == 0 or c == '\r') return false;
            // Text in a table, a section or a row: whitespace only ("in table text"; any other
            // character - a reference included - is foster-parented).
            if (depth != 0 and isTableModel(stack[depth - 1].spec.model) and !isWhitespace(c)) return false;
            // Text: a phrasing or list model takes it as a flow one does (list items admit
            // text: "in body" inserts it).
            if (text_start == null) text_start = self.bytes.items.len;
            if (c == '&') {
                at = self.characterReference(input, at) orelse return false;
                continue;
            }
            // A run of plain text, copied whole: up to the next byte the loop must read
            // ("<", "&", NUL, CR). Whitespace in a table is checked a byte at a time above.
            const run_end = if (depth != 0 and isTableModel(stack[depth - 1].spec.model)) at + 1 else plainTextEnd(input, at + 1);
            self.bytes.appendSliceAssumeCapacity(input[at..run_end]);
            at = run_end;
        }
        if (text_start) |start| try self.endText(start, if (depth == 0) Node.top_level else stack[depth - 1].node);
        return depth == 0;
    }

    fn endText(self: *Parser, start: usize, parent: u32) Allocator.Error!void {
        try self.nodes.append(self.allocator, .{ .kind = .text, .text = self.bytes.items[start..], .parent = parent });
    }

    /// A tag name's id, ASCII-lowercased first (13.2.5.8).
    fn lookup(self: *Parser, raw: []const u8) ?TagId {
        var lower: [16]u8 = undefined;
        if (raw.len > lower.len) return null;
        for (raw, 0..) |c, i| lower[i] = std.ascii.toLower(c);
        _ = self;
        const tag = tag_name_intern.tagId(lower[0..raw.len]);
        return if (tag == tag_name_intern.unknown_tag) null else tag;
    }

    /// One attribute at `at`: its end, or null to reject.
    fn attribute(self: *Parser, input: []const u8, start: usize, first_attribute: u32) Allocator.Error!?usize {
        var at = start;
        while (at < input.len and isNameByte(input[at])) at += 1;
        if (at == start) return null;
        const raw = input[start..at];
        const name = self.lowered(raw);
        if (std.mem.eql(u8, name, "is") or std.mem.eql(u8, name, "customelementregistry")) return null;
        for (self.attributes.items[first_attribute..]) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return null;
        }
        if (self.attributes.items.len - first_attribute >= max_attributes) return null;
        var value: []const u8 = "";
        if (at < input.len and input[at] == '=') {
            at += 1;
            if (at >= input.len) return null;
            const quote = input[at];
            if (quote == '"' or quote == '\'') {
                at += 1;
                const value_start = self.bytes.items.len;
                const raw_start = at;
                var decoded = false;
                while (true) {
                    // The value's plain bytes up to the next one to read, sixteen a step.
                    const run_end = quotedValueEnd(input, at, quote);
                    if (decoded) self.bytes.appendSliceAssumeCapacity(input[at..run_end]);
                    at = run_end;
                    if (at >= input.len) return null;
                    const c = input[at];
                    if (c == quote) break;
                    if (c == 0 or c == '\r') return null;
                    // "&".
                    if (!decoded) {
                        self.bytes.appendSliceAssumeCapacity(input[raw_start..at]);
                        decoded = true;
                    }
                    at = self.characterReference(input, at) orelse return null;
                }
                value = if (decoded) self.bytes.items[value_start..] else input[raw_start..at];
                at += 1;
                // Whitespace, ">" or "/" after a quoted value (missing-whitespace is rejected).
                if (at >= input.len or !(isWhitespace(input[at]) or input[at] == '>' or input[at] == '/')) return null;
            } else {
                const value_start = at;
                while (at < input.len and (std.ascii.isAlphanumeric(input[at]) or input[at] == '-' or input[at] == '_' or input[at] == '.')) at += 1;
                if (at == value_start) return null;
                if (at >= input.len or !(isWhitespace(input[at]) or input[at] == '>')) return null;
                value = input[value_start..at];
            }
        } else if (at < input.len and !(isWhitespace(input[at]) or input[at] == '>' or input[at] == '/')) {
            return null;
        }
        try self.attributes.append(self.allocator, .{ .name = name, .value = value });
        return at;
    }

    /// `raw` ASCII-lowercased: itself when it has no upper-case letter, else a copy in `bytes`.
    fn lowered(self: *Parser, raw: []const u8) []const u8 {
        for (raw) |c| {
            if (c >= 'A' and c <= 'Z') break;
        } else return raw;
        const start = self.bytes.items.len;
        for (raw) |c| self.bytes.appendAssumeCapacity(std.ascii.toLower(c));
        return self.bytes.items[start..];
    }

    /// The character reference at `at` ("&"), its code point appended to `bytes`: the index
    /// after it, or null for one the fast path does not take.
    fn characterReference(self: *Parser, input: []const u8, at: usize) ?usize {
        const next = at + 1;
        // "&" followed by neither an alphanumeric nor "#": itself.
        if (next >= input.len or !(std.ascii.isAlphanumeric(input[next]) or input[next] == '#')) {
            self.bytes.appendAssumeCapacity('&');
            return next;
        }
        // The ";" within the longest name's reach, never a scan to the input's end.
        const window = input[next..@min(input.len, next + longest_reference_name)];
        const semicolon = next + (std.mem.indexOfScalar(u8, window, ';') orelse return null);
        const body = input[next..semicolon];
        if (body.len == 0) return null;
        var code_point: u21 = undefined;
        if (body[0] != '#') {
            // A named reference: exactly "name;" in the table (13.2.5.73 consumes the longest
            // match, and no name runs past a ";").
            const found = entities.lookup(input[next .. semicolon + 1]);
            const entity = found.entity orelse return null;
            if (found.consumed != body.len + 1 or !std.mem.eql(u8, entity.name, input[next .. semicolon + 1])) return null;
            // `bytes` holds the decoded text within the input's length (parse reserves exactly
            // that, and nodes point into it): the few references that decode longer than
            // "&name;" ("&nGt;", two three-byte code points) reject.
            var length: usize = 0;
            for (entity.codepoints) |cp| length += std.unicode.utf8CodepointSequenceLength(cp) catch return null;
            if (length > semicolon + 1 - at) return null;
            for (entity.codepoints) |cp| {
                var buffer: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &buffer) catch return null;
                self.bytes.appendSliceAssumeCapacity(buffer[0..len]);
            }
            return semicolon + 1;
        }
        if (body.len > 10) return null;
        if (body[0] == '#') {
            const hex = body.len > 1 and (body[1] == 'x' or body[1] == 'X');
            const digits = if (hex) body[2..] else body[1..];
            if (digits.len == 0 or digits.len > 6) return null;
            const value = std.fmt.parseInt(u32, digits, if (hex) 16 else 10) catch return null;
            // Only a code point the numeric character reference end state keeps as it is.
            const keeps = value == 0x09 or value == 0x0A or (value >= 0x20 and value <= 0x7E) or
                (value >= 0xA0 and value <= 0xD7FF) or (value >= 0xE000 and value <= 0xFDCF) or
                (value >= 0xFDF0 and value <= 0x10FFFF and (value & 0xFFFE) != 0xFFFE);
            if (!keeps) return null;
            code_point = @intCast(value);
        } else return null;
        var buffer: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(code_point, &buffer) catch return null;
        self.bytes.appendSliceAssumeCapacity(buffer[0..len]);
        return semicolon + 1;
    }
};

/// The end of a tag name starting at `start`: [A-Za-z][A-Za-z0-9]*, followed by whitespace,
/// "/" or ">" (anything else - a hyphen, a quote - rejects).
fn nameEnd(input: []const u8, start: usize) ?usize {
    if (start >= input.len or !std.ascii.isAlphabetic(input[start])) return null;
    var at = start + 1;
    while (at < input.len and std.ascii.isAlphanumeric(input[at])) at += 1;
    if (at >= input.len) return null;
    const c = input[at];
    if (!(isWhitespace(c) or c == '/' or c == '>')) return null;
    return at;
}

/// The first index at or after `start` whose byte ends a run of plain text: "<", "&", NUL or
/// CR (or the input's end), sixteen bytes a step.
fn plainTextEnd(input: []const u8, start: usize) usize {
    const V = @Vector(16, u8);
    var at = start;
    while (at + 16 <= input.len) : (at += 16) {
        const block: V = input[at..][0..16].*;
        const stops = (block == @as(V, @splat('<'))) | (block == @as(V, @splat('&'))) |
            (block == @as(V, @splat(0))) | (block == @as(V, @splat('\r')));
        const mask: u16 = @bitCast(stops);
        if (mask != 0) return at + @ctz(mask);
    }
    while (at < input.len) : (at += 1) switch (input[at]) {
        '<', '&', 0, '\r' => return at,
        else => {},
    };
    return at;
}

/// The first index at or after `start` whose byte ends a quoted value's plain run: the quote,
/// "&", NUL or CR (or the input's end), sixteen bytes a step.
fn quotedValueEnd(input: []const u8, start: usize, quote: u8) usize {
    const V = @Vector(16, u8);
    var at = start;
    while (at + 16 <= input.len) : (at += 16) {
        const block: V = input[at..][0..16].*;
        const stops = (block == @as(V, @splat(quote))) | (block == @as(V, @splat('&'))) |
            (block == @as(V, @splat(0))) | (block == @as(V, @splat('\r')));
        const mask: u16 = @bitCast(stops);
        if (mask != 0) return at + @ctz(mask);
    }
    while (at < input.len) : (at += 1) {
        const c = input[at];
        if (c == quote or c == '&' or c == 0 or c == '\r') return at;
    }
    return at;
}

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == 0x0C;
}

fn isNameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':' or c == '.';
}

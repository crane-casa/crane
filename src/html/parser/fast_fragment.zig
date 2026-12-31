//! The fast HTML fragment parser (lane parse1, GitHub #651, [rulings parse1-2] R1 and
//! [parse1-8]): for markup that is simple, a single pass over the input that VALIDATES it
//! into a flat list of nodes, so that the caller builds DOM nodes straight from the list -
//! no tokenizer state machine, no tree builder, no intermediate tree. Anything `parse`
//! does not take, it rejects whole, before any node exists, and the caller runs the full
//! HTML fragment parsing algorithm instead: the tree this builds is always the one the full
//! parser builds (tests/html/parse1_fast_fragment_test.zig compares them over html5lib's
//! fragment cases and a seeded fuzzer).
//!
//! The engines:
//! - Blink's html_document_parser_fastpath.cc (and WebKit's port, HTMLDocumentParserFastPath
//!   .cpp) parse in ONE pass, building nodes as they go, and discard the fragment on a bail;
//!   they keep to a few tags so that a discarded node did nothing observable (no img).
//! - Gecko's nsHtml5FragmentFastPath.cpp (Nightly; read, not copied - MPL) validates the whole
//!   input into a token array first (Tokenize) and creates nodes only after (Build), so a
//!   rejected input made nothing; it takes about 85 tags with content models instead of the
//!   tree builder's fix-ups.
//! Crane takes Gecko's two passes ([ruling parse1-2] R1): no partial work to undo, and a
//! rejection costs only the scan.
//!
//! What it takes - every rule keeps the tree builder's "in body" insertion mode from doing
//! anything but insert and pop (HTML 13.2.6.4.7):
//! - Element names from `supported`, in the HTML namespace, and in a whole fragment a custom element's:
//!   lower-case ASCII letters, digits, "-", "_" and ".", with a hyphen, by which it is
//!   none that the tree builder has a word for - an "any other start tag", which is inserted, and an "any
//!   other end tag". It holds what its parent holds, flow or phrasing content: it is no special element,
//!   so a p element around it is still in button scope. Its caller creates it as the full parser's is
//!   (`Parser.Holds.custom`). In a content run its constructor may run: the tree builder's. No `is` or
//!   `customelementregistry` attribute.
//! - Content models instead of implied end tags: a phrasing element (and p, h1-h6) holds only
//!   text and phrasing elements, so no start tag ever has to "close a p element" or pop a
//!   heading; ul and ol hold only li and text, dl only dt, dd and text, so li, dt and dd never
//!   close an open one - nor do they as a whole fragment's own children, whose parent is the
//!   parser's html element, or as a body's; no `a` inside an open `a` (the adoption agency's "a" start tag step).
//! - Every end tag names the current node (no implied end tags, no adoption agency: a
//!   formatting element is always on the stack while it is in the list of active formatting
//!   elements, so nothing is ever reconstructed). What the input leaves open its end closes:
//!   an end-of-file token pops the stack ("stop parsing") and changes no tree.
//! - Tables ([ruling parse2-14]): a table holds tbody, thead, tfoot and tr - a tr directly in
//!   it gets an implied tbody first ("in table", a "tr" start tag) - a section holds tr, a row
//!   holds td and th, and a cell holds flow content (a table too). Text directly in a table,
//!   a section or a row is whitespace only ("in table text" inserts it there; anything else
//!   is foster-parented). "</table>" closes an open section ("in table body"), so an implied
//!   tbody needs no end tag; every other end tag - "</td>", "</tr>" - names the current
//!   node. No caption, colgroup or col, no cell directly in a table, and no other element in
//!   a table, a section or a row (those are the "in table" fix-ups).
//! - Void elements (br, hr, wbr, img, input) take no end tag; "/>" only on a void element.
//! - Controls and images (GitHub #1972). A button holds flow content wherever it stands: it ends button scope, so nothing in it
//!   closes a p element around it, and no button stands inside an open one ("in body", a "button" start tag, closes that). An
//!   input's type may be any but Image, whose insertion steps ask for its picture. "Create an element for the token" step 13
//!   gives none of them a form owner here: the form element pointer of a fragment parse is a form around the context element,
//!   which is in another tree than the parser's own html element. A document's parse has a pointer of its own: a content run takes
//!   them where that is null, and none where a form is open (`Base.controls`). Nor does a run take a Radio Button, which
//!   unchecks the others of its group when it is inserted, and is the last checked one only if each is inserted in its turn.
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
//! The caller allows it only for a context element whose tokenizer state is the data state and
//! whose insertion mode resets to "in body" - most of HTML's names - or to a table's, a section's or a row's own
//! (`contextModel`): then the input's own nodes are in that model, as such an element's children.
//!
//! `Parser.run` (lane parse2 round 3) applies the same rules to a stretch of any input the
//! tree builder is parsing: from a start tag to the first token the rules do not take. That
//! token's rejection costs only itself, so one image in a page does not send the rest of its
//! markup down the token-by-token path (TreeBuilder.takeContentRun, which says where a run may
//! start and what it leaves for the next token).

const std = @import("std");
const dropping = @import("dropping");
const Allocator = std.mem.Allocator;
const tag_name_intern = @import("tag_name_intern.zig");
const entities = @import("html_entities");
const tokenizer = @import("tokenizer.zig");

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
/// GitHub #651 B2): dom_parser gives it this many bytes of its own stack (`Parser.initWith`),
/// so that an insertAdjacentHTML-sized fragment - a few nodes and attributes - validates with
/// no allocation (the three lists were 6.9 k of the 66 k an insertAdjacentHTML of one paragraph
/// cost). A list that needs more takes the parser's allocator.
pub const scratch_bytes = 4096;

const a_tag = tag_name_intern.knownTagId("a");
const button_tag = tag_name_intern.knownTagId("button");
const input_tag = tag_name_intern.knownTagId("input");
const table_tag = tag_name_intern.knownTagId("table");
const tbody_tag = tag_name_intern.knownTagId("tbody");
const thead_tag = tag_name_intern.knownTagId("thead");
const tfoot_tag = tag_name_intern.knownTagId("tfoot");
const tr_tag = tag_name_intern.knownTagId("tr");

/// A table, a section or a row: its text is whitespace only, its children table parts.
fn isTableModel(model: Model) bool {
    return model == .table or model == .section or model == .row;
}
pub const max_attributes = @import("dom").element_attributes.max_scanned;

/// A node of the validated fragment, in tree order: its parent is the node at `parent`
/// (`top_level` for a child of the fragment).
pub const Node = struct {
    /// The node made of it, once there is one: who builds the fragment writes it, for its children.
    base: *@import("dom").NodeBase = undefined,
    kind: enum(u8) { element, text },
    /// An element's name.
    tag: TagId = tag_name_intern.unknown_tag,
    /// An element's attributes: `attributes[first_attribute..][0..attribute_count]`.
    first_attribute: u32 = 0,
    attribute_count: u16 = 0,
    /// A custom element's (`tag` is unknown_tag): how long its name is, which ends where `text` begins.
    custom_name_len: u8 = 0,
    /// A text node's data, its character references decoded; an element's attributes as the input has them, from its name's
    /// end to the last one's.
    text: []const u8 = "",
    parent: u32,

    pub const top_level = std.math.maxInt(u32);

    /// An element's local name (lower case).
    pub fn name(self: *const Node) []const u8 {
        if (self.tag == tag_name_intern.unknown_tag) return (self.text.ptr - self.custom_name_len)[0..self.custom_name_len];
        return tag_name_intern.tree_tag_names[self.tag];
    }
};

pub const Attribute = @import("dom").element_attributes.ScannedAttribute;

pub const Model = enum { flow, phrasing, list_items, dl_items, table, section, row };
pub const Spec = struct {
    is_void: bool = false,
    phrasing: bool = false,
    model: Model = .flow,
    /// A formatting element (13.2.4.2): its start tag goes onto the list of active formatting
    /// elements.
    formatting: bool = false,
    /// "In body", its start tag: "Set the frameset-ok flag to "not ok"".
    frameset_not_ok: bool = false,
    /// A form-associated element that is no custom element (HTML 4.10.2: button, input and img of those here), which "create an
    /// element for the token" may give the form of the form element pointer: a content run ends before it where there is one.
    form_associated: bool = false,
    /// The models that take it as a child.
    parents: std.EnumSet(Model) = .empty,
};

/// The models an element of this name and spec goes straight into. A phrasing element goes
/// into flow and phrasing content, any other into flow content; li, dt and dd only into their
/// lists, so that none ever closes an open one; a table's parts only into their places.
fn parentsOf(name: []const u8, spec: Spec) std.EnumSet(Model) {
    const places = [_]struct { []const u8, Model }{
        .{ "li", .list_items }, .{ "dt", .dl_items }, .{ "dd", .dl_items },
        .{ "tbody", .table },   .{ "thead", .table }, .{ "tfoot", .table },
        .{ "tr", .section },    .{ "td", .row },      .{ "th", .row },
    };
    for (places) |place| if (std.mem.eql(u8, name, place[0])) return .initOne(place[1]);
    return if (spec.phrasing) .initMany(&.{ .flow, .phrasing }) else .initOne(.flow);
}

/// The element names the fast path takes, with what they hold.
const supported = blk: {
    @setEvalBranchQuota(50_000);
    const flow_items = [_][]const u8{ "address", "article", "aside", "blockquote", "div", "figcaption", "figure", "footer", "header", "hgroup", "main", "nav", "section", "li", "dd", "dt" };
    const phrasing_holding_flow = [_][]const u8{ "p", "h1", "h2", "h3", "h4", "h5", "h6" };
    const phrasing_items = [_][]const u8{ "a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "dfn", "em", "i", "kbd", "mark", "q", "s", "samp", "small", "span", "strong", "sub", "sup", "time", "u", "var" };
    var entries: [80]struct { name: []const u8, spec: Spec } = undefined;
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
    // Controls and images (GitHub #1972). A label is an "any other start tag".
    entries[n] = .{ .name = "label", .spec = .{ .phrasing = true, .model = .phrasing } };
    entries[n + 1] = .{ .name = "button", .spec = .{ .phrasing = true, .form_associated = true } };
    entries[n + 2] = .{ .name = "input", .spec = .{ .is_void = true, .phrasing = true, .form_associated = true } };
    entries[n + 3] = .{ .name = "img", .spec = .{ .is_void = true, .phrasing = true, .form_associated = true } };
    n += 4;
    // Tables ([ruling parse2-14]): what each part holds is its model; td and th hold flow.
    entries[n] = .{ .name = "table", .spec = .{ .model = .table } };
    entries[n + 1] = .{ .name = "tbody", .spec = .{ .model = .section } };
    entries[n + 2] = .{ .name = "thead", .spec = .{ .model = .section } };
    entries[n + 3] = .{ .name = "tfoot", .spec = .{ .model = .section } };
    entries[n + 4] = .{ .name = "tr", .spec = .{ .model = .row } };
    entries[n + 5] = .{ .name = "td", .spec = .{} };
    entries[n + 6] = .{ .name = "th", .spec = .{} };
    n += 7;
    for (entries[0..n]) |*entry| {
        for ([_][]const u8{ "a", "b", "code", "em", "i", "s", "small", "strong", "u" }) |name| {
            if (std.mem.eql(u8, entry.name, name)) entry.spec.formatting = true;
        }
        // (But an input of type Hidden: `scanWith`.)
        for ([_][]const u8{ "li", "dd", "dt", "table", "br", "wbr", "hr", "button", "input", "img" }) |name| {
            if (std.mem.eql(u8, entry.name, name)) entry.spec.frameset_not_ok = true;
        }
    }
    for (entries[0..n]) |*entry| entry.spec.parents = parentsOf(entry.name, entry.spec);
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

const specs = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [tag_name_intern.tree_tag_names.len]?Spec = @splat(null);
    for (supported) |entry| table[tag_name_intern.knownTagId(entry.name)] = entry.spec;
    const final = table;
    break :blk final;
};

/// What an element of this tag holds, for one the fast path takes.
pub fn specOf(tag: TagId) ?Spec {
    return if (tag < specs.len) specs[tag] else null;
}

/// What an element with a custom element's name holds, in a parent that holds `model`: as much. No special element, it closes nothing that is
/// open around it and shields nothing from what is in it.
fn customSpec(model: Model) Spec {
    return .{ .phrasing = true, .model = if (model == .phrasing) .phrasing else .flow, .parents = comptime .initMany(&.{ .flow, .phrasing }) };
}

/// What the children of a fragment parsed for an HTML context element of this tag start in, or null
/// when the fast path does not take the context. In the fragment case "reset the insertion mode
/// appropriately" (HTML 13.2.4.1) takes the context for its last node: a row, a section and a table
/// give their own modes (steps 5, 6 and 9); a cell gives "in cell" only when it is not the last
/// node (step 4), so it ends "in body" (step 15), as body (step 12) and every element that no step names. The stack of open
/// elements holds the parser's html element alone, which is special.
pub fn contextModel(tag: TagId) ?Model {
    if (tag >= tag_name_intern.html_tag_names.len or other_contexts.has(tag)) return null;
    const spec = specOf(tag) orelse return .flow;
    return if (isTableModel(spec.model)) spec.model else .flow;
}

/// The elements of HTML whose own children the fast path does not parse:
/// - those a step of 13.4 or of the reset names: another first state of the tokenizer, another insertion mode, a template's
///   contents;
/// - a select, some of whose start tags close things in it by the context alone ("in body": input, hr), and a picture, whose
///   children's insertion chooses its image;
/// - the void elements, which nobody gives markup.
const other_contexts = tag_name_intern.TagSet(&.{
    "title",    "textarea", "style", "xmp",    "iframe",   "noembed",  "noframes", "script",  "noscript", "plaintext",
    "template", "caption",  "html",  "head",   "frameset", "colgroup", "select",   "picture", "area",     "base",
    "br",       "col",      "embed", "hr",     "img",      "input",    "link",     "meta",    "param",    "source",
    "track",    "wbr",      "frame", "keygen", "basefont", "bgsound",
});

/// Whether a fragment parse with an HTML context element of this tag starts "in body" and may take
/// the fast path.
pub fn allowedContext(tag: TagId) bool {
    return (contextModel(tag) orelse return false) == .flow;
}

/// The nodes after which a content run ends (`Parser.run`), at the first start tag from there:
/// the next run goes on from it. It bounds the lists, and the time between two looks at what
/// may stop the parser.
pub const max_run_nodes = 256;
/// The bytes of decoded text, attribute values and lowered names a content run has room for:
/// a token that needs more ends the run.
const run_bytes = 8 * 1024;

/// Where a content run starts: the current node, and what is left of the list of active
/// formatting elements since its last marker.
pub const Base = struct {
    /// What the current node holds.
    model: Model,
    /// The list has an entry: a formatting element's start tag could be the fourth of its
    /// kind, whose push removes the earliest ("push onto the list of active formatting
    /// elements") - it ends the run.
    formatting: bool = false,
    /// The list has an `a` element: an `a` start tag runs the adoption agency - it ends the
    /// run.
    open_a: bool = false,
    /// The current node is special, and no address, div, p or row itself: a body, or the root of a fragment. "In body", the start tag of
    /// an li, a dt or a dd closes none that is open above such a node (its steps end their look there), so a row is only inserted.
    rows: bool = false,
    /// A control or an image is only inserted here: no form would own it, no button is open that a button's start tag closes, and
    /// no select, whose own an input is not.
    controls: bool = true,
};

/// What `Parser.run` took.
pub const Run = struct {
    /// The first byte of the input it did not take: a token boundary.
    end: usize,
    /// The innermost element still open there, of `nodes` (its parents are the other ones);
    /// `Node.top_level` when none is.
    open: u32 = Node.top_level,
    /// Whether every token taken left the frameset-ok flag as it was.
    frameset_ok: bool = true,
};

/// The parser's lists, reused from one parse to the next.
pub const Parser = struct {
    allocator: Allocator,
    /// The caller's memory a list takes its first room from while there is some (`initWith`): never
    /// given back. A small fragment's lists allocate nothing.
    scratch: []align(16) u8 = &.{},
    scratch_used: usize = 0,
    /// Whether a list went on in memory of the allocator's (`move`).
    allocated: bool = false,
    nodes: std.ArrayListUnmanaged(Node) = .empty,
    attributes: std.ArrayListUnmanaged(Attribute) = .empty,
    /// Decoded text and lower-cased names, reserved before a parse and never moved while the
    /// slices into it are alive: a whole parse's are never longer than its input.
    bytes: std.ArrayListUnmanaged(u8) = .empty,
    /// What the list holds that somebody asks of the list and not of its nodes. (Of a run's, what a token that it did not take
    /// would have brought too.)
    holds: Holds = .{},

    pub const Holds = packed struct(u8) {
        /// A control or an image, which a form it is put in holds (`Spec.form_associated`).
        form_associated: bool = false,
        /// An input of type Radio: its insertion steps are for its group, in whichever tree it is put.
        radio: bool = false,
        /// An element with a custom element's name, which may have a definition: it is made by itself, with its reactions.
        custom: bool = false,
        _: u5 = 0,
    };

    pub fn init(allocator: Allocator) Parser {
        return .{ .allocator = allocator };
    }

    /// A parser whose lists start in `scratch`, which outlives it.
    pub fn initWith(allocator: Allocator, scratch: []align(16) u8) Parser {
        return .{ .allocator = allocator, .scratch = scratch };
    }

    pub fn deinit(self: *Parser) void {
        if (!self.allocated) return;
        self.letGo(Node, &self.nodes);
        self.letGo(Attribute, &self.attributes);
        self.letGo(u8, &self.bytes);
    }

    /// Room for `n` in all in a list, its memory as it comes: an ArrayList writes ReleaseSafe's 0xaa
    /// over what it takes and over what it gives back, which cost a parse of two elements more than
    /// its scan. The lists are read below their lengths alone.
    inline fn makeRoom(self: *Parser, comptime T: type, list: *std.ArrayListUnmanaged(T), n: usize) Allocator.Error!void {
        if (list.capacity >= n) return;
        const at = std.mem.alignForward(usize, self.scratch_used, @alignOf(T));
        const end = at + n * @sizeOf(T);
        if (list.capacity != 0 or end > self.scratch.len) return self.move(T, list, n);
        self.scratch_used = end;
        list.items = @as([*]T, @ptrCast(@alignCast(self.scratch.ptr + at)))[0..0];
        list.capacity = n;
    }

    /// The list goes on in memory of the allocator's, of room for `n`.
    noinline fn move(self: *Parser, comptime T: type, list: *std.ArrayListUnmanaged(T), n: usize) Allocator.Error!void {
        const memory = self.allocator.rawAlloc(n * @sizeOf(T), .of(T), @returnAddress()) orelse return error.OutOfMemory;
        self.allocated = true;
        const items = @as([*]T, @ptrCast(@alignCast(memory)))[0..list.items.len];
        @memcpy(items, list.items);
        self.letGo(T, list);
        list.items = items;
        list.capacity = n;
    }

    inline fn letGo(self: *Parser, comptime T: type, list: *std.ArrayListUnmanaged(T)) void {
        const held = @as([*]u8, @ptrCast(list.items.ptr))[0 .. list.capacity * @sizeOf(T)];
        list.* = .empty;
        if (held.len == 0 or @intFromPtr(held.ptr) -% @intFromPtr(self.scratch.ptr) < self.scratch.len) return;
        self.allocator.rawFree(held, .of(T), @returnAddress());
    }

    /// `item` at the end of a list, which doubles when it is full.
    inline fn add(self: *Parser, comptime T: type, list: *std.ArrayListUnmanaged(T), item: T) Allocator.Error!void {
        if (list.items.len == list.capacity) {
            @branchHint(.unlikely);
            try self.move(T, list, 2 * list.capacity);
        }
        list.appendAssumeCapacity(item);
    }

    /// Validate `input` into `nodes` and `attributes`: true when the fast path takes it,
    /// false when the full parser must (nothing is to be built then). The nodes point into
    /// `input`.
    pub fn parse(self: *Parser, input: []const u8) Allocator.Error!bool {
        return self.parseIn(input, .flow);
    }

    /// `parse` for a context element that starts in `model` (`contextModel`).
    pub fn parseIn(self: *Parser, input: []const u8, model: Model) Allocator.Error!bool {
        try self.reserve(input.len, input.len);
        return try self.scan(.whole, input, 0, .{ .model = model }) != null;
    }

    /// Scan `input` from `start` - a token boundary, at a "<" - into `nodes` and `attributes`
    /// up to the first token the fast path does not take, for the tree builder
    /// (TreeBuilder.takeContentRun, lane parse2 round 3): the elements and the text tree
    /// construction would insert for those tokens inside the current node `base` describes.
    /// Unlike `parse`, a run leaves elements open. The nodes point into `input`.
    ///
    /// The end of the input ends a run before the text it cuts: more of it may come.
    pub fn run(self: *Parser, input: []const u8, start: usize, base: Base) Allocator.Error!Run {
        try self.reserve(input.len - start, run_bytes);
        return (try self.scan(.run, input, start, base)).?;
    }

    /// The longest input whose lists have their first room in the scratch at once, each in a place of its own: one
    /// paragraph's, a row's. What such a list has room for is `reserve`'s for an input of this length.
    const small_input = 448;
    const small = struct {
        const nodes = small_input / 8 + 4;
        const attributes = small_input / 16 + 2;
        const attributes_at = nodes * @sizeOf(Node);
        const bytes_at = attributes_at + attributes * @sizeOf(Attribute);

        comptime {
            std.debug.assert(attributes_at % @alignOf(Attribute) == 0 and bytes_at + small_input <= scratch_bytes);
        }
    };

    fn reserve(self: *Parser, input_len: usize, max_bytes: usize) Allocator.Error!void {
        self.holds = .{};
        if (input_len <= small_input and self.scratch.len >= scratch_bytes and self.nodes.capacity == 0) {
            const room = self.scratch.ptr;
            self.scratch_used = self.scratch.len;
            self.nodes.items = @as([*]Node, @ptrCast(room))[0..0];
            self.nodes.capacity = small.nodes;
            self.attributes.items = @as([*]Attribute, @ptrCast(@alignCast(room + small.attributes_at)))[0..0];
            self.attributes.capacity = small.attributes;
            self.bytes.items = (room + small.bytes_at)[0..0];
            self.bytes.capacity = small_input;
            return;
        }
        dropping.all(&self.nodes);
        dropping.all(&self.attributes);
        dropping.all(&self.bytes);
        // The lists sized once for a small input, in the caller's scratch (scratch_bytes); a large
        // input grows them as it goes.
        try self.makeRoom(Node, &self.nodes, @min(input_len / 8 + 4, 512));
        try self.makeRoom(Attribute, &self.attributes, @min(input_len / 16 + 2, 256));
        try self.makeRoom(u8, &self.bytes, @max(@min(input_len, max_bytes), 1));
    }

    /// `.whole`: all of the input, or null. `.run`: as many of its tokens as the rules take.
    const Extent = enum { whole, run };

    const Open = struct {
        word: u64,
        node: u32,
        tag: TagId,
        spec: Spec,

        /// Where the end tag at `at` ends, of this element: its name in lower case, a short one, and ">" right behind it, as nearly every end tag is
        /// written. Null for any other, which is read as a name (`TagName.read`).
        fn plainEnd(self: *const Open, input: []const u8, at: usize) ?usize {
            const name = at + "</".len;
            if (self.word == 0 or name + 8 > input.len) return null;
            // The bytes behind a word of at most seven are zero: this says how many those are, and the first is where ">" has to be.
            const bits: u6 = @intCast(64 - (@clz(self.word) & ~@as(u7, 7)));
            const got = std.mem.readInt(u64, input[name..][0..8], .little);
            const mask = (@as(u64, 1) << bits) - 1;
            if (got & mask != self.word or @as(u8, @truncate(got >> bits)) != '>') return null;
            return name + bits / 8 + 1;
        }
    };

    fn scan(self: *Parser, comptime extent: Extent, input: []const u8, start: usize, base: Base) Allocator.Error!?Run {
        // The stack without ReleaseSafe's fill (the user's approval of 2026-11-06 for hot-path
        // buffer declarations): `scanWith`, which uses it, keeps every check.
        @setRuntimeSafety(false);
        var stack: [max_depth]Open = undefined;
        return self.scanWith(&stack, extent, input, start, base);
    }

    fn scanWith(self: *Parser, stack: *[max_depth]Open, comptime extent: Extent, input: []const u8, start: usize, base: Base) Allocator.Error!?Run {
        var depth: usize = 0;
        var open_a: usize = @intFromBool(base.open_a);
        var open_formatting: usize = 0;
        var open_button: usize = 0;
        var at: usize = start;
        var frameset_ok = true;
        // A run's end so far: the last token boundary, and what the lists held there.
        var taken: Run = .{ .end = start };
        var taken_nodes: usize = 0;
        var taken_attributes: usize = 0;
        const complete = tokens: while (at < input.len) {
            if (extent == .run) {
                taken = .{ .end = at, .open = if (depth == 0) Node.top_level else stack[depth - 1].node, .frameset_ok = frameset_ok };
                taken_nodes = self.nodes.items.len;
                taken_attributes = self.attributes.items.len;
                if (taken_nodes >= max_run_nodes and input[at] == '<' and at + 1 < input.len and std.ascii.isAlphabetic(input[at + 1])) break :tokens false;
            }
            const parent: u32 = if (depth == 0) Node.top_level else stack[depth - 1].node;
            const model: Model = if (depth == 0) base.model else stack[depth - 1].spec.model;
            if (input[at] != '<') {
                const text = self.takeText(extent, input, &at) orelse break :tokens false;
                // Text in a table, a section or a row: whitespace only ("in table text"; any
                // other character - a reference included - is foster-parented). A phrasing or
                // list model takes it as a flow one does ("in body" inserts it).
                if (isTableModel(model)) {
                    if (!isWhitespaceOnly(text)) break :tokens false;
                    if (extent == .run and !endsText(input, at)) break :tokens false;
                } else if (frameset_ok and !isWhitespaceOnly(text)) frameset_ok = false;
                try self.add(Node, &self.nodes, .{ .kind = .text, .text = text, .parent = parent });
                continue;
            }
            if (at + 1 >= input.len) break :tokens false;
            if (input[at + 1] == '/') {
                // An end tag: it must name the current node, and hold nothing else.
                const plain = if (depth != 0) stack[depth - 1].plainEnd(input, at) else null;
                const end = plain orelse read: {
                    if (depth != 0 and stack[depth - 1].tag == tag_name_intern.unknown_tag) {
                        const open_name = self.nodes.items[stack[depth - 1].node].name();
                        var end = at + 2 + open_name.len;
                        if (!std.mem.startsWith(u8, input[at + 2 ..], open_name)) break :tokens false;
                        while (end < input.len and isWhitespace(input[end])) end += 1;
                        if (end >= input.len or input[end] != '>') break :tokens false;
                        break :read end + 1;
                    }
                    const name = TagName.read(input, at + 2) orelse break :tokens false;
                    var end = name.end;
                    while (end < input.len and isWhitespace(input[end])) end += 1;
                    if (end >= input.len or input[end] != '>') break :tokens false;
                    // "In table body", a "table" end tag: the open section (an implied tbody
                    // included) is popped first.
                    if (depth > 1 and model == .section and name.word == table_word) depth -= 1;
                    if (depth == 0) break :tokens false;
                    const open = &stack[depth - 1];
                    if (name.word != open.word) break :tokens false;
                    if (name.word == 0 and !std.ascii.eqlIgnoreCase(input[at + 2 .. name.end], tag_name_intern.tree_tag_names[open.tag])) break :tokens false;
                    break :read end + 1;
                };
                const open = &stack[depth - 1];
                if (open.tag == a_tag) open_a -= 1;
                if (open.tag == button_tag) open_button -= 1;
                if (open.spec.formatting) open_formatting -= 1;
                depth -= 1;
                at = end;
                continue;
            }
            // A start tag.
            const known = TagName.read(input, at + 1);
            const name = known orelse (if (extent == .whole) TagName.readCustom(input, at + 1) else null) orelse break :tokens false;
            const tag = if (known != null) name.tagId(input, at + 1) else tag_name_intern.unknown_tag;
            const spec = if (known != null) specOf(tag) orelse break :tokens false else customSpec(model);
            var element_parent = parent;
            var parent_model = model;
            // "In table", a "tr" start tag: insert an implied tbody, then the row in it.
            if (parent_model == .table and tag == tr_tag) {
                if (depth == max_depth) break :tokens false;
                const implied: u32 = @intCast(self.nodes.items.len);
                try self.add(Node, &self.nodes, .{
                    .kind = .element,
                    .tag = tbody_tag,
                    .first_attribute = @intCast(self.attributes.items.len),
                    .attribute_count = 0,
                    .parent = parent,
                });
                stack[depth] = .{ .word = tbody_word, .node = implied, .tag = tbody_tag, .spec = comptime specOf(tbody_tag).? };
                depth += 1;
                element_parent = implied;
                parent_model = .section;
            }
            // A whole fragment's own children stand under the parser's html element, which is
            // special: li, dt and dd there close nothing, as in their lists ("in body"). So do a run's (`Base.rows`).
            if (!spec.parents.contains(parent_model) and
                !((extent == .whole or base.rows) and depth == 0 and parent_model == .flow and (spec.parents.contains(.list_items) or spec.parents.contains(.dl_items)))) break :tokens false;
            const is_a = tag == a_tag;
            if (is_a and open_a != 0) break :tokens false;
            if (spec.form_associated and (!base.controls or (tag == button_tag and open_button != 0))) break :tokens false;
            if (extent == .run and spec.formatting) {
                if (base.formatting) break :tokens false;
                // The fourth equal entry removes the first from the list, which a run that
                // leaves the first open would not show: it takes no fourth of a tag.
                if (open_formatting >= 3) {
                    var equal: usize = 0;
                    for (stack[0..depth]) |open| equal += @intFromBool(open.tag == tag);
                    if (equal >= 3) break :tokens false;
                }
            }
            const first_attribute: u32 = @intCast(self.attributes.items.len);
            at = name.end;
            var attributes_end = at;
            // Attributes, then ">" or "/>".
            while (true) {
                const before = at;
                while (at < input.len and isWhitespace(input[at])) at += 1;
                if (at >= input.len) break :tokens false;
                if (input[at] == '>') {
                    at += 1;
                    break;
                }
                if (input[at] == '/') {
                    if (!spec.is_void or at + 1 >= input.len or input[at + 1] != '>') break :tokens false;
                    at += 2;
                    break;
                }
                // Whitespace before every attribute.
                if (at == before) break :tokens false;
                at = try self.attribute(extent, input, at, first_attribute) orelse break :tokens false;
                attributes_end = at;
            }
            var hidden = false;
            if (spec.form_associated) {
                self.holds.form_associated = true;
                if (tag == input_tag) switch (inputType(self.attributes.items[first_attribute..])) {
                    .image => break :tokens false,
                    .radio => if (extent == .run) break :tokens false else {
                        self.holds.radio = true;
                    },
                    .hidden => hidden = true,
                    .other => {},
                };
            }
            if (known == null) self.holds.custom = true;
            const index: u32 = @intCast(self.nodes.items.len);
            if (!spec.is_void) {
                if (depth == max_depth) break :tokens false;
                stack[depth] = .{ .word = name.word, .node = index, .tag = tag, .spec = spec };
                depth += 1;
                if (is_a) open_a += 1;
                if (tag == button_tag) open_button += 1;
                if (spec.formatting) open_formatting += 1;
            }
            if (spec.frameset_not_ok and !hidden) frameset_ok = false;
            try self.add(Node, &self.nodes, .{
                .kind = .element,
                .tag = tag,
                .first_attribute = first_attribute,
                .attribute_count = @intCast(self.attributes.items.len - first_attribute),
                .custom_name_len = if (known == null) @intCast(name.end - name.start) else 0,
                .text = input[name.end..attributes_end],
                .parent = element_parent,
            });
        } else true;
        if (extent == .whole) return if (complete) .{ .end = at } else null;
        if (complete) return .{ .end = at, .open = if (depth == 0) Node.top_level else stack[depth - 1].node, .frameset_ok = frameset_ok };
        dropping.from(&self.nodes, taken_nodes);
        dropping.from(&self.attributes, taken_attributes);
        return taken;
    }

    /// The text from `at` to the next "<" (or a whole input's end), its character references
    /// decoded: the input's own bytes when it has none. Null, for text the fast path does not
    /// take.
    fn takeText(self: *Parser, comptime extent: Extent, input: []const u8, at: *usize) ?[]const u8 {
        const start = at.*;
        var end = plainTextEnd(extent, input, start);
        const plain = if (end == input.len) extent == .whole else input[end] == '<';
        if (plain) {
            at.* = end;
            return input[start..end];
        }
        const decoded = self.bytes.items.len;
        var from = start;
        while (true) {
            if (!self.copy(input[from..end])) return null;
            if (end == input.len) {
                if (extent == .run) return null;
                break;
            }
            if (input[end] == '<') break;
            if (input[end] != '&') return null;
            from = self.characterReference(input, end) orelse return null;
            end = plainTextEnd(extent, input, from);
        }
        at.* = end;
        return self.bytes.items[decoded..];
    }

    /// `data` appended to `bytes`: false when it does not fit (a run's; a whole parse's
    /// always does).
    fn copy(self: *Parser, data: []const u8) bool {
        if (self.bytes.capacity - self.bytes.items.len < data.len) return false;
        self.bytes.appendSliceAssumeCapacity(data);
        return true;
    }

    /// One attribute at `at`: its end, or null to reject.
    fn attribute(self: *Parser, comptime extent: Extent, input: []const u8, start: usize, first_attribute: u32) Allocator.Error!?usize {
        var at = start;
        // The classes of the name's bytes: an upper-case one is lowered in a copy.
        var classes: u8 = 0;
        while (at < input.len and name_bytes[input[at]] != 0) : (at += 1) classes |= name_bytes[input[at]];
        if (at == start) return null;
        const raw = input[start..at];
        const name = if (classes & upper_name_byte == 0) raw else self.lowered(raw) orelse return null;
        switch (name.len) {
            "is".len => if (std.mem.eql(u8, name, "is")) return null,
            "customelementregistry".len => if (std.mem.eql(u8, name, "customelementregistry")) return null,
            else => {},
        }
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
                    const run_end = quotedValueEnd(extent, input, at, quote);
                    if (decoded and !self.copy(input[at..run_end])) return null;
                    at = run_end;
                    if (at >= input.len) return null;
                    const c = input[at];
                    if (c == quote) break;
                    if (c != '&') return null;
                    if (!decoded) {
                        if (!self.copy(input[raw_start..at])) return null;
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
        try self.add(Attribute, &self.attributes, .{ .name = name, .value = value });
        return at;
    }

    /// `raw` ASCII-lowercased, a copy in `bytes` (null: no room for it).
    fn lowered(self: *Parser, raw: []const u8) ?[]const u8 {
        const start = self.bytes.items.len;
        if (!self.copy(raw)) return null;
        for (self.bytes.items[start..]) |*c| c.* = std.ascii.toLower(c.*);
        return self.bytes.items[start..];
    }

    /// The character reference at `at` ("&"), its code point appended to `bytes`: the index
    /// after it, or null for one the fast path does not take.
    fn characterReference(self: *Parser, input: []const u8, at: usize) ?usize {
        const next = at + 1;
        // "&" followed by neither an alphanumeric nor "#": itself.
        if (next >= input.len or !(std.ascii.isAlphanumeric(input[next]) or input[next] == '#')) {
            return if (self.copy("&")) next else null;
        }
        // The ";" within the longest name's reach, never a scan to the input's end.
        const window = input[next..@min(input.len, next + longest_reference_name)];
        const semicolon = next + (std.mem.indexOfScalar(u8, window, ';') orelse return null);
        const body = input[next..semicolon];
        if (body.len == 0) return null;
        var code_point: u21 = undefined;
        if (body[0] != '#') {
            if (entities.commonCodePoint(input[next .. semicolon + 1])) |cp| {
                var buffer: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &buffer) catch return null;
                return if (self.copy(buffer[0..len])) semicolon + 1 else null;
            }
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
                if (!self.copy(buffer[0..len])) return null;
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
        return if (self.copy(buffer[0..len])) semicolon + 1 else null;
    }
};

const InputType = enum { image, radio, hidden, other };

/// Whether an input with `attributes` is an Image Button, a Radio Button, hidden or of any other state: "type" is an enumerated
/// attribute, so its keywords match ASCII case-insensitively (HTML 4.10.5, 2.3.3).
fn inputType(attributes: []const Attribute) InputType {
    for (attributes) |attribute| {
        if (!std.mem.eql(u8, attribute.name, "type")) continue;
        inline for (.{ InputType.image, .radio, .hidden }) |state| if (std.ascii.eqlIgnoreCase(attribute.value, @tagName(state))) return state;
        break;
    }
    return .other;
}

/// Whether the "<" at `at` ends the character tokens before it, whatever comes after: it opens a
/// tag, a comment or a DOCTYPE. A "<" alone and "</" at the input's end are characters
/// themselves, and "</>" is no token at all (13.2.5.6, 13.2.5.7): the characters after them
/// belong to the same "in table text", which foster-parents its whitespace as well when they
/// are not whitespace.
fn endsText(input: []const u8, at: usize) bool {
    if (at + 1 >= input.len) return false;
    return switch (input[at + 1]) {
        'a'...'z', 'A'...'Z', '!', '?' => true,
        '/' => at + 2 < input.len and input[at + 2] != '>',
        else => false,
    };
}

/// A tag name in the input: [A-Za-z][A-Za-z0-9]* up to whitespace, "/" or ">" (anything else -
/// a hyphen, a quote - is no name here), ASCII-lowercased as the tag name state does (13.2.5.8).
///
/// A name of at most seven bytes is read as one little-endian word: the bytes from its end on
/// masked off, every letter's 0x20 bit set. Two names are equal when their words are, and the
/// word is what the tokenizer's table of short names is keyed by (tokenizer.tagIdOfWord): the
/// technique of Gecko's nsHtml5ElementName::bufToHash and Blink's LookupHTMLTag, whose keys
/// are a few of the name's characters, with all of them in the key.
const TagName = struct {
    /// Zero for a longer name.
    word: u64,
    /// Where a custom element's begins (`readCustom`).
    start: usize = 0,
    /// The index after the name.
    end: usize,

    fn read(input: []const u8, start: usize) ?TagName {
        if (start + 8 <= input.len) {
            const word = std.mem.readInt(u64, input[start..][0..8], .little);
            const ones: u64 = 0x0101_0101_0101_0101;
            const high: u64 = 0x8080_8080_8080_8080;
            // The high bit of each byte below "0" - whitespace, "/", every ASCII character
            // under them - and of each ">". A borrow can set a wrong bit only above the first
            // right one, which is the one read.
            const below = (word -% ones * '0') & ~word & high;
            const bracket = word ^ (ones * '>');
            const stops = below | ((bracket -% ones) & ~bracket & high);
            if (stops != 0) {
                // Bits of the bytes before the first stop: a multiple of eight, 0 to 56.
                const bits: u6 = @intCast(@ctz(stops) - 7);
                if (bits == 0) return null;
                const end = start + bits / 8;
                if (!endsName(input[end])) return null;
                // A byte that is neither a letter nor a digit gives a word no name has: with
                // its 0x20 bit set, it is still none of them.
                return .{ .word = (word | ones * 0x20) & ((@as(u64, 1) << bits) - 1), .end = end };
            }
        }
        if (start >= input.len or !std.ascii.isAlphabetic(input[start])) return null;
        var end = start + 1;
        while (end < input.len and std.ascii.isAlphanumeric(input[end])) end += 1;
        if (end >= input.len or !endsName(input[end])) return null;
        return .{ .word = if (end - start < 8) wordOf(input[start..end]) else 0, .end = end };
    }

    /// A custom element's name as nearly every page writes them: lower-case ASCII letters, digits, "-", "_" and ".", a letter first and
    /// a hyphen somewhere.
    noinline fn readCustom(input: []const u8, start: usize) ?TagName {
        if (start >= input.len or !std.ascii.isLower(input[start])) return null;
        var end = start + 1;
        var hyphen = false;
        while (end < input.len) : (end += 1) switch (input[end]) {
            'a'...'z', '0'...'9', '_', '.' => {},
            '-' => hyphen = true,
            else => break,
        };
        if (!hyphen or end >= input.len or !endsName(input[end]) or end - start > std.math.maxInt(u8)) return null;
        return .{ .word = 0, .start = start, .end = end };
    }

    /// The word of a name of at most seven bytes.
    fn wordOf(name: []const u8) u64 {
        var word: u64 = 0;
        for (name, 0..) |c, i| word |= @as(u64, c | 0x20) << @intCast(8 * i);
        return word;
    }

    fn endsName(c: u8) bool {
        return isWhitespace(c) or c == '/' or c == '>';
    }

    /// The id of the name at `start`, or unknown_tag.
    fn tagId(self: TagName, input: []const u8, start: usize) TagId {
        if (self.word != 0) return tokenizer.tagIdOfWord(self.word);
        const raw = input[start..self.end];
        var lower: [16]u8 = undefined;
        if (raw.len > lower.len) return tag_name_intern.unknown_tag;
        for (raw, 0..) |c, i| lower[i] = std.ascii.toLower(c);
        return tokenizer.tokenTagId(lower[0..raw.len]);
    }
};

const table_word = TagName.wordOf("table");
const tbody_word = TagName.wordOf("tbody");

/// Whether all of `input` is one run of plain text (`plainTextEnd`), and there is some.
pub fn isPlainText(input: []const u8) bool {
    return input.len != 0 and plainTextEnd(.whole, input, 0) == input.len;
}

/// The first index at or after `start` whose byte ends a run of plain text: "<", "&", NUL or
/// CR (or the input's end), sixteen bytes a step. A content run, whose input is the page's
/// own bytes, stops where the tokenizer's text run does as well: at a control character, a
/// noncharacter and bad UTF-8, which it reports or replaces.
fn plainTextEnd(comptime extent: Parser.Extent, input: []const u8, start: usize) usize {
    if (extent == .run) return tokenizer.scanRun(input, start, .{ .less_than = true, .ampersand = true });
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
/// "&", NUL or CR (or the input's end), sixteen bytes a step; a content run's as
/// `plainTextEnd`'s.
fn quotedValueEnd(comptime extent: Parser.Extent, input: []const u8, start: usize, quote: u8) usize {
    if (extent == .run) return if (quote == '"')
        tokenizer.scanRun(input, start, .{ .ampersand = true, .quote = '"' })
    else
        tokenizer.scanRun(input, start, .{ .ampersand = true, .quote = '\'' });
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

fn isWhitespaceOnly(text: []const u8) bool {
    for (text) |c| if (!isWhitespace(c)) return false;
    return true;
}

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == 0x0C;
}

/// An attribute name's bytes: zero for one the fast path does not take in a name.
const name_bytes: [256]u8 = blk: {
    @setEvalBranchQuota(10_000);
    var table: [256]u8 = @splat(0);
    for (&table, 0..) |*class, c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == ':' or c == '.') class.* = 1;
        if (std.ascii.isUpper(c)) class.* |= upper_name_byte;
    }
    break :blk table;
};
const upper_name_byte = 2;

//! The HTML fragment serialization algorithm (HTML 13.3): what innerHTML, outerHTML and getHTML() answer in an HTML document, and
//! what the clipboard and DevTools take of a page.
//!
//! The nodes are read where they are: their links, the records of their names, the entries of their attribute lists, the bytes of
//! their texts. Each getter of an interface hands out a copy, and the markup of a list of 1,000 items made 30,000 of them (GitHub
//! #1074). Nothing of script's runs on the way, so a node stays where it is and what was read of it stays as it was. The one thing
//! that a read may make is the text of a style attribute that CSSOM wrote (dom.element_data.View.entryAt).
//!
//! The browsers write from the nodes too. Blink appends to one StringBuilder and copies a text in runs from one character to
//! escape to the next (core/editing/serializers/markup_accumulator.cc SerializeNodes, markup_formatter.cc
//! AppendCharactersReplacingEntities), WebKit the same with no recursion (editing/MarkupAccumulator.cpp). Gecko lists the pieces
//! first, with the length that each will have, and then writes them into a string of that length (nsContentUtils.cpp
//! SerializeNodeToMarkup). Here the buffer grows as the text does, which takes one walk where Gecko's takes two, and a run is
//! looked at and copied in one step, a block at a time.
//!
//! No recursion: a tree is as deep as a page makes it (lane crash1: 100,000 levels ended the process). A node's way back up is its
//! parent; only a template's contents and a shadow root have none, and are listed (`Writer.inner`).
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const invariant = @import("invariant");
const dom = @import("dom");

const NodeBase = dom.NodeBase;
const element_data = dom.element_data;
const ElementName = element_data.ElementName;
const Markup = dom.element_name.Markup;
const QualifiedName = element_data.QualifiedName;
const Data = dom.character_data.Data;

/// The algorithm's `serializableShadowRoots` and `shadowRoots`: which shadow roots are written too, each as a declarative one.
pub const ShadowRoots = struct {
    serializable: bool = false,
    listed: []const *runtime.Instance = &.{},

    pub const none: ShadowRoots = .{};

    fn any(self: ShadowRoots) bool {
        return self.serializable or self.listed.len != 0;
    }
};

/// The markup of what is in `node`; or, not `children_only`, of `node` with it. The caller frees it.
pub fn write(allocator: std.mem.Allocator, node: *runtime.Instance, children_only: bool, shadow_roots: ShadowRoots) !runtime.DOMString {
    const root = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
    const scope = runtime.BrowserScope.ofInstance(node);
    // The markup of one small element, and with it most reads, needs no other.
    var first: [first_size]u8 = undefined;
    var writer: Writer = .{
        .allocator = allocator,
        .reader = element_data.NodeReader.of(scope) orelse return error.InvalidStateError,
        .tables = .of(scope),
        .shadow_roots = shadow_roots,
        .bytes = &first,
        .first = &first,
    };
    defer writer.deinit();
    return .initOwned(try writer.taken(try writer.walk(root, children_only)));
}

const first_size = 512;

/// Beside the room that a piece asks for, and is given: what ends a value and a start tag, `"` and `>`.
const after = 2;

const Writer = struct {
    allocator: std.mem.Allocator,
    reader: element_data.NodeReader,
    /// The Browser's, as made so far (`lateValue`).
    tables: element_data.Tables,
    shadow_roots: ShadowRoots,
    /// What is written to: `first`, the caller's, and then a block of `allocator`. How much is written is the walk's to know: the
    /// functions here are given the place to write at and answer with the one after what they wrote.
    bytes: []u8,
    first: *[first_size]u8,
    /// The template contents and shadow roots whose children are being written, the innermost last.
    inner: std.ArrayList(Inner) = .empty,

    const Inner = struct {
        root: *const NodeBase,
        /// The template whose contents it is, or the host of the shadow root.
        of: *const NodeBase,
        is_shadow: bool,
    };

    fn deinit(self: *Writer) void {
        self.inner.deinit(self.allocator);
        if (self.isGrown()) self.allocator.rawFree(self.bytes, .@"1", @returnAddress());
    }

    fn isGrown(self: *const Writer) bool {
        return self.bytes.ptr != @as([*]u8, self.first);
    }

    // ========================================================================
    // The buffer
    // ========================================================================

    /// `to`, or where it is in a larger buffer: `count` bytes can be written there.
    inline fn room(self: *Writer, to: [*]u8, count: usize) error{OutOfMemory}![*]u8 {
        const left = @intFromPtr(self.bytes.ptr) +% self.bytes.len -% @intFromPtr(to);
        if (left >= count) return to;
        return self.grown(to, count);
    }

    noinline fn grown(self: *Writer, to: [*]u8, count: usize) error{OutOfMemory}![*]u8 {
        const written = to - self.bytes.ptr;
        const wanted = std.math.add(usize, written, count) catch return error.OutOfMemory;
        const size = @max(wanted, self.bytes.len *| 2, 4096);
        // No `alloc`, `realloc` or `free`: a safe build's fill all of the block, each time that it moves.
        if (self.isGrown()) if (self.allocator.rawRemap(self.bytes, .@"1", size, @returnAddress())) |moved| {
            self.bytes = moved[0..size];
            return moved + written;
        };
        const block = self.allocator.rawAlloc(size, .@"1", @returnAddress()) orelse return error.OutOfMemory;
        @memcpy(block[0..written], self.bytes[0..written]);
        if (self.isGrown()) self.allocator.rawFree(self.bytes, .@"1", @returnAddress());
        self.bytes = block[0..size];
        return block + written;
    }

    /// What was written up to `to`, in a block of its own length, the caller's.
    fn taken(self: *Writer, to: [*]u8) error{OutOfMemory}![]u8 {
        const written = to - self.bytes.ptr;
        if (written == 0) return &.{};
        if (self.isGrown()) if (self.allocator.rawRemap(self.bytes, .@"1", written, @returnAddress())) |block| {
            self.bytes = self.first;
            return block[0..written];
        };
        const block = self.allocator.rawAlloc(written, .@"1", @returnAddress()) orelse return error.OutOfMemory;
        @memcpy(block[0..written], self.bytes[0..written]);
        return block[0..written];
    }

    /// `string` as it is. There is room for it.
    inline fn put(to: [*]u8, string: []const u8) [*]u8 {
        const size = @sizeOf(Block);
        if (string.len >= size) {
            var at: usize = 0;
            while (at + size < string.len) : (at += size) to[at..][0..size].* = string[at..][0..size].*;
            to[string.len - size ..][0..size].* = string[string.len - size ..][0..size].*;
        } else inline for (.{ 8, 4 }) |half| {
            if (string.len >= half) {
                _ = putEnds(half, to, string);
                break;
            }
        } else for (string, 0..) |byte, at| {
            to[at] = byte;
        }
        return to + string.len;
    }

    // ========================================================================
    // The walk
    // ========================================================================

    /// Writes from the start of the buffer, and answers where the markup ends.
    fn walk(self: *Writer, root: *const NodeBase, children_only: bool) error{OutOfMemory}![*]u8 {
        var to = self.bytes.ptr;
        var node = root;
        if (children_only) node = try self.firstIn(&to, root, self.markupOf(root)) orelse return to;
        while (true) {
            // `node` is to be written, up to the first node in it.
            if (node.node_type == NodeBase.TEXT_NODE) {
                to = try self.text(to, node);
            } else if (node.node_type == NodeBase.ELEMENT_NODE) {
                const view = self.reader.viewOf(node);
                to = try self.startTag(to, node, view);
                if (try self.firstIn(&to, node, view.name.markup)) |child| {
                    node = child;
                    continue;
                }
                to = try self.endTag(to, view.name);
            } else {
                to = try self.other(to, node);
                // A document's or a fragment's.
                if (node.firstChild()) |child| {
                    node = child;
                    continue;
                }
            }
            // `node` is written, with all that is in it.
            while (true) {
                if (node == root) return to;
                if (node.next_sibling) |next| {
                    node = next;
                    break;
                }
                node = node.parent_node.?;
                if (self.inner.items.len != 0 and self.inner.getLast().root == node) {
                    if (try self.leave(&to, &node)) break;
                }
                if (children_only and node == root) return to;
                if (node.node_type == NodeBase.ELEMENT_NODE) to = try self.endTag(to, self.reader.viewOf(node).name);
            }
        }
    }

    /// The first of the nodes that are written in `node`, or null: a shadow root's, where it is asked for, before its host's own
    /// (step 4). The start tag that stands for the shadow root is written here.
    inline fn firstIn(self: *Writer, to: *[*]u8, node: *const NodeBase, markup: Markup) error{OutOfMemory}!?*const NodeBase {
        if (node.is_shadow_host and self.shadow_roots.any()) if (try self.firstInShadow(to, node)) |child| return child;
        return self.firstChild(node, markup);
    }

    inline fn firstChild(self: *Writer, node: *const NodeBase, markup: Markup) error{OutOfMemory}!?*const NodeBase {
        if (markup == .template) return self.firstInContents(node);
        // Step 1: an element that serializes as void has nothing in it, whatever script put there.
        return if (markup == .empty) null else node.firstChild();
    }

    /// `node`, whose nodes are written, is the innermost of `inner`: what it is of comes next. Answers whether `node` is one to write
    /// then, the first of the host's own nodes behind its shadow root's.
    noinline fn leave(self: *Writer, to: *[*]u8, node: **const NodeBase) error{OutOfMemory}!bool {
        const inner = self.inner.pop().?;
        node.* = inner.of;
        if (!inner.is_shadow) return false;
        // Step 4.2.12.
        to.* = put(try self.room(to.*, "</template>".len), "</template>");
        node.* = try self.firstChild(inner.of, self.markupOf(inner.of)) orelse return false;
        return true;
    }

    inline fn markupOf(self: *const Writer, node: *const NodeBase) Markup {
        return if (node.node_type == NodeBase.ELEMENT_NODE) self.reader.viewOf(node).name.markup else .ordinary;
    }

    /// Step 3: a template's contents stand for its children.
    noinline fn firstInContents(self: *Writer, template: *const NodeBase) error{OutOfMemory}!?*const NodeBase {
        const contents = dom.template_contents.contentOf(template.instance()) orelse return null;
        return self.enter(contents, template, false);
    }

    fn enter(self: *Writer, root: *runtime.Instance, of: *const NodeBase, is_shadow: bool) error{OutOfMemory}!?*const NodeBase {
        const base = dom.instance_bridge.getNodeBase(root) orelse return null;
        const child = base.firstChild() orelse return null;
        try self.inner.append(self.allocator, .{ .root = base, .of = of, .is_shadow = is_shadow });
        return child;
    }

    /// Step 4.2: `host`'s shadow root as a declarative one, where it is serializable and those are asked for, or where it is listed.
    /// The attributes are in the specification's order, which Chrome, Firefox and Safari write them in (WPT
    /// shadow-dom/declarative/gethtml.html). Null when there is nothing in it: it is written whole then.
    noinline fn firstInShadow(self: *Writer, at: *[*]u8, host: *const NodeBase) error{OutOfMemory}!?*const NodeBase {
        const shadow = dom.shadow_hosts.rootForHost(host.instance()) orelse return null;
        const is_serializable = interfaces.ShadowRoot.get_serializable(shadow) catch return null;
        if (!(self.shadow_roots.serializable and is_serializable) and std.mem.indexOfScalar(*runtime.Instance, self.shadow_roots.listed, shadow) == null) return null;
        // Steps 4.2.1 to 4.2.10.
        const pieces = [_][]const u8{
            if ((interfaces.ShadowRoot.get_mode(shadow) catch return null) == ._open_) "<template shadowrootmode=\"open\"" else "<template shadowrootmode=\"closed\"",
            if (interfaces.ShadowRoot.get_delegatesFocus(shadow) catch return null) " shadowrootdelegatesfocus=\"\"" else "",
            if (is_serializable) " shadowrootserializable=\"\"" else "",
            if ((interfaces.ShadowRoot.get_slotAssignment(shadow) catch return null) == ._manual_) " shadowrootslotassignment=\"manual\"" else "",
            if (interfaces.ShadowRoot.get_clonable(shadow) catch return null) " shadowrootclonable=\"\"" else "",
            if (hasOwnRegistry(shadow)) " shadowrootcustomelementregistry=\"\"" else "",
            ">",
        };
        var to = at.*;
        for (pieces) |piece| to = put(try self.room(to, piece.len), piece);
        const child = try self.enter(shadow, host, true);
        if (child == null) to = put(try self.room(to, "</template>".len), "</template>");
        at.* = to;
        return child;
    }

    // ========================================================================
    // An element (step 5.2)
    // ========================================================================

    /// "If current node is an element in the HTML namespace, the MathML namespace, or the SVG namespace, then let tagname be current
    /// node's local name. Otherwise, let tagname be current node's qualified name."
    inline fn tagOf(name: *const ElementName) []const u8 {
        return switch (name.namespace) {
            .html, .svg, .mathml => name.local_name,
            else => name.qualified_name,
        };
    }

    /// Nothing for an element that serializes as void.
    inline fn endTag(self: *Writer, at: [*]u8, name: *const ElementName) error{OutOfMemory}![*]u8 {
        if (name.markup == .empty) return at;
        const tag = tagOf(name);
        var to = try self.room(at, "</".len + tag.len + ">".len);
        to[0..2].* = "</".*;
        to = put(to + 2, tag);
        to[0] = '>';
        return to + 1;
    }

    inline fn startTag(self: *Writer, at: [*]u8, node: *const NodeBase, view: element_data.View) error{OutOfMemory}![*]u8 {
        const tag = tagOf(view.name);
        var to = try self.room(at, 1 + tag.len + after);
        to[0] = '<';
        to = put(to + 1, tag);
        if (dom.node_rare_data.getBytes(node.rare, .is_value)) |value| to = try self.isValue(to, view, value);
        const count = view.getAttributeCount();
        for (0..count) |index| {
            // Afresh for each: the text of a style attribute that is made here gives its element a list of its own.
            const entry = view.data.stored()[index];
            const value = if (entry.value.hasRecord()) self.tables.value(entry.value) else self.lateValue(view, index);
            to = try self.attribute(to, self.tables.name(entry.name), value);
        }
        to[0] = '>';
        return to + 1;
    }

    /// "If current node's is value is not null, and the element does not have an is attribute in its attribute list".
    noinline fn isValue(self: *Writer, to: [*]u8, view: element_data.View, value: []const u8) error{OutOfMemory}![*]u8 {
        if (view.indexOfAttribute(null, "is") != null) return to;
        return self.attribute(to, &.{ .local_name = "is" }, value);
    }

    /// The empty value; or that of a style attribute which is written now, and may be the first value of its Browser.
    noinline fn lateValue(self: *Writer, view: element_data.View, index: usize) []const u8 {
        const value = view.valueAt(index).?;
        self.tables = view.tables();
        return value;
    }

    /// ` name="value"`, with room for `after` behind it.
    inline fn attribute(self: *Writer, at: [*]u8, name: *const QualifiedName, value: []const u8) error{OutOfMemory}![*]u8 {
        const local = name.local_name;
        const length = local.len + value.len + " =\"".len + after;
        var to = try self.room(at, length);
        to[0] = ' ';
        to += 1;
        if (name.namespace_uri != null) to = try self.prefix(to, name, length);
        to = put(to, local);
        to[0..2].* = "=\"".*;
        to = try self.escaped(to + 2, value, .value);
        to[0] = '"';
        return to + 1;
    }

    /// "An attribute's serialized name", up to the local name, with room for `rest` behind it.
    noinline fn prefix(self: *Writer, at: [*]u8, name: *const QualifiedName, rest: usize) error{OutOfMemory}![*]u8 {
        const namespace = name.namespace_uri.?;
        const before = if (std.mem.eql(u8, namespace, infra.namespaces.XML_NAMESPACE))
            "xml"
        else if (std.mem.eql(u8, namespace, infra.namespaces.XMLNS_NAMESPACE))
            (if (std.mem.eql(u8, name.local_name, "xmlns")) return at else "xmlns")
        else if (std.mem.eql(u8, namespace, infra.namespaces.XLINK_NAMESPACE))
            "xlink"
        else
            name.prefix orelse return at;
        const to = put(try self.room(at, before.len + 1 + rest), before);
        to[0] = ':';
        return to + 1;
    }

    // ========================================================================
    // The other nodes
    // ========================================================================

    inline fn text(self: *Writer, at: [*]u8, node: *const NodeBase) error{OutOfMemory}![*]u8 {
        const data = Data.ofLeaf(node);
        const length = data.byteLength();
        const to = try self.room(at, @max(length, Data.inline_capacity) + after);
        const clean = if (length <= Data.inline_capacity) short: {
            // Most texts of a page. All of the word is copied, with what it has behind the text, and the lanes behind it are not asked.
            const word: @Vector(Data.inline_capacity, u8) = data.word.bytes;
            to[0..Data.inline_capacity].* = word;
            const found = @as(u16, toEscape(Data.inline_capacity, word, .text)) | @as(u16, 1) << @intCast(length);
            break :short @ctz(found);
        } else putClean(to, data.getData(), .text);
        if (clean == length) return to + length;
        return self.textFrom(to, node, clean);
    }

    /// A text with something in it to escape, its first `clean` bytes written; or one that is written as it is.
    noinline fn textFrom(self: *Writer, to: [*]u8, node: *const NodeBase, clean: usize) error{OutOfMemory}![*]u8 {
        const string = Data.ofLeaf(node).getData();
        if (self.isRaw(node)) return put(to, string);
        return self.escapedFrom(to + clean, string[clean..], .text);
    }

    /// "If the parent of current node is a style, script, xmp, iframe, noembed, noframes, or plaintext element, or if the parent of
    /// current node is a noscript element and scripting is enabled for the node, then append the value of current node's data
    /// literally."
    fn isRaw(self: *const Writer, node: *const NodeBase) bool {
        const parent = node.parent_node orelse return false;
        return switch (self.markupOf(parent)) {
            .raw => true,
            .noscript => isScripted(node),
            else => false,
        };
    }

    /// HTML 8.1.3.4: scripting is disabled for a node whose document has no browsing context, such as a template's contents.
    fn isScripted(node: *const NodeBase) bool {
        const document = node.documentInstance() orelse return false;
        return dom.document_internals.isScriptingEnabled(document) and (interfaces.Document.get_defaultView(document) catch null) != null;
    }

    noinline fn other(self: *Writer, at: [*]u8, node: *const NodeBase) error{OutOfMemory}![*]u8 {
        switch (node.node_type) {
            // An XML document's, which its new document kept.
            NodeBase.CDATA_SECTION_NODE => return self.text(at, node),
            NodeBase.COMMENT_NODE => {
                const data = Data.ofLeaf(node).getData();
                const to = put(put(try self.room(at, data.len + "<!---->".len), "<!--"), data);
                return put(to, "-->");
            },
            NodeBase.PROCESSING_INSTRUCTION_NODE => {
                const data = Data.ofLeaf(node).getData();
                var target = interfaces.ProcessingInstruction.get_target(node.instance()) catch return error.OutOfMemory;
                defer target.deinit(node.instance().ctx.allocator);
                var to = put(try self.room(at, target.asSlice().len + data.len + "<? ?>".len), "<?");
                to = put(put(to, target.asSlice()), " ");
                return put(put(to, data), "?>");
            },
            NodeBase.DOCUMENT_TYPE_NODE => {
                var name = interfaces.DocumentType.get_name(node.instance()) catch return error.OutOfMemory;
                defer name.deinit(node.instance().ctx.allocator);
                const to = put(try self.room(at, name.asSlice().len + "<!DOCTYPE >".len), "<!DOCTYPE ");
                return put(put(to, name.asSlice()), ">");
            },
            // A document or a fragment is what is in it; an attribute has no markup.
            else => return at,
        }
    }

    // ========================================================================
    // Escaping a string (HTML 13.3)
    // ========================================================================

    /// `string`, escaped, with room for `after` behind it. There is room for it as it is, and for `after`.
    inline fn escaped(self: *Writer, to: [*]u8, string: []const u8, comptime where: Where) error{OutOfMemory}![*]u8 {
        const clean = putClean(to, string, where);
        if (clean == string.len) return to + clean;
        return self.escapedFrom(to + clean, string[clean..], where);
    }

    /// `string`, whose first character is one to escape, or begins as one.
    noinline fn escapedFrom(self: *Writer, at: [*]u8, string: []const u8, comptime where: Where) error{OutOfMemory}![*]u8 {
        var to = at;
        var rest = string;
        while (true) {
            const written: []const u8, const read: usize = switch (rest[0]) {
                '&' => .{ "&amp;", 1 },
                '<' => .{ "&lt;", 1 },
                '>' => .{ "&gt;", 1 },
                '"' => .{ "&quot;", 1 },
                // U+00A0; or another character from U+0080 to U+00BF, which are written as they are.
                else => if (rest.len > 1 and rest[1] == 0xA0) .{ "&nbsp;", 2 } else .{ rest[0..1], 1 },
            };
            to = put(try self.room(to, written.len + rest.len - read + after), written);
            rest = rest[read..];
            const clean = putClean(to, rest, where);
            to += clean;
            if (clean == rest.len) return to;
            rest = rest[clean..];
        }
    }
};

/// DOM's shouldAppendRegistryAttribute (step 4.2.8): not where `shadow`'s registry and its document's are both null, or both global.
fn hasOwnRegistry(shadow: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(shadow) catch null) orelse return false;
    const of_document = interfaces.Document.get_customElementRegistry(document) catch return false;
    const own = interfaces.ShadowRoot.get_customElementRegistry(shadow) catch return false;
    if (of_document == null and own == null) return false;
    return !(isGlobal(of_document) and isGlobal(own));
}

fn isGlobal(registry: ?*runtime.Instance) bool {
    return if (registry) |one| !dom.custom_elements.isScoped(one) else false;
}

const Where = enum { text, value };

const Block = @Vector(16, u8);

/// A bit for each byte that is `&`, `<`, `>`, in a value `"`, or the first of U+00A0's two, which is that of the other characters from
/// U+0080 to U+00BF too. `<` and `>` are one bit apart, and so are `"` and `&`.
inline fn toEscape(comptime count: usize, block: @Vector(count, u8), comptime where: Where) @Int(.unsigned, count) {
    const Lanes = @Vector(count, u8);
    const angle = block | @as(Lanes, @splat('<' ^ '>')) == @as(Lanes, @splat('>'));
    const quote = (if (where == .value) block | @as(Lanes, @splat('"' ^ '&')) else block) == @as(Lanes, @splat('&'));
    return @bitCast(angle | quote | (block == @as(Lanes, @splat(0xC2))));
}

/// Copies `string` up to the first byte that is to be looked at (`toEscape`), and answers how much that was. There is room for all of
/// it: what comes behind may be written too, up to the string's length.
inline fn putClean(to: [*]u8, string: []const u8, comptime where: Where) usize {
    const size = @sizeOf(Block);
    if (string.len < size) return putCleanShort(to, string, where);
    var at: usize = 0;
    while (true) {
        const block: Block = string[at..][0..size].*;
        to[at..][0..size].* = block;
        const found = toEscape(size, block, where);
        if (found != 0) return at + @ctz(found);
        if (at + size == string.len) return string.len;
        // The last block ends where the string does: what it has again was clean.
        at = @min(at + size, string.len - size);
    }
}

inline fn putCleanShort(to: [*]u8, string: []const u8, comptime where: Where) usize {
    inline for (.{ 8, 4 }) |half| if (string.len >= half) {
        const found = toEscape(half * 2, putEnds(half, to, string), where);
        if (found == 0) return string.len;
        // Of a byte that both ends have, the first one's bit is the lower.
        const lane = @ctz(found);
        return if (lane < half) lane else string.len + lane - 2 * half;
    };
    for (string, 0..) |byte, at| {
        to[at] = byte;
        if (toEscape(1, .{byte}, where) != 0) return at;
    }
    return string.len;
}

/// Copies `string`, of `half` to twice as many bytes, by its first `half` and its last, which meet or lie over each other: the two.
inline fn putEnds(comptime half: usize, to: [*]u8, string: []const u8) @Vector(2 * half, u8) {
    const Word = @Int(.unsigned, half * 8);
    const last = string.len - half;
    const ends: @Vector(2, Word) = .{ @bitCast(string[0..half].*), @bitCast(string[last..][0..half].*) };
    to[0..half].* = @bitCast(ends[0]);
    to[last..][0..half].* = @bitCast(ends[1]);
    return @bitCast(ends);
}

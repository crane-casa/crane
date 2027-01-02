//! Which serialization a node has - HTML 13.3's fragment serialization
//! (markup.zig), in an HTML document, or DOM Parsing 5.2.1's XML one, in this
//! file. The XML writer's namespace stack and output belong to one operation,
//! and it reaches all DOM state through interfaces or owner-installed hooks.
const std = @import("std");
const runtime = @import("runtime");
const TombstoneGuard = @import("infra").tombstones.TombstoneGuard;
const interfaces = @import("interfaces");
const dom = @import("dom");
const markup = @import("markup.zig");

const html_ns = "http://www.w3.org/1999/xhtml";
const xml_ns = "http://www.w3.org/XML/1998/namespace";
const xmlns_ns = "http://www.w3.org/2000/xmlns/";

pub fn fragment(node: *runtime.Instance, force_html: bool) !runtime.DOMString {
    const allocator = node.ctx.allocator;
    return if (force_html or try isHtmlDocument(node)) markup.write(allocator, node, true, .none) else serialize(allocator, node, true, true);
}

/// HTML fragment serialization with its `serializableShadowRoots` and
/// `shadowRoots` inputs (getHTML): a shadow host's shadow root is serialized
/// as a declarative one when it is serializable and serializableShadowRoots
/// is true, or when shadowRoots names it.
pub fn fragmentWithShadowRoots(node: *runtime.Instance, serializable_shadow_roots: bool, shadow_roots: []const *runtime.Instance) !runtime.DOMString {
    return markup.write(node.ctx.allocator, node, true, .{ .serializable = serializable_shadow_roots, .listed = shadow_roots });
}

pub fn outer(node: *runtime.Instance) !runtime.DOMString {
    return outerWithShadowRoots(node, &.{});
}

/// `outer` with every shadow root `shadow_roots` names serialized as a
/// declarative one (HTML fragment serialization step 4's shadowRoots input):
/// DevTools' DOM.getOuterHTML with includeShadowDOM, which passes every
/// shadow root in the node (Blink's kIncludeAllShadowRootsForInspector).
pub fn outerWithShadowRoots(node: *runtime.Instance, shadow_roots: []const *runtime.Instance) !runtime.DOMString {
    const allocator = node.ctx.allocator;
    return if (try isHtmlDocument(node)) markup.write(allocator, node, false, .{ .listed = shadow_roots }) else serialize(allocator, node, false, true);
}

pub fn xml(allocator: std.mem.Allocator, node: *runtime.Instance) !runtime.DOMString {
    // HTML XMLSerializer.serializeToString: require well-formed is false.
    return serialize(allocator, node, false, false);
}

fn isHtmlDocument(node: *runtime.Instance) !bool {
    const document = if (try interfaces.Node.get_nodeType(node) == interfaces.Node.get_DOCUMENT_NODE()) node else (try interfaces.Node.get_ownerDocument(node)) orelse return false;
    return dom.document_internals.getDocumentType(document) == .html;
}

fn serialize(allocator: std.mem.Allocator, node: *runtime.Instance, children_only: bool, well_formed: bool) !runtime.DOMString {
    var writer = Writer{ .allocator = allocator, .well_formed = well_formed };
    defer writer.deinit();
    try writer.bind("xml", xml_ns);
    try writer.walk(node, children_only, null);
    return runtime.DOMString.initOwned(try writer.output.toOwnedSlice(writer.allocator));
}

fn same(a: ?[]const u8, b: ?[]const u8) bool {
    if (a) |left| return if (b) |right| std.mem.eql(u8, left, right) else false;
    return b == null;
}

fn optionalString(value: ?runtime.DOMString) ?[]const u8 {
    return if (value) |s| s.asSlice() else null;
}

fn nullable(value: []const u8) ?[]const u8 {
    return if (value.len == 0) null else value;
}

fn isVoid(name: []const u8) bool {
    return std.StaticStringMap(void).initComptime(.{
        .{ "area", {} },  .{ "base", {} }, .{ "basefont", {} }, .{ "bgsound", {} },
        .{ "br", {} },    .{ "col", {} },  .{ "embed", {} },    .{ "frame", {} },
        .{ "hr", {} },    .{ "img", {} },  .{ "input", {} },    .{ "keygen", {} },
        .{ "link", {} },  .{ "meta", {} }, .{ "param", {} },    .{ "source", {} },
        .{ "track", {} }, .{ "wbr", {} },
    }).has(name);
}

const Declaration = struct { prefix: []const u8, namespace: ?[]const u8 };

/// A prefix that stands for a namespace, and the two that it came before (places in `Writer.bindings`): the one of the same prefix, which it hides, and the one of the
/// same namespace.
const Binding = struct {
    prefix: []const u8,
    namespace: ?[]const u8,
    hides: ?usize,
    before: ?usize,
    is_hidden: bool = false,
};

/// What may be only once among an element's attributes.
const ExpandedName = struct {
    namespace: ?[]const u8,
    local: []const u8,

    const Context = struct {
        pub fn hash(_: Context, name: ExpandedName) u32 {
            return std.array_hash_map.hashString(name.local) ^ std.math.rotl(u32, std.array_hash_map.hashString(name.namespace orelse ""), 1);
        }

        pub fn eql(_: Context, a: ExpandedName, b: ExpandedName, _: usize) bool {
            return std.mem.eql(u8, a.local, b.local) and same(a.namespace, b.namespace);
        }
    };
};
const Names = std.ArrayHashMapUnmanaged(ExpandedName, void, ExpandedName.Context, true);

const Writer = struct {
    allocator: std.mem.Allocator,
    well_formed: bool,
    output: std.ArrayList(u8) = .empty,
    bindings: std.ArrayList(Binding) = .empty,
    /// The last of `bindings` with a prefix, and with a namespace ("" for none). An element may have any number of them, so none is looked for one by one.
    by_prefix: std.StringHashMapUnmanaged(usize) = .empty,
    by_namespace: std.StringHashMapUnmanaged(usize) = .empty,
    by_prefix_guard: TombstoneGuard = .{},
    by_namespace_guard: TombstoneGuard = .{},
    generated: std.ArrayList([]u8) = .empty,
    prefix_index: usize = 1,
    /// The containers whose children are being written, innermost last: the
    /// algorithm's recursion over children, kept on the heap (`walk`).
    open: std.ArrayList(Open) = .empty,

    /// One container whose children are being written: an element, or a
    /// document or fragment.
    const Open = struct {
        /// The next child to write; null once they are all written.
        next: ?*runtime.Instance,
        /// The namespace the children inherit ("context namespace").
        namespace: ?[]const u8,
        /// What closes it once its children are written.
        close: Close,
    };

    const Close = union(enum) {
        /// A document, a fragment, or the node a children-only walk starts at.
        none,
        /// An element's end tag, and its namespace scope.
        element: ElementEnd,
    };

    /// What an element's end tag needs once its children are written: its
    /// qualified name (`prefix` and `name` point into the strings kept here,
    /// or into the writer's or the element's own storage), and where its
    /// prefix scope began. The strings are freed when it closes.
    const ElementEnd = struct {
        allocator: std.mem.Allocator,
        local: runtime.DOMString,
        ns_string: ?runtime.DOMString,
        prefix_string: ?runtime.DOMString,
        prefix: ?[]const u8,
        name: []const u8,
        scope_start: usize,

        fn deinit(self: *ElementEnd) void {
            self.local.deinit(self.allocator);
            if (self.ns_string) |*str| str.deinit(self.allocator);
            if (self.prefix_string) |*str| str.deinit(self.allocator);
        }
    };

    fn deinit(self: *Writer) void {
        for (self.open.items) |*open| switch (open.close) {
            .element => |*end| end.deinit(),
            else => {},
        };
        self.open.deinit(self.allocator);
        self.output.deinit(self.allocator);
        self.bindings.deinit(self.allocator);
        self.by_prefix.deinit(self.allocator);
        self.by_namespace.deinit(self.allocator);
        for (self.generated.items) |s| self.allocator.free(s);
        self.generated.deinit(self.allocator);
    }

    fn add(self: *Writer, text: []const u8) !void {
        try self.output.appendSlice(self.allocator, text);
    }

    fn qualified(self: *Writer, prefix: ?[]const u8, name: []const u8) !void {
        if (prefix) |p| {
            try self.add(p);
            try self.add(":");
        }
        try self.add(name);
    }

    fn escaped(self: *Writer, text: []const u8, attribute_mode: bool) !void {
        if (self.well_formed and !xmlCharacters(text)) return error.InvalidStateError;
        var written: usize = 0;
        for (text, 0..) |character, position| {
            const replacement = switch (character) {
                '&' => "&amp;",
                '<' => "&lt;",
                // DOM Parsing's attribute-value note and WPT require '>' too.
                '>' => "&gt;",
                '"' => if (attribute_mode) "&quot;" else continue,
                '\t' => if (attribute_mode) "&#9;" else continue,
                '\n' => if (attribute_mode) "&#xA;" else continue,
                '\r' => if (attribute_mode) "&#xD;" else continue,
                else => continue,
            };
            try self.add(text[written..position]);
            try self.add(replacement);
            written = position + 1;
        }
        try self.add(text[written..]);
    }

    fn attribute(self: *Writer, prefix: ?[]const u8, name: []const u8, value: []const u8) !void {
        try self.add(" ");
        try self.qualified(prefix, name);
        try self.add("=\"");
        try self.escaped(value, true);
        try self.add("\"");
    }

    /// Write `root` - or, `children_only`, its children - with the children
    /// inherited `namespace`: XML serialization, whose steps recurse once per
    /// tree level, over an explicit stack of open containers instead (lane
    /// crash1 b2: a 100,000-deep tree overflowed the native stack in
    /// XMLSerializer, children -> node -> element -> children). The output is
    /// the recursion's, byte for byte. Firefox 159 serializes a 100,000-deep
    /// tree; Chrome 156 crashes; WebKit stops recursing at ContainerNode.cpp's
    /// cloneMaxDepth (1024). The spec sets no limit, so the whole tree, as
    /// Firefox.
    fn walk(self: *Writer, root: *runtime.Instance, children_only: bool, namespace: ?[]const u8) anyerror!void {
        if (children_only) try self.openChildren(root, namespace, .none) else try self.node(root, namespace);
        while (self.open.items.len != 0) {
            const top = &self.open.items[self.open.items.len - 1];
            if (top.next) |child| {
                top.next = try interfaces.Node.get_nextSibling(child);
                try self.node(child, top.namespace);
                continue;
            }
            var done = self.open.pop().?;
            switch (done.close) {
                .none => {},
                .element => |*end| {
                    defer end.deinit();
                    try self.add("</");
                    try self.qualified(end.prefix, end.name);
                    try self.add(">");
                    self.unbind(end.scope_start);
                },
            }
        }
    }

    /// Start writing `parent`'s children (with `close` once they are done):
    /// push it as an open container. XML element steps 18-19.
    fn openChildren(self: *Writer, parent: *runtime.Instance, namespace: ?[]const u8, close: Close) anyerror!void {
        var closing = close;
        errdefer switch (closing) {
            .element => |*end| end.deinit(),
            else => {},
        };
        const next = if (dom.template_contents.readTarget(parent)) |target| try interfaces.Node.get_firstChild(target) else null;
        try self.open.append(self.allocator, .{ .next = next, .namespace = namespace, .close = closing });
        closing = .none;
    }

    fn node(self: *Writer, value: *runtime.Instance, namespace: ?[]const u8) anyerror!void {
        const kind = try interfaces.Node.get_nodeType(value);
        if (kind == interfaces.Node.get_ELEMENT_NODE()) return self.element(value, namespace);
        if (kind == interfaces.Node.get_DOCUMENT_NODE() or kind == interfaces.Node.get_DOCUMENT_FRAGMENT_NODE()) {
            // XML Document step 1.
            if (self.well_formed and kind == interfaces.Node.get_DOCUMENT_NODE() and
                try interfaces.Document.get_documentElement(value) == null) return error.InvalidStateError;
            return self.openChildren(value, namespace, .none);
        }
        if (kind == interfaces.Node.get_ATTRIBUTE_NODE()) return;
        if (kind == interfaces.Node.get_DOCUMENT_TYPE_NODE()) return self.doctype(value);
        var data = try interfaces.CharacterData.get_data(value);
        defer data.deinit(value.ctx.allocator);
        const text = data.asSlice();
        switch (kind) {
            interfaces.Node.get_TEXT_NODE() => try self.escaped(text, false),
            interfaces.Node.get_CDATA_SECTION_NODE() => {
                try self.add("<![CDATA[");
                try self.add(text);
                try self.add("]]>");
            },
            interfaces.Node.get_COMMENT_NODE() => {
                // XML Comment step 1.
                if (self.well_formed and (!xmlCharacters(text) or
                    std.mem.indexOf(u8, text, "--") != null or std.mem.endsWith(u8, text, "-"))) return error.InvalidStateError;
                try self.add("<!--");
                try self.add(text);
                try self.add("-->");
            },
            interfaces.Node.get_PROCESSING_INSTRUCTION_NODE() => {
                var target = try interfaces.ProcessingInstruction.get_target(value);
                defer target.deinit(value.ctx.allocator);
                if (self.well_formed and (std.mem.indexOfScalar(u8, target.asSlice(), ':') != null or
                    std.ascii.eqlIgnoreCase(target.asSlice(), "xml") or !xmlCharacters(text) or
                    std.mem.indexOf(u8, text, "?>") != null)) return error.InvalidStateError;
                try self.add("<?");
                try self.add(target.asSlice());
                try self.add(" ");
                try self.add(text);
                try self.add("?>");
            },
            else => return error.TypeError,
        }
    }

    /// An element's start tag, and its children and end tag pushed for
    /// `walk` - its strings and namespace scope kept until its end tag.
    fn element(self: *Writer, value: *runtime.Instance, inherited: ?[]const u8) anyerror!void {
        const allocator = value.ctx.allocator;
        // Kept until the end tag (ElementEnd), unless no end tag is written.
        var end: ElementEnd = .{
            .allocator = allocator,
            .local = try interfaces.Element.get_localName(value),
            .ns_string = null,
            .prefix_string = null,
            .prefix = null,
            .name = "",
            .scope_start = self.bindings.items.len,
        };
        var end_owned = true;
        defer if (end_owned) end.deinit();
        end.ns_string = try interfaces.Element.get_namespaceURI(value);
        end.prefix_string = try interfaces.Element.get_prefix(value);
        const name = end.local.asSlice();
        const ns = optionalString(end.ns_string);
        var prefix = optionalString(end.prefix_string);
        var child_ns = inherited;
        const scope_start = end.scope_start;
        // The scope ends with the element's end tag (`walk`), or here when
        // none follows.
        var scope_kept = false;
        defer if (!scope_kept) {
            self.unbind(scope_start);
        };
        var default_ns: ?[]const u8 = null;
        var ignore_default = false;
        var declare: ?Declaration = null;

        // XML element steps 1 and 6–8: a scoped prefix map, recording xmlns.
        if (self.well_formed and !xmlLocalName(name)) return error.InvalidStateError;
        var index: usize = 0;
        while (dom.element_attributes.at(value, index)) |attr| : (index += 1) {
            if (!same(attr.namespace, xmlns_ns)) continue;
            if (attr.prefix == null) {
                default_ns = attr.value;
                continue;
            }
            if (std.mem.eql(u8, attr.value, xml_ns)) continue;
            const attr_ns = nullable(attr.value);
            if (!self.found(attr.local_name, attr_ns))
                try self.bind(attr.local_name, attr_ns);
        }
        // XML element steps 11–12: choose a prefix or a default declaration.
        // User ruling, 2026-10-20: follow Chrome's prefix handling,
        // dropping an explicit element prefix in the inherited default
        // namespace. Blink MarkupAccumulator::AppendStartTagOpen, step 11:
        // https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/core/editing/serializers/markup_accumulator.cc
        // https://wpt.fyi/results/domparsing/XMLSerializer-serializeToString.html?sha=0f26972422
        if (same(inherited, ns)) {
            // The same ruling defers changing explicit empty defaults.
            ignore_default = if (default_ns) |d| ns != null or !same(nullable(d), ns) else false;
            prefix = if (same(ns, xml_ns)) "xml" else null;
        } else if (prefix == null and default_ns != null and same(nullable(default_ns.?), ns)) {
            // All three browsers use a matching explicit default, even
            // when an ancestor also declared a prefix for this URI.
            // https://wpt.fyi/results/domparsing/XMLSerializer-serializeToString.html?sha=df642c4142
            child_ns = ns;
        } else {
            var candidate = self.preferred(prefix, ns);
            if (same(prefix, "xmlns")) {
                if (self.well_formed) return error.InvalidStateError;
                candidate = prefix;
            }
            if (candidate) |p| {
                prefix = p;
                if (default_ns) |d| {
                    if (!std.mem.eql(u8, d, xml_ns)) child_ns = nullable(d);
                }
            } else if (prefix) |p| {
                if (self.localPrefix(scope_start, p) != null) {
                    prefix = try self.generatePrefix(ns);
                } else try self.bind(p, ns);
                declare = .{ .prefix = prefix.?, .namespace = ns };
                if (default_ns) |d| child_ns = nullable(d);
            } else if (default_ns == null or !same(default_ns, ns)) {
                ignore_default = true;
                child_ns = ns;
                declare = .{ .prefix = "", .namespace = ns };
            } else child_ns = ns;
        }
        try self.add("<");
        try self.qualified(prefix, name);
        if (declare) |binding| try self.namespaceAttribute(binding);
        index = 0;
        var names: Names = .empty;
        defer names.deinit(self.allocator);
        while (dom.element_attributes.at(value, index)) |attr| : (index += 1) try self.xmlAttribute(&names, attr, scope_start, ignore_default);
        // XML element steps 14–17.
        const empty = (try interfaces.Node.get_firstChild(value)) == null;
        if (empty and (!same(ns, html_ns) or isVoid(name) or std.mem.eql(u8, name, "menuitem"))) {
            try self.add(if (same(ns, html_ns)) " />" else "/>");
            return;
        }
        try self.add(">");
        // Its children next, then its end tag (`walk`).
        end.prefix = prefix;
        end.name = name;
        end_owned = false;
        scope_kept = true;
        try self.openChildren(value, child_ns, .{ .element = end });
    }

    fn found(self: *Writer, prefix: []const u8, namespace: ?[]const u8) bool {
        const binding = self.localPrefix(0, prefix) orelse return false;
        return same(binding.namespace, namespace);
    }

    fn preferred(self: *Writer, prefix: ?[]const u8, namespace: ?[]const u8) ?[]const u8 {
        // Chrome and Firefox skip shadowed prefixes and choose the nearest
        // active binding. Safari also rejects the draft's stale mapping,
        // but redeclares it instead. Blink's NamespaceContext does this
        // with a prefix-to-URI map alongside its URI-to-prefix candidates.
        // https://wpt.fyi/results/domparsing/XMLSerializer-serializeToString.html?sha=df642c4142
        if (prefix) |own| if (self.localPrefix(0, own)) |binding| if (same(binding.namespace, namespace)) return binding.prefix;
        var next = self.by_namespace.get(namespace orelse "");
        while (next) |at| {
            const binding = &self.bindings.items[at];
            if (!binding.is_hidden) return binding.prefix;
            next = binding.before;
        }
        return null;
    }

    /// The binding of `prefix` in scope, where it is none before `start`.
    fn localPrefix(self: *const Writer, start: usize, prefix: []const u8) ?*const Binding {
        const at = self.by_prefix.get(prefix) orelse return null;
        return if (at >= start) &self.bindings.items[at] else null;
    }

    /// `prefix` stands for `namespace` from here on, until `unbind`. Both are BORROWED until then.
    fn bind(self: *Writer, prefix: []const u8, namespace: ?[]const u8) std.mem.Allocator.Error!void {
        try self.bindings.ensureUnusedCapacity(self.allocator, 1);
        self.by_prefix_guard.beforeInsert(&self.by_prefix);
        self.by_namespace_guard.beforeInsert(&self.by_namespace);
        try self.by_namespace.ensureUnusedCapacity(self.allocator, 1);
        const at = self.bindings.items.len;
        const of_prefix = try self.by_prefix.getOrPut(self.allocator, prefix);
        const hides = if (of_prefix.found_existing) of_prefix.value_ptr.* else null;
        if (hides) |hidden| self.bindings.items[hidden].is_hidden = true;
        of_prefix.value_ptr.* = at;
        const of_namespace = self.by_namespace.getOrPutAssumeCapacity(namespace orelse "");
        const before = if (of_namespace.found_existing) of_namespace.value_ptr.* else null;
        of_namespace.value_ptr.* = at;
        self.bindings.appendAssumeCapacity(.{ .prefix = prefix, .namespace = namespace, .hides = hides, .before = before });
    }

    /// The bindings from `start` on end, with their element.
    fn unbind(self: *Writer, start: usize) void {
        while (self.bindings.items.len > start) {
            const ended = self.bindings.pop().?;
            if (ended.hides) |hidden| {
                self.bindings.items[hidden].is_hidden = false;
                self.by_prefix.getPtr(ended.prefix).?.* = hidden;
            } else {
                _ = self.by_prefix.remove(ended.prefix);
                self.by_prefix_guard.noteRemoval(&self.by_prefix);
            }
            if (ended.before) |before| {
                self.by_namespace.getPtr(ended.namespace orelse "").?.* = before;
            } else {
                _ = self.by_namespace.remove(ended.namespace orelse "");
                self.by_namespace_guard.noteRemoval(&self.by_namespace);
            }
        }
    }

    fn generatePrefix(self: *Writer, namespace: ?[]const u8) ![]const u8 {
        // All three browsers avoid collisions. Chrome and Safari use nsN;
        // Firefox uses aN. The draft's unconditional nsN can emit duplicate
        // xmlns attributes. Blink's GeneratePrefix also skips bound names.
        // https://wpt.fyi/results/domparsing/XMLSerializer-serializeToString.html?sha=df642c4142
        while (true) {
            const prefix = try std.fmt.allocPrint(self.allocator, "ns{d}", .{self.prefix_index});
            errdefer self.allocator.free(prefix);
            self.prefix_index += 1;
            if (self.localPrefix(0, prefix) != null) {
                self.allocator.free(prefix);
                continue;
            }
            try self.generated.append(self.allocator, prefix);
            errdefer _ = self.generated.pop();
            try self.bind(prefix, namespace);
            return prefix;
        }
    }

    fn namespaceAttribute(self: *Writer, binding: Declaration) !void {
        try self.attribute(if (binding.prefix.len == 0) null else "xmlns", if (binding.prefix.len == 0) "xmlns" else binding.prefix, binding.namespace orelse "");
    }

    fn xmlAttribute(self: *Writer, names: *Names, attr: dom.element_attributes.Attribute, start: usize, ignore_default: bool) !void {
        // XML attributes steps 3.1–3.4: uniqueness by (namespace, local name).
        if (self.well_formed and (try names.getOrPut(self.allocator, .{ .namespace = attr.namespace, .local = attr.local_name })).found_existing) return error.InvalidStateError;
        var prefix: ?[]const u8 = null;
        if (attr.namespace) |ns| {
            prefix = self.preferred(attr.prefix, ns);
            if (std.mem.eql(u8, ns, xmlns_ns)) {
                // Steps 3.6.3: omit redundant declarations and reserved XML mappings.
                if (std.mem.eql(u8, attr.value, xml_ns) or (attr.prefix == null and ignore_default)) return;
                if (attr.prefix != null) {
                    const local = self.localPrefix(start, attr.local_name);
                    if ((local == null or !same(local.?.namespace, nullable(attr.value))) and self.found(attr.local_name, nullable(attr.value))) return;
                }
                // A default xmlns="" is a valid namespace undeclaration.
                // The empty-value prohibition is for namespace prefixes;
                // keeping a default declaration must not make XML fragment
                // serialization throw where the browsers serialize it.
                if (self.well_formed and (std.mem.eql(u8, attr.value, xmlns_ns) or (attr.prefix != null and attr.value.len == 0))) return error.InvalidStateError;
                if (same(attr.prefix, "xmlns")) prefix = "xmlns";
            } else if (prefix == null) {
                // All three keep an unused attribute prefix. For a prefix
                // bound by an ancestor to another URI, Chrome and Safari
                // generate nsN (Firefox aN), rather than rebinding it.
                // https://wpt.fyi/results/domparsing/XMLSerializer-serializeToString.html?sha=df642c4142
                if (attr.prefix != null and self.localPrefix(0, attr.prefix.?) == null) {
                    prefix = attr.prefix;
                    try self.bind(prefix.?, ns);
                } else prefix = try self.generatePrefix(ns);
                try self.namespaceAttribute(.{ .prefix = prefix.?, .namespace = ns });
            }
        }
        // Step 3.9: XML names are stricter than DOM's contemporary name rules.
        if (self.well_formed and (!xmlLocalName(attr.local_name) or (attr.namespace == null and std.mem.eql(u8, attr.local_name, "xmlns")))) return error.InvalidStateError;
        try self.attribute(prefix, attr.local_name, attr.value);
    }

    fn doctype(self: *Writer, value: *runtime.Instance) !void {
        var name = try interfaces.DocumentType.get_name(value);
        defer name.deinit(value.ctx.allocator);
        try self.add("<!DOCTYPE ");
        try self.add(name.asSlice());
        var public = try interfaces.DocumentType.get_publicId(value);
        defer public.deinit(value.ctx.allocator);
        var system = try interfaces.DocumentType.get_systemId(value);
        defer system.deinit(value.ctx.allocator);
        const p = public.asSlice();
        const s = system.asSlice();
        if (self.well_formed) {
            for (p) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, " \r\n-'()+,./:=?;!*#@$_%", c) == null) return error.InvalidStateError;
            if (!xmlCharacters(s) or (std.mem.indexOfScalar(u8, s, '\'') != null and std.mem.indexOfScalar(u8, s, '"') != null)) return error.InvalidStateError;
        }
        if (p.len != 0) {
            try self.add(" PUBLIC ");
            try self.identifier(p);
        }
        if (s.len != 0) {
            try self.add(if (p.len == 0) " SYSTEM " else " ");
            try self.identifier(s);
        }
        try self.add(">");
    }

    fn identifier(self: *Writer, text: []const u8) !void {
        const quote: []const u8 = if (std.mem.indexOfScalar(u8, text, '"') != null) "'" else "\"";
        try self.add(quote);
        try self.add(text);
        try self.add(quote);
    }
};

// XML 1.0 (Fifth Edition), productions Char, NameStartChar and NameChar.
fn xmlCharacters(text: []const u8) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var iterator = view.iterator();
    while (iterator.nextCodepoint()) |c| {
        if (!(c == 9 or c == 10 or c == 13 or (c >= 0x20 and c <= 0xd7ff) or
            (c >= 0xe000 and c <= 0xfffd) or c >= 0x10000)) return false;
    }
    return true;
}

fn xmlLocalName(text: []const u8) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var iterator = view.iterator();
    const first = iterator.nextCodepoint() orelse return false;
    if (!xmlNameStart(first)) return false;
    while (iterator.nextCodepoint()) |c| {
        if (!(xmlNameStart(c) or c == '-' or c == '.' or (c >= '0' and c <= '9') or
            c == 0xb7 or (c >= 0x300 and c <= 0x36f) or (c >= 0x203f and c <= 0x2040))) return false;
    }
    return true;
}

fn xmlNameStart(c: u21) bool {
    // Serialization forbids ':' in local names even though XML Name allows it.
    return (c >= 'A' and c <= 'Z') or c == '_' or (c >= 'a' and c <= 'z') or
        (c >= 0xc0 and c <= 0xd6) or (c >= 0xd8 and c <= 0xf6) or
        (c >= 0xf8 and c <= 0x2ff) or (c >= 0x370 and c <= 0x37d) or
        (c >= 0x37f and c <= 0x1fff) or (c >= 0x200c and c <= 0x200d) or
        (c >= 0x2070 and c <= 0x218f) or (c >= 0x2c00 and c <= 0x2fef) or
        (c >= 0x3001 and c <= 0xd7ff) or (c >= 0xf900 and c <= 0xfdcf) or
        (c >= 0xfdf0 and c <= 0xfffd) or (c >= 0x10000 and c <= 0xeffff);
}

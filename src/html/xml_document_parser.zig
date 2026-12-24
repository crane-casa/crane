//! HTML §14.2 "Parsing XML documents": the XML parser's tree builder.
//!
//! Spec: specs/whatwg/html.md §14.2; the XML itself is src/xml (XML 1.0
//! Fifth Edition, Namespaces in XML 1.0).
//!
//! `parseInto` runs the XML parser over a document's source and builds its
//! nodes into the Document it is given, as HTML §14.2 says an XML parser
//! does: elements made by "create an element" with the namespace and prefix
//! the source gives them (the equivalent of "create an element for a token"),
//! their attributes appended with theirs, each node made in the node
//! document of the node it is inserted into, and appended - not built aside
//! and attached - so insertion steps and mutation observers see each one.
//! A template's children go to its template contents.
//!
//! A page's parser waits (`PageInput`; GitHub #1201): at the end tag of a script that is on its way, or above which a style sheet is, it
//! stops, and reads on from there once the event loop has brought them (HTML §14.2, "Spin the event loop until the parser's Document has no
//! style sheet that is blocking scripts"). html.scripted_parser's DocumentParser drives it, as it does the HTML parser: one owner, one way to
//! wait, to be stopped and to be left.
//!
//! What happens on a well-formedness error is the caller's: DOMParser and a
//! navigation keep the tree built up to the error and insert the error
//! message block (`insertErrorMessageBlock`); XHR's document response
//! becomes null.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const xml = @import("xml");
const xml_document_encoding = @import("html_core").xml_document_encoding;
const engine = @import("engine");
const creation = @import("custom_elements/creation.zig");
const parser_ce = @import("custom_elements/parser.zig");
const script_execution = @import("script_execution.zig");
const script_element = @import("script_element.zig");
const scripted_parser = @import("scripted_parser.zig");
const invariant = @import("invariant");
const log = std.log.scoped(.xml_document_parser);

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

pub const Options = struct {
    /// HTML §14.2 "XML scripting support". Disabled for DOMParser and for
    /// XHR's document response: every script element the parser makes is
    /// then inert - parser-inserted and already started, as every browser
    /// leaves it (domparsing/DOMParser-parseFromString-xml-scripting-support-
    /// disabled.html, xhr/responseXML-xml-scripting-support-disabled.html).
    scripting: bool = false,
    /// The XML fragment parsing algorithm's context element's node
    /// document: the parse runs in a document of its own (step 3), and its
    /// elements share attribute blocks through the cache of the document
    /// they are for (dom.attribute_block_cache). Null: a document's parse,
    /// which shares through its own.
    fragment_context_document: ?*runtime.Instance = null,
};

/// A well-formedness error: where, and libxml2's words for what.
pub const Failure = struct {
    line: u32,
    column: u32,
    message_buffer: [256]u8 = undefined,
    message_len: usize = 0,

    pub fn message(self: *const Failure) []const u8 {
        return self.message_buffer[0..self.message_len];
    }

    fn from(failure: xml.Failure) Failure {
        var result: Failure = .{ .line = failure.position.line, .column = failure.position.column };
        const len = @min(failure.message.len, result.message_buffer.len);
        @memcpy(result.message_buffer[0..len], failure.message[0..len]);
        result.message_len = len;
        return result;
    }
};

/// Parse `source` (UTF-8) into `document`, which has no children yet.
/// Returns null when the source is a well-formed XML document, else its first
/// well-formedness or namespace well-formedness error - the nodes before it
/// built.
pub fn parseInto(document: *runtime.Instance, source: []const u8, options: Options) !?Failure {
    const allocator = document.ctx.allocator;
    var builder: Builder = .{
        .allocator = allocator,
        .document = document,
        .options = options,
        .attribute_run = if (options.fragment_context_document) |context_document| .begin(context_document, .fragment) else .begin(document, .document),
    };
    defer builder.deinit();
    var parser = xml.Parser.init(allocator, .{ .xhtml_entities = htmlNamedReference });
    defer parser.deinit();
    const failure = try parser.parse(source, &builder);
    return if (failure) |f| Failure.from(f) else null;
}

const htmlNamedReference = xml_document_encoding.htmlNamedReference;

const Open = struct {
    element: *runtime.Instance,
    /// An HTML or SVG script element, prepared at its end tag when the
    /// parser has XML scripting support.
    script: bool = false,
    /// Where its children go: the element, or a template's contents, which
    /// the template holds.
    target: *runtime.Instance,
    /// A page's: script can take the element out of the tree while the
    /// parser stands in it (WebKit's XMLDocumentParser m_currentNode is a
    /// RefPtr<ContainerNode>, and so is each of m_currentNodeStack).
    held: dom.node_holds.CountedRef = .{},
};

/// The sink the XML parser reports to (src/xml/parser.zig's interface).
const Builder = struct {
    allocator: std.mem.Allocator,
    document: *runtime.Instance,
    options: Options,
    stack: std.ArrayList(Open) = .empty,
    /// This parse's share in its document's attribute-block cache
    /// (dom.attribute_block_cache.Run); ended by the parse's entry point as
    /// it returns, a page's at its end.
    attribute_run: dom.element_attributes.ParserRun,
    /// The page that this parse is of; null for a parse in one call.
    page: ?*PageInput = null,

    fn deinit(self: *Builder) void {
        self.dropStack();
        self.stack.deinit(self.allocator);
        self.attribute_run.end();
    }

    fn dropStack(self: *Builder) void {
        while (self.stack.pop()) |open| {
            var held = open.held;
            held.release(open.element);
        }
    }

    /// Whether the parse is of a page that was left or stopped, by a script
    /// that ran since: nothing more of it is read.
    fn stopped(self: *Builder) bool {
        const page = self.page orelse return false;
        if (page.owner.isCurrent()) return false;
        page.parser.pause();
        return true;
    }

    fn parent(self: *const Builder) struct { element: *runtime.Instance, target: *runtime.Instance, document: *runtime.Instance } {
        if (self.stack.items.len == 0) return .{ .element = self.document, .target = self.document, .document = self.document };
        const open = self.stack.items[self.stack.items.len - 1];
        // The node document that the target has now: a script may have
        // adopted it.
        const base = dom.instance_bridge.getNodeBase(open.target).?;
        const document = if (base.documentIsLive()) base.documentInstance() else null;
        return .{ .element = open.element, .target = open.target, .document = document orelse self.document };
    }

    /// Append `node`, which nothing else holds yet, to the current parent;
    /// when that fails, it is destroyed.
    fn insert(self: *Builder, node: *runtime.Instance) !void {
        _ = interfaces.Node.call_appendChild(self.parent().target, node) catch |err| {
            dom.node_creation.destroyUninserted(node);
            return err;
        };
    }

    pub fn doctype(self: *Builder, name: []const u8, public_id: []const u8, system_id: []const u8) !void {
        if (self.stopped()) return;
        const node = try interfaces.DocumentType.init(self.allocator, self.document.ctx);
        dom.node_creation.setDoctypeIds(node, name, public_id, system_id);
        dom.node_document.set(node, self.document) catch |err| {
            dom.node_creation.destroyUninserted(node);
            return err;
        };
        try self.insert(node);
        dom.document_internals.setDoctype(self.document, node);
    }

    pub fn startElement(self: *Builder, name: xml.Name, attributes: []const xml.Attribute) !void {
        if (self.stopped()) return;
        const at = self.parent();
        // "Create an element for a token", in XML's terms: the token's is
        // attribute (no namespace) is its is value, and one with a
        // customelementregistry attribute has no registry (as in the HTML
        // parser: parser_ce.hasRegistryAttribute; GitHub #1202).
        var is_value: ?[]const u8 = null;
        var registry: dom.custom_elements.RegistrySelection = .default;
        for (attributes) |attr| {
            if (attr.name.namespace != null) continue;
            if (std.mem.eql(u8, attr.name.local, "is")) is_value = attr.value;
            if (std.mem.eql(u8, attr.name.local, "customelementregistry")) registry = .{ .explicit = null };
        }
        const scope = try parser_ce.Scope.beginWithRegistry(at.document, name.local, name.namespace, is_value, false, registry);
        defer scope.end();
        const element = try creation.create(.{
            .document = at.document,
            .local_name = name.local,
            .namespace = name.namespace,
            .prefix = name.prefix,
            .is_value = is_value,
            .synchronous = scope.synchronous,
            .registry = registry,
        });
        const script = isScript(name);
        if (script) {
            // HTML §14.2: "When an XML parser with XML scripting support
            // enabled creates a script element, it must have its parser
            // document set and its force async set to false."
            dom.script_elements.markParserInserted(element, at.document);
            // XML scripting support disabled: the parser's script elements
            // never run, wherever they are later inserted, adopted or
            // cloned to.
            if (!self.options.scripting) dom.script_elements.markAlreadyStarted(element);
        }
        // A page's elements are its parser's: what an element type does then,
        // it does as for the HTML parser (createParserElement's steps).
        if (self.page) |page| ByParser.of(name).created(element, name.local, page);
        // "Append each attribute" at once, the list from this parse's
        // shared blocks (dom.element_attributes.setParsed; lane nd2 batch 4).
        if (attributes.len != 0) {
            var stack: [16]dom.element_attributes.Attribute = undefined;
            const on_heap = attributes.len > stack.len;
            const converted = if (on_heap) self.allocator.alloc(dom.element_attributes.Attribute, attributes.len) catch |err| {
                dom.node_creation.destroyUninserted(element);
                return err;
            } else stack[0..attributes.len];
            defer if (on_heap) self.allocator.free(converted);
            for (attributes, converted) |attr, *out| out.* = .{
                .namespace = attr.name.namespace,
                .prefix = attr.name.prefix,
                .local_name = attr.name.local,
                .value = attr.value,
            };
            dom.element_attributes.setParsed(element, converted, self.attribute_run.blocks()) catch |err| {
                dom.node_creation.destroyUninserted(element);
                return err;
            };
        }
        if (self.page) |page| ByParser.of(name).attributed(element, page);
        try self.insert(element);
        const target = try dom.template_contents.insertionTarget(element);
        const open = try self.stack.addOne(self.allocator);
        open.* = .{ .element = element, .script = script and self.options.scripting, .target = target };
        if (self.page != null) open.held.take(element, dom.instance_bridge.getNodeBase(element));
    }

    pub fn endElement(self: *Builder, name: xml.Name) !void {
        if (self.stopped()) return;
        var open = self.stack.pop().?;
        defer open.held.release(open.element);
        if (self.page != null) self.finished(open.element, .of(name), name.local);
        if (open.script) try self.runScript(open.element);
    }

    /// The parser has all of `element`'s children (dom.finish_parsing_children).
    fn finished(self: *Builder, element: *runtime.Instance, by_parser: ByParser, local: []const u8) void {
        // HTML 13.2.4.3: "When the current node is removed from the stack of
        // open elements, process internal resource links".
        if (dom.document_rendering.hasExpectLinks(self.document)) {
            if (interfaces.Node.get_ownerDocument(element) catch null) |document| dom.document_rendering.processInternalResourceLinks(document, element);
        }
        by_parser.popped(element, local);
    }

    /// HTML §14.2, a script element's end tag with XML scripting support:
    /// "the user agent must perform a microtask checkpoint, and then prepare
    /// the script element. If this causes there to be a pending
    /// parsing-blocking script", block the parser until it is ready, then
    /// execute it. A page's parser then stops here, and reads on when its
    /// owner tells it to (`PageInput`).
    fn runScript(self: *Builder, element: *runtime.Instance) !void {
        const document = self.document;
        const nesting = if (self.page) |page| page.owner.scriptNestingLevel() else null;
        if (nesting) |level| level.* += 1;
        defer if (nesting) |level| {
            level.* -= 1;
        };
        // Trusted Types 4.1.2.6: the script text is its child text content.
        try dom.script_elements.setScriptTextToChildTextContent(self.allocator, element);
        if (isSvgElement(element)) {
            script_execution.processSvgScriptElement(self.allocator, element);
            return;
        }
        const realm = document.ctx;
        if (realm.agent) |agent| {
            if (realm.hasEngine() and !engine.hasRunningScript(agent)) engine.performMicrotaskCheckpoint(agent) catch {};
        }
        if (self.stopped()) return;
        _ = script_execution.prepareParsersScriptElement(self.allocator, element, if (self.page != null) .waits else .blocks) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
        if (self.stopped()) return;
        while (script_execution.pendingParsingBlockingScript(document) != null) {
            if (!script_execution.executePendingParserBlockingScript(self.allocator, document)) {
                if (self.page) |page| page.parser.pause();
                break;
            }
            if (self.stopped()) return;
        }
    }

    pub fn text(self: *Builder, data: []const u8) !void {
        if (self.stopped()) return;
        const node = try interfaces.Document.call_createTextNode(self.parent().document, runtime.DOMString.initInterned(data));
        try self.insert(node);
    }

    pub fn cdata(self: *Builder, data: []const u8) !void {
        if (self.stopped()) return;
        const node = try interfaces.Document.call_createCDATASection(self.parent().document, runtime.DOMString.initInterned(data));
        try self.insert(node);
    }

    pub fn comment(self: *Builder, data: []const u8) !void {
        if (self.stopped()) return;
        const node = try interfaces.Document.call_createComment(self.parent().document, runtime.DOMString.initInterned(data));
        try self.insert(node);
    }

    pub fn processingInstruction(self: *Builder, target: []const u8, data: []const u8) !void {
        if (self.stopped()) return;
        const node = try interfaces.Document.call_createProcessingInstruction(self.parent().document, runtime.DOMString.initInterned(target), runtime.DOMString.initInterned(data));
        // An xml-stylesheet instruction of the page blocks scripts, as a link
        // that the parser made.
        if (self.page != null) dom.style_sheet_owners.instructionCreatedByParser(node);
        try self.insert(node);
    }
};

/// What an element type does when the parser of its page makes it, and when
/// that parser has its children: the steps that the HTML parser's adapter
/// takes (parser_script_execution), for the same types.
const ByParser = struct {
    html: bool,
    /// A style element of HTML or SVG, or an HTML link.
    sheet: bool,
    style: bool,

    fn of(name: xml.Name) ByParser {
        const ns = name.namespace orelse return .{ .html = false, .sheet = false, .style = false };
        const html = std.mem.eql(u8, ns, html_namespace);
        const style = std.mem.eql(u8, name.local, "style") and (html or std.mem.eql(u8, ns, svg_namespace));
        return .{ .html = html, .style = style, .sheet = style or (html and std.mem.eql(u8, name.local, "link")) };
    }

    /// Before its attributes.
    fn created(self: ByParser, element: *runtime.Instance, local: []const u8, page: *PageInput) void {
        if (std.mem.eql(u8, local, "script")) {
            // Where its text starts, for its errors and a CSP violation.
            const place = page.parser.place();
            if (dom.script_elements.svgFlags(element)) |flags| {
                flags.start = .{ .line = place.line, .column = place.column };
            } else if (script_element.of(element)) |state| state.start = .{ .line = place.line, .column = place.column };
        }
        if (self.html and dom.finish_parsing_children.hasSteps(local)) dom.finish_parsing_children.createdByParser(element, local);
    }

    /// After them, before it is inserted.
    fn attributed(self: ByParser, element: *runtime.Instance, page: *PageInput) void {
        if (!self.sheet) return;
        const start: ?dom.style_sheet_owners.Position = if (self.style) start: {
            const place = page.parser.place();
            break :start .{ .line = place.line, .column = place.column };
        } else null;
        dom.style_sheet_owners.createdByParser(element, start);
    }

    fn popped(self: ByParser, element: *runtime.Instance, local: []const u8) void {
        if (self.style) dom.style_sheet_owners.poppedByParser(element);
        if (self.html and dom.finish_parsing_children.hasSteps(local)) dom.finish_parsing_children.finishedParsingChildren(element, local);
    }
};

/// The parse of a page over time. Its owner, the document's parser, has it in
/// place of the characters that the tokenizer reads, and tells it when to go
/// on (`proceed`): at first, and each time what it waited for has come. The
/// XML parser stands between two things of the document then, and the open
/// elements are held, and named to the collector as the HTML parser's are
/// (`trace`).
pub const PageInput = struct {
    owner: *scripted_parser.DocumentParser,
    /// The document's characters. OWNED.
    source: []u8,
    parser: xml.Parser,
    builder: Builder,
    /// `proceed` is under way.
    reading: bool = false,

    /// Takes `source`, which is of `owner`'s allocator, whether it succeeds
    /// or not.
    pub fn create(owner: *scripted_parser.DocumentParser, source: []u8, options: Options) !*PageInput {
        const allocator = owner.allocator;
        errdefer allocator.free(source);
        const self = try allocator.create(PageInput);
        errdefer allocator.destroy(self);
        self.* = .{
            .owner = owner,
            .source = source,
            .parser = .init(allocator, .{ .xhtml_entities = htmlNamedReference }),
            .builder = .{
                .allocator = allocator,
                .document = owner.document,
                .options = options,
                .attribute_run = .begin(owner.document, .document),
                .page = self,
            },
        };
        errdefer self.parser.deinit();
        errdefer self.builder.deinit();
        try self.parser.begin(source);
        return self;
    }

    pub fn destroy(self: *PageInput) void {
        const allocator = self.owner.allocator;
        invariant.assert(!self.reading, @src());
        self.builder.deinit();
        self.parser.deinit();
        allocator.free(self.source);
        allocator.destroy(self);
    }

    /// Read on until a script that the parser has to wait for, or the end of
    /// the document: whether it is reached. One that is not well-formed ends
    /// where it stops being so, with the message block. The caller protects
    /// the owner: scripts run.
    pub fn proceed(self: *PageInput) !bool {
        // A script of this call asked for more: this call goes on.
        if (self.reading) return false;
        self.reading = true;
        defer self.reading = false;
        const failure = switch (try self.parser.proceed(&self.builder)) {
            .paused => {
                // Stopped in the middle: `abort` left the elements to this call.
                if (!self.owner.isCurrent()) self.builder.dropStack();
                return false;
            },
            .ended => null,
            .failed => |failure| Failure.from(failure),
        };
        self.finishOpenElements();
        if (failure) |found| if (self.owner.isCurrent()) insertErrorMessageBlock(self.builder.document, found) catch |err| log.debug("no error message block: {}", .{err});
        return true;
    }

    /// "Abort a parser" step 4: "Pop all the nodes off the stack of open
    /// elements."
    pub fn abort(self: *PageInput) void {
        if (!self.reading) self.finishOpenElements();
    }

    fn finishOpenElements(self: *PageInput) void {
        while (self.builder.stack.pop()) |last| {
            var open = last;
            defer open.held.release(open.element);
            const name: xml.Name = nameOf(open.element);
            self.builder.finished(open.element, .of(name), name.local);
        }
    }

    /// The open elements, for the document's trace (DocumentParser.traceHeldNodes).
    pub fn trace(self: *const PageInput, tracer: *engine.Tracer) void {
        var previous: ?*dom.NodeBase = null;
        for (self.builder.stack.items) |open| {
            const base = open.held.base orelse continue;
            defer previous = base;
            // In the tree of the one before, which is named.
            if (previous != null and base.parent_node == previous) continue;
            dom.wrapper_tracing.traceHeld(base, tracer);
        }
    }
};

/// The name of an element that is there: BORROWED from it.
fn nameOf(element: *runtime.Instance) xml.Name {
    const view = dom.element_data.of(element).?;
    return .{ .qualified = view.name.local_name, .prefix = null, .local = view.name.local_name, .namespace = view.name.namespace_uri };
}

fn isSvgElement(element: *runtime.Instance) bool {
    var ns = (interfaces.Element.get_namespaceURI(element) catch return false) orelse return false;
    defer ns.deinit(element.ctx.allocator);
    return std.mem.eql(u8, ns.asSlice(), svg_namespace);
}

/// An HTML script element or an SVG one.
fn isScript(name: xml.Name) bool {
    const ns = name.namespace orelse return false;
    if (!std.mem.eql(u8, name.local, "script")) return false;
    return std.mem.eql(u8, ns, html_namespace) or std.mem.eql(u8, ns, svg_namespace);
}

// ---------------------------------------------------------------------------
// HTML §14.4 "Parsing XML fragments"

/// The XML fragment parsing algorithm given the element `context` and the
/// string `input`: a DocumentFragment in context's node document holding
/// what `input` parses to inside context's start and end tags, with the
/// namespace prefixes and default namespace in scope on context declared.
/// A well-formedness error is a "SyntaxError" DOMException (step 7).
pub fn parseFragment(context: *runtime.Instance, input: []const u8) !*runtime.Instance {
    const allocator = context.ctx.allocator;
    var markup: std.ArrayList(u8) = .empty;
    defer markup.deinit(allocator);
    // Step 4: context's start tag, declaring every namespace prefix in scope
    // on it in the DOM, and the default namespace.
    var qualified = try interfaces.Element.get_localName(context);
    defer qualified.deinit(allocator);
    var prefix = try interfaces.Element.get_prefix(context);
    defer if (prefix) |*p| p.deinit(allocator);
    try markup.append(allocator, '<');
    if (prefix) |p| try markup.print(allocator, "{s}:", .{p.asSlice()});
    try markup.appendSlice(allocator, qualified.asSlice());
    var scope = try namespacesInScope(allocator, context);
    defer scope.deinit(allocator);
    for (scope.items) |binding| {
        const uri = binding.uri orelse continue;
        if (binding.prefix) |p| {
            try markup.print(allocator, " xmlns:{s}=\"", .{p});
        } else try markup.appendSlice(allocator, " xmlns=\"");
        try appendEscaped(&markup, allocator, uri);
        try markup.append(allocator, '"');
    }
    try markup.append(allocator, '>');
    // Step 5: input.
    try markup.appendSlice(allocator, input);
    // Step 6: context's end tag.
    try markup.appendSlice(allocator, "</");
    if (prefix) |p| try markup.print(allocator, "{s}:", .{p.asSlice()});
    try markup.appendSlice(allocator, qualified.asSlice());
    try markup.append(allocator, '>');

    // Step 3: a new XML parser, with a document of its own. Its script
    // elements are already started (HTML §14.2: "If the parser was created as
    // part of the XML fragment parsing algorithm").
    const document = try interfaces.Document.init(allocator, context.ctx);
    defer dom.node_creation.destroyUninserted(document);
    try dom.document_internals.setDocumentType(document, .xml);
    // Step 7: a well-formedness or namespace well-formedness error.
    if (try parseInto(document, markup.items, .{ .scripting = false, .fragment_context_document = try interfaces.Node.get_ownerDocument(context) }) != null) return error.SyntaxError;
    // Step 8 holds by construction: input sits inside the root's tags.
    const root = (try interfaces.Document.get_documentElement(document)) orelse return error.SyntaxError;
    // Steps 10-12: a fragment in context's node document, and newChildren -
    // the root's children - appended to it in tree order.
    const owner = (try interfaces.Node.get_ownerDocument(context)) orelse return error.InvalidStateError;
    const fragment = try interfaces.Document.call_createDocumentFragment(owner);
    errdefer dom.node_creation.destroyUninserted(fragment);
    while (try interfaces.Node.get_firstChild(root)) |child| {
        _ = try interfaces.Node.call_appendChild(fragment, child);
    }
    // The elements take the context's custom element registry, as the HTML
    // fragment parser's create-for-token step 6 gives them the intended
    // parent's. Browser behaviour where the XML text is silent: WebKit's
    // XMLDocumentParser parses straight into the context's fragment, and
    // Chrome 154 and Safari 27 pass
    // custom-elements/registries/scoped-registry-initialize.html 27/27
    // (wpt.fyi). Building in a document of our own and adopting would leave a
    // scoped registry's elements with none (DOM adopt sets the effective
    // global registry, null for a scoped one).
    if (try interfaces.Element.get_customElementRegistry(context)) |registry| {
        try assignRegistry(fragment, registry);
    }
    return fragment;
}

/// Give every element under `root` (not template contents, which are inert
/// and look up no registry) `registry`. Iterative preorder: a deeply nested
/// fragment costs no native stack.
fn assignRegistry(root: *runtime.Instance, registry: *runtime.Instance) !void {
    var cursor = try interfaces.Node.get_firstChild(root);
    while (cursor) |current| {
        if (current.stateAs(interfaces.Element.State) != null) {
            try dom.custom_elements.setElementRegistry(current, registry);
        }
        if (try interfaces.Node.get_firstChild(current)) |first| {
            cursor = first;
            continue;
        }
        var node = current;
        cursor = null;
        while (node != root) {
            if (try interfaces.Node.get_nextSibling(node)) |next| {
                cursor = next;
                break;
            }
            node = (try interfaces.Node.get_parentNode(node)) orelse break;
        }
    }
}

const ScopeBinding = struct { prefix: ?[]const u8, uri: ?[]const u8 };

/// The namespace prefixes, and the default namespace, DOM's "locate a
/// namespace" finds for `element`: from the element out through its
/// ancestors, the nearest declaration of each - an element's own prefix and
/// namespace, or its xmlns attributes. Borrowed from the elements.
fn namespacesInScope(allocator: std.mem.Allocator, element: *runtime.Instance) !std.ArrayList(ScopeBinding) {
    var bindings: std.ArrayList(ScopeBinding) = .empty;
    errdefer bindings.deinit(allocator);
    var current: ?*runtime.Instance = element;
    while (current) |node| : (current = try interfaces.Node.get_parentElement(node)) {
        if (dom.node_creation.elementNames(node)) |names| {
            if (names.namespace) |ns| try bind(&bindings, allocator, elementPrefix(node), ns);
        }
        var i: usize = 0;
        while (dom.element_attributes.at(node, i)) |attr| : (i += 1) {
            const ns = attr.namespace orelse continue;
            if (!std.mem.eql(u8, ns, xml.xmlns_namespace)) continue;
            if (attr.prefix) |p| {
                if (std.mem.eql(u8, p, "xmlns")) try bind(&bindings, allocator, attr.local_name, if (attr.value.len == 0) null else attr.value);
            } else if (std.mem.eql(u8, attr.local_name, "xmlns")) {
                try bind(&bindings, allocator, null, if (attr.value.len == 0) null else attr.value);
            }
        }
    }
    return bindings;
}

fn elementPrefix(element: *runtime.Instance) ?[]const u8 {
    const names = dom.node_creation.elementNames(element) orelse return null;
    return names.prefix;
}

/// Record `prefix` -> `uri` unless a nearer element bound `prefix` already.
/// The xml and xmlns prefixes are never declared.
fn bind(bindings: *std.ArrayList(ScopeBinding), allocator: std.mem.Allocator, prefix: ?[]const u8, uri: ?[]const u8) !void {
    if (prefix) |p| if (std.mem.eql(u8, p, "xml") or std.mem.eql(u8, p, "xmlns")) return;
    for (bindings.items) |existing| {
        if (existing.prefix == null and prefix == null) return;
        if (existing.prefix != null and prefix != null and std.mem.eql(u8, existing.prefix.?, prefix.?)) return;
    }
    try bindings.append(allocator, .{ .prefix = prefix, .uri = uri });
}

/// `value` as attribute value text: '&', '<' and '"' escaped.
fn appendEscaped(out: *std.ArrayList(u8), allocator: std.mem.Allocator, value: []const u8) !void {
    for (value) |b| switch (b) {
        '&' => try out.appendSlice(allocator, "&amp;"),
        '<' => try out.appendSlice(allocator, "&lt;"),
        '"' => try out.appendSlice(allocator, "&quot;"),
        else => try out.append(allocator, b),
    };
}

// ---------------------------------------------------------------------------
// Bytes to characters

pub const Decoded = xml_document_encoding.Decoded;
pub const decodeBytes = xml_document_encoding.decodeBytes;

// ---------------------------------------------------------------------------
// The error document

/// The error message block Chrome and Safari put in a document whose XML
/// is not well-formed, where the tree built up to the error stays.
///
/// Golden rule 2, a 2-1 split: HTML's DOMParser.parseFromString step 4 (and
/// Firefox) make a document holding only `<parsererror xmlns=
/// "http://www.mozilla.org/newlayout/xml/parsererror.xml">`. Chrome and
/// Safari keep the partial tree and insert this XHTML block as the document
/// element's first child; with no document element they make html and body
/// to hold it, and an SVG root moves into such a body after it (WebKit
/// Source/WebCore/xml/XMLErrors.cpp and Blink
/// third_party/blink/renderer/core/xml/parser/xml_errors.cc,
/// XMLErrors::insertErrorMessageBlock; createXHTMLParserErrorHeader).
/// wpt.fyi (cc74d2669f): Chrome and Safari fail, as Crane does, the four
/// "Should return an error document ..." subtests of
/// domparsing/DOMParser-parseFromString-xml.html and the four of
/// domparsing/DOMParser-xml-character-entities.html, which assert the spec's
/// shape; all three pass DOMParser-parseFromString-xml-parsererror.html.
pub fn insertErrorMessageBlock(document: *runtime.Instance, failure: Failure) !void {
    var holder = try interfaces.Document.get_documentElement(document);
    if (holder == null) {
        const root = try makeHtml(document, "html");
        try append(document, root);
        const body = try makeHtml(document, "body");
        try append(root, body);
        holder = body;
    } else if (try isSvgRoot(holder.?)) {
        const svg = holder.?;
        const root = try makeHtml(document, "html");
        const head = try makeHtml(document, "head");
        try append(root, head);
        const style = try makeHtml(document, "style");
        try append(head, style);
        try appendText(style, "html, body { height: 100% } parsererror + svg { width: 100%; height: 100% }");
        const body = try makeHtml(document, "body");
        try append(root, body);
        // The svg moves in two calls: held across them, it never counts zero
        // between its removal and its insertion (refcount step 7's
        // prerequisite (b), H-RC8-XML-MOVEHOLD).
        var moved: dom.node_holds.CountedRef = .{};
        moved.take(svg, dom.instance_bridge.getNodeBase(@ptrCast(svg)));
        defer moved.release(svg);
        _ = try interfaces.Node.call_removeChild(document, svg);
        try append(body, svg);
        try append(document, root);
        holder = body;
    }

    // createXHTMLParserErrorHeader.
    const report = try makeHtml(document, "parsererror");
    errdefer dom.node_creation.destroyUninserted(report);
    try setStyle(report, "display: block; white-space: pre; border: 2px solid #c77; padding: 0 1em 0 1em; margin: 1em; background-color: #fdd; color: black");
    const heading = try makeHtml(document, "h3");
    try append(report, heading);
    try appendText(heading, "This page contains the following errors:");
    const fixed = try makeHtml(document, "div");
    try setStyle(fixed, "font-family:monospace;font-size:12px");
    try append(report, fixed);
    // XMLErrors::appendErrorMessage: "<type> on line <L> at column <C>:
    // <message>", libxml2's message ending in a newline.
    var buffer: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, "error on line {d} at column {d}: {s}\n", .{ failure.line, failure.column, failure.message() }) catch &buffer;
    try appendText(fixed, line);
    const trailer = try makeHtml(document, "h3");
    try append(report, trailer);
    try appendText(trailer, "Below is a rendering of the page up to the first error.");

    const first = try interfaces.Node.get_firstChild(holder.?);
    _ = try interfaces.Node.call_insertBefore(holder.?, report, first);
}

fn makeHtml(document: *runtime.Instance, local_name: []const u8) !*runtime.Instance {
    return creation.create(.{ .document = document, .local_name = local_name, .namespace = html_namespace });
}

fn append(parent_node: *runtime.Instance, child: *runtime.Instance) !void {
    _ = interfaces.Node.call_appendChild(parent_node, child) catch |err| {
        if (try interfaces.Node.get_parentNode(child) == null) dom.node_creation.destroyUninserted(child);
        return err;
    };
}

fn appendText(parent_node: *runtime.Instance, data: []const u8) !void {
    const document = (try interfaces.Node.get_ownerDocument(parent_node)).?;
    const node = try interfaces.Document.call_createTextNode(document, runtime.DOMString.initInterned(data));
    try append(parent_node, node);
}

fn setStyle(element: *runtime.Instance, value: []const u8) !void {
    try dom.element_attributes.append(element, .{ .namespace = null, .prefix = null, .local_name = "style", .value = value });
}

fn isSvgRoot(element: *runtime.Instance) !bool {
    var ns = (try interfaces.Element.get_namespaceURI(element)) orelse return false;
    defer ns.deinit(element.ctx.allocator);
    return std.mem.eql(u8, ns.asSlice(), svg_namespace);
}

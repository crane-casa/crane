//! The HTML parser's DOM construction site for the parses no script runs in - the HTML
//! fragment parsing algorithm (innerHTML, outerHTML, insertAdjacentHTML,
//! createContextualFragment, setHTML/setHTMLUnsafe) and DOMParser (lane parse2, GitHub #651
//! B3, [rulings parse2-1, parse2-9]).
//!
//! HTML's tree construction builds the DOM itself: "create an element for a token", "insert
//! an element at the adjusted insertion location", "insert a character" act on DOM nodes as
//! the tree builder meets each token. Crane's parser built a tree of its own on these paths
//! and converted it into DOM nodes after the whole parse (dom_parser's conversion pass),
//! running create-an-element's steps out of their order - step 15's form association after
//! the whole tree - and spending a second walk no browser spends: Blink's and WebKit's
//! HTMLConstructionSite create and insert DOM nodes as the tree builder goes
//! (HTMLConstructionSite::InsertHTMLElement, AttachOrFosterParent), and so does Gecko's tree
//! builder on the main thread (nsHtml5TreeBuilder with an nsHtml5OplessBuilder: the
//! `if (mBuilder)` branches of createElement, appendElement, appendCharacters).
//!
//! The site hears the tree builder's DOM adapter callbacks and makes each DOM node when the
//! tree builder makes its tree node, inserting it where the tree builder inserts it. No
//! script runs during these parses - the fragment case creates custom elements undefined
//! (create-an-element step 17), DOMParser's document has scripting disabled - so the tree
//! builder's tree and the DOM never differ, and the site reads positions (the reference
//! child, the template a node goes into) from the tree. An element is made through the
//! parser's one copy of create-an-element's steps (parser_script_execution
//! .createParserElement), which the live parser's adapter uses too.
//!
//! What it does that the conversion did not: create-an-element runs at the tree builder's
//! creation point (the spec's), so step 15 associates a form control with the form pointer's
//! form as it is created, with its intended parent; a declarative shadow root is attached at
//! its template's start tag ("in head", template start tag, step 7.11) and its contents go
//! into it as they are parsed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html_core = @import("html_core");
const TreeBuilder = html_core.parser.TreeBuilder;
const TreeNode = html_core.parser.TreeNode;
const parser_script_execution = @import("parser_script_execution.zig");
const parser_mutation = @import("parser_dom_mutation.zig");
const node_document = dom.node_document;
const document_internals = dom.document_internals;

pub const Site = struct {
    ctx: runtime.Context,
    /// The node document of a node whose intended parent gives none: the parse's own (the
    /// fragment's node document, or the parsed Document).
    document: *runtime.Instance,
    /// The tree builder's root - its document node for a document parse, the fragment
    /// case's root `html` element otherwise - and the DOM node it stands for: the Document,
    /// or the DocumentFragment the fragment parsing algorithm returns the children of.
    root: *TreeNode,
    root_node: *runtime.Instance,
    /// The tree builder's document node. In a fragment parse it is the parent of the
    /// root, in the parser's own document, which the fragment never shows: what the tree
    /// builder puts there (a comment after the body) makes no DOM node.
    builder_document: *TreeNode,
    /// The registry the root's children are created with: the context element's (or the
    /// shadow root's) for a fragment, null for a template's contents and an inert build,
    /// the document's own for a document.
    root_registry: dom.custom_elements.RegistrySelection,
    /// The parser has a fragment context element: it never executes script to create an
    /// element (create-an-element step 17).
    fragment_case: bool,
    /// HTML "parser scripting mode" Fragment (createContextualFragment, setHTMLUnsafe's
    /// runScripts): a script is left to run when it is inserted; Inert (every other parse
    /// here): every script is already started.
    fragment_scripts: bool = false,
    /// The parse is a document's (DOMParser): the html element it appends to the Document is
    /// its document element, the doctype its doctype.
    is_document: bool,
    attribute_run: ?*dom.element_attributes.ParserRun,
    /// The first error a callback met (they return nothing): the parse fails with it.
    failed: ?anyerror = null,

    /// Hear the tree builder's DOM adapter callbacks. Not its "inserted" callback: the tree
    /// builder then keeps deciding insertion locations on its own tree, as no script can
    /// move a node here (and applies a sanitizer's element actions there: the lesson on the
    /// parser's two DOM paths).
    pub fn attach(self: *Site, builder: *TreeBuilder) void {
        self.root.dom_node = self.root_node;
        self.root.dom_generation = runtime.SlabAllocator.generationOf(self.root_node);
        builder.setDomAdapterCallbacks(self, &onNodeCreated, &onChildAppended, &onTextChanged);
        builder.setDomAdapterAttributeCallback(&onAttributeAdded);
        builder.dom_adapter_on_removed = &onRemoved;
        builder.dom_adapter_on_children_finished = &onChildrenFinished;
        builder.dom_adapter_attach_declarative_shadow = &attachDeclarativeShadow;
        if (self.is_document) builder.setDomAdapterModeCallback(&onModeSet);
    }

    /// The parse is over: a DOM node the site made for a tree node the tree ended without -
    /// an element the parser removed or never inserted (a sanitizer's, a declarative shadow
    /// root's template) - is freed with its DOM subtree, as the conversion never made one.
    /// The error a callback met, if any.
    pub fn finish(self: *Site, builder: *TreeBuilder) !void {
        var detached = builder.detached_nodes;
        while (detached) |node| : (detached = node.detached_next) {
            const instance = domNode(node) orelse continue;
            if (instance == self.root_node) continue;
            if ((interfaces.Node.get_parentNode(instance) catch null) != null) continue;
            node.dom_node = null;
            dom.node_creation.destroyUninserted(instance);
        }
        if (self.failed) |err| return err;
    }

    fn fail(self: *Site, err: anyerror) void {
        if (self.failed == null) self.failed = err;
    }

    fn of(context: ?*anyopaque) *Site {
        return @ptrCast(@alignCast(context.?));
    }

    /// The DOM node the site made for `node`, generation-checked.
    fn domNode(node: *const TreeNode) ?*runtime.Instance {
        const instance: *runtime.Instance = @ptrCast(@alignCast(node.dom_node orelse return null));
        return if (runtime.SlabAllocator.generationOf(instance) == node.dom_generation) instance else null;
    }

    fn setDomNode(node: *TreeNode, instance: *runtime.Instance) void {
        node.dom_node = instance;
        node.dom_generation = runtime.SlabAllocator.generationOf(instance);
        node.dom_revoked = false;
    }

    /// Where a child of `parent` goes in the DOM: the root's DOM node for the root; a
    /// declarative shadow root's template's contents are the shadow root ("in head",
    /// template start tag, step 7.11.6); any other template's are its template contents
    /// (HTML "appropriate place for inserting a node" step 3).
    fn targetOf(self: *Site, parent: *TreeNode) anyerror!*runtime.Instance {
        if (parent == self.root) return self.root_node;
        if (parent == self.builder_document) return error.InvalidStateError;
        if (parser_mutation.declarativeShadowRoot(parent)) |shadow| return shadow;
        const instance = try self.ensure(parent);
        return dom.template_contents.insertionTarget(instance) catch error.InvalidStateError;
    }

    /// The node document of what is inserted into `target`.
    fn documentOf(self: *Site, target: *runtime.Instance) *runtime.Instance {
        if (target.stateAs(interfaces.Document.State) != null) return target;
        return (interfaces.Node.get_ownerDocument(target) catch null) orelse self.document;
    }

    /// `node`'s DOM node, made now if it has none yet: an element the tree builder makes
    /// with no token (the implied html, head, body, p, tbody, tr, colgroup), a text node, a
    /// comment or a processing instruction, which the site makes when it is inserted and its
    /// parent - its node document - is known.
    fn ensure(self: *Site, node: *TreeNode) anyerror!*runtime.Instance {
        if (domNode(node)) |instance| return instance;
        const parent = if (node.parent) |p| (if (self.outsideFragment(p)) self.root else p) else self.root;
        const target = try self.targetOf(parent);
        const document = self.documentOf(target);
        const instance: *runtime.Instance = switch (node.node_type) {
            .element => try self.createElement(node, document, try self.registryFor(parent, target)),
            .text => blk: {
                const text = try interfaces.Text.initWith(self.ctx.allocator, self.ctx, .{ .data = node.text_content.toSlice() });
                errdefer dom.node_creation.destroyUninserted(text);
                try node_document.set(text, document);
                break :blk text;
            },
            .comment => blk: {
                const comment = try interfaces.Comment.initWith(self.ctx.allocator, self.ctx, .{ .data = node.text_content.toSlice() });
                errdefer dom.node_creation.destroyUninserted(comment);
                try node_document.set(comment, document);
                break :blk comment;
            },
            // HTML "insert a processing instruction" step 4: "creating a processing
            // instruction node given targetParent's node document, piTarget, and data".
            .processing_instruction => try interfaces.Document.call_createProcessingInstruction(
                document,
                runtime.DOMString.initInterned(node.pi_target orelse ""),
                runtime.DOMString.initInterned(node.text_content.toSlice()),
            ),
            .doctype => blk: {
                const doctype = try interfaces.DocumentType.init(self.ctx.allocator, self.ctx);
                errdefer dom.node_creation.destroyUninserted(doctype);
                dom.node_creation.setDoctypeIds(doctype, node.doctype_name, node.doctype_public_id, node.doctype_system_id);
                try node_document.set(doctype, document);
                document_internals.setDoctype(document, doctype);
                break :blk doctype;
            },
            .document => return error.InvalidStateError,
        };
        setDomNode(node, instance);
        return instance;
    }

    /// Create-an-element step 6: "look up a custom element registry given intendedParent" -
    /// the root's children take the parse's registry; a template's contents and a shadow
    /// root take theirs; an element its own (null under a customelementregistry attribute,
    /// whose element was created with null).
    fn registryFor(self: *Site, parent: *TreeNode, target: *runtime.Instance) !dom.custom_elements.RegistrySelection {
        if (parent == self.root) return self.root_registry;
        return .{ .explicit = try @import("custom_elements/parser.zig").lookUpRegistry(target) };
    }

    /// HTML "create an element for a token" through the parser's one copy of its steps.
    fn createElement(self: *Site, node: *TreeNode, document: *runtime.Instance, intended_registry: dom.custom_elements.RegistrySelection) !*runtime.Instance {
        const parser_ce = @import("custom_elements/parser.zig");
        // A token with a customelementregistry attribute is created with a null registry
        // (Chrome and Safari; browsers-first audit R3).
        const registry: dom.custom_elements.RegistrySelection = if (parser_ce.hasRegistryAttribute(node)) .{ .explicit = null } else intended_registry;
        const Steps = struct {
            site: *Site,
            node: *TreeNode,
            document: *runtime.Instance,

            pub fn created(steps: *@This(), element: *runtime.Instance, will_execute_script: bool) !void {
                _ = will_execute_script;
                if (!isScript(steps.node) or steps.site.fragment_scripts) return;
                // "In head", a start tag "script", steps 3-5, and "if the parser's scripting
                // mode is Inert, set the element's already started to true": none of these
                // scripts ever runs, however it is later inserted, moved or cloned.
                dom.script_elements.markParserInserted(element, steps.document);
                dom.script_elements.markAlreadyStarted(element);
            }

            pub fn attributed(steps: *@This(), element: *runtime.Instance) !void {
                // Fragment (runScripts): "prepare the script element" left it a
                // script-inserted script, async unless it says otherwise (step 6).
                if (isScript(steps.node) and steps.site.fragment_scripts) {
                    if (steps.node.getAttribute("async") != null) dom.script_elements.clearForceAsync(element);
                }
                // Step 15: the tree builder found its parser conditions held (a document's
                // parse, the form element pointer set); the intended parent must share the
                // form's tree, and a form-associated custom element is never associated.
                if (steps.node.parser_form) |form_node| {
                    const form = domNode(form_node) orelse return;
                    const location = steps.node.creation_location orelse return;
                    const intended = try steps.site.targetOf(location.parent);
                    try @import("form_associated.zig").parserAssociate(element, form, intended);
                }
            }
        };
        var steps: Steps = .{ .site = self, .node = node, .document = document };
        return parser_script_execution.createParserElement(.{
            .tree_node = node,
            .document = document,
            .registry = registry,
            .fragment_case = self.fragment_case,
            .attribute_run = self.attribute_run,
        }, &steps);
    }

    fn isScript(node: *const TreeNode) bool {
        return node.node_type == .element and (node.namespace == .html or node.namespace == .svg) and node.hasTagName("script");
    }

    // =========================================================================
    // The tree builder's callbacks
    // =========================================================================

    /// An element the tree builder created for a token: made now, in its intended parent's
    /// node document - before its insertion, as create-an-element precedes it. Every other
    /// node is made when it is inserted (`ensure`).
    fn onNodeCreated(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        if (node.node_type != .element) return;
        const location = node.creation_location orelse return;
        if (domNode(node) != null) return;
        if (self.outsideFragment(location.parent)) {
            // Never the fragment's: made where nothing reads it, and freed at the end.
            const element = self.createElement(node, self.document, self.root_registry) catch |err| return self.fail(err);
            return setDomNode(node, element);
        }
        const target = self.targetOf(location.parent) catch |err| return self.fail(err);
        const registry = self.registryFor(location.parent, target) catch |err| return self.fail(err);
        const element = self.createElement(node, self.documentOf(target), registry) catch |err| return self.fail(err);
        setDomNode(node, element);
    }

    /// "Insert ... at the adjusted insertion location": the tree builder put `child` under
    /// `parent`, before its next sibling.
    fn onChildAppended(parent: *TreeNode, child: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        if (self.outsideFragment(parent)) return;
        self.insert(parent, child) catch |err| self.fail(err);
    }

    /// A fragment parse's tree builder document node, above the root: nothing there is
    /// the fragment's.
    fn outsideFragment(self: *const Site, parent: *const TreeNode) bool {
        return parent == self.builder_document and self.builder_document != self.root;
    }

    fn insert(self: *Site, parent: *TreeNode, child: *TreeNode) !void {
        const target = try self.targetOf(parent);
        const node = try self.ensure(child);
        const before: ?*runtime.Instance = if (child.next_sibling) |next| try self.ensure(next) else null;
        // HTML "insert an element at the adjusted insertion location" and "insert a
        // character" insert with DOM "insert", not "pre-insert": the tree builder only ever
        // makes an insertion the DOM allows, so its validity walk up the ancestors is not
        // run (Blink's HTMLConstructionSite inserts with ParserAppendChild /
        // ParserInsertBefore, which skip it too).
        const node_base = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
        const target_base = dom.instance_bridge.getNodeBase(target) orelse return error.InvalidStateError;
        const before_base: ?*dom.NodeBase = if (before) |reference| dom.instance_bridge.getNodeBase(reference) orelse return error.InvalidStateError else null;
        // The one check of pre-insert's the trees' mirroring could still need: the reference
        // child is the target's (insert itself trusts it).
        if (before_base) |reference| if (reference.parent_node != target_base) return error.InvalidStateError;
        try dom.mutation.insert(node_base, target_base, before_base, false);
        // The Document's element child is its document element.
        if (self.is_document and target == self.root_node and child.node_type == .element)
            document_internals.setDocumentElement(self.root_node, node);
    }

    /// A text node's data grew ("insert a character" step 5, appended to the Text node
    /// before the insertion location): the DOM node takes the whole run, once.
    fn onTextChanged(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        const instance = domNode(node) orelse return;
        interfaces.CharacterData.set_data(instance, runtime.DOMString.initInterned(node.text_content.toSlice())) catch |err| self.fail(err);
    }

    /// "In body", an "html" or "body" start tag: an attribute the element did not have,
    /// added to it.
    fn onAttributeAdded(node: *TreeNode, attribute: *const TreeNode.Attribute, context: ?*anyopaque) void {
        const self = of(context);
        // A fragment parse's root is the parser's own html element, not the DocumentFragment
        // that stands for it here: an "html" start tag's attributes go on it, and the
        // fragment never shows them.
        if (node == self.root and !self.is_document) return;
        const element = domNode(node) orelse return;
        parser_script_execution.appendParsedAttribute(element, attribute.*);
    }

    /// The tree builder removed `node` from its parent (the adoption agency, a frameset's
    /// body, content patching's markers, a sanitizer's element).
    fn onRemoved(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        const instance = domNode(node) orelse return;
        parser_mutation.remove(instance) catch |err| self.fail(err);
    }

    /// An element left the stack of open elements - its end tag's place for a script: a
    /// script the parser leaves to run once inserted (Fragment) has its end tag's steps now,
    /// Trusted Types 4.1.2.3 "set script's script text value to its child text content"; one
    /// the input ended inside is already started (HTML "text", an end-of-file token).
    fn onChildrenFinished(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        if (!self.fragment_scripts or !isScript(node)) return;
        const element = domNode(node) orelse return;
        if (node.script_already_started) return dom.script_elements.markAlreadyStarted(element);
        dom.script_elements.setScriptTextToChildTextContent(self.ctx.allocator, element) catch |err| self.fail(err);
    }

    /// The document's mode, as the "initial" insertion mode sets it.
    fn onModeSet(mode: html_core.parser.QuirksMode, context: ?*anyopaque) void {
        const self = of(context);
        document_internals.setMode(self.root_node, parser_script_execution.documentMode(mode)) catch |err| self.fail(err);
    }

    /// "In head", a start tag "template", steps 7.10-7.11: attach the declarative shadow root
    /// to its host now; the template's contents go into it as they are parsed. False - the
    /// template is inserted as an ordinary one - when the host is a shadow host already or
    /// attaching threw.
    fn attachDeclarativeShadow(request: *html_core.parser.DeclarativeShadow, context: ?*anyopaque) bool {
        const self = of(context);
        const host = self.ensure(request.host) catch |err| {
            self.fail(err);
            return false;
        };
        // Step 7.10: "If declarativeShadowHostElement is a shadow host".
        if (dom.shadow_hosts.rootForHost(host) != null) return false;
        // Step 7.11.1: null for a shadowrootcustomelementregistry attribute, else the host's
        // node document's registry.
        const registry: ?*runtime.Instance = if (request.keep_registry_null) null else blk: {
            const document = (interfaces.Node.get_ownerDocument(host) catch return false) orelse self.document;
            break :blk interfaces.Document.get_customElementRegistry(document) catch return false;
        };
        // Steps 7.11.2-7.11.7.
        const shadow = dom.declarative_shadow.attach(host, parser_script_execution.declarativeRequest(request.*), registry) catch return false;
        request.shadow_root = shadow;
        request.shadow_generation = runtime.SlabAllocator.generationOf(shadow);
        return true;
    }
};

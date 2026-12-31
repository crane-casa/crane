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
const builtin = @import("builtin");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html_core = @import("html_core");
const TreeBuilder = html_core.parser.TreeBuilder;
const TreeNode = html_core.parser.TreeNode;
const fast_fragment = html_core.parser.fast_fragment;
const copying = @import("custom_elements/copying.zig");
const parser_script_execution = @import("parser_script_execution.zig");
const parser_mutation = @import("parser_dom_mutation.zig");
const node_document = dom.node_document;
const document_internals = dom.document_internals;

const log = std.log.scoped(.parser_construction);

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
    /// The parent `resolve` answered for last, and its answer: a parse puts most nodes into
    /// the parent it put the one before into, and what a parent resolves to - its DOM node
    /// or contents, their node document, the registry its children are created with - does
    /// not change once its first child is made (a declarative shadow root is attached at its
    /// template's start tag, before any child: `attachDeclarativeShadow` forgets the answer).
    resolved_parent: ?*TreeNode = null,
    resolved: Resolved = undefined,
    /// The text the tree builder inserted at one place since the site's last other step
    /// (records mode: no tree node holds it): "insert a character" appends each run to the
    /// Text node before the insertion location, so the runs ("a", "&amp;", "b") go into one
    /// Text node, made - or appended to - once, with their whole data, before anything else
    /// reaches the DOM (`flushText`). The tree builder tells the site of every other step,
    /// so nothing reads the DOM between the two.
    pending_text: ?PendingText = null,
    /// The pending text's bytes, one buffer reused.
    text_buffer: std.ArrayListUnmanaged(u8) = .empty,
    /// The DOM nodes of a content run being inserted, one buffer reused.
    run_nodes: std.ArrayListUnmanaged(*dom.NodeBase) = .empty,

    const PendingText = struct {
        target: *runtime.Instance,
        before: ?*runtime.Instance,
        document: *runtime.Instance,
        /// The Text node already before the location, which takes the data; null: a new one.
        text: ?*runtime.Instance,
    };

    const Resolved = struct {
        target: *runtime.Instance,
        document: *runtime.Instance,
        registry: dom.custom_elements.RegistrySelection,
    };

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
        builder.dom_adapter_on_children_moved = &onChildrenMoved;
        builder.dom_adapter_records = .{ .insert_text = &onInsertText, .insert_comment = &onInsertComment, .remove_between = &onRemoveBetween };
        builder.dom_adapter_runs = .{ .insert = &onInsertRun };
        if (self.is_document) builder.setDomAdapterModeCallback(&onModeSet);
    }

    /// The parse is over: a DOM node the site made for a tree node the tree ended without -
    /// an element the parser removed or never inserted (a sanitizer's, a declarative shadow
    /// root's template) - is freed with its DOM subtree, as the conversion never made one.
    /// The error a callback met, if any.
    pub fn finish(self: *Site, builder: *TreeBuilder) !void {
        self.flushText();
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

    /// What the site holds for its parse, however the parse ended.
    pub fn deinit(self: *Site) void {
        self.text_buffer.deinit(self.ctx.allocator);
        self.run_nodes.deinit(self.ctx.allocator);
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

    /// What `parent`'s children resolve to (`resolved`).
    fn resolve(self: *Site, parent: *TreeNode) anyerror!Resolved {
        if (self.resolved_parent == parent) return self.resolved;
        const target = try self.targetOf(parent);
        const answer: Resolved = .{ .target = target, .document = self.documentOf(target), .registry = try self.registryFor(parent, target) };
        self.resolved_parent = parent;
        self.resolved = answer;
        return answer;
    }

    /// The pending text (`pending_text`) into the DOM: appended to the Text node before its
    /// location, or a new Text node inserted there.
    fn flushText(self: *Site) void {
        const pending = self.pending_text orelse return;
        self.pending_text = null;
        self.writeText(pending) catch |err| self.fail(err);
        self.text_buffer.clearRetainingCapacity();
    }

    fn writeText(self: *Site, pending: PendingText) !void {
        if (pending.text) |text| {
            // "Insert a character" step 5: append to the Text node already there.
            var data = std.ArrayListUnmanaged(u8).empty;
            defer data.deinit(self.ctx.allocator);
            try data.appendSlice(self.ctx.allocator, dom.character_data.dataOf(text) orelse "");
            try data.appendSlice(self.ctx.allocator, self.text_buffer.items);
            return interfaces.CharacterData.set_data(text, runtime.DOMString.initInterned(data.items));
        }
        // Step 5's otherwise: a new Text node, its node document the location's.
        const text = try interfaces.Text.initWith(self.ctx.allocator, self.ctx, .{ .data = self.text_buffer.items });
        errdefer dom.node_creation.destroyUninserted(text);
        try node_document.set(text, pending.document);
        try self.domInsert(text, pending.target, pending.before);
    }

    /// DOM "insert" of `node` into `target` before `before` (HTML's insertions use it, not
    /// pre-insert: the tree builder only ever makes an insertion the DOM allows).
    fn domInsert(self: *Site, node: *runtime.Instance, target: *runtime.Instance, before: ?*runtime.Instance) !void {
        _ = self;
        const node_base = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
        const target_base = dom.instance_bridge.getNodeBase(target) orelse return error.InvalidStateError;
        const before_base: ?*dom.NodeBase = if (before) |reference| dom.instance_bridge.getNodeBase(reference) orelse return error.InvalidStateError else null;
        try dom.mutation.insert(node_base, target_base, before_base, false);
    }

    /// An insertion location's DOM parent, reference child and node document.
    fn locate(self: *Site, location: TreeBuilder.InsertionLocation) !struct { target: *runtime.Instance, before: ?*runtime.Instance, document: *runtime.Instance } {
        const resolved = try self.resolve(location.parent);
        // A reference child is an element: the table a node is foster-parented before, which
        // is a child of the target - a template's contents, when the table is in one.
        var before: ?*runtime.Instance = null;
        if (location.before) |reference| {
            const instance = try self.ensure(reference);
            const base = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
            const target_base = dom.instance_bridge.getNodeBase(resolved.target) orelse return error.InvalidStateError;
            if (base.parent_node == target_base) before = instance;
        }
        return .{ .target = resolved.target, .before = before, .document = resolved.document };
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
        const resolved = try self.resolve(parent);
        const document = resolved.document;
        const instance: *runtime.Instance = switch (node.node_type) {
            .element => try self.createElement(node, document, resolved.registry),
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
        self.flushText();
        const location = node.creation_location orelse return;
        if (domNode(node) != null) return;
        if (self.outsideFragment(location.parent)) {
            // Never the fragment's: made where nothing reads it, and freed at the end.
            const element = self.createElement(node, self.document, self.root_registry) catch |err| return self.fail(err);
            return setDomNode(node, element);
        }
        const resolved = self.resolve(location.parent) catch |err| return self.fail(err);
        const element = self.createElement(node, resolved.document, resolved.registry) catch |err| return self.fail(err);
        setDomNode(node, element);
    }

    /// "Insert ... at the adjusted insertion location": the tree builder put `child` under
    /// `parent`, before its next sibling.
    fn onChildAppended(parent: *TreeNode, child: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        if (self.outsideFragment(parent)) return;
        self.insert(parent, child) catch |err| self.fail(err);
    }

    /// A fragment parse's tree builder document node, above the root: nothing there is
    /// the fragment's.
    fn outsideFragment(self: *const Site, parent: *const TreeNode) bool {
        return parent == self.builder_document and self.builder_document != self.root;
    }

    fn insert(self: *Site, parent: *TreeNode, child: *TreeNode) !void {
        const target = (try self.resolve(parent)).target;
        const node = try self.ensure(child);
        const before = try self.referenceAfter(child, target);
        // HTML "insert an element at the adjusted insertion location" and "insert a
        // character" insert with DOM "insert", not "pre-insert": the tree builder only ever
        // makes an insertion the DOM allows, so its validity walk up the ancestors is not
        // run (Blink's HTMLConstructionSite inserts with ParserAppendChild /
        // ParserInsertBefore, which skip it too).
        const node_base = dom.instance_bridge.getNodeBase(node) orelse return error.InvalidStateError;
        const target_base = dom.instance_bridge.getNodeBase(target) orelse return error.InvalidStateError;
        const before_base: ?*dom.NodeBase = if (before) |reference| dom.instance_bridge.getNodeBase(reference) orelse return error.InvalidStateError else null;
        try dom.mutation.insert(node_base, target_base, before_base, false);
        // The Document's element child is its document element.
        if (self.is_document and target == self.root_node and child.node_type == .element)
            document_internals.setDocumentElement(self.root_node, node);
    }

    /// The DOM node `child` goes before in `target`: its first following sibling that is in
    /// the DOM already. A following sibling with no DOM node, or with one not inserted yet, is
    /// one the tree builder put there after `child` - only a pending text node is inserted
    /// after the step that follows it (`flushText`) - and is inserted after it in turn. One in
    /// another parent means the two trees went apart.
    fn referenceAfter(self: *Site, child: *TreeNode, target: *runtime.Instance) !?*runtime.Instance {
        _ = self;
        const target_base = dom.instance_bridge.getNodeBase(target) orelse return error.InvalidStateError;
        var next = child.next_sibling;
        while (next) |sibling| : (next = sibling.next_sibling) {
            const instance = domNode(sibling) orelse continue;
            const base = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
            const parent = base.parent_node orelse continue;
            if (parent != target_base) return error.InvalidStateError;
            return instance;
        }
        return null;
    }

    /// A text node's data grew ("insert a character" step 5, appended to the Text node
    /// before the insertion location): the DOM node takes the whole run, once.
    fn onTextChanged(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        const instance = domNode(node) orelse return;
        interfaces.CharacterData.set_data(instance, runtime.DOMString.initInterned(node.text_content.toSlice())) catch |err| self.fail(err);
    }

    /// "In body", an "html" or "body" start tag: an attribute the element did not have,
    /// added to it.
    fn onAttributeAdded(node: *TreeNode, attribute: *const TreeNode.Attribute, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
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
        self.flushText();
        const instance = domNode(node) orelse return;
        parser_mutation.remove(instance) catch |err| self.fail(err);
    }

    /// An element left the stack of open elements - its end tag's place for a script: a
    /// script the parser leaves to run once inserted (Fragment) has its end tag's steps now,
    /// Trusted Types 4.1.2.3 "set script's script text value to its child text content"; one
    /// the input ended inside is already started (HTML "text", an end-of-file token).
    fn onChildrenFinished(node: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        if (!self.fragment_scripts or !isScript(node)) return;
        const element = domNode(node) orelse return;
        if (node.script_already_started) return dom.script_elements.markAlreadyStarted(element);
        dom.script_elements.setScriptTextToChildTextContent(self.ctx.allocator, element) catch |err| self.fail(err);
    }

    /// Records mode, "insert a character" steps 4-5 for a run: it joins the pending text when
    /// it goes where that goes; otherwise the pending text is written, and the run starts a
    /// new one, taken by the Text node before its location if there is one.
    fn onInsertText(location: TreeBuilder.InsertionLocation, data: []const u8, context: ?*anyopaque) void {
        const self = of(context);
        if (self.outsideFragment(location.parent)) return;
        const place = self.locate(location) catch |err| return self.fail(err);
        if (self.pending_text) |pending| {
            if (pending.target == place.target and pending.before == place.before) {
                self.text_buffer.appendSlice(self.ctx.allocator, data) catch |err| self.fail(err);
                return;
            }
            self.flushText();
        }
        // Step 4: the node immediately before the location, in the DOM.
        const target_base = dom.instance_bridge.getNodeBase(place.target) orelse return self.fail(error.InvalidStateError);
        const previous_base: ?*dom.NodeBase = if (place.before) |reference|
            (dom.instance_bridge.getNodeBase(reference) orelse return self.fail(error.InvalidStateError)).previousSibling()
        else
            target_base.lastChild();
        const previous_text: ?*runtime.Instance = if (previous_base) |base|
            (if (base.node_type == dom.NodeBase.TEXT_NODE) dom.instance_bridge.getInstanceTyped(runtime.Instance, base) else null)
        else
            null;
        self.text_buffer.appendSlice(self.ctx.allocator, data) catch |err| return self.fail(err);
        self.pending_text = .{ .target = place.target, .before = place.before, .document = place.document, .text = previous_text };
    }

    /// A content run (TreeBuilder.takeContentRun): its nodes made in tree order and put at the
    /// end of `parent`, and `open`'s tree nodes mapped to theirs.
    fn onInsertRun(parent: *TreeNode, run: *const fast_fragment.Parser, open: []const TreeBuilder.RunElement, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        self.insertRun(parent, run, open) catch |err| self.fail(err);
    }

    fn insertRun(self: *Site, parent: *TreeNode, run: *const fast_fragment.Parser, open: []const TreeBuilder.RunElement) !void {
        const place = try self.resolve(parent);
        try insertContentRun(self.ctx.allocator, self.ctx, .{ .target = place.target, .document = place.document, .registry = place.registry }, run, self.attribute_run, &self.run_nodes);
        for (open) |element| {
            const instance = dom.instance_bridge.getInstanceTyped(runtime.Instance, self.run_nodes.items[element.index]) orelse return error.InvalidStateError;
            setDomNode(element.node, instance);
        }
    }

    /// Records mode, "insert a comment" at `location`: a Comment node in its node document.
    fn onInsertComment(location: TreeBuilder.InsertionLocation, data: []const u8, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        if (self.outsideFragment(location.parent)) return;
        self.insertComment(location, data) catch |err| self.fail(err);
    }

    fn insertComment(self: *Site, location: TreeBuilder.InsertionLocation, data: []const u8) !void {
        const place = try self.locate(location);
        const comment = try interfaces.Comment.initWith(self.ctx.allocator, self.ctx, .{ .data = data });
        errdefer dom.node_creation.destroyUninserted(comment);
        try node_document.set(comment, place.document);
        try self.domInsert(comment, place.target, place.before);
    }

    /// Records mode, "prepare content patching" step 13 for the text and comments only the
    /// DOM holds: every node after the start marker, up to the end marker (to the last
    /// without one), removed.
    fn onRemoveBetween(start: *TreeNode, end: ?*TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        const start_node = domNode(start) orelse return;
        const end_node: ?*runtime.Instance = if (end) |marker| domNode(marker) else null;
        const start_base = dom.instance_bridge.getNodeBase(start_node) orelse return;
        while (start_base.next_sibling) |sibling| {
            const instance = dom.instance_bridge.getInstanceTyped(runtime.Instance, sibling) orelse return;
            if (end_node != null and instance == end_node.?) return;
            parser_mutation.remove(instance) catch |err| return self.fail(err);
        }
    }

    /// The adoption agency's step 30 in records mode: furthest block's DOM children - the
    /// text and comments no tree node holds among them - appended to the new element, in
    /// order (the tree builder moves its own tree's children with no other step).
    fn onChildrenMoved(from: *TreeNode, to: *TreeNode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        self.moveChildren(from, to) catch |err| self.fail(err);
    }

    fn moveChildren(self: *Site, from: *TreeNode, to: *TreeNode) !void {
        const source = try self.targetOf(from);
        const destination = try self.targetOf(to);
        const source_base = dom.instance_bridge.getNodeBase(source) orelse return error.InvalidStateError;
        while (source_base.firstChild()) |child_base| {
            const child = dom.instance_bridge.getInstanceTyped(runtime.Instance, child_base) orelse return error.InvalidStateError;
            try self.domInsert(child, destination, null);
        }
    }

    /// The document's mode, as the "initial" insertion mode sets it.
    fn onModeSet(mode: html_core.parser.QuirksMode, context: ?*anyopaque) void {
        const self = of(context);
        self.flushText();
        document_internals.setMode(self.root_node, parser_script_execution.documentMode(mode)) catch |err| self.fail(err);
    }

    /// "In head", a start tag "template", steps 7.10-7.11: attach the declarative shadow root
    /// to its host now; the template's contents go into it as they are parsed. False - the
    /// template is inserted as an ordinary one - when the host is a shadow host already or
    /// attaching threw.
    fn attachDeclarativeShadow(request: *html_core.parser.DeclarativeShadow, context: ?*anyopaque) bool {
        const self = of(context);
        self.flushText();
        // The template's children go into the shadow root from now on.
        self.resolved_parent = null;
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

/// Where a content run's nodes go, and what they are created with.
pub const RunPlace = struct {
    /// The DOM node they go at the end of.
    target: *runtime.Instance,
    /// Its node document (itself, for a document).
    document: *runtime.Instance,
    /// Create-an-element step 6 for its children - and for theirs: an element a run makes has
    /// the registry it is created with.
    registry: dom.custom_elements.RegistrySelection,
};

/// The nodes a content run's scan lists (TreeBuilder.takeContentRun), made in tree order and
/// inserted in `place`, with their bases in `made` in the same order. Every step the insertion
/// modes' rules would run for them, a node at a time, runs here or does nothing for the kinds
/// a run has (dom.mutation.fast_parser_audited_kinds): no custom element or
/// script is among them, no control that a form would own (html_core.parser.fast_fragment `Base.controls`), and none has steps when the parser pops it
/// (dom.finish_parsing_children).
///
/// A node goes under its parent while neither a document nor a shadow root holds the two
/// (dom.mutation.appendParserBuilt: no step of "insert" it skips does anything then). One
/// whose parent is a target that one of them holds waits for the rest of its subtree and is
/// inserted with it: its insertion steps run once, over the subtree, as for a fragment's child -
/// unless something hears each insertion: a MutationObserver on the target or above it, whose
/// records are one an insertion, or CDP's DOM agents. Then each node is inserted in its parent
/// in turn.
///
/// A shadow root holds its nodes whether a document holds it or not: it keeps the elements by
/// their IDs (dom.tree_ordered_map), which is a part of "insert" that appendParserBuilt leaves
/// out. The parser meets one that no document holds in a fragment that takes declarative shadow
/// roots, setHTMLUnsafe()'s, and in the content of a template (GitHub #1615).
///
/// Where nothing hears them the nodes are made and linked as a list (`Births`); otherwise one by
/// one.
pub fn insertContentRun(allocator: Allocator, ctx: runtime.Context, place: RunPlace, run: *const fast_fragment.Parser, attribute_run: ?*dom.element_attributes.ParserRun, made: *std.ArrayListUnmanaged(*dom.NodeBase)) !void {
    const target = dom.instance_bridge.getNodeBase(place.target) orelse return error.InvalidStateError;
    const connected = target.is_connected or target.node_type == dom.NodeBase.DOCUMENT_NODE;
    // An observer of an insertion below a new child of the target is above that child and wants a
    // subtree's records, so it is one of the target's own: the target answers for all of the run.
    const heard = dom.inspector_probes.active() or dom.mutation_observer_algorithms.hasInterestedObservers(target, .child_list, null, null);
    made.clearRetainingCapacity();
    try made.ensureTotalCapacity(allocator, run.nodes.items.len);
    if (!heard) {
        var births: Births = undefined;
        if (births.begin(place.document, place.registry)) return births.insertRun(target, connected, run, attribute_run, made);
    }
    const held = connected or dom.tree_ordered_map.inScope(target);
    var waiting: ?*dom.NodeBase = null;
    errdefer if (waiting) |root| destroyBuilt(root);
    for (run.nodes.items) |*node| {
        const instance = switch (node.kind) {
            .element => try createScannedElement(place.document, place.registry, node, run.attributes.items, attribute_run),
            .text => try createText(ctx, node.text, place.document),
        };
        const base = dom.instance_bridge.getNodeBase(instance) orelse return error.InvalidStateError;
        const parent = if (node.parent == fast_fragment.Node.top_level) target else made.items[node.parent];
        if (held and heard) {
            try insertBuilt(base, parent);
        } else if (held and parent == target) {
            const complete = waiting;
            waiting = base;
            if (complete) |root| try insertBuilt(root, target);
        } else {
            errdefer destroyBuilt(base);
            try dom.mutation.appendParserBuilt(base, parent);
        }
        made.appendAssumeCapacity(base);
    }
    if (waiting) |root| {
        waiting = null;
        try insertBuilt(root, target);
    }
}

/// The nodes of a list the fast fragment parser's scan made (html_core.parser.fast_fragment), made
/// and linked with what is the same for all of them read once (GitHub #651): the node document and
/// its figures, the registry, the table of attribute names. Each is what "create an element for the
/// token" and "create a text node" make of its token (tests/html/parse2_births_test.zig compares
/// every kind's new node with createElement's, field for field), and its link is what "append" does
/// for it: a node of a tree no document holds, that no script has seen, takes a clone's own append
/// (dom.mutation.DetachedCopies, which says why the steps it skips do nothing there).
pub const Births = struct {
    destination: dom.node_copy.Destination,
    registry_place: dom.custom_elements.RegistryPlace,
    ids: dom.element_attributes.ScannedIds,

    /// For a list made in `document` whose elements take `registry` (create-an-element-for-the-token
    /// step 6). False where each node is created by itself: a DOM agent records something of each
    /// new one (dom.inspector_probes.recordsNewNodes), or the registry is a scoped one, which an
    /// element keeps beside itself. In place: it is half a kilobyte, which a copy of it cost a small
    /// list more than its links.
    pub fn begin(self: *Births, document: *runtime.Instance, registry: dom.custom_elements.RegistrySelection) bool {
        const own = interfaces.Document.get_customElementRegistry(document) catch return false;
        return self.beginAt(document, .of(switch (registry) {
            .default => own,
            .explicit => |value| value,
        }, own));
    }

    /// `begin` for the children of a fragment parsed for `context`, an element of `document`: they
    /// take the registry it has (create-an-element-for-the-token step 6, their intended parent the
    /// fragment), so theirs is where its own is.
    pub fn beginFor(self: *Births, context: *const dom.NodeBase, document: *runtime.Instance) bool {
        return self.beginAt(document, context.element.registry_place);
    }

    fn beginAt(self: *Births, document: *runtime.Instance, place: dom.custom_elements.RegistryPlace) bool {
        if (place == .rare) return false;
        self.destination = dom.node_copy.Destination.of(document) orelse return false;
        // A document's registry that is a scoped one is no element's of its document.
        self.registry_place = if (place == .node_document and self.destination.has_registry) .node_document else .none;
        self.ids = .{};
        return true;
    }

    /// The figures the nodes made so far owe their document and Browser: before one of them could
    /// be freed, and at the list's end.
    pub fn settle(self: *Births) void {
        self.destination.settle();
    }

    /// `node`'s node with its attributes, linked nowhere and in no figure but `destination`'s:
    /// an append or `standsAlone` comes next.
    pub inline fn make(self: *Births, node: *const fast_fragment.Node, attributes: []const fast_fragment.Attribute, attribute_run: ?*dom.element_attributes.ParserRun) !*dom.NodeBase {
        switch (node.kind) {
            .text => return copying.makeText(&self.destination, node.text) orelse self.destination.failure,
            .element => {
                // A tag the scan takes is one of dom.mutation.fast_parser_audited_kinds
                // (tests/html/parse1_fast_fragment_test.zig), and each of those has its maker.
                const tag = &copying.scanned_tags[node.tag].?;
                const birth: dom.node_copy.ScannedBirth = .{ .destination = &self.destination, .name = tag.name, .registry_place = self.registry_place };
                const base = tag.make(&birth) orelse return self.destination.failure;
                if (node.attribute_count != 0) self.giveAttributes(base, node, attributes, attribute_run);
                return base;
            },
        }
    }

    /// The attributes of `node` go to its element `base`, just made. An element whose attributes cannot be kept stands
    /// without them, as any the parser makes.
    inline fn giveAttributes(self: *Births, base: *dom.NodeBase, node: *const fast_fragment.Node, attributes: []const fast_fragment.Attribute, attribute_run: ?*dom.element_attributes.ParserRun) void {
        const scanned = attributes[node.first_attribute..][0..node.attribute_count];
        const cache = (if (attribute_run) |run| run.blocks() else null) orelse return self.giveScanned(base, scanned, null);
        if (cache.byText(node.tag, node.text)) |kept| {
            // The markup an element of this tag had before, whose whole list is there.
            self.destination.dataOf(base).attrs = kept.list;
            if (builtin.mode == .debug) self.checkTaken(base, scanned, kept.asks);
            if (kept.asks) dom.element_attributes.runNewSteps(base.instance(), &self.destination.copies);
            return;
        }
        self.giveScanned(base, scanned, cache);
        if (cache.keepsText(node.text)) self.keepText(base, node, cache);
    }

    /// Debug: the list taken by its text is the one that the scan's attributes make, and where its steps are not asked, none
    /// has anything to do.
    fn checkTaken(self: *Births, base: *const dom.NodeBase, scanned: []const fast_fragment.Attribute, asks: bool) void {
        const tables: dom.element_data.Tables = .of(self.destination.scope);
        const stored = self.destination.dataOf(base).stored();
        invariant.assert(stored.len == scanned.len, @src());
        for (stored, scanned) |entry, attribute| {
            const name = tables.name(entry.name);
            invariant.assert(name.namespace_uri == null and name.prefix == null, @src());
            invariant.assert(std.mem.eql(u8, name.local_name, attribute.name) and std.mem.eql(u8, tables.value(entry.value), attribute.value), @src());
            const element = self.destination.dataOf(base).name;
            invariant.assert(asks or !dom.attribute_change_steps.actsOnCopy(&self.destination.copies, element, tables, entry), @src());
        }
    }

    inline fn giveScanned(self: *Births, base: *dom.NodeBase, scanned: []const fast_fragment.Attribute, cache: ?*dom.element_attributes.SharingCache) void {
        dom.element_attributes.setScanned(base.instance(), scanned, cache, &self.destination.copies, &self.ids) catch |err|
            log.debug("parser attributes not appended: {}", .{err});
    }

    /// The list just given to `base` is kept by the text it was written in, unless a step always acts for one of its names or
    /// something else is noted of each element that has it (dom.heading_offsets).
    noinline fn keepText(self: *Births, base: *dom.NodeBase, node: *const fast_fragment.Node, cache: *dom.element_attributes.SharingCache) void {
        const data = self.destination.dataOf(base);
        const list = data.attrs orelse return;
        const type_steps = if (dom.node_steps.of(base)) |steps| steps.attribute_changed else null;
        var asks = false;
        for (data.stored()) |entry| {
            if (dom.heading_offsets.names(entry.name)) return;
            if (type_steps) |*steps| asks = asks or steps.takes(.inNoNamespace(entry.name));
            switch (dom.attribute_change_steps.nameOnCopy(entry.name)) {
                .no => {},
                .asks => asks = true,
                .yes => return,
            }
        }
        cache.keepText(node.tag, node.text, list, asks);
    }

    /// `base`, just made, is the root of a detached tree of the document from here on.
    pub fn standsAlone(self: *Births, base: *dom.NodeBase) void {
        dom.refcount.copyStandsAlone(base, self.destination.counts);
    }

    /// What appends nodes under `root` and below it, in a tree no document holds; null where some
    /// step of "append" may be for them: an insertion or a children changed step for any detached
    /// parent, or one of `root`'s own - a shadow host assigns its children their slots, and `root`
    /// may be a node script has. The kinds a scan lists have none (dom.mutation
    /// .fast_parser_audited_kinds).
    pub fn linksUnder(self: *const Births, root: *dom.NodeBase) ?dom.mutation.DetachedCopies {
        return self.withoutSteps(root, dom.mutation.DetachedCopies.of(root, self.destination.copies.document));
    }

    comptime {
        // A form in no document that was asked what it holds hears of a list by its last child (dom.refcount copiesLinked), and
        // of a list with a control, an image or a form in it by `linksUnderUnheard`: the scan says which lists those are.
        @setEvalBranchQuota(100_000);
        for (fast_fragment.supported_names) |name| {
            const of_forms = dom.element_name.ElementName.initStatic("http://www.w3.org/1999/xhtml", name).of_forms;
            if (of_forms != fast_fragment.specOf(html_core.parser.tag_name_intern.knownTagId(name)).?.form_associated)
                @compileError("html_core.parser.fast_fragment does not say of a " ++ name ++ " what dom.form_watch does: whether a form can hold it");
        }
    }

    /// `linksUnder` for all of `list`, under a node script may have and may watch: null, too, where a mutation observer wants its
    /// child list. A DOM agent is told of `root`'s new children by the caller (DetachedCopies.tellAgents).
    ///
    /// Null as well where something waits for one of the list's own nodes (GitHub #1972), which "insert" tells it of: the insertion
    /// steps of a Radio Button, whose group is in the tree it comes to, and a form's kept answer to what it holds.
    pub fn linksUnderUnheard(self: *const Births, root: *dom.NodeBase, list: *const fast_fragment.Parser) ?dom.mutation.DetachedCopies {
        if (list.holds.radio or (list.holds.form_associated and self.destination.counts.version.forms_watch)) return null;
        if (root.is_connected or dom.mutation_observer_algorithms.hasInterestedObservers(root, .child_list, null, null)) return null;
        const DetachedCopies = dom.mutation.DetachedCopies;
        return self.withoutSteps(root, DetachedCopies.ofNew(root, self.destination.copies.document));
    }

    /// `links` for new children of `root`, unless a step is for them.
    fn withoutSteps(_: *const Births, root: *dom.NodeBase, links: ?dom.mutation.DetachedCopies) ?dom.mutation.DetachedCopies {
        const found = links orelse return null;
        const traits = dom.mutation.DetachedCopies.traitsOf(root);
        return if (traits.child_insertion or traits.children_changed or found.generic_children_changed) null else found;
    }

    /// `linksUnder` a node made for the list, one of its own or its new fragment: no document and no
    /// tree scope holds it, its kind has no step for a child, and no DOM agent has given it to a
    /// client. What is left of the questions is whether a step for any node at all may be for a
    /// detached one.
    pub fn linksUnderNew(self: *const Births, root: *dom.NodeBase) ?dom.mutation.DetachedCopies {
        const due: dom.node_steps.Due(.insertion) = .init(root, false, false, null, null);
        if (due.generic or dom.node_steps.childrenChangedMayActDetached(root)) return null;
        const document = root.documentBase() orelse return null;
        if (builtin.mode == .debug) {
            const traits = dom.mutation.DetachedCopies.traitsOf(root);
            invariant.assert(!root.is_connected and !traits.child_insertion and !traits.children_changed and document.registeredInstance() == self.destination.copies.document, @src());
        }
        return .{ .counts = self.destination.counts, .form_owners_seen = document.documentBits().form_owners_seen, .generic_children_changed = false };
    }

    /// The nodes of `list` from its `first` on, made and linked under `root` with `links`
    /// (`linksUnder` it): one with no parent in the list under `root`, any other under its parent.
    /// A failure leaves the nodes made linked under `root`.
    pub fn makeUnder(self: *Births, links: *const dom.mutation.DetachedCopies, root: *dom.NodeBase, list: *fast_fragment.Parser, first: usize, attribute_run: ?*dom.element_attributes.ParserRun) !void {
        const nodes = list.nodes.items;
        for (nodes[first..]) |*node| {
            const base = try self.make(node, list.attributes.items, attribute_run);
            links.append(base, if (node.parent == fast_fragment.Node.top_level) root else nodes[node.parent].base);
            node.base = base;
        }
        links.end(root);
    }

    /// `insertContentRun` where nothing hears an insertion under `target`.
    fn insertRun(self: *Births, target: *dom.NodeBase, connected: bool, run: *const fast_fragment.Parser, attribute_run: ?*dom.element_attributes.ParserRun, made: *std.ArrayListUnmanaged(*dom.NodeBase)) !void {
        // The child whose subtree is being made, of a target that a document or a shadow root holds.
        var waiting: ?*dom.NodeBase = null;
        errdefer if (waiting) |root| destroyBuilt(root);
        defer self.settle();
        // Under the target while neither of them holds it, else under the first child the run gives
        // it: every other child's tree is one like that. `linksUnder` says no in a shadow root, and
        // for what has steps of its own, so only then is it asked which of the two it was.
        // (A form that was asked what it holds hears of each control by itself: `linksUnderUnheard`.)
        const waited_for = run.holds.form_associated and self.destination.counts.version.forms_watch;
        var links: ?dom.mutation.DetachedCopies = if (connected or waited_for) null else self.linksUnder(target);
        const held = connected or (links == null and dom.tree_ordered_map.inScope(target));
        for (run.nodes.items) |*node| {
            const base = try self.make(node, run.attributes.items, attribute_run);
            const top = node.parent == fast_fragment.Node.top_level;
            if (held and top) {
                self.standsAlone(base);
                const complete = waiting;
                waiting = base;
                if (complete) |root| {
                    self.settle();
                    try insertBuilt(root, target);
                }
                if (links == null) links = self.linksUnderNew(base);
            } else {
                const parent = if (top) target else made.items[node.parent];
                if (links) |*list| {
                    list.append(base, parent);
                } else {
                    self.standsAlone(base);
                    self.settle();
                    errdefer destroyBuilt(base);
                    try dom.mutation.appendParserBuilt(base, parent);
                }
            }
            made.appendAssumeCapacity(base);
        }
        self.settle();
        if (!held) if (links) |*list| list.end(target);
        if (waiting) |root| {
            waiting = null;
            try insertBuilt(root, target);
        }
    }
};

/// `root`, a node just made, with the subtree built under it, at the end of `target`.
fn insertBuilt(root: *dom.NodeBase, target: *dom.NodeBase) !void {
    errdefer destroyBuilt(root);
    try dom.mutation.insert(root, target, null, false);
}

fn destroyBuilt(root: *dom.NodeBase) void {
    if (dom.instance_bridge.getInstanceTyped(runtime.Instance, root)) |instance| dom.node_creation.destroyUninserted(instance);
}

/// HTML "create an element for a token" for an element the fast fragment parser's scanner
/// took (html_core.parser.fast_fragment): an HTML element with no `is` value and no
/// customelementregistry attribute, and no script. One whose name is no custom element's has no
/// custom element definition and is created uncustomized (DOM "create an element" step 6) with
/// no lookup. Any other is made as "create an element" says, its upgrade enqueued if it has one:
/// in the fragment case no constructor runs here (create-for-token step 8), so there is no
/// reaction scope either (steps 9 and 12). A control or an image gets no form owner (step 13):
/// it is a fragment's, whose form element pointer is in another tree.
pub fn createScannedElement(document: *runtime.Instance, registry: dom.custom_elements.RegistrySelection, node: *const fast_fragment.Node, attributes: []const fast_fragment.Attribute, attribute_run: ?*dom.element_attributes.ParserRun) !*runtime.Instance {
    const creation = @import("custom_elements/creation.zig");
    const wanted: creation.Creation = .{
        .document = document,
        .local_name = node.name(),
        .namespace = "http://www.w3.org/1999/xhtml",
        .is_value = null,
        .synchronous = false,
        .registry = registry,
    };
    const element = if (node.custom_name_len != 0) try creation.create(wanted) else try creation.createInternal(wanted, .uncustomized, .appropriate);
    errdefer dom.node_creation.destroyUninserted(element);
    if (node.attribute_count > 0) {
        var converted: [fast_fragment.max_attributes]TreeNode.Attribute = undefined;
        const list = attributes[node.first_attribute..][0..node.attribute_count];
        for (list, converted[0..list.len]) |attribute, *out| out.* = .{ .name = attribute.name, .value = attribute.value, .namespace = null };
        parser_script_execution.appendParsedAttributeSlice(element, converted[0..list.len], attribute_run);
    }
    return element;
}

/// A Text node with `data` in `document`, not inserted.
pub fn createText(ctx: runtime.Context, data: []const u8, document: *runtime.Instance) !*runtime.Instance {
    const text = try interfaces.Text.initWith(ctx.allocator, ctx, .{ .data = data });
    errdefer dom.node_creation.destroyUninserted(text);
    try node_document.set(text, document);
    return text;
}

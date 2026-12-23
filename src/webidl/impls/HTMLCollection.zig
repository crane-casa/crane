//! Implementation for HTMLCollection interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-htmlcollection
//! WHATWG DOM Standard §4.2.7
//!
//! An HTMLCollection is a live collection of elements. It's used for
//! document.getElementsByTagName, document.getElementsByClassName, etc.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const infra = @import("infra");
const invariant = @import("invariant");
const HTMLCollection = interfaces.HTMLCollection;
const engine = @import("engine");
const dom = @import("dom");
const live_collections = dom.live_collections;
const name_answers = dom.name_answers;
const node_holds = dom.node_holds;
const debug_checks = @import("builtin").mode == .debug;

pub const State = HTMLCollection.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// Internal state for HTMLCollection implementation
/// HTMLCollection is always a live collection that reflects DOM changes
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// Materialized entries carry generations because a valid cache spans reads.
    elements: infra.List(live_collections.Link),
    cache: live_collections.IndexCache = .{},
    /// Where script's names were found among `elements`.
    answers: name_answers.NameAnswers = .{},
    /// Debug: the tree version a list of controls was last compared at (`checkControls`).
    checked_at: if (debug_checks) ?u64 else void = if (debug_checks) null else {},
    cacheable: bool = true,

    /// Root node for live collection updates
    root: ?*runtime.Instance = null,

    /// The root's slab generation when the collection was made live. A
    /// collection script keeps can outlive its root; a mismatch means the
    /// root is gone and the collection is empty, never a read of freed memory.
    root_generation: u64 = 0,
    /// The collection HOLDS its root (refcount design 5h; WebKit's
    /// collections keep `Ref<ContainerNode> m_ownerNode`, Blink's
    /// LiveNodeListBase a traced `Member<ContainerNode> owner_node_`): one
    /// counted reference for its life, and its wrapper keeps the root's
    /// opaque root (`live_collections.root_slot`). Script that keeps only
    /// `root.getElementsByClassName('x')` keeps the root and its tree.
    root_hold: node_holds.MemberHold = .{},
    document_filter: live_collections.DocumentFilter = .images,
    fieldset_controls: bool = false,
    selected_options_only: bool = false,
    table_filter: live_collections.TableFilter = .bodies,

    /// How a LIVE collection rebuilds its elements from `root`: set by the
    /// producer (`makeLive`) and run when its version guard misses. Null for
    /// a static list filled by `addElement`.
    refill: ?Refill = null,

    /// Filter function for matching elements (for getElementsByClassName, etc.)
    filter_tag: ?runtime.DOMString = null,
    filter_class: ?runtime.DOMString = null,
    /// getElementsByTagName(NS)'s filter (`NameFilter`); its strings are owned.
    name_filter: NameFilter = .{},
    /// domindex1: a named-property collection's name (owned) and kind - a
    /// Document's named elements or its Window's named objects.
    named_items_name: ?runtime.DOMString = null,
    named_items_kind: live_collections.NamedKind = .document,

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): the root, in the collector's atomic pause (Blink's
    /// LiveNodeListBase traces owner_node_). Its members are found again in
    /// the root's tree on every read: not held, not traced.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = getInternal(instance) orelse return;
        self.root_hold.trace(tracer);
    }
    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{
            .allocator = allocator,
            .elements = infra.List(live_collections.Link).init(allocator),
        };
    }

    pub fn deinit(self: *InternalState) void {
        self.elements.deinit();
        self.answers.deinit(self.allocator);
        self.name_filter.deinit(self.allocator);
        if (self.named_items_name) |*name| name.deinit(self.allocator);
        if (self.filter_tag) |*tag| {
            tag.deinit(self.allocator);
        }
        if (self.filter_class) |*class| {
            class.deinit(self.allocator);
        }
    }
};

/// Rebuild a live collection from its root: add each element, in tree order,
/// with `addElement`. The collection has been cleared before it is called.
/// False means an incomplete refill, which must not be cached.
pub const Refill = *const fn (collection: *runtime.Instance, root: *runtime.Instance) bool;

/// Make `collection` LIVE over `root`: DOM's "a collection ... is live, it
/// reflects changes to its root". `refill` runs now and on each cache miss.
///
/// Collections were snapshots, and `children` is [SameObject] - the interface
/// caches the first one - so `el.children` answered with whatever the element
/// held the first time it was read, for the element's whole life.
fn makeLive(collection: *runtime.Instance, root: *runtime.Instance, refill: Refill) void {
    const internal = getInternal(collection) orelse return;
    internal.root = root;
    internal.root_generation = runtime.SlabAllocator.generationOf(root);
    internal.root_hold.take(collection, root, live_collections.root_slot);
    internal.refill = refill;
    _ = refresh(collection, internal);
}

/// `dom.live_collections`' element-children filter: `children` (DOM
/// ParentNode) is "an HTMLCollection collection rooted at this matching only
/// element children".
fn makeElementChildren(collection: *runtime.Instance, root: *runtime.Instance) void {
    // What an earlier collection of this node knew is not this one's.
    if (dom.instance_bridge.getNodeBase(@ptrCast(root))) |node| node.child_facts.elements_known = false;
    makeLive(collection, root, &refillElementChildren);
}

/// HTML 3.1.7 document tree accessors: the generated SameObject cache owns
/// the document-to-list edge; the collection holds the document (`makeLive`).
fn makeDocumentElements(collection: *runtime.Instance, document: *runtime.Instance, filter: live_collections.DocumentFilter) void {
    const internal = getInternal(collection) orelse return;
    internal.document_filter = filter;
    makeLive(collection, document, &refillDocumentElements);
}

fn refillDocumentElements(collection: *runtime.Instance, document: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    const root_base = dom.instance_bridge.getNodeBase(@ptrCast(document)) orelse return false;
    const Listed = struct {
        reader: dom.element_data.NodeReader,
        judged: dom.descendant_elements.Judged(DocumentNames),
        filter: live_collections.DocumentFilter,
        taken: Taken,

        pub inline fn visit(self: *@This(), node: *dom.NodeBase) bool {
            const data = self.reader.viewOf(node);
            if (!self.judged.passes(data.name)) return true;
            // HTML's link and anchor filters ask for PRESENCE, including an empty
            // value, and only a null-namespace href/name attribute counts.
            const wanted = switch (self.filter) {
                .links => dom.element_data.hasAttribute(data, "href"),
                .anchors => dom.element_data.hasAttribute(data, "name"),
                else => true,
            };
            return if (wanted) self.taken.take(node) else true;
        }
    };
    var listed: Listed = .{
        .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(document)) orelse return true,
        .judged = .{ .filter = &.{ .filter = internal.document_filter } },
        .filter = internal.document_filter,
        .taken = .{ .elements = &internal.elements },
    };
    dom.descendant_elements.forEach(root_base, &listed);
    if (@import("builtin").mode == .debug) dom.tree_ordered_map.noteListNames(document, &listed.judged);
    return listed.taken.end(collection);
}

/// The names a document's own collection (HTML 3.1.5) can take.
const DocumentNames = struct {
    filter: live_collections.DocumentFilter,

    pub fn matches(self: *const DocumentNames, name: *const dom.element_name.ElementName) bool {
        return switch (self.filter) {
            .images => name.is(.html, "img"),
            .embeds => name.is(.html, "embed"),
            .forms => name.is(.html, "form"),
            .scripts => name.is(.html, "script"),
            .links => name.is(.html, "a") or name.is(.html, "area"),
            .anchors => name.is(.html, "a"),
        };
    }
};

/// domindex1: HTML 3.1.7 / 7.2.2.3 step 4's collection, "rooted at the
/// Document node, whose filter matches only named elements [objects] with the
/// name name". Live like the rest, over the document's tree version; its
/// contents come from the document's maps (dom.tree_ordered_map), in tree
/// order, so a refill after a change is the matches, not a document walk.
fn makeNamedItems(collection: *runtime.Instance, document: *runtime.Instance, kind: live_collections.NamedKind, name: []const u8) error{OutOfMemory}!void {
    const internal = getInternal(collection) orelse return;
    const owned = try runtime.DOMString.initDupe(internal.allocator, name);
    if (internal.named_items_name) |*old| old.deinit(internal.allocator);
    internal.named_items_name = owned;
    internal.named_items_kind = kind;
    makeLive(collection, document, &refillNamedItems);
}

fn refillNamedItems(collection: *runtime.Instance, document: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    const name = internal.named_items_name orelse return false;
    dom.tree_ordered_map.collectNamed(document, internal.named_items_kind, name.asSlice(), collection, addElement) catch return false;
    return true;
}

fn makeFormControls(collection: *runtime.Instance, root: *runtime.Instance, fieldset: bool) void {
    const internal = getInternal(collection) orelse return;
    internal.fieldset_controls = fieldset;
    // Which elements are listed and which form owns each is read from the
    // tree (form_associated.formOwner: ancestors, the form attribute and
    // the IDs it names, input types), and from the two association changes
    // that are not mutations - a parser association recorded, a
    // form-associated custom element's upgrade (dom.refcount.
    // formAssociationChanged). A document has a number that moves with a
    // change of any of those, and with no other (dom.form_watch): it keys
    // these collections as the tree version keys the rest (formnamed;
    // form.elements.namedItem refilled once per item before).
    internal.cacheable = true;
    makeLive(collection, root, &refillFormControls);
}

fn makeSelectOptions(collection: *runtime.Instance, select: *runtime.Instance, selected_only: bool) void {
    const internal = getInternal(collection) orelse return;
    internal.selected_options_only = selected_only;
    // selectedOptions also depends on IDL selectedness, not just attributes.
    internal.cacheable = !selected_only;
    makeLive(collection, select, &refillSelectOptions);
}

fn liveRoot(collection: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(collection) orelse return null;
    return @import("html").forms.liveChild(internal.root, internal.root_generation);
}

fn makeTable(collection: *runtime.Instance, root: *runtime.Instance, filter: live_collections.TableFilter) void {
    const internal = getInternal(collection) orelse return;
    internal.table_filter = filter;
    // HTML 4.9 table membership depends only on the tree. The shared
    // document version also invalidates named reads after attribute changes.
    internal.cacheable = true;
    makeLive(collection, root, &refillTable);
}

fn refillTable(collection: *runtime.Instance, root: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    if (liveRoot(collection) == null) return false;
    const Visitor = struct {
        fn append(target: *runtime.Instance, element: *runtime.Instance) anyerror!void {
            try addElement(target, element);
        }
    };
    @import("html").tables.forEach(root, internal.table_filter, collection, Visitor.append) catch return false;
    return true;
}

fn refillSelectOptions(collection: *runtime.Instance, select: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    if (liveRoot(collection) == null) return false;
    const multiple = interfaces.HTMLSelectElement.get_multiple(select) catch return false;
    // Resolve single-select selectedness once, not once per option: O(options).
    const selected_index = if (internal.selected_options_only and !multiple)
        interfaces.HTMLSelectElement.get_selectedIndex(select) catch return false
    else
        -1;
    const Visitor = struct {
        collection: *runtime.Instance,
        selected_only: bool,
        multiple: bool,
        selected_index: i32,
        index: usize = 0,
        fn append(self: *@This(), option: *runtime.Instance) anyerror!void {
            const index = self.index;
            self.index += 1;
            if (self.selected_only) {
                if (self.multiple) {
                    if (!(try interfaces.HTMLOptionElement.get_selected(option))) return;
                } else if (self.selected_index < 0 or index != @as(usize, @intCast(self.selected_index))) return;
            }
            try addElement(self.collection, option);
        }
    };
    var visitor = Visitor{ .collection = collection, .selected_only = internal.selected_options_only, .multiple = multiple, .selected_index = selected_index };
    @import("html").forms.options.forEach(select, &visitor, Visitor.append) catch return false;
    return true;
}

fn refillFormControls(collection: *runtime.Instance, owner: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    var taken: Taken = .{ .elements = &internal.elements };
    const ids = takeControls(&taken, internal, owner, false);
    if (live_collections.nodeDocument(owner)) |document| {
        _ = live_collections.watchForms(document, dom.instance_bridge.getNodeBase(@ptrCast(owner)), ids);
    }
    return taken.end(collection);
}

/// Take the controls of `owner`, a form, or a fieldset if `internal` says so: a form's listed elements, but for image buttons
/// "for historical reasons" (HTML 4.10.3 `elements`), and the listed elements below a fieldset, whoever owns them (4.10.15). The
/// IDs they name their forms by (html.forms.held_elements). `asking`: a Debug build's comparison, each element asked.
fn takeControls(taken: *Taken, internal: *const InternalState, owner: *runtime.Instance, asking: bool) u32 {
    const forms = @import("html").form_associated;
    if (internal.fieldset_controls) {
        var listed: BelowFieldset = .{ .taken = taken, .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(owner)) orelse return 0 };
        dom.descendant_elements.forEach(dom.node_base.ofState(owner.state), &listed);
        // Whoever owns them: a control's form is not asked for.
        return 0;
    }
    var held = if (asking) forms.heldByAsking(owner) else forms.heldBy(owner);
    while (held.next()) |element| {
        if (element.stateAs(interfaces.HTMLImageElement.State) != null or forms.isImageButton(element)) continue;
        if (!taken.take(dom.node_base.ofState(element.state))) break;
    }
    return held.ids;
}

/// The walk that finds the listed elements below a fieldset. Of most elements it reads a word, the address of their name.
const BelowFieldset = struct {
    reader: dom.element_data.NodeReader,
    taken: *Taken,

    pub inline fn visit(self: *@This(), node: *dom.NodeBase) bool {
        return if (dom.form_watch.nameMatters(self.reader.viewOf(node).name)) self.take(node) else true;
    }

    noinline fn take(self: *@This(), node: *dom.NodeBase) bool {
        return if (@import("html").form_associated.isListed(node.instance())) self.taken.take(node) else true;
    }
};

/// Debug: a list of controls that says it is unchanged is what a walk finds now, asked again whenever the page changed since
/// (HTMLFormElement's `checkNamed`).
fn checkControls(internal: *InternalState) void {
    const owner = internal.root_hold.get() orelse return;
    const document = live_collections.nodeDocument(owner) orelse return;
    const version = live_collections.treeVersion(document) orelse return;
    if (internal.checked_at == version or !dom.refcount.comparesForms(document)) return;
    internal.checked_at = version;
    var elements = infra.List(live_collections.Link).init(internal.allocator);
    defer elements.deinit();
    var taken: Taken = .{ .elements = &elements };
    _ = takeControls(&taken, internal, owner, true);
    if (taken.failed or !taken.flush()) return;
    const now = elements.toSlice();
    const kept = internal.elements.toSlice();
    invariant.assert(now.len == kept.len, @src());
    for (now, kept) |a, b| invariant.assert(a.instance == b.instance, @src());
}

/// The element children of `root`, in tree order - by the tree's own links
/// (NodeBase), as `refillNames` walks: a Node interface read per child is a
/// state-table lookup each (lane perf2's profile).
fn refillElementChildren(collection: *runtime.Instance, root: *runtime.Instance) bool {
    const root_base = dom.instance_bridge.getNodeBase(@ptrCast(root)) orelse return false;
    var child = root_base.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        addElement(collection, instanceOfBase(node) orelse continue) catch return false;
    }
    return true;
}

fn instanceOfBase(node: *dom.NodeBase) ?*runtime.Instance {
    return @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
}

/// The filters of DOM's "list of elements with qualified name" and "list of
/// elements with namespace and local name" (getElementsByTagName and
/// getElementsByTagNameNS), fixed when the collection is made: the spec
/// reads whether root's node document is an HTML document in its steps, so
/// a list made in an HTML document keeps lowercasing for HTML elements after
/// its root moves to an XML one (dom/nodes/Element-getElementsByTagName-
/// change-document-HTMLNess.html).
const NameFilter = struct {
    mode: Mode = .none,
    /// The qualified name or the local name, as given; owned.
    name: ?[]u8 = null,
    /// The qualified name in ASCII lowercase, for `.html_qualified`; owned.
    lower: ?[]u8 = null,
    /// The namespace, for `.namespace` and `.both` (null: no namespace); owned.
    namespace: ?[]u8 = null,

    const Mode = enum {
        none,
        /// Every descendant element ("*", or "*" and "*").
        any,
        /// Qualified name `name` (not an HTML document).
        qualified,
        /// An HTML element whose qualified name is `lower`, or any other
        /// whose qualified name is `name` (an HTML document).
        html_qualified,
        /// Local name `name`, any namespace (namespace "*").
        local,
        /// Namespace `namespace`, any local name (local name "*").
        namespace,
        /// Namespace `namespace` and local name `name`.
        both,
    };

    fn deinit(self: *NameFilter, allocator: std.mem.Allocator) void {
        if (self.name) |name| allocator.free(name);
        if (self.lower) |lower| allocator.free(lower);
        if (self.namespace) |namespace| allocator.free(namespace);
        self.* = .{};
    }

    /// Whether an element named `name` is one of the list's.
    pub fn matches(self: *const NameFilter, name: *const dom.element_name.ElementName) bool {
        return switch (self.mode) {
            .none => false,
            .any => true,
            .qualified => std.mem.eql(u8, name.qualified_name, self.name.?),
            .html_qualified => std.mem.eql(u8, name.qualified_name, if (name.isHtml()) self.lower.? else self.name.?),
            .local => std.mem.eql(u8, name.local_name, self.name.?),
            .namespace => sameOptional(name.namespace_uri, self.namespace),
            .both => sameOptional(name.namespace_uri, self.namespace) and std.mem.eql(u8, name.local_name, self.name.?),
        };
    }
};

fn sameOptional(a: ?[]const u8, b: ?[]const u8) bool {
    if (a) |left| return if (b) |right| std.mem.eql(u8, left, right) else false;
    return b == null;
}

/// `dom.live_collections`' qualified-name filter: DOM's "list of elements
/// with qualified name `qualifiedName`" for `root`.
///
/// Spec: https://dom.spec.whatwg.org/#concept-getelementsbytagname
fn makeQualifiedName(collection: *runtime.Instance, root: *runtime.Instance, qualified_name: []const u8) error{OutOfMemory}!void {
    const internal = getInternal(collection) orelse return;
    internal.name_filter.deinit(internal.allocator);
    // 1. "If qualifiedName is U+002A (*), then return an HTMLCollection
    //    rooted at root, whose filter matches only descendant elements."
    if (std.mem.eql(u8, qualified_name, "*")) {
        internal.name_filter.mode = .any;
    } else {
        const name = try internal.allocator.dupe(u8, qualified_name);
        internal.name_filter.name = name;
        // 2. "Otherwise, if root's node document is an HTML document":
        //    an HTML element's qualified name is compared with qualifiedName
        //    in ASCII lowercase, any other's with qualifiedName as given.
        if (inHtmlDocument(root)) {
            const lower = try internal.allocator.alloc(u8, qualified_name.len);
            internal.name_filter.lower = std.ascii.lowerString(lower, qualified_name);
            internal.name_filter.mode = .html_qualified;
        } else {
            // 3. "Otherwise ... whose qualified name is qualifiedName."
            internal.name_filter.mode = .qualified;
        }
    }
    makeLive(collection, root, &refillNames);
}

/// `dom.live_collections`' namespace-and-local-name filter: DOM's "list of
/// elements with namespace `namespace` and local name `localName`".
///
/// Spec: https://dom.spec.whatwg.org/#concept-getelementsbytagnamens
fn makeNamespaceLocalName(collection: *runtime.Instance, root: *runtime.Instance, namespace_in: ?[]const u8, local_name: []const u8) error{OutOfMemory}!void {
    const internal = getInternal(collection) orelse return;
    internal.name_filter.deinit(internal.allocator);
    // 1. "If namespace is the empty string, then set it to null."
    const namespace: ?[]const u8 = if (namespace_in) |ns| (if (ns.len == 0) null else ns) else null;
    const any_namespace = if (namespace) |ns| std.mem.eql(u8, ns, "*") else false;
    const any_local = std.mem.eql(u8, local_name, "*");
    if (any_namespace and any_local) {
        // 2. Both "*": every descendant element.
        internal.name_filter.mode = .any;
    } else if (any_namespace) {
        // 3. Namespace "*": local name localName.
        internal.name_filter.name = try internal.allocator.dupe(u8, local_name);
        internal.name_filter.mode = .local;
    } else {
        if (namespace) |ns| internal.name_filter.namespace = try internal.allocator.dupe(u8, ns);
        if (any_local) {
            // 4. Local name "*": namespace namespace.
            internal.name_filter.mode = .namespace;
        } else {
            // 5. Namespace namespace and local name localName.
            internal.name_filter.name = try internal.allocator.dupe(u8, local_name);
            internal.name_filter.mode = .both;
        }
    }
    makeLive(collection, root, &refillNames);
}

/// Whether `root`'s node document is an HTML document.
fn inHtmlDocument(root: *runtime.Instance) bool {
    const document = live_collections.nodeDocument(root) orelse return false;
    return dom.document_internals.getDocumentType(document) == .html;
}

/// The elements a refill takes, in tree order, and whether there was no memory for one. They go to the list a batch at a
/// time: one at a time was 60 instructions an element taken.
const Taken = struct {
    elements: *infra.List(live_collections.Link),
    batch: [32]live_collections.Link = undefined,
    waiting: usize = 0,
    failed: bool = false,

    inline fn take(self: *Taken, node: *dom.NodeBase) bool {
        self.batch[self.waiting] = .to(node.instance());
        self.waiting += 1;
        return self.waiting < self.batch.len or self.flush();
    }

    noinline fn flush(self: *Taken) bool {
        self.elements.appendSlice(self.batch[0..self.waiting]) catch {
            self.failed = true;
            return false;
        };
        self.waiting = 0;
        return true;
    }

    /// The refill's answer: `collection` has what was taken.
    fn end(self: *Taken, collection: *runtime.Instance) bool {
        if (!self.failed) _ = self.flush();
        collection.getState(State).own.length = @intCast(self.elements.size());
        return !self.failed;
    }
};

/// `root`'s descendant elements, in tree order, that the name filter
/// matches (dom.descendant_elements): each name is compared once, at the
/// first element with it.
fn refillNames(collection: *runtime.Instance, root: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    const root_base = dom.instance_bridge.getNodeBase(@ptrCast(root)) orelse return false;
    const Names = struct {
        reader: dom.element_data.NodeReader,
        judged: dom.descendant_elements.Judged(NameFilter),
        taken: Taken,

        pub inline fn visit(self: *@This(), node: *dom.NodeBase) bool {
            return if (self.judged.passes(self.reader.viewOf(node).name)) self.taken.take(node) else true;
        }
    };
    var names: Names = .{
        // No Element installed its data: there is no element.
        .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(root)) orelse return true,
        .judged = .{ .filter = &internal.name_filter },
        .taken = .{ .elements = &internal.elements },
    };
    dom.descendant_elements.forEach(root_base, &names);
    if (@import("builtin").mode == .debug) if (live_collections.nodeDocument(root)) |document| dom.tree_ordered_map.noteListNames(document, &names.judged);
    return names.taken.end(collection);
}

/// `dom.live_collections`' class-names filter: DOM's "list of elements with
/// class names `classNames`" for `root`, for a non-empty set of classes.
///
/// Spec: https://dom.spec.whatwg.org/#concept-getelementsbyclassname
/// "3. Return an HTMLCollection rooted at root, whose filter matches
///  descendant elements that have all their classes in classes."
///
/// The class names are kept as given and parsed on each refill: the ordered
/// set parser's tokens are the ASCII-whitespace-separated pieces, and a
/// duplicate changes nothing about "all their classes".
fn makeClassNames(collection: *runtime.Instance, root: *runtime.Instance, class_names: []const u8) error{OutOfMemory}!void {
    const internal = getInternal(collection) orelse return;
    if (internal.filter_class) |*old| old.deinit(internal.allocator);
    internal.filter_class = try runtime.DOMString.initDupe(internal.allocator, class_names);
    makeLive(collection, root, &refillClassNames);
}

/// `root`'s descendant elements, in tree order, that have every class the
/// collection's class names name. "The comparisons for the classes must be
/// done in an ASCII case-insensitive manner if root's node document's mode is
/// "quirks"; otherwise in an identical to manner" - read at each refill, as
/// the comparison is made.
///
/// The walk (dom.descendant_elements) reads each element's classes in
/// place, as the class selector does: the wanted classes are ids of the
/// Browser's attribute values, read once per refill, and each element's
/// class value's token list - split once per distinct value - is compared by
/// id (dom.element_data.ClassSet; lane nd2 batch 3). Through the Node and
/// Element interfaces, a refill of a 3,000-element document read four
/// state-table lookups and an attribute scan per node: 97% of a
/// getElementsByClassName call (lane perf2's profile).
fn refillClassNames(collection: *runtime.Instance, root: *runtime.Instance) bool {
    const internal = getInternal(collection) orelse return false;
    const class_names = if (internal.filter_class) |c| c.asSlice() else return false;
    const root_base = dom.instance_bridge.getNodeBase(@ptrCast(root)) orelse return false;
    const scope = runtime.BrowserScope.ofInstance(root);
    const Classes = struct {
        reader: dom.element_data.NodeReader,
        wanted: dom.element_data.ClassSet,
        taken: Taken,

        pub inline fn visit(self: *@This(), node: *dom.NodeBase) bool {
            // Most elements have no class, and are asked nothing more.
            if (self.reader.classIdOf(node) == .empty) return true;
            return if (self.wanted.matches(self.reader.viewOf(node))) self.taken.take(node) else true;
        }
    };
    var classes: Classes = .{
        .reader = dom.element_data.NodeReader.of(scope) orelse return true,
        .wanted = .init(scope, class_names, isQuirksMode(root)),
        .taken = .{ .elements = &internal.elements },
    };
    // Tree order over root's descendants (root itself is not one).
    dom.descendant_elements.forEach(root_base, &classes);
    return classes.taken.end(collection);
}

/// Whether `root`'s node document is in quirks mode: its compatMode is
/// "BackCompat" exactly when its mode is "quirks".
fn isQuirksMode(root: *runtime.Instance) bool {
    const document = if ((interfaces.Node.get_nodeType(root) catch 0) == interfaces.Node.get_DOCUMENT_NODE())
        root
    else
        (interfaces.Node.get_ownerDocument(root) catch null) orelse return false;
    var mode = interfaces.Document.get_compatMode(document) catch return false;
    defer mode.deinit(root.ctx.allocator);
    return std.mem.eql(u8, mode.asSlice(), "BackCompat");
}

/// Bring a live collection up to date with its root. True when its
/// elements are known to match an unmoved tree version
/// (live_collections.IndexCache.fresh), false when they must each be
/// checked in full. Either way an element is read through
/// live_collections.Link.get.
fn refresh(instance: *runtime.Instance, internal: *InternalState) bool {
    const refill = internal.refill orelse return false;
    const root = internal.root orelse return false;
    // Nothing changed since the last full check: one registry read.
    const root_base = internal.root_hold.liveBase();
    if (root_base) |base| if (isUnchanged(internal, base)) return true;
    const link = live_collections.Link{ .instance = root, .generation = internal.root_generation };
    if (link.get() == null) {
        internal.cache = .{};
        clear(instance);
        return false;
    }
    if (isChildren(internal)) if (root_base) |base| {
        clear(instance);
        // A failed refill must never become a kept partial result.
        base.child_facts.elements_known = refill(instance, root);
        return base.child_facts.elements_known;
    };
    if (internal.cacheable) {
        const document = live_collections.nodeDocument(root);
        // A form's controls stand until a change that can touch them: the refill below reads under the number watched from now.
        const version = if (document) |doc| (if (isControls(internal)) live_collections.watchForms(doc, root_base, 0) else live_collections.treeVersion(doc)) else null;
        const valid = internal.cache.begin(link, document, version);
        if (root_base) |base| internal.cache.keyDocument(base);
        if (valid) return true;
    }
    clear(instance);
    const kept = internal.elements.outsideBytes();
    const filled = refill(instance, root);
    // The array the elements are kept in grew (`clear` keeps it): the engine
    // counts what this list's wrapper keeps alive again (GitHub #321).
    if (internal.elements.outsideBytes() != kept) engine.instanceStorageChanged(instance);
    // A failed refill must never become a cached partial result.
    if (!filled) {
        internal.cache = .{};
        internal.cache.length = @intCast(internal.elements.size());
        return false;
    }
    internal.cache.length = @intCast(internal.elements.size());
    // Just refilled under a tree version: every element is alive.
    return internal.cache.version != null;
}

/// Whether this collection is its root's `children`.
inline fn isChildren(internal: *const InternalState) bool {
    return internal.refill == @as(?Refill, &refillElementChildren);
}

/// Whether `elements` is what the collection's root, whose node is `root`, has now. A `children` collection's is until a
/// child is linked or unlinked, which the node says (NodeBase.ChildFacts.elements_known; a node has one such collection
/// at a time: [SameObject]); a form's controls until a change that can touch them; any other's until the document's tree
/// version moves.
inline fn isUnchanged(internal: *const InternalState, root: *const dom.NodeBase) bool {
    if (isChildren(internal)) {
        if (comptime debug_checks) if (root.child_facts.elements_known) checkChildren(internal, root);
        return root.child_facts.elements_known;
    }
    if (isControls(internal)) {
        const same = internal.cache.freshForms(root);
        if (comptime debug_checks) if (same) checkControls(@constCast(internal));
        return same;
    }
    return internal.cacheable and internal.cache.fresh(root);
}

/// Whether this collection is a form's or a fieldset's `elements`.
inline fn isControls(internal: *const InternalState) bool {
    return internal.refill == @as(?Refill, &refillFormControls);
}

/// Debug: a `children` collection that says it is unchanged is the tree's - its first elements, so that a test's loop over
/// a long one stays one walk.
fn checkChildren(internal: *const InternalState, root: *const dom.NodeBase) void {
    const bound = 64;
    const elements = internal.elements.toSlice();
    var at: usize = 0;
    var child = root.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        if (at == bound) return;
        invariant.assert(at < elements.len and elements[at].instance == node.registeredInstance(), @src());
        at += 1;
    }
    invariant.assert(at == elements.len, @src());
}

/// Named reads already inspect the whole buffer. Validate it before exposing
/// any element; item() checks just its own entry to keep indexed loops linear.
fn refreshNamed(instance: *runtime.Instance, internal: *InternalState) void {
    if (refresh(instance, internal)) return;
    for (internal.elements.toSlice()) |link| {
        if (link.get() == null) {
            forget(internal);
            _ = refresh(instance, internal);
            return;
        }
    }
}

/// This HTMLCollection's state, or null when `instance` is not an
/// HTMLCollection (an HTMLOptionsCollection, an HTMLFormControlsCollection
/// are): the brand check, as ProcessingInstruction's and HTMLLinkElement's
/// (lane crash1 b2, the SAFETY item of perf3 D1). dom.live_collections.rootOf
/// is "the owner-checked live root" of whatever collection it is given. The
/// unchecked cast this replaces (InternalStateAccessor:
/// `instance.getState(State)`) read another type's State at this one's
/// `own._internal` offset as a pointer.
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Other impls make a collection live through dom.live_collections.
    live_collections.install(.{ .element_children = &makeElementChildren, .class_names = &makeClassNames, .qualified_name = &makeQualifiedName, .namespace_local_name = &makeNamespaceLocalName, .document_elements = &makeDocumentElements, .form_controls = &makeFormControls, .select_options = &makeSelectOptions, .table = &makeTable, .root = &liveRoot, .named_items = &makeNamedItems });
}

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);

    // Initialize internal state
    const state = instance.getState(State);
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = InternalState.init(allocator);
    state.own._internal = internal;

    // Initialize length to 0
    state.own.length = 0;

    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        // An element's children collection is cached raw in its rare data;
        // it lets go of it now, while this still holds the element - the
        // next read makes another (WebKit's ~HTMLCollection removes its
        // cache entry). A collection no script saw is freed while its
        // element lives (dom.same_object_cache `keepCollection`).
        if (internal.root_hold.get()) |owner| @import("dom").same_object_cache.collectionFreed(owner, instance);
        internal.root_hold.release(instance, live_collections.root_slot);
        internal.deinit();

        // Return the block itself, not just what it points to.
        // `internal.deinit()` releases the strings and lists the state
        // OWNS; without this the state struct stays allocated for the
        // life of the process - measured at 208 bytes per discarded
        // element across the impls still doing it this way.
        runtime.arenaOf(instance).destroy(InternalState, internal);
        state.own._internal = null;
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Getter for length
/// Spec: https://dom.spec.whatwg.org/#dom-htmlcollection-length
/// Returns the number of elements in the collection.
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return 0;
    _ = refresh(instance, internal);
    return @intCast(internal.elements.size());
}

/// Operation: item(index)
/// Spec: https://dom.spec.whatwg.org/#dom-htmlcollection-item
/// Returns the element at the given index, or null if out of bounds.
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    _ = refresh(instance, internal);
    // Return null for out of bounds per spec
    const link = internal.elements.get(index) orelse return null;
    if (link.get()) |element| {
        internal.cache.remember(index, element);
        return element;
    }
    forget(internal);
    _ = refresh(instance, internal);
    const replacement = internal.elements.get(index) orelse return null;
    const element = replacement.get() orelse return null;
    internal.cache.remember(index, element);
    return element;
}

/// Operation: namedItem(name)
/// Spec: https://dom.spec.whatwg.org/#dom-htmlcollection-nameditem
/// Returns the first element with the given id or name attribute.
///
/// The namedItem(name) method steps are to return the first element in the
/// collection for which at least one of the following is true:
/// - it has an ID which is name;
/// - it is in the HTML namespace and has a name attribute whose value is name;
/// or null if there is no such element.
pub fn call_namedItem(instance: *runtime.Instance, name: runtime.DOMString) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    refreshNamed(instance, internal);
    const name_slice = name.asSlice();

    // Empty name returns null
    if (name_slice.len == 0) return null;

    for (internal.elements.toSlice()) |link| {
        const element = link.get() orelse continue;
        const names = namesOf(element) orelse continue;
        if (names.has(name_slice)) return element;
    }

    return null;
}

/// The next read fills the collection again.
fn forget(internal: *InternalState) void {
    internal.cache = .{};
    if (isChildren(internal)) if (internal.root_hold.liveBase()) |root| {
        root.child_facts.elements_known = false;
    };
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621): the answers of a collection whose tree has not changed since it was
// last filled. Another's is filled by the generic callback, which may allocate.
// `inline`: "an item, no item, or ask the generic callback" is three answers,
// which a function returns through memory, and the caller read it back wider
// than it was written: one stalled load a call.
// ----------------------------------------------------------------------------

inline fn unchangedElements(state: *const State) error{AskGeneric}![]const live_collections.Link {
    const internal = state.own._internal orelse return error.AskGeneric;
    if (internal.refill != null) {
        const root = internal.root_hold.liveBase() orelse return error.AskGeneric;
        if (!isUnchanged(internal, root)) return error.AskGeneric;
    }
    return internal.elements.toSlice();
}

/// It answers for every collection, and fills the one that has to be: filling one reaches nothing of V8's (NodeList.direct_length).
pub inline fn direct_length(collection: dom.WithState(State)) u32 {
    const elements = unchangedElements(collection.state) catch return refreshedLength(collection.instance);
    return @intCast(elements.len);
}

noinline fn refreshedLength(collection: *const runtime.Instance) u32 {
    const internal = getInternal(@constCast(collection)) orelse return 0;
    _ = refresh(@constCast(collection), internal);
    return @intCast(internal.elements.size());
}

pub inline fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const dom.NodeBase {
    dom.work_counts.add(.list_items);
    const elements = try unchangedElements(state);
    if (index >= elements.len) return null;
    return dom.node_base.ofState((elements[index].get() orelse return error.AskGeneric).state);
}

/// NodeList.direct_item_run's of a collection: none of one that has to be filled first.
pub fn direct_item_run(state: *const State, from: u32, nodes: []*const dom.NodeBase) u32 {
    return live_collections.runOf(unchangedElements(state) catch return 0, from, nodes);
}

/// NodeList.direct_item_place's.
pub fn direct_item_place(state: *const State, node: *const dom.NodeBase, from: u32) error{AskGeneric}!?u32 {
    return live_collections.placeOf(try unchangedElements(state), node, from);
}

/// `namedItem(name)`, and `collection[name]`. Of the controls of a form more than one may have the name, and then
/// HTMLFormControlsCollection's answer is a list of them and HTMLCollection's the first: the generic callback's.
pub inline fn direct_namedItem(state: *const State, name: *dom.CallText) error{AskGeneric}!?*const dom.NodeBase {
    const elements = try unchangedElements(state);
    const internal = state.own._internal.?;
    const place = if (internal.answers.has(name) and namesKnown(internal)) name_answers.NameAnswers.placeOf(name) else try findPlace(internal, name);
    if (comptime debug_checks) checkPlace(internal, name, place);
    if (place < elements.len) return dom.node_base.ofState((elements[place].get() orelse return error.AskGeneric).state);
    if (place == name_answers.several) return error.AskGeneric;
    return null;
}

/// Whether no element of the list has another ID or name since the answers were given. The document's version says so of most
/// lists, and `unchangedElements` asked it; a node says it of its `children` (NodeBase.ChildFacts.names_known).
inline fn namesKnown(internal: *const InternalState) bool {
    if (!isChildren(internal)) return true;
    return (internal.root_hold.liveBase() orelse return false).child_facts.names_known;
}

/// Where `name` is among the elements, looked for and kept.
noinline fn findPlace(internal: *InternalState, name: *dom.CallText) error{AskGeneric}!name_answers.Place {
    const elements = internal.elements.toSlice();
    if (elements.len == 0 or name.len == 0) return name_answers.nobody;
    const first = elements[0].get() orelse return error.AskGeneric;
    const scope = runtime.BrowserScope.ofInstance(first);
    // The name as an attribute value's number: with none, no attribute of the Browser has the value.
    const values = dom.attribute_values.tableOf(scope) orelse return name_answers.nobody;
    const wanted = values.recallText(name);
    const known = namesKnown(internal);
    if (known) if (internal.answers.again(wanted)) |place| {
        internal.answers.tell(name, place);
        return place;
    };
    // A list with no root is as it was filled, and nothing says when a name in it changes.
    if (internal.refill == null) return if (wanted == .empty) name_answers.nobody else placeOf(internal, scope, wanted);
    if (!known) {
        internal.answers.end();
        if (internal.root_hold.liveBase()) |root| root.child_facts.names_known = true;
    }
    const stamps = dom.agent_hosts.stampsOf(first.ctx);
    internal.answers.begin(stamps);
    const place = if (wanted == .empty) name_answers.nobody else try placeOf(internal, scope, wanted);
    internal.answers.keep(stamps, name, wanted, place);
    return place;
}

/// Where the element named `wanted` is: the first of them, or `several` when more than one of a form's controls is.
fn placeOf(internal: *InternalState, scope: *runtime.BrowserScope, wanted: dom.attribute_values.ValueId) error{AskGeneric}!name_answers.Place {
    const elements = internal.elements.toSlice();
    const reader = dom.element_data.NodeReader.of(scope) orelse return error.AskGeneric;
    const unique = namesAreLists(internal);
    var makes_table = false;
    if (internal.answers.tableNow(elements.len, &makes_table)) |table| return table.places.get(wanted) orelse name_answers.nobody;
    if (makes_table) if (try tableOfNames(internal, reader)) |table| return table.places.get(wanted) orelse name_answers.nobody;
    var found = name_answers.nobody;
    for (elements, 0..) |link, place| {
        const element = link.get() orelse return error.AskGeneric;
        if (!isNamed(reader.viewOf(dom.node_base.ofState(element.state)), wanted)) continue;
        if (!unique) return @intCast(place);
        if (found != name_answers.nobody) return name_answers.several;
        found = @intCast(place);
    }
    return found;
}

/// Every name of the list. Null when there is no memory: the list is walked.
noinline fn tableOfNames(internal: *InternalState, reader: dom.element_data.NodeReader) error{AskGeneric}!?*name_answers.NameAnswers.Table {
    const unique = namesAreLists(internal);
    const table = internal.answers.newTable(internal.allocator) catch return null;
    for (internal.elements.toSlice(), 0..) |link, place| {
        const element = link.get() orelse return error.AskGeneric;
        const data = reader.viewOf(dom.node_base.ofState(element.state));
        for (data.data.stored()) |entry| {
            if (entry.name != id_attribute and !(entry.name == name_attribute and data.name.isHtml())) continue;
            table.add(internal.allocator, entry.value, @intCast(place), unique) catch return null;
        }
    }
    table.stamp = internal.answers.stamp;
    return table;
}

/// Whether a name more than one element has is another answer than the first of them: of `form.elements`
/// (HTMLFormControlsCollection.namedItem).
inline fn namesAreLists(internal: *const InternalState) bool {
    return isControls(internal) and !internal.fieldset_controls;
}

const id_attribute = dom.attribute_names.comptimeLocalId("id");
const name_attribute = dom.attribute_names.comptimeLocalId("name");

/// DOM 4.2.10.2: "it has an ID which is key; it is in the HTML namespace and has a name attribute whose value is key" - both
/// attributes in no namespace, as Element.id and the browsers' name reads.
inline fn isNamed(data: dom.element_data.View, wanted: dom.attribute_values.ValueId) bool {
    for (data.data.stored()) |entry| {
        if (entry.value != wanted) continue;
        if (entry.name == id_attribute or (entry.name == name_attribute and data.name.isHtml())) return true;
    }
    return false;
}

/// Debug: what a direct read answers is what a walk along the list finds, by the names' own bytes.
fn checkPlace(internal: *const InternalState, name: *const dom.CallText, place: name_answers.Place) void {
    var found = name_answers.nobody;
    for (internal.elements.toSlice(), 0..) |link, at| {
        const names = namesOf(link.get() orelse return) orelse continue;
        if (name.len == 0 or !names.has(name.bytes())) continue;
        found = if (found != name_answers.nobody) name_answers.several else @intCast(at);
        if (found == name_answers.several or !namesAreLists(internal)) break;
    }
    invariant.assert(found == place, @src());
}

/// The two strings an element of the collection is named by, read in place:
/// its ID (Element.id) and its `name` attribute, in no namespace as the ID
/// is. namedItem and the supported property names read both here, so
/// they cannot disagree, and neither copies a string per element (a named
/// read of form.elements made four copies per control).
const ElementNames = struct {
    id: []const u8,
    name: ?[]const u8,

    /// Whether it is named `name`, which is not empty.
    fn has(self: ElementNames, name: []const u8) bool {
        return std.mem.eql(u8, self.id, name) or if (self.name) |own| std.mem.eql(u8, own, name) else false;
    }
};

fn namesOf(element: *runtime.Instance) ?ElementNames {
    const data = dom.element_data.of(element) orelse return null;
    // DOM 4.2.10.2: an element names the collection by its `name` attribute
    // only when it "is in the HTML namespace" - namedItem's second case and
    // the supported property names' alike. Any element's name counted, so a
    // non-HTML element's was found by name, listed by
    // Object.getOwnPropertyNames and `in` (dom/nodes/Element-children.html,
    // Element- and Document-getElementsByTagName.html,
    // dom/collections/HTMLCollection-supported-property-names.html; Chrome
    // 157, Firefox 160 and Safari 27.2 pass). The name attribute is the one in
    // no namespace, as every attribute HTML and DOM name is and as the three
    // read it (Blink Element::GetNameAttribute, WebKit getNameAttribute, Gecko
    // nsGkAtoms::name in kNameSpaceID_None): `setAttributeNS('urn:x', 'name',
    // 'a')` names nothing.
    const name: ?[]const u8 = if (data.name.isHtml()) data.findValue(null, "name") else null;
    return .{ .id = data.idValue(), .name = name };
}

/// Whether `name` is one of the collection's supported property names
/// (WebIDL 3.9.7 step 1 for one name): its non-empty ids and names, which
/// are exactly the strings namedItem finds an element for - read through
/// the same attribute reads as `getSupportedPropertyNames`, so the two
/// answers cannot differ. WebKit's HTMLCollection::isSupportedPropertyName
/// asks its named-element cache the same way; the list is built only for
/// enumeration.
pub fn isSupportedPropertyName(instance: *runtime.Instance, name: runtime.DOMString) anyerror!bool {
    if (name.asSlice().len == 0) return false;
    return (try call_namedItem(instance, name)) != null;
}

// ============================================================================
// Internal helper functions (for DOM implementation)
// ============================================================================

/// Add an element to the collection
pub fn addElement(instance: *runtime.Instance, element: *runtime.Instance) !void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    try internal.elements.append(live_collections.Link.to(element));

    // Update length in state
    const state = instance.getState(State);
    state.own.length = @intCast(internal.elements.size());
}

/// Clear all elements from the collection
pub fn clear(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.elements.clear();
    internal.answers.end();

    // Update length in state
    const state = instance.getState(State);
    state.own.length = 0;
}

/// Get supported property names for named property enumeration
/// Per WebIDL spec §3.9.3, returns the id and name attributes of elements
///
/// The supported property names are the values of:
/// - id attribute of each element in tree order
/// - name attribute of each HTML namespace element in tree order
/// with earlier values taking precedence (no duplicates)
pub fn getSupportedPropertyNames(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    const internal = getInternal(instance) orelse return &[_]runtime.DOMString{};
    refreshNamed(instance, internal);

    const elements = internal.elements.toSlice();
    if (elements.len == 0) return &[_]runtime.DOMString{};

    var names: std.ArrayListUnmanaged(runtime.DOMString) = .empty;
    errdefer {
        for (names.items) |*n| n.deinit(allocator);
        names.deinit(allocator);
    }

    // Each element's id, then its name, in tree order; empty strings and
    // later duplicates left out.
    for (elements) |link| {
        const element = link.get() orelse continue;
        const element_names = namesOf(element) orelse continue;
        try appendUniqueName(&names, allocator, element_names.id);
        if (element_names.name) |value| try appendUniqueName(&names, allocator, value);
    }

    return names.toOwnedSlice(allocator);
}

fn appendUniqueName(names: *std.ArrayListUnmanaged(runtime.DOMString), allocator: std.mem.Allocator, value: []const u8) !void {
    if (value.len == 0) return;
    for (names.items) |existing| {
        if (std.mem.eql(u8, existing.asSlice(), value)) return;
    }
    var cloned = try runtime.DOMString.initDupe(allocator, value);
    errdefer cloned.deinit(allocator);
    try names.append(allocator, cloned);
}

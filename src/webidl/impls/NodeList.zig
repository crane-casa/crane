//! Implementation for NodeList interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-nodelist
//! WHATWG DOM Standard §4.2.6
//!
//! A NodeList object is a collection of nodes, usually returned by
//! properties such as Node.childNodes and methods such as
//! document.querySelectorAll().
//!
//! ## Live vs Static Collections
//!
//! Per spec (https://dom.spec.whatwg.org/#concept-collection):
//! - A collection can be either **live** or **static**
//! - If a collection is live, the attributes and methods operate on the
//!   **actual underlying data**, not a snapshot
//! - Node.childNodes returns a **live** NodeList
//! - document.querySelectorAll() returns a **static** NodeList
//!
//! ## [SameObject] Semantics
//!
//! The `childNodes` attribute has [SameObject] extended attribute, meaning
//! the same NodeList object must be returned on every access. This is
//! achieved by caching the NodeList in Node's internal state.
//!
//! ## Implementation
//!
//! Live NodeLists query their root on demand. Tree-only filters
//! may reuse an indexed cursor when the node document and its mutation version
//! still match. Association-dependent lists are recomputed on every read.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const infra = @import("infra");
const invariant = @import("invariant");
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;
const engine = @import("engine");
const NodeList = interfaces.NodeList;
const dom = @import("dom");
const node_holds = dom.node_holds;
const live_collections = dom.live_collections;

pub const State = NodeList.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// Type of live collection filter
pub const LiveCollectionType = enum {
    labels,
    named_controls,
    named_form_images,
    elements_by_name,
    /// Match all direct children (for Node.childNodes)
    children,
    /// Match elements by tag name (for getElementsByTagName)
    elements_by_tag,
    /// Match elements by class name (for getElementsByClassName)
    elements_by_class,
    /// Match elements by namespace and local name
    elements_by_ns,
};

/// Internal state for NodeList implementation
/// NodeList can be either live (reflecting DOM changes) or static (snapshot)
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// A static list's nodes, which it HOLDS for as long as it lives,
    /// whatever happens to the trees they came from: Blink's StaticNodeList
    /// holds HeapVector<Member<Node>> (core/dom/static_node_list.h), WebKit's
    /// Vector<Ref<Node>>. Counted holds, no wrapper per node, traced while
    /// the list's wrapper is kept (`traceHeldNodes`; the wrapper redesign's
    /// P6, src/dom/node_holds.zig). Held as bare pointers, a node whose
    /// detached tree was collected was freed under the list
    /// (crane/ed-static-nodelist-gc.html). Live lists query on demand and
    /// hold nothing here.
    held: node_holds.Holder,

    /// Whether this is a live NodeList (reflects DOM changes) or static
    is_live: bool = false,

    /// For live NodeLists, the root node to query from
    root: ?*runtime.Instance = null,
    root_generation: u64 = 0,
    /// A live list HOLDS its root (refcount design 5h; WebKit's
    /// LiveNodeList keeps `Ref<ContainerNode> m_ownerNode`, its
    /// ChildNodeList `Ref<ContainerNode> m_parent`): one counted reference
    /// for its life, and its wrapper keeps the root's opaque root
    /// (`live_collections.root_slot`). A RadioNodeList's root is a
    /// collection, kept but not counted.
    root_hold: node_holds.MemberHold = .{},
    /// A named list's name (getElementsByName, a form's named controls and
    /// images) and, for getElementsByName, its index cache and the items its
    /// count walked (`Named`). Out of line: a list with no name - every
    /// childNodes list, whose count and cursor its parent keeps
    /// (dom.child_index), and every static list - pays one pointer.
    named: NamedPart = .{},

    /// Type of live collection (determines what nodes match)
    live_type: LiveCollectionType = .children,

    /// Filter parameters for live collections
    /// For elements_by_tag: the tag name to match
    /// For elements_by_class: the class name to match
    filter_name: ?[]const u8 = null,

    /// Namespace URI for elements_by_ns filter
    filter_namespace: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{
            .allocator = allocator,
            .held = node_holds.Holder.init(allocator),
        };
    }

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): a static list's nodes (Blink's StaticNodeTypeList::
    /// Trace visits nodes_, core/dom/static_node_list.h, Chromium
    /// 131.0.6778.0) and a live list's root (LiveNodeListBase traces its
    /// owner node), in the collector's atomic pause. Makes no wrapper.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Accessor.get(instance) orelse return;
        self.held.trace(tracer);
        self.root_hold.trace(tracer);
    }

    pub fn deinit(self: *InternalState, list: *runtime.Instance) void {
        self.held.release();
        self.root_hold.release(list, live_collections.root_slot);
        if (self.named.block) |named| {
            named.items.deinit(self.allocator);
            self.allocator.free(named.name);
            self.allocator.destroy(named);
        }
        // Note: filter_name and filter_namespace are slices into
        // other owned memory, don't free them here
    }
};

/// The list's own pointer to its out-of-line state (`InternalState.named`),
/// freed with it. Its type says what that state keeps, so the collector is
/// told it with the list's wrapper (the V8 adapter's interface_bindings
/// `StateBlock.outside`), and again when the array of the items grew
/// (`getLiveLength`).
const NamedPart = struct {
    block: ?*Named = null,

    pub fn outsideBytes(self: *const NamedPart) usize {
        const named = self.block orelse return 0;
        return @sizeOf(Named) + named.name.len + named.items.outsideBytes();
    }
};

/// A named list's out-of-line state (`InternalState.named`).
const Named = struct {
    name: []const u8,
    cache: live_collections.IndexCache = .{},
    /// The items the count walked (GitHub #552), valid with `cache`.
    items: live_collections.ItemList = .{},

    fn make(allocator: std.mem.Allocator, name: []const u8) !*Named {
        const named = try allocator.create(Named);
        errdefer allocator.destroy(named);
        named.* = .{ .name = try allocator.dupe(u8, name) };
        return named;
    }
};

/// Get internal state from instance using shared accessor
const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Accessor.get(instance);
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Other impls fill a static list they created (an element's labels).
    @import("dom").node_lists.install(.{ .set_static = &setStaticNodes, .set_static_bases = &setStaticBases, .labels = &makeLabels, .named_controls = &makeNamedControls, .named_form_images = &makeNamedFormImages, .elements_by_name = &makeElementsByName, .child_nodes = &makeChildNodes });
}

fn makeElementsByName(list: *runtime.Instance, document: *runtime.Instance, name: []const u8) !void {
    const internal = getInternal(list) orelse return error.InvalidState;
    internal.named.block = try Named.make(internal.allocator, name);
    internal.is_live = true;
    internal.root = document;
    internal.root_generation = runtime.SlabAllocator.generationOf(document);
    internal.root_hold.take(list, document, live_collections.root_slot);
    internal.live_type = .elements_by_name;
}

fn makeNamedControls(list: *runtime.Instance, collection: *runtime.Instance, name: []const u8) !void {
    const internal = getInternal(list) orelse return error.InvalidState;
    internal.named.block = try Named.make(internal.allocator, name);
    // The same retained root mechanism serves a collection as a labels target.
    try makeLabels(list, collection);
    internal.live_type = .named_controls;
}

fn namedControlAt(internal: *InternalState, wanted: ?u32, count: *u32) ?*runtime.Instance {
    const collection = internal.root orelse return null;
    if (runtime.SlabAllocator.generationOf(collection) != internal.root_generation or runtime.instance_lifecycle.isCleanedUp(collection)) return null;
    const name = (internal.named.block orelse return null).name;
    const length = interfaces.HTMLCollection.get_length(collection) catch return null;
    var index: u32 = 0;
    while (index < length) : (index += 1) {
        const element = (interfaces.HTMLCollection.call_item(collection, index) catch null) orelse continue;
        if (!@import("html").form_associated.hasControlName(element, name)) continue;
        if (wanted) |target| if (count.* == target) return element;
        count.* += 1;
    }
    return null;
}

fn makeNamedFormImages(list: *runtime.Instance, form: *runtime.Instance, name: []const u8) !void {
    const internal = getInternal(list) orelse return error.InvalidState;
    internal.named.block = try Named.make(internal.allocator, name);
    // Hold the form directly: a temporary backing HTMLCollection would have
    // no native owner (MemberHold only counts nodes), codex-lpo Q6.
    try makeLabels(list, form);
    internal.live_type = .named_form_images;
}

fn namedFormImageAt(internal: *InternalState, wanted: ?u32, count: *u32) ?*runtime.Instance {
    const form = internal.root orelse return null;
    if (runtime.SlabAllocator.generationOf(form) != internal.root_generation or runtime.instance_lifecycle.isCleanedUp(form)) return null;
    const name = (internal.named.block orelse return null).name;
    const forms = @import("html").form_associated;
    // HTML form named getter step 2: image candidates in tree order. Query
    // association on every read, as names and owners can change independently.
    var held = forms.heldBy(form);
    while (held.next()) |element| {
        if (element.stateAs(interfaces.HTMLImageElement.State) == null) continue;
        if (!forms.hasControlName(element, name)) continue;
        if (wanted) |target| if (count.* == target) return element;
        count.* += 1;
    }
    return null;
}

fn makeLabels(list: *runtime.Instance, element: *runtime.Instance) !void {
    const internal = getInternal(list) orelse return error.InvalidState;
    internal.is_live = true;
    internal.live_type = .labels;
    internal.root = element;
    internal.root_generation = runtime.SlabAllocator.generationOf(element);
    internal.root_hold.take(list, element, live_collections.root_slot);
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

/// dom.node_lists: make an empty list the static list of `nodes`, held.
/// `within`: a node they all descend from (no longer needed: the list's
/// trace finds their trees in the collector's pause).
fn setStaticNodes(list: *runtime.Instance, nodes: []const *runtime.Instance, within: ?*runtime.Instance) anyerror!void {
    _ = within;
    clear(list);
    const internal = getInternal(list) orelse return error.InvalidState;
    try internal.held.hold(*runtime.Instance, nodes);
    list.getState(State).own.length = @intCast(internal.held.holds.len);
}

/// dom.node_lists: `setStaticNodes`, given the tree nodes, all descendants
/// of `within`.
fn setStaticBases(list: *runtime.Instance, nodes: []const *@import("dom").NodeBase, within: *@import("dom").NodeBase) anyerror!void {
    _ = within;
    clear(list);
    const internal = getInternal(list) orelse return error.InvalidState;
    try internal.held.hold(*@import("dom").NodeBase, nodes);
    list.getState(State).own.length = @intCast(internal.held.holds.len);
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        // A childNodes list's owner caches it raw: it lets go of it now.
        if (internal.is_live and internal.live_type == .children) {
            if (internal.root_hold.get()) |owner| @import("dom").refcount.childNodesFreed(owner, instance);
        }
        internal.deinit(instance);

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
/// Spec: https://dom.spec.whatwg.org/#dom-nodelist-length
/// Returns the number of nodes in the collection.
/// For live collections, queries the root node on-demand.
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return 0;

    // For live collections, query on-demand
    if (internal.is_live) {
        return getLiveLength(instance, internal);
    }

    // For static collections, the held nodes
    return @intCast(internal.held.holds.len);
}

// The lists the direct members give an item of (codegen direct_members.zig): a static one, whose nodes it holds; a node's
// childNodes, whose parent keeps the count and a place (dom.child_index); and getElementsByName's, while nothing has
// changed since its items were counted. The other live lists' are the generic callback's. `inline`: "an
// item, no item, or ask the generic callback" is three answers, which a function returns through memory.

/// `get_length`, a direct member. It answers for every list, so V8's optimized code calls it with no callback of the binding's
/// (engines/v8 direct_members.fastOf). What it does for a list that is walked - the walk, the array of what it found, the note of that
/// array's size, a number added to another (engine.instanceStorageChanged) - reaches nothing of V8's.
pub inline fn direct_length(list: dom.WithState(State)) u32 {
    const internal = list.state.own._internal orelse return 0;
    if (!internal.is_live) return @intCast(internal.held.holds.len);
    if (internal.live_type == .children) return dom.child_index.lengthHere(internal.root_hold.liveBase() orelse return 0);
    return walkedLength(list.instance, internal);
}

noinline fn walkedLength(list: *const runtime.Instance, internal: *InternalState) u32 {
    return getLiveLength(@constCast(list), internal);
}

/// `call_item`, a direct member.
pub inline fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const dom.NodeBase {
    dom.work_counts.add(.list_items);
    const internal = state.own._internal orelse return error.AskGeneric;
    if (!internal.is_live) return internal.held.baseAt(index);
    if (internal.live_type == .children) return dom.child_index.itemHere(internal.root_hold.liveBase() orelse return null, index);
    const counted = countedItems(internal) orelse return error.AskGeneric;
    const items = counted.items.items;
    if (index >= items.len) return null;
    if (items[index].get()) |item| return dom.node_base.ofState(item.state);
    return error.AskGeneric;
}

/// The items from `from` on, for who takes them all (codegen direct_members.zig `Entry.whole`): as many as `nodes` has room for, and how
/// many there were; none past the end, and none of a list that is to be asked for each.
pub fn direct_item_run(state: *const State, from: u32, nodes: []*const dom.NodeBase) u32 {
    const internal = state.own._internal orelse return 0;
    if (!internal.is_live) return internal.held.run(from, nodes);
    if (internal.live_type == .children) return dom.child_index.run(internal.root_hold.liveBase() orelse return 0, from, nodes);
    return live_collections.runOf((countedItems(internal) orelse return 0).items.items, from, nodes);
}

/// The first index from `from` on whose item is `node`, or null where the list has none (`Entry.whole`). A child of the list's parent
/// knows its own place there, so nothing is compared with the items before it.
pub fn direct_item_place(state: *const State, node: *const dom.NodeBase, from: u32) error{AskGeneric}!?u32 {
    const internal = state.own._internal orelse return error.AskGeneric;
    if (!internal.is_live) return internal.held.placeOf(node, from);
    if (internal.live_type == .children) {
        const parent = internal.root_hold.liveBase() orelse return null;
        if (node.parent_node != parent) return null;
        const place = dom.child_index.indexOf(parent, @constCast(node));
        return if (place < from) null else place;
    }
    return live_collections.placeOf((countedItems(internal) orelse return error.AskGeneric).items.items, node, from);
}

/// The items of a getElementsByName list as its count walked them, when they are the tree's still: `prepareCache`'s first
/// test, `getLiveItem`'s kept list. Null: the generic callback walks.
inline fn countedItems(internal: *const InternalState) ?*const live_collections.ItemList {
    if (internal.live_type != .elements_by_name) return null;
    const named = internal.named.block orelse return null;
    const root = internal.root_hold.liveBase() orelse return null;
    return if (named.items.complete and named.cache.fresh(root)) &named.items else null;
}

/// Operation: item(index)
/// Spec: https://dom.spec.whatwg.org/#dom-nodelist-item
/// Returns the node at the given index, or null if out of bounds.
/// For live collections, queries the root node on-demand.
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;

    // For live collections, query on-demand
    if (internal.is_live) {
        return getLiveItem(internal, index);
    }

    // For static collections, the held node; null out of bounds, per spec.
    return internal.held.get(index);
}

// ============================================================================
// Internal helper functions (for DOM implementation)
// ============================================================================

/// Clear all nodes from the list, letting go of its holds.
pub fn clear(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.held.release();

    // Update length in state
    const state = instance.getState(State);
    state.own.length = 0;
}

// ============================================================================
// Live Collection Support
// ============================================================================

/// `dom.node_lists.childNodes`: make `instance` - just created, empty - the
/// live NodeList of `root`'s children that Node.childNodes returns.
/// This is a live collection that reflects changes to the DOM tree
/// Spec: https://dom.spec.whatwg.org/#concept-collection-live
fn makeChildNodes(instance: *runtime.Instance, root: *runtime.Instance) !void {
    const internal = getInternal(instance) orelse return error.InvalidState;

    // Configure as a live collection
    internal.is_live = true;
    internal.root = root;
    internal.root_generation = runtime.SlabAllocator.generationOf(root);
    internal.root_hold.take(instance, root, live_collections.root_slot);
    internal.live_type = .children;
}

/// Get the length of a live collection by querying the root node
/// For .children type, counts direct children of root
fn getLiveLength(list: *runtime.Instance, internal: *InternalState) u32 {
    const root = internal.root orelse return 0;

    switch (internal.live_type) {
        .elements_by_name => {
            const named = internal.named.block orelse return 0;
            if (!prepareCache(internal, named)) return 0;
            var walk = NameWalk.init(root, named.name);
            const kept = named.items.outsideBytes();
            const length = named.items.count(&named.cache, internal.allocator, &walk);
            // The array the count filled grew: the engine counts what this
            // list's wrapper keeps alive again (GitHub #321).
            if (named.items.outsideBytes() != kept) engine.instanceStorageChanged(list);
            return length;
        },
        .named_controls => {
            // Form-owner association needs invalidation beyond tree versions.
            var count: u32 = 0;
            _ = namedControlAt(internal, null, &count);
            return count;
        },
        .named_form_images => {
            var count: u32 = 0;
            _ = namedFormImageAt(internal, null, &count);
            return count;
        },
        .labels => {
            // Label association needs invalidation beyond tree versions.
            if (runtime.SlabAllocator.generationOf(root) != internal.root_generation or runtime.instance_lifecycle.isCleanedUp(root)) return 0;
            const labels = @import("html").form_associated.labelsOf(internal.allocator, root) catch return 0;
            defer internal.allocator.free(labels);
            return @intCast(labels.len);
        },
        // The parent keeps the count and moves it with each change.
        .children => return dom.child_index.length(internal.root_hold.liveBase() orelse return 0),
        // Other live collection types can be added here
        else => return 0,
    }
}

/// Get the nth item from a live collection by querying the root node
/// For .children type, returns the nth direct child
fn getLiveItem(internal: *InternalState, index: u32) ?*runtime.Instance {
    const root = internal.root orelse return null;

    switch (internal.live_type) {
        .elements_by_name => {
            const named = internal.named.block orelse return null;
            if (!prepareCache(internal, named)) return null;
            var walk = NameWalk.init(root, named.name);
            return named.items.item(&named.cache, &walk, index);
        },
        .named_controls => {
            // Form-owner association needs invalidation beyond tree versions.
            var count: u32 = 0;
            return namedControlAt(internal, index, &count);
        },
        .named_form_images => {
            var count: u32 = 0;
            return namedFormImageAt(internal, index, &count);
        },
        .labels => {
            // Label association needs invalidation beyond tree versions.
            if (runtime.SlabAllocator.generationOf(root) != internal.root_generation or runtime.instance_lifecycle.isCleanedUp(root)) return null;
            const labels = @import("html").form_associated.labelsOf(internal.allocator, root) catch return null;
            defer internal.allocator.free(labels);
            return if (index < labels.len) labels[index] else null;
        },
        .children => {
            const parent = internal.root_hold.liveBase() orelse return null;
            return (dom.child_index.item(parent, index) orelse return null).registeredInstance();
        },
        // Other live collection types can be added here
        else => return null,
    }
}

/// Whether a named list's `cache` may be read: its document still lives.
/// Begins it again, and drops the items counted under it, when the tree
/// version moved or the root was adopted.
fn prepareCache(internal: *InternalState, named: *Named) bool {
    const root = internal.root orelse return false;
    // Nothing changed since the last full check: one registry read.
    const root_base = internal.root_hold.liveBase();
    if (root_base) |base| if (named.cache.fresh(base)) return true;
    const link = live_collections.Link{ .instance = root, .generation = internal.root_generation };
    if (link.get() == null) {
        named.cache = .{};
        named.items.drop();
        return false;
    }
    const document = live_collections.nodeDocument(root);
    const version = if (document) |doc| live_collections.treeVersion(doc) else null;
    if (!named.cache.begin(link, document, version)) named.items.drop();
    if (root_base) |base| named.cache.keyDocument(base);
    return true;
}

/// HTML 3.1.3 getElementsByName: "all the HTML elements in that document
/// that have a name attribute whose value is identical to the elementName
/// argument, in tree order" - a present name="" matches "", a missing name
/// never does (Blink NameNodeList::ElementMatches, name_node_list.cc; WebKit
/// NameNodeList::elementMatches; Gecko Document::MatchNameAttribute).
///
/// The walk (dom.descendant_elements) follows the document's own tree links
/// (light tree only, so no shadow tree and no template contents) and asks
/// each element two numbers: its attribute named `name`, and whether that
/// attribute's value is the wanted one. The name's bytes are compared with no
/// element's (lane sel667 round 7); it read each node through
/// get_firstChild, get_nextSibling, get_namespaceURI and call_getAttributeNS,
/// two DOMStrings allocated per element (GitHub #552's profile), and then
/// each through its Instance, by bytes.
const NameWalk = struct {
    root_instance: *runtime.Instance,
    name: []const u8,
    /// The root's tree node, the reader of its Browser's elements and the
    /// wanted value's number, filled on the walk's first step (`prepare`): a
    /// list whose kept items answer the read never walks, and pays for none
    /// of them (lane gebn1, GitHub #595).
    root: *dom.NodeBase = undefined,
    reader: dom.element_data.NodeReader = undefined,
    wanted: dom.attribute_values.ValueId = undefined,
    prepared: bool = false,

    fn init(root: *runtime.Instance, name: []const u8) NameWalk {
        return .{ .root_instance = root, .name = name };
    }

    /// False when no element is named so: no attribute of the Browser has
    /// the value.
    fn prepare(self: *@This()) bool {
        if (self.prepared) return true;
        const scope = runtime.BrowserScope.ofInstance(self.root_instance);
        self.root = dom.instance_bridge.getNodeBase(@ptrCast(self.root_instance)) orelse return false;
        self.reader = dom.element_data.NodeReader.of(scope) orelse return false;
        self.wanted = if (self.name.len == 0) .empty else (dom.attribute_values.tableOf(scope) orelse return false).find(self.name) orelse return false;
        self.prepared = true;
        return true;
    }

    pub fn first(self: *@This()) ?*runtime.Instance {
        if (!self.prepare()) return null;
        return self.seek(self.root);
    }
    pub fn next(self: *@This(), node: *runtime.Instance) ?*runtime.Instance {
        if (!self.prepare()) return null;
        return self.seek(dom.instance_bridge.getNodeBase(@ptrCast(node)) orelse return null);
    }
    /// The first of them after `start` in tree order.
    fn seek(self: *const @This(), start: *dom.NodeBase) ?*runtime.Instance {
        const root = self.root;
        const reader = self.reader;
        const wanted = self.wanted;
        var at = start;
        while (dom.descendant_elements.elementAfter(at, root)) |node| {
            at = node;
            const data = reader.viewOf(node);
            if (dom.descendant_elements.hasValue(data, "name", wanted) and data.name.isHtml()) return node.instance();
        }
        return null;
    }
};

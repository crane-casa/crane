//! The generated [SameObject] caches' edges (binding3 item 9h).
//!
//! A generated [SameObject] getter caches the child its impl made in the
//! owner's generated state (`cached_<name>`), as a bare pointer. Whoever
//! wraps the child owns it: the wrapper cache frees it once its wrapper is
//! collected. A script read wraps it, and the binding ties its wrapper to the
//! owner's (interface.zig `recordSameObjectEdge`). A native read -
//! `interfaces.SVGAElement.get_href` from an extract-an-origin step - made a
//! child that nothing wrapped and nothing freed: an SVGAnimatedString, its
//! attribute name and its namespace per element (Codex row 45 Q14).
//!
//! So the getter traces the child it caches from its owner, whoever reads it
//! first (`made`): engine.traceChildChecked makes the child's wrapper in its
//! relevant realm, which then owns the child, and keeps it for exactly as
//! long as the owner's wrapper lives - or holds it until the owner gets one.
//! That is what a script read leaves, so a native read and a script read
//! leave one state. Blink keeps the same object the same way: the owner's
//! `Trace` visits the child's `Member<>` (Element::Trace visits its
//! ElementRareData, whose class_list_, dataset_ and attribute_map_ are
//! traced members).
//!
//! The edge is drawn FIRST and the cache names the child only once it is
//! drawn (lane keptchild1, queue 116 / GitHub #77): the child's wrap can run
//! out of memory, and a child cached with no edge was kept by no wrapper and
//! freed by nothing. On failure it goes back by what codegen declares it to
//! be (`Made`: made per miss, or the impl's). A child that holds its owner - a
//! live collection, an SVG element's reflecting object - is kept as WebKit
//! keeps a collection (`keepCollection`, GitHub #83, #282).
//!
//! The owner's destruction chain ends an edge still waiting for the owner's
//! wrapper (`end`): engine.forgetTracedChild, which an owner that can be
//! freed unwrapped calls from its teardown. The edge of an owner that has a
//! wrapper dies with the wrapper.
//!
//! An owner can outlive the realm its child was wrapped in, whose wrapper
//! cache frees the child as it ends. A NODE does: its tree and its references
//! keep it, and a realm's end frees no node. So does an object made for a node
//! whose realm has ended (an SVG shape's width, which keeps its baseVal): each
//! such object is wrapped by the realm that reads it first. So a cache is
//! WEAK: it is read through the child's generation (`liveChild`), and the next
//! read makes another child, wrapped in a realm that lives (lane bind621: an
//! element of a removed frame, its classList read before, was answered from
//! freed memory).
//!
//! The slot is the attribute's (`TracedSlot.same_object`), apart from the
//! slots impls trace their own children in: its edge is the one the binding
//! ties a script's read with, so the read that made the child draws nothing
//! more (GitHub #767).
//!
//! An ELEMENT's family-wide caches (classList, part, children, dataset,
//! attributeStyleMap, SVG's and MathML's style, SVG's className) are not in
//! its generated State but in its sparse rare block (lane cg1, N1;
//! dom.node_rare_data, lane rare1): `elementGet` / `elementReserve` /
//! `elementMade`, and `endElement` in the destruction chain. A div paid 56
//! bytes for 7 pointers that are null on nearly every element; the block
//! costs nothing until one is read, and 32 bytes for the first (the child and
//! its generation; 16 for a live collection, which has none). The page's own
//! object of classList, dataset, attributes and style is none of these: it has
//! no instance (dom.node_rare_data's `object_holds`), and the field here is an
//! isolated world's. Blink keeps the same objects in its
//! ElementRareDataVector (Element::classList() -> EnsureElementRareData()
//! .GetClassList / SetClassList; kDataset, kPart, kCssomMapWrapper) and the
//! children collection in NodeListsNodeData. The codegen decides which
//! caches go where (writer.zig `sameObjectPlace`). Identity is unchanged: a
//! field, once set, names its child for as long as that child lives.
//!
//! A NODE's childNodes list is in the same block, for any node (lane nm2:
//! the block's word is the node's NodeBase's, and Node's State carried 8
//! bytes for the list on every node), and so are the children of a Document
//! and of a DocumentFragment (GitHub #139): `nodeGet` / `nodeReserve` /
//! `nodeMade` / `endNode`, which find the holder from the node's NodeBase,
//! not through Element's hook. Its slot IS cleared when the list is freed
//! before its node (the list holds the node, never the reverse:
//! `collectionFreed`, dom.refcount's childNodesFreed): the next read makes a new
//! list, as Blink's and WebKit's NodeListsNodeData drop a collected child node
//! list.
//!
//! THE TWO LISTS OF A NODE'S CHILDREN, `childNodes` and a parent's `children`,
//! are tied to their node by no edge (`keepByWalk`, lane ins653): the walk of the
//! node's tree names them to the collector (dom.wrapper_tracing), and each traces
//! its node, as every holder of nodes does. So a young collection takes a list
//! that script dropped as it found it, and the node with it. The read that meets a
//! list whose wrapper went makes another (`keptIn`).
const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");
const invariant = @import("invariant");
const hot = invariant.hot;
const node_rare_data = @import("node_rare_data.zig");
const instance_bridge = @import("instance_bridge.zig");
const NodeBase = @import("node_base.zig").NodeBase;

/// The traced slot of the [SameObject] attribute `attribute`: of the child a
/// generated cache keeps in `cached_<attribute>`, and of one an impl keeps
/// itself (a form's elements, a select's options, a table's rows).
pub fn slotOf(comptime attribute: []const u8) engine.TracedSlot {
    return .{ .name = attribute, .same_object = true };
}

/// What a [SameObject] getter's child is to its owner when the edge that
/// keeps it cannot be drawn (lane keptchild1, queue 116 / GitHub #77;
/// [ruling keptchild1-1]). DECLARED by codegen (src/webidl/codegen/
/// same_object_children.zig), never inferred from the wrap state: a child
/// an impl keeps is as unwrapped on its first read as one it made for it.
pub const Made = enum {
    /// The impl made it for this cache miss and keeps nothing: the generated
    /// cache was to be its one owner. A failed keep frees it whole
    /// (runtime.gc.releaseFreshResult) - nothing else ever would.
    per_miss,
    /// The impl keeps it itself (DOMQuad's points, Element's NamedNodeMap):
    /// a failed keep leaves it to the impl, uncached, and the next read draws
    /// the edge again. The safe default: freeing it would free it under the
    /// impl - so an impl that keeps a copy must free it itself: its owner's
    /// teardown frees an unwrapped one (gc.releaseOwned,
    /// KeptChild.releaseOwned), or it draws its own edge before naming it.
    /// A copy only its getter reads is a second cache: drop it and declare
    /// the child made per miss (codegen same_object_children.zig).
    impl_keeps,
};

/// `child` was just made for `owner`'s [SameObject] `attribute`: `owner`
/// keeps it, as a script read would have it kept - THE EDGE FIRST, and the
/// caller names the child in its cache only once this returns (the lesson
/// architecture-draw-the-edge-before-the-owner-names-the-child.md, which the
/// generated caches were the last site of). The edge wraps the child in its
/// relevant realm (engine.traceChildChecked) - or holds it until an
/// unwrapped owner gets a wrapper - and that wrap can run out of memory
/// (ruling traceerr1-4). Then nothing changed: the child is unwrapped and
/// unmarked, no edge is drawn, and it goes back by `how` while the getter
/// fails. Before this the failure was dropped: the owner kept a child no
/// wrapper reached, which only a wrapper's end frees in Crane - it outlived
/// its owner, or, a live collection holding its owner, kept the whole tree
/// (tests/v8/leak2_fresh_result_wrap_failure_test.zig's kept children).
///
/// Blink cannot reach this state: DOMDataStore::SetWrapper has no
/// out-of-memory path (platform/bindings/dom_data_store.h), and the owner
/// keeps its child as a traced Member whether or not it is wrapped
/// (Element::classList -> NodeRareData::EnsureClassList,
/// core/dom/node_rare_data.h, chromium 0c007debb761). WebKit's binding
/// receives a `Ref<T>` from the getter; a child its wrapper never took dies
/// when that Ref drops (ChildNodeList.cpp). A failed keep here is that drop.
pub fn made(owner: *runtime.Instance, child: *runtime.Instance, comptime attribute: []const u8, comptime how: Made) engine.Error!void {
    engine.traceChildChecked(owner, child, slotOf(attribute)) catch |err| return giveBack(child, how, err);
}

/// `made` for an owner and a child whose wrappers have a field each for the other (`traced_fields` of their impls' InternalStates: the
/// owner's `owner_field`, the child's `child_field`), as codegen's same_object_children.zig says of a few attributes: a controller's signal,
/// a request's and a response's headers, a URL's query object (GitHub #950). A page reads each of them once, on an object it just made, and
/// the two private properties of `made`, each with its key, its look-up and its map, were most of what the read cost; and a wrapper that has
/// one is one that V8 does not drop in a young collection.
///
/// An owner that script has not seen gets no wrapper for it, as `made` says: its edge waits.
pub fn madeInFields(owner: *runtime.Instance, child: *runtime.Instance, comptime attribute: []const u8, comptime owner_field: u8, comptime child_field: u8, comptime how: Made) engine.Error!void {
    if (!engine.hasWrapper(owner)) return made(owner, child, attribute, how);
    invariant.assert(owner.vtable.traced_fields > owner_field and child.vtable.traced_fields > child_field, @src());
    engine.traceEachOther(owner, comptime inField(attribute, owner_field), child, comptime .{ .name = attribute ++ "'s owner", .field = child_field }) catch |err| return giveBack(child, how, err);
}

/// `slotOf`, in the owner's field `field`.
pub fn inField(comptime attribute: []const u8, comptime field: u8) engine.TracedSlot {
    return .{ .name = attribute, .same_object = true, .field = field };
}

/// `made` for a child that HOLDS ITS OWNER (codegen same_object_children.zig
/// `holdsOwner`): a live collection, by its root hold, and what reflects an
/// SVG element, by its hold of that. Kept as WebKit keeps a collection
/// (`keepCollection`).
pub fn madeHolder(owner: *runtime.Instance, child: *runtime.Instance, comptime attribute: []const u8, comptime how: Made) engine.Error!void {
    _ = keepCollection(owner, child, slotOf(attribute)) catch |err| return giveBack(child, how, err);
}

/// A failed keep's child goes back by `how`; the getter fails with `err`.
fn giveBack(child: *runtime.Instance, comptime how: Made, err: engine.Error) engine.Error {
    if (how == .per_miss) runtime.gc.releaseFreshResult(child);
    return err;
}

/// Whether a generated cache's `child` - its slab generation `generation`
/// when it was cached - is still that child: its slot not freed or reissued,
/// its teardown not begun. Every generated cache reads through it (codegen's
/// `cached_<name>_generation`; a node's rare data, `keptIn`), a live
/// collection's among them: the cache is WEAK, as
/// WebKit's are, so a collection freed before its owner - one no script saw,
/// whose own weak wrapper owned it (`keepCollection`) - is made again, never
/// read freed. Two loads. Blink's owner caches are traced Members (Oilpan
/// frees owner and collection as one); its weak part is the Document's
/// LiveNodeListRegistry, which "weakly holds (node list, invalidation type)
/// pairs" and drops a dead list in ProcessCustomWeakness
/// (core/dom/live_node_list_registry.h, chromium 0c007debb761, BSD) - a
/// freed list is never read there either.
pub fn liveChild(child: *runtime.Instance, generation: u64) callconv(hot) bool {
    return runtime.SlabAllocator.generationOf(child) == generation and !runtime.instance_lifecycle.isCleanedUp(child);
}

/// The rare-data fields whose child is a LIVE COLLECTION of its owner: a
/// node's childNodes NodeList and a parent's children HTMLCollection. A
/// live collection holds its root - the owner - by a counted reference
/// (dom.node_holds.MemberHold, the collection's `root_hold`), released only
/// by the collection's own destructor.
fn isCollectionOf(comptime field: node_rare_data.Field) bool {
    return field == .child_nodes or field == .children;
}

/// The rare-data field whose child holds the element and is read through its
/// generation, as the others are: an SVG element's className.
fn holdsElement(comptime field: node_rare_data.Field) bool {
    return field == .svg_class_name;
}

/// Keep live collection `collection` of `owner` in `slot`, as WebKit keeps
/// one (lane keptchild1, GitHub #83; rulings keptchild1-2, -5): true when
/// `owner`'s wrapper in its relevant realm keeps it by an edge, false when
/// only isolated worlds' wrappers do or its own wrapper owns it. For the generated caches (`madeHolder`) and every impl that
/// keeps a collection of its own (`KeptCollection`, LabelsCache, ElementInternals' labels).
///
/// And any other child that holds its owner: an SVGAnimated* object holds the
/// element that it reflects (GitHub #282). In Blink the two are traced members
/// of each other (SVGAnimatedPropertyBase::context_element_, SVGElement::
/// class_name_; core/svg/properties/svg_animated_property.h, svg_element.h),
/// a cycle as the collections' is.
///
/// - `owner` has a wrapper in any world (every script read: the binding's
///   `this`): an edge from each wrapper it has
///   (engine.traceChildFromWrappers) - its relevant realm's, and each
///   isolated world's (lane isoedge1, queue 124, GitHub #91; rulings
///   isoedge1-1, -2). An owner only a world wrapped (a DevTools or MCP
///   script's) once waited for its relevant realm's wrapper, holding the
///   collection strongly - the cycle below, through a world (keptchild1's
///   KNOWN GAP). Blink keeps an object from any world's wrapper
///   (DOMDataStore) and its collections from the object
///   (NodeListsNodeData's Members), so nothing waits there either.
/// - `owner` has none - a NATIVE read of a node no script wrapped
///   (dom/accessibility.zig naming a control): no edge. An edge from an
///   unwrapped owner waits in its realm's wrapper cache holding the child's
///   wrapper STRONGLY until the owner is wrapped or its teardown ends it -
///   and the collection holds the owner, so that teardown never comes: the
///   owner, its node document and that document's tree stayed until the
///   realm ended, with no failure needed
///   (tests/v8/keptchild1_native_collection_read_test.zig). The collection
///   gets its own wrapper instead, which owns it and is weak: the next full
///   collection frees it, and the owner's cache lets it go - the
///   destructor's clear (`collectionFreed`; dom.refcount's childNodesFreed)
///   or the cache's generation (`liveChild`) - and the next read makes
///   another. Script never saw it, so no identity is lost; a script read
///   wraps the owner first and keeps its list by an edge.
///
/// That is WebKit's model: the owner's cache of a collection is WEAK
/// (NodeListsNodeData's `SingleThreadWeakPtr<ChildNodeList>
/// m_childNodeList`, the m_atomNameCaches entries removed by ~LiveNodeList
/// and ~HTMLCollection; Source/WebCore/dom/NodeRareData.h,
/// ChildNodeList.cpp, WebKit 16e22b7ec4f0), the collection holds its owner
/// (`const Ref<ContainerNode> m_ownerNode`), and a collection's wrapper is
/// kept by its owner's opaque root only once script has given it
/// properties of its own (JSNodeListOwner::isReachableFromOpaqueRoots,
/// bindings/js/JSNodeListCustom.cpp) - a list no script saw lives only
/// while its reader's Ref does. Blink keeps owner and collection as traced
/// Members of each other (NodeListsNodeData's `Member<LiveNodeListBase>`
/// atomic_name_caches_, LiveNodeListBase's `Member<ContainerNode>
/// owner_node_`; core/dom/node_lists_node_data.h, live_node_list_base.h)
/// and Oilpan frees the pair as one - a cycle Crane's counts cannot see,
/// so Crane takes WebKit's shape. A collection's frees wait for the
/// agent's next safe point (runtime.gc.DeferredTeardown: nothing is freed
/// while a DOM algorithm is on the stack), so a native reader's use of it
/// is safe.
///
/// Fallible: the edge's wrap or the collection's own wrap can run out of
/// memory (ruling traceerr1-4). Then nothing changed - the collection is
/// unwrapped and unmarked, no edge is drawn - and the caller frees the
/// collection it made and fails its step; left, it would hold the owner and
/// its tree for good (queue 116). A wrap refused for any other reason (a
/// realm being torn down wraps nothing more) is no failure, as before.
pub fn keepCollection(owner: *runtime.Instance, collection: *runtime.Instance, slot: engine.TracedSlot) engine.Error!bool {
    switch (try engine.traceChildFromWrappers(owner, collection, slot)) {
        .relevant_realm => return true,
        // Only isolated worlds' wrappers keep it: false, so an impl's next
        // read keeps it again - on the relevant realm's wrapper once script
        // there has the owner. A world's wrapper can die while that one
        // lives, and an impl's cache has no binding edge of its own
        // ([ruling isoedge1-2]).
        .other_worlds => return false,
        .none => {},
    }
    try ownWrapper(collection);
    return false;
}

/// `collection`, whose owner script has never seen, is its own wrapper's: made
/// now, weak, and gone with the next collection.
fn ownWrapper(collection: *runtime.Instance) engine.Error!void {
    // A realm with no engine wraps nothing and collects nothing.
    if (!collection.ctx.hasEngine()) return;
    // A hit on a collection an earlier native read wrapped.
    if (engine.hasWrapper(collection)) return;
    const wrapper = engine.retainValue(collection.ctx, .{ .instance = collection }) catch |err| {
        if (err == error.OutOfMemory) return err;
        return;
    };
    wrapper.release();
}

/// Keep `list`, the live list of `node`'s children that `owner`, the node, has in
/// its rare data's `field`: `keepCollection`, with the walk of the node's tree in
/// the place of the edge (engine.TracedSlot.by_walk), from the first read by a
/// script of the node's own world on. Fallible as it is: then nothing changed.
fn keepByWalk(owner: *runtime.Instance, node: *NodeBase, list: *runtime.Instance, comptime field: node_rare_data.Field) engine.Error!void {
    const slot: engine.TracedSlot = .{ .name = if (field == .child_nodes) "childNodes" else "children", .same_object = true, .by_walk = true };
    switch (try engine.traceChildFromWrappers(owner, list, slot)) {
        .relevant_realm => node.traces_held.child_lists = true,
        .other_worlds => {},
        .none => try ownWrapper(list),
    }
}

/// A live collection an element's impl keeps itself (codegen writer.zig,
/// impl_kept_same_object): a form's elements, a select's options, a table's
/// rows. It is read through its generation, as a generated cache is
/// (`liveChild`), and kept by `keepCollection` in its attribute's own slot,
/// whose edges the binding looks for: a slot of the impl's own drew one edge
/// more, and a read of the element drew the rest (GitHub #767).
pub const KeptCollection = struct {
    child: ?*runtime.Instance = null,
    generation: u64 = 0,
    /// Its owner's wrapper keeps it; else its own, a weak one, does.
    traced: bool = false,

    /// The collection made, while it lives: what the binding answers a read
    /// with (engines/v8 direct_members.zig `answerKept`).
    pub inline fn live(self: *const KeptCollection) ?*runtime.Instance {
        const child = self.child orelse return null;
        return if (liveChild(child, self.generation)) child else null;
    }

    /// `owner`'s collection for its getter, kept; null for one to make.
    pub fn get(self: *KeptCollection, owner: *runtime.Instance, comptime attribute: []const u8) engine.Error!?*runtime.Instance {
        const child = self.live() orelse return null;
        if (!self.traced) self.traced = try keepCollection(owner, child, slotOf(attribute));
        return child;
    }

    /// `child` was just made for `owner`: kept first, and named here once it
    /// is. On a failure it is the caller's still.
    pub fn keep(self: *KeptCollection, owner: *runtime.Instance, child: *runtime.Instance, comptime attribute: []const u8) engine.Error!void {
        self.traced = try keepCollection(owner, child, slotOf(attribute));
        self.child = child;
        self.generation = runtime.SlabAllocator.generationOf(child);
    }

    /// `owner` ends: the edge to its collection does, or the collection only
    /// a native read has seen goes with it.
    pub fn end(self: *KeptCollection, owner: *runtime.Instance, comptime attribute: []const u8) void {
        if (self.traced) engine.forgetTracedChild(owner, slotOf(attribute));
        self.orphaned();
    }

    /// `end` for an owner its Browser's final sweep reached with no deinit
    /// (an orphan held past every realm's end, GH #411): no owner, realm or
    /// engine call. A traced collection is its own wrapper's, whose end frees
    /// it. Another goes whole: its destructor now, its storage now when no
    /// wrapper reaches it, else at its wrapper's end.
    pub fn orphaned(self: *KeptCollection) void {
        if (!self.traced) if (self.live()) |child| runtime.gc.releaseOwned(child);
        self.* = .{};
    }
};

/// `collection` - a live collection rooted at `owner`, which it held - is
/// being freed: `owner`'s rare-data caches of it let it go, so the next read
/// makes another and none names a freed object. Called from the
/// collection's destructor while it still holds `owner` (WebKit's
/// ~ChildNodeList -> NodeListsNodeData::removeChildNodeList). Never makes a
/// wrapper; makes no engine call.
pub fn collectionFreed(owner: *runtime.Instance, collection: *runtime.Instance) void {
    const node = instance_bridge.getNodeBase(owner) orelse return;
    inline for (.{ .child_nodes, .children }) |field| if (node_rare_data.get(node.rare, field) == collection) node_rare_data.clear(&node.rare, field);
}

/// `owner` no longer keeps the child of its [SameObject] `attribute` that
/// `made` traced: end the edge, or the one waiting for `owner`'s wrapper -
/// for an impl that keeps the object itself (Element's NamedNodeMap) and
/// ends it in its teardown, as `end` does for a State's caches. Never makes
/// a wrapper.
pub fn forget(owner: *runtime.Instance, comptime attribute: []const u8) void {
    engine.forgetTracedChild(owner, slotOf(attribute));
}

/// `owner`'s destruction chain is at `State`'s level: end the edge each of
/// that level's cached children may still wait on (an owner freed before it
/// was ever wrapped). Never makes a wrapper; safe in any teardown, the
/// collector's included (engine.forgetTracedChild).
pub fn end(comptime State: type, owner: *runtime.Instance) void {
    // (The names of a State's fields are read letter by letter, on what the caller's own have left.)
    @setEvalBranchQuota(100_000);
    const own = &owner.getState(State).own;
    inline for (comptime std.meta.fieldNames(@TypeOf(own.*)), comptime std.meta.fieldTypes(@TypeOf(own.*))) |field_name, field_type| {
        if (comptime std.mem.startsWith(u8, field_name, "cached_") and field_type == ?*runtime.Instance) {
            if (@field(own, field_name) != null) engine.forgetTracedChild(owner, slotOf(field_name["cached_".len..]));
        }
    }
}

// ============================================================================
// An element's caches: in its rare data
// ============================================================================

/// The child `node` keeps in its rare data's `field`, or null before it made
/// one: `elementGet` and `nodeGet` for a caller that has the node (a node's
/// rare data and an element's are one word, its NodeBase's) - the binding's
/// read of a [SameObject] attribute, through the generated `kept_<attribute>`
/// (engines/v8 direct_members.zig `answerKept`, lane bind621).
pub inline fn keptByNode(node: *const NodeBase, comptime field: node_rare_data.Field) ?*runtime.Instance {
    // The reader takes a list by its wrapper's record, which a collection that took the wrapper ended (`keptIn`).
    if (comptime isCollectionOf(field)) return node_rare_data.get(node.rare, field);
    return keptIn(node.rare, field);
}

/// The child `owner`, an element, keeps in its rare data's `field`, or null
/// before it made one. The generated getter's hit: the element's holder,
/// then the field's slot (bit 0 needs no popcount). Never allocates.
pub inline fn elementGet(owner: *runtime.Instance, comptime field: node_rare_data.Field) ?*runtime.Instance {
    if (comptime isCollectionOf(field)) return nodeGet(owner, field);
    return keptIn(node_rare_data.of(owner), field);
}

/// The child `holder`'s `field` keeps: while it lives (`liveChild`). A live
/// collection clears its slot as it is freed (`collectionFreed`), and is gone for
/// a reader from the collection that took its wrapper, which is before that: its
/// teardown waits for the agent's safe point (dom.live_collections.Link.get).
inline fn keptIn(holder: node_rare_data.Holder, comptime field: node_rare_data.Field) ?*runtime.Instance {
    comptime std.debug.assert(node_rare_data.Value(field) == *runtime.Instance);
    if (comptime node_rare_data.keptOf(field)) |kept| {
        const link = node_rare_data.keptLink(holder, kept) orelse return null;
        return if (liveChild(link.instance, link.generation)) link.instance else null;
    }
    comptime std.debug.assert(isCollectionOf(field));
    const list = node_rare_data.get(holder, field) orelse return null;
    return if (runtime.instance_lifecycle.isCleanedUpOrCollected(list)) null else list;
}

/// Give `field`, and the generation beside it, their bits before the child is made.
fn reserveIn(context: node_rare_data.Context, holder: *node_rare_data.Holder, comptime field: node_rare_data.Field) error{OutOfMemory}!void {
    if (comptime node_rare_data.keptOf(field)) |kept| return node_rare_data.keptReserve(context, holder, kept);
    return node_rare_data.reserve(context, holder, field);
}

/// Name `child` in `field`, whose bits `reserveIn` gave. Never allocates.
fn nameIn(holder: *node_rare_data.Holder, comptime field: node_rare_data.Field, child: *runtime.Instance) void {
    if (comptime node_rare_data.keptOf(field)) |kept| return node_rare_data.keptSet(holder, kept, child);
    node_rare_data.putReserved(holder, field, child);
}

/// Give `field` its bit in `owner`'s rare data before the child is made, so
/// that keeping it after (`elementMade`) cannot fail: a child must not exist
/// unless it can be kept. InvalidStateError for an instance that is no
/// element.
pub fn elementReserve(owner: *runtime.Instance, comptime field: node_rare_data.Field) error{ OutOfMemory, InvalidStateError }!void {
    const access = node_rare_data.access(owner) orelse return error.InvalidStateError;
    try reserveIn(node_rare_data.contextOf(owner), access.holder, field);
}

/// `child` was just made for `owner`'s [SameObject] `attribute`, whose
/// `field` `elementReserve` gave its bit: the element keeps it as `made`
/// (or, a child that holds it, `madeHolder`) does - the edge first - and
/// only then names it there, in place (the holder is read now - making the
/// child may have moved the block). On a failed keep nothing is named and
/// the child goes back by `how`. The store never allocates.
pub fn elementMade(owner: *runtime.Instance, comptime field: node_rare_data.Field, child: *runtime.Instance, comptime attribute: []const u8, comptime how: Made) engine.Error!void {
    if (comptime isCollectionOf(field)) return nodeMade(owner, field, child, attribute, how);
    // Kept first, and named only once kept (`made`).
    if (comptime holdsElement(field)) try madeHolder(owner, child, attribute, how) else try made(owner, child, attribute, how);
    const access = node_rare_data.access(owner).?;
    nameIn(access.holder, field, child);
}

/// One rare-data cache of a level: its field and its attribute (the slot of
/// its edge).
pub const ElementCache = struct {
    field: node_rare_data.Field,
    attribute: []const u8,
};

/// `owner`'s destruction chain is at a level whose caches are `caches`, in
/// its rare data: end the edge each cached child may still wait on, as `end`
/// does for a State's. Runs before Element's teardown frees the block (the
/// chain runs a level before its parent's). The slots are left: the block
/// goes with the element. Never makes a wrapper.
pub fn endElement(owner: *runtime.Instance, comptime caches: []const ElementCache) void {
    const holder = node_rare_data.of(owner);
    if (holder.block() == null) return;
    inline for (caches) |cache| if (comptime !isCollectionOf(cache.field)) {
        if (node_rare_data.get(holder, cache.field) != null) engine.forgetTracedChild(owner, slotOf(cache.attribute));
    };
}

// ============================================================================
// A node's caches: in its rare data, whatever kind of node it is
// ============================================================================

/// The child `owner`, a node, keeps in its rare data's `field`, or null
/// before it made one - and for an instance that is no live node. The
/// generated getter's hit. Never allocates.
pub inline fn nodeGet(owner: *runtime.Instance, comptime field: node_rare_data.Field) ?*runtime.Instance {
    const node = instance_bridge.getNodeBase(owner) orelse return null;
    const child = keptIn(node.rare, field) orelse return null;
    // A list a native read made of a node no script had seen: from the first read
    // by one on it is the walk's. Without the memory the binding draws the edges.
    if (comptime isCollectionOf(field)) if (!node.traces_held.child_lists) keepByWalk(owner, node, child, field) catch {};
    return child;
}

/// Give `field` its bit in `owner`'s rare data before the child is made, so
/// that keeping it after (`nodeMade`) cannot fail. InvalidStateError for an
/// instance that is no live node.
pub fn nodeReserve(owner: *runtime.Instance, comptime field: node_rare_data.Field) error{ OutOfMemory, InvalidStateError }!void {
    const node = instance_bridge.getNodeBase(owner) orelse return error.InvalidStateError;
    try reserveIn(node.rareContext(), &node.rare, field);
}

/// `child` was just made for `owner`'s [SameObject] `attribute`, whose
/// `field` `nodeReserve` gave its bit: the node keeps it as `elementMade`
/// does - the edge first, then the name in place (the holder is read now -
/// making the child may have moved the block). The store never allocates.
pub fn nodeMade(owner: *runtime.Instance, comptime field: node_rare_data.Field, child: *runtime.Instance, comptime attribute: []const u8, comptime how: Made) engine.Error!void {
    const node = instance_bridge.getNodeBase(owner).?;
    // Kept first, named only once kept (`made`).
    if (comptime isCollectionOf(field)) {
        keepByWalk(owner, node, child, field) catch |err| return giveBack(child, how, err);
    } else try made(owner, child, attribute, how);
    nameIn(&node.rare, field, child);
}

/// `owner`'s destruction chain is at Node's level, whose caches `caches` are
/// in its rare data: end the edge each cached child may still wait on, as
/// `end` does for a State's. Runs before Node's teardown frees the block.
/// Never makes a wrapper.
pub fn endNode(owner: *runtime.Instance, comptime caches: []const ElementCache) void {
    const node = instance_bridge.getNodeBase(owner) orelse return;
    if (node.rare.block() == null) return;
    inline for (caches) |cache| if (comptime !isCollectionOf(cache.field)) {
        if (node_rare_data.get(node.rare, cache.field) != null) engine.forgetTracedChild(owner, slotOf(cache.attribute));
    };
}

//! Implementation for Node interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-node
//! WHATWG DOM Standard §4.4
//!
//! Node is the primary datatype for the entire DOM. It represents a single node
//! in the document tree. Node extends EventTarget, so all nodes can receive events.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const infra = @import("infra");
const Node = interfaces.Node;

// Import DOM module for unified tree implementation
// Note: We alias as dom_module to avoid conflict with local `dom` declarations
const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;
const NodeBase = dom_module.NodeBase;
const builtin = @import("builtin");
const invariant = @import("invariant");

pub const State = Node.State;

const log = std.log.scoped(.node);
const refcount_log = std.log.scoped(.refcount);

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    HierarchyRequestError,
    NotFoundError,
    OutOfMemory,
};

/// DOM §4.4 Node types
/// https://dom.spec.whatwg.org/#node
pub const NodeType = struct {
    pub const ELEMENT_NODE: u16 = 1;
    pub const ATTRIBUTE_NODE: u16 = 2;
    pub const TEXT_NODE: u16 = 3;
    pub const CDATA_SECTION_NODE: u16 = 4;
    pub const ENTITY_REFERENCE_NODE: u16 = 5; // legacy
    pub const ENTITY_NODE: u16 = 6; // legacy
    pub const PROCESSING_INSTRUCTION_NODE: u16 = 7;
    pub const COMMENT_NODE: u16 = 8;
    pub const DOCUMENT_NODE: u16 = 9;
    pub const DOCUMENT_TYPE_NODE: u16 = 10;
    pub const DOCUMENT_FRAGMENT_NODE: u16 = 11;
    pub const NOTATION_NODE: u16 = 12; // legacy
};

/// Document position flags for compareDocumentPosition
/// https://dom.spec.whatwg.org/#dom-node-comparedocumentposition
pub const DocumentPosition = struct {
    pub const DISCONNECTED: u16 = 0x01;
    pub const PRECEDING: u16 = 0x02;
    pub const FOLLOWING: u16 = 0x04;
    pub const CONTAINS: u16 = 0x08;
    pub const CONTAINED_BY: u16 = 0x10;
    pub const IMPLEMENTATION_SPECIFIC: u16 = 0x20;
};

/// Internal state for Node implementation
/// Uses NodeBase for tree structure - single source of truth in src/dom/
/// Tree operations delegate to src/dom/mutation.zig
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    /// A node with nothing to end but what every node has is freed without
    /// this level's teardown (dom.plain_teardown, which asks the node).
    pub const plain_teardown: dom_module.plain_teardown.Level = .{ .node = .{ .release_kept = &dom_module.node_rare_data.releaseKeptObjects } };

    /// This is the node's state: an instance whose chain keeps it is a
    /// counted node - its wrapper owns a reference, and its NodeBase holds
    /// the wrapper slot (runtime.lifetime.countedOf reads this declaration).
    pub const counted_node = true;

    /// A node's State does not nest EventTarget's (runtime.FlattenedState's
    /// `absent_base`; lane nm3, node-memory plan v2 X2 and I1): that level
    /// is the event listener list's address and the chain's live word, 16
    /// bytes on every node, where nearly no node has a listener. A node
    /// keeps its list in its rare block (NodeBase.eventListeners - Gecko's
    /// nsINode keeps its listener manager in its slots, its rare data) and
    /// its live bits in its NodeBase (`liveBits`). So the State block starts
    /// with the NodeBase, and a node is still an EventTarget: its ancestry
    /// lists EventTarget's State with no bytes behind it.
    pub const omits_base_state = true;

    /// The live bits of a node's State chain, a bit per level from Node's
    /// own (runtime.OwnState): a byte of the NodeBase (`NodeBase.live`).
    pub const LiveBits = u8;

    pub inline fn liveBits(self: *InternalState) *LiveBits {
        return &self.base.live;
    }

    // No allocator copy (lane perf2 batch 6): what the node allocates comes
    // from its Browser's allocator, runtime.allocatorOf(instance) - the one it
    // was made with, asserted in initOwn.

    // No pointer to its own NodeBase and no second node type (lane nm1's
    // layout batch; node-memory-plan-v2 section 6 items 4-5, the design's
    // N4): `node_base` was always `&base` while the node lived and null
    // once its teardown released it - which is exactly this level's live bit
    // (runtime.OwnState: `releaseNodeBase` clears it), so a holder of this
    // state holds a live NodeBase - and `node_type` was a copy of the
    // NodeBase's. 16 bytes a node.

    /// The node's NodeBase, by value (lane perf2 batch 5, Z7): with this
    /// state in the node's State block, the tree node is in that block too -
    /// one allocation per node, as a Blink or WebKit Node is one object. Its
    /// address lives as long as the block: released by the node's teardown,
    /// its bytes go back with the block (gc.releaseStorage, after the
    /// destruction chain).
    base: NodeBase,

    // No local name, namespace, prefix or node value here (lane perf2 b5:
    // 128 bytes on every node, set on 186 of 6.07 M - and never read): an
    // element's names are its ElementData's, a CharacterData's value its
    // data, an Attr's value its own state, a PI's target its own.

    // No node document here (lane nm1; the design's N4): it is ONE word of
    // the NodeBase, with its generation beside it (NodeBase.document_word,
    // `documentInstance`, `documentIsLive`). This state kept the Document's
    // Instance and the generation, and the NodeBase kept the Document's
    // NodeBase: two pointers to one document, 8 bytes a node.

    // No childNodes list here (lane nm1): the interface's [SameObject] cache
    // is the one copy; this state kept a second pointer to the same list. 8
    // bytes a node. And the cache is not in the generated State either
    // (lane nm2): it is a field of the node's rare block
    // (dom.node_rare_data's `child_nodes`), 8 more bytes a node.

    // isConnected reads NodeBase.is_connected, kept by the insertion and
    // removing steps; this state kept a copy nothing set.

    /// Owns nothing: the NodeBase is released by `releaseNodeBase`.
    pub fn deinit(self: *InternalState) void {
        _ = self;
    }
};

// Its internal state, in its own generated State (`own._internal`): runtime.OwnState.
const utils = @import("webidl").utils;
const Registry = runtime.OwnState(State, InternalState);

/// Get the internal state from an instance
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const internal = Registry.get(instance) orelse return null;
    // Refcount step 6: a read of a node step 7 would have freed is reported.
    if (dom_module.refcount_audit.on()) dom_module.refcount_audit.checkRead(&internal.base, .node_state, @returnAddress());
    return internal;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Its states and NodeBases left at its Browser's end (Browser.deinit).
    dom_module.teardown_sweeps.install(.nodes, &sweepRemaining);
    // dom.instance_bridge reaches a node's NodeBase through its state here,
    // before any node exists.
    // And where this State keeps the NodeBase: an offset of Node's own State,
    // for dom.element_data.ofNode (lane sel667, GitHub #672, [ruling
    // sel667-1] B1a).
    instance_bridge.install(.{
        .node_base_of = &nodeBaseOf,
        .node_base_offset = @offsetOf(State, "_embedded") + @offsetOf(InternalState, "base"),
    });
    // Every other node creator sets a node document through
    // `dom.node_document`, never through this impl. The hook is installed
    // here, before anything can hold this node to set its document.
    dom_module.node_document.install(.{ .set = &setNodeDocumentHook });
    // The reference counts reach a node's live node document through here.
    dom_module.refcount.install(.{ .node_document_counts = &nodeDocumentCounts, .child_nodes_freed = &childNodesFreed });
    // And a parser's DOM adapter frees a node it made and never inserted
    // through `dom.node_creation`, as the tree teardown frees a child.
    dom_module.node_creation.installNode(.{
        .destroy_uninserted = &destroyUninsertedHook,
        .clone = &cloneANode,
        .clone_plain = &clonePlain,
        .set_local_name = &setLocalNameHook,
    });
}

/// dom.instance_bridge's `node_base_of`: the NodeBase in `instance`'s own
/// Node state, or null when it is no node or its NodeBase is gone.
fn nodeBaseOf(instance: *runtime.Instance) ?*NodeBase {
    const internal = Registry.get(instance) orelse return null;
    return &internal.base;
}

/// What every node type may be given at construction: the source it is a copy of
/// (dom.node_copy.Birth; "clone a node"), or its place in a parser's list
/// (dom.node_copy.ScannedBirth).
pub const construction_args = .{ "copied", "scanned" };

/// Node's own construction steps: the generated chain runs EventTarget's
/// first.
///
/// The node type is a construction fact: the interface the node implements,
/// read off the most-derived State at comptime (`nodeTypeOf`) and stored
/// once - WebKit passes it to Node's constructor, `Node(Document&, NodeType,
/// ...)`, and its `nodeType()` is not virtual. No creation path sets it
/// afterwards.
///
/// Its internal state - the NodeBase in it - is kept by value in this level's
/// own State (`_embedded`, runtime.OwnState): the node is one block.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const node_type = comptime nodeTypeOf(StateType);

    // Node's internal state, by value in its own State (runtime.OwnState),
    // and in it the NodeBase - the unified tree structure: one block for the
    // whole node, made zeroed by Instance.init (lane perf2 batch 5, Z7). One
    // write of the whole state, no field left `undefined` (a fill in safe
    // builds).
    const internal = Registry.createFor(StateType, instance);
    errdefer Registry.remove(instance);
    // The chain's live bits are a byte of the NodeBase, which the write
    // below replaces whole: carried over (Node's own bit, just set).
    const live = internal.base.live;
    // A copy made from its source: DOM "clone a single node" gives it the source's node document,
    // state and registry (dom.node_copy). A node of a parser's list has the list's. Its Browser's
    // allocator is asserted once for all of them there.
    if (comptime @hasField(@TypeOf(args), "copied") or @hasField(@TypeOf(args), "scanned")) {
        const birth = if (comptime @hasField(@TypeOf(args), "copied")) args.copied else args.scanned;
        internal.* = .{ .base = birth.nodeBase(node_type, live) };
        instance_bridge.registerCopy(birth.destination.bridge, birth.destination.scope, instance, &internal.base, comptime instance_bridge.bytesOfState(@sizeOf(StateType), @alignOf(StateType)));
        birth.destination.count(comptime instance_bridge.bytesOfState(@sizeOf(StateType), @alignOf(StateType)));
        return;
    }
    // Everything the node allocates later, and every free, goes through its
    // Browser's allocator, runtime.allocatorOf (its NodeBase's `allocator()`),
    // found from its address: so the allocator it is made with must BE that
    // one - true in a Browser, whose realms are given its scope's allocator;
    // a test realm is given its scope's too (lane perf2 batch 6;
    // docs/lessons/architecture-a-nodes-creation-allocator-is-its-browsers-
    // only-inside-a-browser.md). Asserted in every safe build: the unit tests
    // and the WPT runner.
    if (std.debug.runtime_safety and !runtime.isScopeAllocator(instance, allocator))
        std.debug.panic("a node ({s}) made with an allocator that is not its Browser's (runtime.allocatorOf would free through another)", .{instance.vtable.name});
    internal.* = .{
        .base = .{
            .node_type = node_type,
            .live = live,
            .parent_node = null,
            .previous_or_last = null,
            .next_sibling = null,
            .is_connected = false,
            // Born with one reference, its creator's (rc_one), which it offers to
            // whoever takes it on first (NodeBase.RcFlags.creator; refcount7) -
            // a Document too, since refcount step 5i (lane refcount8): the
            // holder it is made for (a Window, a template's owner, a resource
            // cache) or its first wrapper takes it over.
            .rc_flags = .{},
        },
    };

    // Register the Instance <-> NodeBase mapping
    try instance_bridge.register(instance, &internal.base);
}

/// DOM 4.4: the node type of a node whose most-derived State is
/// `StateType` - the first node interface on its chain, walking up from the
/// most-derived (so a CDATASection, which is a Text, is CDATA_SECTION_NODE).
/// A State on no node interface's chain (Node or CharacterData made
/// directly, which nothing does) gets ELEMENT_NODE, the default it always had.
fn nodeTypeOf(comptime StateType: type) u16 {
    if (StateType == interfaces.Element.State) return NodeType.ELEMENT_NODE;
    if (StateType == interfaces.Attr.State) return NodeType.ATTRIBUTE_NODE;
    if (StateType == interfaces.CDATASection.State) return NodeType.CDATA_SECTION_NODE;
    if (StateType == interfaces.Text.State) return NodeType.TEXT_NODE;
    if (StateType == interfaces.ProcessingInstruction.State) return NodeType.PROCESSING_INSTRUCTION_NODE;
    if (StateType == interfaces.Comment.State) return NodeType.COMMENT_NODE;
    if (StateType == interfaces.Document.State) return NodeType.DOCUMENT_NODE;
    if (StateType == interfaces.DocumentType.State) return NodeType.DOCUMENT_TYPE_NODE;
    if (StateType == interfaces.DocumentFragment.State) return NodeType.DOCUMENT_FRAGMENT_NODE;
    if (!@hasField(StateType, "base") or @FieldType(StateType, "base") == void) return NodeType.ELEMENT_NODE;
    return nodeTypeOf(@FieldType(StateType, "base"));
}

/// Get Node's internal state
pub fn getInternalState(instance: *runtime.Instance) ?*InternalState {
    const internal = Registry.get(instance) orelse return null;
    // Refcount step 6: a read of a node step 7 would have freed is reported.
    if (dom_module.refcount_audit.on()) dom_module.refcount_audit.checkRead(&internal.base, .node_state, @returnAddress());
    return internal;
}

/// Deinitialize instance
///
/// This frees the node's whole subtree - every descendant, leaves first,
/// without recursion (dom.tree_teardown.freeAllDescendants) - before cleaning
/// up this node's own resources, so the entire subtree is freed when a node
/// is destroyed: its children are no longer reachable through the tree.
pub fn deinit(instance: *runtime.Instance) void {
    // Check if cleanup was already marked as started. A tree's teardown
    // (deinitNodeByType) marks it before the node's own deinit runs; any
    // other caller - the collector's onObjectFreed, a direct call, the
    // realm end's orphaned-iframe phase through HTMLIFrameElement.deinit -
    // may not have, and it is marked now.
    // This handles both cases:
    // 1. Called through type-specific deinit chain: already marked, proceed with cleanup
    // 2. Called directly (e.g., for Text nodes): mark now and proceed
    if (!runtime.instance_lifecycle.isBeingCleanedUp(instance)) {
        // Not yet marked, mark it now
        if (!runtime.instance_lifecycle.markCleanupStarted(instance)) {
            return; // Race condition - someone else started cleanup
        }
    }

    // The host is freeing the node: its wrapper must not free it again.
    // When Document.deinit triggers this cleanup, we're cleaning up the DOM
    // tree, and the engine's wrapper cache also references these nodes;
    // unmarked, its teardown would run deinit again (a double free).
    engine.platformObjectDestroyed(instance);

    // No intersection observer observes it from here on; one whose last
    // target it was lets go of its hold.
    dom_module.intersection_targets.targetDestroyed(instance);

    // First, every descendant goes - leaves first, each unlinked from its
    // parent and torn down only once it has no children left
    // (dom.tree_teardown.freeAllDescendants): the teardown a tree runs for a
    // child, deinitNodeByType, in constant stack at any depth. Calling each
    // child's teardown from here - its Node.deinit calling its children's -
    // took one set of frames per tree level: a 10,000-deep tree overflowed
    // the stack at its teardown (lane crash1). WebKit unlinks each child
    // before its last reference goes (ContainerNodeAlgorithms.cpp
    // removeDetachedChildrenInContainer) and its earlier deletion queue,
    // Blink's until Oilpan, destroyed no node inside its parent's
    // destruction; Oilpan finalizes each node alone.
    //
    // This node's own type-specific teardown has run (the chain reaches here
    // last); its descendants' each run in full, children first. A descendant
    // whose teardown another path began already is unlinked and left to
    // that path (deinitNodeByType's markCleanupStarted), as before.
    if (Registry.get(instance)) |internal| {
        _ = dom_module.tree_teardown.freeAllDescendants(&internal.base, &deinitNodeByType);
        // Releases the NodeBase and clears this level's live bit - the whole
        // of this state's teardown: no second `Registry.remove` follows (it
        // re-read the slab generation and the State to clear a bit that is
        // clear either way: `releaseNodeBase` cleared it, and when `get`
        // answered null there is no bit to clear).
        releaseNodeBase(instance, internal, .with_document_counts);
    }

    // Record that cleanup is complete - and keep recording it. While the
    // wrapper cache is tearing down, platformObjectDestroyed cannot flag the
    // entry, so this record is the only thing that stops the cache running
    // this deinit a second time. A reissued slot starts fresh (Instance.init).
    runtime.instance_lifecycle.markCleanupComplete(instance);

    // EventTarget cleanup happens via inheritance chain
    interfaces.EventTarget.deinitChain(instance);
}

/// `dom.node_creation.destroyUninserted` (and `destroyRoot`): the creator
/// drops `instance` neither wrapped nor inserted, so its born reference ends
/// first (refcount7's hand-on point H4), then the node is torn down.
fn destroyUninsertedHook(instance: *runtime.Instance) void {
    if (instance_bridge.getNodeBase(instance)) |base| dom_module.refcount.endCreatorReferenceForTeardown(base);
    deinitNodeByType(instance);
}

/// Deinitialize a node based on its node type.
/// This dispatches to the appropriate interface's deinit function.
///
/// This is called from Node.deinit's subtree walk (dom.tree_teardown.freeAllDescendants)
/// for each descendant once it has no children left. The type-specific deinit
/// (e.g., Element.deinit) chains back to Node.deinit, which finds no subtree
/// to walk: a tree of any depth is freed in constant stack.
///
/// Also used by DomTreeAdapter to clean up orphaned nodes that were never attached
/// to the document tree.
pub fn deinitNodeByType(instance: *runtime.Instance) void {
    const generation = runtime.SlabAllocator.generationOf(instance);
    if (generation == runtime.SlabAllocator.dead_generation) return;
    const ctx = instance.ctx;
    const teardown_started = runtime.cleanup_coordinator.isContextTearingDown();
    // The teardown is recorded FIRST, before anything of the node runs - and
    // this is the check that it has not begun already (a collection's and a
    // tree's, or two trees'). platformObjectDestroyed below arms the node's
    // wrapper weak, and the node's own deinit runs before Node.deinit's part:
    // a collection inside that window found a teardown that had "not
    // started", and its finalizer ran the node's deinit again, under itself
    // (tests/v8/teardown_gc_window_test.zig). A node with a parent was its
    // tree's anyway (wrapper_cache treeOwns); a root - the parser's adapter
    // frees one through dom.node_creation.destroyUninserted - was not.
    if (!runtime.instance_lifecycle.markCleanupStarted(instance)) return;

    // Whether script can be proven never to have reached this node, read
    // before its teardown frees the NodeBase: no wrap marked it in any realm
    // ([wrap_tracking]) and it has no bound wrapper. The safe default - an
    // engine that does not track wraps, a node with no state to read - is
    // "it may have been".
    var provably_unwrapped = false;

    // A collected child's wrapper can leave its native storage to the tree.
    // Return that storage after the complete type-specific resource teardown,
    // only while the captured generation still names this same instance.
    // Cached wrappers retain their existing storage owner until collection.
    //
    // Never query a wrapper cache during coordinated teardown: its map can
    // still contain already-disposed entries. A retired originating realm
    // also cannot prove absence of wrappers in another live realm. It keeps
    // its agent identity after hasEngine becomes false (ContextData.agent,
    // V8 retireEntry), unlike an engine-less native parser/test context.
    //
    // A node no wrapper ever reached needs no such query: nothing in any
    // realm can reach its slot. During a realm's coordinated teardown its
    // storage goes to the coordinator, which returns it once the teardown's
    // last phase is done (CleanupCoordinator.releaseDeferredStorage) - so
    // nothing the later phases read changes. It used to stay until the
    // Browser ended: every page's unwrapped nodes kept their slots (lane
    // unwrapped1; WebKit's unreferenced children die with their container,
    // ContainerNodeAlgorithms.cpp removeDetachedChildrenInContainer).
    defer {
        if (runtime.SlabAllocator.generationOf(instance) == generation and
            runtime.instance_lifecycle.isCleanedUp(instance))
        {
            if (!teardown_started and !runtime.cleanup_coordinator.isContextTearingDown()) {
                // A retired realm (no engine left, its agent kept) can ask no
                // wrapper cache, and could not prove that no OTHER realm wraps
                // the node - so it kept every slot. The slot's wrap mark is
                // that proof, for every realm ([wrap_tracking]: no engine
                // object bound now). Without it - JavaScriptCore, QuickJS, the
                // test adapter: provably_unwrapped is false - the slot stays,
                // as before. A frame's retired realms' documents, torn down by
                // the deferred teardown queue after their realm lost its
                // engine, kept their html, head and body until the Browser
                // ended (lane pageretention1: 52 of each a pass of 42
                // browsing-the-web files).
                if (if (ctx.hasEngine()) !engine.hasWrapper(instance) else (ctx.agent == null or provably_unwrapped))
                    runtime.gc.releaseStorage(instance);
            } else if (provably_unwrapped and runtime.cleanup_coordinator.isContextTearingDown()) {
                runtime.cleanup_coordinator.deferStorageRelease(instance, generation);
            }
        }
    }

    // Its wrapper must not free it again (engine.platformObjectDestroyed).
    engine.platformObjectDestroyed(instance);

    const internal = Registry.get(instance) orelse {
        // No internal state found, try generic EventTarget cleanup
        interfaces.EventTarget.deinitChain(instance);
        return;
    };
    provably_unwrapped = runtime.instance_lifecycle.provablyUnwrapped(engine.capabilities.wrap_tracking != .unsupported, instance) and
        internal.base.wrapper.isEmpty();

    // Dispatch based on node type to call the appropriate interface's deinit.
    // Each interface's deinit chains back to Node.deinit, which frees the
    // node's subtree (if it still has one: a root) through its links - so
    // DO NOT clear the child links here.
    switch (internal.base.node_type) {
        NodeType.TEXT_NODE => {
            interfaces.Text.deinit(instance);
        },
        NodeType.COMMENT_NODE => {
            interfaces.Comment.deinit(instance);
        },
        NodeType.DOCUMENT_TYPE_NODE => {
            interfaces.DocumentType.deinit(instance);
        },
        NodeType.DOCUMENT_FRAGMENT_NODE => {
            interfaces.DocumentFragment.deinit(instance);
        },
        NodeType.PROCESSING_INSTRUCTION_NODE => {
            interfaces.ProcessingInstruction.deinit(instance);
        },
        NodeType.CDATA_SECTION_NODE => {
            interfaces.CDATASection.deinit(instance);
        },
        NodeType.ELEMENT_NODE => deinitElement(instance),
        NodeType.DOCUMENT_NODE => {
            // Document nodes - this shouldn't typically happen in child iteration
            // but handle it for completeness
            interfaces.Document.deinit(instance);
        },
        // An Attr's own teardown, like every other type's: Attr's part (its
        // names, its value, its edge to its element), then Node's. It was
        // the fallback below, which cleared Node's live bit and ran
        // EventTarget's deinit only - so the NodeBase was never released
        // (its rare block and what that owns stayed allocated, out of the
        // final sweep's sight: the sweep walks by the bit), the bridge and
        // the Browser's DOM memory still counted the node, and its teardown
        // was never marked complete, so its slot never went back
        // (tests/dom/nm3_attr_teardown_test.zig).
        NodeType.ATTRIBUTE_NODE => interfaces.Attr.deinit(instance),
        // No interface makes any other type (`nodeTypeOf` answers one of the
        // nine above). The default is the safe answer all the same: the
        // node's own deinit when its vtable names one, completed by Node's
        // part - the one exit of a NodeBase (`releaseNodeBase`) - when that
        // did not reach it.
        else => {
            if (instance.vtable.deinit) |own_deinit| own_deinit(instance);
            if (!runtime.instance_lifecycle.isCleanedUp(instance)) deinit(instance);
        },
    }
}

/// An element's teardown is its OWN: the deinit its interface's vtable names
/// - the function the collector's finalizer runs for a collected root
/// (gc_integration.onObjectFreed) - which chains through its ancestors'
/// deinits to Node.deinit, and from there to its children. Blink and WebKit
/// destroy a node through its own virtual destructor the same way.
///
/// It used to be chosen by local name, with Element.deinit for every element
/// it did not name: HTMLElement's state (an element's inline style) and the
/// element type's own (an input's dirty value, a textarea's raw value, an
/// object's content navigable) stayed in their address-keyed registries, to
/// be overwritten - leaked - or inherited by the next element the slab put at
/// the address (docs/lessons/architecture-an-address-keyed-entry-a-teardown-misses-is-inherited.md).
///
/// The default is the safe answer: a deinit that never reaches Node's - a
/// codegen stub that does not chain, or none at all - is completed as an
/// Element, so a type nobody audited loses at most its own state, never its
/// node state or its subtree. Every element a tree can hold today chains
/// (tests/html/element_teardown_test.zig makes each one the HTML factory can).
fn deinitElement(instance: *runtime.Instance) void {
    if (instance.vtable.deinit) |own_deinit| own_deinit(instance);
    if (!runtime.instance_lifecycle.isCleanedUp(instance)) {
        log.debug("{s}'s deinit did not reach Node's: completed as an Element", .{instance.vtable.name});
        interfaces.Element.deinit(instance);
    }
}

// =============================================================================
// Getters
// =============================================================================

/// Getter for nodeType
/// https://dom.spec.whatwg.org/#dom-node-nodetype
/// Returns an integer corresponding to the type of the node
pub fn get_nodeType(instance: *runtime.Instance) anyerror!u16 {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return direct_nodeType(&internal.base);
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621): what a member reads of its node, as a function of the node alone. The
// binding answers script with it, outside the DOM-algorithm bracket; the
// member's get_ or call_ function reads through it too.
// ----------------------------------------------------------------------------

pub fn direct_nodeType(node: *const NodeBase) u8 {
    return node.node_type;
}

/// DOM 4.4 isConnected: "true if this is connected". `is_connected` is exact
/// for every node but a document, which is its own root (dom.shadow_hosts.
/// attached says how a shadow root's stays so).
pub fn direct_isConnected(node: *const NodeBase) bool {
    return node.is_connected or node.node_type == NodeType.DOCUMENT_NODE;
}

/// DOM 4.4 ownerDocument: "null if this is a document; otherwise this's node
/// document". A node that names no live document is the getter's to answer.
pub fn direct_ownerDocument(node: *const NodeBase) error{AskGeneric}!?*const NodeBase {
    if (node.node_type == NodeType.DOCUMENT_NODE) return null;
    return node.documentBase() orelse error.AskGeneric;
}

pub fn direct_parentNode(node: *const NodeBase) ?*const NodeBase {
    return node.parent_node;
}

/// DOM 4.4 parentElement: the parent, if it is an element.
pub fn direct_parentElement(node: *const NodeBase) ?*const NodeBase {
    const parent = node.parent_node orelse return null;
    return if (parent.node_type == NodeType.ELEMENT_NODE) parent else null;
}

pub fn direct_firstChild(node: *const NodeBase) ?*const NodeBase {
    return node.firstChild();
}

pub fn direct_lastChild(node: *const NodeBase) ?*const NodeBase {
    return node.lastChild();
}

pub fn direct_previousSibling(node: *const NodeBase) ?*const NodeBase {
    return node.previousSibling();
}

pub fn direct_nextSibling(node: *const NodeBase) ?*const NodeBase {
    return node.next_sibling;
}

pub fn direct_hasChildNodes(node: *const NodeBase) bool {
    return node.firstChild() != null;
}

/// DOM 4.4 isSameNode(otherNode): "true if otherNode is this".
pub fn direct_isSameNode(node: *const NodeBase, other: ?*const NodeBase) bool {
    return node == other;
}

/// DOM 4.4 contains(other): "true if other is an inclusive descendant of
/// this; otherwise false (including when other is null)".
pub fn direct_contains(node: *const NodeBase, other: ?*const NodeBase) bool {
    return node.contains(other);
}

// The tree's direct writers (lane ins653, GitHub #653): a node, with a few under it at most, where nobody is told
// (dom.mutation insertDirectly, removeDirectly and replaceDirectly, which ask).

/// DOM 4.4 appendChild(node): "append node to this".
pub fn direct_appendChild(parent: *NodeBase, node: *NodeBase) error{AskGeneric}!*NodeBase {
    try dom_module.mutation.insertDirectly(node, parent, null);
    return node;
}

/// DOM 4.4 insertBefore(node, child): "pre-insert node into this before child".
pub fn direct_insertBefore(parent: *NodeBase, node: *NodeBase, child: ?*NodeBase) error{AskGeneric}!*NodeBase {
    try dom_module.mutation.insertDirectly(node, parent, child);
    return node;
}

/// DOM 4.4 removeChild(child): "pre-remove child from this".
pub fn direct_removeChild(parent: *NodeBase, child: *NodeBase) error{AskGeneric}!*NodeBase {
    try dom_module.mutation.removeDirectly(child, parent);
    return child;
}

/// DOM 4.4 replaceChild(node, child): "replace child with node within this".
pub fn direct_replaceChild(parent: *NodeBase, node: *NodeBase, child: *NodeBase) error{AskGeneric}!*NodeBase {
    try dom_module.mutation.replaceDirectly(child, node, parent);
    return child;
}

/// `set_nodeValue` of a Text or a Comment, whose data it is, where nobody is told; any other node's is the setter's.
pub fn direct_set_nodeValue(node: *NodeBase, value: *dom_module.CallText) error{AskGeneric}!void {
    return dom_module.mutation.setDataDirectly(node, value);
}

/// `set_textContent` of an element or a fragment that has no child or one Text, where nobody is told: "string replace all"
/// with a string that is not empty. And of a Text or a Comment: its data.
pub fn direct_set_textContent(parent: *NodeBase, value: *dom_module.CallText) error{AskGeneric}!void {
    if (parent.child_facts.leaf) return dom_module.mutation.setDataDirectly(parent, value);
    // Step 1: "If string is not the empty string", for null otherwise.
    if (value.len == 0) return dom_module.mutation.replaceAllDirectly(null, parent);
    return dom_module.mutation.replaceAllWithTextDirectly(parent, value);
}

/// A new Text node whose data is `string` and whose node document is `parent`'s.
fn newText(parent: *runtime.Instance, string: []const u8) !*NodeBase {
    const text = try interfaces.Text.initWith(parent.ctx.allocator, parent.ctx, .{ .data = string });
    errdefer interfaces.Text.deinit(text);
    const base = instance_bridge.getNodeBase(text) orelse return error.InvalidStateError;
    if (instance_bridge.getNodeBase(parent)) |node| if (node.documentInstance()) |document| try setOwnerDocument(text, document);
    return base;
}

/// The Instance a direct member's node is: null for none, and for one its
/// teardown released.
fn instanceOf(node: ?*const NodeBase) ?*runtime.Instance {
    return (node orelse return null).registeredInstance();
}

/// Getter for nodeName
/// https://dom.spec.whatwg.org/#dom-node-nodename
/// Returns a string appropriate for the type of node
pub fn get_nodeName(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    return switch (internal.base.node_type) {
        NodeType.ELEMENT_NODE => blk: {
            // For Element: its HTML-uppercased qualified name - which is
            // exactly what Element.tagName is defined as (DOM 4.9), so this
            // delegates rather than reimplementing the namespace and prefix
            // rules.
            //
            // It must NOT read `internal.local_name`: an element's local name
            // lives in ELEMENT's state, not Node's, so that field is null for
            // every element and `nodeName` came back "" while `localName` was
            // correct. Same shape as CharacterData data living in
            // CharacterData rather than Node.node_value.
            break :blk interfaces.Element.get_tagName(instance) catch
                runtime.DOMString.initEmpty();
        },
        // Attr: its qualified name - the Attr impl's, cloned for the caller.
        NodeType.ATTRIBUTE_NODE => interfaces.Attr.get_name(instance) catch runtime.DOMString.initEmpty(),
        NodeType.TEXT_NODE => runtime.DOMString.initInterned("#text"),
        NodeType.CDATA_SECTION_NODE => runtime.DOMString.initInterned("#cdata-section"),
        // ProcessingInstruction: its target - ProcessingInstruction's, read
        // through its IDL member as Element's tagName is above (Node's
        // local_name is never set for one, so nodeName came back "").
        NodeType.PROCESSING_INSTRUCTION_NODE => interfaces.ProcessingInstruction.get_target(instance) catch runtime.DOMString.initEmpty(),
        NodeType.COMMENT_NODE => runtime.DOMString.initInterned("#comment"),
        NodeType.DOCUMENT_NODE => runtime.DOMString.initInterned("#document"),
        NodeType.DOCUMENT_TYPE_NODE => interfaces.DocumentType.get_name(instance) catch runtime.DOMString.initEmpty(),
        NodeType.DOCUMENT_FRAGMENT_NODE => runtime.DOMString.initInterned("#document-fragment"),
        else => runtime.DOMString.initEmpty(),
    };
}

/// `nodeName`, a direct member (codegen/direct_members.zig). An Attr's, a DocumentType's and a processing instruction's are the
/// getter's.
pub fn direct_nodeName(node: *const NodeBase) error{AskGeneric}![]const u8 {
    return switch (node.node_type) {
        NodeType.ELEMENT_NODE => interfaces.Element.direct_tagName(node),
        NodeType.TEXT_NODE => "#text",
        NodeType.CDATA_SECTION_NODE => "#cdata-section",
        NodeType.COMMENT_NODE => "#comment",
        NodeType.DOCUMENT_NODE => "#document",
        NodeType.DOCUMENT_FRAGMENT_NODE => "#document-fragment",
        else => error.AskGeneric,
    };
}

/// Getter for baseURI
/// Spec: https://dom.spec.whatwg.org/#dom-node-baseuri - "this's node
/// document's document base URL, serialized".
///
/// HTML "document base URL" (dom.document_internals.documentBaseURL): the
/// frozen base URL of the first `base` element with an `href` attribute in
/// tree order, then the base URL override, and otherwise the document's
/// fallback base URL: its about base URL - what an about:srcdoc or
/// about:blank document inherits from its creator - or else its URL.
///
/// The binding frees the returned string.
pub fn get_baseURI(instance: *runtime.Instance) anyerror!runtime.USVString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instance.ctx.allocator.dupe(u8, baseOf(&internal.base) orelse return error.InvalidStateError);
}

/// `baseURI`, a direct member: BORROWED, the document's text.
pub fn direct_baseURI(node: *const NodeBase) error{AskGeneric}![]const u8 {
    return baseOf(node) orelse error.AskGeneric;
}

fn baseOf(node: *const NodeBase) ?[]const u8 {
    const document = if (node.node_type == NodeType.DOCUMENT_NODE) node.instance() else node.documentInstance() orelse return null;
    return dom_module.document_internals.documentBaseURL(document);
}

/// Getter for isConnected
/// https://dom.spec.whatwg.org/#dom-node-isconnected
/// Returns true if the node is connected (its shadow-including root is a document)
///
/// Per DOM spec, a node is connected if its root is a document. For shadow trees,
/// we must follow the shadow host chain to determine connection status:
/// - If root is a Document, the node is connected
/// - If root is a ShadowRoot, check if its host element is connected
///
/// This implementation first checks the cached is_connected flag, then falls back
/// to dynamic computation for shadow DOM nodes where the flag may not be set correctly.
pub fn get_isConnected(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const node_base = &internal.base;
    const connected = direct_isConnected(node_base);
    // The flag against the definition, in Debug: DOM's "connected", "its
    // shadow-including root is a document", walked.
    if (builtin.mode == .debug) invariant.assert(connected == isConnectedThroughShadow(instance, node_base), @src());
    return connected;
}

/// Compute isConnected dynamically, following shadow hosts
/// This handles cases where a node is in a shadow tree whose host is connected
fn isConnectedThroughShadow(instance: *runtime.Instance, node_base: *NodeBase) bool {
    _ = instance;

    // Find the root node
    var current: *const NodeBase = node_base;
    while (current.parent_node) |parent| {
        current = parent;
    }

    // If root is a Document, we're connected
    if (current.node_type == NodeType.DOCUMENT_NODE) {
        return true;
    }

    // If root is a DocumentFragment, check if it's a ShadowRoot with a connected host
    if (current.node_type == NodeType.DOCUMENT_FRAGMENT_NODE) {
        // Get the runtime.Instance for this DocumentFragment
        const root_opaque = instance_bridge.getInstance(@constCast(current)) orelse return false;
        const root_instance: *runtime.Instance = @ptrCast(@alignCast(root_opaque));

        // A ShadowRoot (its host getter answers; a plain DocumentFragment,
        // or a shadow root whose host is gone, has none): check whether its
        // host is connected.
        if (root_instance.stateAs(interfaces.ShadowRoot.State) != null) {
            if (interfaces.ShadowRoot.get_host(root_instance) catch null) |host| {
                // Recursively check if the host element is connected
                if (getInternal(host)) |host_internal| {
                    const host_node_base = &host_internal.base;
                    // Check cached value first
                    if (host_node_base.is_connected) {
                        return true;
                    }
                    // Recurse to follow further shadow hosts
                    return isConnectedThroughShadow(host, host_node_base);
                }
            }
        }
    }

    return false;
}

/// Getter for ownerDocument
/// https://dom.spec.whatwg.org/#dom-node-ownerdocument
/// Returns the document that the node belongs to, or null for Document nodes
pub fn get_ownerDocument(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Document nodes return null
    if (internal.base.node_type == NodeType.DOCUMENT_NODE) {
        return null;
    }

    return liveOwnerDocument(internal);
}

/// `internal`'s node document, through the net (NodeBase.document_generation):
/// a document freed under the node that names it is never handed out. A node
/// keeps its document, so a freed one is a bug, logged.
fn liveOwnerDocument(internal: *const InternalState) error{InvalidStateError}!?*runtime.Instance {
    const document = internal.base.documentInstance() orelse return null;
    if (!internal.base.documentIsLive()) {
        log.warn("a node's document was freed while the node named it (node type {d})", .{internal.base.node_type});
        return error.InvalidStateError;
    }
    return document;
}

/// Getter for parentNode
/// https://dom.spec.whatwg.org/#dom-node-parentnode
pub fn get_parentNode(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_parentNode(&internal.base));
}

/// Getter for parentElement
/// https://dom.spec.whatwg.org/#dom-node-parentelement
/// Returns parent if parent is an Element, otherwise null
pub fn get_parentElement(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_parentElement(&internal.base));
}

/// dom.refcount's hook: `list`, `node`'s childNodes list, is being freed.
/// The node's cache of it - the generated interface's [SameObject] one - is
/// raw (the list holds the node, never the reverse: refcount design section
/// 3), and lets it go: the next read makes a new list.
fn childNodesFreed(node: *runtime.Instance, list: *runtime.Instance) void {
    const internal = Registry.get(node) orelse return;
    const rare = &internal.base.rare;
    if (dom_module.node_rare_data.get(rare.*, .child_nodes) == list) dom_module.node_rare_data.clear(rare, .child_nodes);
}

/// Getter for childNodes
/// https://dom.spec.whatwg.org/#dom-node-childnodes
/// Returns a live NodeList of child nodes.
/// [SameObject]: the generated interface caches what this makes (in the
/// node's rare block, the one copy; `childNodesFreed` clears it) and calls
/// here only while it holds none - so this makes the list and keeps nothing.
pub fn get_childNodes(instance: *runtime.Instance) anyerror!*runtime.Instance {
    _ = getInternal(instance) orelse return error.InvalidStateError;

    // Create a live NodeList for this node's children: made through its
    // interface, made live over them by NodeList's step (dom.node_lists).
    const list = try interfaces.NodeList.init(runtime.allocatorOf(instance), instance.ctx);
    errdefer runtime.gc.releaseOwned(list);
    try dom_module.node_lists.childNodes(list, instance);

    return list;
}

/// Getter for firstChild
/// https://dom.spec.whatwg.org/#dom-node-firstchild
pub fn get_firstChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_firstChild(&internal.base));
}

/// Getter for lastChild
/// https://dom.spec.whatwg.org/#dom-node-lastchild
pub fn get_lastChild(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_lastChild(&internal.base));
}

/// Getter for previousSibling
/// https://dom.spec.whatwg.org/#dom-node-previoussibling
pub fn get_previousSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_previousSibling(&internal.base));
}

/// Getter for nextSibling
/// https://dom.spec.whatwg.org/#dom-node-nextsibling
pub fn get_nextSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return instanceOf(direct_nextSibling(&internal.base));
}

/// Getter for nodeValue
/// https://dom.spec.whatwg.org/#dom-node-nodevalue
/// Returns/sets the value of the node depending on node type
pub fn get_nodeValue(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    return switch (internal.base.node_type) {
        NodeType.TEXT_NODE,
        NodeType.CDATA_SECTION_NODE,
        NodeType.PROCESSING_INSTRUCTION_NODE,
        NodeType.COMMENT_NODE,
        => blk: {
            // For CharacterData nodes, the data is stored in CharacterData's internal state
            const data_slice = dom_module.character_data.dataOf(instance) orelse {
                break :blk runtime.DOMString.initEmpty();
            };
            break :blk runtime.DOMString.initInterned(data_slice);
        },
        // Attr: this's value - the Attr impl's, which reads its element's
        // list while it has one. Cloned for the caller, who frees it.
        NodeType.ATTRIBUTE_NODE => interfaces.Attr.get_value(instance) catch runtime.DOMString.initEmpty(),
        // DOM 4.4 nodeValue: "Otherwise: Null" - an Element, Document,
        // DocumentType or DocumentFragment has none (it returned "", which
        // every createElementNS and createDocument case asserting
        // `element.nodeValue === null` failed on).
        else => null,
    };
}

/// DOM "descendant text content" of `root`: the data of its Text descendants (CDATA sections
/// included), in tree order, concatenated - into one exact allocation of `allocator`, or null
/// for none. Two walks over the tree's own links (NodeBase), the lengths and then the copies,
/// where a recursion through every child's Instance grew a list as it went (lane ins653, GitHub
/// #653: dom.text-content's read). Blink's Node::textContent and WebKit's walk the links the same
/// way (NodeTraversal); a shadow tree is no descendant.
fn descendantTextContent(root: *NodeBase, allocator: std.mem.Allocator) !?[]u8 {
    var total: usize = 0;
    var at = nextInSubtree(root, root);
    while (at) |node| : (at = nextInSubtree(node, root)) total += (textDataOf(node) orelse continue).len;
    if (total == 0) return null;
    const out = try allocator.alloc(u8, total);
    var written: usize = 0;
    at = nextInSubtree(root, root);
    while (at) |node| : (at = nextInSubtree(node, root)) {
        const data = textDataOf(node) orelse continue;
        @memcpy(out[written..][0..data.len], data);
        written += data.len;
    }
    return out;
}

/// A Text or CDATA node's data, borrowed; null for every other node. Read from the node's own block
/// (dom.character_data.Data.ofLeaf), with no hook and no brand check a node of the tree.
fn textDataOf(node: *NodeBase) ?[]const u8 {
    if (node.node_type != NodeType.TEXT_NODE and node.node_type != NodeType.CDATA_SECTION_NODE) return null;
    return leafDataOf(node);
}

/// The data of `node`, a CharacterData node by its type, borrowed; null for one that has claimed no
/// data yet, or no longer stands.
inline fn leafDataOf(node: *NodeBase) ?[]const u8 {
    if (!node.child_facts.leaf or node.registeredInstance() == null) return null;
    return dom_module.character_data.Data.ofLeaf(node).getData();
}

/// The node after `node` in `root`'s light subtree, in tree order; null past its end.
fn nextInSubtree(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != root) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}

/// Getter for textContent
/// https://dom.spec.whatwg.org/#dom-node-textcontent
/// Returns the text content of the node and its descendants
pub fn get_textContent(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    return switch (internal.base.node_type) {
        NodeType.DOCUMENT_NODE, NodeType.DOCUMENT_TYPE_NODE => {
            // Returns null
            return null;
        },
        NodeType.TEXT_NODE,
        NodeType.CDATA_SECTION_NODE,
        NodeType.PROCESSING_INSTRUCTION_NODE,
        NodeType.COMMENT_NODE,
        => blk: {
            // DOM 4.4: returns this's data, which CharacterData owns.
            const data_slice = dom_module.character_data.dataOf(instance) orelse {
                break :blk runtime.DOMString.initEmpty();
            };
            break :blk runtime.DOMString.initInterned(data_slice);
        },
        // Attr: this's value, as for nodeValue.
        NodeType.ATTRIBUTE_NODE => interfaces.Attr.get_value(instance) catch runtime.DOMString.initEmpty(),
        NodeType.ELEMENT_NODE, NodeType.DOCUMENT_FRAGMENT_NODE => {
            // The descendant text content, in instance.ctx.allocator: the V8 callback frees a
            // returned string with it.
            const text = (try descendantTextContent(&internal.base, instance.ctx.allocator)) orelse return runtime.DOMString.initEmpty();
            return runtime.DOMString.initOwned(text);
        },
        else => runtime.DOMString.initEmpty(),
    };
}

/// `get_nodeValue`, a direct member (codegen/direct_members.zig): the data of a node that has some, null of any other but an
/// Attr, whose value its element keeps.
pub fn direct_nodeValue(node: *const NodeBase) error{AskGeneric}!?[]const u8 {
    if (!node.child_facts.leaf) return if (node.node_type == NodeType.ATTRIBUTE_NODE) error.AskGeneric else null;
    const data = leafDataOf(@constCast(node)) orelse return error.AskGeneric;
    return if (data.len <= longest_direct_text) data else error.AskGeneric;
}

/// `get_textContent`, a direct member (codegen/direct_members.zig; lane sel667, GitHub #595, [ruling sel667-51]), where the
/// answer is one Text's own data: of a Text, and of an element whose only child it is - a list item, a cell, a label. Any
/// other node's, a text put together of several nodes and a very long one are the getter's.
pub fn direct_textContent(node: *const NodeBase) error{AskGeneric}!?[]const u8 {
    const text = if (node.node_type == NodeType.TEXT_NODE) node else only: {
        if (node.node_type != NodeType.ELEMENT_NODE) return error.AskGeneric;
        const child = node.firstChild() orelse return "";
        if (child.next_sibling != null or child.node_type != NodeType.TEXT_NODE) return error.AskGeneric;
        break :only child;
    };
    const data = leafDataOf(@constCast(text)) orelse return error.AskGeneric;
    if (data.len > longest_direct_text) return error.AskGeneric;
    return data;
}

const longest_direct_text = 1 << 16;

// =============================================================================
// Setters
// =============================================================================

/// Setter for nodeValue
/// https://dom.spec.whatwg.org/#dom-node-nodevalue
pub fn set_nodeValue(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    switch (internal.base.node_type) {
        // DOM 4.4: for CharacterData, "replace data with node this, offset 0,
        // count this's length, and data the given value". That lives in
        // CharacterData's own state and must go through replace data so live
        // ranges are updated; Node.node_value is not read for these types.
        NodeType.TEXT_NODE,
        NodeType.CDATA_SECTION_NODE,
        NodeType.PROCESSING_INSTRUCTION_NODE,
        NodeType.COMMENT_NODE,
        => {
            // Step 1: If the given value is null, act as if it was the empty string.
            try interfaces.CharacterData.set_data(instance, value orelse runtime.DOMString.initEmpty());
        },
        // For Attr, set an existing attribute value; Attr keeps its value in its own state.
        // Attr: "set an existing attribute value" with this and the given
        // value (null becomes the empty string) - through the Attr impl, which
        // changes the attribute in its element's list when it has one.
        NodeType.ATTRIBUTE_NODE => {
            try interfaces.Attr.set_value(instance, value orelse runtime.DOMString.initEmpty());
        },
        // For Element, Document, etc: do nothing
        else => {},
    }
}

/// Setter for textContent
/// https://dom.spec.whatwg.org/#dom-node-textcontent
pub fn set_textContent(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    switch (internal.base.node_type) {
        NodeType.DOCUMENT_NODE, NodeType.DOCUMENT_TYPE_NODE => {
            // Do nothing
        },
        NodeType.TEXT_NODE,
        NodeType.CDATA_SECTION_NODE,
        NodeType.PROCESSING_INSTRUCTION_NODE,
        NodeType.COMMENT_NODE,
        => {
            // DOM 4.4: "Replace data with node this, offset 0, count this's
            // length, and data the given value" (null acts as "").
            try interfaces.CharacterData.set_data(instance, value orelse runtime.DOMString.initEmpty());
        },
        // Attr: "set an existing attribute value", as for nodeValue.
        NodeType.ATTRIBUTE_NODE => {
            try interfaces.Attr.set_value(instance, value orelse runtime.DOMString.initEmpty());
        },
        NodeType.ELEMENT_NODE, NodeType.DOCUMENT_FRAGMENT_NODE => {
            // DOM "string replace all" with the given value within this.
            const node_base = &internal.base;

            // Step 1: "Let node be null."
            // Step 2: "If string is not the empty string, then set node to a
            // new Text node whose data is string and node document is
            // parent's node document."
            const slice = if (value) |v| v.asSlice() else "";
            // Where the Text it has cannot be told from the new one: that one, with the new data.
            if (slice.len > 0 and try dom_module.mutation.replaceOnlyText(node_base, slice)) return;
            const text_base: ?*NodeBase = if (slice.len > 0) try newText(instance, slice) else null;

            // Step 3: "Replace all with node within parent." One tree
            // mutation record for the whole change: removing the children one
            // by one queued a record per child and another for the text.
            try dom_module.mutation.replaceAll(text_base, node_base);
        },
        else => {},
    }
}

// =============================================================================
// Operations
// =============================================================================

/// Operation: hasChildNodes
/// https://dom.spec.whatwg.org/#dom-node-haschildnodes
pub fn call_hasChildNodes(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    return direct_hasChildNodes(&internal.base);
}

/// Operation: getRootNode
/// https://dom.spec.whatwg.org/#dom-node-getrootnode
pub fn call_getRootNode(instance: *runtime.Instance, options: webidl.Opt(dictionaries.GetRootNodeOptions)) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Walk up the tree to find the root using NodeBase
    const current_base = direct_getRootNode(&internal.base, .omitted).?;

    // Convert root NodeBase back to Instance
    const root_opaque = instance_bridge.getInstance(@constCast(current_base)) orelse return instance;
    var root: *runtime.Instance = @ptrCast(@alignCast(root_opaque));
    // DOM: the shadow-including root is a shadow root's host's
    // shadow-including root, otherwise the ordinary root. Slot assignment
    // does not change either ancestry relation.
    if (options.was_passed and (options.value.composed orelse false)) {
        while (root.stateAs(interfaces.ShadowRoot.State) != null) {
            const host = try interfaces.ShadowRoot.get_host(root);
            root = try call_getRootNode(host, .notPassed());
        }
    }
    return root;
}

/// `getRootNode()`, a direct member: the root, with no `composed` asked for.
pub fn direct_getRootNode(node: *const NodeBase, _: dom_module.Omitted) ?*const NodeBase {
    var root = node;
    while (root.parent_node) |parent| root = parent;
    return root;
}

/// Operation: contains
/// https://dom.spec.whatwg.org/#dom-node-contains
/// Returns true if other is an inclusive descendant of this node
pub fn call_contains(instance: *runtime.Instance, other: ?*runtime.Instance) anyerror!bool {
    // A node contains itself
    if (instance == other) return true;

    const other_instance = other orelse return false;

    // Get NodeBase for both nodes
    const internal = getInternal(instance) orelse return false;
    const self_base = &internal.base;

    const other_internal = getInternal(other_instance) orelse return false;
    return direct_contains(self_base, &other_internal.base);
}

/// Operation: compareDocumentPosition
/// https://dom.spec.whatwg.org/#dom-node-comparedocumentposition
pub fn call_compareDocumentPosition(instance: *runtime.Instance, other: *runtime.Instance) anyerror!u16 {
    const node = &(getInternal(instance) orelse return DocumentPosition.DISCONNECTED).base;
    const other_node = &(getInternal(other) orelse return DocumentPosition.DISCONNECTED).base;
    return direct_compareDocumentPosition(node, other_node) catch comparePositionOfAttribute(instance, other);
}

/// `compareDocumentPosition(other)`, a direct member (codegen direct_members.zig): what a library asks for each pair of nodes that it puts
/// in the order of the page. No node, which throws, is the generic callback's; and so is an attribute, whose element its impl knows.
pub fn direct_compareDocumentPosition(node: *const NodeBase, given: ?*const NodeBase) error{AskGeneric}!u16 {
    const other = given orelse return error.AskGeneric;
    // Step 1: "If this is other, then return zero."
    if (node == other) return 0;
    // Steps 2-5 are an attribute's.
    if (node.node_type == NodeType.ATTRIBUTE_NODE or other.node_type == NodeType.ATTRIBUTE_NODE) return error.AskGeneric;
    return positionOf(node, other) orelse disconnected(node.instance(), other.instance());
}

/// Steps 7 to 10, of two nodes: "If node1 is an ancestor of node2 ..., return the result of adding DOCUMENT_POSITION_CONTAINS to
/// DOCUMENT_POSITION_PRECEDING", and so on. Null for step 6's, which are in two trees.
fn positionOf(node: *const NodeBase, other: *const NodeBase) ?u16 {
    const points = dom_module.boundary_points;
    return switch (points.sideInTree(points.Links, node, other) orelse return null) {
        .above => DocumentPosition.CONTAINS | DocumentPosition.PRECEDING,
        .below => DocumentPosition.CONTAINED_BY | DocumentPosition.FOLLOWING,
        .before => DocumentPosition.PRECEDING,
        .after => DocumentPosition.FOLLOWING,
    };
}

/// Step 6: two nodes of two trees, or an attribute with no element. "Whether to return DOCUMENT_POSITION_PRECEDING or
/// DOCUMENT_POSITION_FOLLOWING is typically implemented via pointer comparison": the two nodes' own addresses.
fn disconnected(instance: *const runtime.Instance, other: *const runtime.Instance) u16 {
    const order = if (@intFromPtr(instance) < @intFromPtr(other)) DocumentPosition.FOLLOWING else DocumentPosition.PRECEDING;
    return DocumentPosition.DISCONNECTED | DocumentPosition.IMPLEMENTATION_SPECIFIC | order;
}

/// The steps where one of the two nodes, or both, are attributes: they are where their element is.
fn comparePositionOfAttribute(instance: *runtime.Instance, other: *runtime.Instance) anyerror!u16 {
    // Steps 2-5: Attributes participate at their owner element's position.
    var node1: ?*runtime.Instance = other;
    var node2: ?*runtime.Instance = instance;
    const attr1 = try interfaces.Node.get_nodeType(other) == NodeType.ATTRIBUTE_NODE;
    const attr2 = try interfaces.Node.get_nodeType(instance) == NodeType.ATTRIBUTE_NODE;
    if (attr1) node1 = try interfaces.Attr.get_ownerElement(other);
    if (attr2) {
        node2 = try interfaces.Attr.get_ownerElement(instance);
        if (attr1 and node1 != null and node1 == node2) {
            // Step 5.2: Iterate the actual attribute list. Both input Attr
            // nodes already exist; reading their order must not create a
            // NamedNodeMap or materialize the list's other Attr nodes.
            // An element has only one attribute per (namespace, local name),
            // so equality within this list is identity of the cached Attr.
            const owner = node1.?;
            for (0..dom_module.element_attributes.count(owner)) |i| {
                const attr = dom_module.element_attributes.existingNodeAt(owner, i) orelse continue;
                if (attr == other) return DocumentPosition.IMPLEMENTATION_SPECIFIC | DocumentPosition.PRECEDING;
                if (attr == instance) return DocumentPosition.IMPLEMENTATION_SPECIFIC | DocumentPosition.FOLLOWING;
            }
        }
    }
    const a = node1 orelse return disconnected(instance, other);
    const b = node2 orelse return disconnected(instance, other);

    // Steps 7-8: Attributes follow their owner and precede its children, but
    // an attribute does not contain its owner's descendants.
    if (a == b) return if (attr2) DocumentPosition.CONTAINS | DocumentPosition.PRECEDING else DocumentPosition.CONTAINED_BY | DocumentPosition.FOLLOWING;
    const position = positionOf(&(getInternal(b) orelse return disconnected(instance, other)).base, &(getInternal(a) orelse return disconnected(instance, other)).base) orelse return disconnected(instance, other);
    const contains = if (attr1) DocumentPosition.CONTAINS else 0;
    const contained_by = if (attr2) DocumentPosition.CONTAINED_BY else 0;
    return position & ~@as(u16, contains | contained_by);
}

/// Operation: isSameNode
/// https://dom.spec.whatwg.org/#dom-node-issamenode
/// Returns true if other is the same node (reference equality)
pub fn call_isSameNode(instance: *runtime.Instance, otherNode: ?*runtime.Instance) anyerror!bool {
    return instance == otherNode;
}

/// Operation: isEqualNode
/// https://dom.spec.whatwg.org/#dom-node-isequalnode
/// Returns true if nodes are equal (same type, attributes, children)
pub fn call_isEqualNode(instance: *runtime.Instance, otherNode: ?*runtime.Instance) anyerror!bool {
    const node = &(getInternal(instance) orelse return false).base;
    const other = &(getInternal(otherNode orelse return false) orelse return false).base;
    return equalTrees(node, other, anyerror, equalOwnData);
}

/// `isEqualNode`, a direct member (codegen direct_members.zig): what a library that patches a page asks of every element it comes to
/// (morphdom, Phoenix LiveView). A doctype's, an attribute's and a processing instruction's own data are their impls'.
pub fn direct_isEqualNode(node: *const NodeBase, other: ?*const NodeBase) error{AskGeneric}!bool {
    return equalTrees(node, other orelse return false, error{AskGeneric}, equalNodeData);
}

/// DOM 4.4 "A node A equals a node B": A's and B's own data are equal (`same`), they have the same number of children, and each child of A
/// equals the child of B at the same index. That definition recurses once per tree level, and so did this (lane crash1 b2: a 30,000-deep
/// tree overflowed the stack); both trees are walked here in one lockstep pre-order over their links instead - no recursion, no allocation
/// - comparing each pair as it is reached, so the answer and the order of the comparisons are the recursion's.
fn equalTrees(self_root: *const NodeBase, other_root: *const NodeBase, comptime Failure: type, comptime same: fn (*const NodeBase, *const NodeBase) Failure!bool) Failure!bool {
    if (!try same(self_root, other_root)) return false;
    var a = self_root;
    var b = other_root;
    while (true) {
        if (a.firstChild()) |a_child| {
            // Both have children: compare the first ones next.
            a = a_child;
            b = b.firstChild() orelse return false;
        } else {
            if (b.firstChild() != null) return false;
            // A leaf pair: on to the next sibling pair, climbing while both
            // lists end at once - the same shape so far, so `b` climbs back
            // to its root as `a` does.
            while (true) {
                if (a == self_root) return true;
                if (a.next_sibling) |a_next| {
                    a = a_next;
                    b = b.next_sibling orelse return false;
                    break;
                }
                if (b.next_sibling != null) return false;
                a = a.parent_node orelse return false;
                b = b.parent_node orelse return false;
            }
        }
        if (!try same(a, b)) return false;
    }
}

/// DOM 4.4 "equals" of two nodes themselves, without their children: their interface, and what it lists of their own.
fn equalOwnData(a: *const NodeBase, b: *const NodeBase) anyerror!bool {
    return equalNodeData(a, b) catch equalImplData(a.instance(), b.instance(), a.node_type);
}

/// `equalOwnData` where the nodes have the data: an element's names and attributes, and a text's.
fn equalNodeData(a: *const NodeBase, b: *const NodeBase) error{AskGeneric}!bool {
    if (a.node_type != b.node_type) return false;
    return switch (a.node_type) {
        NodeType.ELEMENT_NODE => dom_module.element_data.ofElement(a).equals(dom_module.element_data.ofElement(b)),
        NodeType.TEXT_NODE, NodeType.CDATA_SECTION_NODE, NodeType.COMMENT_NODE => std.mem.eql(u8, dom_module.character_data.Data.ofLeaf(a).getData(), dom_module.character_data.Data.ofLeaf(b).getData()),
        NodeType.DOCUMENT_TYPE_NODE, NodeType.ATTRIBUTE_NODE, NodeType.PROCESSING_INSTRUCTION_NODE => error.AskGeneric,
        // A document and a fragment have nothing of their own to compare.
        else => true,
    };
}

/// `equalOwnData` of two nodes of the one type `node_type` whose impl has the data.
fn equalImplData(instance: *runtime.Instance, other_node: *runtime.Instance, node_type: u16) !bool {
    switch (node_type) {
        NodeType.DOCUMENT_TYPE_NODE => return try equalStringMember(interfaces.DocumentType.get_name, instance, other_node) and
            try equalStringMember(interfaces.DocumentType.get_publicId, instance, other_node) and
            try equalStringMember(interfaces.DocumentType.get_systemId, instance, other_node),
        NodeType.ATTRIBUTE_NODE => {
            var a = try interfaces.Attr.get_namespaceURI(instance);
            defer if (a) |*value| value.deinit(instance.ctx.allocator);
            var b = try interfaces.Attr.get_namespaceURI(other_node);
            defer if (b) |*value| value.deinit(other_node.ctx.allocator);
            if (!equalOptionalBytes(if (a) |value| value.asSlice() else null, if (b) |value| value.asSlice() else null)) return false;
            return try equalStringMember(interfaces.Attr.get_localName, instance, other_node) and
                try equalStringMember(interfaces.Attr.get_value, instance, other_node);
        },
        NodeType.PROCESSING_INSTRUCTION_NODE => return try equalStringMember(interfaces.ProcessingInstruction.get_target, instance, other_node) and
            std.mem.eql(u8, dom_module.character_data.dataOf(instance) orelse "", dom_module.character_data.dataOf(other_node) orelse ""),
        else => invariant.fail(@src(), "a node has the data of any other type"),
    }
}

/// IDL getters transfer their strings to the caller, including native callers.
fn equalStringMember(comptime getter: anytype, a: *runtime.Instance, b: *runtime.Instance) !bool {
    var left = try getter(a);
    defer left.deinit(a.ctx.allocator);
    var right = try getter(b);
    defer right.deinit(b.ctx.allocator);
    return std.mem.eql(u8, left.asSlice(), right.asSlice());
}

/// Operation: cloneNode
/// https://dom.spec.whatwg.org/#dom-node-clonenode
/// Spec steps:
/// 1. If this is a shadow root, throw NotSupportedError
/// 2. Return clone of this with subtree set to deep
pub fn call_cloneNode(instance: *runtime.Instance, subtree: webidl.Opt(bool)) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Step 1: If this is a shadow root, throw NotSupportedError
    if (instance.stateAs(interfaces.ShadowRoot.State) != null) return error.NotSupportedError;

    // Step 2: "Return the result of cloning a node given this with subtree
    // set to subtree" - document defaulting to this's node document, which
    // for a document is itself.
    const deep = if (subtree.was_passed) subtree.value else false;
    const document = if (internal.base.node_type == NodeType.DOCUMENT_NODE) instance else internal.base.documentInstance();
    return dom_module.node_creation.clone(instance, document, deep, null);
}

/// `call_cloneNode` where nobody is told of a copy (codegen direct_members.zig; the binding's direct path). A shadow root and
/// a document are none of `clonePlain`'s.
pub fn direct_cloneNode(node: *const NodeBase, subtree: bool) error{AskGeneric}!*NodeBase {
    return clonePlain(node, null, subtree, null);
}

/// How many nodes the questions of `clonePlain` read: what the binding sets up around a larger clone is the smaller part of it.
const most_plain_copies = 64;
const Kinds = [most_plain_copies]*const dom_module.node_copy.InterfaceKind;

/// `cloneANode` with no parent, where nobody is told of any copy: each is made from its source (dom.node_copy), and no step is
/// for one - a custom element's, a cloning step, a copied attribute's change, the insertion of its kind. Such a clone runs no
/// script, enqueues no reaction and frees nothing. For any other, and with no memory, `error.AskGeneric`, with nothing made.
///
/// This function declares the list of the copies' kinds and nothing else: runtime safety is off for the declaration only, or
/// ReleaseSafe's 0xAA fill would write 512 bytes for every clone (the user's approval, 2026-11-06 18:04 UTC: "ok to turn off
/// ReleaseSafe's safety around the buffer"). clonePlainWith, which uses it, keeps every check, and reads the entries that
/// plainKinds wrote.
fn clonePlain(node: *const NodeBase, document: ?*runtime.Instance, subtree: bool, fallback_registry: ?*runtime.Instance) error{AskGeneric}!*NodeBase {
    @setRuntimeSafety(false);
    var kinds: Kinds = undefined;
    return clonePlainWith(node, document, subtree, fallback_registry, &kinds);
}

fn clonePlainWith(node: *const NodeBase, document: ?*runtime.Instance, subtree: bool, fallback_registry: ?*runtime.Instance, kinds: *Kinds) error{AskGeneric}!*NodeBase {
    const source = @constCast(node);
    const owner = document orelse (if (source.documentIsLive()) source.documentInstance() else null) orelse return error.AskGeneric;
    const last = dom_module.node_copy.Last.of(owner, source, fallback_registry) orelse return error.AskGeneric;
    const destination = &last.destination;
    const links = if (last.links) |*links| links else return error.AskGeneric;
    const copies = plainKinds(destination, source, subtree, kinds) orelse return error.AskGeneric;
    // The first copy, which the caller gets.
    const root = destination.make(kinds[0], source) orelse return error.AskGeneric;
    if (builtin.mode == .debug) checkPlainBirth(source, root, document, fallback_registry);
    dom_module.refcount.copyStandsAlone(root, destination.counts);
    if (copies == 1) {
        destination.settle();
        return root;
    }
    errdefer runtime.Instance.deinit(root.instance());
    // Before the root of a failed clone goes: its copies are counted, and their links told.
    defer {
        destination.settle();
        links.end(root);
    }
    // The others, in the order the kinds were written in.
    var from = source.firstChild() orelse return error.AskGeneric;
    var to = root;
    var made: usize = 1;
    copying: while (true) {
        const copy = destination.make(kinds[made], from) orelse return error.AskGeneric;
        if (builtin.mode == .debug) checkPlainBirth(from, copy, document, fallback_registry);
        made += 1;
        links.append(copy, to);
        if (from.firstChild()) |child| {
            from = child;
            to = copy;
            continue;
        }
        while (true) {
            if (from.next_sibling) |next| {
                from = next;
                break;
            }
            // Its parent has every child.
            links.childrenCopied(to, .{});
            from = from.parent_node orelse return error.AskGeneric;
            if (from == source) break :copying;
            to = to.parent_node orelse return error.AskGeneric;
        }
    }
    invariant.assert(made == copies, @src());
    if (builtin.mode == .debug) {
        invariant.assert(dom_module.node_copy.linksAgree(source, root), @src());
        if (dom_module.refcount.treeChecksOn()) dom_module.refcount.checkAround(root);
    }
    return root;
}

/// The kinds of `source` and, where `subtree`, of every node under it, in tree order, written to `kinds`: how many they are; null
/// where somebody is told of the copy of one, or there are more.
fn plainKinds(destination: *dom_module.node_copy.Destination, source: *NodeBase, subtree: bool, kinds: *Kinds) ?usize {
    var read: usize = 0;
    var at = source;
    while (true) {
        // Step 6 is a shadow host's. A node that is being released is no node to copy (`Clone.firstRegistered`).
        if (read == kinds.len or at.is_shadow_host or at.registeredInstance() == null) return null;
        const kind = destination.kindOf(at, false) orelse return null;
        if (@as(u8, @bitCast(kind.traits)) != 0 or Clone.mayHaveSteps(destination, kind, at)) return null;
        kinds[read] = kind;
        read += 1;
        if (!subtree) return read;
        at = at.firstChild() orelse after: {
            while (at != source) : (at = at.parent_node orelse return null) {
                if (at.next_sibling) |next| break :after next;
            }
            return read;
        };
    }
}

/// Debug: `Clone.checkBirth` for a copy of `clonePlain`'s.
fn checkPlainBirth(source: *NodeBase, copy: *NodeBase, document: ?*runtime.Instance, fallback_registry: ?*runtime.Instance) void {
    var clone: Clone = .{ .scope = .{ .direct = true }, .document = document, .fallback_registry = fallback_registry };
    clone.checkBirth(source, copy) catch |err| invariant.unexpected(err, @src());
}

/// DOM "clone a node", including fallbackRegistry and clonable shadow trees.
/// Spec: https://dom.spec.whatwg.org/#concept-node-clone
pub fn cloneANode(
    node: *runtime.Instance,
    document: ?*runtime.Instance,
    subtree: bool,
    parent: ?*runtime.Instance,
    fallback_registry: ?*runtime.Instance,
) !*runtime.Instance {
    const node_base = &(getInternal(node) orelse return error.InvalidStateError).base;
    const given: ?*NodeBase = if (parent) |p| (if (getInternal(p)) |internal| &internal.base else null) else null;
    var clone: Clone = .{
        .scope = .{
            .direct = dom_module.mutation.clonedChildrenAppendDirectly(given),
            // A document freed under its node (NodeBase.document_generation) is none.
            .destination = if (document orelse if (node_base.documentIsLive()) node_base.documentInstance() else null) |owner| .forClone(owner, node_base, fallback_registry) else null,
        },
        .document = document,
        .fallback_registry = fallback_registry,
    };
    return clone.run(node_base, subtree, parent);
}

/// What one "clone a node" works out once for all its copies ([ruling ins653-7]): nothing it
/// reads can change while it runs, since no script does (mutation.appendClonedChild).
const CloneScope = struct {
    /// Whether a copy is appended to the copy of its parent with mutation.appendClonedChild
    /// (mutation.clonedChildrenAppendDirectly).
    direct: bool,
    /// The document `global` was read for, and the effective global custom element registry of
    /// its registry: "clone a single node" step 2.1.2 for a copy whose registry is not scoped.
    global_for: ?*runtime.Instance = null,
    global: ?*runtime.Instance = null,
    /// The node document `own` was read for, and its effective global registry: the registry of
    /// each cloned element that names its document's (`registryOfElement`).
    own_for: ?*runtime.Instance = null,
    own: ?*runtime.Instance = null,
    /// The document the copies are made in, with what a copy made from its source takes of it, or
    /// null when none is (dom.node_copy).
    destination: ?dom_module.node_copy.Destination = null,

    fn globalRegistryOf(self: *CloneScope, document: *runtime.Instance) !?*runtime.Instance {
        if (self.global_for != document) {
            self.global = dom_module.custom_elements.effectiveGlobal(try interfaces.Document.get_customElementRegistry(document));
            self.global_for = document;
        }
        return self.global;
    }

    /// `element`'s custom element registry, from its own flags (dom.custom_elements.
    /// RegistryPlace): none, its node document's - read once per clone, since a tree has one node
    /// document - or its own association. What Element.customElementRegistry answers.
    fn registryOfElement(self: *CloneScope, element: *runtime.Instance, element_base: *const NodeBase) !?*runtime.Instance {
        switch (element_base.element.registry_place) {
            .none => return null,
            .node_document => {
                if (!element_base.documentIsLive()) return null;
                const document = element_base.documentInstance() orelse return null;
                if (self.own_for != document) {
                    self.own = dom_module.custom_elements.effectiveGlobal(interfaces.Document.get_customElementRegistry(document) catch return null);
                    self.own_for = document;
                }
                return self.own;
            },
            .rare => return interfaces.Element.get_customElementRegistry(element),
        }
    }
};

/// One "clone a node" with the copies it makes of its node's descendants: DOM's algorithm calls
/// itself for each child (step 5) and each clonable shadow root's child (step 6), which here is a
/// walk of the source with its copy beside it, in the same order - so a tree of any depth is
/// cloned in the same stack ([ruling ins653-35]). Blink's CloneChildNodesFrom, WebKit's
/// cloneChildNodesImpl and Gecko's CloneAndAdopt recurse, and their parsers' depth limit does not
/// bound what script builds.
///
/// The order script can tell, custom element upgrades enqueued as each copy is created, is the
/// recursion's: a node's copy, then its children's, then its shadow tree's, then its next
/// sibling's. A template's contents come before its children (`contentsOf`).
const Clone = struct {
    scope: CloneScope,
    /// "document" for the copies below the root: the root's own, or, when the root is a document,
    /// its copy (step 5's "document").
    document: ?*runtime.Instance,
    /// "fallbackRegistry", for the light tree; a shadow tree's is null.
    fallback_registry: ?*runtime.Instance,
    /// How the light tree's copies are linked when no document or tree scope holds the root's copy
    /// (dom.mutation.DetachedCopies); null - always so with no destination - with every step of
    /// "insert" that can act.
    detached: ?dom_module.mutation.DetachedCopies = null,
    /// How many shadow roots and template contents the walk went into and is in, one inside the other.
    within: usize = 0,
    /// How many of them are shadow roots.
    shadows: usize = 0,

    const Traits = dom_module.node_steps.CopyTraits;

    fn run(self: *Clone, node: *NodeBase, subtree: bool, parent: ?*runtime.Instance) !*runtime.Instance {
        // Steps 2-3 for node.
        const root_base = try self.copyOf(node, subtree);
        const root = root_base.instance();
        // Until step 4 hands the copy to its parent, nothing else holds it, or what is under it.
        var attached = false;
        errdefer if (!attached) runtime.Instance.deinit(root);
        // Step 4: "If parent is non-null, then append copy to parent": the caller's parent (a
        // template copy's contents, a selectedcontent's fragment), with the full append.
        if (parent) |p| {
            _ = try call_appendChild(p, root);
            attached = true;
        }
        if (!subtree and !node.is_shadow_host) return root;
        // Step 5's children of a document are made in its COPY: "clone a single node" step 5 sets
        // document to copy when node is a document, and Blink creates each child in the clone's own
        // document (ContainerNode::CloneChildNodesFrom).
        if (node.node_type == NodeType.DOCUMENT_NODE) {
            self.document = root;
            self.scope.destination = null;
        }
        if (self.scope.direct and self.scope.destination != null) if (self.document orelse node.documentInstance()) |owner| {
            self.detached = .ofNew(root_base, owner);
        };
        // Before the root of a failed clone goes.
        defer self.end(root_base);
        try self.descendants(node, root_base, subtree);
        if (builtin.mode == .debug) self.checkCopy(node, root_base, subtree);
        return root;
    }

    /// The walk is done, or failed, with `root` the copy it began at: the copies are counted, and their links told.
    fn end(self: *Clone, root: *NodeBase) void {
        if (self.scope.destination) |*destination| destination.settle();
        if (self.detached) |*detached| detached.end(root);
    }

    /// Steps 5 and 6 for `node` and for every copy they make, without recursion: step 5, "If
    /// subtree is true, then for each child of node's children, in tree order: clone a node given
    /// child with document set to document, subtree set to subtree, and parent set to copy", and
    /// after a node's children step 6, its clonable shadow tree, even for a shallow host clone.
    fn descendants(self: *Clone, node: *NodeBase, root: *NodeBase, subtree: bool) !void {
        // The node whose children the walk is at, its copy, and the child it copies next.
        var from = node;
        var to = root;
        var next: ?*NodeBase = if (subtree) firstRegistered(node.firstChild()) else null;
        // Its contents are before its children, its shadow tree is after them.
        var entered: ?Entered = if (subtree) try self.contentsOf(node, root) else null;
        if (entered == null and next == null) entered = (try self.shadowOf(node, root)) orelse return;
        if (entered) |fragment| {
            from = fragment.source;
            to = fragment.copy;
            next = fragment.first;
        }
        var traits: Traits = .{};
        var fast = self.fastPath(to, &traits);
        while (true) {
            // The children from `next` on, each with its own first: down as long as there are any.
            while (next) |child| {
                const copy = try self.childOf(fast, child, to, traits) orelse with_steps: {
                    const made = try self.childWithSteps(child, to);
                    if (try self.contentsOf(child, made)) |contents| {
                        from = contents.source;
                        to = contents.copy;
                        next = contents.first;
                        fast = self.fastPath(to, &traits);
                        continue;
                    }
                    break :with_steps made;
                };
                if (firstRegistered(child.firstChild())) |first| {
                    from = child;
                    to = copy;
                    next = first;
                    if (fast != null) traits = dom_module.mutation.DetachedCopies.traitsOf(copy);
                    continue;
                }
                if (child.is_shadow_host) if (try self.shadowOf(child, copy)) |shadow| {
                    from = shadow.source;
                    to = shadow.copy;
                    next = shadow.first;
                    fast = self.fastPath(to, &traits);
                    continue;
                };
                next = firstRegistered(child.next_sibling);
            }
            // `from` has all its children: its shadow tree, then its next sibling, then its parent.
            while (next == null) {
                if (fast) |path| path.detached.childrenCopied(to, traits);
                if (from.is_shadow_host) if (try self.shadowOf(from, to)) |shadow| {
                    from = shadow.source;
                    to = shadow.copy;
                    next = shadow.first;
                    fast = self.fastPath(to, &traits);
                    break;
                };
                if (self.within != 0 and from.node_type == NodeType.DOCUMENT_FRAGMENT_NODE) {
                    if (builtin.mode == .debug) checkHolds(to);
                    const contents = from.instance().stateAs(interfaces.ShadowRoot.State) == null;
                    from = hostOf(from) orelse return error.InvalidStateError;
                    to = hostOf(to) orelse return error.InvalidStateError;
                    self.within -= 1;
                    if (contents) {
                        // A template's: its children are after them.
                        if (firstRegistered(from.firstChild())) |first| {
                            next = first;
                            fast = self.fastPath(to, &traits);
                            break;
                        }
                    } else {
                        // A shadow root: step 6 was the last of its host's.
                        self.shadows -= 1;
                    }
                }
                if (builtin.mode == .debug) checkHolds(to);
                if (from == node) return;
                next = firstRegistered(from.next_sibling);
                from = from.parent_node orelse return error.InvalidStateError;
                to = to.parent_node orelse return error.InvalidStateError;
                fast = self.fastPath(to, &traits);
            }
        }
    }

    /// The host of a shadow root, or of a template's contents.
    fn hostOf(fragment: *NodeBase) ?*NodeBase {
        return dom_module.node_base.ofLiveNode(dom_module.template_contents.host(fragment.instance()) orelse return null);
    }

    /// `node`, or the first of its later siblings, that has an Instance: a node being released has
    /// none, and is no node to copy.
    inline fn firstRegistered(node: ?*NodeBase) ?*NodeBase {
        var at = node;
        while (at) |current| : (at = current.next_sibling) {
            if (current.registeredInstance() != null) return current;
        }
        return null;
    }

    /// The light tree's copies when they are made from their sources and linked by the clone's own
    /// append: what both read.
    const Fast = struct {
        destination: *dom_module.node_copy.Destination,
        detached: *dom_module.mutation.DetachedCopies,
    };

    /// `Fast` for the children of the copy `parent`, whose traits are written to `traits`; null in
    /// a shadow tree, or where not both hold.
    inline fn fastPath(self: *Clone, parent: *const NodeBase, traits: *Traits) ?Fast {
        if (self.shadows != 0) return null;
        const destination = if (self.scope.destination) |*destination| destination else return null;
        const detached = if (self.detached) |*detached| detached else return null;
        traits.* = dom_module.mutation.DetachedCopies.traitsOf(parent);
        return .{ .destination = destination, .detached = detached };
    }

    /// Steps 2-4 for `child`, whose parent's copy is `parent` with `traits`, where its copy is made from it; null for
    /// `childWithSteps`.
    inline fn childOf(self: *Clone, fast: ?Fast, child: *NodeBase, parent: *NodeBase, traits: Traits) !?*NodeBase {
        if (fast) |path| if (path.destination.kindOf(child, false)) |kind| {
            const copy = kind.make.?(path.destination, child) orelse return path.destination.failure;
            if (builtin.mode == .debug) try self.checkBirth(child, copy);
            if (self.hasSteps(path.destination, kind, child)) try self.copiedSteps(path.destination, kind, child, copy, true);
            if (dom_module.mutation.DetachedCopies.appendsPlain(kind.traits, traits)) {
                path.detached.append(copy, parent);
            } else {
                path.destination.settle();
                errdefer runtime.Instance.deinit(copy.instance());
                try domError(path.detached.appendWithSteps(copy, parent));
            }
            return copy;
        };
        return null;
    }

    /// Steps 2-4 for any other child: a copy that "create an element" makes, or one appended with
    /// "insert".
    noinline fn childWithSteps(self: *Clone, child: *NodeBase, parent: *NodeBase) !*NodeBase {
        const copy = try self.copyOf(child, true);
        errdefer runtime.Instance.deinit(copy.instance());
        if (self.shadows == 0 and self.detached != null) {
            try domError(self.detached.?.appendWithSteps(copy, parent));
        } else if (self.scope.direct) {
            try domError(dom_module.mutation.appendClonedChild(copy, parent));
        } else {
            _ = try call_appendChild(parent.instance(), copy.instance());
        }
        return copy;
    }

    fn domError(result: anytype) !void {
        return result catch |err| switch (err) {
            error.HierarchyRequestError => error.HierarchyRequestError,
            error.NotFoundError => error.NotFoundError,
            error.OutOfMemory => error.OutOfMemory,
            else => error.InvalidStateError,
        };
    }

    /// Step 2: "Let copy be the result of cloning a single node given node, document, and
    /// fallbackRegistry." And step 3: "Run any cloning steps defined for node in other applicable
    /// specifications and pass node, copy, and subtree as parameters" - a script's copy inherits
    /// "already started" here, so a clone of a script that has run does not run again when it is
    /// inserted. The copy is a root, which the caller may link.
    fn copyOf(self: *Clone, node: *NodeBase, subtree: bool) !*NodeBase {
        const fallback = if (self.shadows == 0) self.fallback_registry else null;
        if (self.scope.destination) |*destination| {
            if (destination.kindOf(node, self.shadows != 0)) |kind| {
                const copy = kind.make.?(destination, node) orelse return destination.failure;
                destination.settle();
                dom_module.refcount.copyStandsAlone(copy, destination.counts);
                if (builtin.mode == .debug) try self.checkBirth(node, copy);
                if (self.hasSteps(destination, kind, node)) try self.copiedSteps(destination, kind, node, copy, subtree);
                return copy;
            }
            destination.settle();
        }
        const source = node.instance();
        const copy = try cloneSingleNode(&self.scope, source, node, self.document, fallback);
        errdefer runtime.Instance.deinit(copy);
        try dom_module.node_steps.runCloning(source, copy, subtree);
        return dom_module.node_base.ofLiveNode(copy) orelse error.InvalidStateError;
    }

    /// Whether the copy of `source`, made from it, has steps of step 2 or 3 to run
    /// (`copiedSteps`): attributes whose change can act on it, or cloning steps. Its kind declares
    /// none of those (node_copy.Interfaces); what every element shares is the step of a nonce, which
    /// its rare data has a field for (node_steps.runCloning): what else script made it keep there -
    /// its classList, its childNodes, its listeners - is no copy's.
    inline fn hasSteps(self: *Clone, destination: *dom_module.node_copy.Destination, kind: *const dom_module.node_copy.InterfaceKind, source: *const NodeBase) bool {
        _ = self;
        return dom_module.node_steps.auditingNow() or mayHaveSteps(destination, kind, source);
    }

    /// `hasSteps`, but for the audit, which runs them for every copy.
    inline fn mayHaveSteps(destination: *dom_module.node_copy.Destination, kind: *const dom_module.node_copy.InterfaceKind, source: *const NodeBase) bool {
        if (dom_module.node_rare_data.has(source.rare, .nonce) or destination.plain_cloning_steps) return true;
        return source.node_type == NodeType.ELEMENT_NODE and (kind.traits.attribute_changed or destination.attributesAct(source));
    }

    /// The steps `hasSteps` names; the copy goes when one fails.
    noinline fn copiedSteps(self: *Clone, destination: *dom_module.node_copy.Destination, kind: *const dom_module.node_copy.InterfaceKind, source: *NodeBase, copy: *NodeBase, subtree: bool) !void {
        _ = self;
        destination.settle();
        errdefer runtime.Instance.deinit(copy.instance());
        if (source.node_type == NodeType.ELEMENT_NODE and (kind.traits.attribute_changed or destination.attributesAct(source)))
            dom_module.node_creation.runCopiedAttributeSteps(copy.instance(), &destination.copies);
        try dom_module.node_steps.runCloning(source.instance(), copy.instance(), subtree);
    }

    /// A shadow root or template contents the walk goes into, its copy, and its first child.
    const Entered = struct { source: *NodeBase, copy: *NodeBase, first: *NodeBase };

    /// Step 3 for `node`, whose subtree is copied, where it is a template and `copy` is its copy, which holds nothing yet: "For
    /// each child of node's template contents's children, in tree order: clone a node given child with document set to copy's
    /// template contents's node document, subtree set to true, and parent set to copy's template contents." The contents, where
    /// the walk goes into them; null for any other node, for a template with none, and where a walk of their own copied them.
    ///
    /// The walk's copies have one node document and one fallback registry, which is null for these. So a template outside
    /// another's contents gets a walk for its own; and a template inside them is that walk's, because the template contents owner
    /// document of a document that is one is itself. However deep they are in one another, they nest no calls (GitHub #836).
    ///
    /// `copy` has its parent by now, where step 3 comes before step 4: nobody has seen either, and a template has no insertion steps.
    fn contentsOf(self: *Clone, node: *NodeBase, copy: *NodeBase) !?Entered {
        const contents = (try dom_module.node_steps.contentsToClone(node, copy)) orelse return null;
        const first = firstRegistered(contents.source.firstChild()) orelse return null;
        const document = contents.copy.documentInstance() orelse return error.InvalidStateError;
        if (document != self.document or self.fallback_registry != null) {
            try cloneContents(contents, document);
            return null;
        }
        self.within += 1;
        return .{ .source = contents.source, .copy = contents.copy, .first = first };
    }

    /// The copies of what `contents` holds, in `document`: a walk of their own.
    noinline fn cloneContents(contents: dom_module.node_steps.Contents, document: *runtime.Instance) anyerror!void {
        var clone: Clone = .{
            .scope = .{ .direct = true, .destination = .forClone(document, contents.source, null) },
            .document = document,
            .fallback_registry = null,
        };
        if (clone.scope.destination != null) clone.detached = .ofNew(contents.copy, document);
        defer clone.end(contents.copy);
        try clone.descendants(contents.source, contents.copy, true);
        if (builtin.mode == .debug) clone.checkCopy(contents.source, contents.copy, true);
    }

    /// Step 6: "If node is a shadow host whose shadow root's clonable is true": attach a shadow root
    /// to `copy` as `host`'s is. Its children are the walk's, which is one shadow root deeper; null
    /// when it has none.
    fn shadowOf(self: *Clone, host: *NodeBase, copy: *NodeBase) !?Entered {
        if (!host.is_shadow_host) return null;
        if (self.scope.destination) |*destination| destination.settle();
        const shadow = dom_module.custom_elements.shadowRootOf(host.instance()) orelse return null;
        if (!try interfaces.ShadowRoot.get_clonable(shadow)) return null;
        var registry = try interfaces.ShadowRoot.get_customElementRegistry(shadow);
        if (registry) |value| if (!dom_module.custom_elements.isScoped(value)) {
            const target = self.document orelse host.documentInstance() orelse return error.InvalidStateError;
            registry = try self.scope.globalRegistryOf(target);
        };
        const shadow_copy = try dom_module.custom_elements.attachShadow(copy.instance(), .{
            .mode = try interfaces.ShadowRoot.get_mode(shadow),
            .delegatesFocus = try interfaces.ShadowRoot.get_delegatesFocus(shadow),
            .serializable = try interfaces.ShadowRoot.get_serializable(shadow),
            .slotAssignment = try interfaces.ShadowRoot.get_slotAssignment(shadow),
            .clonable = true,
        }, registry);
        dom_module.custom_elements.cloneShadowFlags(shadow, shadow_copy);
        const source = dom_module.node_base.ofLiveNode(shadow) orelse return error.InvalidStateError;
        const first = firstRegistered(source.firstChild()) orelse return null;
        self.within += 1;
        self.shadows += 1;
        return .{ .source = source, .copy = dom_module.node_base.ofLiveNode(shadow_copy) orelse return error.InvalidStateError, .first = first };
    }

    /// Debug: `copy`, made from `source`, has the node document and the registry that "clone a single
    /// node" gives it, steps 2.1 to 2.3 with the registries themselves.
    fn checkBirth(self: *Clone, source: *NodeBase, copy: *NodeBase) !void {
        const owner = self.document orelse source.documentInstance() orelse return error.InvalidStateError;
        invariant.assert(copy.documentInstance() == owner and copy.documentIsLive(), @src());
        if (source.node_type != NodeType.ELEMENT_NODE) return;
        var registry = (try self.scope.registryOfElement(source.instance(), source)) orelse if (self.shadows == 0) self.fallback_registry else null;
        if (registry) |value| if (!dom_module.custom_elements.isScoped(value)) {
            registry = try self.scope.globalRegistryOf(owner);
        };
        invariant.assert(try interfaces.Element.get_customElementRegistry(copy.instance()) == registry, @src());
        // Step 2.4 creates it: no definition is for it.
        const names = dom_module.node_creation.elementNames(source.instance()) orelse return error.InvalidStateError;
        invariant.assert(dom_module.custom_elements.lookup(registry, names.namespace, names.local_name, null) == null, @src());
    }

    /// Debug: the links of the whole copy, read back once, against the source's - only where no step ran that could have
    /// given the copy another child (dom.node_copy.linksAgree). And the holds of what it is under.
    fn checkCopy(self: *const Clone, node: *NodeBase, root: *NodeBase, subtree: bool) void {
        const detached = self.detached orelse return;
        if (subtree and !detached.steps_ran) invariant.assert(dom_module.node_copy.linksAgree(node, root), @src());
        if (dom_module.refcount.treeChecksOn()) dom_module.refcount.checkAround(root);
    }

    /// Debug: the holds of `copy`, which has everything under it - what "insert" checks of each node above the inserted one,
    /// after each append, where a copy that is deep would be read from its bottom to its top once for each level.
    fn checkHolds(copy: *NodeBase) void {
        if (dom_module.refcount.treeChecksOn()) _ = dom_module.refcount.checkAlone(copy);
    }
};

/// Clone a single node without children
/// Creates a new node with the same type and properties
fn cloneSingleNode(scope: *CloneScope, node: *runtime.Instance, node_base: *NodeBase, document: ?*runtime.Instance, fallback_registry: ?*runtime.Instance) !*runtime.Instance {

    // The node's Browser's allocator (runtime.allocatorOf): the one it was
    // made with.
    const allocator = runtime.allocatorOf(node);

    // DOM 4.4 "clone a node" step 2: copy must implement the same interfaces as
    // node. A CharacterData copy built as a bare Node has no CharacterData
    // state, so every later data access on it fails with InvalidStateError and
    // its data is silently lost. Build those through their own interfaces, which
    // also keeps them off `Registry.createIn` (see AGENTS.md: createIn hands out
    // a block the arena will reissue).
    switch (node_base.node_type) {
        NodeType.TEXT_NODE,
        NodeType.CDATA_SECTION_NODE,
        NodeType.COMMENT_NODE,
        NodeType.PROCESSING_INSTRUCTION_NODE,
        => {
            // Clone a single node step 4 / create a node step 2: the copy is
            // created in the destination node document's relevant realm.
            const copy_ctx = if (document orelse node_base.documentInstance()) |owner| owner.ctx else node.ctx;
            // Borrowed from the node (character_data.dataOf), which nothing
            // changes before the copy has its own: the copy's creation copies it.
            const data = leafDataOf(node_base) orelse return error.InvalidStateError;

            const copy = switch (node_base.node_type) {
                NodeType.TEXT_NODE => try interfaces.Text.initWith(
                    copy_ctx.allocator,
                    copy_ctx,
                    .{ .data = data },
                ),
                NodeType.COMMENT_NODE => try interfaces.Comment.initWith(
                    copy_ctx.allocator,
                    copy_ctx,
                    .{ .data = data },
                ),
                NodeType.CDATA_SECTION_NODE => blk: {
                    const cdata = try interfaces.CDATASection.init(copy_ctx.allocator, copy_ctx);
                    errdefer runtime.Instance.deinit(cdata);
                    try interfaces.CharacterData.set_data(cdata, runtime.DOMString.initInterned(data));
                    break :blk cdata;
                },
                // Clone-a-single-node step 5 copies target/data without the
                // factory's validation: later data mutations can contain ?>.
                else => blk: {
                    // These getters CLONE and hand ownership to the caller (the
                    // interface layer frees them when script is the caller), so
                    // calling one from Zig means freeing it here.
                    var target = try interfaces.ProcessingInstruction.get_target(node);
                    defer target.deinit(node.ctx.allocator);
                    break :blk try interfaces.ProcessingInstruction.initWith(copy_ctx.allocator, copy_ctx, .{
                        .target = target.asSlice(),
                        .data = data,
                    });
                },
            };
            errdefer runtime.Instance.deinit(copy);

            if (document orelse node_base.documentInstance()) |owner_doc| {
                try setOwnerDocument(copy, owner_doc);
            }
            return copy;
        },
        // DOM 4.4 "clone a node" step 2: "let copy be the result of creating an
        // element, given document, node's local name, node's namespace, node's
        // namespace prefix, and is value" - then step 3 copies the attributes.
        // A bare Node copy has no Element state, so every later attribute or
        // name access on the clone fails with InvalidStateError.
        NodeType.ELEMENT_NODE => {
            const owner = document orelse node_base.documentInstance() orelse
                return error.InvalidStateError;
            // The element's names, BORROWED from its name record (lane nd2
            // N2, dom.element_name: valid while `node` lives), read in one
            // call - the IDL getters made a DOMString of each.
            const names = dom_module.node_creation.elementNames(node) orelse return error.InvalidStateError;

            // Clone-single-node steps 1.1–1.2: use the internal is value,
            // independently of any is attribute, and enqueue an asynchronous
            // upgrade. Attributes and descendants are copied before it runs.
            // An "uncustomized" element has no is value: create an element
            // step 6 makes one with an is value "undefined".
            const custom = if (node_base.element.customElementState() == .uncustomized) null else dom_module.custom_elements.get(node);
            var registry = (try scope.registryOfElement(node, node_base)) orelse fallback_registry;
            // Step 2.1.2: a registry that is not scoped becomes the
            // document's effective global one - read once per clone and
            // document (CloneScope).
            if (registry) |value| if (!dom_module.custom_elements.isScoped(value)) {
                registry = try scope.globalRegistryOf(owner);
            };
            // Step 1.1 copies the namespace prefix, which is null when absent;
            // an empty one is the same absence (the old createElementNS
            // caller's empty-to-null normalization).
            const prefix = if (names.prefix) |value| (if (value.len != 0) value else null) else null;
            const copy = try dom_module.custom_elements.create(.{
                .document = owner,
                .local_name = names.local_name,
                .namespace = names.namespace,
                .prefix = prefix,
                .is_value = if (custom) |value| value.is_value else null,
                .registry = .{ .explicit = registry },
            });
            errdefer runtime.Instance.deinit(copy);

            // Step 3: "For each attribute of node's attribute list: let
            // copyAttribute be the result of cloning a single node given
            // attribute, document, and null; append copyAttribute to copy."
            // Copied exactly through the list's own hook: going through
            // setAttributeNS would validate and reject names the list
            // legitimately holds, and `attributes` makes an Attr node each.
            // The copy SHARES node's list until either writes it (lane nd2
            // batch 4; Blink Element::CloneAttributesFrom, WebKit Element::
            // cloneAttributesFromElement); each attribute's change steps run
            // as a copied attribute's (the style attribute skips its CSP
            // check, as all three browsers do: Element).
            try dom_module.element_attributes.cloneFrom(copy, node);

            // "Create an element" made the copy in `owner`: setting its node
            // document again would only rewrite the same word (after reading
            // the document's counts for a move that does not happen).
            const copy_base = dom_module.node_base.ofLiveNode(copy) orelse return error.InvalidStateError;
            if (copy_base.documentInstance() != owner or !copy_base.documentIsLive()) try setOwnerDocument(copy, owner);
            return copy;
        },
        // DOM §4.4 "clone a single node" step 3: "let copy be a node that
        // implements the same interfaces as node". Each type below used to fall
        // through to `Instance.init(allocator, State, node.vtable, ...)` - Node's
        // State under the subtype's vtable. `onObjectFreed` later freed that block
        // at the vtable's LARGER state_size, so an undersized block landed on the
        // arena's 1024-byte free list; the next Document.InternalState was carved
        // from it and overlapped its live neighbours. That was the SEGV at 0x0 in
        // Node.init under custom-elements/Document-createElement.html.
        NodeType.DOCUMENT_NODE => {
            // "Document: set copy's encoding, content type, URL, origin, type,
            // and mode to those of node." The copy is a real Document, with its
            // registry state, so createElement and friends work on it. The six
            // fields are Document internals with no interface delegate to set
            // them, so they keep Document.init's defaults - a stated deviation.
            // TODO(dom-clone): a codegen-generated `cloneInternalsFrom` delegate
            // is the boundary-clean way to copy them.
            // "Let copy be a node that implements the same interfaces as
            // node": an XMLDocument's copy is an XMLDocument.
            const copy = if (node.stateAs(interfaces.XMLDocument.State) != null)
                try interfaces.XMLDocument.init(allocator, node.ctx)
            else
                try interfaces.Document.init(allocator, node.ctx);
            errdefer runtime.Instance.deinit(copy);
            if (try interfaces.Document.get_customElementRegistry(node)) |registry| {
                if (dom_module.custom_elements.isScoped(registry)) try dom_module.custom_elements.setDocumentRegistry(copy, registry);
            }
            // A clone goes to script (cloneNode) or into nothing: its first
            // wrapper takes its born reference over (refcount7, 5i).
            return copy;
        },
        NodeType.DOCUMENT_TYPE_NODE => {
            // "DocumentType: set copy's name, public ID, and system ID to those
            // of node." Built by the owner's DOMImplementation, which is the one
            // factory the interfaces expose for a doctype.
            const owner = document orelse node_base.documentInstance() orelse
                return error.InvalidStateError;
            const instance_allocator = node.ctx.allocator;
            // Getters clone; the caller frees (AGENTS.md, "Interface getters clone").
            var name = try interfaces.DocumentType.get_name(node);
            defer name.deinit(instance_allocator);
            var public_id = try interfaces.DocumentType.get_publicId(node);
            defer public_id.deinit(instance_allocator);
            var system_id = try interfaces.DocumentType.get_systemId(node);
            defer system_id.deinit(instance_allocator);
            const implementation = try interfaces.Document.get_implementation(owner);
            const copy = try interfaces.DOMImplementation.call_createDocumentType(
                implementation,
                name,
                public_id,
                system_id,
            );
            try setOwnerDocument(copy, owner);
            return copy;
        },
        NodeType.ATTRIBUTE_NODE => {
            // "Attr: set copy's namespace, namespace prefix, local name, and
            // value to those of node." Field for field through the Attr hook:
            // createAttributeNS would validate, and reject a name an attribute
            // made by setAttribute legitimately holds ("a:b" as a local name).
            const owner = document orelse node_base.documentInstance() orelse
                return error.InvalidStateError;
            const instance_allocator = node.ctx.allocator;
            var namespace = try interfaces.Attr.get_namespaceURI(node);
            defer if (namespace) |*n| n.deinit(instance_allocator);
            var prefix = try interfaces.Attr.get_prefix(node);
            defer if (prefix) |*pfx| pfx.deinit(instance_allocator);
            var local_name = try interfaces.Attr.get_localName(node);
            defer local_name.deinit(instance_allocator);
            var value = try interfaces.Attr.get_value(node);
            defer value.deinit(instance_allocator);
            const copy = try interfaces.Attr.init(allocator, owner.ctx);
            errdefer interfaces.Attr.deinit(copy);
            try setOwnerDocument(copy, owner);
            try dom_module.attr_nodes.name(
                copy,
                if (namespace) |n| n.asSlice() else null,
                if (prefix) |pfx| pfx.asSlice() else null,
                local_name.asSlice(),
            );
            try interfaces.Attr.set_value(copy, value);
            return copy;
        },
        NodeType.DOCUMENT_FRAGMENT_NODE => {
            // "Otherwise: do nothing." A fragment carries no fields; it only has
            // to be a fragment of the right document.
            const owner = document orelse node_base.documentInstance() orelse
                return error.InvalidStateError;
            const copy = try interfaces.Document.call_createDocumentFragment(owner);
            try setOwnerDocument(copy, owner);
            return copy;
        },
        else => {},
    }

    // Every interface the algorithm names is handled above. Anything else has
    // a State this function cannot size, and sizing it as Node's State is the
    // corruption described at DOCUMENT_NODE - so it is refused, not guessed.
    return error.NotSupported;
}

/// Operation: normalize
/// https://dom.spec.whatwg.org/#dom-node-normalize
///
/// "The normalize() method steps are to run these steps for each descendant
/// exclusive Text node node of this". The walk is live: a merge removes the
/// Text nodes after node, so the next node in tree order is found after each
/// one is done with.
pub fn call_normalize(instance: *runtime.Instance) anyerror!void {
    var current: ?*runtime.Instance = interfaces.Node.get_firstChild(instance) catch null;
    while (current) |node| {
        if (!isExclusiveText(node)) {
            current = followingInTree(node, instance, true);
            continue;
        }
        const parent = (interfaces.Node.get_parentNode(node) catch null) orelse return error.InvalidStateError;

        // Step 1: "Let length be node's length."
        var length = try interfaces.CharacterData.get_length(node);

        // Step 2: "If length is zero, then remove node and continue with the
        // next exclusive Text node, if any."
        if (length == 0) {
            const next = followingInTree(node, instance, false);
            _ = try interfaces.Node.call_removeChild(parent, node);
            current = next;
            continue;
        }

        // Step 3: "Let data be the concatenation of the data of node's
        // contiguous exclusive Text nodes (excluding itself), in tree order."
        // A run's earlier nodes were merged into its first one already, so
        // only the nodes after node remain in it.
        const allocator = instance.ctx.allocator;
        var data: std.ArrayListUnmanaged(u8) = .empty;
        defer data.deinit(allocator);
        var sibling = interfaces.Node.get_nextSibling(node) catch null;
        while (sibling) |s| : (sibling = interfaces.Node.get_nextSibling(s) catch null) {
            if (!isExclusiveText(s)) break;
            var piece = try interfaces.CharacterData.get_data(s);
            defer piece.deinit(s.ctx.allocator);
            try data.appendSlice(allocator, piece.asSlice());
        }

        // Step 4: "Replace data of node with length, 0, and data."
        try interfaces.CharacterData.call_replaceData(node, length, 0, runtime.DOMString.initInterned(data.items));

        // Step 5: "Let currentNode be node's next sibling."
        var current_node = interfaces.Node.get_nextSibling(node) catch null;
        // Step 6: "While currentNode is an exclusive Text node:"
        while (current_node) |merged| {
            if (!isExclusiveText(merged)) break;
            // Steps 6.1-6.4: the live ranges in or at currentNode move into
            // node.
            dom_module.mutation.runLiveRangeNormalizeSteps(node, merged, length);
            // Step 6.5: "Add currentNode's length to length."
            length += try interfaces.CharacterData.get_length(merged);
            // Step 6.6: "Set currentNode to its next sibling."
            current_node = interfaces.Node.get_nextSibling(merged) catch null;
        }

        // Step 7: "Remove node's contiguous exclusive Text nodes (excluding
        // itself), in tree order."
        while (interfaces.Node.get_nextSibling(node) catch null) |merged| {
            if (!isExclusiveText(merged)) break;
            _ = try interfaces.Node.call_removeChild(parent, merged);
        }

        current = followingInTree(node, instance, false);
    }
}

/// "An exclusive Text node is a Text node that is not a CDATASection node."
fn isExclusiveText(node: *runtime.Instance) bool {
    const node_type = interfaces.Node.get_nodeType(node) catch return false;
    return node_type == interfaces.Node.get_TEXT_NODE();
}

/// The node after `node` in tree order within `root`'s descendants, or null:
/// its first child when `descend`, else the next sibling of it or of its
/// nearest ancestor below `root` that has one.
fn followingInTree(node: *runtime.Instance, root: *runtime.Instance, descend: bool) ?*runtime.Instance {
    if (descend) {
        if (interfaces.Node.get_firstChild(node) catch null) |child| return child;
    }
    var current = node;
    while (current != root) {
        if (interfaces.Node.get_nextSibling(current) catch null) |next| return next;
        current = (interfaces.Node.get_parentNode(current) catch null) orelse return null;
    }
    return null;
}

// =============================================================================
// Tree Mutation Operations - ALL delegated to src/dom/mutation.zig
// =============================================================================
//
// IMPORTANT: Tree manipulation code lives in src/dom/mutation.zig
// This file should NOT contain tree manipulation logic.
// Use dom_module.mutation.* functions for all tree operations.

// A node type's insertion, removing, moving, children changed, post-connection
// and cloning steps are its own impl's `node_steps` (dom.node_steps).

/// Find the owner document for a node (walking up the tree if needed)
fn findOwnerDocument(node: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(node) orelse return null;

    // If this is a Document, return it
    if (internal.base.node_type == NodeType.DOCUMENT_NODE) {
        return node;
    }

    // Otherwise, return the ownerDocument
    return internal.base.documentInstance();
}

/// Operation: appendChild
/// https://dom.spec.whatwg.org/#dom-node-appendchild
/// Delegates to src/dom/mutation.zig - THE single source of truth for tree operations
pub fn call_appendChild(instance: *runtime.Instance, node: *runtime.Instance) anyerror!*runtime.Instance {
    const parent_internal = getInternal(instance) orelse return error.InvalidStateError;
    const node_internal = getInternal(node) orelse return error.InvalidStateError;

    const parent_base = &parent_internal.base;
    const node_base = &node_internal.base;

    // Delegate to src/dom/mutation.zig - single source of truth
    _ = dom_module.mutation.append(node_base, parent_base) catch |err| {
        return switch (err) {
            error.HierarchyRequestError => error.HierarchyRequestError,
            error.NotFoundError => error.NotFoundError,
            else => error.InvalidStateError,
        };
    };

    return node;
}

/// Operation: insertBefore
/// https://dom.spec.whatwg.org/#dom-node-insertbefore
/// Delegates to src/dom/mutation.zig - THE single source of truth for tree operations
pub fn call_insertBefore(instance: *runtime.Instance, node: *runtime.Instance, child: ?*runtime.Instance) anyerror!*runtime.Instance {
    const parent_internal = getInternal(instance) orelse return error.InvalidStateError;
    const node_internal = getInternal(node) orelse return error.InvalidStateError;

    const parent_base = &parent_internal.base;
    const node_base = &node_internal.base;

    const child_base: ?*NodeBase = if (child) |c| blk: {
        const c_internal = getInternal(c) orelse break :blk null;
        break :blk &c_internal.base;
    } else null;

    // Delegate to src/dom/mutation.zig - single source of truth
    _ = dom_module.mutation.preInsert(node_base, parent_base, child_base) catch |err| {
        return switch (err) {
            error.HierarchyRequestError => error.HierarchyRequestError,
            error.NotFoundError => error.NotFoundError,
            else => error.InvalidStateError,
        };
    };

    return node;
}

/// Operation: removeChild
/// https://dom.spec.whatwg.org/#dom-node-removechild
/// Delegates to src/dom/mutation.zig - THE single source of truth for tree operations
pub fn call_removeChild(instance: *runtime.Instance, child: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const child_internal = getInternal(child) orelse return error.InvalidStateError;
    const parent_base = &internal.base;
    const child_base = &child_internal.base;

    // Delegate to src/dom/mutation.zig - single source of truth
    // preRemove checks that child's parent is parent and throws NotFoundError if not
    _ = dom_module.mutation.preRemove(child_base, parent_base) catch |err| {
        return switch (err) {
            error.HierarchyRequestError => error.HierarchyRequestError,
            error.NotFoundError => error.NotFoundError,
            else => error.InvalidStateError,
        };
    };

    return child;
}

/// Operation: replaceChild
/// https://dom.spec.whatwg.org/#dom-node-replacechild
/// Delegates to src/dom/mutation.zig - THE single source of truth for tree operations
pub fn call_replaceChild(instance: *runtime.Instance, node: *runtime.Instance, child: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const child_internal = getInternal(child) orelse return error.InvalidStateError;
    const node_internal = getInternal(node) orelse return error.InvalidStateError;

    const parent_base = &internal.base;
    const child_base = &child_internal.base;
    const node_base = &node_internal.base;

    // Delegate to src/dom/mutation.zig - single source of truth
    _ = dom_module.mutation.replace(child_base, node_base, parent_base) catch |err| {
        return switch (err) {
            error.HierarchyRequestError => error.HierarchyRequestError,
            error.NotFoundError => error.NotFoundError,
            else => error.InvalidStateError,
        };
    };

    return child;
}

// =============================================================================
// Namespace Operations
// =============================================================================

/// Operation: lookupPrefix
/// https://dom.spec.whatwg.org/#dom-node-lookupprefix
pub fn call_lookupPrefix(instance: *runtime.Instance, namespace: ?runtime.DOMString) anyerror!?runtime.DOMString {
    // lookupPrefix step 1: an absent/empty namespace has no prefix.
    const ns = namespace orelse return null;
    if (ns.len() == 0) return null;
    var element = try namespaceElement(instance);
    while (element) |e| : (element = try interfaces.Node.get_parentElement(e)) {
        const names = dom_module.node_creation.elementNames(e) orelse return null;
        // Locate a namespace prefix, steps 1-2: own prefix, then the first
        // xmlns-prefixed attribute whose value matches.
        if (equalOptionalBytes(names.namespace, ns.asSlice())) {
            if (names.prefix) |prefix| return try runtime.DOMString.initDupe(instance.ctx.allocator, prefix);
        }
        var i: usize = 0;
        while (dom_module.element_attributes.at(e, i)) |attribute| : (i += 1) {
            if (equalOptionalBytes(attribute.prefix, "xmlns") and std.mem.eql(u8, attribute.value, ns.asSlice()))
                return try runtime.DOMString.initDupe(instance.ctx.allocator, attribute.local_name);
        }
        // Step 3: continue at the parent element. Step 4: null at the root.
    }
    return null;
}

/// The interface switch shared by locate-a-namespace and lookupPrefix.
/// A Document's *element* matters: a preceding PI/comment must not recurse
/// back into the Document. Attr starts at its owner, other nodes at a parent
/// element, and fragments/doctypes have no namespace context.
fn namespaceElement(instance: *runtime.Instance) !?*runtime.Instance {
    return switch (try get_nodeType(instance)) {
        NodeType.ELEMENT_NODE => instance,
        NodeType.DOCUMENT_NODE => try interfaces.Document.get_documentElement(instance),
        NodeType.ATTRIBUTE_NODE => try interfaces.Attr.get_ownerElement(instance),
        NodeType.DOCUMENT_TYPE_NODE, NodeType.DOCUMENT_FRAGMENT_NODE => null,
        else => try interfaces.Node.get_parentElement(instance),
    };
}

fn equalOptionalBytes(a: ?[]const u8, b: ?[]const u8) bool {
    if (a) |left| return if (b) |right| std.mem.eql(u8, left, right) else false;
    return b == null;
}

/// DOM locate-a-namespace. The result is borrowed; neither walking nor
/// isDefaultNamespace needs to allocate. Only the IDL string getter copies.
fn locateNamespace(instance: *runtime.Instance, prefix: ?[]const u8) !?[]const u8 {
    var element = try namespaceElement(instance);
    while (element) |e| : (element = try interfaces.Node.get_parentElement(e)) {
        // Element steps 1-2: reserved prefixes (on an element context only).
        if (equalOptionalBytes(prefix, "xml")) return "http://www.w3.org/XML/1998/namespace";
        if (equalOptionalBytes(prefix, "xmlns")) return "http://www.w3.org/2000/xmlns/";
        const names = dom_module.node_creation.elementNames(e) orelse return null;
        // Step 3: the element's own non-null namespace and matching prefix.
        if (names.namespace != null and equalOptionalBytes(names.prefix, prefix)) return names.namespace;
        // Step 4: an xmlns attribute, including an explicit undeclaration.
        var i: usize = 0;
        while (dom_module.element_attributes.at(e, i)) |attribute| : (i += 1) {
            if (!equalOptionalBytes(attribute.namespace, "http://www.w3.org/2000/xmlns/")) continue;
            const matches = if (prefix) |p|
                equalOptionalBytes(attribute.prefix, "xmlns") and std.mem.eql(u8, attribute.local_name, p)
            else
                attribute.prefix == null and std.mem.eql(u8, attribute.local_name, "xmlns");
            if (matches) return if (attribute.value.len == 0) null else attribute.value;
        }
        // Steps 5-6: continue at the parent element, or return null.
    }
    return null;
}

/// https://dom.spec.whatwg.org/#dom-node-lookupnamespaceuri
pub fn call_lookupNamespaceURI(instance: *runtime.Instance, prefix: ?runtime.DOMString) anyerror!?runtime.DOMString {
    // Step 1 normalizes the empty prefix to null; step 2 locates it.
    const p: ?[]const u8 = if (prefix) |value| (if (value.len() == 0) null else value.asSlice()) else null;
    const namespace = try locateNamespace(instance, p) orelse return null;
    return try runtime.DOMString.initDupe(instance.ctx.allocator, namespace);
}

/// https://dom.spec.whatwg.org/#dom-node-isdefaultnamespace
pub fn call_isDefaultNamespace(instance: *runtime.Instance, namespace: ?runtime.DOMString) anyerror!bool {
    // Steps 1-3: normalize, locate the null prefix, compare the namespaces.
    const ns: ?[]const u8 = if (namespace) |value| (if (value.len() == 0) null else value.asSlice()) else null;
    return equalOptionalBytes(try locateNamespace(instance, null), ns);
}

// =============================================================================
// Helper Functions for External Use
// =============================================================================

/// `dom.node_creation.setNodeLocalName`: `setLocalName`, with the declared
/// error set a function pointer needs.
fn setLocalNameHook(instance: *runtime.Instance, name: runtime.DOMString) dom_module.node_creation.Error!void {
    return setLocalName(instance, name);
}

/// Set the local name (used by Element, Attr, etc.)
/// Also names the NodeBase (NodeBase.nodeName) for DOM operations.
pub fn setLocalName(instance: *runtime.Instance, name: runtime.DOMString) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;

    // Also name the NodeBase for DOM operations (post-connection steps, etc.):
    // the uppercase of the local name, owned by the node (its rare data).
    {
        const node_base = &internal.base;
        const name_slice = name.asSlice();
        // The NodeBase owns it, and frees it with its own allocator.
        const upper_name = try node_base.allocator().alloc(u8, name_slice.len);
        errdefer node_base.allocator().free(upper_name);
        for (name_slice, 0..) |c, i| {
            upper_name[i] = std.ascii.toUpper(c);
        }
        try node_base.setOwnedNodeName(upper_name);
    }
}

/// Set the owner document
/// `dom.node_document`'s implementation: the same step, with the declared
/// error set a function pointer needs.
fn setNodeDocumentHook(node: *runtime.Instance, document: ?*runtime.Instance) dom_module.node_document.Error!void {
    try setOwnerDocument(node, document);
}

pub fn setOwnerDocument(instance: *runtime.Instance, doc: ?*runtime.Instance) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const base = &internal.base;
    const previous = base.documentInstance();
    const previous_counts = liveDocumentCounts(internal);
    // The old document's own NodeBase while it lives: its detached trees'
    // count falls when this node leaves them, and it is re-checked then.
    const previous_base = base.documentBase();

    // One word for every reader (lane nm1): the Document's Instance, which
    // the ownerDocument getter and everything outside src/dom read, and from
    // which src/dom's tree algorithms find the document's own NodeBase
    // (NodeBase.documentBase) - `insert` adopts into it, and adopting is what
    // removes a node from its old parent, so a NodeBase with no document made
    // every move into a node built through the DOM API leave the moved node
    // in two child lists. A document whose own Node state is gone has no
    // NodeBase to hand src/dom: the word says so.
    base.setDocumentInstance(doc, if (doc) |document| getInternal(document) != null else false);
    if (doc != previous) {
        // The node's reference - and, a detached root, its holds - move
        // to the new document's counts (refcount design 1.5, D6).
        const new_counts = if (doc) |document| dom_module.refcount.documentCounts(document) else null;
        dom_module.refcount.nodeDocumentChanged(base, previous_counts, new_counts, previous_base);
        // The style side of the tree version moves it made: the node is out
        // of every tree, so neither document's cached styles read it
        // (GitHub #427).
        dom_module.style.engine.nodeDocumentChanged(base, if (previous_counts != null) previous else null, if (new_counts != null) doc else null);
    }
}

/// The counts of the node document `internal` names, or null when it names
/// none - or one freed under it (its slot's generation moved on), whose
/// counts went with it.
fn liveDocumentCounts(internal: *InternalState) ?*dom_module.refcount.DocumentCounts {
    const document = internal.base.documentInstance() orelse return null;
    if (!internal.base.documentIsLive()) return null;
    return dom_module.refcount.documentCounts(document);
}

/// dom.refcount: the counts of `node`'s live node document.
fn nodeDocumentCounts(node: *runtime.Instance) ?*dom_module.refcount.DocumentCounts {
    const internal = getInternal(node) orelse return null;
    return liveDocumentCounts(internal);
}

/// The node is being freed: its node document's counts let it go (refcount
/// design 1.5). A document freed before its node - the realm-end teardown
/// order lane ownerdoc found (a template's inert document before its
/// contents) - has no counts left to update; that is the case step 7's
/// referencing-node count makes impossible, by keeping the document's
/// storage until the count is zero.
fn releaseDocumentCounts(internal: *InternalState, base: *NodeBase) void {
    const counts = liveDocumentCounts(internal);
    if (counts == null and !base.documentIsLive()) {
        if (dom_module.refcount.diagnosticsOn()) refcount_log.warn("a node outlived its node document's storage (node type {d})", .{base.node_type});
    }
    dom_module.refcount.nodeFreed(base, counts);
}

/// Get the node type
pub fn getNodeType(instance: *runtime.Instance) ?u16 {
    const internal = getInternal(instance) orelse return null;
    return internal.base.node_type;
}

/// Get the parent node (returns null if no parent or instance has no state)
/// This is a convenience helper for Range and other impls that need nullable parent access
pub fn getParent(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const node_base = &internal.base;
    const parent_base = node_base.parent_node orelse return null;
    const parent_opaque = instance_bridge.getInstance(parent_base) orelse return null;
    return @ptrCast(@alignCast(parent_opaque));
}

/// Get the first child (returns null if no children or instance has no state)
/// This is a convenience helper for iterating children
pub fn getFirstChild(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const node_base = &internal.base;
    const first_base = node_base.firstChild() orelse return null;
    const first_opaque = instance_bridge.getInstance(first_base) orelse return null;
    return @ptrCast(@alignCast(first_opaque));
}

/// Get the next sibling (returns null if no sibling or instance has no state)
/// This is a convenience helper for iterating children
pub fn getNextSibling(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const node_base = &internal.base;
    const next_base = node_base.next_sibling orelse return null;
    const next_opaque = instance_bridge.getInstance(next_base) orelse return null;
    return @ptrCast(@alignCast(next_opaque));
}

/// Get the previous sibling (returns null if no sibling or instance has no state)
/// This is a convenience helper for traversing siblings backwards
pub fn getPreviousSibling(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const node_base = &internal.base;
    const prev_base = node_base.previousSibling() orelse return null;
    const prev_opaque = instance_bridge.getInstance(prev_base) orelse return null;
    return @ptrCast(@alignCast(prev_opaque));
}

/// Get the last child (returns null if no children or instance has no state)
/// This is a convenience helper for reverse child iteration
pub fn getLastChild(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const node_base = &internal.base;
    const last_base = node_base.lastChild() orelse return null;
    const last_opaque = instance_bridge.getInstance(last_base) orelse return null;
    return @ptrCast(@alignCast(last_opaque));
}

/// Check if node has any children
/// This is a convenience helper for tree traversal
pub fn hasChildren(instance: *runtime.Instance) bool {
    const internal = getInternal(instance) orelse return false;
    const node_base = &internal.base;
    return node_base.firstChild() != null;
}

/// Get the number of child nodes
/// This is a convenience helper for Range and other impls
pub fn getChildCount(instance: *runtime.Instance) u32 {
    const internal = getInternal(instance) orelse return 0;
    const node_base = &internal.base;
    var count: u32 = 0;
    var child = node_base.firstChild();
    // Safety limit to prevent infinite loops from corrupted DOM trees
    // A typical DOM tree shouldn't have more than 1M direct children
    const max_iterations: u32 = 1_000_000;
    while (child) |c| {
        count += 1;
        if (count >= max_iterations) {
            // Likely a cycle in the tree - return current count to avoid hang
            return count;
        }
        child = c.next_sibling;
    }
    return count;
}

/// Get the owner document (returns null if this is a Document or no state)
/// Per DOM spec: "The ownerDocument getter steps are to return null, if this
/// is a document; otherwise this's node document."
/// https://dom.spec.whatwg.org/#dom-node-ownerdocument
pub fn getOwnerDocument(instance: *runtime.Instance) ?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    // Document nodes have no owner document (they ARE the document)
    if (internal.base.node_type == NodeType.DOCUMENT_NODE) return null;
    return liveOwnerDocument(internal) catch null;
}

/// Append a node as the last child
/// This is a public helper for DOMImplementation and other impls
pub fn appendChild(parent: *runtime.Instance, node: *runtime.Instance) !*runtime.Instance {
    return call_appendChild(parent, node);
}

/// How `releaseNodeBase` treats the node document's counts.
const DocumentCounts = enum { with_document_counts, without_document_counts };

/// The one exit of a node's NodeBase - its deinit, that deinit's
/// out-of-memory branch, and the final teardown sweep of nodes still alive -
/// so they cannot drift apart (the sweep once freed the NodeBase and not its
/// name: one leak per element alive at exit). In the order its links need
/// (lane perf2 batch 4):
/// 1. every registered observer is told and its entry freed
///    (dom.observer_registrations.releaseList), while the bridge still names
///    the node; its event listeners are released, if it has any
///    (dom.event_handlers.releaseNodeListeners);
/// 2. the rare data that held them goes, with an owned node name and the
///    holds of the objects that the engine keeps for the node;
/// 3. its teardown is marked begun (instance_lifecycle.markCleanupStarted,
///    which Node.deinit made already; the final sweep's release makes it
///    here): the slab generation can outlive the NodeBase, and a hold on
///    the node (dom.node_holds) reads it as gone from here and forgets its
///    reference - the redesign's P6 deleted the per-node chain of holds;
/// 4. the node document's counts let it go (not in the final sweep, whose
///    documents go in no order);
/// 5. the bridge forgets the node - an observer's `liveNode` reads null from
///    here - and the NodeBase is freed.
///
/// Before any of it, in a Debug build: the node's wrapper slot is empty. No
/// node is released while its engine wrapper is bound - an engine's
/// reference to the slot (V8's node anchor, `slot_`) would outlive the bytes
/// it names (tmp/redesign/wrapper-redesign-design.md 4.9 "Browser end": "a
/// Debug check in the batch free asserts every slot is empty"; risk 8 of
/// tmp/redesign/node-memory-architecture.md). A node's own teardown ends its
/// wrapper first (engine.platformObjectDestroyed); the Browser's end ends
/// every one (engine.releaseNodeWrappers) before its sweeps reach
/// `sweepOne`. Debug only (`builtin.optimize`, never std.debug.assert, which
/// ReleaseSafe keeps: the deep review's Z3).
fn releaseNodeBase(instance: *runtime.Instance, internal: *InternalState, counts: DocumentCounts) void {
    const node_base = &internal.base;
    if (@import("builtin").optimize == .debug and !node_base.wrapper.isEmpty())
        std.debug.panic("Node: a {s} was released with its wrapper slot still bound - its wrapper must end first (engine.platformObjectDestroyed; at the Browser's end engine.releaseNodeWrappers, before the teardown sweeps)", .{instance.vtable.name});
    dom_module.observer_registrations.releaseList(instance, node_base);
    // Its event listener list is a field of the rare block (lane nm3):
    // EventTarget releases what the listeners own and the list's block,
    // before the block that names them goes. A test of one word for nearly
    // every node, which has no list.
    if (node_base.hasEventListenerBlock()) dom_module.event_handlers.releaseNodeListeners(instance);
    // The objects the engine alone keeps for it: its childNodes, a document's
    // or a fragment's children. (An element's went with Element's own part.)
    if (!node_base.rare.isEmpty()) dom_module.node_rare_data.releaseKeptObjects(&node_base.rare);
    node_base.deinitRareData();
    _ = runtime.instance_lifecycle.markCleanupStarted(instance);
    if (counts == .with_document_counts) releaseDocumentCounts(internal, node_base);
    instance_bridge.unregister(instance);
    // The NodeBase is the State block's (`InternalState.base`): released, not
    // freed - its bytes go back with the block. Poisoned as the tests' and the
    // WPT correctness runner's allocators poison a freed block (Debug builds,
    // and a Browser that asked: runtime.BrowserScope.poisonsReleasedNodes), so
    // a read of a released NodeBase still faults the way a read of the freed
    // one did.
    // The State chain's live bits are a byte of the NodeBase and outlive it:
    // a level above Node's that this release finds still set (a sweep's
    // order) is still its own teardown's to clear. Kept across the poison.
    // The owner word too (lane uaf1): the 0 the bridge just wrote says
    // "released, the block still this node's own" in every build, so the
    // poison in that word says one thing - the arena freed the block - and a
    // liveness test that reads it panics in a Debug build
    // (NodeBase.freed_owner_word). The poison's low bit used to read there
    // as "no Instance": a read of a freed block answered "gone" by accident.
    if (runtime.BrowserScope.ofInstance(instance).poisonsReleasedNodes()) {
        const live = node_base.live;
        @memset(std.mem.asBytes(node_base), runtime.ArenaAllocator.poison_byte);
        node_base.live = live;
        node_base.setOwnerInstance(null);
    }
    // "The node has no NodeBase from here": this level's live bit, which
    // every reader of this state passes first (Registry.get). It was a null
    // `node_base` pointer; both of the callers cleared the bit right after.
    Registry.remove(instance);
}

/// dom.teardown_sweeps: clean up ALL of `scope`'s remaining Node internal
/// states AND their NodeBases, at its Browser's end.
/// It catches any leaked nodes
/// that were removed from the tree (via removeChild) but never explicitly deinited.
///
/// This function properly frees:
/// 1. NodeBase (the tree structure)
/// 2. InternalState owned strings
/// 3. Unregisters from instance_bridge
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    // Every node of the Browser whose state no deinit removed (a slab walk,
    // runtime.OwnState.sweep), its field cleared after.
    Registry.sweep(scope, {}, sweepOne);
}

fn sweepOne(_: void, instance: *runtime.Instance, internal: *InternalState) void {
    releaseNodeBase(instance, internal, .without_document_counts);
}

//! DOM Mutation Algorithms (WHATWG DOM Standard §4.2.3; its sections and steps as of 2026-12-21)
//!
//! Spec: https://dom.spec.whatwg.org/#mutation-algorithms
//!
//! This module implements the complete set of mutation algorithms for DOM node trees.
//! All algorithms follow the WHATWG DOM specification precisely.
//!
//! ARCHITECTURE: This module operates on NodeBase - the single source of truth for
//! DOM tree structure. WebIDL impls delegate all tree operations here.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const hook = @import("hook.zig");
const infra = @import("infra");
const runtime = @import("runtime");

// NodeBase is THE source of truth for DOM tree structure
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;

// Node type constants from NodeBase
const ELEMENT_NODE = NodeBase.ELEMENT_NODE;
const ATTRIBUTE_NODE = NodeBase.ATTRIBUTE_NODE;
const TEXT_NODE = NodeBase.TEXT_NODE;
const CDATA_SECTION_NODE = NodeBase.CDATA_SECTION_NODE;
const PROCESSING_INSTRUCTION_NODE = NodeBase.PROCESSING_INSTRUCTION_NODE;
const COMMENT_NODE = NodeBase.COMMENT_NODE;
const DOCUMENT_NODE = NodeBase.DOCUMENT_NODE;
const DOCUMENT_TYPE_NODE = NodeBase.DOCUMENT_TYPE_NODE;
const DOCUMENT_FRAGMENT_NODE = NodeBase.DOCUMENT_FRAGMENT_NODE;

// Local DOM modules
const tree_helpers = @import("tree_helpers.zig");
const retarget = @import("retarget.zig");
const shadow_dom_algorithms = @import("shadow_dom_algorithms.zig");
const mutation_observer = @import("mutation_observer_algorithms.zig");
const document_internals = @import("document_internals.zig");
const document_lifecycle = @import("document_lifecycle.zig");
const instance_bridge = @import("instance_bridge.zig");
const template_contents = @import("template_contents.zig");
const refcount = @import("refcount.zig");
const refcount_audit = @import("refcount_audit.zig");
const refcount_teardown = @import("refcount_teardown.zig");
const tree_teardown = @import("tree_teardown.zig");
const plain_teardown = @import("plain_teardown.zig");
const style_engine = @import("style/engine.zig");
const element_style = @import("style/element_style.zig");
const engine = @import("engine");
const node_document = @import("node_document.zig");
const browser_state = @import("browser_state.zig");
const element_attributes = @import("element_attributes.zig");
const range_boundaries = @import("range_boundaries.zig");
const child_index = @import("child_index.zig");
const custom_elements = @import("custom_elements.zig");
const tree_ordered_map = @import("tree_ordered_map.zig");
const heading_offsets = @import("heading_offsets.zig");
const inspector_probes = @import("inspector_probes.zig");
const slot_helpers = @import("slot_helpers.zig");
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");
const form_watch = @import("form_watch.zig");
const node_rare_data = @import("node_rare_data.zig");
const node_steps = @import("node_steps.zig");
const node_holds = @import("node_holds.zig");
const work_counts = @import("work_counts.zig");
const node_copy = @import("node_copy.zig");
const call_lists = @import("call_lists.zig");
const CallNodes = call_lists.CallNodes;

// Interface types needed for mutation observer integration
const interfaces = @import("interfaces");
const NodeList = interfaces.NodeList;
const Node = interfaces.Node;
const Document = interfaces.Document;

/// DOM Exception types as defined in WebIDL
pub const DOMException = error{
    HierarchyRequestError,
    NotFoundError,
    NotSupportedError,
    OutOfMemory,
    IndexOutOfBounds,
};

/// Why a parent's children changed (dom.node_steps). `moved`: a child left (for the old parent) or
/// joined (for the new one) by DOM "move" - `move`'s doc comment says why these steps run for it.
pub const ChildrenChange = node_steps.ChildrenChange;

/// Run the children changed steps for a parent node
/// Spec: https://dom.spec.whatwg.org/#concept-node-children-changed-ext
///
/// Called from:
/// - insert (step 9)
/// - remove (step 17)
/// - replace data in CharacterData (step 12)
pub fn runChildrenChangedSteps(parent: anytype, change: ChildrenChange) void {
    // Cast to *NodeBase for callbacks (all DOM types have Node fields duplicated)
    const parent_node: *NodeBase = @ptrCast(parent);

    _ = node_steps.runChildrenChanged(parent_node, change);
}

// The insertion, removing, post-connection, moving and children changed steps other specifications
// define are declared by kind or registered with a filter in dom.node_steps - the one place a step
// can be added. This file kept five lists of callbacks run for EVERY node until lane ins653
// (GitHub #653, #675, #676): 24 insertion callbacks and 27 removing ones for each.

/// A test's own copy of the generic steps (dom.node_steps), which the steps
/// the test registers go into, until `restore()` takes them away again - so a
/// test's step never stays registered for the process's later tests.
pub const RegistriesOverride = node_steps.RegistriesOverride;

pub fn overrideRegistriesForTest() RegistriesOverride {
    return node_steps.overrideRegistriesForTest();
}

/// Run the post-connection steps for a node
/// Called after a batch of insertions complete
fn runPostConnectionSteps(node: anytype) void {
    node_steps.runPostConnection(@ptrCast(node));
}

/// Run insertion steps for a node and all its light descendants, in tree
/// order - the fallback when the shadow-including list cannot be allocated.
/// A loop over the links, no frame per level (lane crash1 batch 3).
fn runInsertionStepsRecursive(node: anytype) void {
    const root: *NodeBase = @ptrCast(node);
    var at: ?*NodeBase = root;
    while (at) |current| : (at = nextLightInTree(current, root)) _ = node_steps.runInsertion(current);
}

/// The node after `node` in `root`'s light subtree, in tree order.
fn nextLightInTree(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != root) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}

/// DOM insert steps 10–12: snapshot the whole batch before a step can run
/// script. A callback can remove nodes, retire a realm, and reuse slab slots.
///
/// `due`: whether some node of the batch may have post-connection steps - the batch's insertion
/// steps answered it node by node as they ran (node_steps.runInsertion), and a step that acted
/// since, the parent's children changed steps among them, answers yes. A batch with none is not
/// walked again (lane ins653 D18): a Debug build walks it all the same and checks that.
inline fn runPostConnectionStepsForTrees(parent: *NodeBase, roots: []const *NodeBase, due: bool) !void {
    if (!due and !node_steps.auditingNow()) return;
    // Step 11 runs a node's post-connection steps "if node is connected". The
    // batch's nodes were just inserted under one parent, so each is
    // connected exactly when its root is (the flag is exact), and none can
    // become connected before some step has run script. A batch whose roots
    // are not connected has nothing to run, and its subtrees are not
    // collected: a deep detached subtree moved between detached parents
    // (Range's subfragments) was walked here on every move, its steps all
    // skipped (lane crash1 batch 3).
    for (roots) |root| {
        if (root.is_connected) return runPostConnectionStepsForConnectedTrees(parent.allocator(), roots, due);
    }
}

fn runPostConnectionStepsForConnectedTrees(allocator: std.mem.Allocator, roots: []const *NodeBase, due: bool) !void {
    const Entry = struct {
        node: *NodeBase,
        instance: ?*runtime.Instance,
        generation: u64,
    };
    // Only the nodes that have post-connection steps (their kind's or a generic one's,
    // dom.node_steps): a connected insertion of a tree of divs collects nothing, where it listed
    // every node with its Instance and generation (91 instructions a node on the 1,001-node
    // attach, wpt-results/lanes/ins653/measure/fn-main.log). Blink keeps only the nodes whose
    // InsertedInto asked for kInsertionShouldCallDidNotifySubtreeInsertions. The walk runs no
    // step, so it needs no list of its own.
    // The list itself is made for the first of them.
    if (due) work_counts.add(.post_connection_walks);
    var collected: ?infra.List(Entry) = null;
    defer if (collected) |*list| list.deinit();
    for (roots) |root| {
        var walk = tree_helpers.ShadowIncludingWalk.init(root);
        while (walk.next()) |node| {
            const has = node_steps.hasPostConnection(node);
            if (!has and !node_steps.auditingNow()) continue;
            if (has and !due) invariant.fail(@src(), "insert steps 10-12 would have been skipped and a node of the batch has post-connection steps: an insertion step acted on it and returned that it did not");
            const instance: ?*runtime.Instance = if (instance_bridge.getInstance(node)) |object| @ptrCast(@alignCast(object)) else null;
            if (collected == null) collected = infra.List(Entry).init(allocator);
            try collected.?.append(.{
                .node = node,
                .instance = instance,
                .generation = if (instance) |object| runtime.SlabAllocator.generationOf(object) else 0,
            });
        }
    }
    const entries = if (collected) |*list| list.toSlice() else return;
    for (entries) |entry| {
        if (entry.instance) |object| {
            if (runtime.SlabAllocator.generationOf(object) != entry.generation) continue;
        }
        // Native parser nodes have no script-visible Instance to retire.
        // For registered nodes, validate the generation BEFORE reading NodeBase.
        if (entry.node.is_connected or entry.node.node_type == DOCUMENT_NODE) {
            runPostConnectionSteps(entry.node);
        }
    }
}

/// Allocation-free fallback for remove step 14, in the same shadow-including
/// tree order as the collected list. Every callback receives the original
/// ancestor that the subtree was removed from, including shadow descendants.
/// The walk is a loop (tree_helpers.ShadowIncludingWalk), no frame per level
/// (lane crash1 batch 3); its next node is read before a node's steps run,
/// as the recursion read a node's children after them - a fallback for when
/// no list can be allocated, whose steps run no script.
fn runRemovingStepsUnlisted(node: *NodeBase, old_parent: *NodeBase, parent_connected: bool) void {
    var walk = tree_helpers.ShadowIncludingWalk.init(node);
    _ = walk.next(); // `node` itself: its own steps ran
    while (walk.next()) |descendant| _ = runRemovingStepsOn(descendant, old_parent, parent_connected);
}

/// Remove step 14 for `node`, whose own removing steps acted and may have changed its subtree: a
/// list of the descendants it has now, in this function's buffer, declared as insertedSubtree's is.
fn runRemovingStepsForDescendants(allocator: std.mem.Allocator, node: *NodeBase, old_parent: *NodeBase, parent_connected: bool) void {
    @setRuntimeSafety(false);
    var inline_nodes: [tree_helpers.snapshot_inline_capacity]*NodeBase = undefined;
    runRemovingStepsForSnapshot(allocator, node, old_parent, parent_connected, &inline_nodes);
}

fn runRemovingStepsForSnapshot(
    allocator: std.mem.Allocator,
    node: *NodeBase,
    old_parent: *NodeBase,
    parent_connected: bool,
    inline_nodes: *[tree_helpers.snapshot_inline_capacity]*NodeBase,
) void {
    var descendants = tree_helpers.DescendantSnapshot.take(allocator, inline_nodes, node, .exclusive) catch
        return runRemovingStepsUnlisted(node, old_parent, parent_connected);
    defer descendants.deinit(allocator);
    for (descendants.nodes()) |descendant| _ = runRemovingStepsOn(descendant, old_parent, parent_connected);
}

/// Remove steps 12-13 for the removed node, 14.1-14.2 for a descendant of it: a custom element's
/// disconnectedCallback when its old parent was connected, THEN the removing steps, so a reaction
/// they enqueue follows it (whatwg/dom 2026-11-10 "Enqueue lifecycle callbacks before
/// insertion/removing/moving steps") - a form-associated custom element's form owner reset, part
/// of its HTML element removing steps, first (resetRemovedFormControl). Whether a step acted.
fn runRemovingStepsOn(node: *NodeBase, old_parent: *NodeBase, parent_connected: bool) bool {
    return runRemovingStepsFor(node, element_data.Attributes.of(node), old_parent, parent_connected, null);
}

/// `runRemovingStepsOn` for `node`, whose attributes the caller has read (`attributes`), and its
/// document's bits (`seen`).
inline fn runRemovingStepsFor(node: *NodeBase, attributes: element_data.Attributes, old_parent: *NodeBase, parent_connected: bool, seen: node_steps.Seen) bool {
    if (isCustom(node)) {
        if (parent_connected) enqueueCustomElementCallback(node, .disconnected, .none);
        resetRemovedFormControl(node);
    }
    return node_steps.runRemovingFor(node, old_parent, attributes, seen);
}

inline fn isCustom(node: *const NodeBase) bool {
    return node.node_type == ELEMENT_NODE and node.element.customElementState() == .custom;
}

/// What "insert" and "remove" ask of the node document round them, read once: its bits
/// (NodeBase.DocumentBits) and its counts (dom.refcount).
///
/// Nearly every step of the two begins with a question to it: whether it ever had a live range, a
/// shadow tree, an observer, a kept form owner; which steps its facts leave; where its counts are.
/// Each asked for itself, ten times an insertion and eight times a removal, because a step before
/// it can run script, which can change any of the answers. While no step has acted none has
/// changed, and in nearly every change none acts at all: so the two take the answers along and
/// read them again after a step that acted. A Debug build compares them with the document's own at
/// the end (`stands`).
///
/// Blink, WebKit and Gecko answer most of these questions from flags of the node and its parent,
/// and read the document through a pointer the node holds; Crane's node names its document by a
/// word and a generation, which is what makes a read worth keeping. Passed by its address: it is
/// three words.
const Around = struct {
    /// Null where `parent` names no document that is alive: then every bit is set, and each step
    /// finds out for itself.
    document: ?*NodeBase,
    seen: NodeBase.DocumentBits,
    counts: ?*refcount.DocumentCounts,

    /// For a change of `parent`'s children: the node document of every node of its tree.
    inline fn of(parent: *NodeBase) Around {
        const document = parent.getNodeDocument() orelse return .{ .document = null, .seen = @bitCast(@as(u64, std.math.maxInt(u64))), .counts = null };
        return .{ .document = document, .seen = document.documentBits().*, .counts = refcount.countsOfDocumentNode(document) };
    }

    /// The document, for the counted links; null where they ask for themselves.
    inline fn shared(self: *const Around) ?refcount.SharedDocument {
        return .{ .node = self.document orelse return null, .counts = self.counts orelse return null };
    }

    /// Whether this is the node document of `node`, which is no Document: what `documentBase` answers,
    /// with the document known.
    inline fn isNamedBy(self: *const Around, node: *const NodeBase) bool {
        const document = (self.document orelse return false).registeredInstance() orelse return false;
        return node.document_word == @intFromPtr(document) and node.document_generation == runtime.SlabAllocator.generationOf(document);
    }

    /// Whether something was made of the document that a change of a slot's assigned nodes can make stale
    /// (shadow_dom_algorithms.stylesHearIn).
    inline fn stylesHear(self: *const Around) bool {
        const hears = self.seen.styles_read or self.seen.style_resources_seen or (if (self.counts) |counts| counts.version.layout_watch else false);
        if (builtin.mode == .debug) if (self.document) |document| invariant.assert(hears == shadow_dom_algorithms.stylesHearIn(document), @src());
        return hears;
    }

    /// The document, where `stylesHear` is true of it.
    inline fn styled(self: *const Around) ?*NodeBase {
        return if (self.stylesHear()) self.document else null;
    }

    /// Debug: no step changed what this says and returned that it did not act. `owed`: the parent's children changed steps are still to
    /// run, once for all that comes and goes. What the links note for them (`use_ids_moved`) stands until then, and no longer.
    fn stands(self: *const Around, owed: bool) void {
        if (!node_steps.auditingNow()) return;
        const document = self.document orelse return;
        const now = document.documentBits().*;
        // What the static lists count on is no step's to say, and has changed where `listsHoldEach` was called.
        var seen = self.seen;
        seen.tree_lists = now.tree_lists;
        seen.detached_tree_lists = now.detached_tree_lists;
        seen.use_ids_moved = now.use_ids_moved and (owed or seen.use_ids_moved);
        inline for (comptime std.meta.fieldNames(NodeBase.DocumentBits)) |name| if (@field(now, name) != @field(seen, name))
            invariant.fail(@src(), "a step changed " ++ name ++ " of the document (NodeBase.DocumentBits) and returned that it did not act: the steps after it were not asked for it");
    }
};

/// `node` is about to leave its tree, of whose document `around` is: the static lists that count on such a tree to keep their nodes
/// hold each of them from here on (node_holds.TreeLists). First of all, before anything asks what holds `node` or something below it.
/// Such a list has elements alone.
inline fn listsHoldEach(node: *const NodeBase, around: *const Around) void {
    if (node.node_type != ELEMENT_NODE or !around.seen.listsCountOn(node)) return;
    if (around.document) |document| node_holds.TreeLists.holdEach(document);
}

/// `listsHoldEach` for one that takes out child after child of one tree: the lists are told of the first element.
inline fn listsHoldEachOnce(node: *const NodeBase, around: *Around) void {
    if (!around.seen.tree_lists) return;
    listsHoldEach(node, around);
    const bits = (around.document orelse return).documentBits();
    around.seen.tree_lists = bits.tree_lists;
    around.seen.detached_tree_lists = bits.detached_tree_lists;
}

/// "Insert" step 7 for `node`, just linked under `parent`, from the link to step 7.7: `node` and
/// its shadow-including descendants are connected when `connected` (whether `parent` is, or is a
/// document), its light subtree joins its tree scope's ID and named-property maps, the slot steps
/// run (7.4-7.6), and then each shadow-including inclusive descendant's own steps, in
/// shadow-including tree order (7.7):
/// - 7.7.1-7.7.2, a connected element's connectedCallback or try-to-upgrade reaction and a scoped
///   registry's document, THEN 7.7.3, the insertion steps - so a reaction the insertion steps
///   enqueue for the same element (the details element's closing attributeChangedCallback)
///   follows connectedCallback. whatwg/dom 2026-11-10 "Enqueue lifecycle callbacks before
///   insertion/removing/moving steps"; Chrome 157 and Firefox 160 pass
///   custom-elements/connected-callback-before-insertion-steps.html (Safari 27.2 has no
///   customized built-ins).
///
/// Returns whether a node of the subtree may have post-connection steps (insert steps 10-12;
/// node_steps.runInsertion): false says too that no step acted, so what `around` says still stands.
///
/// ONE walk of the subtree (lane ins653 D18, GitHub #653): it sets the flags, hands the light
/// nodes to the maps and finds the nodes the steps are for. Each was a walk of its own, and steps
/// 10-12 a fourth. Blink does the same work in one walk too
/// (ContainerNode::NotifyNodeInsertedInternal: each node's InsertedInto sets its flags, updates
/// the TreeScope's maps and says whether it has post-insertion steps), WebKit in
/// notifyNodeInsertedIntoDocument / InTree, Gecko in BindToTree. Everything a step reads - the
/// maps, before any insertion step, slot step or form owner reset; the flags - is there before the
/// first step runs, as before.
///
/// A step can change the tree, so the steps run over a list taken before any of them: in a stack
/// buffer (insertedSubtree) up to tree_helpers.snapshot_inline_capacity nodes, so a paragraph or a
/// list item allocates nothing (GitHub #674). And no step runs before the first node that one is
/// for, so the list starts there (lane ins653 D23; node_steps.Due): a subtree of plain elements and
/// text, of any size, is walked once and listed nowhere. A Debug build lists every node, and fails
/// where a step had something to do for one that the walk passed over.
///
/// The fast fragment parser's build (`.parser_detached`, appendParserBuilt) walks nothing: no
/// document holds the tree, so no node is connected, no tree scope's maps take one - its
/// DocumentFragment is no shadow root - and no step of 7.7 runs.
fn insertedInto(node: *NodeBase, parent: *NodeBase, connected: bool, comptime steps: InsertSteps, around: *const Around) bool {
    if (steps == .parser_detached) {
        invariant.assert(!connected, @src());
        if (node_steps.auditingNow()) invariant.assert(!tree_ordered_map.inScope(parent), @src());
        stepsBeforeInsertion(node, parent, around);
        return false;
    }
    if (isShadowIncludingLeaf(node)) return insertedLeaf(node, parent, connected, around);
    return insertedSubtree(node, parent, connected, around);
}

/// `insertedInto` for a node with a subtree. This function declares the list's buffer and nothing
/// else: runtime safety is off for the declaration only, as for `insert`'s buffer, or ReleaseSafe's
/// 0xAA fill would write 256 bytes for every inserted subtree (the user's approval, 2026-11-06 18:04
/// UTC: "ok to turn off ReleaseSafe's safety around the buffer"). insertedSubtreeWith, which uses
/// it, keeps every check. No byte is read before it is written: DescendantSnapshot reads its first
/// `len` entries alone, and `append` writes an entry before it counts it.
fn insertedSubtree(node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around) bool {
    @setRuntimeSafety(false);
    var inline_nodes: [tree_helpers.snapshot_inline_capacity]*NodeBase = undefined;
    return insertedSubtreeWith(node, parent, connected, around, &inline_nodes);
}

/// `insertedInto` for a node with no child and no shadow root - its own only shadow-including
/// inclusive descendant, and most of what is inserted: no walk and no list.
inline fn insertedLeaf(node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around) bool {
    const attributes: element_data.Attributes = .of(node);
    leafJoins(node, parent, connected, attributes);
    // They change no tree and no attribute.
    stepsBeforeInsertion(node, parent, around);
    runCustomElementInsertionSteps(node);
    return node_steps.runInsertionFor(node, attributes, around.seen);
}

/// `node`, a leaf with `attributes` just linked under `parent`, takes its place in its new tree: its
/// flag and its tree scope's maps.
inline fn leafJoins(node: *NodeBase, parent: *NodeBase, connected: bool, attributes: element_data.Attributes) void {
    if (connected) node.is_connected = true;
    var maps: tree_ordered_map.Subtree = .of(parent);
    maps.joins(node, attributes);
}

/// `node`, a leaf with `attributes` just unlinked from `parent`, gives up its place in the tree it
/// left (`leafJoins`).
inline fn leafLeaves(node: *NodeBase, parent: *NodeBase, attributes: element_data.Attributes) void {
    node.is_connected = false;
    var maps: tree_ordered_map.Subtree = .of(parent);
    maps.leaves(node, attributes);
}

fn insertedSubtreeWith(
    node: *NodeBase,
    parent: *NodeBase,
    connected: bool,
    around: *const Around,
    inline_nodes: *[tree_helpers.snapshot_inline_capacity]*NodeBase,
) bool {
    // The parent's Browser's allocator, looked up once for the list.
    const allocator = parent.allocator();
    var maps: tree_ordered_map.Subtree = .of(parent);
    var descendants: tree_helpers.DescendantSnapshot = .init(inline_nodes);
    defer descendants.deinit(allocator);
    // A list that cannot be made leaves the flags and the maps as whole as one that can.
    var listed = true;
    const audit = node_steps.auditingNow();
    // The nodes before the first that a step is for, which only a Debug build lists.
    var passed_over: usize = 0;
    var due: node_steps.Due(.insertion) = .init(node, connected, false, parent, around.seen);
    var walk = tree_helpers.ShadowIncludingWalk.init(node);
    while (walk.next()) |descendant| {
        if (connected) descendant.is_connected = true;
        const attributes: element_data.Attributes = .of(descendant);
        if (!walk.in_shadow) maps.joins(descendant, attributes);
        if (descendants.len == passed_over and !customElementStepsDue(descendant) and !due.hasStepFor(descendant, attributes)) {
            if (!audit) continue;
            passed_over += 1;
        }
        if (listed) descendants.append(allocator, descendant) catch {
            listed = false;
        };
    }
    stepsBeforeInsertion(node, parent, around);
    if (!listed) {
        // No list past the buffer: the insertion steps over the light tree, in tree order.
        runInsertionStepsRecursive(node);
        return true;
    }
    if (audit) invariant.assert(descendants.stands(node, .inclusive), @src());
    var post_connection_due = false;
    for (descendants.nodes(), 0..) |descendant, i| {
        runCustomElementInsertionSteps(descendant);
        // What is `around` them stands until a step acts.
        if (!node_steps.runInsertionFor(descendant, .of(descendant), if (post_connection_due) null else around.seen)) continue;
        if (audit and i < passed_over) invariant.fail(@src(), "an insertion step was for a node that the walk of the subtree passed over: a release build runs none for it");
        post_connection_due = true;
    }
    return post_connection_due;
}

/// What "insert" does between a node's place in its new tree and step 7.7: it changes no tree.
inline fn stepsBeforeInsertion(node: *NodeBase, parent: *NodeBase, around: *const Around) void {
    // Steps 7.4-7.6: assign a slot for node if parent is a shadow host, signal a slot change for
    // an empty slot parent in a shadow tree, and assign slottables for node's tree when it is a
    // shadow tree that node brings a slot into.
    insertionSlotSteps(node, parent, around);

    // CDP's DOM agents (dom.inspector_probes; one load while none is enabled): Blink's
    // probe::DidInsertDOMNode, after the link and the slot check, before the insertion steps
    // (ContainerNode::InsertNodeVector: mutator, ChildAdded, CheckSlotChangeAfterInserted,
    // DidInsertDOMNode, NotifyNodeInsertedInternal).
    if (inspector_probes.active()) inspector_probes.didInsertDOMNode(node);
}

/// "Remove" steps 7-14 for `node`, just unlinked from `parent`: it and its shadow-including
/// descendants are disconnected, its light subtree leaves its tree scope's maps, the form owners
/// and slots that the removal reaches are reset (8-10), and then `node`'s own removing steps
/// (12-13) and each shadow-including descendant's (14), in shadow-including tree order.
/// `parent_connected` is step 11's isParentConnected.
///
/// One walk of the subtree, as an insertion's (insertedInto): it lists the descendants that step 14
/// runs over, from the first that a step is for. The spec reads them after step 13, `node`'s
/// own steps, so when one of those acted - a removing step that changes the tree says it did - the
/// list is taken again.
///
/// Returns whether a step may have acted: what `around` says stands only when none did.
fn removedFrom(node: *NodeBase, parent: *NodeBase, parent_connected: bool, around: *const Around) bool {
    if (isShadowIncludingLeaf(node)) {
        const attributes: element_data.Attributes = .of(node);
        leafLeaves(node, parent, attributes);
        // They change no tree and no attribute.
        stepsBeforeRemoving(node, parent, around);
        if (!runRemovingStepsFor(node, attributes, parent, parent_connected, around.seen)) return false;
        // Its own steps acted: they may have given it a child.
        runRemovingStepsForDescendants(parent.allocator(), node, parent, parent_connected);
        return true;
    }
    return removedSubtree(node, parent, parent_connected, around);
}

/// `removedFrom` for a node with a subtree. This function declares the list's buffer and nothing
/// else, unfilled as insertedSubtree's is, with its approval and for its reason; removedSubtreeWith,
/// which uses it, keeps every check.
fn removedSubtree(node: *NodeBase, parent: *NodeBase, parent_connected: bool, around: *const Around) bool {
    @setRuntimeSafety(false);
    var inline_nodes: [tree_helpers.snapshot_inline_capacity]*NodeBase = undefined;
    return removedSubtreeWith(node, parent, parent_connected, around, &inline_nodes);
}

fn removedSubtreeWith(
    node: *NodeBase,
    parent: *NodeBase,
    parent_connected: bool,
    around: *const Around,
    inline_nodes: *[tree_helpers.snapshot_inline_capacity]*NodeBase,
) bool {
    const allocator = parent.allocator();
    var maps: tree_ordered_map.Subtree = .of(parent);
    var descendants: tree_helpers.DescendantSnapshot = .init(inline_nodes);
    defer descendants.deinit(allocator);
    // The node is already detached: a list that cannot be made must not skip a flag, a map or a
    // shadow descendant's cleanup.
    var listed = true;
    const audit = node_steps.auditingNow();
    // As insertedSubtreeWith's.
    var passed_over: usize = 0;
    var due: node_steps.Due(.removing) = .init(node, parent.is_connected or parent.node_type == DOCUMENT_NODE, false, null, around.seen);
    var walk = tree_helpers.ShadowIncludingWalk.init(node);
    while (walk.next()) |descendant| {
        descendant.is_connected = false;
        const attributes: element_data.Attributes = .of(descendant);
        if (!walk.in_shadow) maps.leaves(descendant, attributes);
        if (descendant == node) continue;
        if (descendants.len == passed_over and !isCustom(descendant) and !due.hasStepFor(descendant, attributes)) {
            if (!audit) continue;
            passed_over += 1;
        }
        if (listed) descendants.append(allocator, descendant) catch {
            listed = false;
        };
    }
    stepsBeforeRemoving(node, parent, around);
    if (runRemovingStepsFor(node, .of(node), parent, parent_connected, around.seen)) {
        runRemovingStepsForDescendants(allocator, node, parent, parent_connected);
        return true;
    }
    if (!listed) {
        runRemovingStepsUnlisted(node, parent, parent_connected);
        return true;
    }
    if (audit and !descendants.stands(node, .exclusive))
        invariant.fail(@src(), "a removing step changed the subtree of the node it ran for and returned that it did not act: remove step 14 would run over nodes that left it");
    var acted = false;
    for (descendants.nodes(), 0..) |descendant, i| {
        // What is `around` them stands until a step acts.
        if (!runRemovingStepsFor(descendant, .of(descendant), parent, parent_connected, if (acted) null else around.seen)) continue;
        if (audit and i < passed_over) invariant.fail(@src(), "a removing step was for a node that the walk of the subtree passed over: a release build runs none for it");
        acted = true;
    }
    return acted;
}

/// What "remove" does between a node's leaving its old tree and its removing steps: it changes no
/// tree.
inline fn stepsBeforeRemoving(node: *NodeBase, parent: *NodeBase, around: *const Around) void {
    // HTML element removing steps: reset the form owner of the removed subtree, and of the
    // elements whose form attribute named an ID that left the tree (CE2-S1).
    formSubtreeMovedIn(around.seen.form_owners_seen, node, parent, null);

    // Steps 8-10: re-assign node's assigned slot, signal a slot change for an empty slot parent in
    // a shadow tree, and re-assign both trees when node takes a slot out of a shadow tree.
    removingSlotSteps(node, parent, around);
}

/// HTML's element removing steps for a removed form-associated custom
/// element: "reset the form owner" (4.10.18.3), which enqueues its
/// formAssociatedCallback when the owner changes - run among the node's own
/// removing steps, so after the disconnectedCallback remove steps 12 and
/// 14.1 enqueued for it (whatwg/dom 2026-11-10;
/// custom-elements/form-associated/form-associated-callback-order.html,
/// Chrome 157 and Firefox 160). The rest of a removal's form bookkeeping -
/// parser associations, past names, the elements whose form attribute named
/// an ID in the subtree - stays in `formSubtreeMoved`.
fn resetRemovedFormControl(node: *NodeBase) void {
    // A form-associated custom element is a custom one (custom_elements.isFormAssociated).
    if (node.node_type != ELEMENT_NODE or node.element.customElementState() != .custom) return;
    const object = instance_bridge.getInstance(node) orelse return;
    custom_elements.refreshForm(@ptrCast(@alignCast(object)));
}

/// Whether `node` has no shadow-including descendant: no child, and no shadow root (its host flag,
/// dom.shadow_hosts). Most mutations move one such node - a Text, an empty element.
inline fn isShadowIncludingLeaf(node: *const NodeBase) bool {
    return !node.is_shadow_host and @constCast(node).firstChild() == null;
}

/// DOM "add transient registered observers" given `node` and `parent` (the
/// remove algorithm's step 15, the move algorithm's step 17): for each
/// inclusive ancestor of parent, for each of its registered observers whose
/// options["subtree"] is true -
/// 3. "Let source be registered's source if registered is a transient
///    registered observer; otherwise registered." A source here is named by
///    the node that lists it (registered_observer.transient_source), the
///    observer being the same: a transient's own source, else the ancestor.
/// 4. "If node's registered observer list contains a transient registered
///    observer whose source is source, then continue."
/// 5. Append a transient registered observer with source's options and
///    source to node's list; 6. a weak reference to node to the observer's
///    transient node set (observer_registrations.transientAdded);
/// 7. "Append observer to the surrounding agent's pending mutation
///    observers"; 8. "Queue a mutation observer microtask" - so the
///    transient observers go at the next notify even when no record is
///    queued for the observer.
///
/// Steps 3-4 and 7-8 were missing (the older text's "source is registered"):
/// a subtree removed from a removed subtree kept a transient that observe()
/// on the original target did not remove, and with no record queued the
/// transients outlived the next notify
/// (dom/nodes/MutationObserver-transient-registered-observers.window.html;
/// Chrome 157, Firefox 160 and Safari 27.2 pass).
///
/// Only `node` gets one: "queue a mutation record" walks the inclusive
/// ancestors of its target, so a transient observer on the removed subtree's
/// root sees every mutation inside it.
/// Spec: https://dom.spec.whatwg.org/#add-transient-registered-observers
fn createTransientObserversForRemovedNode(node: anytype, parent: anytype) !void {
    // No observer was ever registered on a node of the parent's document: none is on its
    // ancestors to copy (DocumentBits.mutation_observers_seen; lane ins653 D6).
    if (!mutation_observer.observersPossible(@ptrCast(parent))) return;
    const removed: *NodeBase = @ptrCast(node);
    const removed_instance: ?*runtime.Instance = if (instance_bridge.getInstance(removed)) |opaque_ptr|
        @ptrCast(@alignCast(opaque_ptr))
    else
        null;
    var current_ancestor: ?*NodeBase = @ptrCast(parent);
    var visited: usize = 0;
    while (current_ancestor) |ancestor| : (current_ancestor = ancestor.parent_node) {
        // A deep parent: no observer made in the agent means none registered
        // on the rest of the ancestry (mutation_observer.anyObserverMade,
        // as hasInterestedObservers asks it; Blink's and WebKit's
        // hasMutationObserversOfType) - lane crash1 batch 3.
        visited += 1;
        if (visited == mutation_observer.walk_before_asking and !mutation_observer.anyObserverMade(removed)) return;
        // Appending below never touches this list: node is not an ancestor
        // of its old parent.
        var entries = ancestor.registeredObservers();
        while (entries.next()) |registered| {
            // Step 1.
            if (!registered.options.subtree) continue;
            // Step 3.
            const source: *const anyopaque = registered.transient_source orelse @ptrCast(ancestor);
            // Step 4.
            if (hasTransientFrom(removed, registered.observer, source)) continue;
            // Step 5.
            _ = try removed.appendRegisteredObserver(.{
                .observer = registered.observer,
                .observer_generation = registered.observer_generation,
                .options = registered.options,
                .transient_source = source,
            });
            const observer_opaque = @import("handles.zig").mutationObserverToAnyopaque(registered.observer) orelse continue;
            const observer: *runtime.Instance = @ptrCast(@alignCast(observer_opaque));
            if (runtime.SlabAllocator.generationOf(observer) != registered.observer_generation) continue;
            // Step 6.
            if (removed_instance) |instance| {
                @import("observer_registrations.zig").transientAdded(observer, registered.observer_generation, instance);
            }
            // Steps 7-8.
            try mutation_observer.transientObserverAdded(observer, if (removed_instance) |instance| instance.ctx else observer.ctx);
        }
    }
}

/// Step 4's test: whether `node`'s registered observer list has a transient
/// registered observer of `observer` whose source is `source`.
fn hasTransientFrom(node: *NodeBase, observer: anytype, source: *const anyopaque) bool {
    var entries = node.registeredObservers();
    while (entries.next()) |registered| {
        if (registered.transient_source == source and registered.observer == observer) return true;
    }
    return false;
}

/// Helper to get node type from any node-like type
fn getNodeType(node: anytype) u16 {
    return node.node_type;
}

/// Helper to check if node is a Document
fn isDocument(node: anytype) bool {
    return getNodeType(node) == DOCUMENT_NODE;
}

/// Helper to check if node is a DocumentFragment
fn isDocumentFragment(node: anytype) bool {
    return getNodeType(node) == DOCUMENT_FRAGMENT_NODE;
}

/// Helper to check if node is an Element
fn isElement(node: anytype) bool {
    return getNodeType(node) == ELEMENT_NODE;
}

/// Helper to check if node is a DocumentType
fn isDocumentType(node: anytype) bool {
    return getNodeType(node) == DOCUMENT_TYPE_NODE;
}

/// Helper to check if node is a Text node
fn isText(node: anytype) bool {
    // DOM's "Text" interface includes CDATASection in all mutation checks.
    const kind = getNodeType(node);
    return kind == TEXT_NODE or kind == CDATA_SECTION_NODE;
}

/// DOM "queue a tree mutation record" for `target`: each record holds the
/// nodes itself and makes its NodeLists only when script reads one
/// (impls/MutationRecord.zig; lane nodeholds). Two NodeLists used to be built
/// here per mutation, shared by every observer's record and never freed
/// unless script read them.
///
/// Spec: https://dom.spec.whatwg.org/#queue-a-tree-mutation-record
///
/// A target whose document never had an observer registered on one of its nodes makes no call at
/// all (DocumentBits.mutation_observers_seen).
inline fn queueTreeMutationRecord(
    target: anytype,
    added_nodes: []const *NodeBase,
    removed_nodes: []const *NodeBase,
    previous_sibling: ?*NodeBase,
    next_sibling: ?*NodeBase,
) void {
    if (!mutation_observer.observersPossible(@ptrCast(target))) return;
    // What step 1 asserts, answered instead: a mutation of no node is none.
    if (added_nodes.len == 0 and removed_nodes.len == 0) return;
    // Out of memory: a record that cannot be made is skipped.
    mutation_observer.queueTreeMutationRecord(@ptrCast(target), added_nodes, removed_nodes, previous_sibling, next_sibling) catch {};
}

/// Helper to check if node is a CharacterData node
fn isCharacterData(node: anytype) bool {
    const node_type = getNodeType(node);
    return node_type == TEXT_NODE or
        node_type == COMMENT_NODE or
        node_type == CDATA_SECTION_NODE or
        node_type == PROCESSING_INSTRUCTION_NODE;
}

/// The flags of `document`, a node document `nodeDocument` answered (NodeBase.DocumentBits):
/// read from its own NodeBase, with no lookup of its Document state. Until a live range or a
/// NodeIterator was ever registered with it, the steps that walk them have nothing to find (lane
/// ins653 D6, [ruling ins653-8]; Blink's Document::NodeWillBeRemoved tests its sets the same
/// way). An instance that is no Document answers every bit set, so the walks run as before.
inline fn documentBitsOf(document: *const runtime.Instance) NodeBase.DocumentBits {
    const base = node_base.ofState(document.state);
    if (base.node_type != DOCUMENT_NODE) return .{ .mutation_observers_seen = true, .live_ranges_seen = true, .node_iterators_seen = true };
    return base.documentBits().*;
}

/// Check if a doctype is following a given child in parent
fn isDoctypeFollowing(parent: *NodeBase, child: ?*NodeBase) bool {
    const c = child orelse return false;
    if (c.parent_node != parent) return false;

    // Check all siblings after child
    var sibling = c.next_sibling;
    while (sibling) |s| : (sibling = s.next_sibling) {
        if (isDocumentType(s)) return true;
    }

    return false;
}

/// Check if an element is preceding a given child in parent
fn isElementPreceding(parent: *NodeBase, child: ?*NodeBase) bool {
    if (child == null) {
        // If child is null, check if parent has any element children
        var children = parent.children();
        while (children.next()) |node| {
            if (isElement(node)) return true;
        }
        return false;
    }

    if (child.?.parent_node != parent) return false;

    // Check all siblings before child
    var sibling = child.?.previousSibling();
    while (sibling) |s| : (sibling = s.previousSibling()) {
        if (isElement(s)) return true;
    }

    return false;
}

/// Count element children of a node
fn countElementChildren(node: anytype) usize {
    var count: usize = 0;
    var children = node.children();
    while (children.next()) |child| {
        if (isElement(child)) count += 1;
    }
    return count;
}

/// Check if node has a Text child
fn hasTextChild(node: anytype) bool {
    var children = node.children();
    while (children.next()) |child| {
        if (isText(child)) return true;
    }
    return false;
}

/// Check if parent has a doctype child
fn hasDoctypeChild(parent: anytype) bool {
    var children = parent.children();
    while (children.next()) |child| {
        if (isDocumentType(child)) return true;
    }
    return false;
}

/// Whether `parent` has a doctype child other than `exclude`.
fn hasDoctypeChildOtherThan(parent: anytype, exclude: anytype) bool {
    var children = parent.children();
    while (children.next()) |child| {
        if (child == exclude) continue;
        if (isDocumentType(child)) return true;
    }
    return false;
}

/// Check if parent has an element child (optionally excluding one node)
fn hasElementChild(parent: *NodeBase, exclude: ?*NodeBase) bool {
    var children = parent.children();
    while (children.next()) |child| {
        if (exclude) |ex| {
            if (child == ex) continue;
        }
        if (isElement(child)) return true;
    }
    return false;
}

/// DOM §4.2.3 - Ensure pre-insert validity, given node, parent, child, and childrenToExclude, here « »
/// Spec: https://dom.spec.whatwg.org/#concept-node-ensure-pre-insertion-validity
///
/// Steps:
/// 1. If parent is not a Document, DocumentFragment, or Element node, then throw a HierarchyRequestError
/// 2. If node is a host-including inclusive ancestor of parent, then throw a HierarchyRequestError
/// 3. If child is non-null and its parent is not parent, then throw a NotFoundError
/// 4. If node is not a DocumentFragment, DocumentType, Element, or CharacterData node, then throw a HierarchyRequestError
/// 5. If parent is not a document: a doctype throws a HierarchyRequestError, and any other node returns
/// 6. If node is a Text node, then throw a HierarchyRequestError
/// 7. If node is a CharacterData node, then return
/// 8. If node is a DocumentFragment node: more than one element child or a Text node child throws a HierarchyRequestError, and no
///    element child returns
/// 9. If node is a DocumentFragment or Element node: throw a HierarchyRequestError if parent has an element child that
///    childrenToExclude does not contain, a doctype is following child, or child is a doctype that childrenToExclude does not
///    contain; return
/// 10. Assert: node is a doctype
/// 11. Throw a HierarchyRequestError if parent has a doctype child that childrenToExclude does not contain, an element is
///     preceding child, or child is null and parent has an element child that childrenToExclude does not contain
pub fn ensurePreInsertValidity(
    node: anytype,
    parent: anytype,
    child: anytype,
) DOMException!void {
    return ensurePreInsertValidityExcluding(node, parent, child, .none);
}

/// replaceChildren step 2 excludes the children that step 3 will remove.
/// Rule 2: newer spec, browsers lagging (whatwg/dom ea2a74edc2 / #1487,
/// WPT #61154, with Gecko/WebKit implementer interest).
pub fn ensureReplaceChildrenValidity(node: anytype, parent: anytype) DOMException!void {
    return ensurePreInsertValidityExcluding(node, parent, @as(?*NodeBase, null), .parent_children);
}

/// Why a node cannot stand where it is to stand.
const Refusal = enum { childless_parent, ancestor, no_child_kind, not_of_a_document, doctype, many_for_a_document, second_element, second_doctype, documents_order, another_tree, unmovable, given_another_place };

noinline fn refuse(why: Refusal) error{HierarchyRequestError} {
    return switch (why) {
        inline else => |refusal| runtime.exception_text.fail(error.HierarchyRequestError, switch (refusal) {
            .childless_parent => "This node has no children: an element, a document or a fragment has.",
            .ancestor => "The new child is the parent or one of its ancestors.",
            .no_child_kind => "A node of this kind cannot be a child.",
            .not_of_a_document => "A node of this kind cannot be a child of a document.",
            .doctype => "A doctype can be a child of a document only.",
            .many_for_a_document => "The fragment has text or more than one element in it, and a document has neither.",
            .second_element => "A document has one element at most, and this one has it.",
            .second_doctype => "A document has one doctype at most, and this one has it.",
            .documents_order => "A document's doctype comes before its element.",
            .another_tree => "A node is moved within its own tree, and the new parent is in another one.",
            .unmovable => "A node of this kind cannot be moved.",
            .given_another_place => "A handler of a frame that is moved gave the node another place first.",
        }),
    };
}

const ExcludedChildren = enum { none, parent_children };

/// A comptime choice: ordinary pre-insert retains its existing checks and
/// pays no runtime cost for replaceChildren's excluded list.
fn ensurePreInsertValidityExcluding(node: anytype, parent: anytype, child: anytype, comptime excluded: ExcludedChildren) DOMException!void {
    // Step 1: Check parent is Document, DocumentFragment, or Element
    if (!isDocument(parent) and !isDocumentFragment(parent) and !isElement(parent)) {
        return refuse(.childless_parent);
    }

    // Step 2: Check node is not host-including inclusive ancestor of parent
    if (isHostIncludingInclusiveAncestor(node, parent)) {
        return refuse(.ancestor);
    }

    // Step 3: If child is non-null, check child's parent is parent
    if (child) |c| {
        if (c.parent_node != parent) {
            return runtime.exception_text.fail(error.NotFoundError, "The node before which the new one is to be inserted is not a child of this node.");
        }
    }

    // Step 4: Check node is valid type
    if (!isDocumentFragment(node) and !isDocumentType(node) and
        !isElement(node) and !isCharacterData(node))
    {
        return refuse(.no_child_kind);
    }

    // Steps 5-7: doctype only under Document; Text (including CDATA) never under it.
    if (isText(node) and isDocument(parent)) {
        return refuse(.not_of_a_document);
    }
    if (isDocumentType(node) and !isDocument(parent)) {
        return refuse(.doctype);
    }

    // Steps 8-11: Document-specific checks.
    if (isDocument(parent)) {
        if (isDocumentFragment(node)) {
            // Step 8: validate the fragment itself; its own children are not excluded.
            const element_count = countElementChildren(node);

            if (element_count > 1 or hasTextChild(node)) {
                return refuse(.many_for_a_document);
            }

            if (element_count == 1) {
                if (excluded == .none and hasElementChild(parent, null)) return refuse(.second_element);
                if (isDoctypeFollowing(parent, child) or (excluded == .none and child != null and isDocumentType(child.?))) return refuse(.documents_order);
            }
        } else if (isElement(node)) {
            // Step 9: no other element or following doctype.
            if (excluded == .none and hasElementChild(parent, null)) return refuse(.second_element);
            if (isDoctypeFollowing(parent, child) or (excluded == .none and child != null and isDocumentType(child.?))) return refuse(.documents_order);
        } else if (isDocumentType(node)) {
            // Steps 10-11: no other doctype or preceding element.
            if (excluded == .none and hasDoctypeChild(parent)) return refuse(.second_doctype);
            if (excluded == .none and (isElementPreceding(parent, child) or (child == null and hasElementChild(parent, null)))) return refuse(.documents_order);
        }
    }
}

/// DOM §4.2.3 - Pre-insert
/// Spec: https://dom.spec.whatwg.org/#concept-node-pre-insert
///
/// Steps:
/// 1. Ensure pre-insert validity given node, parent, child, and « »
/// 2. Let referenceChild be child
/// 3. If referenceChild is node, then set referenceChild to node's next sibling
/// 4. Insert node into parent before referenceChild
/// 5. Return node
pub fn preInsert(
    node: anytype,
    parent: anytype,
    child: anytype,
) DOMException!@TypeOf(node) {
    // Step 1: Ensure pre-insert validity given node, parent, child, and « »
    try ensurePreInsertValidity(node, parent, child);

    // Step 2: Let referenceChild be child
    // Step 3: If referenceChild is node, set to node's next sibling
    const referenceChild = if (child != null and child.? == node) node.next_sibling else child;

    // Step 4: Insert node into parent before referenceChild
    try insert(node, parent, referenceChild, false);

    // Step 5: Return node
    return node;
}

/// DOM §4.2.3 - Insert
/// Spec: https://dom.spec.whatwg.org/#concept-node-insert
///
/// This is the core insertion algorithm. It handles:
/// - DocumentFragment unwrapping
/// - Live range updates
/// - Node adoption
/// - Shadow DOM slot assignment
/// - Insertion steps callbacks
/// - Mutation observer notifications
///
/// This function declares step 1's stack buffer and nothing else. ReleaseSafe
/// writes 0xAA over an `undefined` buffer where it is declared: 2 KB on every
/// insert, 1.7% of dom.insert-remove and 2.0% of dom.inner-html-set (lane perf2,
/// batch 3, MEASURED). Runtime safety is off for this declaration only - the
/// user's approval, 2026-11-06 18:04 UTC ("ok to turn off ReleaseSafe's safety
/// around the buffer"): insertWith, which runs the algorithm on the buffer,
/// keeps every check (@setRuntimeSafety is lexically scoped, so a callee keeps
/// its own, inlined or not).
pub fn insert(
    node: anytype,
    parent: anytype,
    child: anytype,
    suppress_observers: bool,
) DOMException!void {
    @setRuntimeSafety(false);
    var nodes_buf: [256]*NodeBase = undefined;
    return insertWith(&nodes_buf, node, parent, child, suppress_observers, .all);
}

/// Which of "insert"'s per-node steps run.
const InsertSteps = enum {
    /// Every step (DOM 4.2.3 "insert").
    all,
    /// "Clone a node" step 4 for a copy and a parent the clone made ([ruling ins653-7]): every
    /// step but adopt (7.1) and the tree mutation record (8), which do nothing there - see
    /// appendClonedChild.
    cloned_child,
    /// `cloned_child` in a tree no document holds, whose clone runs the parent's children changed
    /// steps itself, once for all the children it gives the parent - see DetachedCopies.
    cloned_detached,
    /// The fast fragment parser's build of a tree no document holds ([rulings parse1-8,
    /// parse1-9]): every step but 7.7's custom element and insertion steps, which do nothing
    /// for the nodes it makes there - see appendParserBuilt.
    parser_detached,

    /// "Clone a node" step 4 for a copy and a parent the clone made.
    inline fn cloned(comptime self: InsertSteps) bool {
        return self == .cloned_child or self == .cloned_detached;
    }
};

/// DOM "append" (pre-insert before null, which cannot throw here) of `node` - an HTML
/// element or Text node the fast fragment parser (html_core.parser.fast_fragment) just made -
/// to `parent`, a node of the DocumentFragment it is building, which no document holds and
/// no script has seen. Every step of "insert" runs except 7.7: the custom element steps
/// (7.7.1-7.7.2) and the insertion steps (7.7.3) for the shadow-including inclusive
/// descendants of `node`. They do nothing here, so skipping them is not observable:
/// - 7.7.1-7.7.2 act only when the node is connected.
/// - 7.7.3: the R2 audit of every registered hook (lane parse1, 2026-12-20). For the kinds
///   the fast parser makes (`fast_parser_audited_kinds`), each insertion hook returns at its
///   first test while the node is disconnected - the generic ones (resource_loading,
///   autofocus, link-expect, nonce, SMIL) test is_connected first - and the hooks that act
///   on a disconnected node are keyed on kinds the fast parser never makes: track, select,
///   option, details, media (and a child of one), selectedcontent and picture. Two of the kinds it makes declare steps of their
///   own (GitHub #1972): an img's are for a picture parent, and an input's for an Image Button, which the fast parser does not
///   make, and for a checked Radio Button that a document or a form holds, which nothing in a new fragment is. (A content run, whose target may
///   be in a form of a template's contents, has no Radio Button.)
/// An element with a custom element's name is an HTMLElement or an HTMLUnknownElement, for which no hook acts.
/// The steps run once, for the whole subtree, when the fragment's children are inserted in
/// their target (replace all / pre-insert of the fragment: insert step 7.7 over each child's
/// shadow-including inclusive descendants), as they do for the full parser's tree.
pub fn appendParserBuilt(node: *NodeBase, parent: *NodeBase) DOMException!void {
    invariant.assert(!parent.is_connected and parent.node_type != DOCUMENT_NODE, @src());
    var nodes_buf: [1]*NodeBase = undefined;
    return insertWithBuffer(&nodes_buf, node, parent, null, false, .parser_detached);
}

/// The element kinds appendParserBuilt was audited for (the R2 audit above): a kind the fast
/// fragment parser starts to make must be audited against every insertion hook and added
/// here, or its test (tests/html/parse1_fast_fragment_test.zig) fails. The steps dispatched by
/// kind hold the audit to the steps as they are (lane ins653): for every kind listed here, and
/// Text, tests/dom/ins653_node_steps_test.zig checks that no insertion or removing step the kind declares does anything for it
/// there, that it declares no children changed step, and that no generic one passes its filter in a detached tree
/// (node_steps.genericMayActDetached).
///
/// forgetUnnotifiedChildren rests on the same list ([ruling parse1-14], GitHub #677): each
/// removing step returns at its first test for these kinds and Text, removed from a
/// DocumentFragment that is not connected - the generic ones (focus, fullscreen, popover,
/// pointer states, transitions, SMIL) find no state a node made by the parser this call
/// could have, and the rest are keyed on kinds the fast parser never makes (track, media,
/// select, option, selectedcontent, picture's img and source, base, iframe, frame, embed,
/// object, link, meta, style, script, title, dialog, use, a processing instruction) - and
/// each children changed step returns for a DocumentFragment parent. A new kind is audited
/// against both. (An img's removing steps are for a picture it was in, not for a DocumentFragment.)
///
/// The table kinds (lane parse2, [ruling parse2-14]): HTMLTableElement, HTMLTableSectionElement,
/// HTMLTableRowElement and HTMLTableCellElement register no insertion, removing or
/// children-changed step; every hook that acts on a disconnected node is keyed on another
/// kind, and the generic ones test is_connected first.
pub const fast_parser_audited_kinds = [_][]const u8{
    "address", "article", "aside", "blockquote", "div",     "figcaption", "figure", "footer",
    "header",  "hgroup",  "main",  "nav",        "section", "li",         "dd",     "dt",
    "p",       "h1",      "h2",    "h3",         "h4",      "h5",         "h6",     "a",
    "abbr",    "b",       "bdi",   "bdo",        "cite",    "code",       "data",   "dfn",
    "em",      "i",       "kbd",   "mark",       "q",       "s",          "samp",   "small",
    "span",    "strong",  "sub",   "sup",        "time",    "u",          "var",    "ul",
    "ol",      "dl",      "br",    "wbr",        "hr",      "table",      "tbody",  "thead",
    "tfoot",   "tr",      "td",    "th",         "label",   "button",     "input",  "img",
};

/// DOM "clone a node" step 4 - "if parent is non-null, then append copy to parent" - for a copy
/// and a parent both made by the clone that runs: a child's copy appended to its parent's copy
/// (step 5), or to the copy of a clonable shadow root (step 6) ([ruling ins653-7]). "Append" is
/// "pre-insert" before null: pre-insert validity, then "insert". Three of those steps cannot act
/// on two nodes no script has seen and no tree holds, and do not run:
/// - Pre-insert validity (pre-insert step 1): copy is a leaf - clone step 4 runs before step 5
///   copies its children - copied from a child of the node parent was copied from, and that tree
///   passed the same checks.
/// - Adopt (insert step 7.1): copy has no parent (adopt step 2) and was created in parent's node
///   document (adopt step 3: "if document is not oldDocument").
/// - The tree mutation record (insert step 8): no observer is registered on parent or its
///   inclusive ancestors - the copies the clone made, up to its root, which has no parent or one
///   that `clonedChildrenAppendDirectly` found unobserved - because no script runs while a clone
///   runs. A custom element is created with the synchronous custom elements flag unset ("clone a
///   single node" step 2.1, "create an element" step 6.2: an upgrade reaction is enqueued, and it
///   runs when cloneNode's [CEReactions] scope ends), a copied attribute's change steps queue
///   their work, and no cloning step runs script.
/// Every other step of "insert" runs: the link, the refcount holds, the style tree version, the
/// tree's maps, connectedness (a document's copy has connected children), the slot steps, the
/// insertion steps by kind, the form owner, children changed, post-connection. A Debug build -
/// the unit tests and the bug-finding runner - asserts each premise (assertClonedChildPremises),
/// and a test counts that this path ran (`cloned_appends`).
///
/// WebKit's clone does less (ContainerNode::cloneChildNodes links each copy, runs
/// notifyChildNodeInserted, and sends ONE childrenChanged per parent, Source::Clone); Blink
/// appends with the full AppendChild (ContainerNode::CloneChildNodesFrom), Gecko with
/// AppendChildTo(aNotify = true). Crane keeps every step that can act - the spec's children
/// changed per append included - and drops only the three that cannot.
pub fn appendClonedChild(copy: *NodeBase, parent: *NodeBase) DOMException!void {
    if (builtin.mode == .debug) assertClonedChildPremises(copy, parent);
    if (builtin.is_test) cloned_appends.ran();
    var nodes_buf: [1]*NodeBase = undefined;
    return insertWithBuffer(&nodes_buf, copy, parent, null, false, .cloned_child);
}

/// The clone's own append, for copies in a tree no document holds and no tree scope's maps cover:
/// what a clone reads once for all of them, and what is left of "insert" for each - the link, and
/// the steps `copy`'s kind declares for its insertion or its parent's for a child's
/// (`appendWithSteps`). Every other step of 7.4-7.7 and 10-12 is for a node in a document or a
/// shadow tree. Step 9 is run after the parent's last child (`childrenCopied`), and the tree
/// version moves once, at the clone's end (`end`). Blink's ContainerNode::CloneChildNodesFrom
/// appends each copy with the whole of AppendChild; WebKit's ContainerNode::cloneChildNodesImpl
/// links it and runs notifyChildNodeInserted, whose work is for a connected parent too, and tells
/// the parent of its children once.
///
/// A Debug build runs the insertion steps' dispatch for a copy that skips them, and fails if one
/// acts; the links are checked once, after the clone (dom.node_copy.linksAgree).
pub const DetachedCopies = struct {
    counts: *refcount.DocumentCounts,
    /// Whether the document has ever kept a form owner (NodeBase.DocumentBits.form_owners_seen):
    /// a clone keeps none.
    form_owners_seen: bool,
    /// Whether some generic children changed step may be for a parent in a detached tree.
    generic_children_changed: bool,
    /// Whether a copy was linked with steps, which may have changed the copied tree.
    steps_ran: bool = false,

    const Traits = node_steps.CopyTraits;

    /// For the nodes made in `document` that come under `root`, a node script may have; null where a DOM agent
    /// may have given it to a client, whom it tells of them, and where `ofNew` is.
    pub fn of(root: *NodeBase, document: *runtime.Instance) ?DetachedCopies {
        return if (inspector_probes.active()) null else ofNew(root, document);
    }

    /// For the copies of the descendants of `root`'s source, made in `document`, whose copy is
    /// `root`, made just now: no client was given it, so no agent tells of what comes under it
    /// (inspector_probes.recordsNewNodes, which their node_copy.Destination has asked). And for a
    /// caller that tells the agents of `root`'s new children itself, when all are linked
    /// (`tellAgents`). Null where appendClonedChild links them: a copy with a place in a document
    /// or in a tree scope (a document's own copy, a root given a connected parent), an insertion
    /// step that may be for any detached node.
    pub fn ofNew(root: *NodeBase, document: *runtime.Instance) ?DetachedCopies {
        if (root.is_connected or root.node_type == DOCUMENT_NODE) return null;
        const named = root.documentBase() orelse return null;
        if (named.registeredInstance() != document or tree_ordered_map.inScope(root)) return null;
        const due: node_steps.Due(.insertion) = .init(root, false, false, null, null);
        if (due.generic) return null;
        return .{
            .counts = refcount.documentCounts(document) orelse return null,
            .form_owners_seen = named.documentBits().form_owners_seen,
            .generic_children_changed = node_steps.childrenChangedMayActDetached(root),
        };
    }

    /// `ofNew` for copies that no step of their kinds is for, asked before the first is made, in the document whose node is
    /// `document` and whose counts are `counts`: null where a generic step may be for one of them that no document holds.
    pub fn ofPlain(document: *NodeBase, counts: *refcount.DocumentCounts) ?DetachedCopies {
        const seen = document.documentBitsConst();
        const due: node_steps.Due(.insertion) = .init(document, false, false, null, seen);
        if (due.generic or node_steps.childrenChangedMayActDetached(document)) return null;
        return .{ .counts = counts, .form_owners_seen = seen.form_owners_seen, .generic_children_changed = false };
    }

    /// What `parent`, a copy whose children are linked next, has steps for: a shadow host's
    /// children are assigned to slots, which is `appendWithSteps`'s too.
    pub inline fn traitsOf(parent: *const NodeBase) Traits {
        var traits: Traits = .of(node_steps.ofInstance(parent.instance()));
        if (parent.is_shadow_host) traits.child_insertion = true;
        return traits;
    }

    /// Whether `append` links a copy whose kind has `copy` under a parent that has `parent`.
    pub inline fn appendsPlain(copy: Traits, parent: Traits) bool {
        return !copy.insertion and !parent.child_insertion;
    }

    /// Link `copy`, a copy no step is for (`appendsPlain`), after `parent`'s other children.
    pub inline fn append(self: *const DetachedCopies, copy: *NodeBase, parent: *NodeBase) void {
        if (builtin.is_test) cloned_appends.ran();
        parent.linkLast(copy);
        refcount.linkCopy(copy, parent, self.counts);
        joinedTree(copy, parent);
        if (node_steps.auditingNow()) {
            invariant.assert(!parent.is_connected and copy.documentWordEquals(parent), @src());
            insertionSlotSteps(copy, parent, &.of(parent));
            // It answers for a post-connection step too, which runs for a connected node alone.
            const post = if (node_steps.of(copy)) |steps| steps.post_connection != null else false;
            invariant.assert(!node_steps.runInsertion(copy) or post, @src());
        }
        if (self.form_owners_seen or node_steps.auditingNow()) formSubtreeMoved(copy, null, parent);
    }

    /// `append` for a copy that a step of its kind, or of its parent's, is for.
    pub noinline fn appendWithSteps(self: *DetachedCopies, copy: *NodeBase, parent: *NodeBase) DOMException!void {
        if (builtin.is_test) cloned_appends.ran();
        self.steps_ran = true;
        const each = if (node_steps.of(parent)) |steps| steps.children_changed_in_clone == .each_insertion else false;
        var nodes_buf: [1]*NodeBase = undefined;
        if (each) return insertWithBuffer(&nodes_buf, copy, parent, null, false, .cloned_child);
        return insertWithBuffer(&nodes_buf, copy, parent, null, false, .cloned_detached);
    }

    /// DOM "insert" step 9 for `parent`, a copy that has its last child: the children changed
    /// steps, once for all of them (node_steps.InClone says why that is the same). Nothing where
    /// they ran after each child, and nothing is called where no step can be for `parent` - which
    /// a Debug build holds them to.
    pub inline fn childrenCopied(self: *const DetachedCopies, parent: *NodeBase, traits: Traits) void {
        if (self.generic_children_changed or traits.children_changed or node_steps.auditingNow()) childrenChangedOnce(self, parent, traits);
    }

    noinline fn childrenChangedOnce(self: *const DetachedCopies, parent: *NodeBase, traits: Traits) void {
        if (node_steps.of(parent)) |steps| if (steps.children_changed_in_clone == .each_insertion) return;
        const acted = node_steps.runChildrenChanged(parent, .inserted);
        if (builtin.mode == .debug) invariant.assert(!acted or self.generic_children_changed or traits.children_changed, @src());
    }

    /// The clone is done, or failed, with `root` its copy: the tree version's move for its links
    /// (refcount.copiesLinked).
    pub fn end(self: *const DetachedCopies, root: *NodeBase) void {
        const last = root.lastChild() orelse return;
        refcount.copiesLinked(root, self.counts);
        // A document whose styles were read counts the version moves that cannot reach them.
        const document = root.documentBase() orelse return;
        if (document.documentBits().styles_read) style_engine.childListChanged(root, last, last.previousSibling(), null, true);
    }

    /// CDP's DOM agents, of which one is enabled, hear of `child`, one of `root`'s new children, as when "insert" links it:
    /// what they are told says nothing of the siblings after it, so it is the same once those are linked too.
    pub fn tellAgents(_: *const DetachedCopies, child: *NodeBase) void {
        inspector_probes.didInsertDOMNode(child);
    }

    /// A list that could not be made whole: the copies `root` was given after `last`, its last child before them, go as they
    /// came. Nobody has seen one, and the tree version has not moved for them (`end`). What they owe their document and
    /// Browser is given before (dom.node_copy Destination.settle), since each is freed here.
    pub fn takeBack(_: *const DetachedCopies, root: *NodeBase, last: ?*NodeBase) void {
        while (root.lastChild()) |copy| {
            if (copy == last) return;
            root.unlinkChild(copy);
            refcount.unlinkForTeardown(copy);
            leftTree(copy, root);
            @import("node_creation.zig").destroyUninserted(copy.instance());
        }
    }
};

/// Whether "clone a node" may append the copies of `root`'s descendants with appendClonedChild:
/// `parent` is the parent the clone's caller gave its root's copy (null for none). The copies
/// below the root are appended to copies, so the only tree a record of theirs could reach beyond
/// the clone's own nodes is the given parent's: a parent an observer watches (no caller gives one
/// today - a template copy's contents and a selectedcontent's scratch fragment are new) makes the
/// whole clone take the full append.
pub fn clonedChildrenAppendDirectly(parent: ?*NodeBase) bool {
    const given = parent orelse return true;
    return !mutation_observer.hasInterestedObservers(given, .child_list, null, null);
}

/// appendClonedChild's premises, each a step of "append" that would do nothing.
fn assertClonedChildPremises(copy: *NodeBase, parent: *NodeBase) void {
    // copy is a leaf, not a fragment whose children "insert" would take, and pre-insert validity holds. Of a template's copy
    // its second step would climb from parent to the top of every host above it, for each template of a nest: the copy is
    // above nothing, for its contents are empty.
    invariant.assert(copy.node_type != DOCUMENT_FRAGMENT_NODE and copy.firstChild() == null and !copy.is_shadow_host, @src());
    if (hostsTemplateContents(copy)) {
        const contents = template_contents.contentOf(instanceOfNode(copy).?).?;
        invariant.assert(parent.node_type != DOCUMENT_NODE and instance_bridge.getNodeBase(contents).?.firstChild() == null, @src());
    } else ensurePreInsertValidity(copy, parent, @as(?*NodeBase, null)) catch
        invariant.fail(@src(), "a clone's copy fails pre-insert validity in the copy of its parent");
    // Adopt does nothing: no parent to remove copy from, and its node document is parent's.
    invariant.assert(copy.parent_node == null, @src());
    if (parent.getNodeDocument()) |document| invariant.assert(copy.documentBase() == document, @src());
    // No observer would take the record.
    invariant.assert(!mutation_observer.hasInterestedObservers(parent, .child_list, null, null), @src());
}

/// A test's count of appendClonedChild's appends: the counter that shows the path ran ([ruling
/// ins653-7]). It exists in test builds only: a build that is not a test has neither the variable
/// nor the add.
pub const cloned_appends = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: hook.Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    inline fn ran() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {};

fn insertWith(
    nodes_buf: *[256]*NodeBase,
    node: anytype,
    parent: anytype,
    child: anytype,
    suppress_observers: bool,
    comptime steps: InsertSteps,
) DOMException!void {
    return insertWithBuffer(nodes_buf, node, parent, child, suppress_observers, steps);
}

fn insertWithBuffer(
    nodes_buf: anytype,
    node: anytype,
    parent: anytype,
    child: anytype,
    suppress_observers: bool,
    comptime steps: InsertSteps,
) DOMException!void {
    // Step 1: Let nodes be node's children if node is DocumentFragment, otherwise « node »
    //
    // A COPY, read off the fragment's links before step 4.1 takes its
    // children out (it was once a slice into a child list step 4.1 shrank:
    // `el.append("A","B","C","D","E")` read freed memory). The copy goes to
    // `nodes_buf` (insert's) or, past 256, to the heap.
    const parent_node: *NodeBase = @ptrCast(parent);
    var nodes_heap: ?[]*NodeBase = null;
    defer if (nodes_heap) |heap| parent_node.allocator().free(heap);
    var nodes: []*NodeBase = undefined;
    var nodes_count: usize = 0;

    if (isDocumentFragment(node)) {
        nodes = copyChildren(parent_node.allocator(), node, nodes_buf) catch return error.OutOfMemory;
        nodes_count = nodes.len;
        if (nodes_count > nodes_buf.len) nodes_heap = nodes;
    } else {
        nodes_buf[0] = node;
        nodes = nodes_buf[0..1];
        nodes_count = 1;
    }

    // Step 2: Let count be nodes's size
    const count = nodes_count;

    // Step 3: If count is 0, then return
    if (count == 0) return;

    // Every node moved here is held from its removal to its link (refcount
    // step 7's prerequisite (b); WebKit's insertBefore holds the NodeVector
    // of Ref<Node> collectChildrenAndRemoveFromOldParent returned): each
    // removal below keeps its remover's hold, and the node's link in step
    // 7.3 ends it. A node an error leaves unlinked ends it here.
    var linked: usize = 0;
    // (The children of a fragment that has a frame in it which is still to leave: `leavingBelow`.)
    var held: []const *NodeBase = &.{};
    // The fragment whose children go straight to `parent` in step 7 (refcount.passChild).
    var passing: ?*NodeBase = null;
    defer for (held) |n| refcount.holderDeref(n);
    errdefer for (nodes[linked..nodes_count]) |n| {
        // A fragment's child step 4.1 took out and no step 7.3 linked is out
        // of every tree now: the counts decide it once its remover's hold
        // ends (refcount step 7).
        refcount.endRemovalHold(n);
    };

    // Step 4: If node is a DocumentFragment node:
    if (isDocumentFragment(node)) {
        // Step 4.1: Remove its children with suppress observers flag set.
        // Moves, not removals: each child is linked into `parent` in step
        // 7.3 (removeHeldMoving), and its remover's hold keeps it until its
        // link or the errdefer above. A fragment no script has reached, built
        // by the fast fragment parser for this insertion, lets them go with
        // the unlink alone: every other step of "remove" does nothing there
        // (forgetUnnotifiedChildren; GitHub #677).
        const fragment: *NodeBase = @ptrCast(node);
        if (fragment.fragmentBits().holds_unnotified_children) {
            const into: Around = .of(parent_node);
            if (!inspector_probes.active() and into.isNamedBy(fragment) and into.shared() != null) {
                assertUnseenFragment(fragment);
                fragment.fragmentBits().holds_unnotified_children = false;
                passing = fragment;
            } else forgetUnnotifiedChildren(fragment, nodes[0..nodes_count]);
        } else if (leavingBelow(fragment)) {
            // Its handlers run as the children go, and may take some of them out before their turn.
            held = nodes[0..nodes_count];
            for (held) |n| refcount.holderRef(n);
            for (held) |n| if (n.parent_node == fragment) try removeHeldMoving(n, true, .kept);
        } else {
            const unheard: Unheard = .begin(fragment);
            defer unheard.end();
            for (nodes[0..nodes_count]) |child_node| {
                try removeHeldMoving(child_node, true, .kept);
            }
        }

        // Step 4.2: Queue a tree mutation record for node
        // addedNodes is empty, removedNodes is the children that were removed
        queueTreeMutationRecord(
            node,
            &[_]*NodeBase{},
            nodes[0..nodes_count],
            null,
            null,
        );
        // What the handlers changed is looked at as for a node that comes from another place, below.
        for (held) |n| try askAgain(n, parent_node, if (child) |reference| @ptrCast(reference) else null);
    }

    // A node with a frame in it that comes from another place leaves that first, before anything here is asked for or written: the handlers of the frame's
    // documents run then, and may change any of it (askAgain).
    if (nodes_count == 1 and !steps.cloned() and isHeardLeaving(nodes[0])) {
        const moved = nodes[0];
        if (Around.of(parent_node).document) |document| try adoptHeld(moved, document) else try removeHeld(moved, false);
        try askAgain(moved, parent_node, if (child) |reference| @ptrCast(reference) else null);
    }

    // What the steps below ask of parent's node document, read once (Around).
    var around: Around = .of(parent_node);

    // Step 5: If child is non-null, update live ranges: for each live range
    // whose start/end node is parent and offset > child's index, increase
    // the offset by count.
    if (child) |c| if (around.seen.live_ranges_seen) runLiveRangeInsertSteps(parent_node, @ptrCast(c), count);

    // Step 6: Let previousSibling be child's previous sibling or parent's last child if child is null
    const previousSibling: ?*NodeBase = if (child) |c| c.previousSibling() else parent.lastChild();

    // Whether steps 10-12 have a node to look for (node_steps.runInsertion).
    var post_connection_due = false;
    // What parent has to say of its styles, asked once for all of several nodes, and again when something may have changed it.
    const several = count > 1;
    var styles: ?style_engine.ChildList = if (several) stylesOf(parent_node, &around) else null;

    // Step 7: For each node in nodes, in tree order:
    for (nodes[0..count]) |n| {
        // Step 7.1: "Adopt node into parent's node document." A document is
        // its own node document.
        //
        // Adopting is ALSO what takes node out of its old parent (adopt step
        // 2), so it can never be skipped. It used to be, whenever the
        // parent's NodeBase had no owner document - true of every node made
        // through the DOM API that had not yet been inside a document, a
        // DocumentFragment above all - and the node was then linked into its
        // new parent while its old parent still listed it: the old parent's
        // first child became the moved node and the rest of its children
        // fell off the list. Emptying an element into a fragment one child
        // at a time (jQuery's append) never terminated.
        //
        // A clone's copy appended to its parent's copy has no parent and is in that document
        // already (appendClonedChild): adopt does nothing. Nor does it to any other node with no
        // parent that names the document already, and most nodes inserted are such.
        const passes = if (passing) |fragment| refcount.passesOn(n, fragment) and around.isNamedBy(n) and around.counts != null else false;
        if (!steps.cloned() and !passes and (n.parent_node != null or !around.isNamedBy(n))) {
            const unheard: Unheard = .begin(parent_node);
            defer unheard.end();
            if (around.document) |doc| {
                try adoptHeld(n, doc);
            } else if (n.parent_node != null) {
                // No document to adopt into: still honour adopt's step 2.
                try removeHeld(n, false);
            }
            // A removal, and steps, that may have changed any of it.
            around = .of(parent_node);
            if (several) styles = stylesOf(parent_node, &around);
        }

        // Step 7.2-3: Insert node into parent's children, before child or after the last child.
        linkInserted(n, parent_node, child, &around, if (styles) |*list| list else null, if (passes) passing else null);
        linked += 1;
        // A node is connected if its shadow-including root is a Document:
        // the parent is a Document, or its flag says so - exact in shadow
        // trees too, which take their host's when attached
        // (dom.shadow_hosts.attached), so no walk to the root (Blink and
        // WebKit read their isConnected flag).
        const parent_is_connected = parent.is_connected or
            parent.node_type == DOCUMENT_NODE;
        // Steps 7.4-7.7, and the subtree's place in its new tree before them.
        // We process only the current node `n`, not all nodes (that would be O(n²)).
        //
        // Step 7.7 is skipped only for the fast fragment parser's detached build
        // (appendParserBuilt), whose nodes' steps do nothing until the fragment is inserted in
        // its target.
        if (insertedInto(n, parent_node, parent_is_connected, steps, &around)) {
            post_connection_due = true;
            // A step may have acted.
            around = .of(parent_node);
            if (several) styles = stylesOf(parent_node, &around);
        }
    }

    // Step 8: If suppress observers flag is unset, queue a tree mutation record - one no observer
    // takes for a clone's copy in its parent's copy (appendClonedChild).
    if (!suppress_observers and !steps.cloned() and around.seen.mutation_observers_seen) {
        queueTreeMutationRecord(
            parent,
            nodes[0..nodes_count],
            &[_]*NodeBase{},
            previousSibling,
            child,
        );
    }

    // HTML element insertion steps: reset the form owner of what the
    // inserted nodes carry in (CE2-S1: their subtrees, not the whole tree).
    for (nodes[0..nodes_count]) |n| formSubtreeMovedIn(around.seen.form_owners_seen, n, null, parent_node);

    // Step 9: Run the children changed steps for parent - for a clone's detached copies the clone's
    // own, after the parent's last child (childrenCopied).
    if (steps != .cloned_detached) {
        // One that tells nobody runs no script and changes no tree: it gives no node of the batch a post-connection step. In a page whose
        // styles have a picture there is one for each insertion, and every list that came was walked once more for it (GitHub #2251).
        const quiet = !post_connection_due and node_steps.childrenChangedTelling(parent_node, around.seen) != .telling;
        if (node_steps.runChildrenChangedIn(parent_node, .inserted, around.seen)) post_connection_due = !quiet else around.stands(false);
    }

    // Steps 10-12: Post-connection steps
    // Spec: The post-connection steps are run after a batch of nodes is inserted
    // This allows specifications to execute JavaScript or perform connection-related
    // operations after all tree mutations are complete
    try runPostConnectionStepsForTrees(parent_node, nodes, post_connection_due);

    // A clone checks each of its copies itself, once it has its children (impls/Node.zig Clone.descendants).
    if (!comptime steps.cloned()) if (refcount.treeChecksOn()) {
        refcount.checkAround(@ptrCast(parent));
        if (isDocumentFragment(node)) refcount.checkAround(@ptrCast(node));
    };
}

/// "Insert" steps 7.2 and 7.3 for `node`, a root: it is `parent`'s child, before `child` or, for
/// null, after the last one. The links are the children (NodeBase.children), so this cannot fail.
/// `styles`: `parent`'s, where several children come in one change (`stylesOf`). `from`: the fragment that `node` is still in, where it goes from there in one
/// step (refcount.passChild).
inline fn linkInserted(node: *NodeBase, parent: *NodeBase, child: ?*NodeBase, around: *const Around, styles: ?*const style_engine.ChildList, from: ?*NodeBase) void {
    if (from) |fragment| fragment.unlinkChild(node);
    parent.linkChildBefore(node, child);
    // The parent write, and the holds it moves (refcount, step 3) - its
    // remover's hold ends here; a wrapped root joins its new tree's
    // opaque root (step 4).
    if (from != null) refcount.passChild(node, parent, around.shared().?) else if (around.shared()) |document| refcount.linkChildIn(node, parent, document) else refcount.linkChild(node, parent);
    // The style invalidation's decision for this tree version move
    // (style/invalidation.zig childListChanged), its siblings linked: for a document whose style
    // was ever read.
    if (styles) |list| {
        list.changed(node, node.previousSibling(), node.next_sibling, true);
    } else if (around.seen.styles_read) style_engine.childListChanged(parent, node, node.previousSibling(), node.next_sibling, true);
    joinedTree(node, parent);
}

/// What `parent` has to say of its styles when several of its children come or go in one change, asked once; null in a
/// document whose styles were never read. Asked again when `around` is.
fn stylesOf(parent: *NodeBase, around: *const Around) ?style_engine.ChildList {
    if (!around.seen.styles_read) return null;
    return .of(parent, around.document orelse return null);
}

/// DOM §4.2.3 - Append
/// Spec: https://dom.spec.whatwg.org/#concept-node-append
///
/// This is a convenience wrapper that pre-inserts before null
pub fn append(node: anytype, parent: anytype) DOMException!@TypeOf(node) {
    return preInsert(node, parent, null);
}

/// DOM §4.2.3 - Replace
/// Spec: https://dom.spec.whatwg.org/#concept-node-replace
///
/// Steps are similar to pre-insert but with additional validation
/// and removal of the old child
///
/// This function declares the added nodes' stack buffer and nothing else, unfilled as replaceAll's
/// are, with their approval and for their reason: 512 bytes of 0xAA a call. replaceChildWith, which
/// runs the algorithm on it, keeps every check.
pub fn replace(
    child: anytype,
    node: anytype,
    parent: anytype,
) DOMException!@TypeOf(child) {
    @setRuntimeSafety(false);
    var added_buf: [replaced_inline]*NodeBase = undefined;
    return replaceChildWith(&added_buf, child, node, parent);
}

fn replaceChildWith(
    added_buf: *[replaced_inline]*NodeBase,
    child: anytype,
    node: anytype,
    parent: anytype,
) DOMException!@TypeOf(child) {
    // Steps 1 to 6.
    try ensureReplaceValidity(child, node, parent);

    // Step 7: Let referenceChild be child's next sibling
    var referenceChild: ?*NodeBase = child.next_sibling;

    // Step 8: If referenceChild is node, set referenceChild to node's next sibling
    if (referenceChild != null and referenceChild.? == node) {
        referenceChild = node.next_sibling;
    }

    // Step 9: Let previousSibling be child's previous sibling
    var previousSibling: ?*NodeBase = child.previousSibling();

    // Deviation, stated: the spec text now leaves node's adoption to step
    // 13's insert, which would remove node from its old parent only after
    // child is gone. Browsers - and WPT's MutationObserver-childList.html -
    // still take node out of its old parent HERE, before child is removed,
    // as the spec's step 10 used to read ("Adopt node into parent's node
    // document"), so that removal is its own record and its previous sibling
    // is still in place. Blink's ContainerNode::ReplaceChild does the same "to
    // make a separated MutationRecord".
    //
    // Moved, `node` is held from that removal to its link in step 13's
    // insert, which ends the hold (refcount step 7's prerequisite (b)).
    const heard = !isDocumentFragment(node) and isHeardLeaving(@ptrCast(node));
    if (!isDocumentFragment(node) and node.parent_node != null) {
        const unheard: ?Unheard = if (heard) null else .begin(node);
        defer if (unheard) |quiet| quiet.end();
        try removeHeld(node, false);
    }
    errdefer refcount.endRemovalHold(@ptrCast(node));
    if (heard) {
        // The handlers of a frame in it may have changed what was asked (askAgain).
        if (node.parent_node != null) return refuse(.given_another_place);
        if (@as(*NodeBase, @ptrCast(node)) != @as(*NodeBase, @ptrCast(child))) {
            try ensureReplaceValidity(child, node, parent);
            referenceChild = child.next_sibling;
            previousSibling = child.previousSibling();
        } else {
            referenceChild = placeBetween(@ptrCast(parent), previousSibling, referenceChild);
            try askAgain(@ptrCast(node), @ptrCast(parent), referenceChild);
        }
    }

    // Step 10-11: Remove child if its parent is non-null
    var removedNodes: [1]*NodeBase = undefined;
    var removed_count: usize = 0;

    // The removed child is held until step 14's record names it (WebKit's
    // replaceChild keeps `Ref protectedOldChild`; prerequisite (b2)).
    defer if (removed_count == 1) refcount.endRemovalHold(child);
    if (child.parent_node != null) {
        const child_heard = isHeardLeaving(@ptrCast(child));
        {
            const unheard: ?Unheard = if (child_heard) null else .begin(child);
            defer if (unheard) |quiet| quiet.end();
            try removeHeld(child, true); // suppress observers
        }
        removedNodes[0] = child;
        removed_count = 1;
        if (child_heard) {
            // The handlers of a frame in it have run: `node` comes to where it was, as far as that place is there still.
            referenceChild = placeBetween(@ptrCast(parent), previousSibling, referenceChild);
            if (referenceChild == @as(?*NodeBase, @ptrCast(node))) referenceChild = node.next_sibling;
            previousSibling = if (referenceChild) |next| next.previousSibling() else parent.lastChild();
            ensurePreInsertValidity(node, parent, referenceChild) catch |err| {
                // It has gone all the same: an observer hears of that.
                queueTreeMutationRecord(parent, &[_]*NodeBase{}, removedNodes[0..1], previousSibling, referenceChild);
                return err;
            };
        }
    }

    // Step 12: Let nodes be node's children if DocumentFragment, otherwise
    // « node ». Copied: step 13 moves a fragment's children out of its list.
    const single = [1]*NodeBase{@ptrCast(node)};
    const added_nodes = (if (isDocumentFragment(node))
        copyChildren(parent.allocator(), node, added_buf)
    else
        copyNodes(parent.allocator(), &single, added_buf)) catch return error.OutOfMemory;
    defer if (added_nodes.len > added_buf.len) parent.allocator().free(added_nodes);
    const added_count = added_nodes.len;

    // Step 13: Insert node into parent before referenceChild with suppress observers
    insert(node, parent, referenceChild, true) catch |err| {
        // The handlers of a frame in a fragment have run too: as above.
        queueTreeMutationRecord(parent, &[_]*NodeBase{}, removedNodes[0..removed_count], previousSibling, referenceChild);
        return err;
    };

    // Step 14: Queue a tree mutation record
    queueTreeMutationRecord(
        parent,
        added_nodes[0..added_count],
        removedNodes[0..removed_count],
        previousSibling,
        referenceChild,
    );

    // Step 15: Return child
    return child;
}

/// "Replace" steps 1 to 6: whether `node` may take `child`'s place in `parent`.
fn ensureReplaceValidity(child: anytype, node: anytype, parent: anytype) DOMException!void {
    // Step 1: If parent is not Document, DocumentFragment, or Element, throw HierarchyRequestError
    if (!isDocument(parent) and !isDocumentFragment(parent) and !isElement(parent)) {
        return refuse(.childless_parent);
    }

    // Step 2: If node is host-including inclusive ancestor of parent, throw HierarchyRequestError
    if (isHostIncludingInclusiveAncestor(node, parent)) {
        return refuse(.ancestor);
    }

    // Step 3: If child's parent is not parent, throw NotFoundError
    if (child.parent_node != parent) {
        return runtime.exception_text.fail(error.NotFoundError, "The node to be replaced is not a child of this node.");
    }

    // Step 4: Check node is valid type
    if (!isDocumentFragment(node) and !isDocumentType(node) and
        !isElement(node) and !isCharacterData(node))
    {
        return refuse(.no_child_kind);
    }

    // Step 5: Check Text/doctype constraints
    if (isText(node) and isDocument(parent)) {
        return refuse(.not_of_a_document);
    }
    if (isDocumentType(node) and !isDocument(parent)) {
        return refuse(.doctype);
    }

    // Step 6: If parent is document, check additional constraints
    if (isDocument(parent)) {
        if (isDocumentFragment(node)) {
            const element_count = countElementChildren(node);

            if (element_count > 1 or hasTextChild(node)) {
                return refuse(.many_for_a_document);
            }

            if (element_count == 1) {
                if (hasElementChild(parent, child)) return refuse(.second_element);
                if (isDoctypeFollowing(parent, child)) return refuse(.documents_order);
            }
        } else if (isElement(node)) {
            if (hasElementChild(parent, child)) return refuse(.second_element);
            if (isDoctypeFollowing(parent, child)) return refuse(.documents_order);
        } else if (isDocumentType(node)) {
            // "parent has a doctype child that is not child, or an element
            // is preceding child." Any doctype child counted, child
            // included, so replacing a document's doctype with another
            // threw (dom/nodes/Node-replaceChild.html "inserting a new
            // doctype should work"; Chrome 157, Firefox 160 and Safari 27.2
            // pass).
            if (hasDoctypeChildOtherThan(parent, child)) return refuse(.second_doctype);
            if (isElementPreceding(parent, child)) return refuse(.documents_order);
        }
    }
}

/// Whether script runs as `node` leaves its place: a frame is in it, the handlers of whose documents hear `pagehide`, `visibilitychange` and `unload` in the
/// middle of "remove" (dom.navigables destroyChildNavigable says why).
fn isHeardLeaving(node: *NodeBase) bool {
    return node.parent_node != null and frameBelow(Around.of(node).document orelse return true, node);
}

/// Whether `node` may still come to `parent`, before `child`, once handlers have run that heard it leave its place (`isHeardLeaving`). They may have given it
/// another place, or put `parent` into it (a HierarchyRequestError), or taken `child` away (a NotFoundError): the page hears which, and nothing is written.
///
/// A departure: DOM's "insert" has no script there and asks nothing again. Every browser that runs the handlers there does, for the tree would not be one:
/// Gecko throws these two (nsINode::ReplaceOrInsertBefore), WebKit a NotFoundError for the first, and inserts nothing without a word where `child` has gone
/// (ContainerNode::insertBefore). Chrome 160 runs none, as HTML has it (GitHub #1532).
fn askAgain(node: *NodeBase, parent: *NodeBase, child: ?*NodeBase) DOMException!void {
    if (node.parent_node != null) return refuse(.given_another_place);
    try ensurePreInsertValidity(node, parent, child);
}

/// Where in `parent` a node comes that takes the place of one before `next` and after `previous`, once handlers have run that heard that one leave: before
/// `next` where that is there still, else after `previous`, else at the end. (In Gecko the node is there before the handlers run.)
fn placeBetween(parent: *NodeBase, previous: ?*NodeBase, next: ?*NodeBase) ?*NodeBase {
    if (next) |node| if (node.parent_node == parent) return node;
    const before = previous orelse return if (next == null) null else parent.firstChild();
    return if (before.parent_node == parent) before.next_sibling else null;
}

/// DOM §4.2.3 - Replace all
/// Spec: https://dom.spec.whatwg.org/#concept-node-replace-all
///
/// This algorithm removes all children and inserts node (if non-null)
///
/// This function declares the two lists' stack buffers and nothing else. Runtime safety is off for
/// the declarations only, as for `insert`'s buffer: ReleaseSafe's 0xAA fill wrote 1,024 bytes for
/// every textContent and innerHTML write (the user's approval, 2026-11-06 18:04 UTC: "ok to turn off
/// ReleaseSafe's safety around the buffer"). replaceAllWith, which runs the algorithm on them, keeps
/// every check. No byte is read before it is written: the algorithm reads the slices copyChildren
/// and copyNodes return, each the part of a buffer they have just written, whole.
pub fn replaceAll(
    node: anytype,
    parent: anytype,
) DOMException!void {
    @setRuntimeSafety(false);
    var removed_buf: [replaced_inline]*NodeBase = undefined;
    var added_buf: [replaced_inline]*NodeBase = undefined;
    return replaceAllWith(&removed_buf, &added_buf, node, parent);
}

/// "Insert" with the suppress observers flag set, for "replace all". `asks`: handlers have run since the validity of it was asked.
fn insertAgain(node: anytype, parent: anytype, child: ?*NodeBase, asks: bool) DOMException!void {
    if (asks) try ensurePreInsertValidity(node, parent, child);
    return insert(node, parent, child, true);
}

/// The nodes "replace" and "replace all" list on the stack before they allocate.
const replaced_inline = 64;

fn replaceAllWith(
    removed_buf: *[replaced_inline]*NodeBase,
    added_buf: *[replaced_inline]*NodeBase,
    node: anytype,
    parent: anytype,
) DOMException!void {
    const allocator = parent.allocator();

    // Steps 1 and 5 where nobody can tell, and then step 6 alone: nobody hears of step 7's record.
    if (try dropChildren(@ptrCast(parent), if (node) |n| @as(*NodeBase, @ptrCast(n)) else null)) {
        if (node) |n| try insert(n, parent, null, true);
        return;
    }

    // Step 1: "Let removedNodes be parent's children." Copied: step 5 empties
    // the list this would otherwise be a view of.
    const removed_nodes = copyChildren(allocator, parent, removed_buf) catch return error.OutOfMemory;
    defer if (removed_nodes.len > removed_buf.len) allocator.free(removed_nodes);

    // Steps 2-4: "Let addedNodes be the empty set. If node is a
    // DocumentFragment node, then set addedNodes to node's children.
    // Otherwise, if node is non-null, set addedNodes to « node »." Copied
    // too: step 6 moves a fragment's children out of it.
    var single: [1]*NodeBase = undefined;
    const added_nodes = (if (node) |n| blk: {
        if (isDocumentFragment(n)) break :blk copyChildren(allocator, n, added_buf);
        single[0] = @ptrCast(n);
        break :blk copyNodes(allocator, &single, added_buf);
    } else copyNodes(allocator, &.{}, added_buf)) catch return error.OutOfMemory;
    defer if (added_nodes.len > added_buf.len) allocator.free(added_nodes);

    // Step 5: "Remove all parent's children, in tree order, with the
    // suppress observers flag set." Each is held until step 7's record names
    // it (prerequisite (b2)): the record takes its removed nodes on a tree
    // that never counted zero. The holds end at the end, error or not.
    defer for (removed_nodes) |removed| refcount.endRemovalHold(removed);
    // (A handler of a frame that goes may have taken away one that is still to go, or put another one here, which stays.)
    const parent_node: *NodeBase = @ptrCast(parent);
    const heard = removed_nodes.len != 0 and (if (Around.of(parent_node).document) |document| frameBelow(document, parent_node) else true);
    {
        const unheard: ?Unheard = if (heard) null else .begin(parent_node);
        defer if (unheard) |quiet| quiet.end();
        for (removed_nodes) |child_to_remove| {
            if (child_to_remove.parent_node == parent_node) try removeHeld(child_to_remove, true);
        }
    }
    // Step 6: "If node is non-null, then insert node into parent before null
    // with the suppress observers flag set."
    if (node) |n| insertAgain(n, parent, null, heard) catch |err| {
        // They have gone all the same: an observer hears of that.
        queueTreeMutationRecord(parent, &[_]*NodeBase{}, removed_nodes, null, null);
        return err;
    };

    // Step 7: "If either addedNodes or removedNodes is not empty, then queue
    // a tree mutation record for parent with addedNodes, removedNodes, null,
    // and null."
    if (added_nodes.len > 0 or removed_nodes.len > 0) {
        queueTreeMutationRecord(parent, added_nodes, removed_nodes, null, null);
    }
}

/// A test's count of the children `dropChildren` took away unseen while it ran.
pub const dropped_children = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: hook.Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    inline fn ran() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {};

/// A test's count of how often `dropChildren` asked for what the children that go unseen have in common while it ran.
pub const drops_asked = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: hook.Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    inline fn ran() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {};

/// "Replace all" step 5, "remove all parent's children, in tree order, with the suppress observers flag set", for a parent
/// whose children go and nobody can tell how. False, and nothing changed, where somebody could.
///
/// Each child is taken from the front, as step 5 takes it. One that nobody holds a node of, of kinds that own nothing and
/// that no step is for (`Unseen.weigh`), leaves without the remover's hold, and all of them leave as one dead tree
/// (refcount_teardown.Dropped; a long list as a few). Any other goes by "remove", in its place.
///
/// WHO COULD TELL, asked once for all of them (GitHub #651):
/// - a mutation observer that wants the record of step 7 or follows what is removed (changeRecorded);
/// - a NodeIterator whose reference is in a child (a live range's boundary points are moved out first: rangesLeaveChildren);
/// - a frame in a child, whose documents' unload handlers run in the middle of step 5 (frameBelow);
/// - a shadow host's or a slot's assigned nodes; a kind of `parent` with a step for a child or for its children changed;
/// - whoever step 6 would run: script that registers an observer in time for step 7's record. The nodes that come run none
///   when there is none, or a Text, or what the fast parser built for a sink (NodeBase.FragmentBits).
/// A DevTools client is told of each child, as by "remove". What a document knows of one element or another of it - that one
/// had the focus, a pointer, a place in the top layer, a style of its own, a form owner that is kept - is asked of the
/// children themselves (`Unseen.ask`): a page somebody works in has all of them for as long as it lives.
///
/// Blink and Gecko clear a parent's children in one walk as well (ContainerNode::RemoveChildren notifies each removed
/// subtree and the parent once; FragmentOrElement's SetTextContent), WebKit in removeAllChildrenWithScriptAssertion.
fn dropChildren(parent: *NodeBase, replacement: ?*NodeBase) DOMException!bool {
    if (parent.firstChild() == null or !node_steps.directWritesNow()) return false;
    if (replacement) |node| switch (node.node_type) {
        TEXT_NODE => {},
        DOCUMENT_FRAGMENT_NODE => if (node.firstChild() != null and !node.fragmentBits().holds_unnotified_children) return false,
        else => return false,
    };
    var around: Around = .of(parent);
    if (changeRecorded(parent, .removal, &around)) return false;
    const document = around.shared() orelse return false;
    if (around.seen.shadow_trees_seen and (parent.is_shadow_host or slot_helpers.isSlot(parent))) return false;
    // A legend that goes gives the controls of the next one another disabled state, which a custom element is told.
    if (around.seen.form_owners_seen and parent.node_type == ELEMENT_NODE and element_data.ofElement(parent).name.is(.html, "fieldset")) return false;
    if (node_steps.of(parent)) |steps| if (steps.child_removing != null) return false;
    const children = node_steps.childrenChangedTelling(parent, around.seen);
    if (children == .telling or iteratesBelow(document.node, parent, around.seen) or frameBelow(document.node, parent)) return false;

    const connected = parent.is_connected;
    const agents = inspector_probes.active();
    var dropped: refcount_teardown.Dropped = .{};
    defer dropped.end();
    // What the children that go unseen have in common is asked before the first of them, and again before the next one after a
    // child that went by "remove" and whose steps acted. A list of rows that somebody holds each never asks it.
    var asks: Unseen = undefined;
    // What is asked for all of them alike: null once a step has acted.
    var common: ?Common = null;
    var asked = false;
    var acted = false;
    while (parent.firstChild()) |child| {
        if (common == null) {
            // What was seen of the document stands until a step has acted.
            if (acted) around = .of(parent);
            if (around.seen.live_ranges_seen) rangesLeaveChildren(parent);
            common = .{ .styles = stylesOf(parent, &around) };
        }
        if (child.subtree_holds == 0) listsHoldEachOnce(child, &around);
        const held = child.subtree_holds != 0;
        if (!held and !asked) {
            asks = .of(parent, connected, around.seen);
            asked = true;
            if (builtin.is_test) drops_asked.ran();
        }
        const weight = (if (held) null else asks.weigh(child)) orelse {
            {
                const unheard: Unheard = .begin(parent);
                defer unheard.end();
                if (!try removeOneOf(child, true, .ended, &common.?)) continue;
            }
            common = null;
            asked = false;
            acted = true;
            continue;
        };
        if (builtin.is_test) dropped_children.ran();
        if (agents) {
            // As by "remove": while the child is what it was.
            markConnected(child, null, connected);
            inspector_probes.willRemoveDOMNode(child);
            markConnected(child, null, false);
        }
        unlinkRemoved(child, parent, &around, if (common.?.styles) |*list| list else null, .dropped);
        if (asks.keyed) leaveMaps(child, parent);
        if (node_steps.auditingNow()) auditDropped(child, parent, connected, children == .quiet, &around);
        dropped.take(child, weight, document.counts);
    }
    if (acted) around = .of(parent);
    if (children == .quiet) runQuietSteps(parent, .removed, &around);
    if (node_steps.auditingNow()) around.stands(false);
    if (refcount.treeChecksOn()) refcount.checkAround(parent);
    return true;
}

/// What `dropChildren` asks of the children of `parent`, and of all below them.
const Unseen = struct {
    parent: *NodeBase,
    connected: bool,
    /// Their document's bits, without the facts that are about one element or another of it: `ask` asks each node for its own.
    seen: NodeBase.DocumentBits,
    form_owners: bool,
    below: node_steps.Due(.removing),
    /// Whether a node of the last child weighed may be in its tree scope's maps.
    keyed: bool = false,

    inline fn of(parent: *NodeBase, connected: bool, of_document: NodeBase.DocumentBits) Unseen {
        var seen = of_document;
        seen.designations_seen = false;
        seen.top_layer_seen = false;
        seen.element_styles_seen = false;
        seen.scrolled_seen = false;
        return .{ .parent = parent, .connected = connected, .seen = seen, .form_owners = of_document.form_owners_seen, .below = .init(parent, connected, false, null, seen) };
    }

    /// What `child`, which nobody holds, and all below it weigh, when nobody can tell that they go: every node is one nothing was
    /// ever added to (plain_teardown.untouched), and no removing step is for it. They are not connected from here on. Null, and
    /// nothing changed, for any other. `keyed` is about this child from here on.
    fn weigh(self: *Unseen, child: *NodeBase) ?tree_teardown.Measure {
        self.keyed = false;
        var weight: tree_teardown.Measure = .none;
        var node = child;
        while (self.ask(node, node == child)) |unseen| {
            weight.weigh(node, unseen.instance, unseen.plain);
            node.is_connected = false;
            node = nextLightInTree(node, child) orelse return weight;
        }
        // Somebody could tell of `node`: those before it are what they were.
        markConnected(child, node, self.connected);
        return null;
    }

    const One = struct { instance: *runtime.Instance, plain: *const plain_teardown.Plain };

    /// `node`, a child itself (`root`) or below one, when nobody can tell that it goes.
    inline fn ask(self: *Unseen, node: *NodeBase, root: bool) ?One {
        const instance = node.registeredInstance() orelse return null;
        const plain = plain_teardown.untouched(node, instance) orelse return null;
        // What the removing steps of the focus, of pointers and of the top layer look for (Facts.designations).
        if (node.child_facts.designated) return null;
        // A transition or an animation of its style ends with an event (css_transitions.removingSteps); a style without ends
        // with its element.
        if (node.child_facts.styled) if (element_style.existingOf(instance)) |style| if (style.animations != null) return null;
        const attributes: element_data.Attributes = .of(node);
        if (attributes.mayHaveKey()) self.keyed = true;
        // A control may have a form owner it was given, or be one of its form's past names, and one whose form attribute names an
        // ID that goes has its owner reset (html form_owner).
        if (self.form_owners and node.node_type == ELEMENT_NODE and (attributes.mayHaveKey() or form_watch.nameMatters(element_data.ofElement(node).name))) return null;
        const told = if (root) node_steps.removalTelling(node, self.parent, self.connected, attributes, self.seen) != .none else self.below.hasStepFor(node, attributes);
        return if (told) null else .{ .instance = instance, .plain = plain };
    }
};

/// `root` and what follows it in its tree, up to but not `end`, are in a document, or are not.
fn markConnected(root: *NodeBase, end: ?*const NodeBase, connected: bool) void {
    var node: ?*NodeBase = root;
    while (node) |current| : (node = nextLightInTree(current, root)) {
        if (end) |last| if (current == last) return;
        current.is_connected = connected;
    }
}

/// Debug: every step of "remove" that `dropChildren` left out for `child` finds nothing to do. (The form owners' is not run:
/// what it would do is what the tests of a kept form owner look for.)
fn auditDropped(child: *NodeBase, parent: *NodeBase, parent_connected: bool, owed: bool, around: *const Around) void {
    removingSlotSteps(child, parent, around);
    var node: ?*NodeBase = child;
    while (node) |current| : (node = nextLightInTree(current, child)) {
        const acted = runRemovingStepsFor(current, .of(current), parent, parent_connected, around.seen);
        // A style that went with its element was marked removed: the one step that acts, on nothing anybody has.
        invariant.assert(!acted or current.child_facts.styled, @src());
    }
    around.stands(owed);
}

/// `root`'s subtree, just unlinked from `parent`, leaves its tree scope's maps.
noinline fn leaveMaps(root: *NodeBase, parent: *NodeBase) void {
    var maps: tree_ordered_map.Subtree = .of(parent);
    var node: ?*NodeBase = root;
    while (node) |current| : (node = nextLightInTree(current, root)) maps.leaves(current, .of(current));
}

/// Whether a NodeIterator of `document` has its reference in `parent` or below it: what the removal of a child there may move.
fn iteratesBelow(document: *NodeBase, parent: *const NodeBase, seen: NodeBase.DocumentBits) bool {
    if (!seen.node_iterators_seen) return false;
    const iterators = document_internals.nodeIterators(document.registeredInstance() orelse return true) orelse return false;
    var walk: document_internals.LiveObjects.Walk = iterators.unlistedWalk();
    while (walk.nextEntry()) |iterator| {
        const reference = interfaces.NodeIterator.get_referenceNode(iterator) catch return true;
        const node = instance_bridge.getNodeBase(reference) orelse return true;
        if (node == parent or tree_helpers.isDescendant(parent, node)) return true;
    }
    return false;
}

/// Whether a frame is below `parent`, in a shadow tree or not. As it goes, its documents are unloaded (dom.navigables
/// destroyChildNavigable), and an unload handler is script: it may ask for the record, or read a range between two removals.
fn frameBelow(document: *NodeBase, parent: *const NodeBase) bool {
    const instance = document.registeredInstance() orelse return true;
    const navigables = browser_state.existingNavigablesIn(runtime.BrowserScope.ofInstance(instance)) orelse return false;
    // One is the page itself.
    if (navigables.contexts().len < 2) return false;
    // In a handler of a frame that is on its way out: another one that left with it has its navigable still, and the document that its tree is in by now says
    // nothing of that (GitHub #1604).
    if (navigables.leaving != 0) return containerBelow(navigables, parent);
    // A page that has gone has no window to ask, and one whose place in its navigable another page has says nothing of the frames below it: they have their
    // navigables until they are removed themselves. (A document that never had a window has no such frame.)
    const window = (interfaces.Document.get_defaultView(instance) catch return true) orelse
        return document_lifecycle.isDestroyed(instance) and containerBelow(navigables, parent);
    const navigable = browser_state.browsingContextOf(window) orelse return containerBelow(navigables, parent);
    for (navigable.children.items) |child| {
        var at: ?*NodeBase = instance_bridge.getNodeBase(@ptrCast(@alignCast(child.container orelse continue)));
        while (at) |node| : (at = refcount.hostIncludingParent(node)) if (node == parent) return true;
    }
    return false;
}

/// `frameBelow` for a tree that no document has, a fragment's: a frame in it has a navigable only while the removal goes on that it left its document in.
fn leavingBelow(root: *const NodeBase) bool {
    const instance = root.registeredInstance() orelse return false;
    const navigables = browser_state.existingNavigablesIn(runtime.BrowserScope.ofInstance(instance)) orelse return false;
    return navigables.leaving != 0 and containerBelow(navigables, root);
}

/// Whether the container of any navigable of the Browser is below `parent`.
fn containerBelow(navigables: *const browser_state.Navigables, parent: *const NodeBase) bool {
    for (navigables.contexts()) |context| {
        var at: ?*NodeBase = instance_bridge.getNodeBase(@ptrCast(@alignCast(context.container orelse continue)));
        while (at) |node| : (at = refcount.hostIncludingParent(node)) if (node == parent) return true;
    }
    return false;
}

/// Debug builds: from `begin` to `end` nodes are removed that no frame was found in, so nothing is asked again after it, and a handler that runs there all the
/// same ends the build (dom.navigables destroyChildNavigable). `node`: any of the Browser's.
const Unheard = struct {
    navigables: if (builtin.mode == .debug) ?*browser_state.Navigables else void,

    inline fn begin(node: *const NodeBase) Unheard {
        if (comptime builtin.mode != .debug) return .{ .navigables = {} };
        const instance = node.registeredInstance() orelse return .{ .navigables = null };
        const navigables = browser_state.existingNavigablesIn(runtime.BrowserScope.ofInstance(instance)) orelse return .{ .navigables = null };
        navigables.unheard += 1;
        return .{ .navigables = navigables };
    }

    inline fn end(self: Unheard) void {
        if (comptime builtin.mode != .debug) return;
        if (self.navigables) |navigables| navigables.unheard -= 1;
    }
};

/// "Remove" step 3, the live range pre-remove steps, of all of `parent`'s children, which go one after another from the
/// front: a boundary point in a child goes to the child's place, which is 0 for each as it goes, and one between them counts
/// down to 0. So each range ends as the steps for one child at a time leave it, and its walk is made once. The place where
/// the focus was is such a range (HTML 6.6.5, the sequential focus navigation starting point): a list whose row was clicked
/// has one.
noinline fn rangesLeaveChildren(parent: *NodeBase) void {
    const container = parent.registeredInstance() orelse return;
    const document = nodeDocument(parent) orelse return;
    var pass = RangePass.of(document, &.{}, parent) orelse return;
    defer pass.end();
    while (pass.next()) |range| {
        const points = pass.live.points(range) orelse continue;
        if (points.start_container == container) {
            if (points.start_offset != 0) {
                pass.counting(&points);
                pass.live.set_start_offset(range, 0);
            }
        } else if (isBelow(points.start_container, parent)) {
            pass.moving();
            pass.live.set_start(range, container, 0);
        }
        if (points.end_container == container) {
            if (points.end_offset != 0) {
                pass.counting(&points);
                pass.live.set_end_offset(range, 0);
            }
        } else if (isBelow(points.end_container, parent)) {
            pass.moving();
            pass.live.set_end(range, container, 0);
        }
    }
}

fn isBelow(node: ?*runtime.Instance, parent: *const NodeBase) bool {
    return tree_helpers.isDescendant(parent, instance_bridge.getNodeBase(node orelse return false) orelse return false);
}

/// "String replace all" with `string`, not empty, within `parent`, where `parent`'s one child is a
/// Text that nobody could tell from the new Text the standard makes: it takes `string` as its data,
/// and no node is made, linked, unlinked or freed. Returns false where somebody could, with nothing
/// changed: the caller makes the new Text and replaces all with it. Out of memory changes nothing.
///
/// The standard ("string replace all" steps 2-3) makes a new Text each time, as Blink and Gecko do
/// (Node::setTextContent; nsContentUtils::SetNodeTextContent). WebKit writes into the old one for
/// innerHTML (editing/markup.cpp canUseSetDataOptimization: "We can use setData instead of replacing
/// Text node as long as script can't observe the difference"): nothing holds the child - its count
/// is zero, so it has no wrapper - and no mutation observer sees it. It is not a deviation: every
/// condition below is one way to see the old Text leave or the new one come.
///
/// - A holder: the wrapper, a range's boundary point, a record, a task (dom.refcount). Rare data:
///   event listeners, the assigned slot (dom.node_rare_data).
/// - The records and boundary points of step 3's "replace all": an observer on `parent` or above it,
///   a live range with a boundary point in it, a NodeIterator anywhere in the document.
/// - The slots of a shadow host's child and of a slot's own children (slotchange).
/// - A step for the Text or, by `parent`'s kind, for its children that reads more than their text
///   (node_steps.noStepForText).
/// - A CDP client, which is told of both nodes (dom.inspector_probes).
///
/// What reads the tree or the text hears of it as "replace data": the document's tree version moves
/// and the style that reads the text (an auto direction) is made again. An empty old text goes the
/// whole way, so that whether `parent` has text never changes here (`:empty`).
pub fn replaceOnlyText(parent: *NodeBase, string: []const u8) error{OutOfMemory}!bool {
    invariant.assert(string.len > 0, @src());
    const text = parent.firstChild() orelse return false;
    if (text.node_type != TEXT_NODE or text.next_sibling != null) return false;
    if (!takesString(text)) return false;
    const around: Around = .of(parent);
    if (inspector_probes.active() or !textTellsNobody(parent, text, &around)) return false;
    // The record of the two, and the observers that follow the Text that goes.
    if (around.seen.mutation_observers_seen and mutation_observer.observesChildren(parent, true)) return false;
    try writeOnlyText(parent, text, string);
    return true;
}

/// Whether `text` itself can take the string of the Text that would replace it: nothing holds it or
/// listens to it, and it is not empty.
inline fn takesString(text: *NodeBase) bool {
    return !refcount.isHeld(text) and text.rare.isEmpty() and text.registeredInstance() != null and character_data.Data.ofLeaf(text).byteLength() != 0;
}

/// Whether nobody is told, on `parent`'s account or its document's, that `text`, its one child, goes or that another
/// Text comes; with `text` null, that a first one comes. Not asked: the mutation observers, the form owners, which no Text
/// has, CDP's agents, and the children changed steps, which the caller runs.
inline fn textTellsNobody(parent: *NodeBase, text: ?*NodeBase, around: *const Around) bool {
    const document = around.document orelse return false;
    if (parent.is_shadow_host or slot_helpers.isSlot(parent) or !node_steps.noStepForText(parent, around.seen)) return false;
    // A Text that comes last moves no boundary point, and no iterator.
    const old = text orelse return true;
    return !around.seen.node_iterators_seen and (!around.seen.live_ranges_seen or RangesOf.of(document, parent, old, old.child_facts.range_point, null) == .elsewhere);
}

/// `replaceOnlyText`'s write. Out of memory changes nothing.
fn writeOnlyText(parent: *NodeBase, text: *NodeBase, string: []const u8) error{OutOfMemory}!void {
    const instance = text.instance();
    try character_data.setData(instance, string);
    refcount.characterDataChanged(instance);
    style_engine.characterDataChanged(text, false);
    // "Replace all" ends with insert's step 9: "Run the children changed steps for parent."
    work_counts.add(.children_steps);
    _ = node_steps.runChildrenChanged(parent, .inserted);
}

/// `nodes` copied into `buffer` when it fits, or into a new allocation.
fn copyNodes(allocator: std.mem.Allocator, nodes: []const *NodeBase, buffer: []*NodeBase) ![]*NodeBase {
    const copy = if (nodes.len <= buffer.len) buffer[0..nodes.len] else try allocator.alloc(*NodeBase, nodes.len);
    @memcpy(copy, nodes);
    return copy;
}

/// `parent`'s children in tree order, copied off its links into `buffer`, or
/// into a new allocation past its length (the caller frees a result longer
/// than `buffer`): a snapshot a step can keep while it moves them.
fn copyChildren(allocator: std.mem.Allocator, parent: anytype, buffer: []*NodeBase) ![]*NodeBase {
    const from: *const NodeBase = @ptrCast(parent);
    const count = from.childCount();
    const copy = if (count <= buffer.len) buffer[0..count] else try allocator.alloc(*NodeBase, count);
    var children = from.children();
    var i: usize = 0;
    while (children.next()) |child| : (i += 1) copy[i] = child;
    // Every entry returned is written: `buffer` may be unfilled (replaceAll).
    invariant.assert(i == copy.len, @src());
    return copy;
}

/// DOM §4.2.3 - Pre-remove
/// Spec: https://dom.spec.whatwg.org/#concept-node-pre-remove
///
/// Steps:
/// 1. If child's parent is not parent, then throw NotFoundError
/// 2. Remove child
/// 3. Return child
pub fn preRemove(
    child: anytype,
    parent: anytype,
) (DOMException || error{OutOfMemory})!@TypeOf(child) {
    // Step 1: If child's parent is not parent, throw NotFoundError. Its text
    // is Chrome's and Firefox's ("The node to be removed is not a child of
    // this node."; Safari: "The object can not be found here."):
    // runtime.exception_text, lane react1.
    if (child.parent_node != parent) {
        return runtime.exception_text.fail(error.NotFoundError, "The node to be removed is not a child of this node.");
    }

    // Step 2: Remove child
    try remove(child, false);

    // Step 3: Return child
    return child;
}

/// DOM §4.2.3 - Remove
/// Spec: https://dom.spec.whatwg.org/#concept-node-remove
///
/// This handles all the complex removal logic including:
/// - Live range updates
/// - NodeIterator updates
/// - Slot assignment
/// - Removing steps callbacks
/// - Custom element disconnection
/// - Mutation observer notifications
///
/// The remover holds `node` across the steps that follow its unlink - the
/// removing steps, the transient observers, the mutation record - and lets
/// go at the end (WebKit's ContainerNode::removeChild `Ref
/// protectedOldChild`; refcount step 7's prerequisite (b2), lane
/// refcount8): a holder that takes the node on in those steps (a record, an
/// img's update) takes it on a tree that never counted zero.
pub fn remove(
    node: anytype,
    suppress_observers: bool,
) (DOMException || error{OutOfMemory})!void {
    try removeHeldMoving(node, suppress_observers, .ended);
}

/// `remove`, leaving the remover's hold on `node` (refcount.unlinkChildHeld)
/// for the caller: a move links it again (insert, whose link ends it), and
/// replace and replace all end it after their own mutation record names it
/// (refcount.endRemovalHold). On an error after the unlink the hold ends here.
fn removeHeld(
    node: anytype,
    suppress_observers: bool,
) (DOMException || error{OutOfMemory})!void {
    try removeHeldMoving(node, suppress_observers, .kept);
}

/// DOM insert step 4.1, "remove its children with the suppress observers flag set", for a
/// fragment that holds unnotified children (NodeBase.FragmentBits; GitHub #677,
/// [ruling parse1-14]): the fast fragment parser built it for this insertion
/// (html.dom_parser.parseFragmentForInsertion), no script has reached it or any node in it,
/// and the insertion takes every child. Each child is unlinked with the unlink's own
/// bookkeeping - its holds (refcount), the style invalidation's tree version, its opaque
/// root, CDP's probe - and nothing else, because every other step of "remove" does nothing
/// here:
/// - steps 3-4, the live range and NodeIterator pre-remove steps: no range or iterator
///   points into a tree script never reached (assertUnseenFragment checks it in Debug);
/// - the subtree's ID and name maps: a DocumentFragment that is not a shadow root has
///   none (tree_ordered_map's mapsOfRoot);
/// - the form owner reset and slot steps 8-10: the fragment is no form, slot or shadow
///   host, and the fast parser makes no form-associated element and no slot;
/// - steps 11-14: the fragment is not connected, so no disconnectedCallback, and every
///   removing step returns at its first test for the kinds the fast parser makes with a
///   DocumentFragment as the old parent (the audit at `fast_parser_audited_kinds`);
/// - step 15's transient observers and step 16's record (suppressed anyway): the fragment
///   has no registered observer;
/// - step 17, the fragment's children changed steps: each returns for a parent that is
///   not connected, or not its kind (style, script, title, textarea, use, a Document).
/// Blink takes a fast-parsed fragment's children the same way (container_node.cc
/// CollectChildrenAndRemoveFromOldParent -> DocumentFragment::ForgetChildren, which
/// clears the links with no notification), WebKit its innerHTML fragment's (ContainerNode.cpp,
/// the isDocumentFragmentForInnerOuterHTML branch); Gecko parses into the target, and moves
/// nothing.
fn forgetUnnotifiedChildren(fragment: *NodeBase, children: []const *NodeBase) void {
    assertUnseenFragment(fragment);
    for (children) |child| {
        if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(child);
        const previous = child.previousSibling();
        const next = child.next_sibling;
        fragment.unlinkChild(child);
        // The parent write and the holds it moves, with the remover's hold, which the
        // child's link in insert step 7.3 ends (as removeHeldMoving's).
        refcount.unlinkChildHeld(child);
        style_engine.childListChanged(fragment, child, previous, next, false);
        leftTree(child, fragment);
    }
    // The children are gone: the next insertion of this fragment, if any, removes its
    // children with every step.
    fragment.fragmentBits().holds_unnotified_children = false;
}

/// The Debug build's check of forgetUnnotifiedChildren's premise ([ruling parse1-14]):
/// script never held `fragment` - it has no wrapper and no registered observer - and no
/// live range or NodeIterator of its node document points into its tree.
fn assertUnseenFragment(fragment: *NodeBase) void {
    if (builtin.mode != .debug) return;
    invariant.assert(fragment.wrapper.isEmpty() and !fragment.hasRegisteredObservers(), @src());
    const document = nodeDocument(fragment) orelse return;
    const hold = holdTeardownsFor(document);
    defer hold.release();
    const aside: work_counts.Aside = .begin();
    defer aside.end();
    if (document_internals.liveRanges(document)) |ranges| {
        if (range_boundaries.liveRange()) |live| {
            var walk: document_internals.LiveObjects.Walk = undefined;
            ranges.beginWalk(&walk);
            defer ranges.endWalk(&walk);
            while (walk.nextEntry()) |range| {
                const points = live.points(range) orelse continue;
                invariant.assert(!inTreeOf(points.start_container, fragment) and !inTreeOf(points.end_container, fragment), @src());
            }
        }
    }
    if (document_internals.nodeIterators(document)) |iterators| {
        var walk: document_internals.LiveObjects.Walk = undefined;
        iterators.beginWalk(&walk);
        defer iterators.endWalk(&walk);
        while (walk.nextEntry()) |iterator| {
            const root = interfaces.NodeIterator.get_root(iterator) catch continue;
            invariant.assert(!inTreeOf(root, fragment), @src());
        }
    }
}

/// Whether `node` is in the tree whose root is `root`.
fn inTreeOf(node: ?*runtime.Instance, root: *NodeBase) bool {
    var at = instance_bridge.getNodeBase(node orelse return false) orelse return false;
    while (at.parent_node) |parent| at = parent;
    return at == root;
}

/// `removeHeld` for a caller that removes `node` only to link it again in
/// the same algorithm - "insert"'s step 4.1, which takes a fragment's
/// children out to give them to the parent in step 7.3: a MOVE.
/// Blink and WebKit move a fragment's children with no bookkeeping beyond
/// the removal itself (ContainerNode::InsertBefore -> CollectChildrenAnd
/// RemoveFromOldParent, a NodeVector of the held children).
///
/// `hold` is the remover's: kept for the caller, or ended here with the removal (`remove`).
fn removeHeldMoving(
    node: anytype,
    suppress_observers: bool,
    comptime hold: RemoverHold,
) (DOMException || error{OutOfMemory})!void {
    _ = try removeOneOf(node, suppress_observers, hold, null);
}

const RemoverHold = enum { kept, ended };

/// What `dropChildren` has asked or done once for all of a parent's children, for one that goes by "remove" because somebody holds it: its styles
/// (`stylesOf`), step 3 (`rangesLeaveChildren`: no live range has an end in a child, or behind the first), and that step 17 tells nobody or is run
/// once, after the last. It stands until a step has acted.
const Common = struct { styles: ?style_engine.ChildList };

/// `removeHeldMoving`; `common`: of all the children that go with it, where they were asked together. Whether a step may have acted.
fn removeOneOf(node: anytype, suppress_observers: bool, comptime hold: RemoverHold, common: ?*const Common) (DOMException || error{OutOfMemory})!bool {
    // Step 1: Let parent be node's parent
    const parent = node.parent_node orelse {
        // Step 2: Assert parent is non-null
        // If parent is null, this is an error in the algorithm usage
        return error.HierarchyRequestError;
    };

    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): Blink's probe::WillRemoveDOMNode, while node still has its
    // parent (ContainerNode::WillRemoveChild and WillRemoveChildren, before
    // the removal and before any frame in it is disconnected).
    if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(node);

    // What the steps below ask of node's node document, which is parent's too, read once (Around).
    const removed: *NodeBase = @ptrCast(node);
    const parent_node: *NodeBase = @ptrCast(parent);
    var around: Around = .of(parent_node);
    listsHoldEach(removed, &around);

    // Step 3: Run the live range pre-remove steps
    if (common == null and around.seen.live_ranges_seen) runLiveRangePreRemoveSteps(removed);

    // Step 4: For each NodeIterator, run pre-remove steps
    if (around.seen.node_iterators_seen) runNodeIteratorPreRemoveSteps(node);

    // Step 5: Let oldPreviousSibling be node's previous sibling
    const oldPreviousSibling: ?*NodeBase = node.previousSibling();

    // Step 6: Let oldNextSibling be node's next sibling
    const oldNextSibling: ?*NodeBase = node.next_sibling;

    // Step 7: Remove node from its parent's children, with the remover's
    // hold (removeHeld).
    unlinkRemoved(removed, parent_node, &around, if (common) |those| if (those.styles) |*list| list else null else null, .remover);
    errdefer refcount.endRemovalHold(removed);

    // Step 11: "Let isParentConnected be parent's connected" - read before
    // any removing step runs.
    const parent_connected = parent.is_connected or parent.node_type == DOCUMENT_NODE;

    // The subtree leaves its old tree - its flags, its tree scope's maps, the form owners it
    // carried out, steps 8-10's slots - and then steps 12-14, the removing steps of node and of
    // each shadow-including descendant. A step that acted may have changed what is around.
    var acted = removedFrom(removed, parent_node, parent_connected, &around);
    if (acted) around = .of(parent_node);

    // Step 15: transient registered observers on node, for every observer
    // of an inclusive ancestor of parent that observes its subtree.
    // Steps 15 and 16 ask the document's bit once: no observer was ever
    // registered on one of its nodes, and neither step has anything to do.
    if (around.seen.mutation_observers_seen) {
        try createTransientObserversForRemovedNode(node, parent);

        // Step 16: If suppress observers flag is unset, queue a tree mutation record
        if (!suppress_observers) {
            var removed_nodes_buf: [1]*NodeBase = undefined;
            removed_nodes_buf[0] = node;
            queueTreeMutationRecord(
                parent,
                &[_]*NodeBase{},
                removed_nodes_buf[0..1],
                oldPreviousSibling,
                oldNextSibling,
            );
        }
    }

    // Step 17: Run the children changed steps for parent
    if (common != null and !acted) {
        around.stands(true);
    } else if (node_steps.runChildrenChangedIn(parent_node, .removed, around.seen)) {
        acted = true;
        around = .of(parent_node);
    } else around.stands(false);

    if (refcount.treeChecksOn()) {
        refcount.checkAround(@ptrCast(parent));
        refcount.checkAround(@ptrCast(node));
    }

    // `remove`'s end.
    if (hold == .ended) {
        // (A handler may have had another document adopt it.)
        if (if (around.isNamedBy(removed)) around.shared() else null) |document| refcount.endRemovalHoldIn(removed, document) else refcount.endRemovalHold(removed);
    }
    return acted;
}

/// "Remove" step 7 for `node`, `parent`'s child: unlink it (the links are the children,
/// NodeBase.children). `hold`: whether a remover holds it from here on (refcount.unlinkChildHeld). `styles`: as `linkInserted`.
inline fn unlinkRemoved(node: *NodeBase, parent: *NodeBase, around: *const Around, styles: ?*const style_engine.ChildList, comptime hold: refcount.UnlinkHold) void {
    // Its siblings, as steps 5 and 6 read them.
    const previous = node.previousSibling();
    const next = node.next_sibling;
    parent.unlinkChild(node);
    // The parent write, and the holds it moves (refcount, step 3); a wrapped
    // root leaves its old tree's opaque root (step 4).
    refcount.unlinkChildOf(node, around.shared(), hold);
    // The style invalidation's decision for this tree version move
    // (style/invalidation.zig childListChanged), with the siblings the node
    // had: for a document whose style was ever read.
    if (styles) |list| {
        list.changed(node, previous, next, false);
    } else if (around.seen.styles_read) style_engine.childListChanged(parent, node, previous, next, false);
    leftTree(node, parent);
}

// ============================================================================
// A direct writer's insertion and removal (lane ins653, GitHub #653)
// ============================================================================
//
// A node comes to an element, or goes from it, and nobody is told: there is no script to run, no reaction and no record to
// queue, and nothing to free that script has - so there is nothing for the binding to set up or put away around it
// (engines/v8/direct_members.zig). Each of the changes below asks every question before it writes, and a no,
// error.AskGeneric, means that nothing was done: the generic member begins at its first step. What hangs from the change -
// the counts, the tree's version with all that is kept against it, the style invalidation, the ID and name maps - follows
// through the functions "insert" and "remove" call. A Debug build then runs the steps the questions left out and fails if
// one acts, as "insert" and "remove" do for the ones they skip.
//
// Blink, WebKit and Gecko run every insertion through one path; a page's loop of appendChild and removeChild is mostly
// this one: an element or a text at a time, or an element with a few in it, in a document nothing watches.

/// How many nodes the questions read of a subtree that comes or goes. A larger one is the generic member's: a no after a long
/// read is work done twice. The first `asked_at_once` are asked as they are found, which most subtrees end within; then the rest
/// are counted, so a large one costs its questions no more than a few steps along its links.
const most_direct_nodes = 64;
const asked_at_once = 8;

/// What the questions have read of the nodes that come or go.
const Read = struct {
    nodes: usize = 0,
    /// A live range started or ended in one of them once (`NodeBase.ChildFacts.range_point`).
    range_point: bool = false,
    /// One of them is a custom element that is told of the change by a reaction (`toldByReaction`).
    customs: bool = false,
    /// One of them is a slot, in the tree of the node that comes or goes: not in the shadow tree of a host there. Read in a
    /// document with a shadow tree alone.
    slots: bool = false,
};

/// A node that comes to `parent`, and nobody is told: `ask` finds out, and `do` does it.
const Coming = struct {
    node: *NodeBase,
    parent: *NodeBase,
    /// The child it comes before; null for the end.
    child: ?*NodeBase,
    /// The document it is adopted from; null where it is in `parent`'s.
    old_document: ?*NodeBase,
    connected: bool,
    /// It has no child.
    leaf: bool,
    ranges: RangesOf,
    /// Written where `ranges` is `.counting`.
    counted: CountedRange,
    /// A leaf's own.
    attributes: element_data.Attributes,
    /// The steps of its insertion, and the parent's children changed steps.
    own: node_steps.Telling,
    children: node_steps.Telling,
    /// It is a custom element that is told, or has one under it (`Read.customs`).
    customs: bool,
    /// It is a slot, or has one under it (`Read.slots`).
    slots: bool,

    /// `parent`'s own questions are asked (`parentTellsNobody`), and `children` is what its children changed steps are.
    /// `leaving`: the child that goes first, `parent`'s or, where it is `node`, any parent's.
    inline fn ask(self: *Coming, node: *NodeBase, parent: *NodeBase, child: ?*NodeBase, children: node_steps.Telling, around: *const Around, leaving: ?*NodeBase) error{AskGeneric}!void {
        self.node = node;
        self.parent = parent;
        self.child = child;
        self.children = children;
        // "Ensure pre-insert validity" steps 2 to 5.
        switch (node.node_type) {
            ELEMENT_NODE, TEXT_NODE, COMMENT_NODE => {},
            else => return error.AskGeneric,
        }
        if (child) |reference| if (reference.parent_node != parent) return error.AskGeneric;

        // "Insert" step 7.1, adopt: a node with no parent, by then. Most name the document already, as all under them do; a copy
        // of a template's contents names the template's.
        if (node.parent_node != null and node != leaving) return error.AskGeneric;
        self.old_document = null;
        if (!around.isNamedBy(node)) self.old_document = adoptsFrom(node, around) orelse return error.AskGeneric;

        // Step 5, the live ranges with a boundary in parent.
        self.ranges = if (child != null and around.seen.live_ranges_seen) .of(around.document.?, parent, null, false, &self.counted) else .elsewhere;
        if (self.ranges == .told) return error.AskGeneric;

        self.connected = parent.is_connected;
        self.customs = false;
        self.leaf = isShadowIncludingLeaf(node);
        if (!self.leaf) {
            self.attributes = .none;
            // Step 2 of the validity: a node of a connected tree has no ancestor that is a root and no document.
            if ((!self.connected or node.parent_node != null) and isAbove(node, parent, around)) return error.AskGeneric;
            var read: Read = .{};
            self.own = subtreeTelling(.insertion, node, parent, self.connected, around, &read);
            if (self.own == .telling) return error.AskGeneric;
            self.customs = read.customs;
            self.slots = read.slots;
            if (comptime builtin.mode == .debug) invariant.assert(!isHostIncludingInclusiveAncestor(node, parent), @src());
            return;
        }
        self.slots = isSlotIn(node, around);
        // A node that has no child, no shadow root and no template contents is an ancestor of nothing but itself.
        if (node == parent or hostsTemplateContents(node)) return error.AskGeneric;

        // Steps 7.7.1 to 7.7.2, then 7.7.3 and 10 to 12.
        if (self.connected and customElementStepsDueConnected(node)) {
            if (!isCustom(node) or !toldByReaction(node)) return error.AskGeneric;
            self.customs = true;
        }
        self.attributes = .of(node);
        if (!leafTellsNobody(node, parent, self.attributes, self.connected, around)) return error.AskGeneric;
        self.own = node_steps.insertionTelling(node, parent, self.connected, self.attributes, around.seen);
        if (self.own == .telling) return error.AskGeneric;
    }

    inline fn do(self: *const Coming, around: *const Around) void {
        const node = self.node;
        const parent = self.parent;
        if (self.ranges == .counting) if (self.counted.alone) self.counted.count(parent, self.child.?, .in) else runLiveRangeInsertSteps(parent, self.child.?, 1);
        if (self.old_document) |old| adoptPlainTree(node, old, around);
        linkInserted(node, parent, self.child, around, null, null);
        if (self.leaf) leafJoins(node, parent, self.connected, self.attributes) else subtreeJoins(node, parent, self.connected, around);
        // Steps 7.4 to 7.6 signal slots, whose event is a task's: no script runs here.
        if (slotsMayHear(node, parent, self.slots, around)) insertionSlotSteps(node, parent, around);
        // CDP's DOM agents hear of it where "insert" tells them (stepsBeforeInsertion): a probe runs no script and changes
        // no tree (inspector_probes.VTable), and an agent that drives a page has one enabled for as long as it does.
        if (inspector_probes.active()) inspector_probes.didInsertDOMNode(node);
        // Steps 7.7.3 and 9. An insertion step that acted may have given the document what a children changed step is for.
        if (self.own == .quiet and if (self.leaf) node_steps.runInsertionFor(node, self.attributes, around.seen) else runInsertionStepsOf(node, around)) {
            work_counts.add(.children_steps);
            _ = node_steps.runChildrenChanged(parent, .inserted);
        } else {
            if (self.children == .quiet) runQuietSteps(parent, .inserted, around);
            if (node_steps.auditingNow()) auditInserted(node, parent, self.children, false, around);
        }
        if (self.customs) oweReactions(node, .connected);
        if (refcount.treeChecksOn()) refcount.checkAround(parent);
    }
};

/// `parent`'s child that goes, and nobody is told: `ask` finds out, and `do` does it.
const Going = struct {
    node: *NodeBase,
    parent: *NodeBase,
    connected: bool,
    leaf: bool,
    ranges: RangesOf,
    /// Written where `ranges` is `.counting`.
    counted: CountedRange,
    attributes: element_data.Attributes,
    own: node_steps.Telling,
    children: node_steps.Telling,
    /// As `Coming.customs`, and as `Coming.slots`.
    customs: bool,
    slots: bool,
    /// A node comes to the same parent at once, whose children changed steps then run for both.
    another_comes: bool = false,

    /// As `Coming.ask`.
    inline fn ask(self: *Going, node: *NodeBase, parent: *NodeBase, children: node_steps.Telling, around: *const Around) error{AskGeneric}!void {
        listsHoldEach(node, around);
        self.node = node;
        self.parent = parent;
        self.children = children;
        self.another_comes = false;
        self.customs = false;
        self.connected = parent.is_connected;
        self.leaf = isShadowIncludingLeaf(node);
        // Two trees are left when node is gone. The parent's is held by its document, or by a holder of parent's own, as its
        // wrapper is; one that was held by node alone is garbage from here on.
        if (!self.connected and !refcount.isHeld(parent)) return error.AskGeneric;
        // And node's. Where nothing in it is held it is garbage at once: the unlink queues it for its teardown
        // (refcount_teardown.settle), which the binding's exit may run, and no step has work with it after that.
        const dead = node.subtree_holds == 0;
        if (dead and around.seen.shadow_trees_seen and shadow_dom_algorithms.slotStepsApply(node, parent)) return error.AskGeneric;

        // Step 4, and step 3 for a node with nothing under it where a range could be.
        if (around.seen.node_iterators_seen) return error.AskGeneric;
        self.ranges = .elsewhere;
        if (self.leaf and around.seen.live_ranges_seen) self.ranges = .of(around.document.?, parent, node, node.child_facts.range_point, &self.counted);
        if (self.ranges == .told) return error.AskGeneric;
        if (!self.leaf) {
            self.attributes = .none;
            var read: Read = .{};
            self.own = subtreeTelling(.removal, node, parent, self.connected, around, &read);
            if (self.own == .telling or (dead and (self.own != .none or read.customs))) return error.AskGeneric;
            self.customs = read.customs;
            self.slots = read.slots;
            if (around.seen.live_ranges_seen) self.ranges = .of(around.document.?, parent, node, read.range_point, &self.counted);
            if (self.ranges == .told) return error.AskGeneric;
            return;
        }
        self.slots = isSlotIn(node, around);
        // Step 12, disconnectedCallback, and the form owner of a control that is a custom element.
        if (isCustom(node)) {
            if (dead or !toldByReaction(node)) return error.AskGeneric;
            self.customs = self.connected;
        }
        self.attributes = .of(node);
        if (!leafTellsNobody(node, parent, self.attributes, self.connected, around)) return error.AskGeneric;
        self.own = node_steps.removalTelling(node, parent, self.connected, self.attributes, around.seen);
        if (self.own == .telling or (dead and self.own != .none)) return error.AskGeneric;
    }

    /// `styles`: `parent`'s, where several of its children go in one change (`stylesOf`).
    inline fn do(self: *const Going, around: *const Around, styles: ?*const style_engine.ChildList) void {
        const node = self.node;
        const parent = self.parent;
        // CDP's DOM agents, while node still has its parent, as "remove" tells them.
        if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(node);
        if (self.ranges == .counting) if (self.counted.alone) self.counted.count(parent, node, .out) else runLiveRangePreRemoveSteps(node);
        unlinkRemoved(node, parent, around, styles, .none);
        if (self.leaf) leafLeaves(node, parent, self.attributes) else subtreeLeaves(node, parent, around);
        // Steps 8 to 10, which signal slots.
        if (slotsMayHear(node, parent, self.slots, around)) removingSlotSteps(node, parent, around);
        // Steps 13, 14 and 17.
        if (self.own == .quiet) _ = if (self.leaf) node_steps.runRemovingFor(node, parent, self.attributes, around.seen) else runRemovingStepsOf(node, parent, around);
        if (self.children == .quiet and !self.another_comes) runQuietSteps(parent, .removed, around);
        if (self.customs) oweReactions(node, .disconnected);
        if (node_steps.auditingNow()) auditRemoved(node, parent, self.own, self.children, self.another_comes, around);
        if (refcount.treeChecksOn()) {
            refcount.checkAround(parent);
            refcount.checkAround(node);
        }
    }
};

/// Whether `node`, with nothing under it, is a slot, in a document that has seen a shadow tree.
inline fn isSlotIn(node: *NodeBase, around: *const Around) bool {
    return around.seen.shadow_trees_seen and slot_helpers.isSlot(node);
}

/// Whether a slot may hear of `node`, which comes to `parent` or goes from it ("insert" steps 7.4 to 7.6, "remove" steps 8 to
/// 10): `parent` is a shadow host or a slot, or `slots`, there is one in the tree of `node`. Any other node, in a page with a
/// component somewhere, costs these questions, and not the way to the root of `parent`.
inline fn slotsMayHear(node: *NodeBase, parent: *NodeBase, slots: bool, around: *const Around) bool {
    if (!around.seen.shadow_trees_seen) return false;
    if (node_steps.auditingNow()) invariant.assert(slots or !shadow_dom_algorithms.hasInclusiveDescendantSlot(node), @src());
    return slots or parent.is_shadow_host or slot_helpers.isSlot(parent);
}

/// The children changed steps of `parent` that tell nobody (`node_steps.Telling.quiet`), run by a direct writer.
inline fn runQuietSteps(parent: *NodeBase, change: ChildrenChange, around: *const Around) void {
    work_counts.add(.children_steps);
    _ = node_steps.runChildrenChangedIn(parent, change, around.seen);
}

/// What `parent`'s children changed steps are, once its own questions are asked.
inline fn askParent(parent: *NodeBase, comptime change: Change, around: *const Around) error{AskGeneric}!node_steps.Telling {
    if (!parentTellsNobody(parent, change, around)) return error.AskGeneric;
    const children = node_steps.childrenChangedTelling(parent, around.seen);
    if (children == .telling) return error.AskGeneric;
    return children;
}

/// "Append" of `node` to `parent`, or "pre-insert" before `child`, `parent`'s, where nobody is told.
pub fn insertDirectly(node: *NodeBase, parent: *NodeBase, child: ?*NodeBase) error{AskGeneric}!void {
    if (node.node_type == DOCUMENT_FRAGMENT_NODE) return insertChildrenDirectly(node, parent, child);
    if (node.parent_node) |from| {
        // It goes from there first, as "adopt" takes it ("insert" step 7.1). "Pre-insert" step 3: before itself is before its
        // next sibling.
        if (child) |reference| if (reference.parent_node != parent) return error.AskGeneric;
        return exchange(from, node, parent, node, if (child == node) node.next_sibling else child, .insert);
    }
    const around: Around = .of(parent);
    const children = askParent(parent, .insertion, &around) catch return error.AskGeneric;
    var coming: Coming = undefined;
    try coming.ask(node, parent, child, children, &around, null);
    coming.do(&around);
}

/// The child before which the nodes of a call come, once those of them that have a place under the parent have left it: the
/// standard finds it after "converting nodes into a node", from a sibling that is none of them.
pub const Reference = union(enum) {
    /// This child; null for the end.
    child: ?*NodeBase,
    /// The next one after this child; null for the first.
    after: ?*NodeBase,

    pub const end: Reference = .{ .child = null };
    pub const start: Reference = .{ .after = null };

    inline fn in(self: Reference, parent: *NodeBase) ?*NodeBase {
        return switch (self) {
            .child => |child| child,
            .after => |sibling| if (sibling) |before| before.next_sibling else parent.firstChild(),
        };
    }
};

/// "Convert nodes into a node" of what `append` and its like are called with, and "pre-insert" of that into `parent`, where
/// nobody is told.
pub inline fn insertNodesDirectly(given: *const CallNodes, parent: *NodeBase, reference: Reference) error{AskGeneric}!void {
    if (given.count != 1) return severalDirectly(given, parent, reference, .none);
    if (given.nodes[0]) |node| return insertDirectly(node, parent, reference.in(parent));
    return insertTextDirectly(given.textAt(0) orelse return error.AskGeneric, parent, reference.in(parent));
}

/// ... and "replace" of `child`, `parent`'s, with it. `reference`: the child that comes after them.
pub inline fn replaceWithNodesDirectly(child: *NodeBase, given: *const CallNodes, parent: *NodeBase, reference: Reference) error{AskGeneric}!void {
    if (given.count != 1) return severalDirectly(given, parent, reference, .{ .child = child });
    // One that has a place goes from there, which is a change of two parents.
    if (given.nodes[0]) |node| return if (node.parent_node == null or node == child) replaceDirectly(child, node, parent) else severalDirectly(given, parent, reference, .{ .child = child });
    return replaceWithTextDirectly(child, given.textAt(0) orelse return error.AskGeneric, parent);
}

/// ... and "replace all" with it within `parent`.
pub inline fn replaceAllWithNodesDirectly(given: *const CallNodes, parent: *NodeBase) error{AskGeneric}!void {
    if (given.count == 0) return replaceAllDirectly(null, parent);
    if (given.count != 1) return severalDirectly(given, parent, .end, .all);
    if (given.nodes[0]) |node| {
        const old = parent.firstChild();
        const one = old == null or old.?.next_sibling == null;
        return if (one and (node.parent_node == null or node == old)) replaceAllDirectly(node, parent) else severalDirectly(given, parent, .end, .all);
    }
    const text = given.textAt(0) orelse return error.AskGeneric;
    // An empty Text is one, and `textContent = ''` makes none.
    return if (text.len == 0) error.AskGeneric else replaceAllWithTextDirectly(parent, text);
}

/// `insertDirectly` of a new Text whose data is `string`: its bytes, or the text of the String that they are (`*CallText`;
/// dom.character_data setLeafData).
pub noinline fn insertTextDirectly(string: anytype, parent: *NodeBase, child: ?*NodeBase) error{AskGeneric}!void {
    const around: Around = .of(parent);
    // Before the Text is made, so that a parent that somebody listens to costs none.
    const children = askParent(parent, .insertion, &around) catch return error.AskGeneric;
    const text = try newTextFor(parent, &around, string);
    var coming: Coming = undefined;
    coming.ask(text, parent, child, children, &around, null) catch {
        dropNewText(text);
        return error.AskGeneric;
    };
    coming.do(&around);
}

/// `replaceDirectly` with a new Text whose data is `string`.
noinline fn replaceWithTextDirectly(child: *NodeBase, string: anytype, parent: *NodeBase) error{AskGeneric}!void {
    const around: Around = .of(parent);
    _ = askParent(parent, .removal, &around) catch return error.AskGeneric;
    const text = try newTextFor(parent, &around, string);
    replaceDirectly(child, text, parent) catch {
        dropNewText(text);
        return error.AskGeneric;
    };
}

/// A new Text whose data is `string`, for a place within `parent`: no part of the tree yet.
inline fn newTextFor(parent: *NodeBase, around: *const Around, string: anytype) error{AskGeneric}!*NodeBase {
    return node_copy.newTextUnder(parent, around.document orelse return error.AskGeneric, around.counts orelse return error.AskGeneric, string) catch error.AskGeneric;
}

/// `newTextFor`'s node, which nothing but its maker ever knew.
fn dropNewText(text: *NodeBase) void {
    interfaces.Text.deinit(text.instance());
}

/// "Split" of the Text `node` at `offset` (DOM 4.12), where nobody is told: the new Text, with the data from there on, right behind
/// `node` where that has a parent. `error.AskGeneric`, with nothing done, where somebody is, where a range stands in the text or
/// beside it (steps 7.2 to 7.5), past the end of the data, and between the two halves of a pair of surrogates.
///
/// What the insertion (step 7.1) and "replace data" (step 8) ask is asked, and every byte taken, before the first of the two is done;
/// the text loses its end first, which can fail, and then gets its sibling, which cannot. Nobody reads the tree in between.
pub fn splitTextDirectly(node: *NodeBase, offset: u32) error{AskGeneric}!*NodeBase {
    if (node.node_type != TEXT_NODE) return error.AskGeneric;
    const data: character_data.Data = .ofLeaf(node);
    const kept = data.between(0, offset) orelse return error.AskGeneric;
    const split = data.between(offset, data.getLength()) orelse return error.AskGeneric;
    const around: Around = .of(node);
    const document = around.document orelse return error.AskGeneric;
    const parent = node.parent_node orelse {
        // It is a tree of its own from the start.
        const counts = around.counts orelse return error.AskGeneric;
        const text = node_copy.newUnplaced(interfaces.Text, document, node.instance().ctx, .{ .data = split }) orelse return error.AskGeneric;
        refcount.copyStandsAlone(text, counts);
        errdefer @import("node_creation.zig").destroyUninserted(text.instance());
        try setDataDirectly(node, kept);
        return text;
    };
    if (around.seen.live_ranges_seen and RangesOf.of(document, parent, null, false, null) != .elsewhere) return error.AskGeneric;
    const children = askParent(parent, .insertion, &around) catch return error.AskGeneric;
    const text = try newTextFor(node, &around, split);
    errdefer dropNewText(text);
    var coming: Coming = undefined;
    try coming.ask(text, parent, node.next_sibling, children, &around, null);
    try setDataDirectly(node, kept);
    // The parent's steps for the data, which told nobody, may have given the document a fact that those of the insertion ask for.
    const now: Around = .of(node);
    coming.do(&now);
    return text;
}

/// What goes from the parent of a call's nodes beside what comes.
const Old = union(enum) { none, child: *NodeBase, all };

/// What the nodes that a call is given are together, as they come out of the DocumentFragment that the standard puts them into.
const Listed = struct {
    own: node_steps.Telling = .none,
    read: Read = .{},

    /// `node` is one of them, with no parent but the fragment, in no document.
    inline fn ask(self: *Listed, node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around) error{AskGeneric}!void {
        switch (subtreeTelling(.passage, node, parent, connected, around, &self.read)) {
            .none => {},
            .quiet => self.own = .quiet,
            .telling => return error.AskGeneric,
        }
    }
};

/// "Convert nodes into a node" of several, or of none, and what the member does with the DocumentFragment that makes, where
/// nobody is told: each of the nodes leaves the parent it has, `old` goes from `parent`, and the nodes come to `parent`, in
/// order. The fragment is seen by nobody: no record names it, and an agent of a DevTools client would. A range that is in one
/// of the nodes would go to it ("remove" step 4, as the fragment's children go from it), so such a node is the generic
/// member's.
noinline fn severalDirectly(given: *const CallNodes, parent: *NodeBase, reference: Reference, old: Old) error{AskGeneric}!void {
    if (given.count == 0 or inspector_probes.active() or node_steps.removesDetached()) return error.AskGeneric;
    const around: Around = .of(parent);
    const children = askParent(parent, .insertion, &around) catch return error.AskGeneric;
    const connected = parent.is_connected;
    // "Ensure pre-insert validity" step 2: a node with no parent is an ancestor of `parent` only as the root of its tree,
    // which a node of a document's tree has not - or, with a host under it, as the root of its host's.
    const root = if (connected) null else rootOf(parent);
    const hosted = root != null and root.?.rc_flags.hosted;
    const nodes = given.given();
    var listed: Listed = .{};
    var moves = switch (old) {
        .none => false,
        .child => true,
        .all => parent.firstChild() != null,
    };
    for (nodes, 0..) |argument, i| {
        const node = argument orelse continue;
        switch (node.node_type) {
            ELEMENT_NODE, TEXT_NODE, COMMENT_NODE => {},
            else => return error.AskGeneric,
        }
        if (node == root or !around.isNamedBy(node) or (hosted and isAbove(node, parent, &around))) return error.AskGeneric;
        // Twice the same one is once, in the later place.
        for (nodes[0..i]) |other| if (other == node) return error.AskGeneric;
        if (node.parent_node != null) moves = true;
        try listed.ask(node, parent, connected, &around);
    }
    if (listed.read.range_point and around.seen.live_ranges_seen) return error.AskGeneric;
    if (moves) return severalMoving(given, parent, reference, old, children, &listed, around);

    const child = reference.in(parent);
    // "Insert" step 5.
    const ranges: RangesOf = if (child != null and around.seen.live_ranges_seen) .of(around.document.?, parent, null, false, null) else .elsewhere;
    if (ranges == .told) return error.AskGeneric;
    if (given.texts != 0) try makeTexts(given, parent, connected, &around, &listed);
    placeNodes(@ptrCast(nodes), parent, child, connected, ranges, listed.own, children, null, listed.read, around);
}

/// The most children that go from their parents in one direct call.
const most_going = 8;

/// `severalDirectly` where one of the nodes has a parent, or an old child goes, with the nodes' own questions asked. This
/// function declares the list of those that go and nothing else, unfilled: ReleaseSafe's 0xAA fill would write all of it for
/// one that goes (the user's approval, 2026-11-06 18:04 UTC: "ok to turn off ReleaseSafe's safety around the buffer").
/// severalMovingWith, which uses it, keeps every check, and reads the part it has just written.
noinline fn severalMoving(given: *const CallNodes, parent: *NodeBase, reference: Reference, old: Old, children: node_steps.Telling, listed: *Listed, around: Around) error{AskGeneric}!void {
    @setRuntimeSafety(false);
    var buffer: [most_going]Going = undefined;
    return severalMovingWith(&buffer, given, parent, reference, old, children, listed, around);
}

fn severalMovingWith(buffer: *[most_going]Going, given: *const CallNodes, parent: *NodeBase, reference: Reference, old: Old, children: node_steps.Telling, listed: *Listed, given_around: Around) error{AskGeneric}!void {
    var around = given_around;
    const nodes = given.given();
    var going: Leaving = .{ .nodes = buffer };
    // One node alone goes into no DocumentFragment: "replace all" removes the old children (step 5), and takes the node from
    // the place it has only as it inserts it. One that is under an old child is in another tree by then.
    const old_first = old == .all and given.count == 1;
    if (old_first) {
        if (nodes[0].?.parent_node) |from| if (from != parent and isUnderOneOf(from, &.{parent})) return error.AskGeneric;
        try going.askChildrenOf(parent, &.{}, &around);
    }
    var apart = false;
    for (nodes) |argument| {
        const node = argument orelse continue;
        const from = node.parent_node orelse continue;
        if (old_first and from == parent) break;
        if (from != going.from) {
            // One of the nodes that is above another's parent is so no more when that one goes, and one that is above `parent`
            // is an error by then.
            if (from != parent) {
                if (isUnderOneOf(from, nodes)) return error.AskGeneric;
                apart = true;
            }
            try going.askParentOf(from, &around);
        }
        try going.ask(node, &around);
    }
    if (apart and isUnderOneOf(parent, nodes)) return error.AskGeneric;
    // "Insert" step 5, whatever goes from `parent`.
    if (around.seen.live_ranges_seen and RangesOf.of(around.document.?, parent, null, false, null) != .elsewhere) return error.AskGeneric;
    switch (old) {
        .none => {},
        // `replaceWith` of a node that is among the nodes: it went with them.
        .child => |child| if (std.mem.indexOfScalar(?*NodeBase, nodes, child) == null) {
            if (going.from != parent) try going.askParentOf(parent, &around);
            try going.ask(child, &around);
        },
        .all => if (!old_first) try going.askChildrenOf(parent, nodes, &around),
    }
    if (given.texts != 0) try makeTexts(given, parent, parent.is_connected, &around, listed);

    // Every question is asked. The parent's children changed steps run for its new children, and so for those that go.
    going.do(parent, true, &around);
    if (comptime builtin.mode == .debug) {
        _ = askParent(parent, .insertion, &around) catch invariant.fail(@src(), "a node that went told its parent something");
        var again: Listed = .{};
        for (nodes) |node| again.ask(node.?, parent, parent.is_connected, &around) catch invariant.fail(@src(), "a node that could come to its parent cannot, now that others went");
    }
    placeNodes(@ptrCast(nodes), parent, reference.in(parent), parent.is_connected, .elsewhere, listed.own, children, null, listed.read, around);
}

/// The children that go in one direct call, in order.
const Leaving = struct {
    nodes: *[most_going]Going,
    count: usize = 0,
    /// The parent asked last, and what its children changed steps are.
    from: ?*NodeBase = null,
    children: node_steps.Telling = .none,

    fn askParentOf(self: *Leaving, from: *NodeBase, around: *const Around) error{AskGeneric}!void {
        self.children = askParent(from, .removal, around) catch return error.AskGeneric;
        self.from = from;
    }

    /// Every child of `parent` goes that is none of `but_for`, in tree order.
    fn askChildrenOf(self: *Leaving, parent: *NodeBase, but_for: []const ?*NodeBase, around: *const Around) error{AskGeneric}!void {
        if (self.from != parent) try self.askParentOf(parent, around);
        var at = parent.firstChild();
        while (at) |child| : (at = child.next_sibling) if (std.mem.indexOfScalar(?*NodeBase, but_for, child) == null) try self.ask(child, around);
    }

    /// `node`, a child of `from`, goes, and no range starts or ends in it or beside it.
    fn ask(self: *Leaving, node: *NodeBase, around: *const Around) error{AskGeneric}!void {
        if (self.count == most_going) return error.AskGeneric;
        const going = &self.nodes[self.count];
        try going.ask(node, self.from.?, self.children, around);
        if (going.ranges != .elsewhere) return error.AskGeneric;
        self.count += 1;
    }

    /// Each goes, in order. `more_come`: nodes come to `parent` after them. Where one run of `parent`'s children changed steps
    /// does for several changes, the last of them makes it.
    fn do(self: *Leaving, parent: *NodeBase, more_come: bool, around: *Around) void {
        const one_run = node_steps.oneChildrenRunDoes(parent);
        var styles: ?style_engine.ChildList = if (self.count > 1) stylesOf(parent, around) else null;
        for (self.nodes[0..self.count], 1..) |*each, at| {
            each.another_comes = one_run and each.parent == parent and (more_come or at != self.count);
            each.do(around, if (each.parent != parent) null else if (styles) |*list| list else null);
            // As in `exchange`: a quiet step may have given the document a fact.
            if (each.own == .quiet or (each.children == .quiet and !each.another_comes)) {
                around.* = .of(parent);
                if (styles != null) styles = stylesOf(parent, around);
            }
        }
    }
};

/// "Replace all" with nothing within `parent`, which has several children: a few. The list of them is unfilled, as
/// `severalMoving`'s is, by the approval cited there.
noinline fn clearDirectly(parent: *NodeBase) error{AskGeneric}!void {
    @setRuntimeSafety(false);
    var buffer: [most_going]Going = undefined;
    return clearWith(&buffer, parent);
}

fn clearWith(buffer: *[most_going]Going, parent: *NodeBase) error{AskGeneric}!void {
    // A long list costs its no a few steps along its links.
    var count: usize = 0;
    var at = parent.firstChild();
    while (at) |child| : (at = child.next_sibling) {
        if (count == most_going) return error.AskGeneric;
        count += 1;
    }
    var around: Around = .of(parent);
    var going: Leaving = .{ .nodes = buffer };
    try going.askChildrenOf(parent, &.{}, &around);
    going.do(parent, false, &around);
}

/// Whether `node` is one of `nodes` or under one, in the tree of its own or, from its shadow root on, of its host's.
fn isUnderOneOf(node: *NodeBase, nodes: []const ?*NodeBase) bool {
    var at: ?*NodeBase = node;
    while (at) |above| : (at = refcount.hostIncludingParent(above)) if (std.mem.indexOfScalar(?*NodeBase, nodes, above) != null) return true;
    return false;
}

/// Whether `node`, which comes to `parent`, is a host-including inclusive ancestor of it ("ensure pre-insert validity" step 2):
/// no template's contents are asked for, since a node with a template under it is the generic member's.
inline fn isAbove(node: *NodeBase, parent: *NodeBase, around: *const Around) bool {
    if (!around.seen.shadow_trees_seen) return tree_helpers.isInclusiveDescendant(node, parent);
    var at: ?*NodeBase = parent;
    while (at) |above| : (at = refcount.hostIncludingParent(above)) if (above == node) return true;
    return false;
}

/// "Convert nodes into a node" step 1: a new Text for each string of `given`, in its place there. On a no there is none.
noinline fn makeTexts(given: *const CallNodes, parent: *NodeBase, connected: bool, around: *const Around, listed: *Listed) error{AskGeneric}!void {
    const nodes = given.given();
    var made: [call_lists.most]u8 = undefined;
    var count: usize = 0;
    errdefer for (made[0..count]) |at| dropNewText(nodes[at].?);
    for (nodes, 0..) |*argument, at| {
        if (argument.* != null) continue;
        const text = try newTextFor(parent, around, given.textAt(at) orelse return error.AskGeneric);
        argument.* = text;
        made[count] = @intCast(at);
        count += 1;
        try listed.ask(text, parent, connected, around);
    }
}

fn rootOf(node: *NodeBase) *NodeBase {
    var root = node;
    while (root.parent_node) |above| root = above;
    return root;
}

/// "Insert" steps 5, 7 and 9 of `nodes`, none of which has a parent by now, as a direct writer's questions found them:
/// `ranges` of `parent`, `own` steps of theirs, `children` changed steps of `parent`. `from`: the document each is adopted
/// from, where it is another. `read`: what was read of them all.
fn placeNodes(nodes: []const *NodeBase, parent: *NodeBase, child: ?*NodeBase, connected: bool, ranges: RangesOf, own: node_steps.Telling, children: node_steps.Telling, from: ?*NodeBase, read: Read, given: Around) void {
    var around = given;
    if (ranges == .counting) runLiveRangeInsertSteps(parent, child.?, nodes.len);
    // Step 7.
    var acted = false;
    var styles: ?style_engine.ChildList = if (nodes.len > 1) stylesOf(parent, &around) else null;
    for (nodes) |node| {
        if (from) |old_document| adoptPlainTree(node, old_document, &around);
        linkInserted(node, parent, child, &around, if (styles) |*list| list else null, null);
        subtreeJoins(node, parent, connected, &around);
        if (slotsMayHear(node, parent, read.slots, &around)) insertionSlotSteps(node, parent, &around);
        if (inspector_probes.active()) inspector_probes.didInsertDOMNode(node);
        if (own == .quiet and runInsertionStepsOf(node, &around)) {
            acted = true;
            around = .of(parent);
            if (styles != null) styles = stylesOf(parent, &around);
        } else if (node_steps.auditingNow()) auditInserted(node, parent, .quiet, children == .quiet, &around);
    }
    // Step 9.
    if (nodes.len != 0) {
        if (acted) {
            work_counts.add(.children_steps);
            _ = node_steps.runChildrenChanged(parent, .inserted);
        } else if (children == .quiet) {
            runQuietSteps(parent, .inserted, &around);
            if (node_steps.auditingNow()) around.stands(false);
        } else if (node_steps.auditingNow()) invariant.assert(!node_steps.runChildrenChangedIn(parent, .inserted, around.seen), @src());
    }
    if (read.customs) for (nodes) |node| oweReactions(node, .connected);
    if (refcount.treeChecksOn()) refcount.checkAround(parent);
}

/// "Remove" `node`, `parent`'s child, where nobody is told.
pub fn removeDirectly(node: *NodeBase, parent: *NodeBase) error{AskGeneric}!void {
    if (node.parent_node != parent) return error.AskGeneric;
    const around: Around = .of(parent);
    const children = askParent(parent, .removal, &around) catch return error.AskGeneric;
    var going: Going = undefined;
    try going.ask(node, parent, children, &around);
    going.do(&around, null);
}

/// "Replace" `child`, `parent`'s, with `node`, where nobody is told: "remove" and "insert", as the algorithm has them, with
/// what both ask asked before the first. A `node` that has another parent is the generic member's.
pub fn replaceDirectly(child: *NodeBase, node: *NodeBase, parent: *NodeBase) error{AskGeneric}!void {
    if (child.parent_node != parent) return error.AskGeneric;
    return exchange(parent, child, parent, node, child.next_sibling, .replace);
}

/// "Replace all" with `node`, or for null with nothing, within `parent`, where nobody is told: of one child or none, with a
/// DocumentFragment's children where there is none, and with nothing of a few.
pub fn replaceAllDirectly(node: ?*NodeBase, parent: *NodeBase) error{AskGeneric}!void {
    const old = parent.firstChild();
    if (old == null) if (node) |fragment| if (fragment.node_type == DOCUMENT_FRAGMENT_NODE) return insertChildrenDirectly(fragment, parent, null);
    if (old) |child| if (child.next_sibling != null) return if (node == null) clearDirectly(parent) else error.AskGeneric;
    return exchange(parent, old, parent, node, null, .replace);
}

/// `old`, `from`'s child, goes, and then `new` comes to `parent`, before `reference`: each where there is one. `algorithm` is
/// "insert" for the node that has a parent, which "adopt" takes it from, and the one that removes the child itself.
fn exchange(from: *NodeBase, old: ?*NodeBase, parent: *NodeBase, new: ?*NodeBase, reference: ?*NodeBase, algorithm: enum { insert, replace }) error{AskGeneric}!void {
    var around: Around = .of(parent);
    // What is asked below of `from` and of what goes from it is asked with what `parent`'s document has seen, so one that is in
    // another document is the generic member's: that one may have a shadow tree in it where `parent`'s never had any.
    if (from != parent and !around.isNamedBy(from)) return error.AskGeneric;
    const left = askParent(from, .removal, &around) catch return error.AskGeneric;
    const children = if (from == parent) left else askParent(parent, .insertion, &around) catch return error.AskGeneric;
    var going: Going = undefined;
    var coming: Coming = undefined;
    if (old) |node| try going.ask(node, from, left, &around);
    if (new) |node| try coming.ask(node, parent, reference, children, &around, old);
    // One range may count both, and the second change is made of offsets that the first has moved.
    going.counted.alone = false;
    coming.counted.alone = false;
    if (old != null) {
        if (new != null and from == parent and left == .quiet) going.another_comes = node_steps.oneChildrenRunDoes(parent);
        // "Insert" counts the node's new place among the parent's children (step 5) before "adopt" takes it from the old one
        // (step 7.1): a boundary between the two is moved by both. "Replace" removes the child first (step 11).
        if (algorithm == .insert and coming.ranges == .counting) {
            runLiveRangeInsertSteps(parent, reference.?, 1);
            coming.ranges = .elsewhere;
        }
        going.do(&around, null);
        // A quiet step may have given the document a fact, for the steps that are left to be asked again of. It ran no
        // script, so no observer, range, iterator or shadow tree is among them.
        if (going.own == .quiet or (going.children == .quiet and !going.another_comes)) around = .of(parent);
        if (comptime builtin.mode == .debug) if (new) |node| {
            var again: Coming = undefined;
            const still = askParent(parent, .insertion, &around) catch invariant.fail(@src(), "a node that went told its parent something");
            again.ask(node, parent, reference, still, &around, null) catch invariant.fail(@src(), "a node that could come to its parent cannot, now that another went");
        };
    }
    if (new != null) coming.do(&around);
}

/// `insertDirectly` of a DocumentFragment: its children come to `parent`, in order. This function declares the list of them
/// and nothing else, unfilled: ReleaseSafe's 0xAA fill would write 512 bytes for every insertion of a fragment (the user's
/// approval, 2026-11-06 18:04 UTC: "ok to turn off ReleaseSafe's safety around the buffer"). insertChildrenWith, which uses
/// it, keeps every check, and reads the part it has just written.
fn insertChildrenDirectly(fragment: *NodeBase, parent: *NodeBase, child: ?*NodeBase) error{AskGeneric}!void {
    @setRuntimeSafety(false);
    var buffer: [most_direct_nodes]*NodeBase = undefined;
    return insertChildrenWith(&buffer, fragment, parent, child);
}

fn insertChildrenWith(buffer: *[most_direct_nodes]*NodeBase, fragment: *NodeBase, parent: *NodeBase, child: ?*NodeBase) error{AskGeneric}!void {
    var around: Around = .of(parent);
    const children = askParent(parent, .insertion, &around) catch return error.AskGeneric;
    // A copy of a template's contents is in the document of the template's, from which its children are adopted (step 7.1). It
    // stays there itself.
    const foreign = !around.isNamedBy(fragment);
    const within: Around = if (foreign) .of(fragment) else around;
    if (foreign and !leavesNoFact(&within, &around)) return error.AskGeneric;
    // The fragment's children go from it, which an observer of it hears ("insert" step 4.2). An iterator may be in it.
    const left = askParent(fragment, .removal, &within) catch return error.AskGeneric;
    if (node_steps.removesDetached()) return error.AskGeneric;
    if (around.seen.node_iterators_seen) return error.AskGeneric;
    if (child) |reference| if (reference.parent_node != parent) return error.AskGeneric;
    const connected = parent.is_connected;
    if (!connected and isAbove(fragment, parent, &around)) return error.AskGeneric;
    var own: node_steps.Telling = .none;
    var count: usize = 0;
    var read: Read = .{ .range_point = fragment.child_facts.range_point };
    var at = fragment.firstChild();
    while (at) |node| : (at = node.next_sibling) {
        // Every node counts for one that is read, so there is a place for it.
        switch (subtreeTelling(.passage, node, parent, connected, &around, &read)) {
            .none => {},
            .quiet => own = .quiet,
            .telling => return error.AskGeneric,
        }
        if (foreign and !adoptsPlainlyWhole(node)) return error.AskGeneric;
        buffer[count] = node;
        count += 1;
    }
    const nodes = buffer[0..count];
    // A range may be in it too, and step 5's are those that start or end in parent.
    const ranges: RangesOf = if (around.seen.live_ranges_seen) .ofPassage(around.document.?, fragment, if (child != null) parent else null, read.range_point) else .elsewhere;
    if (ranges == .told) return error.AskGeneric;

    // Step 4.1. The remover's hold keeps each until its link ends it.
    for (nodes) |node| {
        listsHoldEach(node, &within);
        if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(node);
        unlinkRemoved(node, fragment, &within, null, .remover);
        if (left == .quiet) runQuietSteps(fragment, .removed, &within);
        if (node_steps.auditingNow()) auditRemoved(node, fragment, .none, left, false, &within);
    }
    if (left == .quiet) {
        // What a step has just given the old document goes along like every other fact.
        if (foreign) carryDocumentBits(within.document, around.document.?);
        around = .of(parent);
    }
    placeNodes(nodes, parent, child, connected, ranges, own, children, if (foreign) within.document.? else null, read, around);
    if (refcount.treeChecksOn()) refcount.checkAround(fragment);
}

/// The document that `node`, which has no parent, is adopted from into the one `around` is of, where a direct change can do
/// that: "adopt" step 3 changes no more of any node of its tree than `adoptPlainTree` does, and brings the new document no
/// fact it has not. Or null.
noinline fn adoptsFrom(node: *NodeBase, around: *const Around) ?*NodeBase {
    // One with a parent goes from there first, in a document of its own: the generic member's.
    if (node.parent_node != null) return null;
    const from: Around = .of(node);
    if (!leavesNoFact(&from, around) or !adoptsPlainlyWhole(node)) return null;
    return from.document;
}

/// Whether a node that goes from the document `from` is of to the one `to` is of takes no fact along that the new one has not
/// (`carryDocumentBits`), no live range (`moveLiveRangesAfterAdoption`) and no static list: what `to` says still stands then.
inline fn leavesNoFact(from: *const Around, to: *const Around) bool {
    if (from.document == null or from.counts == null or to.document == null or to.counts == null) return false;
    return !from.seen.live_ranges_seen and !from.seen.detached_tree_lists and NodeBase.DocumentBits.carriedBy(from.seen, to.seen);
}

/// Whether `adoptsPlainly` is true of `root` and of each node under it, `most_direct_nodes` of them at most.
noinline fn adoptsPlainlyWhole(root: *NodeBase) bool {
    var read: usize = 0;
    var at: ?*NodeBase = root;
    while (at) |node| : (at = nextInSubtree(node, root)) {
        read += 1;
        if (read > most_direct_nodes or !adoptsPlainly(node)) return false;
    }
    return true;
}

/// "Adopt" step 3 for `root`, a node with no parent, for whose tree `adoptsPlainlyWhole` is true, from the document `old` into
/// the one `around` is of: `adoptTree`, with nothing left to find out.
noinline fn adoptPlainTree(root: *NodeBase, old: *NodeBase, around: *const Around) void {
    const document = around.document.?.instance();
    const registry = custom_elements.effectiveGlobal(interfaces.Document.get_customElementRegistry(document) catch null);
    const old_counts = refcount.countsOfDocumentNode(old);
    var nodes: u32 = 0;
    var at: ?*NodeBase = root;
    while (at) |node| : (at = nextInSubtree(node, root)) {
        const adopted = adoptPlainly(node, document, registry);
        if (builtin.mode == .debug) invariant.assert(adopted, @src());
        nodes += 1;
    }
    refcount.rootChangedDocument(root, old_counts, around.counts, old);
    refcount.nodesChangedDocument(root, nodes, old_counts, around.counts);
    style_engine.nodeDocumentChanged(root, old.registeredInstance(), document);
}

/// The shadow-including inclusive descendants of `root` in shadow-including tree order, while nothing of the tree changes: the
/// shadow tree of a host just after it, before its children. tree_helpers.ShadowIncludingWalk is for steps that may change
/// more than the node they are given, and reads ahead. `hosts`: whether the document has seen a shadow tree
/// (NodeBase.DocumentBits.shadow_trees_seen). In one that has not, no node is a host, and none is asked.
fn SteadyWalk(comptime hosts: bool) type {
    return struct {
        const Walk = @This();

        root: *NodeBase,
        at: ?*NodeBase,
        /// How many shadow trees below `root` the node is in: its tree scope is that one's, whatever tree `root` is in.
        shadows: u32 = 0,

        inline fn init(root: *NodeBase) Walk {
            return .{ .root = root, .at = root };
        }

        /// Whether the node is in a shadow tree below `root`.
        inline fn inShadow(self: *const Walk) bool {
            return hosts and self.shadows != 0;
        }

        /// From `node`, where the walk is, to the one after it.
        inline fn go(self: *Walk, node: *NodeBase) void {
            if (hosts and node.is_shadow_host) {
                @branchHint(.unlikely);
                if (tree_helpers.shadowRootForHost(node)) |shadow| {
                    self.shadows += 1;
                    self.at = shadow;
                    return;
                }
            }
            if (!hosts and builtin.mode == .debug) invariant.assert(!node.is_shadow_host, @src());
            if (node.firstChild()) |child| {
                self.at = child;
                return;
            }
            var at = node;
            self.at = while (at != self.root) {
                if (at.next_sibling) |next| break next;
                at = at.parent_node orelse {
                    @branchHint(.unlikely);
                    if (!hosts) break null;
                    // A shadow root that the walk entered from its host, whose children follow.
                    const host = refcount.hostIncludingParent(at) orelse break null;
                    self.shadows -= 1;
                    if (host.firstChild()) |child| break child;
                    at = host;
                    continue;
                };
            } else null;
        }

        /// Whether a walk of `root` that is at `at`, below `shadows` shadow trees, has no more than `most` nodes left, that one
        /// among them. Given its parts: a walk that is given away by its address is written to memory at each step from then on,
        /// and what was read of a node is read again after it.
        noinline fn endsWithin(root: *NodeBase, at: *NodeBase, shadows: u32, most: usize) bool {
            var walk: Walk = .{ .root = root, .at = at, .shadows = shadows };
            var left = most;
            while (walk.at) |node| : (walk.go(node)) {
                if (left == 0) return false;
                left -= 1;
            }
            return true;
        }
    };
}

const Change = enum {
    insertion,
    removal,
    /// From a DocumentFragment, which is in no document, to a parent: both.
    passage,
};

/// What the steps of `node` and of each node under it come to when it comes to `parent`, or goes from it, asked of every node
/// in one read that writes nothing: of its shadow-including descendants, the shadow tree of a host after it. `.telling` too
/// where that takes the count of nodes `read` over `most_direct_nodes`, and for a node that somebody is told of on another
/// account: a custom element that has more than a reaction due (`toldByReaction`; `Read.customs` says that there is one that
/// has none more), a shadow root whose registry is its own, a template, a slot that goes from a shadow tree, a named
/// property of the document.
inline fn subtreeTelling(comptime change: Change, node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around, read: *Read) node_steps.Telling {
    return if (around.seen.shadow_trees_seen) tellingOf(change, true, node, parent, connected, around, read) else tellingOf(change, false, node, parent, connected, around, read);
}

/// `hosts`: `SteadyWalk`'s.
noinline fn tellingOf(comptime change: Change, comptime hosts: bool, node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around, read: *Read) node_steps.Telling {
    var answer: node_steps.Telling = .none;
    var has_slot = false;
    var designated = false;
    // What the nodes share is read once, and nearly every node has no step (node_steps.Due).
    var due: node_steps.Due(if (change == .removal) .removing else .insertion) = .init(node, connected, false, if (change == .removal) null else parent, around.seen);
    const names = if (connected) element_data.NodeReader.of(runtime.BrowserScope.ofInstance(parent.instance())) else null;
    var walk: SteadyWalk(hosts) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        read.nodes += 1;
        if (each.child_facts.range_point) read.range_point = true;
        if (read.nodes == asked_at_once and !SteadyWalk(hosts).endsWithin(node, each, walk.shadows, most_direct_nodes - asked_at_once + 1)) return .telling;
        if (read.nodes > most_direct_nodes) return .telling;
        const instance = each.registeredInstance() orelse return .telling;
        switch (each.node_type) {
            ELEMENT_NODE => {
                if (instance.vtable == &interfaces.HTMLTemplateElement.vtable) return .telling;
                // One in the shadow tree of a host that comes or goes stays in the tree it is in.
                if (hosts and instance.vtable == &interfaces.HTMLSlotElement.vtable and !walk.inShadow()) has_slot = true;
                if (each.element.customElementState() == .custom) {
                    // Out of a fragment too: the form owner of a control that is one.
                    if ((connected or change != .insertion) and !toldByReaction(each)) return .telling;
                    if (connected) read.customs = true;
                } else if (change != .removal and connected and customElementStepsDueConnected(each)) return .telling;
            },
            TEXT_NODE, COMMENT_NODE => {},
            // A shadow root, just after its host.
            DOCUMENT_FRAGMENT_NODE => if (!hosts or !each.rc_flags.hosted or (change != .removal and connected and remembersDocument(instance))) return .telling,
            else => return .telling,
        }
        const attributes: element_data.Attributes = .of(each);
        if (connected and attributes != .none and !walk.inShadow() and tree_ordered_map.mayNameDocument(if (names) |reader| reader.viewOf(each) else element_data.ofElement(each))) return .telling;
        designated = designated or each.child_facts.designated;
        // The root's removing steps are asked for last: some look for a node in the whole of what goes.
        if (change == .removal and each == node) continue;
        // Out of a tree that is in no document a node's kind alone has a removing step.
        if (change == .passage and node_steps.removesKind(each)) return .telling;
        if (!due.hasStepFor(each, attributes)) {
            if (node_steps.auditingNow()) invariant.assert(stepsTelling(change, each, node, parent, connected, attributes, around) == .none, @src());
            continue;
        }
        switch (stepsTelling(change, each, node, parent, connected, attributes, around)) {
            .none => {},
            .quiet => answer = .quiet,
            .telling => return .telling,
        }
    }
    if (change == .removal) switch (node_steps.subtreeRemovalTelling(node, parent, connected, .of(node), around.seen, designated)) {
        .none => {},
        .quiet => answer = .quiet,
        .telling => return .telling,
    };
    if (!hosts) return answer;
    // The slot of a host's child, where HTML's assign() gives it one: those steps can fail (`leafTellsNobody`).
    if (parent.is_shadow_host and shadow_dom_algorithms.slotStepsWrite(node, parent)) return .telling;
    // A slot that comes to a shadow tree takes the host's children of its name, and may signal ("insert" step 7.6, which
    // `insertionSlotSteps` runs); one that goes from it, or a tree that assign() fills, is the generic member's.
    if (has_slot) {
        read.slots = true;
        var root = parent;
        while (root.parent_node) |above| root = above;
        if (root.rc_flags.hosted and (change == .removal or !shadow_dom_algorithms.isNamedShadowRoot(root))) return .telling;
    }
    return answer;
}

/// What the steps of `each`, a node of `node`'s subtree, come to when `node` comes to `parent` or goes from it. For a removal
/// `each` is not `node`, whose own are asked for with the whole of what goes.
inline fn stepsTelling(comptime change: Change, each: *NodeBase, node: *NodeBase, parent: *NodeBase, connected: bool, attributes: element_data.Attributes, around: *const Around) node_steps.Telling {
    if (change == .removal) return node_steps.descendantRemovalTelling(each, connected, attributes, around.seen);
    return node_steps.insertionTelling(each, if (each == node) parent else each.parent_node, connected, attributes, around.seen);
}

/// Whether `node`, a custom element, hears of a change of its place by a reaction alone ("insert" step 7.7.1, "remove" step 12
/// and 18.2), which a direct writer's exit runs (`oweReactions`): it has no registry of its own, which would remember the
/// document ("insert" step 7.7.2), and is no form control, whose form owner is another then.
noinline fn toldByReaction(node: *const NodeBase) bool {
    if (node.element.registry_place == .rare) return false;
    const definition = node_rare_data.get(node.rare, .custom_element_definition) orelse return false;
    return !definition.form_associated;
}

/// The change is made, and the custom elements that `node` is or has under it are told by reactions of `kind`, enqueued in
/// shadow-including tree order: the exit of the call runs them (custom_elements.oweCallback). HTML [CEReactions] steps 2 and
/// 3: by then the result of the call is there, and all that it changes.
noinline fn oweReactions(node: *NodeBase, kind: custom_elements.CallbackType) void {
    var walk: SteadyWalk(true) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        if (!isCustom(each)) continue;
        const definition = node_rare_data.get(each.rare, .custom_element_definition) orelse continue;
        if (definition.lifecycleCallback(kind) != null) custom_elements.oweCallback(each.instance(), kind, .none);
    }
}

/// Whether the custom element registry of `shadow`, a shadow root, is one that remembers the documents it is for: a scoped one
/// ("insert" step 7.7.2), which nearly none has.
noinline fn remembersDocument(shadow: *runtime.Instance) bool {
    const registry = (interfaces.ShadowRoot.get_customElementRegistry(shadow) catch return true) orelse return false;
    return custom_elements.isScoped(registry);
}

/// `leafJoins` for a node with others under it, in its tree or in the shadow tree of a host there, whose own tree scope is no
/// other for that.
inline fn subtreeJoins(node: *NodeBase, parent: *NodeBase, connected: bool, around: *const Around) void {
    if (around.seen.shadow_trees_seen) joinsIn(true, node, parent, connected) else joinsIn(false, node, parent, connected);
}

noinline fn joinsIn(comptime hosts: bool, node: *NodeBase, parent: *NodeBase, connected: bool) void {
    var maps: tree_ordered_map.Subtree = .of(parent);
    var walk: SteadyWalk(hosts) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        if (connected) each.is_connected = true;
        if (!walk.inShadow()) maps.joins(each, .of(each));
    }
}

/// `leafLeaves` for a node with others under it, as `subtreeJoins`.
inline fn subtreeLeaves(node: *NodeBase, parent: *NodeBase, around: *const Around) void {
    if (around.seen.shadow_trees_seen) leavesIn(true, node, parent) else leavesIn(false, node, parent);
}

noinline fn leavesIn(comptime hosts: bool, node: *NodeBase, parent: *NodeBase) void {
    var maps: tree_ordered_map.Subtree = .of(parent);
    var walk: SteadyWalk(hosts) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        each.is_connected = false;
        if (!walk.inShadow()) maps.leaves(each, .of(each));
    }
}

/// The quiet insertion steps of `node` and of each node under it, in shadow-including tree order. Whether one acted.
noinline fn runInsertionStepsOf(node: *NodeBase, around: *const Around) bool {
    var acted = false;
    var walk: SteadyWalk(true) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        if (node_steps.runInsertionFor(each, .of(each), if (acted) null else around.seen)) acted = true;
    }
    return acted;
}

/// The quiet removing steps of `node`, just unlinked from `parent`, and of each node under it, in shadow-including tree order.
/// Not what a custom element is told before its own ("remove" steps 12 and 14.1; `runRemovingStepsFor`), which a direct writer
/// owes (`oweReactions`). Whether one acted.
noinline fn runRemovingStepsOf(node: *NodeBase, parent: *NodeBase, around: *const Around) bool {
    var acted = false;
    var walk: SteadyWalk(true) = .init(node);
    while (walk.at) |each| : (walk.go(each)) {
        if (node_steps.runRemovingFor(each, parent, .of(each), if (acted) null else around.seen)) acted = true;
    }
    return acted;
}

/// "String replace all" within `parent` for a direct writer, before the new Text is made: every question, and nothing
/// done. `parent` has no child, or one Text.
const TextPlace = struct {
    around: Around,
    /// The Text that is there and that nobody holds: it takes the string, and no Text is made (`replaceOnlyText`).
    takes: ?*NodeBase = null,
    /// The Text that is there and that script holds: it goes.
    old: ?*NodeBase = null,
    children: node_steps.Telling,
};

/// "Replace all" with a new Text whose data is `string`, not empty, within `parent`, where nobody is told: of one Text or of
/// nothing.
pub fn replaceAllWithTextDirectly(parent: *NodeBase, string: anytype) error{AskGeneric}!void {
    const place = try textPlace(parent);
    if (place.takes != null) return putString(parent, &place, string);
    // Nothing of the tree has changed yet: a failed allocation is a no.
    putText(parent, &place, try newTextFor(parent, &place.around, string));
}

fn textPlace(parent: *NodeBase) error{AskGeneric}!TextPlace {
    const around: Around = .of(parent);
    if (!parentTellsNobody(parent, .removal, &around)) return error.AskGeneric;
    const children = node_steps.childrenChangedTelling(parent, around.seen);
    if (children == .telling) return error.AskGeneric;
    const text = parent.firstChild();
    if (text) |old| if (old.node_type != TEXT_NODE or old.next_sibling != null) return error.AskGeneric;
    if (!textTellsNobody(parent, text, &around)) return error.AskGeneric;
    const old = text orelse return .{ .around = around, .children = children };
    // An agent of a DevTools client is told of two nodes, each with an identity of its own, so it gets two.
    if (takesString(old) and !inspector_probes.active()) return .{ .around = around, .takes = old, .children = children };
    // One that nobody holds and that cannot take the string is freed, by the generic setter. And the tree that a held one
    // leaves is held too, as it is for removeDirectly.
    if (!refcount.isHeld(old) or (!parent.is_connected and !refcount.isHeld(parent))) return error.AskGeneric;
    return .{ .around = around, .old = old, .children = children };
}

/// "Replace all" with `text`, just made in `parent`'s document, in the place that `textPlace` found within `parent`. Nothing
/// has changed since.
fn putText(parent: *NodeBase, place: *const TextPlace, text: *NodeBase) void {
    const around = &place.around;
    const document = around.shared().?;
    const connected = parent.is_connected;
    if (place.old) |old| {
        if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(old);
        parent.unlinkChild(old);
        refcount.unlinkChildOf(old, document, .none);
        leftTree(old, parent);
        leafLeaves(old, parent, .none);
        if (place.children == .quiet and !node_steps.oneChildrenRunDoes(parent)) runQuietSteps(parent, .removed, around);
        if (node_steps.auditingNow()) auditRemoved(old, parent, .none, place.children, place.children == .quiet and node_steps.oneChildrenRunDoes(parent), around);
        if (refcount.treeChecksOn()) refcount.checkAround(old);
    }
    invariant.assert(around.isNamedBy(text) and text.parent_node == null, @src());
    // It is linked at once, as a clone's copies are (`refcount.linkCopy`): it is never one of the document's detached trees.
    parent.linkChildBefore(text, null);
    refcount.linkCopy(text, parent, document.counts);
    refcount.copiesLinked(parent, document.counts);
    if (around.seen.styles_read) {
        // The style of nobody was read in between, so the two changes are one text for another.
        if (place.old) |old| style_engine.textReplaced(text, old, document.node) else style_engine.childListChanged(parent, text, null, null, true);
    }
    joinedTree(text, parent);
    leafJoins(text, parent, connected, .none);
    if (inspector_probes.active()) inspector_probes.didInsertDOMNode(text);
    if (place.children == .quiet) runQuietSteps(parent, .inserted, around);
    if (node_steps.auditingNow()) auditInserted(text, parent, place.children, false, around);
    if (refcount.treeChecksOn()) refcount.checkAround(parent);
}

/// "Replace data" for a direct writer: all the data of `node`, a Text or a Comment, by `string`.
pub fn setDataDirectly(node: *NodeBase, string: anytype) error{AskGeneric}!void {
    if (node.node_type != TEXT_NODE and node.node_type != COMMENT_NODE) return error.AskGeneric;
    const around: Around = .of(node);
    const document = around.document orelse return error.AskGeneric;
    const counts = around.counts orelse return error.AskGeneric;
    const instance = node.registeredInstance() orelse return error.AskGeneric;
    // Step 4, the record; steps 8 to 11, a range that starts or ends in node; step 13, the parent's steps.
    if (around.seen.mutation_observers_seen and mutation_observer.isObserved(node, .character_data, null, null)) return error.AskGeneric;
    if (around.seen.live_ranges_seen and RangesOf.of(document, node, null, false, null) != .elsewhere) return error.AskGeneric;
    const children: node_steps.Telling = if (node.parent_node) |parent| node_steps.dataChangedTelling(parent, around.seen) else .none;
    if (children == .telling) return error.AskGeneric;

    // Steps 5 to 7. A failed allocation changes nothing, and is a no.
    const was_empty = character_data.Data.ofLeaf(node).byteLength() == 0;
    character_data.setLeafData(node, string) catch return error.AskGeneric;
    refcount.characterDataChangedIn(node, counts);
    if (around.seen.styles_read) style_engine.characterDataChangedIn(node, was_empty, document);
    if (children == .quiet) runQuietSteps(node.parent_node.?, .replaced_data, &around);
    // CDP's DOM agents, last, as the generic setter tells them.
    if (inspector_probes.active()) inspector_probes.characterDataModified(instance);
    if (node_steps.auditingNow()) {
        if (node.parent_node) |parent| if (children == .none) invariant.assert(!node_steps.runChildrenChangedIn(parent, .replaced_data, around.seen), @src());
        around.stands(false);
    }
}

/// `string` for the Text that `textPlace` said takes it (`replaceOnlyText`). Out of memory changes nothing.
fn putString(parent: *NodeBase, place: *const TextPlace, string: anytype) error{AskGeneric}!void {
    const around = &place.around;
    const document = around.shared().?;
    const text = place.takes.?;
    character_data.setLeafData(text, string) catch return error.AskGeneric;
    refcount.characterDataChangedIn(text, document.counts);
    // It had data (`takesString`).
    if (around.seen.styles_read) style_engine.characterDataChangedIn(text, false, document.node);
    // "Replace all" ends with "insert" step 9.
    if (place.children == .quiet) runQuietSteps(parent, .inserted, around);
    if (node_steps.auditingNow()) {
        if (place.children == .none) invariant.assert(!node_steps.runChildrenChangedIn(parent, .inserted, around.seen), @src());
        around.stands(false);
    }
}

/// Whether a child of `parent` may come, or go, and nobody is told on `parent`'s account or its document's.
inline fn parentTellsNobody(parent: *NodeBase, comptime change: Change, around: *const Around) bool {
    // A form-associated custom element whose form owner is kept.
    if (around.seen.form_owners_seen) return false;
    return !changeRecorded(parent, change, around);
}

/// Whether `parent` is no parent whose children come and go unseen: a node with rules of its own for them, or one of which a
/// mutation observer wants the record.
inline fn changeRecorded(parent: *NodeBase, comptime change: Change, around: *const Around) bool {
    switch (parent.node_type) {
        ELEMENT_NODE => {},
        // Not a template's contents, which a host's tree goes on through. A shadow root takes what comes - every web component
        // puts a copy of its template into one - and what goes from it is the generic member's.
        DOCUMENT_FRAGMENT_NODE => {
            if (parent.fragmentBits().holds_unnotified_children) return true;
            if (parent.rc_flags.hosted and (change != .insertion or !shadow_dom_algorithms.isNamedShadowRoot(parent))) return true;
        },
        // A document's own children have rules of their own.
        else => return true,
    }
    if (around.shared() == null) return true;
    // The record of the change, and the observers that follow a node that goes.
    return around.seen.mutation_observers_seen and mutation_observer.observesChildren(parent, change == .removal);
}

/// Whether `node`, a leaf that comes to `parent` or goes from it, tells nobody but its tree on its own account: no slot of a
/// tree that HTML's assign() fills, whose steps can fail, and no named property of the document, which the engine keeps.
inline fn leafTellsNobody(node: *NodeBase, parent: *NodeBase, attributes: element_data.Attributes, connected: bool, around: *const Around) bool {
    if (around.seen.shadow_trees_seen and shadow_dom_algorithms.slotStepsWrite(node, parent)) return false;
    return !connected or attributes == .none or !tree_ordered_map.mayNameDocument(element_data.ofElement(node));
}

/// What the live range steps of a leaf's insertion or removal have to do with the ranges of its document.
const RangesOf = enum {
    /// Nothing: no range starts or ends in the leaf's parent or in the leaf.
    elsewhere,
    /// They count: a range with a boundary in the parent has its offsets changed, numbers of its own.
    counting,
    /// More: a boundary in the leaf goes to the parent, and what holds the boundary's node with it, or a Selection is told.
    told,

    /// Of `document`'s live ranges, for a child of `parent`: `leaving` for a removal, null for an insertion. `counted` is what
    /// counts, for a caller that makes the change. No range is read where none ever started or ended in `parent`, nor, as
    /// `pointed` says, in `leaving` or under it.
    inline fn of(document: *NodeBase, parent: *const NodeBase, leaving: ?*const NodeBase, pointed: bool, counted: ?*CountedRange) RangesOf {
        if (pointed or parent.child_facts.range_point) return ofEvery(document, parent, leaving, counted);
        if (node_steps.auditingNow()) {
            const aside: work_counts.Aside = .begin();
            defer aside.end();
            invariant.assert(ofEvery(document, parent, leaving, null) == .elsewhere, @src());
        }
        return .elsewhere;
    }

    noinline fn ofEvery(document: *NodeBase, parent: *const NodeBase, leaving: ?*const NodeBase, counted: ?*CountedRange) RangesOf {
        var pass = RangePass.of(document.registeredInstance() orelse return .told, &.{@constCast(parent)}, @constCast(leaving)) orelse return .elsewhere;
        const container = parent.registeredInstance();
        var answer: RangesOf = .elsewhere;
        while (pass.next()) |range| {
            work_counts.add(.ranges);
            const points = pass.live.points(range) orelse continue;
            for ([_]?*runtime.Instance{ points.start_container, points.end_container }) |boundary| {
                if (boundary == null) continue;
                if (boundary == container) {
                    if (points.selected) return .told;
                    if (counted) |one| if (answer == .elsewhere or one.range != range) {
                        one.* = .{ .range = range, .points = points, .alone = answer == .elsewhere };
                    };
                    answer = .counting;
                } else if (leaving) |child| {
                    if (isInTree(child, boundary.?)) return .told;
                }
            }
        }
        return answer;
    }

    /// Of `document`'s live ranges, for all that is in `fragment`, which goes from it, and comes to a place in `parent` that
    /// has children after it; null where it comes last, which moves no boundary. `pointed`: whether one ever started or ended
    /// in `fragment` or under it.
    inline fn ofPassage(document: *NodeBase, fragment: *const NodeBase, parent: ?*const NodeBase, pointed: bool) RangesOf {
        if (pointed or if (parent) |node| node.child_facts.range_point else false) return ofEveryInPassage(document, fragment, parent);
        if (node_steps.auditingNow()) {
            const aside: work_counts.Aside = .begin();
            defer aside.end();
            invariant.assert(ofEveryInPassage(document, fragment, parent) == .elsewhere, @src());
        }
        return .elsewhere;
    }

    noinline fn ofEveryInPassage(document: *NodeBase, fragment: *const NodeBase, parent: ?*const NodeBase) RangesOf {
        var pass = RangePass.of(document.registeredInstance() orelse return .told, &.{@constCast(parent)}, @constCast(fragment)) orelse return .elsewhere;
        const container = if (parent) |node| node.registeredInstance() else null;
        var answer: RangesOf = .elsewhere;
        while (pass.next()) |range| {
            work_counts.add(.ranges);
            const points = pass.live.points(range) orelse continue;
            for ([_]?*runtime.Instance{ points.start_container, points.end_container }) |boundary| {
                const at = boundary orelse continue;
                if (at == container) {
                    if (points.selected) return .told;
                    answer = .counting;
                    continue;
                }
                // No document holds the fragment.
                const node = instance_bridge.getNodeBase(at) orelse return .told;
                if (!node.is_connected and tree_helpers.isInclusiveDescendant(fragment, node)) return .told;
            }
        }
        return answer;
    }

    /// Whether `boundary` is `child` or under it.
    fn isInTree(child: *const NodeBase, boundary: *runtime.Instance) bool {
        if (boundary == child.registeredInstance()) return true;
        if (@constCast(child).firstChild() == null) return false;
        return tree_helpers.isDescendant(child, instance_bridge.getNodeBase(boundary) orelse return true);
    }
};

/// A live range with a boundary in the parent whose children a direct writer changes, and its boundary points as the question
/// read them. A page has seldom more than one, and its offsets are then moved with no second walk of the document's ranges.
const CountedRange = struct {
    range: *runtime.Instance,
    points: range_boundaries.LivePoints,
    /// No other range counts, and nothing has moved this one's offsets since.
    alone: bool,

    /// "Insert" step 5 for a node that comes `in` before `child`, and "remove" steps 6 and 7 for `child` as it goes `out`:
    /// each offset in `parent` that is greater than `child`'s index, one more or one less.
    fn count(self: *const CountedRange, parent: *NodeBase, child: *NodeBase, comptime way: enum { in, out }) void {
        const live = range_boundaries.liveRange() orelse return;
        const container = parent.registeredInstance();
        const index = child_index.indexOf(parent, child);
        const points = &self.points;
        if (points.start_container == container and points.start_offset > index)
            live.set_start_offset(self.range, if (way == .in) points.start_offset + 1 else points.start_offset - 1);
        if (points.end_container == container and points.end_offset > index)
            live.set_end_offset(self.range, if (way == .in) points.end_offset + 1 else points.end_offset - 1);
    }
};

/// Debug: every step of "insert" that a direct insertion left out finds nothing to do. `owed`: as `Around.stands` has it.
fn auditInserted(node: *NodeBase, parent: *NodeBase, children: node_steps.Telling, owed: bool, around: *const Around) void {
    // "Insert" steps 7.4 to 7.6, where the document says that no slot is there. The agents were told.
    if (!around.seen.shadow_trees_seen) insertionSlotSteps(node, parent, around);
    var walk: tree_helpers.ShadowIncludingWalk = .init(node);
    while (walk.next()) |each| {
        invariant.assert(each.is_connected == parent.is_connected, @src());
        invariant.assert(if (each.node_type == DOCUMENT_FRAGMENT_NODE) !each.is_connected or !remembersDocument(each.instance()) else !customElementStepsDue(each) or (isCustom(each) and toldByReaction(each)), @src());
        invariant.assert(!node_steps.runInsertionFor(each, .of(each), around.seen), @src());
    }
    formSubtreeMovedIn(around.seen.form_owners_seen, node, null, parent);
    if (children == .none) invariant.assert(!node_steps.runChildrenChangedIn(parent, .inserted, around.seen), @src());
    around.stands(owed);
}

/// Debug: every step of "remove" that a direct removal left out finds nothing to do. `owed`: as `Around.stands` has it.
fn auditRemoved(node: *NodeBase, parent: *NodeBase, own: node_steps.Telling, children: node_steps.Telling, owed: bool, around: *const Around) void {
    formSubtreeMovedIn(around.seen.form_owners_seen, node, parent, null);
    if (!around.seen.shadow_trees_seen) removingSlotSteps(node, parent, around);
    if (own == .none) invariant.assert(!runRemovingStepsOf(node, parent, around), @src());
    if (children == .none) invariant.assert(!node_steps.runChildrenChangedIn(parent, .removed, around.seen), @src());
    around.stands(owed);
}

// ============================================================================
// The mutation algorithms on platform objects
// ============================================================================
//
// For another DOM algorithm whose steps run one of the algorithms above on
// nodes it was given as platform objects: ParentNode's prepend() and
// append(), ChildNode's before(), after(), replaceWith() and remove(), and
// "converting nodes into a node". They call these, never Node's IDL members:
// appendChild, insertBefore and replaceChild are [CEReactions], and their
// generated functions open a reaction scope, which would run the element
// queue in the middle of the outer algorithm (impls-boundary design 3.1, a4;
// Blink opens the scope only in its bindings, `CEReactionsScope` in the V8
// callback, and its C++ calls make none).
//
// Each reports an algorithm's exception as Node's own members have: a
// HierarchyRequestError and a NotFoundError as they are, anything else - an
// OutOfMemory among them - an InvalidStateError, and so does an object that
// is no node.

/// The exceptions of the mutation algorithms on platform objects.
pub const NodeError = error{ HierarchyRequestError, NotFoundError, InvalidStateError };

fn nodeError(err: (DOMException || error{OutOfMemory})) NodeError {
    return switch (err) {
        error.HierarchyRequestError => error.HierarchyRequestError,
        error.NotFoundError => error.NotFoundError,
        else => error.InvalidStateError,
    };
}

/// `instance`'s node, or an InvalidStateError for an object that is no node.
fn nodeOfInstance(instance: *runtime.Instance) NodeError!*NodeBase {
    return instance_bridge.getNodeBase(instance) orelse error.InvalidStateError;
}

/// "Pre-insert `node` into `parent` before `child`". A `child` that is no
/// node is null: the end of `parent`'s children.
pub fn preInsertNode(node: *runtime.Instance, parent: *runtime.Instance, child: ?*runtime.Instance) NodeError!void {
    const parent_ptr = try nodeOfInstance(parent);
    const node_ptr = try nodeOfInstance(node);
    const child_ptr: ?*NodeBase = if (child) |c| instance_bridge.getNodeBase(c) else null;
    _ = preInsert(node_ptr, parent_ptr, child_ptr) catch |err| return nodeError(err);
}

/// "Append `node` to `parent`".
pub fn appendNode(node: *runtime.Instance, parent: *runtime.Instance) NodeError!void {
    const parent_ptr = try nodeOfInstance(parent);
    const node_ptr = try nodeOfInstance(node);
    _ = append(node_ptr, parent_ptr) catch |err| return nodeError(err);
}

/// "Replace `child` with `node` within `parent`".
pub fn replaceNode(child: *runtime.Instance, node: *runtime.Instance, parent: *runtime.Instance) NodeError!void {
    const parent_ptr = try nodeOfInstance(parent);
    const child_ptr = try nodeOfInstance(child);
    const node_ptr = try nodeOfInstance(node);
    _ = replace(child_ptr, node_ptr, parent_ptr) catch |err| return nodeError(err);
}

/// "Remove `node`".
pub fn removeNode(node: *runtime.Instance) NodeError!void {
    const node_ptr = try nodeOfInstance(node);
    remove(node_ptr, false) catch |err| return nodeError(err);
}

/// "Move `node` into `parent` before `child`" (null: at the end) - DOM
/// "move", ParentNode.moveBefore()'s step 3. A `child` that is no node is
/// null.
pub fn moveNode(node: *runtime.Instance, parent: *runtime.Instance, child: ?*runtime.Instance) NodeError!void {
    const parent_ptr = try nodeOfInstance(parent);
    const node_ptr = try nodeOfInstance(node);
    const child_ptr: ?*NodeBase = if (child) |c| instance_bridge.getNodeBase(c) else null;
    move(node_ptr, parent_ptr, child_ptr) catch |err| return nodeError(err);
}

/// DOM "converting nodes into a node", given `nodes` (the ParentNode and
/// ChildNode mixins' `(Node or DOMString)...`: a slice of a union with a
/// `node` and a `string` arm) and `document`.
/// Spec: https://dom.spec.whatwg.org/#converting-nodes-into-a-node
pub fn convertNodesIntoNode(nodes: anytype, document: *runtime.Instance) !*runtime.Instance {
    // Steps 1-2: "Replace each string of nodes with a new Text node whose data
    // is the string and node document is document. If nodes contains one node,
    // then return nodes[0]."
    if (nodes.len == 1) return nodeOrText(nodes[0], document);

    // Step 3: "Let fragment be a new DocumentFragment node whose node document
    // is document."
    const fragment = try interfaces.Document.call_createDocumentFragment(document);
    // (A node that may not be in it, or that a handler of a frame gave another place as it left its old one.)
    errdefer dropConvertedNode(fragment, nodes.len);

    // Step 4: "For each node of nodes: append node to fragment."
    for (nodes) |item| try appendNode(try nodeOrText(item, document), fragment);

    // Step 5: "Return fragment."
    return fragment;
}

/// The node "converting nodes into a node" returned, once its caller's
/// insertion of it is over (`count`: how many nodes were converted). A
/// fragment it made (more than one) was never exposed: its children moved
/// out, it is empty and parentless, and nothing but its creator ever named
/// it - so it goes now, its born reference with it (refcount step 7's
/// prerequisite (a), lane refcount8: 38 such fragments were freed only at
/// their realm's end, still holding their creator's reference), unless a live
/// range was in one of the nodes: the range is in the fragment now, and holds
/// it. One an error left children in keeps them: only its creator's reference
/// ends.
/// One node is the caller's own, or a Text node its insertion took over.
pub fn dropConvertedNode(node: *runtime.Instance, count: usize) void {
    if (count != 1) OwnFragment.of(node).drop();
}

/// A DocumentFragment that a step makes for itself: "converting nodes into a node" does, and a live range's steps (DOM 5.5,
/// impls/Range.zig). The step drops it at each of its ends, as the end of a `Ref<DocumentFragment>`'s scope does in WebKit
/// (dom/Range.cpp); Blink's is found by the next collection. One that stays is held by the reference it was born with, and keeps its
/// document past its realm's end (GitHub #972).
pub const OwnFragment = struct {
    node: *runtime.Instance,
    /// Its slab generation when it was made: script that a reaction ran may have had it by a live range, and dropped it.
    generation: u64,

    pub fn of(fragment: *runtime.Instance) OwnFragment {
        return .{ .node = fragment, .generation = runtime.SlabAllocator.generationOf(fragment) };
    }

    /// The step is done with it, whether its nodes have moved out of it or an error left them in. It goes with that, unless something else
    /// holds it or what is in it: script a node of it, a live range the place that a node left.
    pub fn drop(self: OwnFragment) void {
        if (runtime.SlabAllocator.generationOf(self.node) != self.generation) return;
        const base = instance_bridge.getNodeBase(self.node) orelse return;
        if (base.firstChild() == null and base.parent_node == null) {
            @import("node_creation.zig").releaseIfUnwrapped(self.node, self.generation);
        } else refcount.releaseCreatorReference(base);
    }
};

/// A node of a "converting nodes into a node" list: the node itself, or a new
/// Text node holding the string, whose node document is `document`.
fn nodeOrText(item: anytype, document: *runtime.Instance) !*runtime.Instance {
    return switch (item) {
        .node => |node| node,
        // createTextNode copies the data; the binding owns the slice.
        .string => |data| try interfaces.Document.call_createTextNode(document, runtime.DOMString.initInterned(data)),
    };
}

/// DOM "move" (https://dom.spec.whatwg.org/#move): move `node` into
/// `new_parent` before `child` (null: at the end). A primitive of its own,
/// not a removal and an insertion: it runs the moving steps and never the
/// removing, insertion or post-connection steps, so a moved node keeps its
/// state - its iframe's navigable, its running animations, its place in the
/// top layer, the focus, a fetched style sheet, a custom element's state.
/// ParentNode.moveBefore() is its caller (`moveNode`).
///
/// Children changed steps, a stated deviation (AGENTS.md golden rule 2; no
/// newer spec is involved): the DOM text runs none in move, but both browsers
/// that ship moveBefore notify both parents' children changes on a move.
/// Blink's Node::moveBefore (core/dom/node.cc) is ContainerNode::InsertBefore,
/// which removes the child and inserts it again under
/// Document::StatePreservingAtomicMoveInProgress, and each half calls
/// ContainerNode::ChildrenChanged; Gecko's nsINode::MoveBefore
/// (dom/base/nsINode.cpp) is RemoveChildNode + InsertChildBefore with
/// notifications (ContentWillBeRemoved, ContentInserted). Both skip only the
/// script's preparation for it: HTMLScriptElement/SVGScriptElement::
/// ChildrenChanged do not call the script loader during the move, and Gecko's
/// ScriptElement::ContentInserted/ContentAppended return when `aInfo.mOldParent`
/// is set ("moveBefore() must not run the script"); a style element updates its
/// sheet in both. So the steps run here with the `.moved` reason, which the
/// script elements' callbacks skip (dom/nodes/moveBefore/script-move-before.html:
/// Chrome 157 and Firefox 159 2/2).
///
/// Lifetime (lesson "a move is a removal and an insertion - hold what you
/// move"): the counts move once, from the old tree to the new one, at the
/// link (refcount.moveChild); the node is never a counted root of its own,
/// so its tree cannot become garbage between step 13 and step 20, and no
/// remover's hold is needed (step 13's comment).
pub fn move(node: *NodeBase, new_parent: *NodeBase, child: ?*NodeBase) DOMException!void {
    // 1. "If newParent's shadow-including root is not the same as node's
    // shadow-including root, then throw a HierarchyRequestError
    // DOMException." (So a move is only performed when newParent's
    // connected is node's connected.)
    // A template's contents is a fragment with a host too, but no shadow root,
    // so it is a root here. Gecko's MoveBefore step 1 compares
    // GetRootNode({composed: true}).
    if (retarget.shadowIncludingRootOf(new_parent) != retarget.shadowIncludingRootOf(node)) return refuse(.another_tree);
    // 2. "If node is a host-including inclusive ancestor of newParent, then
    // throw a HierarchyRequestError DOMException."
    if (isHostIncludingInclusiveAncestor(node, new_parent)) return refuse(.ancestor);
    // 3. "If child is non-null and its parent is not newParent, then throw a
    // NotFoundError DOMException."
    if (child) |c| if (c.parent_node != new_parent) return runtime.exception_text.fail(error.NotFoundError, "The node before which this one is to be moved is not a child of the new parent.");
    // 4. "If node is not an Element or a CharacterData node, then throw a
    // HierarchyRequestError DOMException."
    if (!isElement(node) and !isCharacterData(node)) return refuse(.unmovable);
    // 5. "If node is a Text node and newParent is a document, then throw a
    // HierarchyRequestError DOMException."
    if (isText(node) and isDocument(new_parent)) return refuse(.not_of_a_document);
    // 6. "If newParent is a document, node is an Element node, and either
    // newParent has an element child, child is a doctype, or child is
    // non-null and a doctype is following child then throw a
    // HierarchyRequestError DOMException."
    if (isDocument(new_parent) and isElement(node)) {
        if (hasElementChild(new_parent, null)) return refuse(.second_element);
        if (child) |c| if (isDocumentType(c) or isDoctypeFollowing(new_parent, c)) return refuse(.documents_order);
    }
    // 7. "Let oldParent be node's parent." 8. "Assert: oldParent is
    // non-null." Step 1 holds it: a parentless node is its own
    // shadow-including root, which step 2 keeps from being newParent's.
    const old_parent = node.parent_node orelse return error.HierarchyRequestError;

    // CDP's DOM agents: a move is Blink's removal and insertion
    // (ContainerNode::moveBefore runs WillRemoveChild, then
    // InsertNodeVector): WillRemoveDOMNode now, while node is oldParent's
    // child, and DidInsertDOMNode after step 24.
    if (inspector_probes.active()) inspector_probes.willRemoveDOMNode(node);

    // 9. "Run the live range pre-remove steps, given node."
    runLiveRangePreRemoveSteps(node);
    // 10. "For each NodeIterator object iterator whose root's node document
    // is node's node document: run the NodeIterator pre-remove steps given
    // node and iterator."
    runNodeIteratorPreRemoveSteps(node);
    // 11. "Let oldPreviousSibling be node's previous sibling."
    const old_previous_sibling = node.previousSibling();
    // 12. "Let oldNextSibling be node's next sibling."
    const old_next_sibling = node.next_sibling;

    // 13. "Remove node from oldParent's children."
    //
    // Node's parent pointer stays oldParent until steps 20-21 write the new
    // one (refcount.moveChild): the counts then move from the old chain to
    // the new one in a single step, and the moved tree is never a counted
    // root of its own - with a parentless node a hold taken and dropped
    // between the two (a wrap, a node_holds hold) would end at node and call
    // its tree garbage. What the standard's parentless node changes in the
    // steps in between: steps 14-16 walk trees through child lists, which no
    // longer reach node, so oldParent's tree loses node's slots and node's
    // slots find no slottable through "find a slot" either way; only a
    // manually assigned slot in node's subtree still finds its manually
    // assigned nodes for one step (its root reads as oldParent's), and step
    // 24 assigns it again from node's new root. Every other step names its
    // parent explicitly.
    unlinkForMove(node, old_parent);

    // 14. "If node is assigned, then run assign slottables for node's
    // assigned slot." 15. "If oldParent's root is a shadow root, and
    // oldParent is a slot whose assigned nodes is empty, then run signal a
    // slot change for oldParent." 16. "If node has an inclusive descendant
    // that is a slot": assign slottables for a tree with oldParent's root,
    // then with node. (The remove steps 8-10.)
    removingSlotSteps(node, old_parent, &.of(old_parent));

    // 17. "Add transient registered observers given node and oldParent."
    // An allocation failure leaves those observers out, not the move half
    // done.
    createTransientObserversForRemovedNode(node, old_parent) catch |err| {
        std.log.scoped(.mutation).warn("transient observers after a move failed: {}", .{err});
    };

    // The old parent's children changed - the stated deviation above.
    runChildrenChangedSteps(old_parent, .moved);

    // 18. "If child is non-null": "For each live range whose start node is
    // newParent and start offset is greater than child's index: increase its
    // start offset by 1", and the same for end nodes and end offsets.
    if (child) |c| runLiveRangeInsertSteps(new_parent, c, 1);

    // 19. "Let newPreviousSibling be child's previous sibling if child is
    // non-null, and newParent's last child otherwise."
    const new_previous_sibling = if (child) |c| c.previousSibling() else new_parent.lastChild();

    // 20. "If child is null, then append node to newParent's children."
    // 21. "Otherwise, insert node into newParent's children before child's
    // index." The parent link, the counts and the wrapper edges with it.
    linkForMove(node, old_parent, new_parent, child);

    // domindex1: the light subtree leaves its old tree scope's maps and
    // joins its new one's - often the same scope, and the move still changes
    // the order its keys' elements are in - at the link, before the form
    // owner reset reads them.
    tree_ordered_map.moved(node, old_parent, new_parent);
    // HTML moving steps step 2: reset the form owner of what the move
    // reached, once, in the new position (CE2-S1).
    formSubtreeMoved(node, old_parent, new_parent);

    // 22. "If newParent is a shadow host whose shadow root's slot assignment
    // is "named" and node is a slottable, then assign a slot for node."
    // 23. "If newParent's root is a shadow root, and newParent is a slot
    // whose assigned nodes is empty, then run signal a slot change for
    // newParent." 24. "Run assign slottables for a tree with node's root."
    // (The insert steps 7.4-7.6.)
    insertionSlotSteps(node, new_parent, &.of(new_parent));

    // CDP's DOM agents: the move's insertion (DidInsertDOMNode).
    if (inspector_probes.active()) inspector_probes.didInsertDOMNode(node);

    // The new parent's children changed - the stated deviation above.
    runChildrenChangedSteps(new_parent, .moved);

    // 25. For each shadow-including inclusive descendant of node, in
    // shadow-including tree order: the moving steps, and connectedMoveCallback
    // for a custom one when newParent is connected.
    const new_parent_connected = new_parent.is_connected or isDocument(new_parent);
    runMovingStepsForTree(node, old_parent, new_parent_connected);

    // 26. "Queue a tree mutation record for oldParent with « », « node »,
    // oldPreviousSibling, and oldNextSibling."
    const moved_nodes = [_]*NodeBase{node};
    queueTreeMutationRecord(old_parent, &[_]*NodeBase{}, &moved_nodes, old_previous_sibling, old_next_sibling);
    // 27. "Queue a tree mutation record for newParent with « node », « »,
    // newPreviousSibling, and child."
    queueTreeMutationRecord(new_parent, &moved_nodes, &[_]*NodeBase{}, new_previous_sibling, child);

    if (refcount.treeChecksOn()) {
        refcount.checkAround(old_parent);
        refcount.checkAround(new_parent);
    }
}

/// Whether a document's fact - `field` of NodeBase.DocumentBits - may hold for `node`: its node
/// document's bit, and true for a node that names no live document.
inline fn documentMayHave(node: *NodeBase, comptime field: []const u8) bool {
    const document = node.getNodeDocument() orelse return true;
    return @field(document.documentBits().*, field);
}

/// The slot steps of insert (7.4-7.6) and move (21-23). They cannot fail in
/// the standard; running out of memory here leaves an assignment stale
/// rather than abandoning an insertion halfway through its steps.
///
/// Every one of them concerns a shadow host's child or a node in a shadow tree: a document no
/// shadow root was ever attached in has neither, and its one bit answers (lane ins653 D17,
/// [ruling ins653-30]; Blink's Node::CheckSlotChange tests the node's own IsInShadowTree and its
/// parent's shadow root, Gecko's MaybeSlotHostChild and WebKit's hostChildElementDidChange the
/// same). A Debug build asks the steps anyway.
fn insertionSlotSteps(node: *NodeBase, parent: *NodeBase, around: *const Around) void {
    if (!around.seen.shadow_trees_seen) {
        if (node_steps.auditingNow() and shadow_dom_algorithms.slotStepsApply(node, parent)) invariant.fail(@src(), "an insertion's slot steps were skipped (NodeBase.DocumentBits.shadow_trees_seen) and would have acted");
        return;
    }
    // A child with nothing under it, that is no slot, of a parent that is no host and no slot: most of them, in a page with one
    // component somewhere.
    if (!shadow_dom_algorithms.slotStepsMayApply(node, parent)) return;
    shadow_dom_algorithms.runInsertionSlotSteps(parent.allocator(), node, parent, around.styled()) catch |err| {
        std.log.scoped(.mutation).warn("slot assignment after insertion failed: {}", .{err});
    };
}

/// The slot steps of remove (8-10) and move (14-16); see insertionSlotSteps.
fn removingSlotSteps(node: *NodeBase, parent: *NodeBase, around: *const Around) void {
    if (!around.seen.shadow_trees_seen) {
        if (node_steps.auditingNow() and shadow_dom_algorithms.slotStepsApply(node, parent)) invariant.fail(@src(), "a removal's slot steps were skipped (NodeBase.DocumentBits.shadow_trees_seen) and would have acted");
        return;
    }
    // A child with nothing under it, that is no slot, of a parent that is no host and no slot: most of them, in a page with one
    // component somewhere.
    if (!shadow_dom_algorithms.slotStepsMayApply(node, parent)) return;
    shadow_dom_algorithms.runRemovingSlotSteps(parent.allocator(), node, parent, around.styled()) catch |err| {
        std.log.scoped(.mutation).warn("slot assignment after removal failed: {}", .{err});
    };
}

/// Helper: Check if node is a host-including inclusive ancestor of other
/// Spec: https://dom.spec.whatwg.org/#concept-tree-host-including-inclusive-ancestor
///
/// DOM: "An object A is a host-including inclusive ancestor of an object B,
/// if either A is an inclusive ancestor of B, or if B's root has a non-null
/// host and A is a host-including inclusive ancestor of B's root's host."
///
/// True when `node` is a host-including inclusive ancestor of `other` - the
/// question pre-insertion validity step 2 asks with (node, parent). This used
/// to ask it backwards (`tree_helpers.isInclusiveAncestor(node, other)` is
/// "`other` is an inclusive ancestor of `node`"), so moving a child within its
/// own parent threw HierarchyRequestError while inserting an ancestor into its
/// own descendant succeeded and made a cycle that hung every later tree walk.
fn isHostIncludingInclusiveAncestor(node: anytype, other: anytype) bool {
    const ancestor: *const NodeBase = @ptrCast(node);
    var current: *const NodeBase = @ptrCast(other);
    // A node with no children is an inclusive ancestor of itself alone, and
    // a host-including ancestor of anything more only as a host - of a
    // shadow root, or of template contents. So a new leaf, the node nearly
    // every insert brings, answers here, where the walk below climbs the
    // parent's whole ancestry and then its root's host chain: a tree built
    // one node at a time cost O(nodes x depth) (lane crash1 batch 3). WebKit's
    // Node::isDescendantOf returns false at `!other.hasChildNodes()`, Blink's
    // Node::IsShadowIncludingAncestorOf at `!has_children && !has_shadow`.
    if (ancestor.firstChild() == null and !ancestor.is_shadow_host and !hostsTemplateContents(ancestor)) return ancestor == current;
    // DOM host-including inclusive ancestor: follow every fragment host.
    // A fixed depth would permit a cycle through valid, deeply nested templates.
    while (true) {
        if (tree_helpers.isInclusiveAncestor(current, ancestor)) return true;
        // B's root, and whether it is a shadow root with a host.
        var root = current;
        while (root.parent_node) |parent| root = parent;
        if (root.node_type != DOCUMENT_FRAGMENT_NODE) return false;
        const root_opaque = instance_bridge.getInstance(@constCast(root)) orelse return false;
        const root_instance: *runtime.Instance = @ptrCast(@alignCast(root_opaque));
        const host = template_contents.host(root_instance) orelse return false;
        current = instance_bridge.getNodeBase(host) orelse return false;
    }
}

/// Whether `node` is a template whose contents exist: the host of a
/// DocumentFragment that host-including ancestry passes through.
fn hostsTemplateContents(node: *const NodeBase) bool {
    if (node.node_type != ELEMENT_NODE) return false;
    const instance = instanceOfNode(@constCast(node)) orelse return false;
    return template_contents.contentOf(instance) != null;
}

/// `node`'s node document, which the live-range and NodeIterator steps key
/// their lists on, read through the Node interface. A document is its own node
/// document.
///
/// Read from the node's own document word (NodeBase.documentInstance, one load), with its net
/// (documentIsLive) - what Node.get_ownerDocument answers, without the generated interface's
/// call and Node's state lookup around it, which every removal paid two or three times for its
/// live range and NodeIterator pre-remove steps (~690 instructions on dom.insert-remove; lane
/// ins653).
fn nodeDocument(node: anytype) ?*runtime.Instance {
    const base: *NodeBase = @ptrCast(@constCast(node));
    const instance = base.registeredInstance() orelse return null;
    if (base.node_type == DOCUMENT_NODE) return instance;
    const document = base.documentInstance() orelse return null;
    // A document freed under a node that names it reads as none, as ownerDocument's
    // InvalidStateError did through `catch null`.
    if (!base.documentIsLive()) return null;
    return document;
}

/// Hold the teardowns of `document`'s agent for a walk of its live ranges
/// or NodeIterators (engine.holdTeardowns): a step's engine call can start a
/// collection, and what it collects is torn down when the walk ends, not
/// under it - neither a range the walk has not reached nor the one it is
/// stepping. The cursor (dom.live_range_list) keeps the walk whole when an
/// entry leaves anyway, as a range that moves to another document does.
///
/// A hold must not span script, and these walks run none: their steps set
/// boundary points and offsets (Range's live-range steps, setStart/setEnd in
/// the replace-data and normalize steps), redraw traced edges, queue a
/// selectionchange task without running it (dom.selection.rangeMutated), and
/// move a NodeIterator's reference - its filter is not called by the
/// pre-removing steps. No event is dispatched and no microtask checkpoint is
/// performed inside one.
fn holdTeardownsFor(document: *runtime.Instance) engine.TeardownHold {
    return engine.holdTeardowns(document.ctx);
}

/// One pass over a document's live ranges for the steps of "insert" and
/// "remove", which find a boundary point to move in few of them, or in none.
///
/// Moving one is Range's (dom.range_boundaries): it redraws the edge that
/// keeps the boundary's node, and tells the selection the range is of - engine
/// calls, which can start a collection whose prologue tears down the ranges
/// collected before it, each leaving this list under the pass
/// (live_range_list.zig; lane rangeuaf). So before the first one the pass joins
/// the list's walks and holds teardowns (`moving`). Until then it only reads,
/// and a pass that moves nothing does neither (lane ins653).
const RangePass = struct {
    document: *runtime.Instance,
    ranges: *document_internals.LiveObjects,
    live: *const range_boundaries.LiveRange,
    walk: document_internals.LiveObjects.Walk,
    places: range_boundaries.Places,
    hold: ?engine.TeardownHold = null,

    /// Over the ranges with an end in one of `at`, or in `under`, if there is one, or in a node under it. Null where there can be none.
    inline fn of(document: *runtime.Instance, at: []const ?*NodeBase, under: ?*NodeBase) ?RangePass {
        if (!documentBitsOf(document).live_ranges_seen) return null;
        const ranges = document_internals.liveRanges(document) orelse return null;
        if (ranges.isEmpty()) return null;
        const live = range_boundaries.liveRange() orelse return null;
        const places = placesIn(ranges, live, at, under) orelse return null;
        return .{ .document = document, .ranges = ranges, .live = live, .walk = ranges.unlistedWalk(), .places = places };
    }

    fn next(self: *RangePass) callconv(hot) ?*runtime.Instance {
        return self.places.next(self.live, &self.walk);
    }

    /// Before each boundary point that goes to another node.
    inline fn moving(self: *RangePass) void {
        if (self.hold == null) self.join();
    }

    /// Before each boundary point of a range at `points` whose offset alone changes: a number of the range's own, unless
    /// the range is a Selection's, which is told.
    inline fn counting(self: *RangePass, points: *const range_boundaries.LivePoints) void {
        if (points.selected) self.moving();
    }

    noinline fn join(self: *RangePass) void {
        self.hold = holdTeardownsFor(self.document);
        self.ranges.joinWalk(&self.walk);
    }

    inline fn end(self: *RangePass) void {
        const hold = self.hold orelse return;
        self.ranges.endWalk(&self.walk);
        hold.release();
    }
};

/// Where a change can move an end of one of `ranges`: in one of `at`, or in `under`, if there is one, or in a node under it. Null: in none of them was one ever.
/// (`ranges` has one at least.) The tests' audit asks every range all the same whether the pass would go by one with an end there.
noinline fn placesIn(ranges: *document_internals.LiveObjects, live: *const range_boundaries.LiveRange, at: []const ?*NodeBase, under: ?*NodeBase) ?range_boundaries.Places {
    const places: range_boundaries.Places = .of(ranges, at, under);
    if (node_steps.auditingNow() and !places.every) {
        const aside: work_counts.Aside = .begin();
        defer aside.end();
        var walk = ranges.unlistedWalk();
        while (walk.nextEntry()) |range| {
            const points = live.points(range) orelse continue;
            for ([_]?*runtime.Instance{ points.start_container, points.end_container }) |boundary| {
                const node = instance_bridge.getNodeBase(boundary orelse continue) orelse continue;
                const is_there = for (at) |one| {
                    if (node == one) break true;
                } else if (under) |tree| tree_helpers.isInclusiveDescendant(tree, node) else false;
                if (is_there) invariant.assert(std.mem.indexOfScalar(*runtime.Instance, places.nodes[0..places.len], boundary.?) != null, @src());
            }
        }
    }
    return if (places.isNone()) null else places;
}

/// The index of a child, looked for when a step first needs it: a pass over
/// ranges whose boundaries are all in other nodes needs none (Blink's
/// RangeBoundaryPoint keeps the child before a boundary and counts its offset
/// when script asks for it, so its steps never do).
const AskedIndex = struct {
    parent: *NodeBase,
    child: *NodeBase,
    found: ?u32 = null,

    inline fn get(self: *AskedIndex) u32 {
        return self.found orelse self.find();
    }

    noinline fn find(self: *AskedIndex) u32 {
        const index = child_index.indexOf(self.parent, self.child);
        self.found = index;
        return index;
    }
};

/// DOM "remove" steps 4 to 7 for `node`, which is still its parent's child: a
/// boundary point inside node goes to node's place in its parent, and one after
/// that place in the parent moves down by one.
///
/// Spec: https://dom.spec.whatwg.org/#live-range-pre-remove-steps
///
/// Each live range's boundary points are read once, through Range's
/// dom.range_boundaries steps. Steps 4 and 6 are alternatives for its start, and
/// 5 and 7 for its end: a boundary that step 4 sets to (parent, index) is not
/// after index.
fn runLiveRangePreRemoveSteps(node: *NodeBase) void {
    // Steps 1 and 2: "Let parent be node's parent."
    const parent = node.parent_node orelse return;
    const container = parent.registeredInstance() orelse return;
    const document = nodeDocument(node) orelse return;
    var pass = RangePass.of(document, &.{parent}, node) orelse return;
    defer pass.end();
    // Step 3: "Let index be node's index."
    var index: AskedIndex = .{ .parent = parent, .child = node };
    const itself = node.registeredInstance();
    const leaf = node.firstChild() == null;
    while (pass.next()) |range| {
        const points = pass.live.points(range) orelse continue;

        // Step 4: "For each live range whose start node is an inclusive descendant of node, set its start to (parent, index)."
        const start_inside = boundaryInside(node, itself, leaf, points.start_container);
        if (start_inside) {
            pass.moving();
            pass.live.set_start(range, container, index.get());
        } else if (points.start_container == container and points.start_offset > index.get()) {
            // Step 6: "For each live range whose start node is parent and start offset is greater than index, decrease its
            // start offset by 1."
            pass.counting(&points);
            pass.live.set_start_offset(range, points.start_offset - 1);
        }

        // Step 5: "For each live range whose end node is an inclusive descendant of node, set its end to (parent, index)."
        // A range that starts and ends in one node (a collapsed range, a selection's caret) has step 4's answer.
        if (if (points.end_container == points.start_container) start_inside else boundaryInside(node, itself, leaf, points.end_container)) {
            pass.moving();
            pass.live.set_end(range, container, index.get());
        } else if (points.end_container == container and points.end_offset > index.get()) {
            // Step 7: "For each live range whose end node is parent and end offset is greater than index, decrease its end
            // offset by 1."
            pass.counting(&points);
            pass.live.set_end_offset(range, points.end_offset - 1);
        }
    }
}

/// Whether `container`, a boundary's node, is an inclusive descendant of `node`: `itself`, or for a node that is no
/// `leaf` one under it.
inline fn boundaryInside(node: *const NodeBase, itself: ?*runtime.Instance, leaf: bool, container: ?*runtime.Instance) bool {
    const boundary = container orelse return false;
    if (boundary == itself) return true;
    if (leaf) return false;
    return tree_helpers.isDescendant(node, instance_bridge.getNodeBase(boundary) orelse return false);
}

/// DOM "insert" step 5, for `count` nodes about to be linked before `child`: "For each live range whose start node is
/// parent and start offset is greater than child's index, increase its start offset by count", and the same for its end.
///
/// Spec: https://dom.spec.whatwg.org/#concept-node-insert
fn runLiveRangeInsertSteps(parent: *NodeBase, child: *NodeBase, count: usize) void {
    const container = parent.registeredInstance() orelse return;
    const document = nodeDocument(parent) orelse return;
    var pass = RangePass.of(document, &.{parent}, null) orelse return;
    defer pass.end();
    var index: AskedIndex = .{ .parent = parent, .child = child };
    while (pass.next()) |range| {
        const points = pass.live.points(range) orelse continue;
        if (points.start_container == container and points.start_offset > index.get()) {
            pass.counting(&points);
            pass.live.set_start_offset(range, @intCast(points.start_offset + count));
        }
        if (points.end_container == container and points.end_offset > index.get()) {
            pass.counting(&points);
            pass.live.set_end_offset(range, @intCast(points.end_offset + count));
        }
    }
}

/// Live range updates for "split a Text node", steps 7.2 through 7.5.
/// Spec: https://dom.spec.whatwg.org/#concept-text-split
///
/// Called by `Text.splitText` *after* `newNode` has been inserted into
/// `parent`. The insert algorithm's own step 5 has already shifted ranges whose
/// offset is strictly greater than newNode's index; these four steps are the
/// separate ones the split algorithm adds on top, and they do not overlap with
/// it: 7.4/7.5 match the single offset `index of node + 1` exactly.
///
/// Non-throwing. A node with no document, or a document with no registered
/// ranges, simply has nothing to update - the overwhelmingly common case.
///
/// `node` and `new_node` are `*runtime.Instance` for Text nodes, `parent` the
/// `*runtime.Instance` they now live under.
pub fn runLiveRangeSplitSteps(
    node: *runtime.Instance,
    new_node: *runtime.Instance,
    parent: *runtime.Instance,
    offset: u32,
) void {
    const doc = (interfaces.Node.get_ownerDocument(node) catch null) orelse return;
    const ranges = document_internals.liveRanges(doc) orelse return;
    if (ranges.isEmpty()) return;

    // Index of node in parent, for steps 7.4 and 7.5. Inserting newNode after
    // node does not move node, so this is the same index the spec means.
    const node_base_ptr = instance_bridge.getNodeBase(node) orelse return;
    const parent_base_ptr = instance_bridge.getNodeBase(parent) orelse return;
    const live = range_boundaries.liveRange() orelse return;
    const places = placesIn(ranges, live, &.{ node_base_ptr, parent_base_ptr }, null) orelse return;
    const node_index_usize = tree_helpers.getChildIndex(parent_base_ptr, node_base_ptr) orelse return;
    const node_index: u32 = @intCast(node_index_usize);

    // Through a cursor: 7.2 and 7.3 redraw a range's edges, which can tear
    // collected ranges down mid-walk (runLiveRangePreRemoveSteps).
    const hold = holdTeardownsFor(doc);
    defer hold.release();
    var walk: document_internals.LiveObjects.Walk = undefined;
    ranges.beginWalk(&walk);
    defer ranges.endWalk(&walk);
    while (places.next(live, &walk)) |range| {
        // Read once, and kept current as 7.2 and 7.3 move the points.
        var points = live.points(range) orelse continue;

        // Step 7.2: start node is node and start offset > offset ->
        // move the boundary to newNode, rebased.
        if (points.start_container == node) {
            if (points.start_offset > offset) {
                live.set_start(range, new_node, points.start_offset - offset);
                points.start_container = new_node;
                points.start_offset -= offset;
            }
        }

        // Step 7.3: same for the end boundary.
        if (points.end_container == node) {
            if (points.end_offset > offset) {
                live.set_end(range, new_node, points.end_offset - offset);
                points.end_container = new_node;
                points.end_offset -= offset;
            }
        }

        // Step 7.4: start node is parent and start offset == node's index + 1.
        // The container as 7.2 left it: a boundary it moved to newNode is not
        // on parent, so it cannot match here.
        if (points.start_container == parent) {
            if (points.start_offset == node_index + 1) {
                live.set_start_offset(range, points.start_offset + 1);
            }
        }

        // Step 7.5: same for the end boundary.
        if (points.end_container == parent) {
            if (points.end_offset == node_index + 1) {
                live.set_end_offset(range, points.end_offset + 1);
            }
        }
    }
}

/// Where "replace data" steps 8-11 move a boundary offset `bp_offset` in
/// the replaced node: into `offset` when it fell inside the replaced code
/// units, shifted by what was inserted less what was removed when it lay
/// after them, unchanged otherwise.
pub fn replaceDataBoundaryOffset(bp_offset: u32, offset: u32, count: u32, data_length: u32) u32 {
    // Steps 8 and 9: "greater than offset but less than or equal to offset
    // + count: set its offset to offset."
    if (bp_offset > offset and bp_offset <= offset + count) return offset;
    // Steps 10 and 11: "greater than offset + count: increase its offset by
    // data's length and decrease it by count."
    if (bp_offset > offset + count) return bp_offset + data_length - count;
    return bp_offset;
}

/// DOM "replace data" steps 8-11, for the live ranges of `node`'s node
/// document: each boundary point in `node` follows the replaced code units.
/// Run after steps 5-7 have changed the data, with `count` already clamped by
/// step 3, so every new offset is within the node's new length.
///
/// Spec: https://dom.spec.whatwg.org/#concept-cd-replace
///
/// The boundary points are read through `range_boundaries` and written
/// through Range's own setStart/setEnd. A start is written before its end;
/// the offsets keep their order (the map above never reverses two offsets),
/// so setStart's "bp is after the range's end" collapse, when an insertion
/// carries the start past the old end, is undone by the setEnd that follows.
pub fn runLiveRangeReplaceDataSteps(node: *runtime.Instance, offset: u32, count: u32, data_length: u32) void {
    const doc = (interfaces.Node.get_ownerDocument(node) catch null) orelse return;
    const ranges = document_internals.liveRanges(doc) orelse return;
    if (ranges.isEmpty()) return;
    const live = range_boundaries.liveRange() orelse return;
    const places = placesIn(ranges, live, &.{instance_bridge.getNodeBase(node) orelse return}, null) orelse return;
    // Through a cursor: a setter's engine calls can tear collected ranges
    // down mid-walk (runLiveRangePreRemoveSteps).
    const hold = holdTeardownsFor(doc);
    defer hold.release();
    var walk: document_internals.LiveObjects.Walk = undefined;
    ranges.beginWalk(&walk);
    defer ranges.endWalk(&walk);
    while (places.next(live, &walk)) |range| {
        const bp = range_boundaries.of(range) orelse continue;
        if (bp.start_container == node) {
            const moved = replaceDataBoundaryOffset(bp.start_offset, offset, count, data_length);
            if (moved != bp.start_offset) interfaces.Range.call_setStart(range, node, moved) catch {};
        }
        if (bp.end_container == node) {
            const moved = replaceDataBoundaryOffset(bp.end_offset, offset, count, data_length);
            if (moved != bp.end_offset) interfaces.Range.call_setEnd(range, node, moved) catch {};
        }
    }
}

/// DOM normalize() steps 6.1-6.4, for `current`, one of `node`'s contiguous
/// exclusive Text nodes whose data node now ends with, starting at `length`:
/// every boundary point in current, or at current's place in its parent,
/// moves into node. Run before current is removed (step 7), so the live
/// range pre-remove steps then find nothing of these ranges left in it.
///
/// Spec: https://dom.spec.whatwg.org/#dom-node-normalize
///
/// A start moved into node is before any end still in current or at a later
/// point of the parent, so setStart never collapses the range here.
pub fn runLiveRangeNormalizeSteps(node: *runtime.Instance, current: *runtime.Instance, length: u32) void {
    const doc = (interfaces.Node.get_ownerDocument(node) catch null) orelse return;
    const ranges = document_internals.liveRanges(doc) orelse return;
    if (ranges.isEmpty()) return;
    const live = range_boundaries.liveRange() orelse return;
    const base = instance_bridge.getNodeBase(current) orelse return;
    const places = placesIn(ranges, live, &.{ base, base.parent_node }, null) orelse return;

    // currentNode's parent and index, for steps 6.3 and 6.4.
    const parent = interfaces.Node.get_parentNode(current) catch null;
    const index: ?u32 = blk: {
        var i: u32 = 0;
        var sibling = interfaces.Node.get_previousSibling(current) catch null;
        while (sibling) |s| : (sibling = interfaces.Node.get_previousSibling(s) catch null) i += 1;
        break :blk i;
    };

    // Through a cursor: setStart and setEnd redraw a range's edges, which
    // can tear collected ranges down mid-walk (runLiveRangePreRemoveSteps).
    const hold = holdTeardownsFor(doc);
    defer hold.release();
    var walk: document_internals.LiveObjects.Walk = undefined;
    ranges.beginWalk(&walk);
    defer ranges.endWalk(&walk);
    while (places.next(live, &walk)) |range| {
        const bp = range_boundaries.of(range) orelse continue;
        // Step 6.1: "For each live range whose start node is currentNode: add
        // length to its start offset and set its start node to node."
        if (bp.start_container == current) {
            interfaces.Range.call_setStart(range, node, bp.start_offset + length) catch {};
        }
        // Step 6.2: "For each live range whose end node is currentNode: add
        // length to its end offset and set its end node to node."
        if (bp.end_container == current) {
            interfaces.Range.call_setEnd(range, node, bp.end_offset + length) catch {};
        }
        // Step 6.3: "For each live range whose start node is currentNode's
        // parent and start offset is currentNode's index: set its start node
        // to node and its start offset to length."
        if (parent != null and bp.start_container == parent.? and bp.start_offset == index.?) {
            interfaces.Range.call_setStart(range, node, length) catch {};
        }
        // Step 6.4: "For each live range whose end node is currentNode's
        // parent and end offset is currentNode's index: set its end node to
        // node and its end offset to length."
        if (parent != null and bp.end_container == parent.? and bp.end_offset == index.?) {
            interfaces.Range.call_setEnd(range, node, length) catch {};
        }
    }
}

test "replace data moves a boundary inside the replaced units to offset, and one after them by the difference" {
    // "abcdef", replace 2 units at 1 with "XYZ" -> "aXYZdef".
    try std.testing.expectEqual(@as(u32, 0), replaceDataBoundaryOffset(0, 1, 2, 3));
    try std.testing.expectEqual(@as(u32, 1), replaceDataBoundaryOffset(1, 1, 2, 3));
    try std.testing.expectEqual(@as(u32, 1), replaceDataBoundaryOffset(2, 1, 2, 3));
    try std.testing.expectEqual(@as(u32, 1), replaceDataBoundaryOffset(3, 1, 2, 3));
    try std.testing.expectEqual(@as(u32, 5), replaceDataBoundaryOffset(4, 1, 2, 3));
    try std.testing.expectEqual(@as(u32, 7), replaceDataBoundaryOffset(6, 1, 2, 3));
    // Deleting everything ("data = ''" on "abc"): every offset goes to 0.
    try std.testing.expectEqual(@as(u32, 0), replaceDataBoundaryOffset(3, 0, 3, 0));
    // Appending (offset = length, count 0): nothing moves.
    try std.testing.expectEqual(@as(u32, 3), replaceDataBoundaryOffset(3, 3, 0, 5));
}

/// Helper: Run NodeIterator pre-remove steps for all iterators
/// Spec: https://dom.spec.whatwg.org/#nodeiterator-pre-removing-steps
fn runNodeIteratorPreRemoveSteps(node: anytype) void {
    // Get the node's document to access the list of NodeIterators
    const doc_instance = nodeDocument(node) orelse return;
    if (!documentBitsOf(doc_instance).node_iterators_seen) return;

    // The document's NodeIterators
    const iterators = document_internals.nodeIterators(doc_instance) orelse return;
    if (iterators.isEmpty()) return;

    // Get the node as a runtime.Instance for passing to NodeIterator.preRemoveSteps
    const node_base_ptr: *NodeBase = @ptrCast(node);
    const node_instance = instance_bridge.getInstance(node_base_ptr) orelse return;
    const node_runtime: *runtime.Instance = @ptrCast(@alignCast(node_instance));

    // For each NodeIterator object iterator whose root's node document is node's node document,
    // run the NodeIterator pre-removing steps given node and iterator.
    // Through a cursor: a new reference redraws the iterator's edge to it,
    // an engine call that can tear collected iterators down mid-walk, each
    // leaving this list (runLiveRangePreRemoveSteps).
    const hold = holdTeardownsFor(doc_instance);
    defer hold.release();
    var walk: document_internals.LiveObjects.Walk = undefined;
    iterators.beginWalk(&walk);
    defer iterators.endWalk(&walk);
    while (walk.nextEntry()) |iterator| {
        @import("traversal.zig").preRemoveNodeIterator(iterator, node_runtime);
    }
}

/// Move step 13: `node` leaves `old_parent`'s children - the sibling links
/// and both ends (the links are the children: NodeBase.children), as
/// removeHeld's step 7. Its parent link stays until linkForMove
/// (refcount.moveChild writes it there with the counts): see `move`.
fn unlinkForMove(node: *NodeBase, old_parent: *NodeBase) void {
    // It stays in its tree, or comes to another: the lists are told either way.
    listsHoldEach(node, &.of(old_parent));
    old_parent.unlinkChild(node);
}

/// Move steps 20-21: `node` joins `new_parent`'s children before `child`
/// (null: at the end) - the sibling links and both ends, as insertWith's
/// step 7.2-7.3 - with the parent write and the counts moved
/// from `old_parent`'s tree to `new_parent`'s in one step (refcount.moveChild:
/// the new chain gains first, so no total passes through zero), and a wrapped
/// node's opaque root and tree edges following it: it leaves its old
/// parent's and joins its new one's (refcount design section 7 step 4).
fn linkForMove(node: *NodeBase, old_parent: *NodeBase, new_parent: *NodeBase, child: ?*NodeBase) void {
    new_parent.linkChildBefore(node, child);
    refcount.moveChild(node, new_parent);
    if (old_parent != new_parent) {
        leftTree(node, old_parent);
        joinedTree(node, new_parent);
    }
}

/// Node tracing's opaque root follows the tree (refcount design 2.2, section 7
/// step 4): `node` - the root of a subtree just linked under `parent` - joins
/// `parent`'s opaque root, if it has a wrapper. Only for an engine that
/// emulates wrapper tracing with edges (engine.capabilities.wrapper_tracing
/// == .emulated): one that traces natively - V8 since the wrapper redesign's
/// P7 - finds a tree's wrappers from its nodes while it marks, so the call
/// compiles out there (tmp/redesign/wrapper-redesign-design.md 3.3). One
/// field test (the engine's wrapper slot on NodeBase, `wrapper.isEmpty()`),
/// so a parse or an innerHTML of unwrapped nodes never calls the engine;
/// only the subtree's root changes trees, so its descendants are not visited
/// (the adapter's insertion-steps hook visited and looked up each one).
fn joinedTree(node: *NodeBase, parent: *NodeBase) void {
    if (engine.capabilities.wrapper_tracing != .emulated) return;
    if (node.wrapper.isEmpty()) return;
    const member = instance_bridge.getInstance(node) orelse return;
    const owner = instance_bridge.getInstance(parent) orelse return;
    engine.joinOpaqueRoot(@ptrCast(@alignCast(member)), @ptrCast(@alignCast(owner)));
}

/// `node` - the root of a subtree just unlinked from `old_parent` - leaves
/// its old tree's opaque root and is a root of its own, if it has a wrapper
/// (an `.emulated` engine's only, as `joinedTree`).
fn leftTree(node: *NodeBase, old_parent: *NodeBase) void {
    if (engine.capabilities.wrapper_tracing != .emulated) return;
    if (node.wrapper.isEmpty()) return;
    const member = instance_bridge.getInstance(node) orelse return;
    const owner = instance_bridge.getInstance(old_parent) orelse return;
    engine.leaveOpaqueRoot(@ptrCast(@alignCast(member)), @ptrCast(@alignCast(owner)));
}

/// After a tree left `old_document`: every live range of `old_document`
/// moves to its start node's document if that is no longer this one. Moving
/// a range removes it from this list, which the walk's cursor allows for
/// (Blink's DidMoveTreeToNewDocument copies ranges_ for the same reason; a
/// copy here would also hold ranges a teardown frees mid-walk).
fn moveLiveRangesAfterAdoption(old_document: *runtime.Instance) void {
    const ranges = document_internals.liveRanges(old_document) orelse return;
    if (ranges.isEmpty()) return;
    const hold = holdTeardownsFor(old_document);
    defer hold.release();
    var walk: document_internals.LiveObjects.Walk = undefined;
    ranges.beginWalk(&walk);
    defer ranges.endWalk(&walk);
    while (walk.nextEntry()) |range| {
        range_boundaries.updateOwnerDocument(range) catch {};
    }
}

/// Move step 25: "For each shadow-including inclusive descendant
/// inclusiveDescendant of node, in shadow-including tree order: 1. Let
/// isSubtreeRoot be true if inclusiveDescendant is node; otherwise false.
/// 2. If inclusiveDescendant is custom and newParent is connected, then
/// enqueue a custom element callback reaction with inclusiveDescendant,
/// callback name "connectedMoveCallback", and « ». 3. Run the moving steps
/// with inclusiveDescendant, isSubtreeRoot, and oldParent." (whatwg/dom
/// 2026-11-10 put the callback before the moving steps.)
///
/// The moving-steps callbacks receive oldParent for the subtree root and
/// null for every descendant: isSubtreeRoot and oldAncestor in one argument
/// (the HTML moving steps of option, selectedcontent, img and source read
/// oldAncestor only when isSubtreeRoot is true).
fn runMovingStepsForTree(node: *NodeBase, old_parent: *NodeBase, new_parent_connected: bool) void {
    var descendants = tree_helpers.getShadowIncludingInclusiveDescendants(node.allocator(), node) catch {
        // No room for the list: the same steps over the light tree, without
        // its shadow trees, rather than none.
        runMovingStepsOn(node, old_parent, new_parent_connected);
        var current = node.firstChild();
        while (current) |descendant| {
            runMovingStepsOn(descendant, null, new_parent_connected);
            current = nextInSubtree(descendant, node);
        }
        return;
    };
    defer descendants.deinit();
    for (descendants.toSlice(), 0..) |descendant, i| {
        runMovingStepsOn(descendant, if (i == 0) old_parent else null, new_parent_connected);
    }
}

/// The node after `current` in `root`'s light subtree, in tree order.
fn nextInSubtree(current: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (current.firstChild()) |first| return first;
    var at = current;
    while (at != root) {
        if (at.next_sibling) |next| return next;
        at = at.parent_node orelse return null;
    }
    return null;
}

/// Move steps 25.2-25.3 for one shadow-including inclusive descendant: the
/// connectedMoveCallback, then the moving steps.
fn runMovingStepsOn(descendant: *NodeBase, old_parent: ?*NodeBase, new_parent_connected: bool) void {
    if (new_parent_connected) enqueueCustomElementCallback(descendant, .connected_move, .none);
    runMovingSteps(descendant, old_parent);
}

/// Adopt's share of the sticky document bits (NodeBase.DocumentBits): what the old document has
/// seen, the new one has from now on, but for the facts about the old document's own style engine.
/// Never cleared. A node that names no live document (`old` null: it was given none, or its
/// document was freed under it) has nothing to say what it carries: the new document takes every
/// fact as seen, so each step asks for itself.
fn carryDocumentBits(old: ?*NodeBase, new: *NodeBase) void {
    if (new.node_type != DOCUMENT_NODE) return;
    const seen: NodeBase.DocumentBits = if (old) |document| (if (document.node_type == DOCUMENT_NODE) document.documentBits().* else return) else NodeBase.DocumentBits.carried_by_adoption;
    new.documentBits().adopt(seen);
    // Who takes an element out of the tree from here on asks the new document, which knows none of these lists.
    if (old) |document| if (seen.detached_tree_lists) node_holds.TreeLists.holdEach(document);
}

fn instanceOfNode(node: ?*NodeBase) ?*runtime.Instance {
    const object = instance_bridge.getInstance(node orelse return null) orelse return null;
    return @ptrCast(@alignCast(object));
}

/// HTML's element insertion, removing and moving steps reset the form owner
/// (4.10.18.3); for form-associated custom elements that reset is kept
/// (formAssociatedCallback), and runs only over what the mutation reached.
///
/// A kept owner is one of three rare things - an association the parser made, a form's past names,
/// a form-associated custom element - and each marks the document it is made in, so nearly every
/// document answers with one bit (NodeBase.DocumentBits.form_owners_seen; lane ins653 D17, [ruling
/// ins653-30]). `node`'s own document: a removed node keeps it, and an inserted one is its
/// parent's. A Debug build asks whether there was one all the same.
fn formSubtreeMoved(node: *NodeBase, old_parent: ?*NodeBase, new_parent: ?*NodeBase) void {
    formSubtreeMovedIn(documentMayHave(node, "form_owners_seen"), node, old_parent, new_parent);
}

/// `formSubtreeMoved`, where `seen` is whether `node`'s document may have a kept form owner.
inline fn formSubtreeMovedIn(seen: bool, node: *NodeBase, old_parent: ?*NodeBase, new_parent: ?*NodeBase) void {
    if (!seen) {
        if (node_steps.auditingNow()) if (instanceOfNode(node)) |instance| if (custom_elements.formOwnersKept(instance)) invariant.fail(@src(), "a form owner reset was skipped (NodeBase.DocumentBits.form_owners_seen) and had an owner to reset");
        return;
    }
    custom_elements.formSubtreeMoved(instanceOfNode(node) orelse return, instanceOfNode(old_parent), instanceOfNode(new_parent));
}

/// Insert steps 7.7.1-7.7.2 for `node`: nearly every node answers from its own flags.
inline fn runCustomElementInsertionSteps(node: *NodeBase) void {
    if (customElementStepsDue(node)) connectCustomElement(node);
}

inline fn customElementStepsDue(node: *const NodeBase) bool {
    return node.is_connected and customElementStepsDueConnected(node);
}

/// `customElementStepsDue` for `node` once it is connected.
inline fn customElementStepsDueConnected(node: *const NodeBase) bool {
    switch (node.node_type) {
        // The element's own flags answer for nearly every element (lane ins653 D8): one in the
        // "uncustomized" state was made with neither a valid custom element name nor an is value
        // (DOM "create an element" step 6), so no registry has a definition for it to be upgraded
        // to, and one whose registry is its node document's, or none, has no scoped registry to
        // remember the document. Blink (Element::InsertedInto), Gecko
        // (Element::BindToTree) and WebKit (Element::insertedIntoAncestor) test the element's
        // own custom element state here too.
        //
        // One in the "undefined" state is upgraded where its registry has a definition by now: none has where no registry of
        // the Browser ever had one of its name (element_name.ElementName.defined; GitHub #1104).
        ELEMENT_NODE => return node.element.registry_place == .rare or switch (node.element.customElementState()) {
            .uncustomized => false,
            .undefined => mayBeDefined(node),
            .failed, .precustomized, .custom => true,
        },
        // A shadow root, below.
        DOCUMENT_FRAGMENT_NODE => return true,
        else => return false,
    }
}

/// Whether a definition may be for `node`, an element in the "undefined" state: by its name, or by the is value that one of a static name has. Or whether its
/// registry wants to know of it as of one that waits (dom.waiting_elements).
inline fn mayBeDefined(node: *const NodeBase) bool {
    const name = element_data.ofElement(node).name;
    if (name.is_static or name.defined or name.listed) return true;
    if (builtin.mode == .debug) invariant.assert(custom_elements.lookup(interfaces.Element.get_customElementRegistry(node.instance()) catch null, name.namespace_uri, name.local_name, null) == null, @src());
    return false;
}

fn connectCustomElement(node: *NodeBase) void {
    const object = instance_bridge.getInstance(node) orelse return;
    const instance: *runtime.Instance = @ptrCast(@alignCast(object));
    const registry = if (node.node_type == ELEMENT_NODE)
        interfaces.Element.get_customElementRegistry(instance) catch null
    else if (instance.stateAs(interfaces.ShadowRoot.State) != null)
        interfaces.ShadowRoot.get_customElementRegistry(instance) catch null
    else
        null;
    // DOM insert 7.7.3.1 / 7.7.4: a scoped registry remembers this document.
    if (registry) |value| {
        if (custom_elements.isScoped(value)) {
            if (interfaces.Node.get_ownerDocument(instance) catch null) |document| custom_elements.associateDocument(value, document) catch {};
        }
    }
    if (node.node_type != ELEMENT_NODE) return;
    // DOM insert 7.7.3.2: a custom element gets connectedCallback.
    //
    // Deviation from the cached spec text, stated (CE2-S3; the user's
    // browsers-first rule, 2026-10-08): specs/whatwg/dom.md insert step
    // 7.7.3 enqueues it only when the element's custom element registry is
    // non-null, and an element adopted into a document with no registry
    // (new Document(), createHTMLDocument) has a null one. Chrome 157, Edge
    // 157 and Firefox 159 enqueue it whatever the registry
    // (custom-elements/connected-callbacks.html 40/40 and
    // adopted-callback.html 71/71 on wpt.fyi stable/experimental; Crane had
    // 15/40 and 16/71), and the question is open upstream - so a custom
    // element is connected whatever its registry. The scoped-document-set
    // append above and the try-to-upgrade below stay gated on a registry
    // (with none there is no definition to find).
    switch (node.element.customElementState()) {
        .custom => custom_elements.enqueueCallback(instance, .connected, .none),
        // One a scoped registry names comes here to be remembered above; no definition of that
        // registry can name it either.
        .uncustomized => {},
        else => if (registry != null) custom_elements.tryUpgrade(instance),
    }
}

fn enqueueCustomElementCallback(node: anytype, kind: custom_elements.CallbackType, args: custom_elements.CallbackArgs) void {
    // "If element is custom" (DOM; HTML "enqueue a custom element callback reaction"): its own flags.
    if (node.node_type != ELEMENT_NODE or node.element.customElementState() != .custom) return;
    const object = instance_bridge.getInstance(@ptrCast(node)) orelse return;
    custom_elements.enqueueCallback(@ptrCast(@alignCast(object)), kind, args);
}

/// Helper: Run moving steps hook for a node
/// Spec: Moving steps are defined by specifications
/// Called during the move algorithm for each shadow-including descendant
fn runMovingSteps(node: *NodeBase, old_parent: ?*NodeBase) void {
    node_steps.runMoving(node, old_parent);
}

/// DOM §4.5 - Adopt
/// Spec: https://dom.spec.whatwg.org/#concept-node-adopt
///
/// To adopt a node into a document:
/// 1. Let oldDocument be node's node document
/// 2. If node's parent is non-null, then remove node
/// 3. If document is not oldDocument:
///    a. For each shadow-including inclusive descendant:
///       - Set its node document to document
///       - If element, update attribute node documents
///    b. For each shadow-including inclusive descendant that is custom:
///       - Enqueue adoptedCallback reaction (future)
///    c. Run adopting steps for each descendant (future)
pub fn adopt(
    node: anytype,
    document: anytype,
) DOMException!void {
    try adoptHeld(node, document);
    refcount.endRemovalHold(@ptrCast(node));
}

/// `adopt`, leaving the hold of its step 2's removal on `node` for the
/// insertion that adopts it to end at its link (refcount.linkChild): the
/// adopting steps run in between (an img's update of the image data takes
/// the node on), and the moved tree must not count zero there.
fn adoptHeld(
    node: anytype,
    document_any: anytype,
) DOMException!void {
    // The document, as its own NodeBase: what NodeBase.getNodeDocument and
    // documentBase answer. A caller that names it as `*interfaces.Document`
    // names the same address.
    const document: *NodeBase = @ptrCast(@alignCast(document_any));
    // Step 2: If node's parent is non-null, then remove node
    if (node.parent_node != null) {
        try removeHeld(node, false);
        // A handler of a frame in it that heard it go has given it another place: it stays there, in that place's document (askAgain).
        if (node.parent_node != null) return;
    }
    errdefer refcount.endRemovalHold(@ptrCast(node));

    // Step 1: Let oldDocument be node's node document (its own NodeBase;
    // null for none, and for one freed under the node - NodeBase.documentBase)
    const oldDocument: ?*NodeBase = node.documentBase();

    // Step 3: If document is not oldDocument
    if (@as(?*NodeBase, document) != oldDocument) try adoptTree(@ptrCast(node), oldDocument, document);

    if (refcount.treeChecksOn()) refcount.checkAround(@ptrCast(node));
}

/// "Adopt" step 3 for `root`, which is in no tree but its own, and its shadow-including descendants: `document` is their
/// node document from now on, and it is not the one they had, `old_document` (null: none that is alive).
///
/// Nearly every node takes along nothing but itself (`adoptsPlainly`): the word that names its document, an element's
/// registry, which is its document's or its parent's, and its place in the two documents' books, which are given once for
/// all of them. That is what a page that clones a template into itself adopts, on every use of it. The others go through
/// every step. One loop over the links, that takes no memory: the steps that wait for every node to name its new document
/// are run by walks of their own, over a tree with a node that has such a step - none of them changes the tree.
///
/// Blink moves a tree the same way (TreeScopeAdopter::MoveTreeToNewScope and MoveNodeToNewDocument), WebKit in
/// TreeScopeAdopter::moveTreeToNewScopeSlowCase / moveNodeToNewDocument, Gecko in nsINode::Adopt, node by node.
fn adoptTree(root: *NodeBase, old_document: ?*NodeBase, document: *NodeBase) DOMException!void {
    return adoptTreeWith(root, old_document, document, false);
}

/// `adoptTree`; `within_contents`: for a tree of `adoptContents`, which adopts the contents of the templates in it itself.
fn adoptTreeWith(root: *NodeBase, old_document: ?*NodeBase, document: *NodeBase, within_contents: bool) DOMException!void {
    // What the old document has seen, the new one has from now on (once per adoption, not per
    // descendant): the moved nodes may have a headingoffset attribute, be a <use> element or
    // what one references, carry a registered or transient observer, a shadow root, a style
    // state or a kept form owner, and a range or iterator may point into them.
    carryDocumentBits(old_document, document);
    const instance = document.registeredInstance() orelse return;
    const old_instance = if (old_document) |old| old.registeredInstance() else null;
    const old_counts = if (old_document) |old| refcount.countsOfDocumentNode(old) else null;
    const new_counts = refcount.countsOfDocumentNode(document);
    // DOM: "a document's effective global custom element registry".
    const registry = custom_elements.effectiveGlobal(interfaces.Document.get_customElementRegistry(instance) catch null);

    // Step 3.1: For each shadow-including inclusive descendant, set its node document, registry and attributes.
    var plain: u32 = 0;
    var custom = false;
    var stepped = false;
    var walk = tree_helpers.ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        if (old_counts != null and new_counts != null and adoptsPlainly(node) and adoptPlainly(node, instance, registry)) {
            plain += 1;
            if (node == root) refcount.rootChangedDocument(root, old_counts, new_counts, old_document);
            continue;
        }
        adoptNode(node, instance);
        custom = custom or isCustom(node);
        stepped = true;
    }
    if (plain != 0) {
        refcount.nodesChangedDocument(root, plain, old_counts, new_counts);
        // The style side of the two version moves: the nodes are out of every tree, so neither document's cached
        // styles read them (GitHub #427).
        style_engine.nodeDocumentChanged(root, old_instance, instance);
    }

    // Blink's Document::DidMoveTreeToNewDocument: each of the old
    // document's live ranges re-checks which document it belongs to, so
    // a range whose boundary moved with the tree follows it.
    const old = old_instance orelse {
        if (stepped) try runAdoptingSteps(root, null, within_contents);
        return;
    };
    if (old_document.?.documentBits().live_ranges_seen) moveLiveRangesAfterAdoption(old);

    // Step 3.2: "For each inclusiveDescendant in node's shadow-including
    // inclusive descendants that is custom, enqueue a custom element
    // callback reaction with inclusiveDescendant, callback name
    // "adoptedCallback", and « oldDocument, document »." The arguments keep
    // both documents.
    if (custom) {
        var again = tree_helpers.ShadowIncludingWalk.init(root);
        while (again.next()) |node| enqueueCustomElementCallback(node, .adopted, .{ .adopted = .{ .old_document = old, .new_document = instance } });
    }
    if (stepped) try runAdoptingSteps(root, old, within_contents);
}

/// Step 3.4: "Run the adopting steps with inclusiveDescendant and oldDocument", once every node document has changed.
/// They schedule work, and none runs script. A template's contents are a separate hosted tree, so the walk does not reach
/// them: its step adopts them (`adoptContents`), and with them those of every template in them, which is `within_contents` then.
fn runAdoptingSteps(root: *NodeBase, old_document: ?*runtime.Instance, within_contents: bool) DOMException!void {
    var walk = tree_helpers.ShadowIncludingWalk.init(root);
    while (walk.next()) |node| {
        if (node.node_type != ELEMENT_NODE or adoptsPlainly(node)) continue;
        const instance = node.registeredInstance() orelse continue;
        if (!within_contents and isTemplate(instance)) try adoptContents(node);
        if (node_steps.ofInstance(instance)) |steps| if (steps.adopting) |run| run(instance, old_document);
        @import("adopting_steps.zig").run(instance, old_document);
    }
}

/// HTML 4.12.3, "the adopting steps for template elements given node and oldDocument": "1. Let document be node's node
/// document's appropriate template contents owner document. 2. Adopt node's template contents (a DocumentFragment object) into
/// document." The second step runs these again for a template in those contents, and that document is the owner of its
/// contents too: so all of them are adopted here, the outer ones first, and templates in one another nest no calls (GitHub
/// #836). A fragment that is a template's has no parent to be removed from.
fn adoptContents(template: *NodeBase) DOMException!void {
    // Contents that nobody asked for are made in the document that is the right one by then.
    const contents = tree_helpers.templateContentsOf(template) orelse return;
    const of_template = template.documentInstance() orelse return error.NotSupportedError;
    const owner = template_contents.ownerDocument(of_template) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.NotSupportedError;
    const document = instance_bridge.getNodeBase(owner) orelse return error.NotSupportedError;
    // As a document's own templates have it, and one that goes from a template's contents into the page.
    if (contents.documentBase() == document) return;
    var walk = tree_helpers.HostIncludingWalk.init(contents);
    while (walk.next()) |node| {
        if (node.node_type != DOCUMENT_FRAGMENT_NODE or retarget.isShadowRoot(node)) continue;
        // The walk goes into them after this, which changes no tree.
        const old_document = node.documentBase();
        if (old_document != document) try adoptTreeWith(node, old_document, document, true);
    }
}

inline fn isTemplate(instance: *const runtime.Instance) bool {
    return instance.vtable == &interfaces.HTMLTemplateElement.vtable;
}

/// Whether `node` has nothing for "adopt" step 3 but the word that names its document, its registry and its place in the
/// books: character data; an element that is not custom, has no shadow root, no Attr node and no registry of its own (all
/// of them its rare data's), no style state, whose background is its document's, and no adopting steps of its kind.
inline fn adoptsPlainly(node: *const NodeBase) bool {
    switch (node.node_type) {
        TEXT_NODE, COMMENT_NODE => return true,
        ELEMENT_NODE => {},
        else => return false,
    }
    if (node.rare.block() != null or node.is_shadow_host or node.child_facts.styled or isCustom(node) or node.element.registry_place == .rare) return false;
    const instance = node.registeredInstance() orelse return false;
    if (isTemplate(instance)) return false;
    return if (node_steps.ofInstance(instance)) |steps| steps.adopting == null else true;
}

/// Step 3.1 for `node`, for which `adoptsPlainly` is true, but for the books, which are its tree's (`adoptTree`). False,
/// and nothing changed, for one whose registry is a parent's that keeps its own.
inline fn adoptPlainly(node: *NodeBase, document: *runtime.Instance, registry: ?*runtime.Instance) bool {
    var place = node.element.registry_place;
    if (node.node_type == ELEMENT_NODE and (place == .none or registry == null)) {
        // It has none in its new document: its parent's (`adoptNode`), or the document's for the tree's root.
        place = if (node.parent_node) |parent| switch (parent.node_type) {
            ELEMENT_NODE => parent.element.registry_place,
            DOCUMENT_FRAGMENT_NODE => if (parent.rc_flags.hosted) .rare else placeOf(registry),
            else => placeOf(registry),
        } else placeOf(registry);
        if (place == .rare) return false;
    }
    if (refcount_audit.on()) refcount_audit.checkRead(node, .node_document, @returnAddress());
    node.setDocumentInstance(document, true);
    if (node.node_type != ELEMENT_NODE) return true;
    if (builtin.mode == .debug) {
        const expected = custom_elements.effectiveGlobal(registryToAdopt(node, document));
        node.element.registry_place = place;
        invariant.assert((interfaces.Element.get_customElementRegistry(node.instance()) catch null) == expected, @src());
    }
    node.element.registry_place = place;
    return true;
}

/// Where an element keeps `registry`, its document's effective global one (custom_elements.RegistryPlace.of).
inline fn placeOf(registry: ?*runtime.Instance) custom_elements.RegistryPlace {
    return if (registry == null) .none else .node_document;
}

/// The registry "adopt" steps 3.2-3.3 give `element`, whose registry is null or a global one and whose document is
/// `document` already, before its effective global one is taken: the document's, or, for an element that has none, its
/// parent's.
fn registryToAdopt(element: *NodeBase, document: *runtime.Instance) ?*runtime.Instance {
    const of_document = interfaces.Document.get_customElementRegistry(document) catch null;
    if ((interfaces.Element.get_customElementRegistry(element.instance()) catch null) != null) return of_document;
    const parent = element.parent_node orelse return of_document;
    const parent_instance = parent.registeredInstance() orelse return of_document;
    if (parent.node_type == ELEMENT_NODE) return interfaces.Element.get_customElementRegistry(parent_instance) catch null;
    if (parent_instance.stateAs(interfaces.ShadowRoot.State) != null) return interfaces.ShadowRoot.get_customElementRegistry(parent_instance) catch null;
    return of_document;
}

/// Step 3.1 for one node, every part of it: its node document, its registry and its Attr nodes.
fn adoptNode(node: *NodeBase, document: *runtime.Instance) void {
    const instance = node.registeredInstance() orelse return;
    // Step 3.1.1: Set node document to document: by the node_document hook (the Node impl's setter, which also moves
    // the node between the documents' counts and must see the OLD document still named: the word is one, since lane
    // nm1).
    node_document.set(instance, document) catch {};
    // DOM adopt 3.2–3.3: scoped associations survive; global
    // associations follow the new document's effective global.
    if (instance.stateAs(interfaces.ShadowRoot.State) != null) {
        const old_registry = interfaces.ShadowRoot.get_customElementRegistry(instance) catch null;
        const replace_registry = if (old_registry) |value| !custom_elements.isScoped(value) else !custom_elements.shadowKeepsRegistryNull(instance);
        if (replace_registry) custom_elements.setShadowRegistry(instance, custom_elements.effectiveGlobal(interfaces.Document.get_customElementRegistry(document) catch null)) catch {};
    }
    if (node.node_type != ELEMENT_NODE) return;
    const old_registry = interfaces.Element.get_customElementRegistry(instance) catch null;
    if (old_registry == null or !custom_elements.isScoped(old_registry.?)) {
        custom_elements.setElementRegistry(instance, custom_elements.effectiveGlobal(registryToAdopt(node, document))) catch {};
    } else custom_elements.associateDocument(old_registry.?, document) catch {};
    // Step 3.1.2: its attributes' node documents. A platform element keeps its attributes in its own
    // state and makes an Attr node only when script asks for
    // one: each it made follows it (its document edge with
    // it, so the old document is let go), and an attribute
    // with none gets none - adopting a tree allocates nothing
    // for attributes script never touched.
    for (0..element_attributes.count(instance)) |index| {
        const attr = element_attributes.existingNodeAt(instance, index) orelse continue;
        node_document.set(attr, document) catch {};
    }
}

// "a callback registered twice runs once": tests/dom/wb1_moved_from_src_test.zig
// (it needs a real node, which this module's own test executable cannot make).

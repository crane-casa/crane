//! DOM 4.2.2.3-4.2.2.5: finding slots and slottables, assigning them, and
//! signaling a slot change - and the steps of insert, remove, move and the
//! attribute change steps that run them.
//!
//! Spec: https://dom.spec.whatwg.org/#finding-slots-and-slotables
//!
//! A shadow tree's slot assignment (DOM 4.8) is "named" or "manual", and the
//! two are kept in two ways (lane ins653, GitHub #653).
//!
//! "NAMED", which nearly every one is. Who has whom follows from names alone:
//! the first slot of a name in the tree has the host's children of that name,
//! in tree order, and every other slot has none ("find a slot", step 6). So
//! nothing is written down for a child, and a slot's list is made when
//! something reads it (`slot_helpers.slotState`), which for most lists is
//! never. What the standard does at once is signal, and a signal needs no list:
//! - a child that comes to the host, leaves it or takes another name changes
//!   the list of the first slot of its name, by itself alone;
//! - a slot that becomes the first of its name, or stops being it, changes its
//!   own, if the host has a child of that name.
//! The tree's first slots hang from its shadow root, by name
//! (slot_helpers.RootSlots): a child that comes or goes looks up one, and a
//! slot that does looks up its own name (`slotsCame`, `slotsWent`,
//! `slotRenamed`), so neither costs more in a tree with a thousand slots than
//! in one with two. A Debug build walks the tree after every change, and fails
//! if a slot is not what the walk says (`auditNamedTree`).
//! Blink and WebKit do the same: SlotAssignment and NamedSlotAssignment map a
//! name to its slot, signal from the child's or the slot's change
//! (Node::CheckSlotChange, SlotAssignment::DidAddSlot, DidRemoveSlotInternal;
//! NamedSlotAssignment::hostChildElementDidChange, addSlotElementByName) and
//! find the lists at the first read after (RecalcAssignment, assignSlots).
//! Gecko writes the list at once, one node of it (ShadowRoot::
//! MaybeSlotHostChild), as Crane did between lane ins653's D13 and this.
//!
//! "MANUAL": HTML's assign() names a slot's nodes and their order, and both
//! sides are written at once by the standard's steps.
//!
//! What it costs a tree with no shadow root, per insertion or removal: a test
//! of the parent's shadow host bit (NodeBase.is_shadow_host), a vtable
//! comparison (is the parent a slot) and a walk to the parent's root (whose
//! node type is a Document's, or no fragment that is a shadow root). A slot
//! outside a shadow tree has no assigned node and finds none.
//!
//! Every reference between nodes is a weak `slot_helpers.NodeRef`; see that
//! file for why none of them can be read once its target is gone.
//!
//! The KEEP note this file used to carry (duck-typed `*anyopaque` helpers)
//! went with the code it described: the algorithms work on NodeBase and
//! reach slot state through the slot_helpers hook.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");

const NodeBase = @import("node_base.zig").NodeBase;
const slot_helpers = @import("slot_helpers.zig");
const inspector_probes = @import("inspector_probes.zig");
const NodeRef = slot_helpers.NodeRef;
const tree_helpers = @import("tree_helpers.zig");
const instance_bridge = @import("instance_bridge.zig");
const boundary_points = @import("boundary_points.zig");
const child_index = @import("child_index.zig");
const mutation_observer_algorithms = @import("mutation_observer_algorithms.zig");
const style = @import("style/root.zig");
const Hook = @import("hook.zig").Hook;
const ValueId = @import("attribute_values.zig").ValueId;
const SlotState = slot_helpers.SlotState;
const SlotTree = slot_helpers.SlotTree;
const RootSlots = slot_helpers.RootSlots;

const ELEMENT_NODE = NodeBase.ELEMENT_NODE;
const TEXT_NODE = NodeBase.TEXT_NODE;
const DOCUMENT_FRAGMENT_NODE = NodeBase.DOCUMENT_FRAGMENT_NODE;

pub const Error = error{OutOfMemory};

// ============================================================================
// Tree helpers
// ============================================================================

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

fn nodeOf(instance: *runtime.Instance) ?*NodeBase {
    return instance_bridge.getNodeBase(instance);
}

/// DOM: a node's root - the topmost inclusive ancestor.
fn rootOf(node: *NodeBase) *NodeBase {
    var current = node;
    while (current.parent_node) |parent| current = parent;
    return current;
}

/// Whether `node` is a shadow root.
fn isShadowRoot(node: *NodeBase) bool {
    if (node.node_type != DOCUMENT_FRAGMENT_NODE) return false;
    const instance = instanceOf(node) orelse return false;
    return instance.vtable == &interfaces.ShadowRoot.vtable;
}

/// A shadow root's host, as a node; null when the host is gone (a host
/// freed before its shadow root, dom.shadow_hosts).
fn hostOf(shadow: *NodeBase) ?*NodeBase {
    return hostIn(slot_helpers.slotTree(shadow) orelse return null);
}

/// `hostOf` for a tree whose root was asked.
fn hostIn(tree: SlotTree) ?*NodeBase {
    return nodeOf(tree.host orelse return null);
}

fn isOpen(shadow: *NodeBase) bool {
    const instance = instanceOf(shadow) orelse return false;
    const mode = interfaces.ShadowRoot.get_mode(instance) catch return false;
    return mode == ._open_;
}

fn isManual(shadow: *NodeBase) bool {
    return (slot_helpers.slotTree(shadow) orelse return false).manual;
}

/// The next node after `node` in tree order, staying inside `root`'s
/// inclusive descendants (never crossing into a shadow tree).
fn nextInTree(node: *NodeBase, root: *NodeBase) ?*NodeBase {
    if (node.firstChild()) |child| return child;
    var current = node;
    while (current != root) {
        if (current.next_sibling) |sibling| return sibling;
        current = current.parent_node orelse return null;
    }
    return null;
}

/// Whether `node` has an inclusive descendant that is a slot.
pub fn hasInclusiveDescendantSlot(node: *NodeBase) bool {
    var current: ?*NodeBase = node;
    while (current) |n| : (current = nextInTree(n, node)) {
        if (slot_helpers.isSlot(n)) return true;
    }
    return false;
}

/// The tree of nodes, for dom.boundary_points.
const Tree = struct {
    pub const Node = *NodeBase;
    pub fn parent(node: Node) ?Node {
        return node.parent_node;
    }
    pub fn index(node: Node) u32 {
        return if (node.parent_node) |of| child_index.indexOf(of, node) else 0;
    }
};

/// The first slot in tree order among the descendants of `shadow`, whose slot
/// assignment is "named", whose name is `name`.
fn firstSlotNamed(shadow: *NodeBase, name: ValueId) ?*NodeBase {
    const tree = slot_helpers.slotTree(shadow) orelse return searchSlotNamed(shadow, name, null);
    return (firstIn(shadow, tree, name) orelse return null).slot;
}

/// `firstSlotNamed` for a tree whose root was asked, with the slot's state.
fn firstIn(shadow: *NodeBase, tree: SlotTree, name: ValueId) ?slot_helpers.Named {
    if (tree.slots.find(name)) |found| return found else |_| {}
    const slot = searchSlotNamed(shadow, name, null) orelse return null;
    return .{ .slot = slot, .state = slot_helpers.ownSlotState(slot) orelse return null };
}

/// The first slot of `shadow`'s tree whose name is `name`, by a walk;
/// `but_for` is not looked at.
fn searchSlotNamed(shadow: *NodeBase, name: ValueId, but_for: ?*NodeBase) ?*NodeBase {
    var current = nextInTree(shadow, shadow);
    while (current) |n| : (current = nextInTree(n, shadow)) {
        slot_helpers.looks.one();
        const state = slot_helpers.ownSlotState(n) orelse continue;
        if (state.name == name and n != but_for) return n;
    }
    return null;
}

/// Whether `host` has a child, a slottable, whose name is `name`.
fn hasChildNamed(host: *NodeBase, name: ValueId) bool {
    return nextChildNamed(host.firstChild(), name) != null;
}

/// `from` or the first sibling after it that is a slottable whose name is
/// `name`.
fn nextChildNamed(from: ?*NodeBase, name: ValueId) ?*NodeBase {
    var child = from;
    while (child) |c| : (child = c.next_sibling) {
        if (slot_helpers.nameOf(c) == name) return c;
    }
    return null;
}

// ============================================================================
// 4.2.2.3 Finding slots and slottables
// ============================================================================

/// DOM "find a slot" for `slottable`, with `open`.
///
/// Spec: https://dom.spec.whatwg.org/#find-a-slot
pub fn findSlot(slottable: *NodeBase, open: bool) ?*NodeBase {
    // Step 1: "If slottable's parent is null, then return null."
    const parent = slottable.parent_node orelse return null;
    // Step 2: "Let shadow be slottable's parent's shadow root."
    // Step 3: "If shadow is null, then return null."
    const shadow = tree_helpers.shadowRootForHost(parent) orelse return null;
    // Step 4: "If open is true and shadow's mode is not "open", then return
    // null."
    if (open and !isOpen(shadow)) return null;
    const name = slot_helpers.nameOf(slottable) orelse return null;
    // Step 5: "If shadow's slot assignment is "manual", then return the slot
    // in shadow's descendants whose manually assigned nodes contains
    // slottable, if any; otherwise null." A slottable is in the manually
    // assigned nodes of exactly the slot its manual slot assignment names
    // (HTML assign() keeps the two together), so that is the slot to test.
    if (isManual(shadow)) {
        const slot = (slot_helpers.stateOf(slottable) orelse return null).manualSlotAssignment() orelse return null;
        if (rootOf(slot) != shadow) return null;
        const state = slot_helpers.ownSlotState(slot) orelse return null;
        for (state.manually_assigned_nodes.items) |ref| {
            if (ref.is(slottable)) return slot;
        }
        return null;
    }
    // Step 6: "Return the first slot in tree order in shadow's descendants
    // whose name is slottable's name, if any; otherwise null."
    return firstSlotNamed(shadow, name);
}

/// What DOM "find slottables" finds for a slot, one at a time and in its order, so that a caller
/// that only compares or counts them makes no list (lane ins653 D26).
///
/// Spec: https://dom.spec.whatwg.org/#find-slotables
const Slottables = struct {
    host: *NodeBase = undefined,
    /// The slot's name.
    name: ValueId = .empty,
    /// A child of host by its own word that is none any more: the node that a move takes away, whose
    /// parent stays the old one until it has the new one (mutation.zig `move`, step 13).
    gone: ?*NodeBase = null,
    from: union(enum) {
        none,
        /// Step 5: the manually assigned nodes still to look at.
        manual: []const NodeRef,
        /// Step 6: the next child of host to look at.
        named: ?*NodeBase,
    } = .none,

    /// Steps 2 to 4, and which of 5 and 6 it is.
    fn of(slot: *NodeBase, state: *const slot_helpers.SlotState) Slottables {
        // Step 2: "Let root be slot's root."
        return in(rootOf(slot), slot, state);
    }

    /// `of` for a slot whose root the caller knows.
    fn in(root: *NodeBase, slot: *NodeBase, state: *const slot_helpers.SlotState) Slottables {
        // Step 3: "If root is not a shadow root, then return result."
        if (!isShadowRoot(root)) return .{};
        // Step 4: "Let host be root's host."
        const host = hostOf(root) orelse return .{};
        if (isManual(root)) return .{ .host = host, .from = .{ .manual = state.manually_assigned_nodes.items } };
        // Step 6's test of the slot itself (`next`).
        if (firstSlotNamed(root, state.name) != slot) return .{};
        return .{ .host = host, .name = state.name, .from = .{ .named = host.firstChild() } };
    }

    fn next(self: *Slottables) ?NodeRef {
        switch (self.from) {
            .none => return null,
            // Step 5: "If root's slot assignment is "manual"": "for each slottable
            // slottable of slot's manually assigned nodes, if slottable's parent is
            // host, append slottable to result."
            .manual => |*rest| {
                while (rest.len != 0) {
                    const ref = rest.*[0];
                    rest.* = rest.*[1..];
                    const node = ref.get() orelse continue;
                    if (node.parent_node == self.host and node != self.gone) return ref;
                }
                return null;
            },
            // Step 6: "Otherwise, for each slottable child slottable of host, in tree
            // order": "let foundSlot be the result of finding a slot given
            // slottable" and "if foundSlot is slot, then append slottable to result".
            //
            // For a child of host, finding a slot (open false, named assignment)
            // returns the first slot in root named as the child is - so it returns
            // slot exactly when slot is the first slot with its own name and the
            // child's name is that name. Testing slot once, then each child's name,
            // is the same result without a tree walk per child.
            .named => |*upcoming| {
                while (nextChildNamed(upcoming.*, self.name)) |child| {
                    upcoming.* = child.next_sibling;
                    return NodeRef.to(child) orelse continue;
                }
                return null;
            },
        }
    }
};

/// DOM "find slottables" for `slot`, appended to `result`.
///
/// Spec: https://dom.spec.whatwg.org/#find-slotables
pub fn findSlottables(allocator: Allocator, slot: *NodeBase, result: *std.ArrayListUnmanaged(NodeRef)) Error!void {
    // Step 1: "Let result be « »." (The caller's list.)
    const state = slot_helpers.ownSlotState(slot) orelse return;
    var found: Slottables = .of(slot, state);
    while (found.next()) |ref| try result.append(allocator, ref);
    // Step 7: "Return result."
}

/// DOM "find flattened slottables" for `slot`, appended to `result`.
///
/// Spec: https://dom.spec.whatwg.org/#find-flattened-slotables
pub fn findFlattenedSlottables(allocator: Allocator, slot: *NodeBase, result: *std.ArrayListUnmanaged(NodeRef)) Error!void {
    // Step 1: "Let result be « »." (The caller's list.)
    // Step 2: "If slot's root is not a shadow root, then return result."
    const root = rootOf(slot);
    if (!isShadowRoot(root)) return;
    // The slottables still to look at, the next one last: one loop, with no
    // frame for a slot in a slot, of which a page's script makes as many as it
    // likes (GitHub #796).
    var pending: std.ArrayListUnmanaged(Pending) = .empty;
    defer pending.deinit(allocator);
    try pushSlottables(allocator, root, slot, &pending);
    // Step 5: "For each node of slottables":
    while (pending.pop()) |next| {
        const node = next.ref.get() orelse continue;
        // Step 5.1: "If node is a slot whose root is a shadow root": append
        // each slottable of "the result of finding flattened slottables
        // given node", in order, to result.
        if (slot_helpers.isSlot(node)) {
            const own_root = next.root orelse rootOf(node);
            if (isShadowRoot(own_root)) {
                try pushSlottables(allocator, own_root, node, &pending);
                continue;
            }
        }
        // Step 5.2: "Otherwise, append node to result."
        try result.append(allocator, next.ref);
    }
    // Step 6: "Return result."
}

/// A slottable `findFlattenedSlottables` has still to look at.
const Pending = struct {
    ref: NodeRef,
    /// Its root where it is known: a slot's own child is in the slot's tree,
    /// and finding it from the child costs a step for every ancestor.
    root: ?*NodeBase,
};

/// Steps 3 and 4 for `slot`, a slot in the tree of `root`: its slottables onto
/// `pending`, the first of them last.
fn pushSlottables(allocator: Allocator, root: *NodeBase, slot: *NodeBase, pending: *std.ArrayListUnmanaged(Pending)) Error!void {
    const before = pending.items.len;
    // Step 3: "Let slottables be the result of finding slottables given
    // slot."
    if (slot_helpers.slotState(slot)) |state| {
        var found: Slottables = .in(root, slot, state);
        while (found.next()) |ref| try pending.append(allocator, .{ .ref = ref, .root = null });
    }
    // Step 4: "If slottables is the empty list, then append each slottable
    // child of slot, in tree order, to slottables."
    if (pending.items.len == before) {
        var child = slot.firstChild();
        while (child) |c| : (child = c.next_sibling) {
            if (!slot_helpers.isSlottable(c)) continue;
            const ref = NodeRef.to(c) orelse continue;
            try pending.append(allocator, .{ .ref = ref, .root = root });
        }
    }
    std.mem.reverse(Pending, pending.items[before..]);
}

// ============================================================================
// 4.2.2.4 Assigning slottables and slots
// ============================================================================

/// The assigned slot of `node`, null when it is not assigned: what the flat
/// tree and the event path ask, a closed shadow root's included.
pub fn assignedSlot(node: *NodeBase) ?*NodeBase {
    // A node is assigned only while it is a child of its slot's shadow host.
    const host = node.parent_node orelse return null;
    if (!host.is_shadow_host) return null;
    const shadow = tree_helpers.shadowRootForHost(host) orelse return null;
    const tree = slot_helpers.slotTree(shadow) orelse return null;
    if (tree.manual) return (slot_helpers.stateOf(node) orelse return null).assignedSlot();
    return (firstIn(shadow, tree, slot_helpers.nameOf(node) orelse return null) orelse return null).slot;
}

/// The assigned nodes of `slot`, which `state` says are stale: what "find
/// slottables" finds now, for the read that asks (`slot_helpers.slotState`).
/// Out of memory the read sees those there was room for, and the next one
/// looks again.
pub fn assignNow(slot: *NodeBase, state: *slot_helpers.SlotState) void {
    state.assigned_nodes.clearRetainingCapacity();
    var found: Slottables = .of(slot, state);
    while (found.next()) |ref| state.assigned_nodes.append(state.satellite, ref) catch return;
    state.stale = false;
}

/// "If ... parent is a slot whose assigned nodes is the empty list, then run
/// signal a slot change for parent", for the slot `parent` of `tree`: asked with
/// no list made.
fn signalIfEmpty(parent: *NodeBase, tree: SlotTree) void {
    const state = slot_helpers.ownSlotState(parent) orelse return;
    const has_one = if (!state.stale)
        state.hasAssignedNodes()
    else
        state.first and if (hostIn(tree)) |host| hasChildNamed(host, state.name) else false;
    if (!has_one) signalSlotChange(parent, state);
}

fn identical(a: []const NodeRef, b: []const NodeRef) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!x.eql(y)) return false;
    }
    return true;
}

/// DOM "assign slottables" for `slot`, of a tree whose slot assignment is
/// "manual" (a "named" one's: `slotsCame`, `slotsWent` and `slotRenamed`).
/// Out of memory changes nothing. `gone`: a node that is just removed from its
/// parent (`Slottables.gone`).
///
/// Spec: https://dom.spec.whatwg.org/#assign-slotables
fn assignSlottables(allocator: Allocator, slot: *NodeBase, gone: ?*NodeBase) Error!void {
    const state = slot_helpers.ownSlotState(slot) orelse return;
    // Step 1: "Let slottables be the result of finding slottables for slot."
    // Step 2: "If slottables and slot's assigned nodes are not identical, then
    // run signal a slot change for slot." The slottables are compared as they
    // are found, and counted: identical lists leave steps 3 and 4 nothing to
    // change - each of those slottables already names slot - so most slots of
    // a tree need no list of them (lane ins653 D26). They are kept in the free
    // room of the slot's own list, as far as it goes: the one that is written
    // when they differ.
    var found: Slottables = .of(slot, state);
    found.gone = gone;
    var again = found;
    const held = state.assigned_nodes.items.len;
    const room = state.assigned_nodes.unusedCapacitySlice();
    var count: usize = 0;
    var same = true;
    while (found.next()) |ref| : (count += 1) {
        same = same and count < held and state.assigned_nodes.items[count].eql(ref);
        if (count < room.len) room[count] = ref;
    }
    if (same and count == held) return;
    const slot_ref = NodeRef.to(slot) orelse return;
    // Step 4 writes each slottable's state, which a node keeps in its rare
    // data (dom.slot_helpers' writers' path, lane perf3 E1), and step 3 the
    // slot's list: both made here, before anything changes, so that running
    // out of memory changes nothing. Slottables the room did not hold are
    // found again: in the room of the grown list where the slot had none, and
    // in a list of their own otherwise - until step 3 both are read.
    var own_list: []NodeRef = &.{};
    defer allocator.free(own_list);
    const slottables: []NodeRef = if (count <= room.len) room[0..count] else grown: {
        try state.assigned_nodes.ensureTotalCapacity(state.satellite, count);
        if (state.assigned_nodes.capacity - held < count) own_list = try allocator.alloc(NodeRef, count);
        const all = if (own_list.len != 0) own_list else state.assigned_nodes.unusedCapacitySlice()[0..count];
        // Nothing between the two passes changed a tree or a name.
        for (all) |*to| to.* = again.next().?;
        break :grown all;
    };
    for (slottables) |ref| if (ref.get()) |node| {
        _ = try slot_helpers.ensureSlottable(node);
    };
    signalSlotChange(slot, state);
    // The styles the change reaches: the nodes whose slot changes, from the
    // assigned nodes to the slottables (style.slotAssignmentChanged).
    style.slotAssignmentChanged(slot, state.assigned_nodes.items, slottables);

    // A slottable slot no longer finds stops being assigned to it. The
    // standard never resets an assigned slot - a removed node, or one whose
    // slot left its tree, keeps naming it, and "get the parent" would still
    // route its events through that slot - while every engine clears it:
    // Blink's RecalcAssignment clears the flat tree data of each host child
    // it does not slot (ClearFlatTreeNodeData), Gecko's
    // HTMLSlotElement::RemoveAssignedNode and WebKit's assignSlots reset it.
    // Clear the old ones that still name slot; step 4 sets the new ones, so a
    // slottable in both lists ends up assigned to slot again.
    for (state.assigned_nodes.items) |ref| {
        const node = ref.get() orelse continue;
        // A node that names a slot has a state of its own.
        const own = slot_helpers.stateOf(node) orelse continue;
        const assigned = own.assigned_slot orelse continue;
        if (assigned.eql(slot_ref)) own.assigned_slot = null;
    }

    // Step 3: "Set slot's assigned nodes to slottables."
    state.assigned_nodes.items.len = count;
    // Its own free room or another list: never before where it is written.
    std.mem.copyForwards(NodeRef, state.assigned_nodes.items, slottables);

    // Step 4: "For each slottable of slottables: set slottable's assigned
    // slot to slot."
    for (state.assigned_nodes.items) |ref| {
        const node = ref.get() orelse continue;
        // Made above, before anything changed.
        const own = slot_helpers.stateOf(node) orelse continue;
        own.assigned_slot = slot_ref;
    }

    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): the slot's distribution changed (Blink's
    // DidPerformSlotDistribution, sent at the next rendering update).
    if (inspector_probes.active()) inspector_probes.slotAssignmentChanged(slot);
}

// ----------------------------------------------------------------------------
// "Assign slottables" in a "named" tree: what changed is signaled, and no list
// is written
// ----------------------------------------------------------------------------

/// The assigned nodes of `slot` changed: "assign slottables" steps 2 and 3, the
/// signal and the list, which the next read finds again. The caller has told
/// the styles.
fn nodesChanged(slot: *NodeBase, state: *slot_helpers.SlotState) void {
    signalSlotChange(slot, state);
    state.stale = true;
    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): the slot's distribution changed (Blink's
    // DidPerformSlotDistribution, sent at the next rendering update).
    if (inspector_probes.active()) inspector_probes.slotAssignmentChanged(slot);
}

/// `node`, whose name is `name`, is one more or one fewer child of the host of
/// `shadow`, whose `tree` is "named", with that name: the first slot of the
/// name, if there is one, has it, or had it. `styled` as `styledDocumentOf`
/// says it of them.
fn childChanged(shadow: *NodeBase, tree: SlotTree, node: *NodeBase, name: ValueId, change: Change, styled: ?*NodeBase) void {
    const first = firstIn(shadow, tree, name) orelse return;
    // In a tree out of the document nothing has a style (tellStylesOfChildren).
    if (styled) |document| if (first.slot.is_connected and node.registeredInstance() != null) {
        if (styles_by_list.wanted()) {
            tellStylesByList(first.slot, &.{NodeRef.to(node).?}, change);
        } else if (style.SlotChange.begin(first.slot, document)) |begun| {
            var told = begun;
            told.moved(node);
            told.end();
        }
    };
    nodesChanged(first.slot, first.state);
}

const Change = enum { came, went };

/// Every child of `host` whose name is that of `slot` came to it, or went from it. `styled` as `styledDocumentOf` says it of
/// them.
fn allChanged(slot: *NodeBase, state: *SlotState, host: *NodeBase, change: Change, styled: ?*NodeBase) void {
    if (styled) |document| tellStylesOfChildren(document, slot, host, state.name, change);
    nodesChanged(slot, state);
}

/// The slots of a "named" tree whose nodes another slot's change gave them or
/// took from them. "Assign slottables for a tree" signals in tree order, and
/// each of these comes after the slot that changed: they are told when that one
/// is. Nearly always there is none or one; the tree is walked for the order of
/// more.
const Others = struct {
    one: ?*NodeBase = null,
    count: usize = 0,

    fn add(self: *Others, slot: *NodeBase) void {
        const state = slot_helpers.ownSlotState(slot) orelse return;
        state.owed = true;
        self.one = slot;
        self.count += 1;
    }

    fn tell(self: *const Others, shadow: *NodeBase, host: *NodeBase, styled: ?*NodeBase) void {
        const one = self.one orelse return;
        if (self.count == 1) return tellIfOwed(one, host, styled);
        var current = nextInTree(shadow, shadow);
        while (current) |node| : (current = nextInTree(node, shadow)) tellIfOwed(node, host, styled);
    }

    fn tellIfOwed(slot: *NodeBase, host: *NodeBase, styled: ?*NodeBase) void {
        const state = slot_helpers.ownSlotState(slot) orelse return;
        if (state.owed) tellOwed(slot, state, host, styled);
    }

    fn tellOwed(slot: *NodeBase, state: *SlotState, host: *NodeBase, styled: ?*NodeBase) void {
        state.owed = false;
        allChanged(slot, state, host, if (state.first) .came else .went, styled);
    }
};

/// `slot` has the name its `state` says in its tree from here on: it is the
/// first of the name, or one more slot that has it. Returns the slot that was
/// the first before, if it is not any more.
fn takeName(slots: *RootSlots, slot: *NodeBase, state: *SlotState) error{Unknown}!?*NodeBase {
    const ref = NodeRef.to(slot) orelse return null;
    const first = try slots.find(state.name) orelse {
        state.named = 1;
        try slots.link(ref, state);
        return null;
    };
    first.state.named += 1;
    if (!boundary_points.isFollowing(Tree, first.slot, slot)) return null;
    try slots.unlink(first.slot, first.state);
    state.named = first.state.named;
    first.state.named = 0;
    try slots.link(ref, state);
    return first.slot;
}

/// `slot`, the first of its name in the tree of `shadow`, is not any more, and
/// `left` slots there still have the name. Returns the first of those, which is
/// the first of the name now.
fn giveUpName(shadow: *NodeBase, slots: *RootSlots, slot: *NodeBase, state: *SlotState, left: u32) error{Unknown}!?*NodeBase {
    try slots.unlink(slot, state);
    state.named = 0;
    if (left == 0) return null;
    const next = searchSlotNamed(shadow, state.name, slot) orelse return error.Unknown;
    const next_state = slot_helpers.ownSlotState(next) orelse return error.Unknown;
    next_state.named = left;
    try slots.link(NodeRef.to(next) orelse return error.Unknown, next_state);
    return next;
}

/// A slot of the tree that is not the first of the name `name` has it no more.
fn oneFewerNamed(slots: *RootSlots, name: ValueId) error{Unknown}!void {
    const first = try slots.find(name) orelse return error.Unknown;
    first.state.named -= 1;
}

/// DOM insert step 7.6, "assign slottables for a tree" with the root of `node`,
/// just inserted into the tree of `shadow`, whose slot assignment is "named",
/// for the slots among its inclusive descendants: each that is the first of its
/// name now has the host's children of that name, and the one that was has none.
/// `styled` as `styledDocumentOf` says it of them.
fn slotsCame(shadow: *NodeBase, tree: SlotTree, node: *NodeBase, styled: ?*NodeBase) void {
    arrive(shadow, tree, node, styled) catch startOver(shadow, tree, null);
    if (audits) auditNamedTree(shadow);
}

fn arrive(shadow: *NodeBase, tree: SlotTree, node: *NodeBase, styled: ?*NodeBase) error{Unknown}!void {
    const host = hostIn(tree);
    var others: Others = .{};
    var current: ?*NodeBase = node;
    while (current) |at| : (current = nextInTree(at, node)) {
        const state = slot_helpers.ownSlotState(at) orelse continue;
        const displaced = try takeName(tree.slots, at, state);
        const parent = host orelse continue;
        if (!state.first or !hasChildNamed(parent, state.name)) continue;
        allChanged(at, state, parent, .came, styled);
        if (displaced) |other| others.add(other);
    }
    if (host) |parent| others.tell(shadow, parent, styled);
}

/// DOM remove step 10, "assign slottables for a tree" with the root of the tree
/// of `shadow`, whose slot assignment is "named", and then with `node`, just
/// removed from it, for the slots among node's inclusive descendants: none has
/// an assigned node any more, and the next slot of the name of each that was
/// the first has them. `styled` as `styledDocumentOf` says it of them.
fn slotsWent(shadow: *NodeBase, tree: SlotTree, node: *NodeBase, styled: ?*NodeBase) void {
    depart(shadow, tree, node, styled) catch startOver(shadow, tree, node);
    if (audits) auditNamedTree(shadow);
}

fn depart(shadow: *NodeBase, tree: SlotTree, node: *NodeBase, styled: ?*NodeBase) error{Unknown}!void {
    const slots = tree.slots;
    const host = hostIn(tree);
    // Who is left of each name, before any of them has a new first.
    var current: ?*NodeBase = node;
    while (current) |at| : (current = nextInTree(at, node)) {
        const state = slot_helpers.ownSlotState(at) orelse continue;
        // The first of the name counts itself.
        if (state.first) state.named -= 1 else try oneFewerNamed(slots, state.name);
    }
    // Step 10.1.
    var others: Others = .{};
    current = node;
    while (current) |at| : (current = nextInTree(at, node)) {
        const state = slot_helpers.ownSlotState(at) orelse continue;
        if (!state.first) continue;
        state.owed = if (host) |parent| hasChildNamed(parent, state.name) else false;
        if (try giveUpName(shadow, slots, at, state, state.named)) |next| if (state.owed) others.add(next);
    }
    if (host) |parent| others.tell(shadow, parent, styled);
    // Step 10.2.
    current = node;
    while (current) |at| : (current = nextInTree(at, node)) {
        const state = slot_helpers.ownSlotState(at) orelse continue;
        if (state.owed) if (host) |parent| Others.tellOwed(at, state, parent, styled);
        // Its list is empty now: the next tree it is in may keep one the other way.
        state.assigned_nodes.clearRetainingCapacity();
        state.stale = false;
    }
}

/// The attribute change steps of a slot's name, step 1.6, "assign slottables
/// for a tree" with the root of `slot`, which is `shadow`, whose slot assignment
/// is "named": `slot` is named `name` now, and `state` still says what it was.
fn slotRenamed(shadow: *NodeBase, slot: *NodeBase, state: *SlotState, name: ValueId) void {
    const tree = slot_helpers.slotTree(shadow) orelse {
        state.name = name;
        return;
    };
    rename(shadow, tree, slot, state, name) catch {
        state.name = name;
        startOver(shadow, tree, null);
    };
    if (audits) auditNamedTree(shadow);
}

fn rename(shadow: *NodeBase, tree: SlotTree, slot: *NodeBase, state: *SlotState, name: ValueId) error{Unknown}!void {
    const slots = tree.slots;
    const host = hostIn(tree);
    const old_name = state.name;
    const had = state.first and if (host) |parent| hasChildNamed(parent, old_name) else false;
    var others: Others = .{};
    if (!state.first) {
        try oneFewerNamed(slots, old_name);
    } else if (try giveUpName(shadow, slots, slot, state, state.named - 1)) |next| {
        if (had) others.add(next);
    }
    state.name = name;
    const displaced = try takeName(slots, slot, state);
    const has = state.first and if (host) |parent| hasChildNamed(parent, name) else false;
    if (has) if (displaced) |other| others.add(other);
    if (!had and !has) return;
    const styled = styledDocumentOf(slot);
    if (styled) |document| {
        if (had) tellStylesOfChildren(document, slot, host.?, old_name, .went);
        if (has) tellStylesOfChildren(document, slot, host.?, name, .came);
    }
    nodesChanged(slot, state);
    others.tell(shadow, host.?, styled);
}

/// The index named a slot that was freed and had not left its tree, which no
/// step of the DOM does to a tree that lives; or there was no memory for an
/// index. The first slots are found again by
/// a walk, and each is told as if its nodes had changed; those of `gone`, which
/// left the tree, have none.
fn startOver(shadow: *NodeBase, tree: SlotTree, gone: ?*NodeBase) void {
    const slots = tree.slots;
    if (audits and !slots.isUnmade()) invariant.fail(@src(), "a slot kept with a shadow root as the first of its name was freed in its tree");
    slots.clear();
    const styled = styledDocumentOf(shadow);
    const parts = [_]?*NodeBase{ gone, shadow };
    for (parts) |part| {
        const top = part orelse continue;
        var current: ?*NodeBase = top;
        while (current) |at| : (current = nextInTree(at, top)) {
            const state = slot_helpers.ownSlotState(at) orelse continue;
            state.next_first = null;
            state.named = 0;
            state.first = false;
            state.owed = false;
            state.stale = true;
            if (top == shadow) _ = takeName(slots, at, state) catch walked: {
                // Still no index: whoever asks for a slot walks the tree, and so does this. How many have the name is asked of
                // an index alone.
                state.first = searchSlotNamed(shadow, state.name, null) == at;
                state.named = @intFromBool(state.first);
                break :walked null;
            };
            const host = hostIn(tree) orelse continue;
            if (hasChildNamed(host, state.name)) allChanged(at, state, host, if (state.first) .came else .went, styled);
        }
    }
}

/// The document of `node`, where something was made of it that a change of a
/// slot's assigned nodes can make stale; null where nothing was, or for a node
/// of none.
fn styledDocumentOf(node: *NodeBase) ?*NodeBase {
    const document = node.getNodeDocument() orelse return null;
    return if (stylesHearIn(document)) document else null;
}

/// Whether something was made of `document` that a change of the assigned nodes
/// of a slot of its can make stale: a style, a style resource, a layout.
pub fn stylesHearIn(document: *NodeBase) bool {
    const seen = document.documentBits();
    if (seen.styles_read or seen.style_resources_seen) return true;
    return @import("refcount.zig").layoutWatched(document.registeredInstance() orelse return true);
}

/// The styles that a change of the assigned nodes of `slot` reaches: every
/// child of `host` named `name` came to it or went from it. `document`: what
/// `styledDocumentOf` answers for them. None where the host
/// is in no document: a node that is out of one resolves no style, and the
/// insertion that brings it into one marks what it brings
/// (style/invalidation.zig markInserted). So a page builds a component, whose
/// host comes to the document last, with no word to the styles.
fn tellStylesOfChildren(document: *NodeBase, slot: *NodeBase, host: *NodeBase, name: ValueId, change: Change) void {
    if (!host.is_connected) return;
    if (styles_by_list.wanted()) return listStylesOfChildren(slot, host, name, change);
    var told = style.SlotChange.begin(slot, document) orelse return;
    var child = nextChildNamed(host.firstChild(), name);
    while (child) |node| : (child = nextChildNamed(node.next_sibling, name)) told.moved(node);
    told.end();
}

/// A test's wish that the styles hear of a slot's change by lists of its nodes, as they do from assign() (`assignSlottables`):
/// what is invalidated has to be the same. It exists in test builds only.
pub const styles_by_list = if (builtin.is_test) struct {
    // process-wide: a test build's switch, false but while that test's override lives (hook.zig restores it); no other build has it
    var switched: Hook(bool) = .init(false);

    pub fn overrideForTest() @TypeOf(switched).Override {
        return switched.overrideForTest(true);
    }

    inline fn wanted() bool {
        return switched.get();
    }
} else struct {
    inline fn wanted() bool {
        return false;
    }
};

/// `tellStylesOfChildren` by lists, for that test.
fn listStylesOfChildren(slot: *NodeBase, host: *NodeBase, name: ValueId, change: Change) void {
    var refs: [16]NodeRef = undefined;
    var from = host.firstChild();
    while (true) {
        var count: usize = 0;
        while (count < refs.len) {
            const child = nextChildNamed(from, name) orelse break;
            from = child.next_sibling;
            refs[count] = NodeRef.to(child) orelse continue;
            count += 1;
        }
        tellStylesByList(slot, refs[0..count], change);
        if (count < refs.len) return;
    }
}

fn tellStylesByList(slot: *NodeBase, nodes: []const NodeRef, change: Change) void {
    const none: []const NodeRef = &.{};
    style.slotAssignmentChanged(slot, if (change == .went) nodes else none, if (change == .came) nodes else none);
}

/// Whether this build holds a "named" tree to the standard after every change:
/// Debug, the unit tests and the bug-finding runner.
const audits = builtin.mode == .debug;

/// Debug: the first slots of `shadow`'s tree are the ones a walk finds, with as
/// many slots of each name, and a list that no change made stale is the one
/// "find slottables" finds. Not of a tree with more than a few dozen names,
/// where a walk a slot after every change would take the test's time.
fn auditNamedTree(shadow: *NodeBase) void {
    if (!audits) return;
    const slots = (slot_helpers.slotTree(shadow) orelse return).slots;
    if (slots.isUnmade() or slots.count() > 48) return;
    var firsts: usize = 0;
    var current = nextInTree(shadow, shadow);
    while (current) |node| : (current = nextInTree(node, shadow)) {
        const state = slot_helpers.ownSlotState(node) orelse continue;
        const first = auditedFirst(shadow, state.name);
        if (state.first != (first.slot == node)) invariant.fail(@src(), "whether a slot is the first of its name in its shadow tree is not what the tree says");
        if (state.owed) invariant.fail(@src(), "a slot that another slot's change gave its nodes, or took them from, was not told");
        if (state.first) {
            firsts += 1;
            if (state.named != first.count) invariant.fail(@src(), "how many slots of a shadow tree have a name is not what the tree says");
            const found = slots.find(state.name) catch null;
            if (found == null or found.?.slot != node or found.?.state != state) invariant.fail(@src(), "a slot that is the first of its name is not found by it among those kept with its shadow root");
        } else if (state.next_first != null or state.named != 0) invariant.fail(@src(), "a slot that is not the first of its name is linked among those that are");
        if (state.stale) continue;
        var found: Slottables = .of(node, state);
        var index: usize = 0;
        while (found.next()) |ref| {
            index = nextLive(state.assigned_nodes.items, index);
            if (index == state.assigned_nodes.items.len or !state.assigned_nodes.items[index].eql(ref)) invariant.fail(@src(), "a slottable found for a slot is not at its place among the slot's assigned nodes, which no change made stale");
            index += 1;
        }
        if (nextLive(state.assigned_nodes.items, index) != state.assigned_nodes.items.len) invariant.fail(@src(), "a node among a slot's assigned nodes, which no change made stale, is no slottable found for it");
    }
    if (firsts != slots.count()) invariant.fail(@src(), "a slot that is not in a shadow tree is among the first slots kept with its root");
}

/// The first slot of `shadow`'s tree named `name`, and how many there are, by
/// a walk that is not one of the change's.
fn auditedFirst(shadow: *NodeBase, name: ValueId) struct { slot: ?*NodeBase, count: u32 } {
    var slot: ?*NodeBase = null;
    var count: u32 = 0;
    var current = nextInTree(shadow, shadow);
    while (current) |node| : (current = nextInTree(node, shadow)) {
        const state = slot_helpers.ownSlotState(node) orelse continue;
        if (state.name != name) continue;
        if (slot == null) slot = node;
        count += 1;
    }
    return .{ .slot = slot, .count = count };
}

/// The first index from `from` whose node is alive: a node a teardown freed
/// stays in the list until the list next changes.
fn nextLive(refs: []const NodeRef, from: usize) usize {
    var index = from;
    while (index < refs.len and refs[index].get() == null) index += 1;
    return index;
}

/// DOM "assign slottables for a tree", given `root`, of a tree whose slot
/// assignment is "manual" or a tree that left one: "run assign slottables for
/// each slot of root's inclusive descendants, in tree order".
///
/// Spec: https://dom.spec.whatwg.org/#assign-slotables-for-a-tree
fn assignSlottablesForTree(allocator: Allocator, root: *NodeBase) Error!void {
    // The steps cannot fail in the standard: a slot that runs out of memory
    // leaves the slots after it assigned, and the error is returned last.
    var failure: ?Error = null;
    var current: ?*NodeBase = root;
    while (current) |node| : (current = nextInTree(node, root)) {
        if (slot_helpers.isSlot(node)) assignSlottables(allocator, node, null) catch |err| {
            failure = err;
        };
    }
    if (failure) |err| return err;
}

/// "Assign slottables for a tree" with `root` after HTML's assign(), which
/// changes who is assigned only in a shadow tree whose slot assignment is
/// "manual".
fn assignManualTree(allocator: Allocator, root: *NodeBase) Error!void {
    if (!isShadowRoot(root) or !isManual(root)) return;
    try assignSlottablesForTree(allocator, root);
}

/// DOM "assign a slot", given `slottable`, which came to the host of a shadow
/// tree whose slot assignment is "manual".
///
/// Spec: https://dom.spec.whatwg.org/#assign-a-slot
fn assignSlot(allocator: Allocator, slottable: *NodeBase) Error!void {
    // Step 1: "Let slot be the result of finding a slot with slottable."
    const slot = findSlot(slottable, false) orelse return;
    // Step 2: "If slot is non-null, then run assign slottables for slot."
    try assignSlottables(allocator, slot, null);
}

// ============================================================================
// 4.2.2.5 Signaling slot change
// ============================================================================

/// DOM "signal a slot change", for `slot`, whose state is `state`.
///
/// Spec: https://dom.spec.whatwg.org/#signal-a-slot-change
fn signalSlotChange(slot: *NodeBase, state: *SlotState) void {
    // Steps 1-2: the surrounding agent's signal slots and its mutation
    // observer microtask, which mutation_observer_algorithms owns.
    mutation_observer_algorithms.signalSlotChange(slot, state);
}

// ============================================================================
// The steps that run the algorithms
// ============================================================================

/// Whether the slot steps below have anything to look at for `node`, a child `parent` gained or
/// lost: `parent` is a shadow host, or the tree it is in is a shadow tree and `parent` is a slot or
/// `node` may bring or take one. What dom.mutation's Debug check asks where a document's bit
/// (NodeBase.DocumentBits.shadow_trees_seen) let it skip them.
pub fn slotStepsApply(node: *NodeBase, parent: *NodeBase) bool {
    if (parent.is_shadow_host) return true;
    if (!slot_helpers.isSlot(parent) and node.firstChild() == null and !slot_helpers.isSlot(node)) return false;
    return isShadowRoot(rootOf(parent));
}

/// `slotStepsApply` without the climb to the root, for a caller that runs the steps then: they climb by themselves, and end
/// there where the root is no shadow root.
pub inline fn slotStepsMayApply(node: *NodeBase, parent: *NodeBase) bool {
    return parent.is_shadow_host or node.firstChild() != null or slot_helpers.isSlot(node) or slot_helpers.isSlot(parent);
}

/// Whether the steps below, for a leaf `node` that comes to `parent` or goes from it, write down who has whom, which can
/// want memory that is not there: in a tree whose slot assignment is "manual". A "named" one's only signal.
pub fn slotStepsWrite(node: *NodeBase, parent: *NodeBase) bool {
    if (parent.is_shadow_host) if (tree_helpers.shadowRootForHost(parent)) |shadow| if (isManual(shadow)) return true;
    if (!slot_helpers.isSlot(node)) return false;
    return isManual(rootOf(parent));
}

/// Whether `node` is a shadow root whose slot assignment is "named": the slot steps of a node that comes to its tree find
/// what they change by name and take no memory (`slotsCame`).
pub fn isNamedShadowRoot(node: *NodeBase) bool {
    return !(slot_helpers.slotTree(node) orelse return false).manual;
}

/// DOM insert steps 7.4-7.6 (and move steps 21-23, which are the same) for
/// `node`, just inserted into `parent`. `styled` as `styledDocumentOf` says it
/// of them.
///
/// Spec: https://dom.spec.whatwg.org/#concept-node-insert
pub fn runInsertionSlotSteps(allocator: Allocator, node: *NodeBase, parent: *NodeBase, styled: ?*NodeBase) Error!void {
    // Step 7.4: "If parent is a shadow host whose shadow root's slot
    // assignment is "named" and node is a slottable, then assign a slot for
    // node."
    //
    // Stated deviation (golden rule 2): for a "manual" shadow root too. All
    // three engines re-assign a manually assigned node appended to its host:
    // Blink's SlotAssignment::RecalcAssignment slots each manually assigned
    // node whose parent is the host, on every host child change; Gecko's
    // ShadowRoot::MaybeSlotHostChild asks SlotInsertionPointFor, whose manual
    // branch returns the child's manual slot assignment when it is in this
    // shadow root; WebKit's ManualSlotAssignment::hostChildElementDidChange
    // invalidates effectiveAssignedNodes (the manually assigned nodes whose
    // parent is the host). wpt.fyi stable, 2026-10-06 aligned runs
    // (chrome 6218298311311360, firefox 4877098740350976, safari
    // 5164107446878208): shadow-dom/imperative-slot-api.html 16/16 in each,
    // whose "Moving c4 into place should reveal the assignment" appends a
    // manually assigned node to its host and reads the slot's assigned
    // nodes. "Find a slot" already answers a manual shadow root.
    if (parent.is_shadow_host) if (slot_helpers.nameOf(node)) |name| if (tree_helpers.shadowRootForHost(parent)) |shadow| if (slot_helpers.slotTree(shadow)) |tree| {
        if (tree.manual) {
            try assignSlot(allocator, node);
        } else {
            childChanged(shadow, tree, node, name, .came, styled);
            if (audits) auditNamedTree(shadow);
        }
    };

    // Steps 7.5 and 7.6 concern parent's root, which is node's root now, only
    // when it is a shadow root - and then only if parent is a slot (7.5) or
    // node brings one (7.6). The root is found only then: finding it climbs
    // parent's whole ancestry, which on every insert made a tree built one
    // node at a time cost O(nodes x depth) (lane crash1 batch 3; Blink asks
    // its O(1) IsInShadowTree() bit instead). Node's subtree is searched for
    // a slot once its root is known to be a shadow root, as before, unless
    // node is a leaf, whose answer costs nothing.
    const parent_is_slot = slot_helpers.isSlot(parent);
    const leaf_brings_slot: ?bool = if (node.firstChild() == null) slot_helpers.isSlot(node) else null;
    if (!parent_is_slot and leaf_brings_slot == false) return;
    const root = rootOf(parent);
    const tree = slot_helpers.slotTree(root) orelse return;

    // Step 7.5: "If parent's root is a shadow root, and parent is a slot
    // whose assigned nodes is the empty list, then run signal a slot change
    // for parent."
    if (parent_is_slot) signalIfEmpty(parent, tree);

    // Step 7.6: "Run assign slottables for a tree with node's root." Only a
    // slot node brings can change an assignment here: a slot's assigned nodes
    // depend on the slots of its shadow tree and the children of its host.
    if (leaf_brings_slot == false) return;
    if (!tree.manual) return slotsCame(root, tree, node, styled);
    if (hasInclusiveDescendantSlot(node)) try assignSlottablesForTree(allocator, root);
}

/// DOM remove steps 8-10 (and move steps 14-16, which are the same) for
/// `node`, just removed from `parent`. `styled` as `styledDocumentOf` says it
/// of them.
///
/// Spec: https://dom.spec.whatwg.org/#concept-node-remove
pub fn runRemovingSlotSteps(allocator: Allocator, node: *NodeBase, parent: *NodeBase, styled: ?*NodeBase) Error!void {
    // Step 8: "If node is assigned, then run assign slottables for node's
    // assigned slot." A node is assigned only while it is a child of its
    // slot's shadow host, so a parent that is no host means a node that is not
    // assigned.
    if (parent.is_shadow_host) if (slot_helpers.nameOf(node)) |name| if (tree_helpers.shadowRootForHost(parent)) |shadow| if (slot_helpers.slotTree(shadow)) |tree| {
        if (tree.manual) {
            if (slot_helpers.stateOf(node)) |own| if (own.assignedSlot()) |slot| try assignSlottables(allocator, slot, node);
        } else {
            childChanged(shadow, tree, node, name, .went, styled);
            if (audits) auditNamedTree(shadow);
        }
    };

    // Steps 9 and 10 change nothing unless parent's root is a shadow root:
    // a slot outside a shadow tree, removed or left behind, has no assigned
    // nodes before or after (file comment). And then only if parent is a
    // slot (9) or node takes one out (10): the root is found only then, as
    // in runInsertionSlotSteps.
    const parent_is_slot = slot_helpers.isSlot(parent);
    const leaf_takes_slot: ?bool = if (node.firstChild() == null) slot_helpers.isSlot(node) else null;
    if (!parent_is_slot and leaf_takes_slot == false) return;
    const root = rootOf(parent);
    const tree = slot_helpers.slotTree(root) orelse return;

    // Step 9: "If parent's root is a shadow root, and parent is a slot whose
    // assigned nodes is the empty list, then run signal a slot change for
    // parent."
    if (parent_is_slot) signalIfEmpty(parent, tree);

    // Step 10: "If node has an inclusive descendant that is a slot":
    if (leaf_takes_slot == false) return;
    // Steps 10.1 and 10.2.
    if (!tree.manual) return slotsWent(root, tree, node, styled);
    if (hasInclusiveDescendantSlot(node)) {
        // Step 10.1: "Run assign slottables for a tree with parent's root."
        const of_root = assignSlottablesForTree(allocator, root);
        // Step 10.2: "Run assign slottables for a tree with node." Also when
        // step 10.1 ran out of memory (assignSlottablesForTree).
        try assignSlottablesForTree(allocator, node);
        try of_root;
    }
}

/// DOM 4.2.2.2, the attribute change steps that update a slottable's name:
/// `element`'s `slot` attribute (no namespace) changed. `old_name` is the number
/// of the value it had, `.empty` for none; the attribute has the new one, or is
/// gone.
///
/// Spec: https://dom.spec.whatwg.org/#slotable-name
pub fn slottableNameChanged(element: *runtime.Instance, old_name: ValueId) void {
    const node = nodeOf(element) orelse return;
    // A child of no shadow host has no slot, by either name; and one of a
    // "manual" host keeps the one that assign() gave it.
    const host = node.parent_node orelse return;
    if (!host.is_shadow_host) return;
    // Steps 1.1-1.3: "If value is oldValue, then return." None and the empty
    // string are one name. Steps 1.4-1.5 set the name, which is read from the
    // attribute.
    const name = slot_helpers.nameOf(node) orelse return;
    if (name == old_name) return;
    const shadow = tree_helpers.shadowRootForHost(host) orelse return;
    const tree = slot_helpers.slotTree(shadow) orelse return;
    if (tree.manual) return;
    const styled = styledDocumentOf(node);
    // Step 1.6: "If element is assigned, then run assign slottables for
    // element's assigned slot": the slot of the name it no longer has.
    childChanged(shadow, tree, node, old_name, .went, styled);
    // Step 1.7: "Run assign a slot for element."
    childChanged(shadow, tree, node, name, .came, styled);
    if (audits) auditNamedTree(shadow);
}

/// DOM 4.2.2.1, the attribute change steps that update a slot's name: `slot`'s
/// `name` attribute (no namespace) changed. It has the new value, or is gone,
/// and the slot's state still says the old one.
///
/// Spec: https://dom.spec.whatwg.org/#slot-name
pub fn slotNameChanged(slot: *runtime.Instance) void {
    const node = nodeOf(slot) orelse return;
    const state = slot_helpers.ownSlotState(node) orelse return;
    // Steps 1.1-1.3: an unchanged name changes nothing.
    const name = slot_helpers.attributeOf(node, "name") orelse return;
    if (name == state.name) return;
    // Step 1.6: "Run assign slottables for a tree with element's root": in a
    // "manual" tree no assignment asks for a name.
    const root = rootOf(node);
    if (isShadowRoot(root) and !isManual(root)) return slotRenamed(root, node, state, name);
    // Steps 1.4-1.5: "If value is null or the empty string, then set
    // element's name to the empty string. Otherwise, set element's name to
    // value."
    state.name = name;
}

// ============================================================================
// What the IDL members read
// ============================================================================

/// Slottable's `assignedSlot` getter: "return the result of find a slot
/// given this and true."
///
/// Spec: https://dom.spec.whatwg.org/#dom-slotable-assignedslot
pub fn assignedSlotForScript(slottable: *runtime.Instance) ?*runtime.Instance {
    const node = nodeOf(slottable) orelse return null;
    const slot = findSlot(node, true) orelse return null;
    return instanceOf(slot);
}

/// A node's assigned slot - internal, a closed shadow root's included - for
/// the event path's "get the parent".
///
/// Spec: https://dom.spec.whatwg.org/#get-the-parent
pub fn assignedSlotOf(node_instance: *runtime.Instance) ?*runtime.Instance {
    return instanceOf(assignedSlot(nodeOf(node_instance) orelse return null) orelse return null);
}

/// HTML `assignedNodes(options)` and `assignedElements(options)`: `slot`'s
/// assigned nodes, or its flattened slottables when `flatten`, limited to
/// elements when `elements_only`. The caller owns the returned slice.
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assignednodes
pub fn assignedNodes(allocator: Allocator, slot: *runtime.Instance, flatten: bool, elements_only: bool) Error![]*runtime.Instance {
    var result: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    errdefer result.deinit(allocator);
    const node = nodeOf(slot) orelse return result.toOwnedSlice(allocator);
    var refs: std.ArrayListUnmanaged(NodeRef) = .empty;
    defer refs.deinit(allocator);
    if (flatten) {
        // Step 2: "Return the result of finding flattened slottables with
        // this."
        try findFlattenedSlottables(allocator, node, &refs);
    } else {
        // Step 1: "If options["flatten"] is false, then return this's
        // assigned nodes."
        const state = slot_helpers.slotState(node) orelse return result.toOwnedSlice(allocator);
        try refs.appendSlice(allocator, state.assigned_nodes.items);
    }
    for (refs.items) |ref| {
        const target = ref.get() orelse continue;
        // assignedElements: "filtered to contain only Element nodes".
        if (elements_only and target.node_type != ELEMENT_NODE) continue;
        try result.append(allocator, ref.instance);
    }
    return result.toOwnedSlice(allocator);
}

/// HTML `assign(...nodes)` for `slot`; `nodes` are Element or Text nodes
/// (the binding's conversion has checked).
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assign
pub fn assign(allocator: Allocator, slot: *runtime.Instance, nodes: []const *runtime.Instance) Error!void {
    const slot_node = nodeOf(slot) orelse return;
    const state = slot_helpers.ownSlotState(slot_node) orelse return;
    const slot_ref = NodeRef.to(slot_node) orelse return;

    // The slots whose manually assigned nodes step 3.1 changes, other than
    // this one: their shadow trees are reassigned too (below).
    var previous_slots: std.ArrayListUnmanaged(NodeRef) = .empty;
    defer previous_slots.deinit(allocator);

    // Step 2: "Let nodesSet be a new ordered set." Built before anything
    // changes, so that running out of memory changes nothing.
    var nodes_set: std.ArrayListUnmanaged(NodeRef) = .empty;
    defer nodes_set.deinit(allocator);
    for (nodes) |instance| {
        const node = nodeOf(instance) orelse continue;
        const ref = NodeRef.to(node) orelse continue;
        // Step 3.3: "Append node to nodesSet" - a set: the first one wins.
        const present = for (nodes_set.items) |existing| {
            if (existing.eql(ref)) break true;
        } else false;
        if (!present) try nodes_set.append(allocator, ref);
    }
    try previous_slots.ensureTotalCapacity(allocator, nodes_set.items.len);
    try state.reserveManual(nodes_set.items.len);
    // Step 3.2 writes each node's state, which an element keeps in its rare
    // data (dom.slot_helpers' writers' path, lane perf3 E1): made here too.
    for (nodes_set.items) |ref| {
        const node = ref.get() orelse continue;
        _ = try slot_helpers.ensureSlottable(node);
    }

    const old_manual = try allocator.dupe(NodeRef, state.manually_assigned_nodes.items);
    defer allocator.free(old_manual);

    // Step 1: "For each node of this's manually assigned nodes, set node's
    // manual slot assignment to null."
    for (state.manually_assigned_nodes.items) |ref| {
        const node = ref.get() orelse continue;
        // A node that names a slot has a state of its own.
        const own = slot_helpers.stateOf(node) orelse continue;
        own.manual_slot_assignment = null;
    }

    // Step 3: "For each node of nodes":
    for (nodes_set.items) |ref| {
        const node = ref.get() orelse continue;
        // Made above, before step 1: found, nothing made.
        const slottable = (try slot_helpers.ensureSlottable(node)) orelse continue;
        // Step 3.1: "If node's manual slot assignment refers to a slot, then
        // remove node from that slot's manually assigned nodes."
        if (slottable.manualSlotAssignment()) |previous| {
            if (slot_helpers.ownSlotState(previous)) |previous_state| {
                var i: usize = 0;
                while (i < previous_state.manually_assigned_nodes.items.len) {
                    if (previous_state.manually_assigned_nodes.items[i].eql(ref)) {
                        _ = previous_state.manually_assigned_nodes.orderedRemove(i);
                    } else i += 1;
                }
                if (NodeRef.to(previous)) |previous_ref| previous_slots.appendAssumeCapacity(previous_ref);
            }
        }
        // Step 3.2: "Set node's manual slot assignment to this."
        slottable.manual_slot_assignment = slot_ref;
    }

    // Step 4: "Set this's manually assigned nodes to nodesSet." (Its memory
    // was reserved before step 1.)
    state.manually_assigned_nodes.clearRetainingCapacity();
    state.manually_assigned_nodes.appendSliceAssumeCapacity(nodes_set.items);

    // Step 5: "Run assign slottables for a tree for this's root."
    const root = rootOf(slot_node);
    try assignManualTree(allocator, root);

    // Stated deviations (golden rule 2), both from the cross-root case, which
    // shadow-dom/imperative-slot-api-cross-shadow-root.html checks - wpt.fyi
    // stable 2026-10-06 aligned runs: chrome 2/2 (6218298311311360),
    // firefox 2/2 (4877098740350976), safari 1/2 (5164107446878208):
    //
    // - A previous slot in another tree lost a node in step 3.1, and the
    //   standard reassigns only this's tree, leaving that slot's assigned
    //   nodes naming a node it no longer has. Blink's HTMLSlotElement::Assign
    //   signals each such previous slot (changed_slots) and recalculates its
    //   tree; Gecko's HTMLSlotElement::Assign signals it when the node was
    //   assigned to it (wasAssigned). Reassigning that tree does both: it
    //   signals exactly when the slot's assigned nodes change.
    for (previous_slots.items) |previous_ref| {
        const previous = previous_ref.get() orelse continue;
        const previous_root = rootOf(previous);
        if (previous_root == root) continue;
        try assignManualTree(allocator, previous_root);
    }

    // - This slot is signaled whenever its manually assigned nodes changed
    //   while it is in a shadow tree, even if its assigned nodes did not (a
    //   node assigned while it is not a child of the host): Blink's Assign
    //   signals `this` when `updated` and it has a containing shadow root;
    //   Gecko's signals it for each node whose manual slot assignment becomes
    //   this. Signal slots is a set, so a slot step 5 signaled stays where it
    //   was.
    if (isShadowRoot(root) and !identical(old_manual, state.manually_assigned_nodes.items)) {
        signalSlotChange(slot_node, state);
    }
}

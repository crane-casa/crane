//! The state DOM 4.2.2 gives slots and slottables, and the hook the slot
//! algorithms (shadow_dom_algorithms.zig) reach it through.
//!
//! A slottable (an Element or a Text node) has an assigned slot and a manual
//! slot assignment; a slot (an HTML `slot` element) has a name, its assigned
//! nodes and its manually assigned nodes. That state lives with its owners -
//! an Element's and a Text node's `SlottableState` in a field of the node's
//! rare data (lane perf3 E1; one sparse block per node since lane nm2,
//! dom.node_rare_data), HTMLSlotElement's `SlotState` in
//! its InternalState, a shadow root's `RootSlots` in its own. HTMLSlotElement
//! and ShadowRoot install a function here, once, at process start, that hands
//! the algorithms a pointer to theirs; a
//! slottable's is read from its NodeBase, which this module is given - an
//! element's as a Text node's, one field of the same rare data (lane ins653
//! D13). The algorithms never name an impl.
//!
//! A slottable keeps a state only where HTML's assign() is in play: the slot it
//! was given to, and, in a shadow tree whose slot assignment is "manual", the
//! slot that has it (lane ins653). In a "named" one, which nearly every one is,
//! its assigned slot is the first of its name in the tree, and asking for it
//! (`Slots.assignedSlot`) is one look in an index of those (`RootSlots`): a child that
//! a slot has costs what any child costs. It took two blocks of memory before,
//! and sent the child's teardown the long way. Blink keeps both slots in
//! NodeRareData's FlatTreeNodeData (kFlatTreeNodeData: assigned_slot_,
//! manually_assigned_slot_; core/dom/flat_tree_node_data.h), written when the
//! assignment is recalculated; WebKit keeps no assigned slot on the node
//! (Node::assignedSlot asks the shadow root's slot assignment) and its manually
//! assigned slot in NodeRareData (m_manuallyAssignedSlot, read as null with no
//! rare data).
//!
//! Two paths (lane perf3 E1). Readers - an event's path, innerText, the style
//! engine, "find a slot", assignedSlot - visit every slottable they walk and
//! take `slottable`, which never allocates. Writers - "assign slottables" step
//! 4 in a "manual" tree and HTML assign() step 3.2, for the nodes they assign
//! - take `ensureSlottable`, which makes an element's rare data.
//!
//! Every pointer between nodes here is a `NodeRef`: the node, its owning
//! Instance and that Instance's slab generation when the reference was taken.
//! None of them keeps its target alive, and none is read once its target is
//! gone. The algorithms keep them true - a slottable's assigned slot
//! is cleared when it stops being assigned, a slot's assigned nodes are
//! found again after a node left its host (DOM remove step 8) or the slot
//! left its tree (remove step 10), a tree's first slots when a slot left it -
//! so a reference whose target was freed
//! is one that a teardown, not a DOM operation, ended: the generation check
//! makes it read as absent instead of as the next object at that address.
//! Blink keeps the same edges as traced Members (SlotAssignment,
//! HTMLSlotElement::assigned_nodes_, FlatTreeNodeData::assigned_slot_);
//! WebKit holds WeakPtrs (NamedSlotAssignment::Slot::assignedNodes,
//! HTMLSlotElement::m_manuallyAssignedNodes). The HTML standard notes that
//! the manually assigned nodes and the manual slot assignment "can be
//! implemented using weak references".
//!
//! lint-impls: hook for HTMLSlotElement, ShadowRoot

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const process_start = @import("process_start.zig");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const NodeBase = @import("node_base.zig").NodeBase;
const node_rare_data = @import("node_rare_data.zig");
const element_data = @import("element_data.zig");
const ValueId = @import("attribute_values.zig").ValueId;
const Hook = @import("hook.zig").Hook;

pub const ELEMENT_NODE: u16 = NodeBase.ELEMENT_NODE;
pub const TEXT_NODE: u16 = NodeBase.TEXT_NODE;
pub const DOCUMENT_FRAGMENT_NODE: u16 = NodeBase.DOCUMENT_FRAGMENT_NODE;

/// A reference to a node that does not keep it alive and reads as null once
/// its Instance is freed (or its slab slot reissued).
pub const NodeRef = struct {
    node: *NodeBase,
    instance: *runtime.Instance,
    generation: u64,

    /// A reference to `node`; null for a node already released.
    pub fn to(node: *NodeBase) ?NodeRef {
        const instance = node.registeredInstance() orelse return null;
        return .{ .node = node, .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    /// The node, if it is still the one this reference was taken on.
    pub fn get(self: NodeRef) ?*NodeBase {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
        return self.node;
    }

    /// Whether this reference names `node`, which the caller knows is live.
    pub fn is(self: NodeRef, node: *NodeBase) bool {
        return self.node == node and self.get() != null;
    }

    pub fn eql(a: NodeRef, b: NodeRef) bool {
        return a.instance == b.instance and a.generation == b.generation;
    }
};

/// DOM 4.2.2.2: what a slottable keeps of its slots: its manual slot assignment
/// (null or a slot), and its assigned slot (null or a slot) in a shadow tree
/// whose slot assignment is "manual" - in a "named" one nothing is kept, and
/// `Slots.assignedSlot` answers.
pub const SlottableState = struct {
    assigned_slot: ?NodeRef = null,
    manual_slot_assignment: ?NodeRef = null,

    /// The assigned slot, if it is still alive.
    pub fn assignedSlot(self: *const SlottableState) ?*NodeBase {
        const ref = self.assigned_slot orelse return null;
        return ref.get();
    }

    /// The manual slot assignment, if it is still alive.
    pub fn manualSlotAssignment(self: *const SlottableState) ?*NodeBase {
        const ref = self.manual_slot_assignment orelse return null;
        return ref.get();
    }
};

/// DOM 4.2.2.1 and HTML 4.12.4: a slot's name, its assigned nodes and its
/// manually assigned nodes (an ordered set, set by `assign()`).
pub const SlotState = struct {
    /// What the assigned/manually-assigned node lists are allocated from
    /// (the cage's `.satellite` partition in a Browser).
    satellite: std.mem.Allocator,
    /// Its memory is the first a slot has, whichever list it is for (`owns_at`).
    assigned_nodes: std.ArrayListUnmanaged(NodeRef) = .empty,
    /// Room for more: `reserveManual`.
    manually_assigned_nodes: std.ArrayListUnmanaged(NodeRef) = .empty,
    /// In a shadow tree whose slot assignment is "named", of a slot that is
    /// the first of its name (`first`): the next one in its bucket of the
    /// tree's index (`RootSlots`).
    next_first: ?NodeRef = null,
    /// The slot's name: the number of the value of its `name` attribute, which
    /// holds the text (dom.attribute_values), `.empty` for the empty string.
    name: ValueId = .empty,
    /// Of a slot that is the first of its name: how many slots of its tree
    /// have the name, itself among them.
    named: u32 = 0,
    /// Whether the slot is the first of its name in a shadow tree whose slot
    /// assignment is "named": the one such slot that has assigned nodes, the
    /// host's children of that name (shadow_dom_algorithms keeps this true to
    /// the tree at every change of its slots).
    first: bool = false,
    /// Another slot's change gave this one its nodes, or took them, and it is
    /// not told yet (shadow_dom_algorithms, within one change).
    owed: bool = false,
    /// Whether the slot is in its agent's signal slots (DOM 4.2.2.5): fired
    /// at, or forgotten, it is not (dom.mutation_observer_algorithms).
    signaled: bool = false,
    /// `assigned_nodes` is not what the host's children make it any more, and
    /// the next read of the state finds them again (`slotState`): in a "named"
    /// tree a change only says so, for most lists are never read.
    stale: bool = false,

    pub fn init(satellite: std.mem.Allocator) SlotState {
        return .{ .satellite = satellite };
    }

    /// The word that is 0 while the slot owns nothing, in bytes from the state's start: the room of `assigned_nodes`. Most
    /// slots of a page are never asked for their nodes, and go as any element does (dom.plain_teardown).
    pub const owns_at = @offsetOf(SlotState, "assigned_nodes") + @offsetOf(std.ArrayListUnmanaged(NodeRef), "capacity");

    pub fn deinit(self: *SlotState) void {
        if (self.assigned_nodes.capacity == 0) return invariant.assert(self.manually_assigned_nodes.capacity == 0, @src());
        self.assigned_nodes.deinit(self.satellite);
        self.manually_assigned_nodes.deinit(self.satellite);
    }

    /// Room for `count` manually assigned nodes in all.
    pub fn reserveManual(self: *SlotState, count: usize) error{OutOfMemory}!void {
        if (count == 0) return;
        try self.assigned_nodes.ensureTotalCapacity(self.satellite, 1);
        try self.manually_assigned_nodes.ensureTotalCapacity(self.satellite, count);
    }

    /// Whether the assigned nodes are empty, counting only live entries.
    pub fn hasAssignedNodes(self: *const SlotState) bool {
        for (self.assigned_nodes.items) |ref| {
            if (ref.get() != null) return true;
        }
        return false;
    }
};

/// A slottable's slots, for reading. Writers take `ensureSlottable`.
pub const Slottable = struct {
    state: Slots,
};

/// The two slots of a slottable, for a reader: each is found when it is asked
/// for, and nothing is made.
pub const Slots = struct {
    node: *NodeBase,

    /// The assigned slot, null when the slottable has none.
    pub fn assignedSlot(self: Slots) ?*NodeBase {
        return @import("shadow_dom_algorithms.zig").assignedSlot(self.node);
    }

    /// The manual slot assignment, null when it is null.
    pub fn manualSlotAssignment(self: Slots) ?*NodeBase {
        return (stateOf(self.node) orelse return null).manualSlotAssignment();
    }
};

/// A slot and its state, which whoever found the one has read.
pub const Named = struct {
    slot: *NodeBase,
    state: *SlotState,
};

/// The slots of a shadow tree whose slot assignment is "named" that "find a
/// slot" (DOM 4.2.2.3, step 6) can answer: the first of each name in tree
/// order, found by the name's number. Beside a slot stands how many more have
/// its name, so a slot that comes or goes changes one place of the index and
/// the tree is not walked - but for the next slot of a name whose first one
/// went. Blink's SlotAssignment (a TreeOrderedMap, slot_map_) and WebKit's
/// NamedSlotAssignment (a map from a name to {slot, count}) are the same.
///
/// A shadow root keeps one word for it, and the index is made at its tree's
/// first slot: a page that gives thousands of elements a shadow root mostly for
/// its styles has none in any of them (GitHub #876).
///
/// The index is in the slots themselves, linked through `SlotState.next_first`:
/// a tree of up to `few_names` names has one bucket,
/// and one with more - a grid with a slot a cell - as many as keep a look-up
/// short. Without the memory for those a look-up takes longer.
///
/// A slot that was freed without leaving its tree would break its bucket's
/// chain: `find` says so (`error.Unknown`), and the tree is walked. So it is
/// where there was no memory for the index itself.
pub const RootSlots = struct {
    /// Null for a tree with no slot, which is as good as an index with none;
    /// `unmade` for one whose index there was no memory for.
    index: ?*Index = null,

    pub const Index = struct {
        /// What the index and its buckets are made with: the slot's that was the first (`SlotState.satellite`).
        allocator: std.mem.Allocator,
        /// The one bucket of a tree with few names.
        few: ?NodeRef = null,
        /// The buckets of a tree with more: a power of two of them.
        many: []?NodeRef = &.{},
        /// How many names the tree's slots have.
        len: usize = 0,
    };

    /// No index's address, and never read.
    const unmade: *Index = @ptrFromInt(@alignOf(Index));

    const few_names = 8;

    pub fn deinit(self: *RootSlots) void {
        if (self.made()) |index| {
            const allocator = index.allocator;
            allocator.free(index.many);
            allocator.destroy(index);
        }
        self.index = null;
    }

    /// The index, if there is one.
    inline fn made(self: *const RootSlots) ?*Index {
        const index = self.index orelse return null;
        return if (index == unmade) null else index;
    }

    /// Whether there was no memory for the index when a slot came: `find` knows nothing until `clear`.
    pub fn isUnmade(self: *const RootSlots) bool {
        return self.index == unmade;
    }

    /// How many names the tree's slots have, as far as the index knows.
    pub fn count(self: *const RootSlots) usize {
        return if (self.made()) |index| index.len else 0;
    }

    /// The first slot named `name` in tree order, with its state, or null for none.
    pub fn find(self: *const RootSlots, name: ValueId) error{Unknown}!?Named {
        const index = self.index orelse return null;
        if (index == unmade) return error.Unknown;
        var next = if (index.many.len == 0) index.few else index.many[placeOf(index.many.len, name)];
        while (next) |ref| {
            looks.one();
            const slot = ref.get() orelse return error.Unknown;
            const state = ownSlotState(slot) orelse return error.Unknown;
            if (state.name == name) return .{ .slot = slot, .state = state };
            next = state.next_first;
        }
        return null;
    }

    /// `slot`, whose state is `state`, is the first of its name from here on. The first one of the tree makes the index, and
    /// is `error.Unknown` where there is no memory for it.
    pub fn link(self: *RootSlots, slot: NodeRef, state: *SlotState) error{Unknown}!void {
        const index = self.made() orelse try self.make(state.satellite);
        if (index.len >= few_names and index.len >= 2 * index.many.len) grow(index);
        put(index, slot, state);
        state.first = true;
        index.len += 1;
    }

    noinline fn make(self: *RootSlots, allocator: std.mem.Allocator) error{Unknown}!*Index {
        const index = allocator.create(Index) catch {
            self.index = unmade;
            return error.Unknown;
        };
        index.* = .{ .allocator = allocator };
        self.index = index;
        return index;
    }

    /// `slot`, whose state is `state`, is not the first of its name any more.
    pub fn unlink(self: *RootSlots, slot: *NodeBase, state: *SlotState) error{Unknown}!void {
        const index = self.made() orelse return error.Unknown;
        var at = bucketOf(index, state.name);
        while (at.*) |ref| {
            if (ref.node == slot) {
                at.* = state.next_first;
                state.next_first = null;
                state.first = false;
                index.len -= 1;
                return;
            }
            const other = ownSlotState(ref.get() orelse break) orelse break;
            at = &other.next_first;
        }
        return error.Unknown;
    }

    /// No slot is the first of its name: the caller finds them all again. An index there was no memory for may be made then.
    pub fn clear(self: *RootSlots) void {
        const index = self.made() orelse {
            self.index = null;
            return;
        };
        index.few = null;
        @memset(index.many, null);
        index.len = 0;
    }

    fn put(index: *Index, slot: NodeRef, state: *SlotState) void {
        const bucket = bucketOf(index, state.name);
        state.next_first = bucket.*;
        bucket.* = slot;
    }

    fn grow(index: *Index) void {
        const buckets = index.allocator.alloc(?NodeRef, @max(2 * few_names, 2 * index.many.len)) catch return;
        @memset(buckets, null);
        const old = index.many;
        const few = [_]?NodeRef{index.few};
        const heads: []const ?NodeRef = if (old.len == 0) &few else old;
        index.few = null;
        index.many = buckets;
        for (heads) |head| {
            var next = head;
            while (next) |ref| {
                const state = ownSlotState(ref.get() orelse break) orelse break;
                next = state.next_first;
                put(index, ref, state);
            }
        }
        index.allocator.free(old);
    }

    fn bucketOf(index: *Index, name: ValueId) *?NodeRef {
        return if (index.many.len == 0) &index.few else &index.many[placeOf(index.many.len, name)];
    }

    /// Values' numbers count up from one: an odd multiplier spreads them over
    /// the top bits, which are the place (as dom.tree_ordered_map's keys).
    fn placeOf(buckets: usize, name: ValueId) usize {
        const hash = @as(u64, @backingInt(name)) *% 0x9E3779B97F4A7C15;
        return @intCast(hash >> @intCast(64 - @as(u7, std.math.log2_int(usize, buckets))));
    }
};

/// A test's count of the slots and the nodes that were looked at to find a slot by its name. It exists in test builds only.
pub const looks = if (builtin.is_test) struct {
    // process-wide: a test build's pointer to the count its test owns, null but while that test's override lives (hook.zig restores it); no other build has it
    var counter: Hook(?*u64) = .init(null);

    pub fn overrideForTest(count: *u64) @TypeOf(counter).Override {
        return counter.overrideForTest(count);
    }

    pub inline fn one() void {
        if (counter.get()) |count| count.* += 1;
    }
} else struct {
    pub inline fn one() void {}
};

/// What HTMLSlotElement and ShadowRoot supply, each its own. Each reads only
/// the instance it is given.
pub const Implementation = struct {
    /// The state of a live HTMLSlotElement, null for one without. Called with no other instance (`ownSlotState`).
    slot_state: ?*const fn (slot: *runtime.Instance) ?*SlotState = null,
    /// What a shadow root says of its tree's slots, null for any other instance.
    slot_tree: ?*const fn (shadow: *runtime.Instance) ?SlotTree = null,
};

/// What the slot algorithms ask a shadow root, all read at once: every child its host gains or loses asks it.
pub const SlotTree = struct {
    /// The first slots of its tree.
    slots: *RootSlots,
    /// Whether its slot assignment is "manual" (DOM 4.8), and else "named".
    manual: bool,
    /// Its host; null for one whose host is gone (dom.shadow_hosts).
    host: ?*runtime.Instance,
};

/// Process-wide, written once at start-up (process_start.zig).
// process-wide: function pointers HTMLSlotElement and ShadowRoot install once at process start (crane.Process); each reads only the instance it is given, so every Browser and thread shares them
var implementation: Hook(Implementation) = .init(.{});

/// Called by HTMLSlotElement's and by ShadowRoot's installHooks, once each, at
/// process start (process_start.zig).
pub fn install(impl: Implementation) void {
    var both = implementation.get();
    if (impl.slot_state) |step| both.slot_state = step;
    if (impl.slot_tree) |step| both.slot_tree = step;
    implementation.install(both);
}

fn instanceOf(node: *NodeBase) ?*runtime.Instance {
    return node.registeredInstance();
}

/// Whether `node` is an Element.
pub fn isElement(node: *const NodeBase) bool {
    return node.node_type == ELEMENT_NODE;
}

/// DOM 4.2.2.2: "Element and Text nodes are slottables."
///
/// A CDATASection is a Text node too, but Crane's CDATASection has no Text
/// state to keep an assigned slot in; it occurs only in XML documents. TODO:
/// give CDATASection the slottable state when its impl chains through Text.
pub fn isSlottable(node: *const NodeBase) bool {
    return node.node_type == ELEMENT_NODE or node.node_type == TEXT_NODE;
}

/// DOM 4.2.2.1: whether `node` is a slot. "A slot can only be created
/// through HTML's slot element": an HTMLSlotElement, told by its vtable, so
/// the check reads no state.
pub fn isSlot(node: *NodeBase) bool {
    if (node.node_type != ELEMENT_NODE) return false;
    const instance = instanceOf(node) orelse return false;
    return instance.vtable == &interfaces.HTMLSlotElement.vtable;
}

/// `node`'s own slottable state - a field of its NodeBase's rare data, an
/// element's as a Text node's - or null when no slot was ever set in it: one
/// read of the node, no hook. In a block of its own, so its address stays good
/// whatever the rare data does (dom.node_rare_data).
pub inline fn stateOf(node: *const NodeBase) ?*SlottableState {
    return node_rare_data.get(node.rare, .slottable);
}

/// The `slot` attribute, by its static name id.
const slot_attribute: @import("attribute_names.zig").NameSet = .of(&.{"slot"});

/// DOM 4.2.2.2, a slottable's name: an Element's is its `slot` attribute's
/// value, "initially the empty string", and a Text node's always the empty
/// string. Its number (dom.attribute_values), good until the attribute
/// changes. Null when `node` is not a slottable.
pub fn nameOf(node: *NodeBase) ?ValueId {
    switch (node.node_type) {
        ELEMENT_NODE => {
            // Most have no `slot` attribute: the list's name ids say so (lane ins653 D21).
            if (!element_data.mayHaveNamed(node, &slot_attribute)) return .empty;
            return attributeOf(node, "slot");
        },
        TEXT_NODE => return if (instanceOf(node) != null) .empty else null,
        else => return null,
    }
}

/// The number of the value of `node`'s attribute `name`, which names a slot or
/// a slottable; `.empty` for none, null when `node` is no element.
pub fn attributeOf(node: *NodeBase, comptime name: []const u8) ?ValueId {
    const view = element_data.ofNode(node) orelse return null;
    return view.valueIdAt(view.indexOfLocal(name) orelse return .empty) orelse .empty;
}

/// `node`'s slots, or null when it is not a slottable: the readers' path,
/// which never allocates.
pub fn slottable(node: *NodeBase) ?Slottable {
    if (!isSlottable(node) or instanceOf(node) == null) return null;
    return .{ .state = .{ .node = node } };
}

/// `node`'s slottable state, writable, made now if it has none (its rare
/// data's field, in a block of its own that never moves), or null when it is
/// not a slottable: the writers' path, taken only for a node being assigned a
/// slot (or one whose state already names one).
pub fn ensureSlottable(node: *NodeBase) error{OutOfMemory}!?*SlottableState {
    if (stateOf(node)) |existing| return existing;
    if (!isSlottable(node) or instanceOf(node) == null) return null;
    return try node_rare_data.ensureOwn(node.rareContext(), &node.rare, .slottable);
}

/// `node`'s slot state, for a reader, or null when it is not a slot: its
/// assigned nodes are what the tree makes them now, found here if a change
/// since the last read made them stale.
pub fn slotState(node: *NodeBase) ?*SlotState {
    const state = ownSlotState(node) orelse return null;
    if (state.stale) @import("shadow_dom_algorithms.zig").assignNow(node, state);
    return state;
}

/// `slotState` for the algorithms, which ask before they read `assigned_nodes`
/// whether they are stale.
pub fn ownSlotState(node: *NodeBase) ?*SlotState {
    if (node.node_type != ELEMENT_NODE) return null;
    const instance = instanceOf(node) orelse return null;
    if (instance.vtable != &interfaces.HTMLSlotElement.vtable) return null;
    const step = implementation.get().slot_state orelse return null;
    return step(instance);
}

/// What `shadow` says of its tree's slots, or null for a node that is no shadow root.
pub fn slotTree(shadow: *NodeBase) ?SlotTree {
    const instance = instanceOf(shadow) orelse return null;
    const step = implementation.get().slot_tree orelse return null;
    return step(instance);
}

// NodeRef's test: tests/dom/wb1_moved_from_src_test.zig (a real node).

test "the state a slottable is born with names no slot" {
    const unassigned: SlottableState = .{};
    try std.testing.expect(unassigned.assignedSlot() == null);
    try std.testing.expect(unassigned.manualSlotAssignment() == null);
}

test "each of the two owners installs its own function and leaves the other's" {
    const override = implementation.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        fn slotStateOf(_: *runtime.Instance) ?*SlotState {
            return null;
        }
        fn slotTreeOf(_: *runtime.Instance) ?SlotTree {
            return null;
        }
    };
    install(.{ .slot_state = &Test.slotStateOf });
    install(.{ .slot_tree = &Test.slotTreeOf });
    try std.testing.expect(implementation.get().slot_state == &Test.slotStateOf and implementation.get().slot_tree == &Test.slotTreeOf);
}

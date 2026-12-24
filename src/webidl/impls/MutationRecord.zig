//! Implementation for MutationRecord interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-mutationrecord
//! WHATWG DOM Standard §7.2
//!
//! MutationRecord objects represent individual DOM mutations.
//! They are created by the MutationObserver API and contain information
//! about what changed in the tree.
//!
//! Migrated from: webidl/src/dom/MutationRecord.zig

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const engine = @import("engine");
const MutationRecord = interfaces.MutationRecord;
const dom = @import("dom");
const node_holds = dom.node_holds;
const attribute_names = dom.attribute_names;
const attribute_values = dom.attribute_values;
const Mutation = dom.mutation_observer_algorithms.Mutation;

pub const State = MutationRecord.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
};

/// Its state, kept by value in its own generated State (runtime.OwnState): a
/// record of one node, or of none, is ONE block - it was three, and a page
/// that observes makes one for every change (GitHub #662).
const Own = runtime.OwnState(State, InternalState);

/// Internal state for MutationRecord
/// Spec: https://dom.spec.whatwg.org/#mutationrecord
///
/// The record HOLDS every node it names - its target, its two siblings, its
/// added and removed nodes - for as long as it lives: queued in an
/// observer's record queue, delivered, or taken. Blink's MutationRecord
/// holds them natively (core/dom/mutation_record.cc: ChildListRecord traces
/// target_, added_nodes_, removed_nodes_, previous_sibling_, next_sibling_)
/// and makes no wrapper until script reads one; so does this one
/// (src/dom/node_holds.zig): a counted hold per node, traced while the
/// record's wrapper is kept (`traceHeldNodes`; the wrapper redesign's P6) -
/// or, while the record waits unwrapped in a record queue, while its
/// observer's is (MutationObserver's own `traceHeldNodes`, as Blink's
/// MutationObserver::Trace visits records_). Held as bare pointers, a removed
/// node script let go was freed by the next collection and the record answered
/// from its freed or reissued slot (crane/ed-mutation-record-nodes-gc.html).
///
/// Its NodeLists are made when script first reads one - Blink's
/// RecordWithEmptyNodeLists makes its empty ones lazily; here every record
/// does - each a static list of the nodes the record holds, which holds them
/// too and belongs to its wrapper from then on. A record script never reads
/// makes none.
pub const InternalState = struct {
    /// runtime.FlattenedState's `_embedded`: the record's State holds it.
    pub const embedded_in_state = true;

    mutation_type: dom.mutation_observer_algorithms.MutationType = .child_list,

    /// How many of the nodes are added ones, and how many removed.
    added_count: u32 = 0,
    removed_count: u32 = 0,

    /// An "attributes" record's attribute - its local name and namespace -
    /// as its name's id: a counted reference on the Browser's record of that
    /// name (nothing for a name the engine knows), never a copy. The
    /// attribute may be gone long before an observer reads the record. Blink's
    /// AttributesRecord keeps the QualifiedName's AtomicStrings.
    name: ?attribute_names.NameId = null,

    old_value: OldValue = .none,

    target: node_holds.RefHold = .{},
    /// previousSibling and nextSibling: holds of their own, and no link of the tree.
    sibling_before: node_holds.RefHold = .{},
    sibling_after: node_holds.RefHold = .{},

    /// The added nodes, then the removed ones. The first is in place: most
    /// "childList" records name one node, and an "attributes" or
    /// "characterData" one names none.
    first_node: node_holds.RefHold = .{},
    more_nodes: node_holds.Holder,

    pub const OldValue = union(enum) {
        /// oldValue is null.
        none,
        /// An attribute's old value: a counted reference on its Browser's
        /// record of that value.
        value: attribute_values.ValueId,
        /// A CharacterData's old data: OWNED, a copy of `more_nodes`' allocator.
        data: []u8,
    };

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): every node the record holds - target, siblings, added
    /// and removed nodes - and its trees, in the collector's atomic pause.
    /// Blink's ChildListRecord::Trace visits target_, added_nodes_,
    /// removed_nodes_, previous_sibling_ and next_sibling_
    /// (core/dom/mutation_record.cc, Chromium 131.0.6778.0).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Own.get(instance) orelse return;
        var named: node_holds.TreesNamed = .{};
        for ([_]*const node_holds.RefHold{ &self.target, &self.sibling_before, &self.sibling_after, &self.first_node }) |held| named.trace(&held.hold, tracer);
        for (self.more_nodes.holds) |*held| named.trace(held, tracer);
    }

    /// runtime.VTable.ends_plainly: a record whose NodeLists nobody read and
    /// that names no more than one added or removed node, which most do. What
    /// is left is what it holds a count on (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{ "cached_addedNodes", "cached_addedNodes_generation", "cached_removedNodes", "cached_removedNodes_generation" });
            runtime.endKnowsFields(InternalState, &.{ "mutation_type", "added_count", "removed_count", "name", "old_value", "target", "sibling_before", "sibling_after", "first_node", "more_nodes" });
        }
        const self: *const InternalState = &state._embedded;
        return state.own.cached_addedNodes == null and state.own.cached_removedNodes == null and self.more_nodes.holds.len == 0;
    }

    /// Each node goes with those of the other records that end with this one
    /// where it is the record that had it last (gc.DeferredTeardown.takeLastHold).
    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown, instance: *runtime.Instance) void {
        const self: *InternalState = &state._embedded;
        for ([_]*node_holds.RefHold{ &self.first_node, &self.sibling_before, &self.sibling_after, &self.target }) |held| held.leave(queue);
        self.releaseTexts(instance);
    }

    /// The node `index` of the added and then the removed ones; null for one
    /// a realm's end freed (a teardown net).
    fn node(self: *const InternalState, index: usize) ?*runtime.Instance {
        return if (index == 0) self.first_node.get() else self.more_nodes.get(index - 1);
    }

    /// Let go of everything it names. A NodeList script read is its
    /// wrapper's.
    fn release(self: *InternalState, instance: *runtime.Instance) void {
        self.target.release();
        self.sibling_before.release();
        self.sibling_after.release();
        self.first_node.release();
        self.more_nodes.release();
        self.releaseTexts(instance);
    }

    /// The attribute's name and the old value.
    inline fn releaseTexts(self: *InternalState, instance: *runtime.Instance) void {
        if (self.name) |id| attribute_names.release(runtime.BrowserScope.ofInstance(instance), id);
        self.name = null;
        switch (self.old_value) {
            .none => return,
            .value => |id| attribute_values.release(runtime.BrowserScope.ofInstance(instance), id),
            .data => |data| self.more_nodes.allocator.free(data),
        }
        self.old_value = .none;
    }
};

/// A live record's: made in initOwn, there until deinitOwn.
fn getInternal(instance: *runtime.Instance) *InternalState {
    return Own.get(instance).?;
}

/// What "queue a mutation record" step 4.1 gives a new record, its one
/// construction argument (`.record`, `NewRecord`).
pub const construction_args = .{"record"};

const NewRecord = dom.mutation_observer_algorithms.NewRecord;

/// MutationRecord's own construction steps: its state, with every field
/// the `record` construction argument sets, holding every node it names.
/// Without the argument the record is empty.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    const internal = try Own.create(instance);
    internal.* = .{ .more_nodes = .init(allocator) };
    errdefer Own.remove(instance);
    if (@hasField(@TypeOf(args), "record")) try setFields(instance, internal, allocator, args.record);
}

/// MutationRecord's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| internal.release(instance);
    Own.remove(instance);
}

/// Set a new record's fields, holding every node it names from now: the
/// record is queued unwrapped, and script may let every node in it go before
/// it is delivered. What can fail comes first, so a failure leaves nothing.
fn setFields(instance: *runtime.Instance, internal: *InternalState, allocator: std.mem.Allocator, record: NewRecord) error{OutOfMemory}!void {
    const mutation = record.mutation;
    var added = mutation.added_nodes;
    var removed = mutation.removed_nodes;
    internal.added_count = @intCast(added.len);
    internal.removed_count = @intCast(removed.len);
    const first: ?*dom.NodeBase = if (added.len != 0) added[0] else if (removed.len != 0) removed[0] else null;
    if (added.len != 0) added = added[1..] else if (removed.len != 0) removed = removed[1..];
    const old_data: ?[]u8 = if (record.with_old_value and mutation.old_value == .data) try allocator.dupe(u8, mutation.old_value.data) else null;
    errdefer if (old_data) |data| allocator.free(data);
    try internal.more_nodes.holdBoth(added, removed);

    internal.mutation_type = mutation.type;
    internal.target.takeNode(record.target);
    if (mutation.previous_sibling) |node| internal.sibling_before.takeNode(node);
    if (mutation.next_sibling) |node| internal.sibling_after.takeNode(node);
    if (first) |node| internal.first_node.takeNode(node);
    const scope = runtime.BrowserScope.ofInstance(instance);
    if (mutation.name) |id| {
        attribute_names.retain(scope, id);
        internal.name = id;
    }
    if (record.with_old_value) switch (mutation.old_value) {
        .none => {},
        .value => |id| {
            attribute_values.retain(scope, id);
            internal.old_value = .{ .value = id };
        },
        .data => internal.old_value = .{ .data = old_data.? },
    };
}

// ============================================================================
// Getters
// ============================================================================
//
// A string is BORROWED from the record, which the call keeps: the binding
// converts it as the getter returns.

/// DOM §7.2 - MutationRecord.type
/// Returns "attributes", "characterData", or "childList"
pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return .initInterned(getInternal(instance).mutation_type.name());
}

/// DOM §7.2 - MutationRecord.target
/// Returns the node that was mutated: the one the record holds, so the same
/// object at every read ([SameObject]).
pub fn get_target(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // Null only once a realm's end freed the node: a teardown net.
    return getInternal(instance).target.get() orelse error.InvalidStateError;
}

// What a page reads of every record, as direct members (codegen direct_members.zig): of the record's State alone.

fn directState(state: *const State) error{AskGeneric}!*const InternalState {
    return Own.ofState(state) orelse error.AskGeneric;
}

pub fn direct_type(state: *const State) error{AskGeneric}![]const u8 {
    return (try directState(state)).mutation_type.name();
}

pub fn direct_target(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    return (try directState(state)).target.get() orelse error.AskGeneric;
}

/// DOM §7.2 - MutationRecord.addedNodes
/// Returns the list of added nodes: made on this first read ([SameObject]:
/// the generated interface caches it) from the nodes the record holds.
pub fn get_addedNodes(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return makeList(instance, 0, getInternal(instance).added_count);
}

/// DOM §7.2 - MutationRecord.removedNodes
/// Returns the list of removed nodes, made as `addedNodes` is.
pub fn get_removedNodes(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance);
    return makeList(instance, internal.added_count, internal.added_count + internal.removed_count);
}

/// A static NodeList of the held nodes `from` up to `to`, which holds them
/// itself: the binding wraps it at once and ties it to this record both ways
/// ([SameObject]), and it belongs to its wrapper from then on.
fn makeList(record: *runtime.Instance, from: usize, to: usize) !*runtime.Instance {
    const internal = getInternal(record);
    const allocator = internal.more_nodes.allocator;
    const count = to - from;
    var fixed: [8]*runtime.Instance = undefined;
    const buffer = if (count <= fixed.len) fixed[0..count] else try allocator.alloc(*runtime.Instance, count);
    defer if (count > fixed.len) allocator.free(buffer);
    var len: usize = 0;
    for (from..to) |index| {
        // One with no platform object, or that a realm's end freed, is left
        // out.
        buffer[len] = internal.node(index) orelse continue;
        len += 1;
    }
    const list = try interfaces.NodeList.init(record.ctx.allocator, record.ctx);
    errdefer runtime.Instance.deinit(list);
    try dom.node_lists.setStatic(list, buffer[0..len]);
    return list;
}

/// DOM §7.2 - MutationRecord.previousSibling
/// Returns the previous sibling of added/removed nodes
pub fn get_previousSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return getInternal(instance).sibling_before.get();
}

/// DOM §7.2 - MutationRecord.nextSibling
/// Returns the next sibling of added/removed nodes
pub fn get_nextSibling(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return getInternal(instance).sibling_after.get();
}

/// The name of an "attributes" record's attribute; null for the other types.
fn attributeName(instance: *runtime.Instance) ?*const attribute_names.QualifiedName {
    const id = getInternal(instance).name orelse return null;
    return dom.element_data.Tables.of(runtime.BrowserScope.ofInstance(instance)).name(id);
}

/// DOM §7.2 - MutationRecord.attributeName
/// Returns the local name of the changed attribute (null if not attribute mutation)
pub fn get_attributeName(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const name = attributeName(instance) orelse return null;
    return .initInterned(name.local_name);
}

/// DOM §7.2 - MutationRecord.attributeNamespace
/// Returns the namespace of the changed attribute (null if not attribute mutation)
pub fn get_attributeNamespace(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const name = attributeName(instance) orelse return null;
    return .initInterned(name.namespace_uri orelse return null);
}

/// DOM §7.2 - MutationRecord.oldValue
/// Returns the old value (for attributes/characterData, null otherwise)
pub fn get_oldValue(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return switch (getInternal(instance).old_value) {
        .none => null,
        .value => |id| .initInterned(dom.element_data.Tables.of(runtime.BrowserScope.ofInstance(instance)).value(id)),
        .data => |data| .initInterned(data),
    };
}

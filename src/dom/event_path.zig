//! DOM 2.9 "dispatch", steps 4-6.11: build an event's path - the items
//! "append to an event path" makes, each with its shadow-adjusted target,
//! retargeted relatedTarget and touch targets and its three shadow-tree
//! booleans - and find the activation target and clearTargets on the way.
//! EventTarget's dispatch runs the rest (the invoke passes and steps 7-13).
//! The path is built into the dispatch's own `DispatchPath`
//! (dom.event_dispatch, "THE PATH IS THE DISPATCH'S"), which the event
//! points at from here until dispatch step 9.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-event-dispatch
//!
//! THE WALK. The standard walks "get the parent" from the target and tests,
//! for every parent, whether "target's root is a shadow-including inclusive
//! ancestor of parent" (step 6.9.6). Blink and WebKit answer that from a
//! TreeScope pointer every node carries (EventPath::CalculatePath and
//! CalculateAdjustedTargets; EventPath::buildPath). A Crane node has none -
//! its root is a walk up its parent chain - so this walk recovers the tree
//! scopes from the moves it makes. "Get the parent" moves in one of three
//! ways:
//!
//!   (a) a node to its parent, in the same tree;
//!   (b) an assigned slottable to its assigned slot - a slot in the shadow
//!       tree of the slottable's parent, so one tree deeper;
//!   (c) a shadow root to its host - back to the tree the walk entered that
//!       shadow tree from.
//!
//! `depth` counts (b) moves less (c) moves since dispatch's `target` was last
//! set. Neither (a) nor (b) ever leaves the shadow-including inclusive
//! descendants of the scope the walk is in, and a (c) at depth > 0 returns to
//! a scope the walk was in before. So the walk is outside target's root's
//! shadow-including inclusive descendants exactly when it takes a (c) at
//! depth 0 - leaving target's own tree for its root's host - and step 6.9.6
//! is false exactly there (6.9.7 and 6.9.8 run only there). The Zig test
//! tests/dom/ev1_event_path_differential_test.zig pins this against a
//! literal implementation of the steps, one root walk per step, over
//! thousands of random trees.
//!
//! The same counting answers the item booleans without walking to roots:
//! an item appended at depth > 0 is in a shadow tree (the walk entered its
//! tree through a slot). The depth-0 tree's kind is known when the walk
//! reaches its root (it takes a (c) from it, or ends there), and if that
//! root is a shadow root, every item since that tree's first one is in a
//! shadow tree - in it, or deeper. And retargeting against a parent depends
//! only on the parent's root, so relatedTarget and the touch targets are
//! retargeted only when a move changes the tree: (b), (c) and the Window.
//! A path with no shadow root does one retarget for a null relatedTarget
//! and nothing else.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const interfaces = @import("interfaces");

const NodeBase = @import("node_base.zig").NodeBase;
const event_dispatch = @import("event_dispatch.zig");
const EventState = event_dispatch.EventState;
const DispatchPath = event_dispatch.DispatchPath;
const retarget = @import("retarget.zig");
const slot_helpers = @import("slot_helpers.zig");
const activation = @import("activation.zig");
const indexeddb = @import("indexeddb.zig");
const instance_bridge = @import("instance_bridge.zig");
const event_listener_types = @import("event_listener_types.zig");
const inspector_probes = @import("inspector_probes.zig");
const shadow_hosts = @import("shadow_hosts.zig");

/// The pending DOM.distributedNodesUpdated of `host`'s shadow tree, open or
/// closed (Blink's AssignedSlot asks any root, unlike the script-facing
/// AssignedSlotForBinding), sent to the DevTools DOM agents now.
noinline fn flushSlotsOfHost(host: *NodeBase) void {
    const host_instance = retarget.instanceOf(host) orelse return;
    const shadow_root = shadow_hosts.rootForHost(host_instance) orelse return;
    inspector_probes.flushSlotDistribution(shadow_root, false);
}

/// What the path depends on besides the target and the event's state.
pub const Input = struct {
    /// The event's type: Document's get the parent returns null for "load".
    event_type: []const u8,
    /// The event's composed flag: a shadow root's get the parent returns
    /// null for an event without it at the root of its target.
    composed: bool,
    /// The event's bubbles attribute (step 6.9.6.1).
    bubbles: bool,
    /// Non-null exactly when the event is an activation event (step 6.4: a
    /// MouseEvent whose type is "click"): the activation behaviour an
    /// EventTarget has, or null - dom.activation.of.
    activation_of: ?*const fn (target: *runtime.Instance) ?activation.Behavior = null,
    /// What the path of nearly no event needs: one question for all of it.
    special: ?*const Special = null,
};

/// What a dispatch may say of its path beside.
pub const Special = union(enum) {
    /// DOM dispatch step 5's targetOverride when "legacy target override
    /// flag" is set: the target Window's associated Document (HTML sets the
    /// flag for the Window's load, pageshow, pagehide and unload). The
    /// flag unset makes targetOverride the target itself.
    target_override: *runtime.Instance,
    /// The way up ends below the first parent of which this says yes, and that one and what is above it hear nothing: a press on a disabled control
    /// (dom.fire_event.dispatchTrustedUpTo).
    ends_below: *const fn (parent: *runtime.Instance) bool,
};

/// An activation target and its behaviour.
pub const ActivationTarget = struct {
    target: *runtime.Instance,
    behavior: activation.Behavior,
};

/// What steps 3-6.11 leave besides the path.
pub const Result = struct {
    /// activationTarget (steps 3, 6.5, 6.9.6.1, 6.9.8.2).
    activation_target: ?ActivationTarget = null,
    /// clearTargets (steps 5, 6.10-6.11).
    clear_targets: bool = false,
    /// The index of the path's last item with a non-null shadow-adjusted
    /// target: the last one the bubbling pass visits for an event that does
    /// not bubble (step 6.14).
    last_target_index: u32 = 0,
};

/// The three kinds of move "get the parent" makes (see THE WALK), and the
/// moves out of the node trees: to the Window, and between the non-node
/// targets IndexedDB chains.
const Move = enum { tree, slot, host, window, other };

const Parent = struct {
    instance: *runtime.Instance,
    node: ?*NodeBase,
    move: Move,
};

/// The walk's state between steps.
const Walk = struct {
    state: *EventState,
    /// The dispatch's path, which the steps append to.
    path: *DispatchPath,
    input: Input,
    /// The relatedTarget the event had when dispatch began.
    event_related: ?*runtime.Instance,
    /// Dispatch's `relatedTarget`, retargeted against the current parent.
    related: ?*runtime.Instance,
    /// Dispatch's `touchTargets`, retargeted against the current parent:
    /// a run of the path's `touch_targets` (`PathItem.touch_start`), which
    /// every item appended until the next retargeting shares. Empty for
    /// every event but a TouchEvent.
    touch_start: u32 = 0,
    /// Dispatch's `target`.
    target: *runtime.Instance,
    /// (b) moves less (c) moves since `target` was last set.
    depth: usize = 0,
    /// Index of the first item of the depth-0 tree, whose kind is not yet
    /// known.
    scope_start: usize = 0,
    /// Whether 6.9.8 has run: until it has, the depth-0 tree is the target's
    /// own, whose root is the root of path[0]'s invocation target.
    left_target_tree: bool = false,
    result: Result = .{},

    /// "Append to an event path" with event, invocationTarget,
    /// shadowAdjustedTarget, relatedTarget, touchTargets and
    /// slotInClosedTree. invocation-target-in-shadow-tree is known here for
    /// an item deeper than the depth-0 tree, and filled in for the depth-0
    /// tree's items once its root is reached (`resolveScope`).
    ///
    /// `shadow_adjusted` says whether shadowAdjustedTarget is non-null: it
    /// is then dispatch's `target` (`self.target`) - steps 6.3 and 6.9.8.3
    /// pass nothing else (targetOverride, for step 6.3, is written by
    /// `build`).
    inline fn append(self: *Walk, invocation_target: *runtime.Instance, node: ?*NodeBase, shadow_adjusted: bool, slot_in_closed_tree: bool) !void {
        // Steps 1-2: invocationTargetInShadowTree - "invocationTarget is a
        // node and its root is a shadow root".
        const in_shadow_tree = node != null and self.depth > 0;
        // Steps 3-4: rootOfClosedTree - "invocationTarget is a shadow root
        // whose mode is closed". Only a node with no parent can be one.
        const root_of_closed_tree = if (node) |n| n.parent_node == null and retarget.isShadowRoot(n) and retarget.isClosed(n) else false;
        // Step 5.
        const item = try self.path.addOne();
        item.* = .{
            .invocation_target = invocation_target,
            .related_target = self.related,
            .target = self.target,
            .invocation_node = node,
            .touch_start = self.touch_start,
            .has_shadow_adjusted_target = shadow_adjusted,
            .invocation_target_in_shadow_tree = in_shadow_tree,
            .root_of_closed_tree = root_of_closed_tree,
            .slot_in_closed_tree = slot_in_closed_tree,
        };
    }

    /// The depth-0 tree's root `root` has been reached: if it is a shadow
    /// root, every item since the tree's first is in a shadow tree.
    fn resolveScope(self: *Walk, root: *NodeBase) callconv(hot) void {
        if (!retarget.isShadowRoot(root)) return;
        for (self.path.items()[self.scope_start..]) |*item| item.invocation_target_in_shadow_tree = true;
    }

    /// Steps 6.9.3-6.9.5 when a move changes the tree: relatedTarget and the
    /// touch targets, retargeted against `parent`.
    fn retargetAgainst(self: *Walk, parent: *runtime.Instance) !void {
        self.related = retarget.retargetAgainst(self.event_related, parent);
        const touch = self.state.touch_target_list.toSlice();
        if (touch.len == 0) return;
        // A new run of the path's touch targets; the items appended so far
        // keep theirs.
        const targets = &self.path.touch_targets;
        try targets.ensureUnusedCapacity(self.path.allocator, touch.len);
        self.touch_start = @intCast(targets.len);
        self.path.touch_count = @intCast(touch.len);
        for (touch) |touch_target| {
            // The path's reference on it is taken with the items' own, once
            // the path is built (`DispatchPath.hold`).
            targets.appendAssumeCapacity(.{ .target = retarget.retargetAgainst(touch_target, parent).? });
        }
    }

    /// "Get the parent" for the last item's invocation target, `instance`
    /// (`node` its node, or null for an EventTarget that is not one).
    fn parentOf(self: *Walk, instance: *runtime.Instance, node: ?*NodeBase) ?Parent {
        const n = node orelse {
            // An EventTarget that is not a node: a Window's get the parent
            // returns null (the default), and IndexedDB's request ->
            // transaction -> connection chain is its own (IndexedDB 2.7-2.8).
            const parent = indexeddb.getTheParent(instance) orelse return null;
            return .{ .instance = parent, .node = null, .move = .other };
        };
        if (n.parent_node) |parent| {
            // A node's get the parent: "the node's assigned slot, if node is
            // assigned; otherwise node's parent". Only a child of a shadow
            // host can be assigned (find a slot looks in the parent's shadow
            // root), so a tree with no shadow host tests one bit per node.
            if (parent.is_shadow_host and slot_helpers.isSlottable(n)) {
                // A DevTools DOM agent hears the host's pending slot changes
                // now, before any listener on the path runs: Blink's
                // EventPath::CalculatePath asks AssignedSlot() of each child
                // of a shadow host (core/dom/events/event_path.cc), whose
                // RecalcAssignment of a dirty assignment fires
                // probe::DidPerformSlotDistribution (flat_tree_traversal.cc;
                // cdpd1 D4, lane loop1). One acquire load with no agent.
                if (inspector_probes.active()) flushSlotsOfHost(parent);
                if (slot_helpers.slottable(n)) |slottable| {
                    if (slottable.state.assignedSlot()) |slot| {
                        const slot_instance = retarget.instanceOf(slot) orelse return null;
                        return .{ .instance = slot_instance, .node = slot, .move = .slot };
                    }
                }
            }
            const parent_instance = retarget.instanceOf(parent) orelse return null;
            return .{ .instance = parent_instance, .node = parent, .move = .tree };
        }
        // `n` is a root. At depth 0 it is the depth-0 tree's.
        if (self.depth == 0) self.resolveScope(n);
        if (retarget.isShadowRoot(n)) {
            // A shadow root's get the parent: null "if event's composed flag
            // is unset and shadow root is the root of event's path's first
            // event path item's invocation target; otherwise shadow root's
            // host". At depth 0 before 6.9.8 has run, the walk is in the
            // target's own tree, so `n` is that root.
            if (!self.input.composed and self.depth == 0 and !self.left_target_tree) return null;
            const host = retarget.hostOf(n) orelse return null;
            const host_instance = retarget.instanceOf(host) orelse return null;
            return .{ .instance = host_instance, .node = host, .move = .host };
        }
        if (n.node_type == NodeBase.DOCUMENT_NODE) {
            // HTML's Document get the parent: null if event's type is "load"
            // or the document has no browsing context; otherwise its relevant
            // global object. No browsing context means no defaultView.
            if (std.mem.eql(u8, self.input.event_type, "load")) return null;
            const window = (interfaces.Document.get_defaultView(instance) catch null) orelse return null;
            return .{ .instance = window, .node = null, .move = .window };
        }
        return null;
    }

    /// Step 6.9.6.1 / 6.9.8.2's activation test for `candidate`.
    fn activationOf(self: *const Walk, candidate: *runtime.Instance) ?ActivationTarget {
        const of = self.input.activation_of orelse return null;
        const behavior = of(candidate) orelse return null;
        return .{ .target = candidate, .behavior = behavior };
    }
};

/// Whether an event of `event_type` fired at `target` may find a listener: whether a target on the path it would take holds one of
/// that type. What the user agent fires for nobody it need not make (dom.fire_event `fire`).
///
/// No is exact. Yes may be wrong, where the walk asks less than `build` does: at a shadow host, any of whose children may be
/// assigned to a slot in a tree of its own, and at a shadow root that an event with its composed flag unset does not leave.
pub fn mayBeHeard(target: *runtime.Instance, event_type: []const u8) bool {
    return mayHear(target, &.of(event_type));
}

/// `mayBeHeard` for a type that is looked up already.
pub fn mayHear(target: *runtime.Instance, event_type: *const event_listener_types.Key) bool {
    return mayMeet(target, event_type, .hears);
}

/// Whether a listener on the way of such an event may cancel it: one whose passive is false (DOM 2.8 "Observing event listeners"). No and
/// yes are as `mayBeHeard`'s.
pub fn mayBeCanceled(target: *runtime.Instance, event_type: *const event_listener_types.Key) bool {
    return mayMeet(target, event_type, .blocks);
}

/// Whether one of the targets that an event of `event_type` at `target` comes by answers yes to `question` (event_listener_types).
inline fn mayMeet(target: *runtime.Instance, event_type: *const event_listener_types.Key, comptime question: enum { hears, blocks }) bool {
    const hears = switch (question) {
        .hears => event_listener_types.hears,
        .blocks => event_listener_types.blocks,
    };
    // A target that is no node has no parent, but for IndexedDB's chain.
    var node = instance_bridge.getNodeBase(@ptrCast(target)) orelse return hears(target, event_type) or indexeddb.getTheParent(target) != null;
    while (true) {
        if (node.hasEventListenerBlock() and hears(node.instance(), event_type)) return true;
        if (node.parent_node) |parent| {
            if (parent.is_shadow_host) return true;
            node = parent;
        } else if (retarget.isShadowRoot(node)) {
            node = retarget.hostOf(node) orelse return false;
        } else break;
    }
    // A load goes no further than its document (`Walk.parentOf`).
    if (node.node_type != NodeBase.DOCUMENT_NODE or event_type.isOneOf(&.{"load"})) return false;
    const window = (interfaces.Document.get_defaultView(node.instance()) catch null) orelse return false;
    return hears(window, event_type);
}

/// Dispatch steps 4-6.11 for `target`: build the event's path into `path`
/// - the dispatch's own, empty on entry, which `state` points at from here
/// until dispatch step 9 (`EventState.clearPath`, before `path`'s frame
/// ends) - and return activationTarget, clearTargets and which item is the
/// last with a shadow-adjusted target. Nothing is held yet: the dispatcher
/// holds the path (`DispatchPath.hold`) before anything runs. On error the
/// path keeps what was appended; dispatch's end empties it.
pub fn build(state: *EventState, path: *DispatchPath, target: *runtime.Instance, input: Input) error{OutOfMemory}!Result {
    invariant.assert(state.path == null and path.len == 0, @src());
    state.path = path;
    const target_node = retarget.nodeOf(target);

    var walk: Walk = .{
        .state = state,
        .path = path,
        .input = input,
        .event_related = state.related_target,
        .related = null,
        .target = target,
    };

    // Step 4: "Let relatedTarget be the result of retargeting event's
    // relatedTarget against target" - and steps 6.1-6.2's touchTargets,
    // retargeted against target too (nothing observes their order).
    try @call(.always_inline, Walk.retargetAgainst, .{ &walk, target });

    // Step 6: "If target is not relatedTarget or target is event's
    // relatedTarget". Otherwise the path stays empty: no listener runs.
    if (target == walk.related and target != walk.event_related) return .{};

    // Step 5: "Let targetOverride be target, if legacy target override flag
    // is not given, and target's associated Document otherwise" - HTML's,
    // for the Window's load and page transition events (`Special`).
    // Step 6.3: "Append to an event path with event, target, targetOverride,
    // relatedTarget, touchTargets, and false."
    try walk.append(target, target_node, true, false);
    // Invoke steps 1-3 read the struct's recorded target - the last
    // shadow-adjusted target at or before it, here targetOverride itself.
    // Not an invocation target, so not held by the path: its dispatcher
    // holds it (EventTarget's dispatchTrustedLegacyTargetOverride).
    if (input.special) |special| switch (special.*) {
        .target_override => |override| path.items()[0].target = override,
        .ends_below => |ends| {
            // (By a copy: `walk`, which nobody else has the address of, stays in registers.)
            var own = walk;
            return climbUpTo(&own, target, target_node, ends);
        },
    };

    // Steps 6.4-6.5: isActivationEvent (activation_of non-null), and the
    // target itself as activationTarget.
    walk.result.activation_target = @call(.always_inline, Walk.activationOf, .{ &walk, target });
    return climb(&walk, target, target_node, false, undefined);
}

/// Steps 6.4 to 6.11 for `Special.ends_below`, apart: no other event asks each parent, nor finds a function of the walk outside of its loop.
noinline fn climbUpTo(walk: *Walk, target: *runtime.Instance, target_node: ?*NodeBase, ends: *const fn (parent: *runtime.Instance) bool) error{OutOfMemory}!Result {
    walk.result.activation_target = walk.activationOf(target);
    return climb(walk, target, target_node, true, ends);
}

/// Steps 6.6 to 6.11 from `target` on, whose item is the path's first. `may_end`: `Special.ends_below`, which is `ends`.
fn climb(walk: *Walk, target: *runtime.Instance, target_node: ?*NodeBase, comptime may_end: bool, ends: *const fn (parent: *runtime.Instance) bool) callconv(hot) error{OutOfMemory}!Result {
    const path = walk.path;
    // The loop that every event takes has the walk's functions in it, whoever else calls them.
    const how: std.builtin.CallModifier = if (may_end) .auto else .always_inline;
    // Steps 6.6-6.7: slottable and slotInClosedTree are the (b) move: a
    // parent reached from an assigned slottable is its slot.
    // Step 6.8: "Let parent be the result of invoking target's get the
    // parent with event."
    var current: *runtime.Instance = target;
    var current_node: ?*NodeBase = target_node;

    // Step 6.9: "While parent is non-null".
    while (@call(how, Walk.parentOf, .{ walk, current, current_node })) |parent| {
        if (may_end and ends(parent.instance)) {
            // The root of the tree that the way up is in is not come to: what kind it is, the items ask all the same.
            if (retarget.nodeOf(walk.target)) |node| walk.resolveScope(retarget.rootOf(node));
            break;
        }
        var slot_in_closed_tree = false;
        switch (parent.move) {
            .tree => {},
            .slot => {
                // Step 6.9.1: the previous node was an assigned slottable and
                // parent is its slot: "If parent's root is a shadow root whose
                // mode is closed, then set slotInClosedTree to true."
                const slot_root = retarget.rootOf(parent.node.?);
                slot_in_closed_tree = retarget.isShadowRoot(slot_root) and retarget.isClosed(slot_root);
                // Steps 6.9.3-6.9.5 in the slot's tree.
                try @call(how, Walk.retargetAgainst, .{ walk, parent.instance });
            },
            .host, .window => try @call(how, Walk.retargetAgainst, .{ walk, parent.instance }),
            // retarget against an object that is not a node depends on
            // nothing but that: the values the last move left hold.
            .other => {},
        }

        // Step 6.9.6: "If parent is a Window object, or parent is a node and
        // target's root is a shadow-including inclusive ancestor of parent"
        // - false exactly for a (c) move at depth 0 (THE WALK).
        //
        // An IndexedDB parent is neither, and read literally 6.9.8 would make
        // each one its own AT_TARGET target. Golden rule 2: the browsers
        // append it like a Window and keep the request as the target -
        // WebKit's EventPath(std::span<EventTarget* const>) gives every
        // context the first target (Source/WebCore/dom/EventPath.cpp), and
        // Blink's IDBEventDispatcher::Dispatch sets only the current target
        // as it walks request, transaction and database
        // (crane/ev1-idb-target-stays-request.html).
        const leaves_target_tree = parent.move == .host and walk.depth == 0;
        if (!leaves_target_tree) {
            if (parent.move == .slot) walk.depth += 1;
            if (parent.move == .host) walk.depth -= 1;
            // Step 6.9.6.1.
            if (walk.input.bubbles and walk.result.activation_target == null) {
                walk.result.activation_target = @call(how, Walk.activationOf, .{ walk, parent.instance });
            }
            // Step 6.9.6.2: "Append to an event path with event, parent,
            // null, relatedTarget, touchTargets, and slotInClosedTree."
            try walk.append(parent.instance, parent.node, false, slot_in_closed_tree);
        } else if (parent.instance == walk.related) {
            // Step 6.9.7: "Otherwise, if parent is relatedTarget, then set
            // parent to null."
            break;
        } else {
            // Step 6.9.8.1: "Set target to parent." The host's tree is the
            // new depth-0 tree, its kind not known yet.
            walk.target = parent.instance;
            walk.left_target_tree = true;
            walk.scope_start = path.len;
            walk.result.last_target_index = path.len;
            // Step 6.9.8.2.
            if (walk.result.activation_target == null) {
                walk.result.activation_target = @call(how, Walk.activationOf, .{ walk, parent.instance });
            }
            // Step 6.9.8.3: "Append to an event path with event, parent,
            // target, relatedTarget, touchTargets, and slotInClosedTree."
            try walk.append(parent.instance, parent.node, true, slot_in_closed_tree);
        }

        // Step 6.9.9: "If parent is non-null, then set parent to the result
        // of invoking parent's get the parent with event." Step 6.9.10:
        // slotInClosedTree is per iteration.
        current = parent.instance;
        current_node = parent.node;
    }

    // Steps 6.10-6.11: clearTargets, if clearTargetsItem's shadow-adjusted
    // target, relatedTarget or a touch target is a node whose root is a
    // shadow root. The shadow-adjusted target of an item that has one is its
    // invocation target.
    const item = &path.constItems()[walk.result.last_target_index];
    walk.result.clear_targets = item.invocation_target_in_shadow_tree or
        inShadowTree(item.related_target) or
        for (path.touchTargetsOf(item)) |touch_target| {
            if (inShadowTree(touch_target)) break true;
        } else false;
    return walk.result;
}

/// Whether `target` is a node whose root is a shadow root.
fn inShadowTree(target: ?*runtime.Instance) bool {
    const instance = target orelse return false;
    const node = retarget.nodeOf(instance) orelse return false;
    return retarget.isShadowRoot(retarget.rootOf(node));
}

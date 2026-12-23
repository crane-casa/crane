//! Implementation for HTMLSlotElement interface
//!
//! Spec: https://html.spec.whatwg.org/multipage/scripting.html#the-slot-element
//!
//! A slot element is a DOM slot (DOM 4.2.2.1): it has a name, assigned
//! nodes and - HTML - manually assigned nodes. Their state is a
//! `dom.slot_helpers.SlotState`, kept here and handed to the slot algorithms
//! (dom.shadow_dom_algorithms) through `dom.slot_helpers`.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const HTMLSlotElement = interfaces.HTMLSlotElement;

pub const State = HTMLSlotElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// The slot's DOM state: its name, assigned nodes and manually assigned
/// nodes.
pub const InternalState = struct {
    /// The slot's own steps, dispatched by kind (dom.node_steps). A copy has its source's name from its birth (`initOwn`).
    pub const node_steps: dom.node_steps.Steps = .{ .attribute_changed = .of(Stepped, attributeChangeSteps), .copies_are_born_changed = true };

    /// Nothing before one of its lists has memory (dom.plain_teardown). A slot whose slotchange is still pending, which
    /// `deinitOwn` takes out of the signal slots, is held by them (mutation_observer_algorithms.SignalSlot).
    pub const plain_teardown: dom.plain_teardown.Level = .{ .nothing_until_marked = @offsetOf(InternalState, "slot") + dom.slot_helpers.SlotState.owns_at };

    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    slot: dom.slot_helpers.SlotState,

    pub fn init(satellite: std.mem.Allocator) InternalState {
        return .{ .slot = .init(satellite) };
    }

    pub fn deinit(self: *InternalState) void {
        self.slot.deinit();
    }
};

const utils = @import("webidl").utils;
const Registry = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Registry.get(instance);
}

/// The hooks this type owns (src/dom), installed once, at process start, by
/// crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // The slot algorithms read a slot's state through `dom.slot_helpers`.
    dom.slot_helpers.install(.{ .slot_state = &slotStateOf });
    // DOM 4.2.2.1: "Use these attribute change steps to update a slot's
    // name" - for an HTML slot element, the steps Element runs for its type.
    dom.attribute_change_steps.install("slot", InternalState.node_steps.attribute_changed.?);
    // A slot removed from its tree while script held no wrapper of it is an
    // orphan nothing deinits before the browser ends, and its SlotState owns
    // memory of its own (both node lists).
    dom.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// `dom.teardown_sweeps`: free the state of every slot no exit reached -
/// e.g. the slot attachShadow step 4.3 removes from a declarative shadow root.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Registry.deinitAllAndClear(scope);
}

/// `dom.slot_helpers`: the slot's state. Asked only of a live HTMLSlotElement (`ownSlotState` compared its vtable), and four
/// times for each slot that comes or goes, so its State is taken as what it is.
fn slotStateOf(instance: *runtime.Instance) ?*dom.slot_helpers.SlotState {
    const internal = Registry.ofState(@ptrCast(@alignCast(instance.state)));
    if (@import("builtin").mode == .debug) @import("invariant").assert(internal == getInternal(instance), @src());
    return &@constCast(internal orelse return null).slot;
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { name };

/// DOM 4.2.2.1: the attribute change steps that update a slot's name, "if
/// element is a slot, localName is name, and namespace is null".
fn attributeChangeSteps(element: *runtime.Instance, _: Stepped, _: ?[]const u8, _: ?[]const u8) void {
    dom.shadow_dom_algorithms.slotNameChanged(element);
}

/// HTMLSlotElement's own construction steps: the generated chain runs
/// HTMLElement's first. "Clone a node" makes a slot's copy from it too
/// (dom.node_copy): with a state of its own, and the source's name, whose text
/// the attribute they share holds.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    const internal = Registry.createFor(StateType, instance);
    internal.* = .init(runtime.satelliteAllocatorOf(instance));
    if (comptime @hasField(@TypeOf(args), "copied")) if (getInternal(args.copied.source.instance())) |source| {
        internal.slot.name = source.slot.name;
    };
}

/// HTMLSlotElement's own teardown: the generated chain runs HTMLElement's after
/// it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    // A slot whose slotchange is still pending leaves the agent's signal
    // slots, so that notify cannot reach a freed slot.
    dom.mutation_observer_algorithms.forgetSlot(instance);
    if (Registry.get(instance)) |internal| internal.deinit();
    Registry.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// The nodes as a sequence<Node> (or sequence<Element>) for script, made in
/// the current realm.
fn sequenceOf(instance: *runtime.Instance, nodes: []const *runtime.Instance) !runtime.JSValue {
    const realm = engine.currentRealm() orelse instance.ctx;
    const array = try engine.createSequenceOfPlatformObjects(realm, nodes);
    return array.take();
}

/// HTML assignedNodes(options): "If options["flatten"] is false, then return
/// this's assigned nodes. Return the result of finding flattened slottables
/// with this."
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assignednodes
pub fn call_assignedNodes(instance: *runtime.Instance, options: webidl.Opt(dictionaries.AssignedNodesOptions)) anyerror!runtime.JSValue {
    const flatten = if (options.was_passed) options.value.flatten orelse false else false;
    // Blink recalculates lazy slot distribution on assignedNodes() (lane cdpd1
    // D4): flush pending CDP DOM.distributedNodesUpdated synchronously (one
    // acquire load when no DevTools DOM agent is enabled).
    if (dom.inspector_probes.active()) dom.inspector_probes.flushSlotDistribution(instance, flatten);
    const allocator = instance.ctx.allocator;
    const nodes = try dom.shadow_dom_algorithms.assignedNodes(allocator, instance, flatten, false);
    defer allocator.free(nodes);
    return sequenceOf(instance, nodes);
}

/// HTML assignedElements(options): assignedNodes(options), "filtered to
/// contain only Element nodes".
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assignedelements
pub fn call_assignedElements(instance: *runtime.Instance, options: webidl.Opt(dictionaries.AssignedNodesOptions)) anyerror!runtime.JSValue {
    const flatten = if (options.was_passed) options.value.flatten orelse false else false;
    // Blink recalculates lazy slot distribution on assignedElements() (D4).
    if (dom.inspector_probes.active()) dom.inspector_probes.flushSlotDistribution(instance, flatten);
    const allocator = instance.ctx.allocator;
    const nodes = try dom.shadow_dom_algorithms.assignedNodes(allocator, instance, flatten, true);
    defer allocator.free(nodes);
    return sequenceOf(instance, nodes);
}

/// HTML assign(...nodes): set this's manually assigned nodes.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-slot-assign
pub fn call_assign(instance: *runtime.Instance, nodes: []const typedefs.ElementOrText) anyerror!void {
    const allocator = instance.ctx.allocator;
    // Each argument is `(Element or Text)`, converted by the binding (WebIDL
    // 3.2.25: a platform object implementing Element or Text, else a
    // TypeError).
    const converted = try allocator.alloc(*runtime.Instance, nodes.len);
    defer allocator.free(converted);
    for (nodes, converted) |node, *out| {
        out.* = switch (node) {
            inline else => |object| object,
        };
    }
    try dom.shadow_dom_algorithms.assign(allocator, instance, converted);
}

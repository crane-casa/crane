//! Implementation for StaticRange interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-staticrange
//! WHATWG DOM Standard §5
//!
//! A StaticRange is a range that does not update when the node tree mutates.
//! This makes it more efficient for one-time range operations.
//! It extends AbstractRange.
//!
//! NOTE: StaticRange has no OWN attributes in WebIDL (inherits all from AbstractRange).
//! It keeps its boundary points itself, in a block its State points at.
//!
//! Migrated from: webidl/src/dom/StaticRange.zig

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const StaticRange = interfaces.StaticRange;
const AbstractRange = interfaces.AbstractRange;
const range_boundaries = @import("dom").range_boundaries;
const node_holds = @import("dom").node_holds;
const engine = @import("engine");

pub const State = StaticRange.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    InvalidNodeTypeError,
    OutOfMemory,
};

/// Internal state for StaticRange implementation
/// Stores boundary points that don't update when tree mutates
///
/// The range keeps both containers for as long as it lives: Blink's
/// StaticRange traces Member<Node> start_container_ and end_container_
/// (third_party/blink/renderer/core/dom/static_range.h), WebKit's holds
/// Ref<Node>. As bare pointers, a container script let go was freed by the
/// next collection and the range answered from its freed slot
/// (crane/ed-static-range-gc.html). Each is a counted reference named to the
/// collector (`traceHeldNodes`; GitHub #785): it was an edge from the range's
/// wrapper.
pub const InternalState = struct {
    /// Start boundary point - node
    start_container: ?*runtime.Instance,
    /// Start boundary point - offset
    start_offset: u32,
    /// End boundary point - node
    end_container: ?*runtime.Instance,
    /// End boundary point - offset
    end_offset: u32,
    /// One counted reference on each container, WebKit's StaticRange's
    /// `Ref<Node>` start and end containers (Source/WebCore/dom/
    /// StaticRange.h).
    start_hold: node_holds.NodeMemberHold = .{},
    end_hold: node_holds.NodeMemberHold = .{},

    pub fn init() InternalState {
        return .{
            .start_container = null,
            .start_offset = 0,
            .end_container = null,
            .end_offset = 0,
        };
    }

    /// VTable.trace_held_nodes: what the range's wrapper keeps, its two
    /// containers.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = getInternal(instance) orelse return;
        internal.start_hold.trace(tracer);
        internal.end_hold.trace(tracer);
    }
};

/// The edges an engine that traces no held node keeps in the holds' place
/// (node_holds.NodeMemberHold).
const start_slot: engine.TracedSlot = .{ .name = "startContainer" };
const end_slot: engine.TracedSlot = .{ .name = "endContainer" };

/// This StaticRange's state, or null when `instance` is none: the brand check,
/// as Range's (`boundariesOf` answers for every AbstractRange).
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// This kind of range's answer to AbstractRange's boundary-point getters.
fn boundariesOf(range: *runtime.Instance) ?range_boundaries.Boundaries {
    const internal = getInternal(range) orelse return null;
    return .{
        .start_container = internal.start_container orelse return null,
        .start_offset = internal.start_offset,
        .end_container = internal.end_container orelse return null,
        .end_offset = internal.end_offset,
    };
}

/// Let go of the containers, and give the state's block back to the arena.
fn removeInternal(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    internal.start_hold.release(instance, start_slot);
    internal.end_hold.release(instance, end_slot);
    runtime.arenaOf(instance).destroy(InternalState, internal);
    state.own._internal = null;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    range_boundaries.install(&boundariesOf);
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

    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = InternalState.init();
    instance.getState(State).own._internal = internal;

    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // Remove from our internal storage
    removeInternal(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// DOM §5 - new StaticRange(init)
///
/// Steps:
/// 1. If init["startContainer"] or init["endContainer"] is a DocumentType or Attr node,
///    then throw an "InvalidNodeTypeError" DOMException.
/// 2. Set this's start to (init["startContainer"], init["startOffset"])
///    and end to (init["endContainer"], init["endOffset"]).
pub fn call_constructor(instance: *runtime.Instance, init_data: dictionaries.StaticRangeInit) !void {
    // The generated constructor made `instance` (WebIDL 3.7.1 step 1.8)
    // and frees it whole when a step fails (lane ctor1).
    // Step 1: Check for invalid node types (DocumentType=10, Attr=2)
    // The dictionary's Node members arrive converted, as Instances.
    const start_instance: *runtime.Instance = init_data.startContainer;
    const end_instance: *runtime.Instance = init_data.endContainer;

    if (interfaces.Node.get_nodeType(start_instance) catch null) |nt| {
        if (nt == interfaces.Node.get_DOCUMENT_TYPE_NODE() or nt == interfaces.Node.get_ATTRIBUTE_NODE()) {
            return error.InvalidNodeTypeError;
        }
    }

    if (interfaces.Node.get_nodeType(end_instance) catch null) |nt| {
        if (nt == interfaces.Node.get_DOCUMENT_TYPE_NODE() or nt == interfaces.Node.get_ATTRIBUTE_NODE()) {
            return error.InvalidNodeTypeError;
        }
    }

    // Step 2: Set start and end boundary points
    try setStart(instance, start_instance, init_data.startOffset);
    try setEnd(instance, end_instance, init_data.endOffset);
}

// =============================================================================
// Setters for boundary points (used by Selection and other code)
// =============================================================================

/// Set the start boundary point; the range keeps its container.
pub fn setStart(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.start_container = node;
    internal.start_offset = offset;
    internal.start_hold.set(instance, node, start_slot);
}

/// Set the end boundary point; the range keeps its container.
pub fn setEnd(instance: *runtime.Instance, node: *runtime.Instance, offset: u32) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.end_container = node;
    internal.end_offset = offset;
    internal.end_hold.set(instance, node, end_slot);
}

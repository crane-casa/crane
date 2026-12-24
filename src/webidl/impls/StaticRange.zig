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
//! It keeps its boundary points itself, in its State.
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
const dom = @import("dom");
const NodeBase = dom.NodeBase;
const NodeMemberHold = dom.node_holds.NodeMemberHold;
const range_boundaries = dom.range_boundaries;
const engine = @import("engine");

pub const State = StaticRange.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    InvalidNodeTypeError,
    OutOfMemory,
};

/// The two boundary points, which stay what they were when the tree changes.
///
/// The range keeps both containers for as long as it lives: Blink's
/// StaticRange traces Member<Node> start_container_ and end_container_
/// (third_party/blink/renderer/core/dom/static_range.h), WebKit's holds
/// Ref<Node> (Source/WebCore/dom/StaticRange.h). As bare pointers, a container
/// script let go was freed by the next collection and the range answered from
/// its freed slot (crane/ed-static-range-gc.html). Each is a counted reference
/// named to the collector (`traceHeldNodes`; GitHub #785).
pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    start_offset: u32 = 0,
    end_offset: u32 = 0,
    /// The two containers; null only before the constructor gave them.
    start_hold: NodeMemberHold = .{},
    end_hold: NodeMemberHold = .{},

    /// VTable.trace_held_nodes: what the range's wrapper keeps, its two
    /// containers.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = getInternal(instance) orelse return;
        internal.start_hold.trace(tracer);
        internal.end_hold.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: its two holds and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "start_offset", "end_offset", "start_hold", "end_hold" });
        }
        return NodeMemberHold.may_end_plainly;
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void {
        const self: *InternalState = &state._embedded;
        self.start_hold.letBothGo(&self.end_hold, queue);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The edges an engine that traces no held node keeps in the holds' place
/// (node_holds.NodeMemberHold).
const start_slot: engine.TracedSlot = .{ .name = "startContainer" };
const end_slot: engine.TracedSlot = .{ .name = "endContainer" };

/// This StaticRange's state, or null when `instance` is none: the brand check,
/// as Range's (`boundariesOf` answers for every AbstractRange).
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// This kind of range's answer to AbstractRange's boundary-point getters.
fn boundariesOf(range: *runtime.Instance) ?range_boundaries.Boundaries {
    const internal = getInternal(range) orelse return null;
    return .{
        .start_container = internal.start_hold.hold.node orelse return null,
        .start_offset = internal.start_offset,
        .end_container = internal.end_hold.hold.node orelse return null,
        .end_offset = internal.end_offset,
    };
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    range_boundaries.install(&boundariesOf);
}

/// Construction (the generated chain made the object): a range with no boundary point yet.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// StaticRange's own teardown: its containers.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.start_hold.release(instance, start_slot);
    internal.end_hold.release(instance, end_slot);
    Own.remove(instance);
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
    // The dictionary's Node members arrive converted, as Instances.
    const start = dom.node_base.ofState(init_data.startContainer.state);
    const end = dom.node_base.ofState(init_data.endContainer.state);
    // Step 1.
    for ([_]*const NodeBase{ start, end }) |container| switch (container.node_type) {
        NodeBase.DOCUMENT_TYPE_NODE, NodeBase.ATTRIBUTE_NODE => return error.InvalidNodeTypeError,
        else => {},
    };
    // Step 2.
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.start_offset = init_data.startOffset;
    internal.end_offset = init_data.endOffset;
    if (start == end) return internal.start_hold.takeBoth(&internal.end_hold, instance, start, start_slot, end_slot);
    internal.start_hold.takeNode(instance, start, start_slot);
    internal.end_hold.takeNode(instance, end, end_slot);
}

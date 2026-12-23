//! Implementation for AbstractRange interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-abstractrange
//! WHATWG DOM Standard §5
//!
//! AbstractRange is a base interface for Range and StaticRange.
//! It provides readonly access to boundary points (start and end).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const AbstractRange = interfaces.AbstractRange;
const range_boundaries = @import("dom").range_boundaries;

pub const State = AbstractRange.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
};

/// Nothing: each kind of range keeps its two boundary points in a state of its own (dom.range_boundaries). In the State all the same, for
/// this one is the root of a range's chain, which has the word that says which levels are made (runtime.FlattenedState `_live`).
pub const InternalState = struct {
    pub const embedded_in_state = true;
    /// As aligned as what comes above it, so that it is first in every range's State (tests/dom/state_layout_test.zig).
    _: [0]u64 = .{},

    /// runtime.VTable.ends_plainly: there is nothing here.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{"_"});
        }
        return true;
    }
};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

/// Deinitialize instance
pub fn deinit(_: *runtime.Instance) void {
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Getter for startContainer
/// Spec: https://dom.spec.whatwg.org/#dom-range-startcontainer
/// Returns the node at the start of the range
pub fn get_startContainer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return (try boundaries(instance)).start_container;
}

/// Getter for startOffset
/// Spec: https://dom.spec.whatwg.org/#dom-range-startoffset
/// Returns the offset within the start node
pub fn get_startOffset(instance: *runtime.Instance) anyerror!u32 {
    return (try boundaries(instance)).start_offset;
}

/// Getter for endContainer
/// Spec: https://dom.spec.whatwg.org/#dom-range-endcontainer
/// Returns the node at the end of the range
pub fn get_endContainer(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return (try boundaries(instance)).end_container;
}

/// Getter for endOffset
/// Spec: https://dom.spec.whatwg.org/#dom-range-endoffset
/// Returns the offset within the end node
pub fn get_endOffset(instance: *runtime.Instance) anyerror!u32 {
    return (try boundaries(instance)).end_offset;
}

/// Getter for collapsed
/// Spec: https://dom.spec.whatwg.org/#dom-range-collapsed
/// "if its start node is its end node and its start offset is its end offset"
pub fn get_collapsed(instance: *runtime.Instance) anyerror!bool {
    const b = try boundaries(instance);
    return b.start_container == b.end_container and b.start_offset == b.end_offset;
}

// Direct members (codegen direct_members.zig): of the range itself, whose boundary points each kind of range keeps in a state of its own.

pub fn direct_startContainer(range: *const runtime.Instance) error{AskGeneric}!?*const runtime.Instance {
    return (try boundariesOf(range)).start_container;
}

pub fn direct_startOffset(range: *const runtime.Instance) error{AskGeneric}!u32 {
    return (try boundariesOf(range)).start_offset;
}

pub fn direct_endContainer(range: *const runtime.Instance) error{AskGeneric}!?*const runtime.Instance {
    return (try boundariesOf(range)).end_container;
}

pub fn direct_endOffset(range: *const runtime.Instance) error{AskGeneric}!u32 {
    return (try boundariesOf(range)).end_offset;
}

pub fn direct_collapsed(range: *const runtime.Instance) error{AskGeneric}!bool {
    const b = try boundariesOf(range);
    return b.start_container == b.end_container and b.start_offset == b.end_offset;
}

fn boundariesOf(range: *const runtime.Instance) error{AskGeneric}!range_boundaries.Boundaries {
    return range_boundaries.of(@constCast(range)) orelse error.AskGeneric;
}

/// This range's start and end. They live in the subclass that maintains them -
/// a live Range moves them on every mutation, a StaticRange never does - which
/// answers through `dom.range_boundaries`. The generated state's own
/// startContainer/endContainer fields are never written by either, so they
/// are not read here.
fn boundaries(instance: *runtime.Instance) !range_boundaries.Boundaries {
    return range_boundaries.of(instance) orelse error.InvalidStateError;
}

// ============================================================================
// Helper functions for subclasses (Range, StaticRange)
// ============================================================================

/// Set the start boundary point
pub fn setStart(instance: *runtime.Instance, container: *runtime.Instance, offset: u32) void {
    const state = instance.getState(State);
    state.own.startContainer = container;
    state.own.startOffset = offset;
}

/// Set the end boundary point
pub fn setEnd(instance: *runtime.Instance, container: *runtime.Instance, offset: u32) void {
    const state = instance.getState(State);
    state.own.endContainer = container;
    state.own.endOffset = offset;
}

//! Implementation for HTMLUnknownElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLUnknownElement = interfaces.HTMLUnknownElement;

pub const State = HTMLUnknownElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// Deinitialize instance: HTMLUnknownElement keeps no state of its own, so
/// this is HTMLElement's deinit, which frees the HTMLElement, Element, Node
/// and EventTarget parts the init above made.
///
/// It was the codegen stub's no-op while init chained, so an unknown element
/// whose wrapper V8 collected kept its NodeBase, local name and namespace
/// (keyed by the instance's address) until a node made at the reused address
/// overwrote them: 3 leaked allocations per collected element,
/// dom/nodes/name-validation.html 13,702 alone. The teardown sweep frees only
/// the elements still alive when the page ends.
pub fn deinit(instance: *runtime.Instance) void {
    // The GC layer frees the slab; never runtime.Instance.deinit() here.
    interfaces.HTMLElement.deinit(instance);
}

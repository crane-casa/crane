//! Implementation for GlobalPrivacyControl interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const GlobalPrivacyControl = interfaces.GlobalPrivacyControl;

pub const State = GlobalPrivacyControl.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    // TODO: Initialize your instance state here if needed
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    // TODO: Clean up your instance resources here
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

/// The globalPrivacyControl getter (Global Privacy Control 4): the gpcAtNavigation of the page that
/// this navigator is in, or that a dedicated worker is of. Always there, and false where nobody asked.
/// Spec: https://w3c.github.io/gpc/#javascript-property-to-detect-preference
pub fn get_globalPrivacyControl(instance: *runtime.Instance) anyerror!bool {
    return @import("dom").privacy_control.ofRealm(instance.ctx);
}

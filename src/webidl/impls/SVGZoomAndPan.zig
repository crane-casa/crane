//! Implementation for SVGZoomAndPan interface
//!
//! SVG 1.1 17.7.1, which the three browsers keep (specs/supplementary/svg-zoom-and-pan.idl; GitHub #1466). Nothing in Crane zooms by it: it is the word of its attribute.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const SVGZoomAndPan = interfaces.SVGZoomAndPan;

pub const State = SVGZoomAndPan.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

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
pub fn deinit(instance: *runtime.Instance) void {
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

const Value = enum(u16) { disable = 1, magnify = 2 };

/// "Corresponds to attribute zoomAndPan on the given element" (17.7.1), whose initial value is `magnify` (17.3).
pub fn get_zoomAndPan(instance: *runtime.Instance) anyerror!u16 {
    const data = dom.element_data.of(instance) orelse return @backingInt(Value.magnify);
    const attribute = data.findAttribute(null, "zoomAndPan") orelse return @backingInt(Value.magnify);
    return @backingInt(std.meta.stringToEnum(Value, attribute.value) orelse .magnify);
}

/// "The value must be one of the zoom-and-pan constants": another one, the unknown one among them, is no word of the attribute, and nothing changes.
pub fn set_zoomAndPan(instance: *runtime.Instance, value: u16) anyerror!void {
    const word = std.enums.fromInt(Value, value) orelse return;
    try dom.element_attributes.set(instance, "zoomAndPan", @tagName(word), .{});
}

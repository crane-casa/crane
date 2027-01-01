//! Implementation for LargestContentfulPaint interface
//!
//! Spec: https://w3c.github.io/largest-contentful-paint/#sec-largest-contentful-paint-interface
//!
//! An entry has no constructor: "create a LargestContentfulPaint entry" (4.4) makes it in dom.largest_paint, which gives it its parts as construction arguments.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dom = @import("dom");
const LargestContentfulPaint = interfaces.LargestContentfulPaint;

pub const State = LargestContentfulPaint.State;
pub const construction_args = .{"largest_paint"};

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    allocator: std.mem.Allocator,
    size: u32,
    load_time: f64,
    /// OWNED, as the page had it then.
    id: []const u8,
    /// OWNED.
    url: []const u8,
    /// Not held: 2, "can be stored weakly to prevent leaking elements that have been removed from the DOM".
    element: dom.same_object.Link,
};

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    const given: dom.largest_paint.Entry = args.largest_paint;
    const id = if (dom.element_data.of(given.element)) |data| dom.element_data.getAttributeValue(data, "id", null) else "";
    const own_id = try allocator.dupe(u8, id);
    errdefer allocator.free(own_id);
    const url = try allocator.dupe(u8, given.url);
    errdefer allocator.free(url);
    const internal = try allocator.create(InternalState);
    internal.* = .{ .allocator = allocator, .size = given.size, .load_time = given.load_time, .id = own_id, .url = url, .element = .to(given.element) };
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    internal.allocator.free(internal.id);
    internal.allocator.free(internal.url);
    internal.allocator.destroy(internal);
}

fn internalOf(instance: *runtime.Instance) !*InternalState {
    const state = instance.stateAs(State) orelse return error.InvalidStateError;
    return state.own._internal orelse error.InvalidStateError;
}

pub fn get_loadTime(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return (try internalOf(instance)).load_time;
}

/// Getter for renderTime: the default paint timestamp of its paint timing info, as its startTime.
pub fn get_renderTime(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return interfaces.PerformanceEntry.get_startTime(instance);
}

pub fn get_size(instance: *runtime.Instance) anyerror!u32 {
    return (try internalOf(instance)).size;
}

pub fn get_id(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).id);
}

pub fn get_url(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).url);
}

/// 3.1: "1. If this's element is not exposed for paint timing, given null, return null. 2. Return this's element."
pub fn get_element(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const link = (try internalOf(instance)).element;
    return if (link.isLive() and dom.event_timing.exposedForPaintTiming(link.instance)) link.instance else null;
}

//! Implementation for TaskAttributionTiming interface
//!
//! Spec: https://w3c.github.io/longtasks/#sec-TaskAttributionTiming
//!
//! It has no constructor: a PerformanceLongTaskTiming's `attribution` makes one, through
//! `dom.performance_timeline.createTaskAttribution`, which this impl installs. No timeline has it, and no observer hears of it.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dom = @import("dom");
const performance_timeline = dom.performance_timeline;
const TaskAttributionTiming = interfaces.TaskAttributionTiming;

pub const State = TaskAttributionTiming.State;

/// The culprit's container (3.2). The strings are OWNED but for the first, which names a kind.
pub const InternalState = struct {
    allocator: std.mem.Allocator,
    container_type: []const u8 = "window",
    id: []u8 = &.{},
    name: []u8 = &.{},
    src: []u8 = &.{},
};

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    performance_timeline.installTaskAttributions(.{ .create = &create });
}

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    _ = args;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .allocator = allocator };
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    for ([_][]u8{ internal.id, internal.name, internal.src }) |text| internal.allocator.free(text);
    internal.allocator.destroy(internal);
}

/// Long Tasks 4.1 step 6.4. `container_type` is one of the constants that name a kind.
fn create(realm: runtime.Context, container_type: []const u8, id: []const u8, name: []const u8, src: []const u8) anyerror!*runtime.Instance {
    const instance = try TaskAttributionTiming.init(realm.allocator, realm);
    errdefer runtime.Instance.deinit(instance);
    const internal = try internalOf(instance);
    internal.container_type = container_type;
    internal.id = try internal.allocator.dupe(u8, id);
    internal.name = try internal.allocator.dupe(u8, name);
    internal.src = try internal.allocator.dupe(u8, src);
    // 1. "Set attribution's name attribute to "unknown"." 3. "Set attribution's startTime and duration to 0." The timeline has no type of
    // its own for it: `entryType` is below.
    try performance_timeline.initializeEntry(instance, 0, .longtask, "unknown", 0);
    return instance;
}

fn internalOf(instance: *runtime.Instance) !*InternalState {
    const state = instance.stateAs(State) orelse return error.InvalidStateError;
    return state.own._internal orelse error.InvalidStateError;
}

/// Getter for startTime: "will always return 0".
pub fn get_startTime(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    _ = try internalOf(instance);
    return 0;
}

/// Getter for duration: "will always return 0".
pub fn get_duration(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    _ = try internalOf(instance);
    return 0;
}

/// Getter for name: "will always return "unknown"".
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    _ = try internalOf(instance);
    return runtime.DOMString.initInterned("unknown");
}

/// Getter for entryType: "will always return "taskattribution"".
pub fn get_entryType(instance: *runtime.Instance) anyerror!runtime.DOMString {
    _ = try internalOf(instance);
    return runtime.DOMString.initInterned("taskattribution");
}

/// Getter for containerType
pub fn get_containerType(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).container_type);
}

/// Getter for containerSrc
pub fn get_containerSrc(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).src);
}

/// Getter for containerId
pub fn get_containerId(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).id);
}

/// Getter for containerName
pub fn get_containerName(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned((try internalOf(instance)).name);
}

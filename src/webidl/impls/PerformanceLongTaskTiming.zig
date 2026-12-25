//! Implementation for PerformanceLongTaskTiming interface
//!
//! Spec: https://w3c.github.io/longtasks/#sec-PerformanceLongTaskTiming
//!
//! An entry has no constructor: "report long tasks" makes one for each window that a long task is told to (dom.long_tasks), through
//! `dom.performance_timeline.createLongTask`, which this impl installs.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const engine = @import("engine");
const dom = @import("dom");
const performance_timeline = dom.performance_timeline;
const long_tasks = dom.long_tasks;
const PerformanceLongTaskTiming = interfaces.PerformanceLongTaskTiming;

pub const State = PerformanceLongTaskTiming.State;

/// What `attribution` says beside its constants (4.1 step 6.4), OWNED: made when the entry is, for the frame may be another by the time
/// that a page asks.
pub const InternalState = struct {
    allocator: std.mem.Allocator,
    container: long_tasks.ContainerType = .window,
    id: []u8 = &.{},
    name: []u8 = &.{},
    src: []u8 = &.{},

    fn deinit(self: *InternalState) void {
        for ([_][]u8{ self.id, self.name, self.src }) |text| self.allocator.free(text);
        self.allocator.destroy(self);
    }
};

/// The array that `attribution` gives, made on the first read: a FrozenArray is the same object each time.
const attribution_slot: engine.TracedSlot = .{ .name = "attribution" };

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    performance_timeline.installLongTasks(.{ .create = &create });
}

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    _ = args;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .allocator = allocator };
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    engine.forgetTracedChild(instance, attribution_slot);
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    state.own._internal = null;
    internal.deinit();
}

/// 4.1 steps 6.4 to 6.5, for the window whose realm is `realm`.
fn create(realm: runtime.Context, opaque_task: *const anyopaque) anyerror!*runtime.Instance {
    const task: *const long_tasks.Task = @ptrCast(@alignCast(opaque_task));
    const instance = try PerformanceLongTaskTiming.init(realm.allocator, realm);
    errdefer runtime.Instance.deinit(instance);
    if (task.container) |container| try describe(try internalOf(instance), container);
    // 5.3. "The result of coarsening start time." 5.4 and 5.5. "Let dur be the result of coarsening end time, minus newEntry's startTime";
    // "the integer part of dur".
    const start = dom.frame_timing.relativeTimeMs(realm, task.start_ns);
    try performance_timeline.initializeEntry(instance, start, .longtask, task.name.text(), start);
    performance_timeline.setEntryDuration(instance, @trunc(dom.frame_timing.relativeTimeMs(realm, task.end_ns) - start));
    return instance;
}

/// 4.1 steps 6.4.6.5 to 6.4.6.9: the container's kind, its ID, its name, and the attribute that says what it is to show.
///
/// STATED DEVIATION. An `embed`'s `containerName` is the value of its `name` attribute, as that of the other three kinds is; step
/// 6.4.6.9.2 says the empty string. Blink reads the attribute of any kind (core/timing/window_performance.cc, GetFrameAttribute), and the
/// web test asks for it (longtask-timing/containerTypes.html): `name` is there to tell one container from another.
fn describe(internal: *InternalState, container: *runtime.Instance) !void {
    internal.container = if (container.implements(interfaces.HTMLIFrameElement.State))
        .iframe
    else if (container.implements(interfaces.HTMLFrameElement.State))
        .frame
    else if (container.implements(interfaces.HTMLObjectElement.State))
        .object
    else if (container.implements(interfaces.HTMLEmbedElement.State))
        .embed
    else
        return;
    internal.id = try copyOf(internal.allocator, container, "id");
    internal.name = try copyOf(internal.allocator, container, "name");
    internal.src = try copyOf(internal.allocator, container, if (internal.container == .object) "data" else "src");
}

/// The value of `element`'s attribute, or the empty string where it has none.
fn copyOf(allocator: std.mem.Allocator, element: *runtime.Instance, attribute: []const u8) ![]u8 {
    var value = (try interfaces.Element.call_getAttribute(element, runtime.DOMString.initInterned(attribute))) orelse return &.{};
    defer value.deinit(element.ctx.allocator);
    return allocator.dupe(u8, value.asSlice());
}

fn internalOf(instance: *runtime.Instance) !*InternalState {
    const state = instance.stateAs(State) orelse return error.InvalidStateError;
    return state.own._internal orelse error.InvalidStateError;
}

/// Getter for startTime
pub fn get_startTime(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return interfaces.PerformanceEntry.get_startTime(instance);
}

/// Getter for duration
pub fn get_duration(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return interfaces.PerformanceEntry.get_duration(instance);
}

/// Getter for name
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return interfaces.PerformanceEntry.get_name(instance);
}

/// Getter for entryType
pub fn get_entryType(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return interfaces.PerformanceEntry.get_entryType(instance);
}

/// Getter for attribution: "a frozen array of TaskAttributionTiming entries", which has one.
pub fn get_attribution(instance: *runtime.Instance) anyerror!runtime.JSValue {
    if (engine.tracedValue(instance, attribution_slot)) |kept| return kept.take();
    const internal = try internalOf(instance);
    const realm = instance.ctx;
    const attribution = try performance_timeline.createTaskAttribution(realm, @tagName(internal.container), internal.id, internal.name, internal.src);
    const generation = runtime.SlabAllocator.generationOf(attribution);
    // The array's from the moment that it has it.
    defer attribution.releaseIfUnwrapped(generation);
    const array = try engine.createFrozenArray(realm, &.{.{ .instance = attribution }});
    defer array.release();
    try engine.traceValueChecked(instance, array.value, attribution_slot);
    const kept = engine.tracedValue(instance, attribution_slot) orelse return error.InvalidStateError;
    return kept.take();
}

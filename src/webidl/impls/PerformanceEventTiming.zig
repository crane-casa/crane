//! Implementation for PerformanceEventTiming interface
//!
//! Spec: https://w3c.github.io/event-timing/#sec-performance-event-timing
//!
//! An entry has no constructor: Event Timing's processing model makes one
//! for a considered event that it queues (dom.event_timing `queue`) through
//! `dom.performance_timeline.createEventTiming`, which this impl installs,
//! and another for "first-input" (§3.9). Its Event Timing fields are a
//! `dom.event_timing.Record`, complete when it is made; its
//! eventTarget (§3.8 step 6) is a WEAK reference, with the targetSelector of
//! step 7: an entry - buffered for the page's life, as first-input is - never
//! keeps its target alive. All three engines hold it weakly: Blink
//! PerformanceEventTiming's `WeakMember<Node> target_`
//! (third_party/blink/renderer/core/timing/performance_event_timing.h,
//! chromium main dd1400e7357), Gecko's `nsWeakPtr mTarget`
//! (dom/performance/PerformanceEventTiming.h, mozilla-firefox/firefox main
//! 2026-11-29), WebKit's `WeakPtr<EventTarget> m_target`
//! (Source/WebCore/page/PerformanceEventTiming.h, WebKit main 7b383b2a637d);
//! read, not copied.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dom = @import("dom");
const performance_timeline = dom.performance_timeline;
const event_timing = dom.event_timing;
const WeakNode = dom.refcount.WeakRef(dom.NodeBase);
const PerformanceEventTiming = interfaces.PerformanceEventTiming;

pub const State = PerformanceEventTiming.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
};

/// What an entry is made with (`interfaces.PerformanceEventTiming.initWith`):
/// its Event Timing fields.
pub const construction_args = .{"record"};

pub const InternalState = struct {
    record: event_timing.Record,
    /// eventTarget (§2.1), weak; null until §3.8 step 6.
    target: ?WeakNode = null,
    /// targetSelector (§3.8 step 7), OWNED by the Browser's general
    /// allocator; empty until then.
    target_selector: []u8 = &.{},
    allocator: std.mem.Allocator,
};

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    performance_timeline.installEventTimings(.{
        .create = &create,
    });
}

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// The entry's own construction (`construction_args`).
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .record = if (@hasField(@TypeOf(args), "record")) args.record else .{ .processing_start = 0, .cancelable = false, .interaction_id = 0 }, .allocator = allocator };
    instance.getState(State).own._internal = internal;
}

/// The entry's own teardown: the selector goes (the eventTarget is weak).
pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    if (internal.target_selector.len > 0) internal.allocator.free(internal.target_selector);
    internal.allocator.destroy(internal);
    state.own._internal = null;
}

/// A new PerformanceEventTiming of `realm` - the event's relevant realm -
/// that says what `entry` does (§3.7 steps 2-8, §3.8, §3.9 step 6.1).
fn create(realm: runtime.Context, name: []const u8, entry_type: performance_timeline.EntryType, entry: *const event_timing.Entry) anyerror!*runtime.Instance {
    const instance = try PerformanceEventTiming.initWith(realm.allocator, realm, .{ .record = entry.record });
    errdefer runtime.Instance.deinit(instance);
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    internal.target = entry.target;
    if (entry.selector.len > 0) internal.target_selector = try internal.allocator.dupe(u8, entry.selector);
    try performance_timeline.initializeEntry(instance, entry.start_time, entry_type, name, 0);
    performance_timeline.setEntryDuration(instance, entry.record.duration);
    return instance;
}

fn internalOf(instance: *runtime.Instance) !*InternalState {
    return getInternal(instance) orelse error.InvalidStateError;
}

/// Getter for processingStart
pub fn get_processingStart(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return (try internalOf(instance)).record.processing_start;
}

/// Getter for processingEnd
pub fn get_processingEnd(instance: *runtime.Instance) anyerror!typedefs.DOMHighResTimeStamp {
    return (try internalOf(instance)).record.processing_end;
}

/// Getter for cancelable
pub fn get_cancelable(instance: *runtime.Instance) anyerror!bool {
    return (try internalOf(instance)).record.cancelable;
}

/// Getter for target (§2.1): 1. null unless eventTarget is exposed for
/// paint timing given null; 2. eventTarget.
pub fn get_target(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = try internalOf(instance);
    const weak = internal.target orelse return null;
    // A target gone since (the weak reference's generation moved on) is
    // null, as Blink's cleared WeakMember is.
    const base = weak.get(null) orelse return null;
    const target = base.instance();
    if (!event_timing.exposedForPaintTiming(target)) return null;
    return target;
}

/// Getter for targetSelector
pub fn get_targetSelector(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // The entry's own string, which the binding copies into script.
    return runtime.DOMString.initInterned((try internalOf(instance)).target_selector);
}

/// Getter for interactionId
pub fn get_interactionId(instance: *runtime.Instance) anyerror!u64 {
    return (try internalOf(instance)).record.interaction_id;
}

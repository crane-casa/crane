//! EventTarget's read-only event listener queries: whether a target holds a
//! listener of a type (Service Workers), whether one of them is not passive,
//! and snapshotting a target's active
//! listeners for CDP `DOMDebugger.getEventListeners`.
//! The list is EventTarget's state, so EventTarget installs the steps once, at
//! process start (its installHooks), and every caller asks here.
//!
//! Service Workers "Run Service Worker" reads `hasListenersOfType` once, when
//! a service worker's script has first run: "for each eventType of
//! settingsObject's global object's associated list of event listeners' event
//! types, append eventType to workerGlobalScope's associated service worker's
//! set of event types to handle" - which Handle Fetch, InstallEvent.addRoutes()
//! and Should Skip Event consult afterwards.
//!
//! Spec: https://w3c.github.io/ServiceWorker/#run-service-worker-algorithm
//!
//! lint-impls: hook for EventTarget
const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const Hook = @import("hook.zig").Hook;
pub const Key = @import("event_listener_list.zig").Key;

/// Whether `target`'s event listener list holds a listener whose type is
/// `event_type` and whose removed is false - an activated event handler's
/// included (its listener is in the list too).
pub const HasListenersOfType = *const fn (target: *runtime.Instance, event_type: *const Key) bool;

/// One active listener on an EventTarget, snapshotted for CDP
/// `DOMDebugger.getEventListeners` (Blink
/// `InspectorDOMDebuggerAgent::CollectEventListeners`). Each entry owns its
/// duplicated `event_type` and its retained `handler` value; free the slice
/// with `deinitSnapshot`.
pub const InspectorListener = struct {
    event_type: []u8,
    capture: bool,
    passive: bool,
    once: bool,
    handler: engine.Owned,
    /// Callback context (realm + world) in which the listener was registered.
    context: ?runtime.Context,
};

/// Snapshot all active listeners of `target` (compiling raw content-attribute
/// event handlers on demand, as Blink's
/// `JSEventHandlerForContentAttribute::GetListenerObject` does).
pub const SnapshotListeners = *const fn (target: *runtime.Instance, allocator: std.mem.Allocator) error{OutOfMemory}![]InspectorListener;

/// How many event listeners `instance` has, which may be no EventTarget.
pub const CountListeners = *const fn (instance: *runtime.Instance) usize;

pub const Implementation = struct {
    has_listeners_of_type: HasListenersOfType,
    /// The same, of the listeners that are not passive.
    has_blocking_listeners: HasListenersOfType,
    has_capturing_listeners_of_type: HasListenersOfType,
    snapshot_listeners: SnapshotListeners,
    count_listeners: CountListeners,
};

// process-wide: a hook table EventTarget's installHooks writes once at process start, the same for every Browser
var implementation: Hook(?Implementation) = .init(null);

/// Install the owner's steps before any Browser exists.
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// Whether `target` has a listener of `event_type` (false while no
/// EventTarget step is installed: no target exists then).
pub fn hasListenersOfType(target: *runtime.Instance, event_type: []const u8) bool {
    return hears(target, &.of(event_type));
}

/// `hasListenersOfType` for a type that is looked up already.
pub inline fn hears(target: *runtime.Instance, event_type: *const Key) bool {
    const impl = implementation.get() orelse return false;
    return impl.has_listeners_of_type(target, event_type);
}

/// Whether `target` has a listener of the type that may cancel its event: one
/// whose passive is false.
pub inline fn blocks(target: *runtime.Instance, event_type: *const Key) bool {
    const impl = implementation.get() orelse return false;
    return impl.has_blocking_listeners(target, event_type);
}

/// Whether one of `target`'s listeners of `event_type` captures: only those hear
/// of an event that does not bubble and is fired at something in `target`.
pub fn hasCapturingListenersOfType(target: *runtime.Instance, event_type: *const Key) bool {
    const impl = implementation.get() orelse return false;
    return impl.has_capturing_listeners_of_type(target, event_type);
}

/// `event_type`, looked up when Crane is compiled.
pub inline fn known(comptime event_type: []const u8) *const Key {
    return &struct {
        const key: Key = .of(event_type);
    }.key;
}

/// Snapshot all active listeners of `target`, owned by `allocator` (free with
/// `deinitSnapshot`). Empty slice while no EventTarget step is installed.
pub fn snapshotListeners(target: *runtime.Instance, allocator: std.mem.Allocator) error{OutOfMemory}![]InspectorListener {
    const impl = implementation.get() orelse return &.{};
    return impl.snapshot_listeners(target, allocator);
}

/// How many event listeners `instance` has, activated event handlers among them (CDP
/// Performance.getMetrics); none for what is no EventTarget.
pub fn countListeners(instance: *runtime.Instance) usize {
    const impl = implementation.get() orelse return 0;
    return impl.count_listeners(instance);
}

/// Release every owned type copy and engine handle in a snapshot returned by
/// `snapshotListeners`, and free the slice itself.
pub fn deinitSnapshot(allocator: std.mem.Allocator, entries: []InspectorListener) void {
    for (entries) |entry| {
        allocator.free(entry.event_type);
        entry.handler.release();
    }
    allocator.free(entries);
}

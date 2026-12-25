//! Implementation for PerformanceObserver interface
//!
//! Spec: https://w3c.github.io/performance-timeline/#the-performanceobserver-interface
//!
//! An observer's concepts - its callback, observer buffer, observer type,
//! requires dropped entries, and its registration's options list - are a
//! `dom.performance_timeline.Observer`, kept here; its relevant global's
//! timeline lists it while it is registered, and the PerformanceObserver
//! task (in that module) delivers to it.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const performance_timeline = @import("dom").performance_timeline;
const PerformanceObserver = interfaces.PerformanceObserver;

pub const State = PerformanceObserver.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState), which never moves: a timeline lists `observer`.
    pub const embedded_in_state = true;

    observer: performance_timeline.Observer,

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the
    /// observer's holder anchor, reached in a collection's atomic pause,
    /// keeps its callback - a traced hold (refcount step 8) - and the entries
    /// of its buffer. Read-only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = Own.get(instance) orelse return;
        if (internal.observer.callback) |callback| engine.traceHeld(tracer, callback.hold);
        internal.observer.buffer.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: no timeline ever listed it and it has no buffer, so `deinit` would find the hold of its
    /// callback and nothing else (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(performance_timeline.Observer, &.{ "allocator", "instance", "callback", "buffer", "observer_type", "requires_dropped_entries", "options", "registered_on", "kept_alive" });
        }
        const observer: *const performance_timeline.Observer = &state._embedded.observer;
        return !observer.kept_alive and observer.registered_on == null and observer.buffer.kept.capacity == 0 and observer.options.capacity == 0;
    }

    pub fn letGo(state: anytype) void {
        const observer = &state._embedded.observer;
        if (observer.callback) |callback| callback.release();
        observer.callback = null;
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    performance_timeline.installExceptionReporter(&reportException);
}

/// HTML "report an exception" for `global`: an observer callback threw.
fn reportException(global: *runtime.Instance, info: *const engine.ErrorInfo) void {
    const extracted: runtime.ErrorInfo = .{
        .message = info.message,
        .filename = info.filename,
        .lineno = info.lineno,
        .colno = info.colno,
        .error_value = if (info.error_value == .undefined) null else info.error_value,
        .muted = info.muted,
    };
    _ = @import("html").report_exception.reportErrorInfo(global, &extracted, .{});
}

/// Construction (the generated chain made the object): an observer no timeline lists.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = args;
    Own.createFor(StateType, instance).* = .{ .observer = performance_timeline.Observer.init(allocator, instance) };
}

/// PerformanceObserver's own teardown: off its global's list (if that is still
/// there), its callback released.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.observer.deinit();
    Own.remove(instance);
}

fn observerOf(instance: *runtime.Instance) !*performance_timeline.Observer {
    return &(Own.get(instance) orelse return error.InvalidStateError).observer;
}

/// Constructor: a new PerformanceObserver with its observer callback set to
/// `callback` (OWNED from here: the binding hands the converted function
/// over).
pub fn call_constructor(instance: *runtime.Instance, callback: callbacks.PerformanceObserverCallback) !void {
    const observer = observerOf(instance) catch |err| invariant.unexpected(err, @src());
    // A traced hold (refcount step 8): the observer's holder anchor keeps it
    // (`InternalState.traceHeldNodes`), as Blink traces it; nothing roots it.
    observer.callback = callback.keepTraced();
}

/// The member a global keeps its frozen array of supported entry types in
/// (engine.traceValue on the global object).
const supported_entry_types_slot: engine.TracedSlot = .{ .name = "supportedEntryTypes" };

/// Static getter for supportedEntryTypes (4.5): the environment settings
/// object's global object's frozen array of supported entry types -
/// [SameObject]: made once per global, on the first read, and kept by an
/// edge from the global (the static-call vehicle carries the current realm,
/// which a static attribute's settings object is).
pub fn get_static_supportedEntryTypes(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const realm = instance.ctx;
    const global = performance_timeline.globalOf(realm);
    if (global) |g| {
        if (engine.tracedValue(g, supported_entry_types_slot)) |kept| return kept.take();
    }
    const types = performance_timeline.supportedEntryTypes(performance_timeline.GlobalKind.of(realm));
    var values: [@typeInfo(performance_timeline.EntryType).@"enum".field_names.len]runtime.JSValue = undefined;
    for (types, 0..) |t, i| values[i] = .{ .string = .{ .data = t.name(), .owned = false } };
    const array = try engine.createFrozenArray(realm, values[0..types.len]);
    errdefer array.release();
    if (global) |g| try engine.traceValueChecked(g, array.value, supported_entry_types_slot);
    return array.take();
}

/// Operation: observe (4.2)
pub fn call_observe(instance: *runtime.Instance, options: webidl.Opt(dictionaries.PerformanceObserverInit)) anyerror!void {
    const observer = try observerOf(instance);
    const init_options: dictionaries.PerformanceObserverInit = if (options.was_passed) options.value else .{};
    // 1. relevantGlobal: this's relevant global object.
    // 2. Neither entryTypes nor type: TypeError.
    if (init_options.entryTypes == null and init_options.type == null) return error.TypeError;
    // 3. "If options's entryTypes is present and any other member is also present, then throw a TypeError."
    //
    // STATED DEVIATION ([ruling evt657-67], GitHub #1185): for `type` alone. The others say nothing beside `entryTypes`, and are not
    // read there. Every browser takes such a call: Blink warns of it in the console (core/timing/performance_observer.cc
    // PerformanceObserver::observe), Gecko names the standard's issue (dom/performance/PerformanceObserver.cpp
    // PerformanceObserver::Observe; w3c/performance-timeline#215), WebKit does not look (page/PerformanceObserver.cpp
    // PerformanceObserver::observe). Pages write it, and a TypeError is the end of their script.
    if (init_options.entryTypes != null and init_options.type != null) return error.TypeError;
    // 4. Update or check the observer type.
    if (observer.observer_type == .undefined) {
        if (init_options.entryTypes != null) observer.observer_type = .multiple;
        if (init_options.type != null) observer.observer_type = .single;
    }
    if (observer.observer_type == .single and init_options.entryTypes != null) return error.InvalidModificationError;
    if (observer.observer_type == .multiple and init_options.type != null) return error.InvalidModificationError;
    // 5.
    observer.requires_dropped_entries = true;
    // 6-7. On the relevant global's timeline; a global with no Performance
    // of its own yet (a worker's) has none to register on.
    const timeline = performance_timeline.timelineOf(instance.ctx) orelse return;
    var entry_types: ?[]const []const u8 = null;
    var names: std.ArrayListUnmanaged([]const u8) = .empty;
    defer names.deinit(instance.ctx.allocator);
    if (init_options.entryTypes) |list| {
        for (list) |entry_type| try names.append(instance.ctx.allocator, entry_type.asSlice());
        entry_types = names.items;
    }
    try performance_timeline.observe(timeline, observer, .{
        .entry_types = entry_types,
        .single_type = if (init_options.type) |t| t.asSlice() else null,
        .buffered = entry_types == null and (init_options.buffered orelse false),
        .duration_threshold = if (entry_types == null) init_options.durationThreshold else null,
    });
}

/// Operation: disconnect (4.4)
pub fn call_disconnect(instance: *runtime.Instance) anyerror!void {
    (try observerOf(instance)).disconnect();
}

/// Operation: takeRecords (4.3): a copy of the observer buffer, as an Array
/// of the current realm, and the buffer emptied - in that order, so that the
/// Array holds the entries before the observer lets them go.
pub fn call_takeRecords(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const observer = try observerOf(instance);
    const realm = engine.currentRealm() orelse instance.ctx;
    const allocator = instance.ctx.allocator;
    const entries = try allocator.alloc(*runtime.Instance, observer.buffer.len());
    defer allocator.free(entries);
    for (observer.buffer.kept.items, entries) |kept, *entry| entry.* = kept.entry;
    const records = try engine.createSequenceOfPlatformObjects(realm, entries);
    observer.buffer.clear();
    return records.take();
}

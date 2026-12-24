//! Implementation for TaskSignal interface
//!
//! Spec: https://wicg.github.io/scheduling-apis/#sec-task-signal
//!
//! An AbortSignal that has a priority too, for the tasks that a page gives its scheduler with it (`scheduler.postTask()`). It is a
//! TaskController's, which changes the priority, or what TaskSignal.any() makes: aborted with any of some signals, and of a priority of
//! its own or of another TaskSignal's, which it follows.

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const engine = @import("engine");
const infra = @import("infra");
const invariant = @import("invariant");
const dom = @import("dom");
const task_signals = dom.task_signals;
const event_listener_changes = dom.event_listener_changes;
const event_listener_types = dom.event_listener_types;

const TaskSignal = interfaces.TaskSignal;
pub const State = TaskSignal.State;

const Priority = enums.TaskPriority;

/// A signal held weakly, by its address and slab generation, as "a weak reference" to one asks.
const SignalRef = struct {
    instance: *runtime.Instance,
    generation: u64,

    fn of(instance: *runtime.Instance) SignalRef {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    fn get(self: SignalRef) ?*runtime.Instance {
        return if (runtime.SlabAllocator.generationOf(self.instance) == self.generation) self.instance else null;
    }
};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// "Priority changing".
    changing: bool = false,
    /// "Dependent": TaskSignal.any() made it.
    dependent: bool = false,
    priority: Priority = ._user_visible_,
    /// "Source signal", the one whose priority this one's follows: null for one with a priority of its own, for good where the signal
    /// is dependent ("has fixed priority").
    source: ?SignalRef = null,
    /// "Dependent signals", a weak set.
    dependents: infra.FirstInPlaceList(SignalRef) = .{},
    /// "Priority change algorithms": one for each task that waits with this signal. BORROWED, each until it is taken off.
    followers: std.ArrayListUnmanaged(*task_signals.Follower) = .empty,
    /// A hold of the signal's own wrapper, for its source to trace: it has a listener for `prioritychange` (`keepBySource`).
    kept: ?engine.TracedValueHold = null,

    /// VTable.trace_held_nodes: the signals that follow this one's priority and have somebody to tell. In the collection's atomic
    /// pause: read-only.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const internal = Own.get(instance) orelse return;
        for (internal.dependents.items()) |ref| {
            const dependent = Own.get(ref.get() orelse continue) orelse continue;
            if (dependent.kept) |hold| hold.trace(tracer);
        }
    }

    fn hasFixedPriority(self: *const InternalState) bool {
        return self.dependent and self.source == null;
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    task_signals.install(.{
        .make = make,
        .priority = priorityOf,
        .has_fixed_priority = hasFixedPriority,
        .follow = follow,
        .unfollow = unfollow,
        .change = change,
    });
    event_listener_changes.installStep(&listenersChanged);
}

/// TaskSignal's own construction steps: the generated chain runs AbortSignal's and EventTarget's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    const allocator = runtime.allocatorOf(instance);
    // A task keeps the signal that it waits with: none is left but at the end of the realm, where the tasks go after it.
    for (internal.followers.items) |follower| follower.place = task_signals.Follower.none;
    internal.followers.deinit(allocator);
    internal.dependents.deinit(allocator);
    if (internal.kept) |hold| hold.release();
    Own.remove(instance);
}

/// `task_signals.make`: "a new TaskSignal object" whose priority is `priority` (3.2, the TaskController constructor's steps 1 and 2).
fn make(ctx: runtime.Context, priority: Priority) anyerror!*runtime.Instance {
    const signal = try TaskSignal.init(ctx.allocator, ctx);
    Own.get(signal).?.priority = priority;
    return signal;
}

pub fn get_priority(instance: *runtime.Instance) anyerror!Priority {
    return (Own.get(instance) orelse return error.InvalidState).priority;
}

fn priorityOf(signal: *runtime.Instance) Priority {
    return if (Own.get(signal)) |internal| internal.priority else ._user_visible_;
}

fn hasFixedPriority(signal: *runtime.Instance) bool {
    return if (Own.get(signal)) |internal| internal.hasFixedPriority() else true;
}

fn follow(signal: *runtime.Instance, follower: *task_signals.Follower) error{OutOfMemory}!void {
    const internal = Own.get(signal) orelse return;
    invariant.assert(!follower.follows(), @src());
    try internal.followers.append(runtime.allocatorOf(signal), follower);
    follower.place = @intCast(internal.followers.items.len - 1);
}

fn unfollow(signal: *runtime.Instance, follower: *task_signals.Follower) void {
    if (!follower.follows()) return;
    const at = follower.place;
    follower.place = task_signals.Follower.none;
    const internal = Own.get(signal) orelse return;
    // The order they are told in nobody can tell: a task that moves keeps its place among all others (runtime.ScheduledTasks).
    _ = internal.followers.swapRemove(at);
    if (at < internal.followers.items.len) internal.followers.items[at].place = at;
}

/// 3.3 "signal priority change" on `signal`, given `priority`.
fn change(signal: *runtime.Instance, priority: Priority) anyerror!void {
    const internal = Own.get(signal) orelse return;
    // Step 1.
    if (internal.changing) return error.NotAllowedError;
    // Step 2.
    if (internal.priority == priority) return;
    // Held to the end of the steps, which run script: it may let go of the controller, and of the signal with it.
    const held = try runtime.ObjectHold.take(signal);
    defer held.give();
    // Steps 3 to 5.
    internal.changing = true;
    const previous = internal.priority;
    internal.priority = priority;
    // Step 6.
    for (internal.followers.items) |follower| follower.changed(follower, priority);
    // Step 7: "Fire an event named prioritychange at signal using TaskPriorityChangeEvent, with its previousPriority attribute
    // initialized to previousPriority." With nobody to hear it there is no event to make.
    if (event_listener_types.hasListenersOfType(signal, "prioritychange")) firePriorityChange(signal, previous) catch {};
    // Step 8: "For each dependentSignal of signal's dependent signals, signal priority change on dependentSignal with priority."
    // Those that are there when the walk comes to them: a listener may add one. One whose own change is under way refuses, and a
    // dependent signal's changes are its source's alone: that is this one, which has refused a second change by then.
    var at: usize = 0;
    while (held.alive()) : (at += 1) {
        const dependents = (Own.get(signal) orelse break).dependents.items();
        if (at >= dependents.len) break;
        change(dependents[at].get() orelse continue, priority) catch {};
    }
    // Step 9.
    if (held.alive()) if (Own.get(signal)) |still| {
        still.changing = false;
    };
}

fn firePriorityChange(signal: *runtime.Instance, previous: Priority) !void {
    const event = try interfaces.TaskPriorityChangeEvent.call_constructor(signal.ctx, runtime.DOMString.initInterned("prioritychange"), .{ .base = .{}, .previousPriority = previous });
    _ = try dom.fire_event.dispatchForgotten(signal, event, .{});
}

/// Static operation: any(signals, init)
///
/// Spec: "return the result of creating a dependent task signal from signals, init, and the current realm."
pub fn call_static_any(instance: *runtime.Instance, signals: []const *runtime.Instance, init_data: webidl.Opt(dictionaries.TaskSignalAnyInit)) anyerror!*runtime.Instance {
    for (signals) |signal| {
        if (signal.stateAs(interfaces.AbortSignal.State) == null) return error.TypeError;
    }
    // 3.3 "create a dependent task signal", step 1: a dependent signal from `signals`, using this interface.
    const result = try TaskSignal.init(instance.ctx.allocator, instance.ctx);
    errdefer runtime.gc.releaseOwned(result);
    try dom.abort_algorithms.makeDependent(result, signals);
    const internal = Own.get(result).?;
    // Step 2.
    internal.dependent = true;
    const given = if (init_data.was_passed) init_data.value.priority else null;
    switch (given orelse return result) {
        // Step 3.
        .task_priority => |priority| internal.priority = priority,
        // Step 4.
        .task_signal => |of| {
            const followed = Own.get(of) orelse return error.TypeError;
            // Step 4.2.
            internal.priority = followed.priority;
            // Step 4.3: "If sourceSignal does not have fixed priority".
            if (followed.hasFixedPriority()) return result;
            // Step 4.3.1: a dependent one's source, which is no dependent signal itself (4.3.2). One that is gone changes no more.
            const source = if (followed.dependent) followed.source.?.get() orelse return result else of;
            const source_internal = Own.get(source) orelse return result;
            invariant.assert(!source_internal.dependent, @src());
            // Steps 4.3.3 and 4.3.4.
            try appendDependent(source, source_internal, .of(result));
            internal.source = .of(source);
            // What keeps it asks what listens to it (`keepBySource`).
            try event_listener_changes.watch(result);
        },
    }
    return result;
}

/// Append `dependent` to a source's dependent signals, a weak set, which lets go of those that have gone before it grows, and grows
/// only when more than half of it stays: a page keeps one controller for all it does.
fn appendDependent(source: *runtime.Instance, internal: *InternalState, dependent: SignalRef) !void {
    const list = &internal.dependents;
    const capacity = @max(list.block_capacity, 1);
    if (list.len == capacity) {
        const items = list.items();
        var live: u32 = 0;
        for (items) |ref| {
            if (ref.get() == null) continue;
            items[live] = ref;
            live += 1;
        }
        list.len = live;
        if (live * 2 > capacity) try list.ensureUnusedCapacity(runtime.allocatorOf(source), live);
    }
    list.appendAssumeCapacity(dependent);
}

/// dom.event_listener_changes.
fn listenersChanged(target: *runtime.Instance) void {
    keepBySource(target, Own.get(target) orelse return);
}

/// 3.3.1 "Garbage Collection": "A dependent TaskSignal object must not be garbage collected while its source signal is non-null and it
/// has registered event listeners for its prioritychange event or its priority change algorithms is non-empty." The source, which would
/// change its priority, traces the hold that it has of its own wrapper meanwhile (`InternalState.traceHeldNodes`): with a source that
/// nobody can reach it goes too. (What a task has to follow it keeps the signal itself: Scheduler's.)
fn keepBySource(signal: *runtime.Instance, internal: *InternalState) void {
    if (internal.source == null) return;
    const wanted = event_listener_types.hasListenersOfType(signal, "prioritychange");
    if (wanted == (internal.kept != null)) return;
    if (internal.kept) |hold| {
        internal.kept = null;
        hold.release();
    } else {
        // Out of memory, it is as collectable as with nobody to tell; the next change tries again.
        internal.kept = engine.keepValueTraced(signal.ctx, .{ .instance = signal }) catch null;
    }
}

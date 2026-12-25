//! Implementation for Scheduler interface
//!
//! Spec: https://wicg.github.io/scheduling-apis/#sec-scheduler
//!
//! A page's own scheduler: `scheduler.postTask(callback, { signal, priority, delay })` runs a callback as a task of its own, at one of
//! three priorities, and answers with a promise of what the callback gives. `await scheduler.yield()` lets others by in the middle of a
//! piece of work: what follows is a task too, in front of the others of the priority of the task that yields, and aborted with it.
//! Where the tasks wait, and which one is next, is the event loop's (runtime.ScheduledTasks); what one runs, what its promise becomes
//! and what its signal does to it is here.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const invariant = @import("invariant");
const dom = @import("dom");
const task_signals = dom.task_signals;
const scheduling_state = dom.scheduling_state;
const window_documents = dom.window_documents;

const Scheduler = interfaces.Scheduler;
pub const State = Scheduler.State;

const log = std.log.scoped(.scheduler);

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// OWNED: what waits, linked by `next`. The event loop's queues name each one while it is in one; its promise, its callback and
    /// its signal are the realm's, so all of it goes when the realm ends, whatever the loop still has to do.
    first: ?*Posted = null,
};

const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    dom.unloading_cleanup.install(&endEnvironment);
}

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    endAll(internal);
    Own.remove(instance);
}

/// dom.unloading_cleanup: `environment`'s document unloads or is destroyed, or its worker ends. Its tasks never run.
fn endEnvironment(environment: runtime.Context) void {
    const scheduler = dom.global_settings.madeScheduler(environment) orelse return;
    endAll(Own.get(scheduler) orelse return);
}

/// Nothing of `internal`'s ever runs from here. A task that runs at this moment may be what ends it - its callback takes its own frame
/// away, or a promise job of the callback's does - and it is on the stack below: it lets go of itself when it is over (`Posted.steps`).
fn endAll(internal: *InternalState) void {
    while (internal.first) |posted| if (posted.running) posted.leave() else posted.destroy();
}

/// A task that waits, or runs: the specification's "task handle", with the "scheduling state" of the callback; or a continuation, what
/// `yield()` made.
const Posted = struct {
    entry: runtime.ScheduledTask = .{ .run = run, .drop = dropped },
    /// Of its signal's priority, where it has that.
    follower: task_signals.Follower = .{ .changed = priorityChanged },
    /// The next one of its scheduler's, and what names this one. (Taken off in one step, wherever it is.)
    next: ?*Posted = null,
    link: ?*?*Posted = null,

    allocator: std.mem.Allocator,
    realm: runtime.Context,
    /// Where it waits: the event loop's, from the moment that it is queued. (A realm that has ended names no loop, and this one may
    /// be taken out of the queues after that.) BORROWED: the loop drops what waits when it ends.
    queues: ?*runtime.ScheduledTasks = null,
    /// OWNED. Null for a continuation.
    callback: ?engine.CallbackFunction,
    promise: engine.PromiseCapability,
    /// The abort source, held: script may let go of it, and a later abort() is this one's to hear of. It may be the priority's too
    /// (`follower`).
    signal: ?runtime.ObjectHold = null,
    /// The signal has this one's abort steps.
    listed: bool = false,
    /// The delay that is counted, by whom.
    timeout: union(enum) { none, window: usize, timer: u64 } = .none,
    running: bool = false,
    /// "Priority source" where that is a priority that never changes.
    fixed_priority: enums.TaskPriority = ._user_visible_,

    /// OWNED by `internal` from here.
    fn join(self: *Posted, internal: *InternalState) void {
        self.next = internal.first;
        self.link = &internal.first;
        if (self.next) |next| next.link = &self.next;
        internal.first = self;
    }

    /// Its scheduler has it no more.
    fn leave(self: *Posted) void {
        const link = self.link orelse return;
        link.* = self.next;
        if (self.next) |next| next.link = link;
        self.link = null;
        self.next = null;
    }

    fn of(entry: *runtime.ScheduledTask) *Posted {
        return @fieldParentPtr("entry", entry);
    }

    /// It is over, one way or the other: "task complete steps", and nothing of it is left anywhere.
    fn destroy(self: *Posted) void {
        self.leave();
        if (self.entry.waits()) self.queues.?.remove(&self.entry);
        self.forgetSignal();
        switch (self.timeout) {
            .none => {},
            // One whose steps are on their way has them told that it is gone (`Delay`): none is, they are run or taken out.
            .window => |key| _ = window_documents.cancelTimeoutSteps(key),
            .timer => |id| if (self.realm.timer) |timer| {
                _ = timer.clearTimeout(id);
            },
        }
        if (self.callback) |callback| callback.release();
        engine.releasePromiseCapability(&self.promise);
        self.allocator.destroy(self);
    }

    fn forgetSignal(self: *Posted) void {
        const hold = self.signal orelse return;
        self.signal = null;
        if (hold.alive()) {
            task_signals.unfollow(hold.instance, &self.follower);
            if (self.listed) dom.abort_algorithms.remove(hold.instance, self);
        }
        self.listed = false;
        hold.give();
    }

    /// The event loop has nothing to run it for any more.
    fn dropped(entry: *runtime.ScheduledTask) void {
        of(entry).destroy();
    }

    fn priorityChanged(follower: *task_signals.Follower, priority: enums.TaskPriority) void {
        const self: *Posted = @fieldParentPtr("follower", follower);
        // One whose delay is counted asks when that is over.
        if (!self.entry.waits()) return;
        // Without memory for it, it keeps the priority that it has.
        self.queues.?.move(&self.entry, effective(priority, self.callback == null)) catch {};
    }

    /// "Abort steps": the signal was aborted, with this one waiting, or running.
    fn aborted(ctx: *anyopaque) void {
        const self: *Posted = @ptrCast(@alignCast(ctx));
        // The signal has them no more.
        self.listed = false;
        const signal = (self.signal orelse return).instance;
        // "Reject the task handle's promise with its signal's abort reason."
        if (interfaces.AbortSignal.get_reason(signal)) |value| {
            const reason: engine.Owned = .{ .value = value };
            defer reason.release();
            engine.rejectPromise(&self.promise, reason.borrow()) catch {};
        } else |_| {}
        // "If task is not null, remove it from queue, and run the task complete steps." One that runs does the second itself.
        if (!self.running) self.destroy();
    }

    /// The task: `run` leaves the entry to its owner.
    fn run(entry: *runtime.ScheduledTask) void {
        const self = of(entry);
        self.running = true;
        engine.runTaskInRealm(self.realm, steps, self) catch |err| {
            log.debug("a posted task did not run: {s}", .{@errorName(err)});
            self.destroy();
        };
    }

    /// 2.4.2 "schedule a postTask task", step 11.2's steps, and the task complete steps.
    fn steps(data: ?*anyopaque) void {
        const self: *Posted = @ptrCast(@alignCast(data.?));
        defer self.destroy();
        // A continuation's one step: "Resolve result."
        const callback = &(self.callback orelse return engine.resolvePromise(&self.promise, .undefined) catch {});
        // Step 2: "Set the current scheduling state for scheduler to state", and step 4 behind the callback. There is nothing to set
        // for a task that has what a `yield()` finds without one: no signal, and the default priority.
        const state: scheduling_state.Scope = if (self.signal != null or self.fixed_priority != ._user_visible_)
            .enter(self.realm, if (self.signal) |hold| hold.instance else null, if (self.follower.follows()) null else self.fixed_priority)
        else
            .none;
        defer state.leave();
        // Step 3: "Let callbackResult be the result of invoking callback with « » and "rethrow". If that threw an exception, then
        // reject result with that. Otherwise, resolve result with callbackResult." (Its own signal may have rejected it meanwhile:
        // then neither does anything.)
        const returned = callbacks.call.SchedulerPostTaskCallback.invoke(self.realm, callback, .undefined, .{}, .rethrow, self.allocator) catch |err| {
            log.debug("a posted task's callback was not invoked: {s}", .{@errorName(err)});
            return;
        };
        // The scheduler ended meanwhile (`endAll`): with its document gone, nobody is told what came of it, as in Blink, whose resolver
        // does nothing for a context that is destroyed.
        if (self.link == null) return switch (returned) {
            .throw => |thrown| thrown.release(),
            .normal => |value| value.release(self.allocator),
        };
        switch (returned) {
            .throw => |thrown| {
                defer thrown.release();
                engine.rejectPromise(&self.promise, thrown.borrow()) catch {};
            },
            .normal => |value| {
                defer value.release(self.allocator);
                engine.resolvePromise(&self.promise, value.value) catch {};
            },
        }
    }

    /// The delay is over: "if signal is null or signal is not aborted, then run enqueueSteps" (an abort took this one away). They run at
    /// that moment, and not in a task of the timer task source: this one's place among the page's timers and messages is the one that
    /// the end of its delay gives it, and nothing that comes later is in front of it (GitHub #1190).
    fn delayIsOver(data: *anyopaque) void {
        const self: *Posted = @ptrCast(@alignCast(data));
        self.timeout = .none;
        self.enqueue() catch self.destroy();
    }

    fn timerFired(data: ?*anyopaque) void {
        delayIsOver(data orelse return);
    }

    /// It never will be.
    fn delayDropped(data: *anyopaque) void {
        const self: *Posted = @ptrCast(@alignCast(data));
        self.timeout = .none;
    }

    fn timerDropped(data: ?*anyopaque) void {
        delayDropped(data orelse return);
    }

    /// `enqueueSteps`: it waits from here with the priority that its source has now.
    fn enqueue(self: *Posted) error{OutOfMemory}!void {
        const tasks = queuesOf(self.realm) orelse return;
        const priority = if (self.follower.follows()) task_signals.priority(self.signal.?.instance) else self.fixed_priority;
        try tasks.queue(&self.entry, effective(priority, self.callback == null));
        self.queues = tasks;
    }
};

const window_steps: window_documents.TimeoutSteps = .{ .completed = Posted.delayIsOver, .queues_its_own = true, .cleared = Posted.delayDropped, .dropped = Posted.delayDropped };

/// "Effective priority" (2.4) of a task of `priority`, or of a continuation.
fn effective(priority: enums.TaskPriority, is_continuation: bool) runtime.ScheduledPriority {
    return switch (priority) {
        ._user_blocking_ => if (is_continuation) .user_blocking_continuation else .user_blocking,
        ._user_visible_ => if (is_continuation) .user_visible_continuation else .user_visible,
        ._background_ => if (is_continuation) .background_continuation else .background,
    };
}

/// Where `realm`'s tasks wait: its agent's event loop's.
fn queuesOf(realm: runtime.Context) ?*runtime.ScheduledTasks {
    const loop = realm.getOptionalEventLoop() orelse return null;
    return loop.scheduledTasks();
}

/// Whether `realm`'s tasks never run any more: its document is gone, or it has no event loop. The specification lets such a task wait
/// for good. Blink and Gecko say so instead, both with a "NotSupportedError" DOMException whose message is this one's (core/scheduler/
/// dom_scheduler.cc DOMScheduler::postTask; dom/webscheduling/WebTaskScheduler.cpp WebTaskScheduler::PostTask), which a page that
/// awaits its task can do something with.
fn isDetached(realm: runtime.Context) bool {
    if (queuesOf(realm) == null) return true;
    if (!realm.isWindow()) return false;
    const window = runtime.global_tasks.realmGlobal(realm) orelse return true;
    return dom.document_activity.activity(window, runtime.SlabAllocator.generationOf(window)) == .gone;
}

fn rejectDetached(realm: runtime.Context) anyerror!runtime.JSValue {
    const exception = try engine.createDOMException(realm, "NotSupportedError", "Current window is detached");
    defer exception.release();
    return (try engine.createRejectedPromise(realm, exception.borrow())).take();
}

/// "The postTask(callback, options) method steps are to return the result of scheduling a postTask task for this given callback and
/// options." (2.4.2)
pub fn call_postTask(instance: *runtime.Instance, callback: callbacks.SchedulerPostTaskCallback, options: webidl.Opt(dictionaries.SchedulerPostTaskOptions)) anyerror!runtime.JSValue {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    const given: dictionaries.SchedulerPostTaskOptions = if (options.was_passed) options.value else .{};
    const realm = instance.ctx;
    if (isDetached(realm)) return rejectDetached(realm);
    // Steps 2 and 3.
    if (given.signal) |signal| if (try interfaces.AbortSignal.get_aborted(signal)) {
        const reason: engine.Owned = .{ .value = try interfaces.AbortSignal.get_reason(signal) };
        defer reason.release();
        return (try engine.createRejectedPromise(realm, reason.borrow())).take();
    };
    return schedule(instance, internal, callback, given.signal, .{
        // Steps 6 to 8: the priority that was given; or the signal's, whatever becomes of it; or "user-visible".
        .priority = given.priority orelse ._user_visible_,
        .follows = given.priority == null and given.signal != null and given.signal.?.implements(interfaces.TaskSignal.State),
        .delay = given.delay orelse 0,
    });
}

/// "The yield() method steps are to return the result of scheduling a yield continuation for this." (2.4.2)
pub fn call_yield(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = Own.get(instance) orelse return error.InvalidStateError;
    const realm = instance.ctx;
    if (isDetached(realm)) return rejectDetached(realm);
    // Steps 2, 3, 5 and 6.
    const inherited: scheduling_state.Inherited = .of(realm);
    defer inherited.deinit();
    // Step 4.
    if (inherited.abort_source) |signal| if (try interfaces.AbortSignal.get_aborted(signal)) {
        const reason: engine.Owned = .{ .value = try interfaces.AbortSignal.get_reason(signal) };
        defer reason.release();
        return (try engine.createRejectedPromise(realm, reason.borrow())).take();
    };
    // Steps 7 to 11.
    return schedule(instance, internal, null, inherited.abort_source, .{ .priority = inherited.priority, .follows = inherited.follows });
}

const How = struct {
    priority: enums.TaskPriority,
    /// The signal, a TaskSignal, is the priority source.
    follows: bool,
    delay: u64 = 0,
};

/// A task that runs `callback`, or a continuation, joins `instance`'s: the promise of what comes of it. `signal`, the abort source, is
/// not aborted.
fn schedule(instance: *runtime.Instance, internal: *InternalState, callback: ?callbacks.SchedulerPostTaskCallback, signal: ?*runtime.Instance, how: How) anyerror!runtime.JSValue {
    const realm = instance.ctx;
    // "Let result be a new promise."
    var promise = try engine.createPromise(realm);
    var owned = true;
    defer if (owned) engine.releasePromiseCapability(&promise);
    const result = try engine.retainValue(realm, promise.promiseValue().?);
    errdefer result.release();

    const allocator = runtime.allocatorOf(instance);
    const posted = try allocator.create(Posted);
    posted.* = .{ .allocator = allocator, .realm = realm, .callback = if (callback) |given| given.keep() else null, .promise = promise, .fixed_priority = how.priority };
    owned = false;
    // "Let document be global's associated Document if global is a Window object; otherwise null": the Window, as every global task
    // names it (runtime.global_tasks).
    if (realm.isWindow()) if (runtime.global_tasks.realmGlobal(realm)) |window| {
        posted.entry.document = window;
        posted.entry.document_generation = runtime.SlabAllocator.generationOf(window);
    };
    posted.join(internal);
    errdefer posted.destroy();

    if (signal) |source| {
        posted.signal = try .take(source);
        // "Add handle's abort steps to signal."
        try dom.abort_algorithms.add(source, .{ .ctx = posted, .run = Posted.aborted });
        posted.listed = true;
        if (how.follows) {
            if (task_signals.hasFixedPriority(source)) posted.fixed_priority = task_signals.priority(source) else try task_signals.follow(source, &posted.follower);
        }
    }

    // postTask's steps 12 to 14; a continuation has no delay.
    const delay = how.delay;
    if (delay == 0) try posted.enqueue() else switch (window_documents.startTimeoutSteps(realm, delay, &window_steps, posted)) {
        .started => |key| posted.timeout = .{ .window = key },
        // A Window whose document is gone: the task never comes.
        .never => posted.destroy(),
        .elsewhere => {
            const id = if (realm.timer) |timer| timer.setTimeoutOwned(delay, &Posted.timerFired, posted, &Posted.timerDropped) else 0;
            if (id == 0) return error.OutOfMemory;
            posted.timeout = .{ .timer = id };
        },
    }
    return result.take();
}

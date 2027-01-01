//! The one object both threads of a worker touch: its owner's (the thread of
//! the Worker object - a window's, or an outer worker's) and its own.
//!
//! Every worker runs its agent on a thread of its own (docs/instances.md,
//! "Decisions"). Its owner never reaches into that thread's objects: it posts
//! tasks to the worker's TaskSink, and the worker posts tasks back to the
//! owner's. What both sides need beyond that is here: the worker's life
//! (`state`), its agent while it exists - so that the owner can abort the
//! script running in it ("terminate a worker") - and the thread, which the
//! owner joins.
//!
//! The agent pointer is Blink's WorkerThread::lock_ ("protects shared states
//! between the parent thread and the worker thread", worker_thread.cc): the
//! owner calls `engine.killAgent` only while holding `agent_lock`,
//! and the worker clears `agent` under the same lock before it destroys the
//! agent, so the owner never touches an agent that is gone. The lock is held
//! for a few instructions, never across a task.
//!
//! The link is reference counted: the owner side holds one, the worker side
//! one, and so does every cross-thread task that carries it (the worker's
//! end, posted to the owner).

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const platform = @import("platform");
const TaskSink = runtime.TaskSink;
const Region = @import("html_core").window.host_overrides.Region;
const BlockingWait = @import("fetch").internal.BlockingWait;

const log = std.log.scoped(.worker_link);

/// Where a worker is in its life, as both threads see it.
pub const State = enum(u8) {
    /// The thread is starting: no agent yet, or its script has not run.
    starting,
    /// The worker's event loop is running tasks.
    running,
    /// close() in the worker, or "terminate a worker" from its owner: the
    /// loop runs no further task, and the worker is ending.
    closing,
    /// The thread's work is over: its agent is destroyed.
    ended,
};

pub const WorkerLink = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    state: std.atomic.Value(State) = .init(.starting),
    /// Whether the worker's thread is out of its script for good: its loop has ended, or never began. What is left
    /// of the thread is Crane's own code, which comes to its end (`WorkerRegistry.joinThoseThatEnd`). Set by that thread.
    is_out_of_script: std.atomic.Value(bool) = .init(false),

    /// Protects `agent`. Never held across a task or a script.
    agent_lock: std.Io.Mutex = .init,
    /// The worker's agent, while it exists: set by the worker thread once it
    /// has made it, cleared by the worker thread before it destroys it. The
    /// owner reads it only under `agent_lock`.
    agent: ?*engine.Agent = null,

    /// The worker's loop's inbox: what the owner posts to the worker (its
    /// messages, the wake of "terminate a worker"). Made by the owner before
    /// the thread starts, so a message posted before the worker's script ran
    /// simply waits there. A reference.
    worker_sink: *TaskSink,
    /// The owner's loop's inbox: what the worker posts back (its messages,
    /// its errors, its end). A reference; it counts the worker as a source
    /// for as long as the worker may post (`TaskSink.addSource`).
    owner_sink: *TaskSink,

    /// The realm of the Worker object - the worker's owner - as an opaque
    /// key: "terminate a worker" for every worker a realm owns when that
    /// realm ends (`WorkerRegistry.terminateOwnedByRealm`). Compared, never
    /// dereferenced; set by the owner before the thread starts.
    owner_realm: ?*const anyopaque = null,

    /// HTML "suspendable" (10.2.3): the worker is not actively needed - no
    /// owner of it is a fully active Document or an actively needed worker -
    /// but it is permissible, so "the user agent suspends execution of script"
    /// in it ("run a worker" step 8, *suspending workers*) until it is
    /// resumed or closing. Set and cleared by the side that knows its owners:
    /// the back/forward cache's store and restore steps on the owner's
    /// thread (`WorkerRegistry.suspendOwnedByRealm`), the shared worker
    /// manager for a shared worker. The worker's loop reads it between
    /// tasks and parks while it is set (WorkerEventLoop.parkWhileSuspended);
    /// `resumeFromSuspension` wakes it.
    suspended: std.atomic.Value(bool) = .init(false),
    /// The worker's start failed ("run a worker" onComplete step 1: its
    /// script is null or did not run, or its realm could not be made): set
    /// by the worker's thread before its loop drops its tasks and closes its
    /// sink, never cleared. A shared worker's queued `connect` that is
    /// dropped reads it, on whichever thread drops it - the worker's, or a
    /// poster's whose post the closed sink refused - to tell the
    /// SharedWorker it joined (html.worker_host Connect).
    start_failed: std.atomic.Value(bool) = .init(false),
    /// The WorkerRegistry's scratch: the number of its last subtree walk
    /// that reached this link. Read and written only under the registry's
    /// lock.
    registry_walk: u64 = 0,
    /// The tab that the worker is of, by its id (runtime.TabScope.id, unique in
    /// the process): its owner Window's, its owner worker's, or for a shared
    /// worker the one that started it; 0 for a service worker, which is of none.
    /// Set before the registry has the link.
    tab: u64 = 0,
    /// Of a tab in another process, the half of its frames' DevTools ids that only that process has (OutsideSettings.frame_token):
    /// what is said to be for the workers of a tab is for those whose process has it (WorkerRegistry.give). Set as `tab`.
    tab_token: ?u64 = null,
    /// The time zone and the locale that a client gave that tab
    /// (html.emulated_region). Under `region_lock`, which is held for the copy only.
    region: Region = .{},
    region_lock: std.Io.Mutex = .init,
    /// The worker's agent was given one of its own, the last time that it looked
    /// (`takeRegion`). The worker's thread only.
    has_time_zone: bool = false,
    has_locale: bool = false,
    /// Whether a client has taken that tab off line (html.emulated_network). Any
    /// thread; the worker's script does not see it before its own thread has looked
    /// (`network_listener`).
    tab_off_line: std.atomic.Value(bool) = .init(false),
    /// Who looks, in a task of the worker's loop, when `tab_off_line` or what the
    /// worker's own DevTools sessions say has changed (`networkChanged`). Set and read on
    /// the worker's thread only.
    network_listener: ?struct { context: *anyopaque, changed: *const fn (context: *anyopaque) void } = null,

    /// Protects `terminate_listener`. Held while the listener runs, so a
    /// `setTerminateListener` returns only once no call of the old one is
    /// running; never held across a task or a script.
    listener_lock: std.Io.Mutex = .init,
    /// Who hears "terminate a worker" at once, on the terminating thread:
    /// the worker's DevTools relay, which lets go of the requests its
    /// sessions hold while the worker's thread waits in them - a blocking
    /// fetch (importScripts) its thread would otherwise never return from.
    /// Blink does the same: ThreadedMessagingProxyBase::TerminateGlobalScope
    /// signals the worker's terminate_sync_load_event_ before it terminates
    /// the worker thread, and the synchronous load in flight ends
    /// (third_party/blink/renderer/core/workers/
    /// threaded_messaging_proxy_base.cc, public/platform/
    /// web_worker_fetch_context.h SetTerminateSyncLoadEvent; Chromium,
    /// BSD-3: the design, not the code; lane cdpworker1 F3c2a).
    terminate_listener: ?TerminateListener = null,
    /// What the thread waits in while it fetches and nothing else of it runs
    /// (importScripts(), a synchronous XMLHttpRequest, a module worker's
    /// imports; the script of a service worker's job): `terminate` ends it.
    blocking: BlockingWait = .{},

    /// Protects `thread`.
    thread_lock: std.Io.Mutex = .init,
    /// The worker's thread, until someone joins it (`join`): its owner, at
    /// the worker's end, or the Browser's end.
    thread: ?platform.Thread = null,
    /// Whether there has been one. Under `thread_lock`.
    had_thread: bool = false,

    /// `create` for a worker of `scope`'s Browser or Profile (null: a test's worker, with `allocator`).
    ///
    /// Its memory and its inbox's are the host's, which are there as long as the process, and no part of a Browser's heap, which goes back to the system in one
    /// piece when the Browser ends. The references alone say how long they are held, and others hold them on threads that go on after that end: the thread that
    /// writes a profile's stores, for its word that an IndexedDB transaction was written and for the answer of a Cache Storage call; whoever posts a broadcast, a
    /// port's message or a granted lock from another Browser of the Profile; the service workers' manager; the network's thread. The end of a worker waits for
    /// none of them (GitHub #1536). A window loop has its inbox from the host for the same reason (browser EventLoop.initWithClock).
    pub fn createIn(scope: ?*const runtime.BrowserScope, allocator: Allocator, owner_sink: *TaskSink) Allocator.Error!*WorkerLink {
        return create(if (scope) |s| s.host_allocator else allocator, owner_sink);
    }

    /// A link for a worker whose owner's loop posts through `owner_sink`. The
    /// caller holds the one reference (the owner side's); the worker side
    /// takes its own when its thread starts (`retain`). `allocator` outlives
    /// every holder (`createIn`).
    pub fn create(allocator: Allocator, owner_sink: *TaskSink) Allocator.Error!*WorkerLink {
        const worker_sink = try TaskSink.create(allocator);
        errdefer worker_sink.release();
        const self = try allocator.create(WorkerLink);
        self.* = .{
            .allocator = allocator,
            .worker_sink = worker_sink,
            .owner_sink = owner_sink.retain(),
        };
        owner_sink.addSource();
        return self;
    }

    pub fn retain(self: *WorkerLink) *WorkerLink {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    /// Give a reference back; the last one frees the link. A thread no one
    /// joined - its owner and its registry let it go without joining, which
    /// only a worker with no Browser does - is detached: it has posted its
    /// end, so it is at its last instructions.
    pub fn release(self: *WorkerLink) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.thread) |thread| platform.detachThread(thread);
        self.thread = null;
        invariant.assert(self.agent == null, @src());
        if (self.state.load(.acquire) != .ended) {
            // A worker that never started (its thread was never spawned):
            // it posts nothing.
            self.owner_sink.removeSource();
        }
        self.worker_sink.release();
        self.owner_sink.release();
        self.allocator.destroy(self);
    }

    pub fn getState(self: *const WorkerLink) State {
        return self.state.load(.acquire);
    }

    /// Whether the worker's loop runs tasks: not once it is closing.
    pub fn runsTasks(self: *const WorkerLink) bool {
        return switch (self.getState()) {
            .starting, .running => true,
            .closing, .ended => false,
        };
    }

    /// The worker thread: its script is about to run - unless the owner
    /// terminated it first. Whether it still runs.
    pub fn markRunning(self: *WorkerLink) bool {
        return self.state.cmpxchgStrong(.starting, .running, .acq_rel, .acquire) == null;
    }

    /// The worker thread has made its agent: from now on the owner can abort
    /// script in it. False when the owner terminated the worker before it
    /// started - the caller runs nothing then, and ends.
    pub fn publishAgent(self: *WorkerLink, agent: *engine.Agent) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.agent_lock);
        defer std.Io.Threaded.mutexUnlock(&self.agent_lock);
        self.agent = agent;
        return self.runsTasks();
    }

    /// The worker thread is about to destroy its agent: after this the owner
    /// can no longer reach it. The agent, for the caller to destroy.
    pub fn retireAgent(self: *WorkerLink) ?*engine.Agent {
        std.Io.Threaded.mutexLockUncancelable(&self.agent_lock);
        defer std.Io.Threaded.mutexUnlock(&self.agent_lock);
        const agent = self.agent;
        self.agent = null;
        return agent;
    }

    /// The worker's agent, for a task of the worker's own loop - on the
    /// worker's OWN thread only. That thread alone writes `agent`
    /// (`publishAgent`, `retireAgent`), so it reads it without the lock,
    /// which is never held across a task. Null before the agent is made
    /// and once it is retired.
    pub fn agentOnOwnThread(self: *const WorkerLink) ?*engine.Agent {
        return self.agent;
    }

    /// The tab's time zone or its locale changed: the worker's agent takes them
    /// between two of its tasks. Any thread; under the registry's lock.
    pub fn setRegion(self: *WorkerLink, region: Region) void {
        {
            std.Io.Threaded.mutexLockUncancelable(&self.region_lock);
            defer std.Io.Threaded.mutexUnlock(&self.region_lock);
            self.region = region;
        }
        // No reference of its own (WorkerRegistry.collectUnderPressure says why).
        _ = self.worker_sink.post(.{ .run = takeRegionTask, .drop = noop, .data = self, .source = .internal });
    }

    pub fn regionNow(self: *WorkerLink) Region {
        std.Io.Threaded.mutexLockUncancelable(&self.region_lock);
        defer std.Io.Threaded.mutexUnlock(&self.region_lock);
        return self.region;
    }

    /// The worker's agent has the tab's time zone and its locale from here: before its
    /// script runs, and whenever one changed. The worker's own thread.
    pub fn takeRegion(self: *WorkerLink) void {
        const agent = self.agentOnOwnThread() orelse return;
        const region = self.regionNow();
        if (comptime engine.capabilities.system_time_zone != .unsupported) if (region.time_zone != null or self.has_time_zone) {
            if (engine.setSystemTimeZone(agent, null, if (region.time_zone) |*name| name.slice() else null)) |_| {
                self.has_time_zone = region.time_zone != null;
            } else |err| {
                // The tab's agent took it.
                log.warn("a worker keeps the time zone that it has: {s}", .{@errorName(err)});
            }
        };
        if (comptime engine.capabilities.default_locale != .unsupported) if (region.locale != null or self.has_locale) {
            if (engine.setDefaultLocale(agent, null, if (region.locale) |*name| name.slice() else null)) |_| {
                self.has_locale = region.locale != null;
            } else |err| {
                log.warn("a worker keeps the locale that it has: {s}", .{@errorName(err)});
            }
        };
    }

    fn takeRegionTask(data: ?*anyopaque) void {
        const self: *WorkerLink = @ptrCast(@alignCast(data.?));
        self.takeRegion();
    }

    /// The tab went off line or came back: the worker hears of it between two of its
    /// tasks. Any thread; under the registry's lock.
    pub fn setTabOffLine(self: *WorkerLink, off_line: bool) void {
        self.tab_off_line.store(off_line, .release);
        self.networkChanged();
    }

    /// The worker looks again whether it is on line, in a task of its own. Any thread.
    pub fn networkChanged(self: *WorkerLink) void {
        // No reference of its own, as `setRegion`'s.
        _ = self.worker_sink.post(.{ .run = networkTask, .drop = noop, .data = self, .source = .networking });
    }

    fn networkTask(data: ?*anyopaque) void {
        const self: *WorkerLink = @ptrCast(@alignCast(data.?));
        if (self.network_listener) |listener| listener.changed(listener.context);
    }

    /// HTML "terminate a worker", the steps that reach the worker's thread,
    /// from the owner (or the Browser's end) on any thread: 1. set the
    /// closing flag; 3. abort the script running in it - V8's termination,
    /// which also wakes an Atomics.wait (callable from any thread while the
    /// agent lives: docs/engine-protocol.md, the thread contract); and wake
    /// its loop, which then sees the flag and ends. Step 2 (discard the
    /// worker's tasks) is the worker loop's own at its end; step 4 (empty
    /// the port queue the worker posts to) is the owner's. Whether this call
    /// moved the worker to closing (false: it was already closing or ended).
    pub fn terminate(self: *WorkerLink) bool {
        const moved = self.requestClose();
        // What the worker's thread waits in outside its loop ends now
        // (`terminate_listener`): on every call, the closing flag set first,
        // so the listener refuses to hold anything more - a worker closing
        // by its own close() may still be waiting in one.
        self.callTerminateListener();
        self.blocking.end();
        // The agent ends for good, as a tab's does (BrowserHost.endPages): a
        // worker that called close() runs its script on to its end, which
        // may never come, and one abort may end no more than a callback that
        // native code called (GitHub #1587).
        {
            std.Io.Threaded.mutexLockUncancelable(&self.agent_lock);
            defer std.Io.Threaded.mutexUnlock(&self.agent_lock);
            if (self.agent) |agent| {
                if (comptime engine.capabilities.agent_kill != .unsupported) {
                    engine.killAgent(agent);
                } else if (comptime engine.capabilities.script_abort != .unsupported) {
                    // It may be past its last task, and in its teardown.
                    if (moved) engine.abortRunningScript(agent);
                }
            }
        }
        self.wake();
        return moved;
    }

    /// Install `listener` (null: none) as the worker's terminate listener.
    /// Any thread. Once this returns, no call of the listener it replaced is
    /// running, and none will start: its context may go.
    pub fn setTerminateListener(self: *WorkerLink, listener: ?TerminateListener) void {
        std.Io.Threaded.mutexLockUncancelable(&self.listener_lock);
        defer std.Io.Threaded.mutexUnlock(&self.listener_lock);
        self.terminate_listener = listener;
    }

    fn callTerminateListener(self: *WorkerLink) void {
        std.Io.Threaded.mutexLockUncancelable(&self.listener_lock);
        defer std.Io.Threaded.mutexUnlock(&self.listener_lock);
        if (self.terminate_listener) |l| l.call(l.context);
    }

    /// Set the closing flag (close() in the worker, or termination). Whether
    /// it moved: false when the worker was already closing or ended.
    pub fn requestClose(self: *WorkerLink) bool {
        var current = self.state.load(.acquire);
        while (true) {
            switch (current) {
                .closing, .ended => return false,
                .starting, .running => {},
            }
            current = self.state.cmpxchgWeak(current, .closing, .acq_rel, .acquire) orelse return true;
        }
    }

    /// The worker thread: its start failed (`start_failed`). Before the
    /// loop's end, so a task its loop or its closed sink drops reads it.
    pub fn markStartFailed(self: *WorkerLink) void {
        self.start_failed.store(true, .release);
    }

    /// Whether the worker's start failed (`start_failed`). Any thread.
    pub fn startFailed(self: *const WorkerLink) bool {
        return self.start_failed.load(.acquire);
    }

    /// Whether the worker is suspended (see `suspended`). Any thread.
    pub fn isSuspended(self: *const WorkerLink) bool {
        return self.suspended.load(.acquire);
    }

    /// Suspend the worker: its loop runs no further task, timer or engine
    /// task once it reaches its next task boundary, until it is resumed or
    /// closing. A script running now runs to its end - Blink freezes a
    /// worker's task queues (WorkerThread::Freeze, "pause or freeze" at a
    /// task boundary), Gecko's WorkerPrivate::Freeze is a control runnable.
    /// What is posted to it from now on is held and metered (TaskSink
    /// `beginHolding`, GitHub #633). A loop waiting for work is woken - a
    /// notify, no task - so it parks now (WorkerEventLoop.
    /// parkWhileSuspended): its timers' clock stops at the suspension, not
    /// at its next wake, and it reports its park on its own thread (a shared
    /// worker's service worker client is kept from then on, GitHub #632).
    /// Whether this call suspended it (false: it already was). Any thread.
    pub fn suspendExecution(self: *WorkerLink) bool {
        if (self.suspended.swap(true, .acq_rel)) return false;
        self.worker_sink.beginHolding();
        self.worker_sink.notify();
        return true;
    }

    /// Resume a suspended worker: its loop, parked or not, runs again, and
    /// nothing is held any more (TaskSink `endHolding`). The flag is cleared
    /// before the wake is posted, so a loop that read it set and is about to
    /// wait finds the post (TaskSink.waitForWork returns at once for a post
    /// that landed before it waits). Whether this call resumed it (false: it
    /// was not suspended). Any thread.
    pub fn resumeFromSuspension(self: *WorkerLink) bool {
        const was = self.suspended.swap(false, .acq_rel);
        if (was) {
            self.worker_sink.endHolding();
            self.wake();
        }
        return was;
    }

    /// Wake the worker's loop if it waits for work: a post with nothing to
    /// run. A closed sink - the worker already ending - drops it.
    pub fn wake(self: *WorkerLink) void {
        _ = self.worker_sink.post(.{ .run = noop, .drop = noop, .data = null, .source = .internal });
    }

    fn noop(_: ?*anyopaque) void {}

    /// The worker thread's last step before its end is posted: the worker
    /// will post nothing more, and its owner's loop no longer waits for it.
    pub fn markEnded(self: *WorkerLink) void {
        self.state.store(.ended, .release);
        self.owner_sink.removeSource();
    }

    /// Record the thread the owner spawned for the worker.
    pub fn setThread(self: *WorkerLink, thread: platform.Thread) void {
        std.Io.Threaded.mutexLockUncancelable(&self.thread_lock);
        defer std.Io.Threaded.mutexUnlock(&self.thread_lock);
        invariant.assert(self.thread == null, @src());
        self.thread = thread;
        self.had_thread = true;
    }

    /// Join the worker's thread, if no one has: blocks until it has ended.
    /// Whoever takes the thread joins it - the owner at the worker's end, or
    /// the Browser's end - and a second caller returns at once.
    pub fn join(self: *WorkerLink) void {
        const thread = blk: {
            std.Io.Threaded.mutexLockUncancelable(&self.thread_lock);
            defer std.Io.Threaded.mutexUnlock(&self.thread_lock);
            const taken = self.thread;
            self.thread = null;
            break :blk taken;
        };
        if (thread) |t| platform.joinThread(t);
    }

    /// Whether the worker's thread has come to its end (`markEnded`).
    pub fn hasEnded(self: *const WorkerLink) bool {
        return self.state.load(.acquire) == .ended;
    }

    /// Whether the worker's thread has not come to its end, whoever joins it meanwhile: an outer worker does in its own end.
    pub fn runs(self: *WorkerLink) bool {
        if (self.hasEnded()) return false;
        std.Io.Threaded.mutexLockUncancelable(&self.thread_lock);
        defer std.Io.Threaded.mutexUnlock(&self.thread_lock);
        return self.had_thread;
    }

    /// Whether a thread is still waiting to be joined.
    pub fn hasThread(self: *WorkerLink) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.thread_lock);
        defer std.Io.Threaded.mutexUnlock(&self.thread_lock);
        return self.thread != null;
    }
};

/// Who hears "terminate a worker" on the terminating thread
/// (`WorkerLink.terminate_listener`).
pub const TerminateListener = struct {
    context: *anyopaque,
    /// Any thread, with the link's listener lock held: it must not post to
    /// the worker, take the link's other locks, run script or wait for the
    /// worker's thread.
    call: *const fn (context: *anyopaque) void,
};

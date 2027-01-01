//! Whether a document is fully active, as the event loop asks it of each
//! task's document - and, when it is not, whether it may be again.
//!
//! HTML 8.1.7.1: "A task is runnable if its document is either null or fully
//! active." A Document d "is said to be fully active when d is the active
//! document of a navigable navigable, and either navigable is a top-level
//! traversable or navigable's container document is fully active". The
//! answer is the Document's state, which no IDL member exposes, so Document
//! installs it here from its installHooks and the event loop asks - the
//! shape of `document_lifecycle.zig`.
//!
//! A task that is not runnable stays in its task queue ("the first runnable
//! task in taskQueue") until its document is fully active again, or until
//! "destroy a document" (step 5) removes it. So the event loop needs three
//! answers, not two: fully active (run it), inactive (keep it, in place) and
//! gone - the document can never be fully active again (drop it). WebKit's
//! EventLoop::run makes the same three-way choice per task group: run,
//! keep while suspended, discard once stopped (WebCore/dom/EventLoop.cpp).
//!
//! A task names its document by pointer and slab generation
//! (runtime.EventLoopTask.document, .document_generation): the task does not
//! keep the document, which may be freed while the task waits - and a freed
//! document is gone.
//!
//! The answer is found once and kept: finding it walks the Browser's
//! navigables and asks the back/forward cache, and it was found twice for
//! every event listener called (lane evt657 round 4, GitHub #657: a tenth of
//! a dispatch). So a realm keeps the last "fully active" with the Browser's
//! activity epoch (runtime.ActivityMemo, BrowserScope.activity_epoch), and
//! asking again is one compare until something moves the epoch - `changed`,
//! which every write that can end a "fully active" calls. Blink asks a flag
//! of the listener's execution context (ExecutionContext::
//! IsContextDestroyed, set as a frame detaches); Gecko and WebKit walk the
//! container chain (nsPIDOMWindowInner::IsFullyActive,
//! Document::isFullyActive). A flag kept by each writer would have to be
//! right for every document a write touches (a removed frame ends all of its
//! descendants'); an epoch only has to say that something changed. A Debug
//! build finds every kept answer again and asserts it (`stillSo`).
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#concept-task-runnable
//! Spec: https://html.spec.whatwg.org/multipage/document-sequences.html#fully-active
//!
//! lint-impls: hook for Document

const builtin = @import("builtin");
const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const Known = @import("hook.zig").Known;

/// A document's activity, as the event loop classifies a task's document.
pub const Activity = enum {
    /// Fully active: its tasks run.
    fully_active,
    /// Not fully active, and it may be again (it is alive, undestroyed, and
    /// its navigable is open): its tasks wait in place.
    inactive,
    /// It can never be fully active again - freed, its realm ended,
    /// destroyed, never given a browsing context, or its navigable gone or
    /// closed: its tasks are dropped without running.
    gone,
};

/// What Document supplies.
pub const Implementation = struct {
    /// `document` - a live Document, or a live Window standing for its
    /// associated Document now (a global task's) - classified.
    activity: *const fn (document: *runtime.Instance) Activity,
};

// process-wide: function pointers Document installs once at process start (crane.Process), the same for every instance
var implementation: Known(Implementation) = .init(null);

/// Called by Document's installHooks, once, at process start (process_start.zig).
pub fn install(comptime impl: Implementation) void {
    implementation.install(impl);
}

/// Whether `realm` is a Window's whose associated Document can never be fully
/// active again, or that has none: its navigable was destroyed. What would
/// begin there - a request, a module's fetch - has nobody to end for.
pub fn isGone(realm: runtime.Context) bool {
    if (!realm.isWindow()) return false;
    const window = runtime.global_tasks.realmGlobal(realm) orelse return false;
    return activity(window, runtime.SlabAllocator.generationOf(window)) == .gone;
}

/// The activity of the document a task names - `document` as queued, with
/// the slab generation it had then. A document freed since, or whose realm
/// has ended, is gone. Without an installed implementation (a context built
/// for tests) every live document is fully active.
pub fn activity(document: *anyopaque, generation: u64) Activity {
    const instance: *runtime.Instance = @ptrCast(@alignCast(document));
    // Freed, its slot moved on: the document is gone.
    if (runtime.SlabAllocator.generationOf(instance) != generation) return .gone;
    // Still the same object, so its context is too: what its realm knows.
    if (keptFullyActive(instance, generation)) return .fully_active;
    const answer = find(instance);
    if (answer == .fully_active) keep(instance, generation);
    return answer;
}

/// `activity` of a live `instance`, found.
fn find(instance: *runtime.Instance) Activity {
    // A realm that has ended has no document that can be fully active again.
    if (!instance.ctx.hasEngine()) return .gone;
    const impl = implementation.get() orelse return .fully_active;
    Counts.count(instance.ctx, .found);
    return impl.activity(instance);
}

/// Whether `instance`'s realm knows it to be fully active.
fn keptFullyActive(instance: *runtime.Instance, generation: u64) bool {
    const realm = instance.ctx;
    const scope = realm.browser_scope orelse return false;
    const memo = &realm.activity;
    if (memo.epoch != scope.activityEpoch()) return false;
    if (memo.window != @as(?*anyopaque, instance) and
        (memo.document != @as(?*anyopaque, instance) or memo.document_generation != generation)) return false;
    stillSo(realm, instance);
    return true;
}

/// Keep that `instance` - a Window, or a Document - is fully active now. A
/// realm no Browser made has no epoch, and with no installed implementation
/// nothing was found: neither keeps anything.
fn keep(instance: *runtime.Instance, generation: u64) void {
    const realm = instance.ctx;
    const scope = realm.browser_scope orelse return;
    if (implementation.get() == null) return;
    const memo = realm.activity.at(scope.activityEpoch());
    if (isGlobalOf(realm, instance)) {
        memo.window = instance;
    } else {
        memo.document = instance;
        memo.document_generation = generation;
    }
}

fn isGlobalOf(realm: runtime.Context, instance: *runtime.Instance) bool {
    const record = realm.getRealm() orelse return false;
    return record.global_object == @as(?*anyopaque, instance);
}

/// Debug builds: the answer `realm` kept for `instance` is what finding it
/// now answers (the epoch's duty: BrowserScope.activity_epoch).
inline fn stillSo(realm: runtime.Context, instance: *runtime.Instance) void {
    if (comptime builtin.mode != .debug) return;
    Counts.count(realm, .kept);
    const impl = implementation.get() orelse return;
    invariant.assert(realm.hasEngine() and instance.ctx.hasEngine(), @src());
    invariant.assert(impl.activity(instance) == .fully_active, @src());
}

/// `realm`'s global object, when it is known to be a Window whose associated
/// Document is fully active now: one compare. Null says nothing - ask
/// (`fullyActive`), and tell the realm what it was (`keepWindow`): DOM
/// "inner invoke" steps 2.6-2.8 ask it of two globals before every listener.
///
/// It needs no generation, where a task's document does: the epoch moved
/// before the Window could be freed (Navigables.forgetWindow, which its
/// teardown calls).
pub inline fn knownActiveWindow(realm: runtime.Context) ?*runtime.Instance {
    const scope = realm.browser_scope orelse return null;
    if (realm.activity.epoch != scope.activityEpoch()) return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(realm.activity.window orelse return null));
    if (comptime builtin.mode == .debug) invariant.assert(isGlobalOf(realm, window), @src());
    stillSo(realm, window);
    return window;
}

/// `realm`'s global object is `window`, whose associated Document was just
/// found fully active (`fullyActive`), for `knownActiveWindow`: an isolated
/// world's realm shares its page's Window, whose own realm `fullyActive`
/// told. Nothing for an answer that is not in the Window's own realm.
pub fn keepWindow(realm: runtime.Context, window: *runtime.Instance) void {
    if (realm == window.ctx) return;
    const scope = realm.browser_scope orelse return;
    if (window.ctx.browser_scope != scope or window.ctx.activity.epoch != scope.activityEpoch()) return;
    if (window.ctx.activity.window != @as(?*anyopaque, window)) return;
    realm.activity.at(scope.activityEpoch()).window = window;
}

/// A document of `realm`'s Browser that was fully active may not be any more:
/// every kept answer is over (BrowserScope.activity_epoch says what must call
/// it).
pub fn changed(realm: runtime.Context) void {
    if (realm.browser_scope) |scope| scope.activityChanged();
}

/// Debug builds: how often an answer was found and how often one kept was
/// used, per Browser - a BrowserScope supplement the tests read
/// (event_listener_list.DispatchCounts' shape). Nothing outside Debug.
pub const Counts = struct {
    fields: if (builtin.mode == .debug) Fields else void = if (builtin.mode == .debug) .{} else {},

    const Fields = struct {
        found: std.atomic.Value(u64) = .init(0),
        kept: std.atomic.Value(u64) = .init(0),
    };

    pub const Counter = enum { found, kept };

    pub fn init(_: std.mem.Allocator) Counts {
        return .{};
    }

    pub fn deinit(_: *Counts) void {}

    inline fn count(realm: runtime.Context, comptime counter: Counter) void {
        if (comptime builtin.mode == .debug) {
            const scope = realm.browser_scope orelse return;
            const self = scope.of(Counts) catch return;
            _ = @field(self.fields, @tagName(counter)).fetchAdd(1, .monotonic);
        }
    }

    /// `scope`'s count of `counter` (0 when none was made). Debug builds only.
    pub fn read(scope: *runtime.BrowserScope, comptime counter: Counter) u64 {
        if (comptime builtin.mode == .debug) {
            const self = scope.existing(Counts) orelse return 0;
            return @field(self.fields, @tagName(counter)).load(.monotonic);
        }
        return 0;
    }
};

comptime {
    if (builtin.mode != .debug and @sizeOf(Counts) != 0) @compileError("document_activity.Counts must be empty outside Debug");
}

/// Whether the document a task names is fully active now (`activity`).
pub fn fullyActive(document: *anyopaque, generation: u64) bool {
    return activity(document, generation) == .fully_active;
}

/// `object`'s relevant global, when it is a Window whose Document is not
/// fully active but may be again (`activity`: inactive - the back/forward
/// cache keeps it); null otherwise (fully active, gone, or a worker's realm,
/// which has no Document).
pub fn inactiveWindowOf(object: *runtime.Instance) ?*runtime.Instance {
    if (!object.ctx.isWindow()) return null;
    const record = object.ctx.getRealm() orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if (activity(global, runtime.SlabAllocator.generationOf(global)) != .inactive) return null;
    return global;
}

/// For a task that reached `object`'s loop from another thread - posted
/// through a sink, so it names no document - and is HTML's "queue a global
/// task" given `object`'s relevant global (a worker's message, error or
/// start for its Worker; a port's message): when that global is a Window
/// whose Document is not fully active but may be again, the task is queued
/// again as a global task naming the Window, and the window event loop keeps
/// it with the page - run at its restore, dropped at its eviction
/// (src/browser/event_loop.zig, `suspendDocument`). `source` is the task
/// source of the task it stands for - the caller's step names it. Whether it
/// was queued; the caller runs the steps now otherwise.
///
/// A post can name its Window itself (runtime.CrossThreadTask.global, lane
/// queuetask1), and the window event loop then classifies it as any task -
/// the Web Locks tasks, a port's notification and a worker's reports do
/// (lane keepdrop1: what their steps released ends with the owner's global,
/// so they may be dropped). What still asks here runs steps the loop must
/// not drop for a gone page (it would run them): the Cache API's answer
/// settles a removed frame's promise ([ruling queuetask1-7]).
pub fn queuedUntilFullyActive(object: *runtime.Instance, source: runtime.EventLoopTask.Source, callback: *const fn (?*anyopaque) void, drop: *const fn (?*anyopaque) void, context: *anyopaque) bool {
    const global = inactiveWindowOf(object) orelse return false;
    runtime.global_tasks.queueGlobalTask(global, source, callback, context, drop) catch return false;
    return true;
}

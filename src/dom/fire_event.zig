//! DOM 2.10 "firing events": the user agent's own dispatch, and what the
//! dispatcher keeps while it runs.
//!
//! Script's `dispatchEvent()` initializes isTrusted to false (DOM 2.8 step
//! 2); an event the engine fires - a script's load, an abort, a message, a
//! reported error - is dispatched with isTrusted true. Every engine fire site
//! went through `call_dispatchEvent`, so every one of them read
//! `isTrusted === false`.
//!
//! EventTarget installs the implementation, and every fire site reaches the
//! dispatcher here - an impl in EventTarget's own hierarchy (Node,
//! AbortSignal, Worker, ...) included: the impls boundary has no ancestor
//! exception (AGENTS.md).
//!
//! lint-impls: hook for EventTarget
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const engine = @import("engine");
const dictionaries = @import("dictionaries");
const event_construction = @import("event_construction.zig");
const event_path = @import("event_path.zig");
const event_listener_types = @import("event_listener_types.zig");
const event_timing = @import("event_timing.zig");
const event_dispatch = @import("event_dispatch.zig");
const any_world = event_dispatch.DispatchPath.any_world;
const Forgotten = event_dispatch.ActiveDispatch.Forgotten;

pub const Implementation = struct {
    dispatch_trusted_with_throws: *const fn (*runtime.Instance, *runtime.Instance, *bool) anyerror!bool,
    dispatch_trusted: *const fn (target: *runtime.Instance, event: *runtime.Instance) anyerror!bool,
    /// `dispatchForgotten`'s dispatch, with isTrusted `trusted`. `by`: in the caller's frame.
    dispatch_forgotten: *const fn (target: *runtime.Instance, event: *runtime.Instance, trusted: bool, by: *Forgotten) anyerror!bool,
    /// `dispatch_trusted` with DOM dispatch's "legacy target override flag"
    /// set: `window` is a Window, and its associated Document is the event's
    /// target while the Window's listeners run (DOM dispatch steps 5, 6.3).
    dispatch_trusted_legacy_target_override: *const fn (window: *runtime.Instance, event: *runtime.Instance) anyerror!bool,
    /// `dispatch_trusted` whose way up ends below the first parent of which `ends` says yes (`dispatchTrustedUpTo`).
    dispatch_trusted_up_to: *const fn (target: *runtime.Instance, event: *runtime.Instance, ends: *const fn (parent: *runtime.Instance) bool) anyerror!bool,
    /// `dispatch_trusted` reaching only the listeners of isolated world
    /// `world` (engine.WorldId; the main world is 0): a user agent's error
    /// report (`dispatchTrustedInWorld`).
    dispatch_trusted_in_world: *const fn (target: *runtime.Instance, event: *runtime.Instance, world: u32) anyerror!bool,
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by EventTarget's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// Dispatch `event` at `target` with isTrusted true. Every target exists, so
/// EventTarget has installed the implementation.
pub fn dispatchTrusted(target: *runtime.Instance, event: *runtime.Instance) !bool {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_trusted(target, event);
}

/// What the caller of `dispatchForgotten` says beside.
pub const Said = struct {
    /// The event is sent with isTrusted true. (Not a click() of a page's.)
    trusted: bool = true,
    /// The target's wrapper stays to the end of the dispatch, whatever its listeners let go of: what the caller itself keeps names
    /// it. The engine makes no handle for it then.
    target_stays: bool = false,
};

/// Dispatch `event`, which the caller made, at `target`, and forget it, as "fire an event" does with its own. TAKES the event: from
/// here it is its wrapper's, which a listener may have kept, and one that nothing wrapped is freed.
///
/// Its wrapper is kept for the listeners by this frame, and goes when nobody has it. (Another event's, `dispatchTrusted`'s, stays to
/// the end of the page's call or of the task below: what fires one may read it again, or send it again.)
pub fn dispatchForgotten(target: *runtime.Instance, event: *runtime.Instance, said: Said) !bool {
    const generation = runtime.SlabAllocator.generationOf(event);
    var by: Forgotten = .{ .target_stays = said.target_stays };
    // The wrapper it has is whoever's kept it, and may be nobody's once the hold is left: the event is not looked at then.
    defer if (by.holds) by.hold.leave() else event.releaseIfUnwrapped(generation);
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_forgotten(target, event, said.trusted, &by);
}

/// DOM 2.10 "fire an event" named `event_type`, which the event keeps as it is, at `target`: an Event made in its realm with `init`,
/// and sent. False when it was canceled.
///
/// No event is made that nobody can hear: it would be made, sent along its path and freed again, and a page cannot tell, but for the
/// place its type may have in `performance.eventCounts`, which it is given. A browser fires many of them: clicking a checkbox
/// fires `input` and `change`, and a page listens for one of the two if that. Blink, Gecko and WebKit make each and send it.
/// (Not for a type that the dispatch also tries by a legacy name, as animationend: nothing asks for that name here.)
pub fn fire(target: *runtime.Instance, comptime event_type: []const u8, init: dictionaries.EventInit) !bool {
    if (!event_path.mayHear(target, event_listener_types.known(event_type))) {
        event_timing.considerUnheard(target, event_type);
        return true;
    }
    return fireHeard(target, event_type, init, .{});
}

/// `fire`, for a caller that knows that somebody hears the event.
pub fn fireHeard(target: *runtime.Instance, comptime event_type: []const u8, init: dictionaries.EventInit, said: Said) !bool {
    return dispatchForgotten(target, try event_construction.newEvent(target.ctx, event_type, event_construction.eventInitFrom(init)), said);
}

/// Every trusted dispatch goes to `other` until the answer is restored: for a test that counts them.
pub fn overrideForTest(other: Implementation) Hook(?Implementation).Override {
    return implementation.overrideForTest(other);
}

/// EventTarget's own, for a test's override to call.
pub fn installedForTest() Implementation {
    return implementation.get().?;
}

/// The world a user agent's report of script of `realm` is dispatched to
/// (`dispatchTrustedInWorld`): the realm's isolated world (engine section
/// 4.2a) - or every listener (`DispatchPath.any_world`), with no check per
/// listener at all, for a Browser that made no isolated world. THE FAST
/// PATH: one load of BrowserScope.isolated_worlds_active.
pub fn reportWorldOf(realm: runtime.Context) u32 {
    const scope = realm.browserScope() orelse return any_world;
    if (!scope.isolated_worlds_active.load(.monotonic)) return any_world;
    return engine.worldOf(realm);
}

/// Dispatch `event` at `target` with isTrusted true, to the listeners of
/// world `world` only (engine section 4.2a: 0 is the main world) - HTML
/// "report an exception"'s error event, which Blink's ErrorEvent keeps for
/// the world of the script that threw: a listener of another world is
/// skipped (ErrorEvent::CanBeDispatchedInWorld, JSBasedEventListener::
/// Invoke). `DispatchPath.any_world` reaches every listener (`reportWorldOf`).
pub fn dispatchTrustedInWorld(target: *runtime.Instance, event: *runtime.Instance, world: u32) !bool {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_trusted_in_world(target, event, world);
}

/// Dispatch `event` at `target` with isTrusted true, on a path that ends below the first of its parents of which `ends` says yes: that one and what is above it
/// hear nothing, and are not in `composedPath()`. A press on what is in a disabled control is sent so (html/user_input.zig `dispatchPress`; GitHub #1721).
pub fn dispatchTrustedUpTo(target: *runtime.Instance, event: *runtime.Instance, ends: *const fn (parent: *runtime.Instance) bool) !bool {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_trusted_up_to(target, event, ends);
}

/// Dispatch `event` at the Window `window` with isTrusted true and the
/// legacy target override flag set: HTML fires the Window's load (the end
/// step 9.5), pageshow and pagehide ("fire a page transition event") and
/// unload ("unload" step 12) this way, so `event.target` is the Window's
/// associated Document while `currentTarget` is the Window - as Blink's
/// LocalDOMWindow::DispatchEvent(event, document()).
pub fn dispatchTrustedLegacyTargetOverride(window: *runtime.Instance, event: *runtime.Instance) !bool {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_trusted_legacy_target_override(window, event);
}

/// DOM dispatch with legacyOutputDidListenersThrowFlag, used by IndexedDB.
/// The boolean return still reports cancellation; did_throw reports throws,
/// and what the host did not let run to its end, or did not let begin: a
/// listener, or the microtasks behind it (EventTarget.zig).
pub fn dispatchTrustedWithThrows(target: *runtime.Instance, event: *runtime.Instance, did_throw: *bool) !bool {
    const impl = implementation.get() orelse return error.NotSupported;
    return impl.dispatch_trusted_with_throws(target, event, did_throw);
}

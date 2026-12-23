//! A node going away, told to the observers that observe it: intersection
//! observers and resize observers. What an observer observes is its own
//! interface's state, and a node's end is Node's to know: so each observer
//! interface installs its step here and Node calls them as a node is torn
//! down, and an observer whose last target went stops holding itself alive
//! (its pending activity: "an IntersectionObserver will remain alive until
//! ... the observer is not observing any targets"; Resize Observer 3.5, "a
//! ResizeObserver will remain alive until ... the observer is not observing
//! any targets"). WebKit does the same from Element::~Element():
//! disconnectFromIntersectionObservers() and disconnectFromResizeObservers(),
//! which reach IntersectionObserver::targetDestroyed and
//! ResizeObserver::targetDestroyed (Source/WebCore/page/ResizeObserver.cpp).
//!
//! One slot, a registration list: IntersectionObserver and ResizeObserver
//! each install once at process start (lane leak1, GitHub #174, [ruling
//! leak1-2]: the resize observers' step joined the list rather than adding
//! a slot of its own).
//!
//! Spec: https://w3c.github.io/IntersectionObserver/#lifetime
//! Spec: https://drafts.csswg.org/resize-observer-1/#lifetime
//!
//! lint-impls: hook for IntersectionObserver, ResizeObserver
const hook = @import("hook.zig");

const runtime = @import("runtime");
const Link = @import("same_object.zig").Link;

pub const Implementation = struct {
    target_destroyed: *const fn (node: *runtime.Instance) void,
    /// Whether an observer of the interface observes `node` now.
    observes: *const fn (node: *runtime.Instance) bool,
};

/// The observer interfaces' steps: IntersectionObserver's and
/// ResizeObserver's.
const max_implementations = 2;

var implementation: hook.Hook(hook.List(Implementation, max_implementations)) = .init(.empty);

/// Called by an observer interface's installHooks, once, at process start
/// (process_start.zig). Idempotent: the same step installs once.
pub fn install(impl: Implementation) void {
    const list = implementation.installing();
    if (list.contains(impl)) return;
    list.append(impl);
}

/// One observer more observes `target` from here on: the node says so itself, for a
/// teardown that would not tell them otherwise (dom.plain_teardown).
pub fn noteObserved(target: *runtime.Instance) void {
    const node = @import("node_base.zig").ofLiveNode(target) orelse return;
    node.traces_held.observed +|= 1;
}

/// The observation of `target` that `noteObserved` was told of has ended: `unobserve()`,
/// `disconnect()`. The last one leaves a node that ends as any other does. One told of as
/// many as it can count goes on saying that it is observed: its teardown asks them all, and
/// nobody misses anything.
pub fn noteUnobserved(target: Link) void {
    if (!target.isLive()) return;
    const node = @import("node_base.zig").ofLiveNode(target.instance) orelse return;
    const count = &node.traces_held.observed;
    if (count.* != @import("std").math.maxInt(@TypeOf(count.*))) count.* -= 1;
}

/// Whether any observer observes `node`: what its teardown would tell them. A
/// Debug build asks it of each node freed without one (dom.plain_teardown's
/// audit).
pub fn isObserved(node: *runtime.Instance) bool {
    for (implementation.read().slice()) |impl| if (impl.observes(node)) return true;
    return false;
}

/// `node` is being torn down. Nothing happens before any observer exists.
pub fn targetDestroyed(node: *runtime.Instance) void {
    for (implementation.read().slice()) |impl| impl.target_destroyed(node);
}

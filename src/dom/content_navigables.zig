//! What a navigable container's content navigable owes its container
//! document: while it loads it delays the document's load event, and when it
//! finishes loading, the container runs its load event steps.
//!
//! HTML §4.8.5: an iframe "potentially delays the load event" of its node
//! document while its content navigable's active document is not ready for
//! post-load tasks or the navigable "is delaying load events"; and
//! "completely finish loading" ends with the iframe load event steps. The
//! navigable - its ongoing navigation, its load state - is the container's
//! state, and Document, whose "the end" waits on it, reaches it here. The
//! container installs this hook and Document asks it. The shape of
//! `navigable_container.zig`.
//!
//! Spec: https://html.spec.whatwg.org/multipage/iframe-embed-object.html#potentially-delays-the-load-event
//!
//! lint-impls: hook for HTMLIFrameElement
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html_core = @import("html_core");
const browser_state = @import("browser_state.zig");

/// What the navigable containers supply.
pub const Implementation = struct {
    /// Whether any navigable container in `document` delays its load event.
    delays_load_event: *const fn (document: *runtime.Instance) bool,
    /// The container's load event steps ("iframe load event steps"), run as
    /// the last step of its content document's "completely finish loading".
    /// False when `container` is not one this implementation owns, and its
    /// caller fires the load event itself.
    run_load_event_steps: *const fn (container: *runtime.Instance) bool,
    /// HTML "stop loading" the navigable whose active document is
    /// `document`: its ongoing navigation ends, if a container owns one, and
    /// what its frames and it load.
    stop_loading: *const fn (document: *runtime.Instance, by: StoppedBy) void,
    /// Document.open step 8's condition: ongoing navigation is an ID.
    is_navigating: *const fn (document: *runtime.Instance) bool,
    /// Any ongoing navigation, a traversal and a reload too.
    is_leaving: *const fn (document: *runtime.Instance) bool,
    /// A resource in an active child document stopped delaying its load.
    load_delay_may_have_ended: *const fn (document: *runtime.Instance) void,
    /// window.stop() ended the load of `document`, a content navigable's
    /// active document, before its load event: the navigable stops delaying
    /// its container's document, whose load the container's load event steps
    /// would otherwise have released.
    load_stopped: *const fn (document: *runtime.Instance) void,
};

/// What stops a navigable.
pub const StoppedBy = enum {
    /// window.stop(): the load of its document is over.
    stop,
    /// The browser's own Stop, `stop` for its user: what the user has on its way ends too.
    user,
    /// document.open(), which writes the document anew: its load goes on with
    /// what is written.
    open,
};

var implementation: Hook(?Implementation) = .init(null);

/// Called by the container's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// "The end" step 8: whether anything a navigable container owns still
/// delays `document`'s load event.
pub fn delaysLoadEvent(document: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.delays_load_event(document);
}

/// A child's resource delay ended, including one in a script-created parser
/// that has not reached EOF. Its container document may now finish loading.
pub fn loadDelayMayHaveEnded(document: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    impl.load_delay_may_have_ended(document);
}

/// "Completely finish loading" step 4's task: the load event steps of
/// `container`. False when no installed container owns it.
pub fn runLoadEventSteps(container: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.run_load_event_steps(container);
}

/// HTML "stop loading" `document`'s node navigable, including aborting the
/// document and its descendants. Window.stop uses this unconditionally. Script
/// may run, and end the document.
pub fn stopLoading(document: *runtime.Instance, by: StoppedBy) void {
    const impl = implementation.get() orelse return;
    impl.stop_loading(document, by);
}

/// The document open steps, step 8: stop only if this document's node
/// navigable has an ongoing navigation ID, or a reload that waits, which is an
/// attempt to navigate from the moment it is asked for (html_core.navigation
/// .apply_history_step.reload; Chrome 160 and Safari 27.3 show what is written
/// then, Firefox 162 the page again). Ordinary open preserves fetches.
pub fn stopLoadingIfNavigating(document: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    if (impl.is_navigating(document) or reloadWaits(document)) impl.stop_loading(document, .open);
}

fn reloadWaits(document: *runtime.Instance) bool {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return false;
    const navigable = browser_state.browsingContextOf(window) orelse return false;
    return html_core.navigation.apply_history_step.reloadPendingFor(navigable);
}

/// Whether `document`'s node navigable has an ongoing navigation ID - a
/// navigation of it is under way. False with no owner installed.
pub fn isNavigating(document: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.is_navigating(document);
}

/// Whether `document`'s node navigable is on its way to another document, or to this one's address again.
pub fn isLeaving(document: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.is_leaving(document) or reloadWaits(document);
}

/// `document`'s load was stopped before its load event (window.stop()):
/// see Implementation.load_stopped.
pub fn loadStopped(document: *runtime.Instance) void {
    const impl = implementation.get() orelse return;
    impl.load_stopped(document);
}

test "without an installed implementation nothing delays a load event" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation nothing reads it.
    var document: runtime.Instance = undefined;
    try @import("std").testing.expect(!delaysLoadEvent(&document));
    try @import("std").testing.expect(!runLoadEventSteps(&document));
    loadDelayMayHaveEnded(&document);
    stopLoading(&document, .stop);
    stopLoadingIfNavigating(&document);
    loadStopped(&document);
}

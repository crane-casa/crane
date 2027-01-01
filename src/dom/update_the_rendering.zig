//! HTML 8.1.7.3 "update the rendering": its per-document steps, in the
//! spec's order, and the one way to ask for a rendering opportunity.
//!
//! A window event loop's rendering opportunity is the browser layer's
//! (src/browser/rendering.zig: the frame clock, the maps of animation frame
//! callbacks, the ordered list). The steps belong to the owners of the state
//! they read. An owner outside the impls (html.autofocus, html.focus,
//! dom.style) is called by the list directly; an owner that is an impl
//! installs its step here, once, at process start, so that the browser layer
//! never names the impl. A step nobody installed is skipped.
//!
//! Demand: Crane renders on demand, as every engine does (WebKit
//! `Page::scheduleRenderingUpdate`, Blink `ScheduleAnimation`, Gecko
//! `nsRefreshDriver::ScheduleRenderingPhase`): `requestFrame(document)` is how
//! any owner says that `document` has work for the next rendering
//! opportunity. A document with neither a request nor animation frame
//! callbacks gets no frame ("unnecessary rendering", step 4), and a loop no
//! document asks a frame of arms no timer. What script changes is no owner's
//! to say: it is noted, and looked at when the task is over (`noteChange`,
//! `look`).
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#update-the-rendering
//!
//! lint-impls: hook for Context, Document, IntersectionObserver, ViewTransition, Window
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const frame_viewers = @import("frame_viewers.zig");
const refcount = @import("refcount.zig");
const runtime = @import("runtime");
const platform = @import("platform");
const hr_time = @import("hr_time");
const Hook = @import("hook.zig").Hook;
const Known = @import("hook.zig").Known;

/// The per-document steps of "update the rendering", numbered as the spec
/// numbers them. Steps 1-5 (collect the documents, order them, filter the
/// non-renderable and the unnecessary) and step 15 (the unsafe style and
/// layout start time) are the loop's own, not a document's.
pub const Step = enum(u5) {
    /// 6. Reveal: "has been revealed", the pagereveal event.
    reveal = 6,
    /// 7. Flush autofocus candidates (top-level traversables' documents).
    flush_autofocus_candidates = 7,
    /// 8. CSSOM View "run the resize steps".
    resize = 8,
    /// 9. CSSOM View "run the scroll steps": dom.scroll_events (called
    /// directly by the rendering loop).
    scroll = 9,
    /// 10. CSSOM View "evaluate media queries and report changes".
    media_queries = 10,
    /// 11. Web Animations "update animations and send events": the
    /// animations module's (dom.animations, an owner outside the impls),
    /// which the list calls directly.
    animations = 11,
    /// 12. Fullscreen "run the fullscreen steps".
    fullscreen = 12,
    /// 13. The canvas context lost steps: dom.canvas_2d (called directly by
    /// the rendering loop).
    context_lost = 13,
    /// 14. Run the animation frame callbacks.
    animation_frame_callbacks = 14,
    /// 16. Style and layout, content-visibility proximity, ResizeObserver:
    /// ONE owner, `styleAndLayout` below, which the list calls directly and
    /// which runs the step's parts in their order. Never an installed hook.
    style_and_layout = 16,
    /// 17. The focus fixup.
    focus_fixup = 17,
    /// 18. CSS View Transitions "perform pending transition operations".
    view_transitions = 18,
    /// 19. Intersection Observer "run the update intersection observations
    /// steps".
    intersection_observations = 19,
    /// 20. Long Animation Frames "record rendering time": dom.frame_timing
    /// (called directly by the rendering loop, given step 15's
    /// style_and_layout_start_ns).
    rendering_time = 20,
    /// 21. Paint Timing "mark paint timing": dom.frame_timing (called
    /// directly by the rendering loop).
    paint_timing = 21,
    /// 22. Update the rendering or user interface (the host's: Crane draws
    /// nothing).
    update_ui = 22,
    /// 23. CSS Position 4 "process top layer removals": dom.top_layer
    /// (called directly by the rendering loop).
    top_layer_removals = 23,
};

/// What a step is given about the frame it runs in.
pub const Frame = struct {
    /// frameTimestamp: the event loop's "last render opportunity time", an
    /// unsafe monotonic moment in nanoseconds (the platform clock). A step
    /// that hands it to script converts it with the relative high
    /// resolution time of the document's relevant global.
    timestamp_ns: i64,
    /// HTML 8.1.7.3 step 15: `unsafeStyleAndLayoutStartTime`, captured right
    /// before step 16 (style and layout) in nanoseconds on the loop's clock,
    /// and passed to step 20 ("record rendering time"). 0 before step 15.
    style_and_layout_start_ns: i64 = 0,
};

/// One owner's step for one document. `document` is fully active and
/// renderable when the step starts; the step may run script, after which
/// the loop checks every document again before the next one.
pub const DocumentStep = *const fn (document: *runtime.Instance, frame: Frame) void;

// ============================================================================
// The refresh grid
// ============================================================================
//
// A display refreshes at moments `origin + k * interval`. A window event
// loop's rendering opportunities (src/browser/rendering.zig) and a dedicated
// worker's animation frames (html/worker_host.zig) both land on such a grid,
// so consecutive frames are whole refresh intervals apart, as a vsync's are.

/// 60 Hz, in nanoseconds: the refresh interval of the display Crane
/// emulates for a host that names none. The spec leaves the rate to the user
/// agent ("if the browser is attempting to achieve a 60Hz refresh rate, then
/// rendering opportunities occur at a maximum of every 60th of a second").
pub const default_refresh_interval_ns: i64 = 16_666_667;

/// The first refresh moment at or after `at`, on the grid from `origin`
/// with `interval` (all ns; `interval` > 0).
pub fn nextRefreshAtOrAfter(origin: i64, interval: i64, at: i64) i64 {
    const since = at - origin;
    if (since <= 0) return origin;
    return origin + (std.math.divCeil(i64, since, interval) catch |err| invariant.unexpected(err, @src())) * interval;
}

/// The latest refresh moment at or before `at`, on the grid from `origin`
/// with `interval` (all ns; `interval` > 0); `origin` before it.
pub fn latestRefreshAtOrBefore(origin: i64, interval: i64, at: i64) i64 {
    const since = at - origin;
    if (since <= 0) return origin;
    return origin + @divFloor(since, interval) * interval;
}

/// The least time between two rendering opportunities of which the second comes at no refresh: one step of the moments that a page reads (HR-Time 3.6 "coarsen time"),
/// so that no two frames ever have the same timestamp. Pages divide by the difference.
pub const least_between_ns: i64 = hr_time.DEFAULT_RESOLUTION_NS;

/// What the browser layer supplies: the event loop's half.
pub const Loop = struct {
    /// `document` has work for the next rendering opportunity of its
    /// event loop. Borrowed: the loop keeps its identity checked by slab
    /// generation, never a reference.
    request_frame: *const fn (document: *runtime.Instance) void,
    /// Something of `document` changed that somebody may wait for: the loop
    /// looks at it when the task it runs is over (`look`), and asks for a
    /// rendering opportunity if there is work for one. Borrowed, as
    /// `request_frame`. Null: `request_frame` serves.
    note_change: ?*const fn (document: *runtime.Instance) void = null,
    /// `document`'s Window has Event Timing entries to dispatch: a rendering
    /// opportunity that runs only "dispatch pending Event Timing entries"
    /// for the loop's documents, unless other work for a frame joins it
    /// (`request_frame`, an animation frame callback). It is not a rendering
    /// update `rendering_expected` counts ([ruling bindfix2-7]). Borrowed,
    /// as `request_frame`. Null: `request_frame` serves.
    request_event_timing_dispatch: ?*const fn (document: *runtime.Instance) void = null,
    /// The animations of `realm`'s event loop (dom.animations: the global
    /// animation list, the documents' timelines and event queues), owned by
    /// that loop; null for a realm no Browser loop runs.
    animation_registry: ?*const fn (realm: runtime.Context) ?*animations.Registry = null,
    /// The smooth scrolls of `realm`'s tab; null for a realm that no Browser loop runs.
    smooth_scrolls: ?*const fn (realm: runtime.Context) ?*smooth_scrolls.Registry = null,
    /// The latest refresh moment at or before now (monotonic ns) on the
    /// refresh grid of `realm`'s event loop: a document timeline's time
    /// before its document's first rendering opportunity.
    latest_refresh: ?*const fn (realm: runtime.Context) ?i64 = null,
    /// A script from a file of its own begins to run in `document`: a frame that a page waits for comes sooner among many of them (rendering.scripts_to_a_frame;
    /// GitHub #1759). Borrowed. Null: a frame comes with the display's refresh alone.
    script_from_file: ?*const fn (document: *runtime.Instance) void = null,
    /// Whether `document`'s own tab has a rendering opportunity armed or its
    /// rendering task queued: Long Animation Frames §3.2.1 "record task
    /// end time" step 7, "the user agent believes that updating the
    /// rendering of document's node navigable would have" a visible effect -
    /// for a task a script entry point or an event firing started
    /// (dom.frame_timing.recordPseudoTaskEndTime), where the window event
    /// loop's own task end asks it directly. An opportunity only Event
    /// Timing asked for (`request_event_timing_dispatch`) is not one.
    rendering_expected: ?*const fn (document: *runtime.Instance) bool = null,
    /// The clock of `realm`'s event loop: its Browser's (platform.
    /// browserClock - the testing platform's opt-in virtual clock), the one
    /// the window realm's HR-Time reads, so Long Animation Frames times every
    /// moment on it (dom.frame_timing; GH #573). Null for a realm no Browser
    /// loop runs.
    clock: ?*const fn (realm: runtime.Context) ?platform.BrowserClock = null,
};

const animations = @import("animations/registry.zig");
const smooth_scrolls = @import("smooth_scrolls.zig");

/// The animations of `realm`'s event loop (Loop.animation_registry).
pub fn animationRegistry(realm: runtime.Context) ?*animations.Registry {
    const impl = loop.get() orelse return null;
    const get = impl.animation_registry orelse return null;
    return get(realm);
}

/// The smooth scrolls of `realm`'s tab (Loop.smooth_scrolls).
pub fn smoothScrolls(realm: runtime.Context) ?*smooth_scrolls.Registry {
    const impl = loop.get() orelse return null;
    const get = impl.smooth_scrolls orelse return null;
    return get(realm);
}

/// The latest refresh moment at or before now of `realm`'s event loop
/// (Loop.latest_refresh).
pub fn latestRefresh(realm: runtime.Context) ?i64 {
    const impl = loop.get() orelse return null;
    const get = impl.latest_refresh orelse return null;
    return get(realm);
}

/// A script from a file of its own begins to run in `document`: a script element's with a `src`, classic or module, or a module that an import() brought. (The files
/// that a module imports are of its graph, which runs as one.)
pub fn scriptFromFile(document: *runtime.Instance) void {
    const impl = loop.get() orelse return;
    if (impl.script_from_file) |begins| begins(document);
}

/// Loop.rendering_expected for `document`: false for a document no Browser
/// loop runs.
pub fn renderingExpected(document: *runtime.Instance) bool {
    const impl = loop.get() orelse return false;
    const expected = impl.rendering_expected orelse return false;
    return expected(document);
}

/// Loop.clock for `realm`: its event loop's clock, the Browser's; the
/// platform's own clocks for a realm no Browser loop runs.
pub fn loopClock(realm: runtime.Context) platform.BrowserClock {
    const impl = loop.get() orelse return .real;
    const clock = impl.clock orelse return .real;
    return clock(realm) orelse .real;
}

const step_count = @typeInfo(Step).@"enum".field_names.len;

/// Whether this build asks the steps themselves what `look` says of them: Debug, the unit tests and the bug-finding runner.
const audits = builtin.mode == .debug;

// process-wide: function pointers the browser layer installs once at process start (crane.Process), the same for every Browser and thread
var loop: Known(Loop) = .init(null);
// process-wide: function pointers each step's owner installs once at process start (crane.Process); a frame's state is its event loop's and its documents', never this table's
var steps: Hook([24]?DocumentStep) = .init(@splat(null));

/// Called by the browser layer, once, at process start (process_start.zig).
pub fn installLoop(comptime impl: Loop) void {
    loop.install(impl);
}

/// Called by `step`'s owner, once, at process start (process_start.zig).
pub fn installStep(step: Step, document_step: DocumentStep) void {
    const table = steps.installing();
    // The same step again writes nothing (hook.zig, Hook.install).
    const slot = &table[@backingInt(step)];
    if (slot.* == null or slot.*.? != document_step) slot.* = document_step;
}

/// Ask `document`'s event loop for a rendering opportunity. Without an
/// installed loop - a document no Browser runs - nothing happens.
pub fn requestFrame(document: *runtime.Instance) void {
    const impl = loop.get() orelse return;
    impl.request_frame(document);
}

/// Ask `document`'s event loop for a rendering opportunity that dispatches
/// its Window's pending Event Timing entries (Event Timing 3.2, "dispatch
/// pending Event Timing entries", run right after mark paint timing) and
/// does nothing else (Loop.request_event_timing_dispatch; [ruling
/// bindfix2-7]). A browser needs no such request: its compositor makes
/// frames whether or not script changed anything, and Chrome, for one, asks
/// for presentation feedback for an event's frame (WindowPerformance, core/
/// timing/window_performance.cc, calls ChromeClient::NotifyPresentationTime
/// -> WebFrameWidgetImpl::NotifySwapAndPresentationTime -> cc::LayerTreeHost
/// ::QueueSwapPromise, third_party/blink/renderer/core/frame/
/// web_frame_widget_impl.cc, read 2026-11-29) - a frame with no update
/// breaks that promise (ReportTimeSwapPromise::DidNotSwap, COMMIT_NO_UPDATE)
/// and the entries are reported from a main-thread task. Crane renders only
/// when a document asks, so pending entries ask for this opportunity, which
/// no Long Animation Frames "rendering update coming" counts (Chrome reports
/// none for an input with no visible effect; tests/html/loaf1_input_task_
/// test.zig). Queue 52 (frame over-request) is the related work. Without an
/// installed loop - a document no Browser runs - nothing happens.
pub fn requestEventTimingDispatch(document: *runtime.Instance) void {
    const impl = loop.get() orelse return;
    const request = impl.request_event_timing_dispatch orelse return impl.request_frame(document);
    request(document);
}

// ============================================================================
// Who waits for a change, and what of one there is for them
// ============================================================================
//
// Five steps of an update find what script changed and nobody told them of:
//
// - 16.2.1, the style update, in a document that declares transitions or
//   animations: a style that changed may start one.
// - 16.2.5 and 19: Resize Observer gathers and Intersection Observer computes;
//   19 also the lazy load observer: a box that moved, came or went. The page
//   under a mouse that stands still waits for the same (html/still_pointer.zig),
//   and so do the timelines that go by the scrolling (dom.scroll_timelines).
// - 17, the focus fixup, which designates the viewport when the focused area
//   "is no longer a focusable area": a `:focus { display: none }` rule,
//   `disabled`, `hidden`, `inert`.
// - 16.2.1, the layout, where something is scrolled: it is moved back when there
//   is less of it (scroll_events.zig `settle`). And where a page that was loaded
//   again is shorter than it was: it goes on when it grows (fragment_scroll.zig
//   `grown`);
// - a scroll container that is snapped goes with what it is snapped to
//   (html.scroll_snap `settle`).
//
// The browsers know of a change when it happens and schedule the next frame
// there: Blink marks the style or the layout dirty (Document::
// ScheduleLayoutTreeUpdateIfNeeded, LocalFrameView::ScheduleRelayout ->
// ScheduleAnimation), and drops the focus in the lifecycle update that
// follows; Gecko asks its refresh driver for a style or layout flush
// (PresShell::SetNeedStyleFlush, SetNeedLayoutFlush); WebKit's own timers lay
// out, after which it schedules the ResizeObservations and
// IntersectionObservations rendering steps of a document that has observers
// (LocalFrameViewLayoutContext, Document::scheduleRenderingUpdate).
//
// Crane reads styles and boxes only when somebody asks for them and draws
// nothing, so nobody hears of a change but those above - and a client that has the
// tab's screencast (frame_viewers.zig), for which every change is one. While one of them
// waits, the document is WATCHED (refcount `DocumentCounts.version`): the next
// change of what is in it is noted, once, and looked at when the task that
// made it is over and its microtasks have run (`look`). Whoever waits is asked
// one question, whether there is something for it, and is given an update if
// there is. If there is nothing the document is watched again. An observer
// waits in every document of its tab: a box of a frame moves with the page
// around it, and an observer may observe what is in another document.
//
// So a change that nothing reads - a data-* attribute, a class that no rule
// names, a tree that is in no document yet - brings no update, as in the
// browsers, and neither does one that they only paint: a text, in a page
// whose one reason is the focus. (Before, every change of a watched document
// got the next frame, 62 a second and some 40,000 instructions each: GitHub
// #59; and before that an observer heard of a change only when something else
// brought a frame: GitHub #882.) The end of the task is the moment at which
// Long Animation Frames asks whether an update is coming ("record task end
// time", 3.2.1), so it is told what is so.

/// `document`'s focused area is now `element` (null: its viewport)
/// (dom.focused_area.set). An element can stop being focusable in the very
/// change that focused it (`:focus { display: none }`), so designating one
/// asks for a frame and starts the watch.
pub fn focusedAreaChanged(document: *runtime.Instance, element: ?*runtime.Instance) void {
    style_engine.resource_loading.stale(document);
    if (element == null) {
        // What `:focus` styled is styled otherwise from here on, and the
        // watch has other reasons than the focus.
        const waits = somebodyWaits(document);
        if (waits) requestFrame(document);
        refcount.watchRendering(document, waits);
        return;
    }
    refcount.watchRendering(document, true);
    requestFrame(document);
}

/// `document` declares CSS transitions or CSS animations (dom.style's gate):
/// its next change of a style can start one, which only its step-16 style
/// update would start if nobody reads the style, so it is watched from here
/// on. Asks for a frame now too.
pub fn watchStyle(document: *runtime.Instance) void {
    refcount.watchRendering(document, true);
    requestFrame(document);
}

/// Whether a ResizeObserver or an IntersectionObserver of `document`'s tab
/// observes something.
fn observed(document: *runtime.Instance) bool {
    const lists = @import("browser_object_lists.zig");
    const tab = runtime.TabScope.ofRealm(document.ctx);
    inline for (.{ .resize_observers, .intersection_observers }) |kind| {
        if (lists.existing(document, kind)) |observing| for (observing.slice()) |observer| {
            if (runtime.TabScope.ofRealm(observer.ctx) == tab) return true;
        };
    }
    return false;
}

/// Whether somebody hears of a change of `document`'s boxes at a rendering
/// opportunity and nowhere else: an element of it that remembers its size too.
pub fn boxesAreWaitedFor(document: *runtime.Instance) bool {
    return frameViewportsHeard(document) or style_engine.rememberedSizes(document) != null or @import("lazy_load_observer.zig").hasTargets(document) or @import("auto_sizes.zig").has(document) or @import("view_transitions.zig").isShown(document) or observed(document) or animations.hasProgress(document) or @import("html").still_pointer.isOver(document);
}

/// Whether something in a frame of `document`, or in a frame of one, hears of
/// the size of its viewport (NodeBase.DocumentBits.frame_viewports_heard).
fn frameViewportsHeard(document: *runtime.Instance) bool {
    return heardInFrames(document).viewport;
}

fn heardInFrames(document: *runtime.Instance) HeardAround {
    const node = @import("instance_bridge.zig").getNodeBase(document) orelse return .{};
    if (node.node_type != @import("node_base.zig").NodeBase.DOCUMENT_NODE) return .{};
    const bits = node.documentBits();
    return .{ .viewport = bits.frame_viewports_heard, .box = bits.frame_boxes_heard };
}

/// Whether something in `document`, a frame's, hears of the size of its
/// viewport at a rendering opportunity and nowhere else: its Window of
/// `resize` (step 8), what style_engine.viewportIsRead names (10 and
/// 16.2.1), a view transition, which another size ends, or an image that
/// chooses its file by it (environment_images).
pub fn viewportIsHeard(document: *runtime.Instance) bool {
    if (style_engine.viewportIsRead(document) or @import("view_transitions.zig").isShown(document) or @import("environment_images.zig").has(document)) return true;
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return false;
    return @import("window_globals.zig").hearsOfResize(window);
}

/// The viewport of `document` is a box of the page around it, and something
/// in it hears of its size: every document around it is watched, for a change
/// of its boxes.
pub fn watchAround(document: *runtime.Instance) void {
    watchAroundFor(document, .{ .viewport = true });
}

/// `document` is in a frame that has no box, and something in it hears when it has one: every document around it is watched, for a
/// change of its styles.
pub fn watchForBox(document: *runtime.Instance) void {
    watchAroundFor(document, .{ .box = true });
}

/// What a frame hears of the documents around it at a rendering opportunity: the size of its box, and whether it has one, which begins and
/// ends its CSS animations and transitions, and has its images and fonts asked for.
const HeardAround = struct { viewport: bool = false, box: bool = false };

fn watchAroundFor(document: *runtime.Instance, heard: HeardAround) void {
    var inner = document;
    while (true) {
        const container = @import("html").focus.containerOf(inner) orelse return;
        const around = (@import("interfaces").Node.get_ownerDocument(container) catch null) orelse return;
        const node = @import("instance_bridge.zig").getNodeBase(around) orelse return;
        if (heard.viewport) node.documentBits().frame_viewports_heard = true;
        if (heard.box) node.documentBits().frame_boxes_heard = true;
        refcount.watchRendering(around, true);
        inner = around;
    }
}

/// What somebody waited for in `document` has come: where nobody else waits, its next change is nobody's.
pub fn waitsNoMore(document: *runtime.Instance) void {
    if (!somebodyWaits(document)) refcount.watchRendering(document, false);
}

/// Whether somebody hears of a change of `document` at a rendering
/// opportunity and nowhere else.
fn somebodyWaits(document: *runtime.Instance) bool {
    // The lazy targets are read only of a live Document (its counts, which
    // the watch itself needs).
    if (refcount.documentCounts(document) == null) return false;
    return paint_timing.waits(document) or othersWait(document);
}

/// `somebodyWaits`, but for the page's first content.
fn othersWait(document: *runtime.Instance) bool {
    if (frame_viewers.any(document)) return true;
    return style_engine.declaresAnimations(document) or @import("focused_area.zig").get(document) != null or heardInFrames(document).box or boxesAreWaitedFor(document) or
        @import("scroll_events.zig").isScrolled(document) or @import("fragment_scroll.zig").isShort(document) or @import("html").scroll_snap.isSnapped(document) or
        style_engine.resource_loading.waitsForLines(document);
}

/// Something of `document`, which is watched, changed: it is looked at when
/// the task is over. The watch's (refcount.renderingWatchFired), and
/// `changed`'s.
pub fn noteChange(document: *runtime.Instance) void {
    // A page with nothing on it yet, whose first content alone is waited for: it is watched on, and there is nothing to look at.
    if (paint_timing.isBlank(document) and !othersWait(document)) return refcount.watchRendering(document, true);
    const impl = loop.get() orelse return;
    const note = impl.note_change orelse return impl.request_frame(document);
    note(document);
}

/// What `document` shows may have changed with no move of its tree version: a
/// style sheet, an image's size. Noted as a mutation is, when the document is
/// watched.
pub fn changed(document: *runtime.Instance) void {
    style_engine.resource_loading.stale(document);
    const counts = refcount.documentCounts(document) orelse return;
    counts.looks_otherwise = true;
    noteIfWatched(document, counts);
}

/// `changed`, where it is a state that selectors read: the focus, or where the pointer is.
pub fn stateChanged(document: *runtime.Instance) void {
    paint_timing.stateMoved(document);
    style_engine.resource_loading.stale(document);
    boxesMayMove(document);
}

/// `changed` where no other image or font is asked for: an animation of
/// something in `document` has other values (dom.animations.registry).
pub fn boxesMayMove(document: *runtime.Instance) void {
    noteIfWatched(document, refcount.documentCounts(document) orelse return);
}

fn noteIfWatched(document: *runtime.Instance, counts: *refcount.DocumentCounts) void {
    if (!counts.version.rendering_watch) return;
    counts.version.rendering_watch = false;
    noteChange(document);
}

/// What `look` found.
pub const Look = enum {
    /// An update of the rendering has something to do.
    work,
    /// It would do nothing: the next change is noted.
    nothing,
    /// And nobody waits any more.
    nobody,
};

/// The loop's, when a task is over in which something of `document` changed:
/// whether that is anything to whoever waits. HTML 8.1.7.3, step 4,
/// "unnecessary rendering": "the user agent believes that updating the
/// rendering of doc's node navigable would have no visible effect". Resolves
/// no style, lays nothing out and runs no script; where one of those would be
/// needed to know, there is work.
pub fn look(document: *runtime.Instance) Look {
    const counts = refcount.documentCounts(document) orelse return .nobody;
    // Somebody sees the page: what changed is to be seen, for all that is known here.
    if (frame_viewers.any(document)) return .work;
    // The images and the fonts that its styles use, which only an update looks
    // for; what made that pending noted the change.
    if (style_engine.resource_loading.waits(document)) return .work;
    // Its first content may have come, which the step "mark paint timing" looks for (Paint Timing 5.3.2).
    if (paint_timing.isDue(document, counts.version.tree)) return .work;
    var waits = paint_timing.waits(document);
    if (style_engine.declaresAnimations(document)) {
        waits = true;
        if (style_engine.updateWaits(document)) return .work;
    }
    // Nobody waits for the boxes of a document that no observer was asked
    // about, whatever the tab observes elsewhere.
    if (counts.boxes_asked and boxesAreWaitedFor(document)) {
        waits = true;
        if (@import("html").layout_reads.boxesMoved(document)) return .work;
    }
    const scroll_events = @import("scroll_events.zig");
    if (scroll_events.isScrolled(document)) {
        waits = true;
        if (scroll_events.mayMove(document)) return .work;
    }
    if (@import("fragment_scroll.zig").isShort(document)) {
        waits = true;
        if (!@import("html").layout_reads.isCurrent(document)) return .work;
    }
    if (@import("html").scroll_snap.isSnapped(document)) {
        waits = true;
        if (!@import("html").layout_reads.isCurrent(document)) return .work;
    }
    if (style_engine.resource_loading.waitsForLines(document)) {
        waits = true;
        if (style_engine.resource_loading.linesMayEndElsewhere(document)) return .work;
    }
    // What hears of a style that moved: the frames, which may be shown now or hidden, and the focus.
    const framed = heardInFrames(document).box;
    const focused = @import("focused_area.zig").get(document) != null;
    if (framed or focused) {
        waits = true;
        const moved = style_engine.stylesMoved(document);
        if (moved and framed) return .work;
        const focus = @import("html").focus;
        if (moved and focus.fixupWaits(document)) {
            style_engine.stylesStillMoved(document);
            return .work;
        }
        if (focused and focus.fixupWaitsForBoxes(document)) return .work;
        if (audits and focused and focus.fixupActs(document)) invariant.fail(@src(), "nothing was found that takes the focus from an element that is no focusable area any more");
    }
    return if (waits) .nothing else .nobody;
}

/// The loop's, for each document of an update, before the first of those who
/// wait are told (the resize steps, 8): what changes from here on is looked at
/// when the update is over, and each who is told says about which boxes
/// (html.layout_reads.asked). `forgetFrames` for each of the documents first.
pub fn watch(document: *runtime.Instance) void {
    const counts = refcount.documentCounts(document) orelse return;
    counts.boxes_asked = false;
    if (somebodyWaits(document)) counts.version.rendering_watch = true;
    if (@import("html").focus.containerOf(document) == null) return;
    const heard: HeardAround = .{ .viewport = viewportIsHeard(document), .box = style_engine.declaresAnimations(document) or style_engine.resource_loading.waitsForBox(document) or paint_timing.waitsForFrame(document) };
    if (heard.viewport or heard.box) watchAroundFor(document, heard);
}

/// What the frames of `document` hear of is found again (`watch`).
pub fn forgetFrames(document: *runtime.Instance) void {
    const node = @import("instance_bridge.zig").getNodeBase(document) orelse return;
    node.documentBits().frame_viewports_heard = false;
    node.documentBits().frame_boxes_heard = false;
}

// ============================================================================
// Step 16: style and layout
// ============================================================================

/// HTML "update the rendering" step 16 for `document` (one doc of docs):
/// the step's one owner. Crane lays nothing out (layout is the host's), so
/// of "recalculate styles and update layout for doc" (16.2.1) what remains
/// is the style half and what the browsers do in the same lifecycle update,
/// in this order:
///
/// 1. Recalculate styles: for a document that declares CSS transitions or
///    CSS animations, the document-wide style change event (dom.style
///    recalculateStyles: every element resolved, which makes, updates and
///    cancels CSS animations and transitions, CSS Animations 1 section 2 and
///    CSS Transitions 1 section 3), then those whose element left the
///    document are canceled (dom.animations css_transitions.sweep and
///    css_animations.sweep). Blink Document::UpdateStyleAndLayoutTree with
///    CSSAnimations::CalculateAnimationUpdate and CalculateTransitionUpdate.
///    A document that declares none gets no update: nothing in it can start
///    one (dom.style's gate).
/// 2. The used CSS resources: the images and fonts the styles now use are
///    selected (dom.style resource_loading), after the animation frame
///    callbacks and their microtasks, never by a style getter.
/// 3. The pending animations: every animation `document` times whose play
///    or pause task still waits completes it with this update's timeline
///    time - the transitions and CSS animations part 1 made among them
///    (dom.animations.commitPendingAnimations; Blink
///    PendingAnimations::Update after the style and layout update).
///
/// 4. 16.2.2-16.2.4: the elements whose `content-visibility` says `auto` are looked
///    at, whether they are near the viewport (CSS Contain 2 4; html.relevant_contents),
///    and the page is laid out again while one is there that nobody had looked at.
///    Those whose `contain-intrinsic-size` says `auto` remember how large
///    they are (CSS Sizing 4 5.2.1; html.layout_reads.rememberSizes), which Blink
///    has its first ResizeObserver do. Then
///    16.2.5-16.3, Resize Observer: gather the active resize observations
///    at depth 0, broadcast them while there are any (the observers'
///    callbacks), then report the loop error for any skipped
///    (dom.resize_observations, which ResizeObserver installs). Blink runs
///    them after its style and layout update and the pending animations
///    (LocalFrameView::RunResizeObserverSteps). What else was found of the viewport's
///    proximity takes effect behind them, for the next frame.
///
/// 5. The scroll and the view progress timelines whose places moved since step 11
///    are looked at again, and their animations go with them
///    (animations.registry.sampleAgain).
///
/// 6. Whether the first of the page's content is seen (dom.paint_timing `look`).
///
/// The steps may run script (a ready
/// promise's `then` getter, an observer's callback): the list checks every
/// document again before the next one.
///
/// Spec: https://html.spec.whatwg.org/multipage/webappapis.html#update-the-rendering
pub fn styleAndLayout(document: *runtime.Instance, frame: Frame) void {
    _ = frame;
    // 1.
    if (style_engine.declaresAnimations(document)) {
        @import("engine").runStepsOf(document.ctx, recalculateStyles, document) catch {};
    }
    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): Blink's lifecycle update recalculates slot assignment and
    // pseudo-elements here, and its agents report what changed.
    const inspector_probes = @import("inspector_probes.zig");
    if (inspector_probes.active()) inspector_probes.renderingUpdated(document);
    // 2.
    @import("style/resource_loading.zig").updateRendering(document);
    // 3.
    animations.commitPendingAnimations(document);
    // What was found of a drawing before the change that this frame is for (Crane's own: the browsers' layout keeps it and is told).
    @import("svg_geometry.zig").Kept.sweep(document);
    // What is scrolled, where there is less of it, and a page that is to go on, where there is more.
    @import("fragment_scroll.zig").grown(document);
    @import("scroll_events.zig").settle(document);
    // 4.
    const html = @import("html");
    // (A layout moves what its scroll containers are snapped to, CSS Scroll Snap 1 4.1.3, and nobody may read where they are.)
    if (html.scroll_snap.isSnapped(document)) html.scroll_snap.settle(document);
    while (html.relevant_contents.look(document)) {}
    html.layout_reads.rememberSizes(document);
    @import("resize_observations.zig").run(document);
    // 5. The timelines that go by the scrolling, where a box of theirs has moved in all this (Scroll-driven Animations 1 5.1: "we check for layout changes after dispatching any
    // ResizeObservers intentionally to take programmatically sized elements into account").
    animations.sampleAgain(document);
    html.relevant_contents.settle(document);
    // 6. Whether the page shows the first of its content now, which "mark paint timing" tells (step 21).
    paint_timing.look(document);
}

/// The styles of `document`, brought up to date apart from its frames, and what
/// they use asked for: Document asks as its parser ends, and once more when
/// nothing else holds its `load` event back.
///
/// What the page changes from then on starts its transitions from what it had
/// until then (GitHub #1378). CSS Transitions 1, 3, "does not define when a
/// style change event occurs". Asked of a page before its first frame (December
/// 29, 2026): what a load listener changes has a transition in Chrome 160,
/// Firefox 162 and Safari 27.3; what a timer changes that comes behind
/// DOMContentLoaded has one in Chrome and Safari; and what a script or
/// DOMContentLoaded itself changes has none anywhere. Both here: a timer of
/// the page may come before a load that waits for a picture. The first frame
/// finds the styles as they are and makes none of them again. As in step 16,
/// where nothing of the document may start a transition or an animation nobody
/// could tell, and none is made.
///
/// The images and the fonts that the styles use are part of the page: its load
/// event waits for them (GitHub #1418), as in all three browsers, which start
/// those loads where they make a style. So the styles of a document that
/// names an image or a font are made here as well (dom.style resource_loading,
/// `updateForSelection`).
///
/// A client's DOM and CSS agents are told as in step 16: one that goes on at the
/// load has heard of the page's sheets (GitHub #1407; Chrome 160 tells of them
/// between DOMContentLoaded and the load event).
pub fn styleAsItLoads(document: *runtime.Instance) void {
    if (style_engine.declaresAnimations(document)) {
        @import("engine").runStepsOf(document.ctx, recalculateStyles, document) catch {};
    }
    const inspector_probes = @import("inspector_probes.zig");
    if (inspector_probes.active()) inspector_probes.renderingUpdated(document);
    @import("style/resource_loading.zig").updateRendering(document);
}

fn recalculateStyles(context: ?*anyopaque) void {
    const document: *runtime.Instance = @ptrCast(@alignCast(context orelse return));
    style_engine.recalculateStyles(document);
    @import("animations/css_animations.zig").settleNames(document);
    animations.sweep(document);
}

const style_engine = @import("style/engine.zig");
const paint_timing = @import("paint_timing.zig");

/// Run `step` for `document`, if its owner installed it. The loop's.
pub fn run(step: Step, document: *runtime.Instance, frame: Frame) void {
    const installed = steps.read()[@backingInt(step)] orelse return;
    installed(document, frame);
}

/// Whether `step`'s owner installed it.
pub fn isInstalled(step: Step) bool {
    return steps.read()[@backingInt(step)] != null;
}

test "the steps keep the spec's numbers and order" {
    comptime {
        std.debug.assert(step_count == 17);
        var previous: u5 = 0;
        for (@typeInfo(Step).@"enum".field_values) |field_value| {
            std.debug.assert(field_value > previous);
            previous = field_value;
        }
    }
    try std.testing.expectEqual(@as(u5, 6), @backingInt(Step.reveal));
    try std.testing.expectEqual(@as(u5, 14), @backingInt(Step.animation_frame_callbacks));
    try std.testing.expectEqual(@as(u5, 17), @backingInt(Step.focus_fixup));
    try std.testing.expectEqual(@as(u5, 23), @backingInt(Step.top_layer_removals));
}

test "refresh moments are a grid from its origin" {
    try std.testing.expectEqual(@as(i64, 1_000), nextRefreshAtOrAfter(1_000, 100, 500));
    try std.testing.expectEqual(@as(i64, 1_000), nextRefreshAtOrAfter(1_000, 100, 1_000));
    try std.testing.expectEqual(@as(i64, 1_100), nextRefreshAtOrAfter(1_000, 100, 1_001));
    try std.testing.expectEqual(@as(i64, 1_300), nextRefreshAtOrAfter(1_000, 100, 1_250));
    try std.testing.expectEqual(@as(i64, 1_200), latestRefreshAtOrBefore(1_000, 100, 1_299));
    try std.testing.expectEqual(@as(i64, 1_300), latestRefreshAtOrBefore(1_000, 100, 1_300));
    try std.testing.expectEqual(@as(i64, 1_000), latestRefreshAtOrBefore(1_000, 100, 10));
}

test "without an installed loop a frame request does nothing, and an uninstalled step is skipped" {
    const loop_override = loop.overrideForTest(null);
    defer loop_override.restore();
    const steps_override = steps.overrideForTest(@splat(null));
    defer steps_override.restore();
    // Never dereferenced: with nothing installed nothing reads the document.
    var document: runtime.Instance = undefined;
    requestFrame(&document);
    requestEventTimingDispatch(&document);
    run(.reveal, &document, .{ .timestamp_ns = 0 });
    try std.testing.expect(!isInstalled(.reveal));
}

test "an installed step runs for its document with the frame" {
    const override = steps.overrideForTest(@splat(null));
    defer override.restore();
    const Probe = struct {
        var seen: ?*runtime.Instance = null;
        var timestamp: i64 = 0;
        fn step(document: *runtime.Instance, frame: Frame) void {
            seen = document;
            timestamp = frame.timestamp_ns;
        }
    };
    installStep(.reveal, &Probe.step);
    var document: runtime.Instance = undefined;
    run(.reveal, &document, .{ .timestamp_ns = 42 });
    try std.testing.expect(Probe.seen == &document);
    try std.testing.expectEqual(@as(i64, 42), Probe.timestamp);
    run(.scroll, &document, .{ .timestamp_ns = 7 });
    try std.testing.expectEqual(@as(i64, 42), Probe.timestamp);
}

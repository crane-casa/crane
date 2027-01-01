//! CSSOM View §13.2 "Scrolling": each Document's list of pending scroll
//! events and HTML "update the rendering" step 9 ("run the scroll steps").
//!
//! Spec: https://drafts.csswg.org/cssom-view/#scrolling-events
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#update-the-rendering
//!
//! Storage lives in a per-Browser `BrowserScope` supplement (`Pending`), made
//! only when a viewport or element actually scrolls. On every idle rendering
//! opportunity `runScrollSteps` is a read-only check that allocates nothing.
//!
//! Sub-steps that require a renderer / layout geometry (`needs-renderer`):
//! - CSSOM View §13.2 step 1.2 & steps 2.2–2.3: `scrollsnapchange` and
//!   `scrollsnapchanging` (`SnapEvent`) depend on scroll-snap container box
//!   geometry and eventual snap targets (CSS Scroll Snap 2).
//!
//! A renderer that lays out moves positions too (`settle`), and says so through
//! `queueViewportScroll` and `queueTargetScroll` (dom.layout_source).

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const same_object = @import("same_object.zig");
const fire_event = @import("fire_event.zig");
const node_holds = @import("node_holds.zig");
const smooth_scrolls = @import("smooth_scrolls.zig");
const update_the_rendering = @import("update_the_rendering.zig");

const Instance = runtime.Instance;
const Point = @import("platform").Point;

pub const EventType = enum {
    scroll,
    scrollend,
};

pub const Target = union(enum) {
    /// The Document itself (viewport scroll): fires a bubbling event at
    /// `document`, which bubbles up to its Window (CSSOM View §13.2 step 2.1).
    document,
    /// An Element or VisualViewport: fires a non-bubbling event at the target
    /// (CSSOM View §13.2 step 2.4).
    other: same_object.Link,

    fn eql(a: Target, b: Target) bool {
        return switch (a) {
            .document => b == .document,
            .other => |al| switch (b) {
                .document => false,
                .other => |bl| al.instance == bl.instance and al.generation == bl.generation,
            },
        };
    }
};

const PendingEvent = struct {
    document: same_object.Link,
    target: Target,
    event_type: EventType,
    /// Where the box was before the first of the layouts that scrolled it, if nobody else did since the page heard of it last (`queueLayoutScroll`).
    from: ?Point = null,
};

const Box = struct {
    document: same_object.Link,
    target: Target,

    fn isLive(self: Box) bool {
        return self.document.isLive() and switch (self.target) {
            .document => true,
            .other => |link| link.isLive(),
        };
    }

    fn isOf(self: Box, document: *Instance) bool {
        return self.isLive() and self.document.instance == document;
    }

    fn isAt(self: Box, place: Point) bool {
        const reads = @import("html").layout_reads;
        const at = switch (self.target) {
            .document => reads.viewportScrollPosition(self.document.instance) orelse return true,
            .other => |link| reads.scrollPosition(link.instance),
        };
        return at.x == place.x and at.y == place.y;
    }
};

/// Per-Browser supplement holding pending scroll events across its documents.
/// Created lazily on the first scroll; never created by `runScrollSteps` or
/// `hasPending`.
pub const Pending = struct {
    allocator: Allocator,
    /// CSSOM View §13.2: pending scroll events, in insertion order.
    events: std.ArrayListUnmanaged(PendingEvent) = .empty,
    /// CSSOM View §13.2 step 1: scrolling boxes whose scroll completed since
    /// the last scroll steps ran (emit `scrollend` at step 1).
    completed: std.ArrayListUnmanaged(Box) = .empty,
    /// What was scrolled, and was not found at its origin again since (`settle`).
    scrolled: std.ArrayListUnmanaged(Box) = .empty,
    /// What a finger scrolls that has not lifted: its scroll is not completed (`gestureBegins`).
    held: ?Box = null,
    /// How many scrolls there have been (`count`).
    scrolls: u64 = 0,

    pub fn init(allocator: Allocator) Pending {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Pending) void {
        self.events.deinit(self.allocator);
        self.completed.deinit(self.allocator);
        self.scrolled.deinit(self.allocator);
    }

    fn eventOf(self: *const Pending, doc: same_object.Link, target: Target, event_type: EventType) ?*PendingEvent {
        for (self.events.items) |*item| {
            if (item.document.instance == doc.instance and
                item.document.generation == doc.generation and
                item.event_type == event_type and
                item.target.eql(target)) return item;
        }
        return null;
    }

    /// `from`: a layout scrolled the box from there. Null where anybody else did, or there is nothing to say.
    fn appendEventUnique(self: *Pending, doc: same_object.Link, target: Target, event_type: EventType, from: ?Point) void {
        if (self.eventOf(doc, target, event_type)) |event| {
            if (from == null) event.from = null;
            return;
        }
        self.events.append(self.allocator, .{
            .document = doc,
            .target = target,
            .event_type = event_type,
            .from = from,
        }) catch {};
    }

    /// The boxes of `doc` that layouts have scrolled, and that are where they were before the first of these: the page hears nothing of them. (What it does about a scroll
    /// may be such a thing itself, a line that is shown and hidden again: it would hear of its own without an end.)
    fn forgetWhatIsBack(self: *Pending, doc: same_object.Link) void {
        var i = self.events.items.len;
        while (i > 0) {
            i -= 1;
            // (A read of a place may lay out, and add to these.)
            const event = self.events.items[i];
            if (event.document.instance != doc.instance or event.document.generation != doc.generation) continue;
            const from = event.from orelse continue;
            const box: Box = .{ .document = event.document, .target = event.target };
            if (!box.isLive() or !box.isAt(from)) continue;
            _ = self.events.orderedRemove(i);
            for (self.completed.items, 0..) |one, k| if (one.document.instance == doc.instance and one.target.eql(event.target)) {
                _ = self.completed.orderedRemove(k);
                break;
            };
        }
    }

    fn appendCompletedUnique(self: *Pending, doc: same_object.Link, target: Target) void {
        for (self.completed.items) |item| {
            if (item.document.instance == doc.instance and
                item.document.generation == doc.generation and
                item.target.eql(target)) return;
        }
        self.completed.append(self.allocator, .{ .document = doc, .target = target }) catch {};
    }

    fn isHeld(self: *const Pending, box: Box) bool {
        if (box.isLive() and smooth_scrolls.goal(box.document.instance, switch (box.target) {
            .document => null,
            .other => |link| link.instance,
        }) != null) return true;
        const held = self.held orelse return false;
        return held.isOf(box.document.instance) and box.document.isLive() and held.target.eql(box.target);
    }

    fn appendScrolled(self: *Pending, box: Box) void {
        var i = self.scrolled.items.len;
        while (i > 0) {
            i -= 1;
            const other = self.scrolled.items[i];
            if (!other.isLive()) {
                _ = self.scrolled.swapRemove(i);
            } else if (other.document.instance == box.document.instance and other.target.eql(box.target)) return;
        }
        self.scrolled.append(self.allocator, box) catch {};
    }
};

// ============================================================================
// What is scrolled when there is less of it
// ============================================================================
//
// A layout moves a scrolling box back that is scrolled past the end of its contents, and one whose contents grow above what is seen along
// with that (CSS Scroll Anchoring 1; GitHub #2249), and the box hears of it as of any scroll (protocol 6.9 LayoutSource.scrolled). The
// browsers lay out in every update of the rendering. Crane does when somebody asks for a box, and so what is scrolled in a document waits
// there with the others who hear of a change at a rendering opportunity and nowhere else (update_the_rendering.zig): the document is laid
// out in the next one if its layout is not current any more. That somebody listens is not asked: what a box is held by is chosen anew in
// each frame, among what is there then, and a frame that was left out would be seen in where it is scrolled to.

/// Whether something of `document` is scrolled.
pub fn isScrolled(document: *Instance) bool {
    const state = runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return false;
    for (state.scrolled.items) |box| if (box.isOf(document)) return true;
    return false;
}

/// Whether a layout of `document` made now may move something that is scrolled. Lays nothing out.
pub fn mayMove(document: *Instance) bool {
    return isScrolled(document) and !@import("html").layout_reads.isCurrent(document);
}

/// Of HTML 8.1.7.3 step 16.2.1, "recalculate styles and update layout for doc", what `mayMove` says there is: its events are those of the
/// next update, as the browsers' are.
pub fn settle(document: *Instance) void {
    if (!mayMove(document)) return;
    @import("html").layout_reads.settleScrolls(document);
    const state = runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return;
    var i = state.scrolled.items.len;
    while (i > 0) {
        i -= 1;
        const box = state.scrolled.items[i];
        if (!box.isLive() or (box.isOf(document) and box.isAt(.{}))) _ = state.scrolled.swapRemove(i);
    }
}

/// CSSOM View §13.2: "Whenever a viewport gets scrolled" (steps 1–4) plus
/// instant-scroll completion (`scrollend` per "perform a scroll" step 7.1).
/// Called only when the viewport's scroll position actually changed.
pub fn queueViewportScroll(document: *Instance) void {
    const scope = runtime.BrowserScope.ofInstance(document);
    const state = scope.of(Pending) catch return;
    const doc_link = same_object.Link.to(document);
    state.scrolls +%= 1;
    // Steps 3–4: deduplicated append of (doc, "scroll").
    state.appendEventUnique(doc_link, .document, .scroll, null);
    // Instant viewport scroll completes immediately: record for step 1's
    // scrollend append.
    state.appendCompletedUnique(doc_link, .document);
    state.appendScrolled(.{ .document = doc_link, .target = .document });
    update_the_rendering.requestFrame(document);
}

/// CSSOM View §13.2: "Whenever an element gets scrolled" / "Whenever a visual
/// viewport gets scrolled" (steps 1–4). `completed` records whether the scroll
/// also finished so step 1 queues `scrollend`.
pub fn queueTargetScroll(document: *Instance, target: *Instance, completed: bool) void {
    const scope = runtime.BrowserScope.ofInstance(document);
    const state = scope.of(Pending) catch return;
    const doc_link = same_object.Link.to(document);
    const target_ref: Target = if (target == document) .document else .{ .other = same_object.Link.to(target) };
    state.scrolls +%= 1;
    state.appendEventUnique(doc_link, target_ref, .scroll, null);
    if (completed) state.appendCompletedUnique(doc_link, target_ref);
    state.appendScrolled(.{ .document = doc_link, .target = target_ref });
    update_the_rendering.requestFrame(document);
}

/// A smooth scroll of `target` went a step in this frame (smooth_scrolls.zig), whose scroll steps are to come.
pub fn noteStep(document: *Instance, target: *Instance) void {
    const state = runtime.BrowserScope.ofInstance(document).of(Pending) catch return;
    const box: Box = .{ .document = .to(document), .target = if (target == document) .document else .{ .other = .to(target) } };
    state.scrolls +%= 1;
    state.appendEventUnique(box.document, box.target, .scroll, null);
    state.appendScrolled(box);
}

/// And this was its last.
pub fn noteEnd(document: *Instance, target: *Instance) void {
    const state = runtime.BrowserScope.ofInstance(document).of(Pending) catch return;
    state.appendCompletedUnique(.to(document), if (target == document) .document else .{ .other = .to(target) });
}

/// A layout scrolled `target`, an element of `document` or the document itself for its viewport, which was at `from`: the end of what it has came
/// nearer, or what it is held by was moved. As any other scroll, but that the page hears nothing of a box that is back there when it would.
pub fn queueLayoutScroll(document: *Instance, target: *Instance, from: Point) void {
    const state = runtime.BrowserScope.ofInstance(document).of(Pending) catch return;
    const doc_link = same_object.Link.to(document);
    const target_ref: Target = if (target == document) .document else .{ .other = same_object.Link.to(target) };
    state.scrolls +%= 1;
    state.appendEventUnique(doc_link, target_ref, .scroll, from);
    state.appendCompletedUnique(doc_link, target_ref);
    state.appendScrolled(.{ .document = doc_link, .target = target_ref });
    update_the_rendering.requestFrame(document);
}

/// A finger scrolls `target`, an element of `document` or the document itself for its page, until it lifts (`gestureEnds`). CSSOM View
/// 5: "User gestures like touch panning or trackpad scrolling aren't complete until pointers or keys have released." So the box
/// hears a `scroll` in each frame and one `scrollend`. A Browser has one finger that scrolls: with a second one the gesture is the page's.
pub fn gestureBegins(document: *Instance, target: *Instance) void {
    const state = runtime.BrowserScope.ofInstance(document).of(Pending) catch return;
    smooth_scrolls.end(document, if (target == document) null else target);
    state.held = .{ .document = same_object.Link.to(document), .target = if (target == document) .document else .{ .other = same_object.Link.to(target) } };
}

/// The finger has lifted, whose gesture began in the Browser of `node`.
pub fn gestureEnds(node: *Instance) void {
    const state = runtime.BrowserScope.ofInstance(node).existing(Pending) orelse return;
    const held = state.held orelse return;
    state.held = null;
    if (!held.isLive()) return;
    for (state.completed.items) |box| if (box.isOf(held.document.instance)) return update_the_rendering.requestFrame(held.document.instance);
}

/// Whether a finger scrolls `box` of `document`, or the document itself for its page, that has not lifted yet, or a smooth scroll that is not over.
pub fn isHeld(document: *Instance, box: *Instance) bool {
    if (smooth_scrolls.goal(document, if (box == document) null else box) != null) return true;
    const state = runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return false;
    if (state.held == null) return false;
    return state.isHeld(.{ .document = same_object.Link.to(document), .target = if (box == document) .document else .{ .other = same_object.Link.to(box) } });
}

/// How many times something has scrolled in the pages of `document`'s Browser:
/// a number that is another one after a scroll.
pub fn count(document: *Instance) u64 {
    return (runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return 0).scrolls;
}

/// Read-only: whether `document` has any pending scroll or scrollend events, or a smooth scroll that goes on.
pub fn hasPending(document: *Instance) bool {
    if (smooth_scrolls.anyIn(document)) return true;
    const state = runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return false;
    const gen = runtime.SlabAllocator.generationOf(document);
    for (state.events.items) |item| {
        if (item.document.instance == document and item.document.generation == gen) return true;
    }
    for (state.completed.items) |item| {
        if (item.document.instance == document and item.document.generation == gen and !state.isHeld(item)) return true;
    }
    return false;
}

/// HTML 8.1.7.3 step 9: CSSOM View §13.2 "run the scroll steps" for `document`.
/// Read-only when `document` has no pending scroll events (0 allocations).
pub fn runScrollSteps(document: *Instance, frame: update_the_rendering.Frame) void {
    _ = frame;
    const state = runtime.BrowserScope.ofInstance(document).existing(Pending) orelse return;
    if (state.events.items.len == 0 and state.completed.items.len == 0) return;

    const doc_link = same_object.Link.to(document);
    state.forgetWhatIsBack(doc_link);

    // Step 1: For each scrolling box that was scrolled (and completed) in this
    // document:
    //   1.1 Resolve doc and target.
    //   1.2 needs-renderer: update scrollsnapchange targets (CSS Scroll Snap 2).
    //   1.3-1.4 If (target, "scrollend") is not already in doc's pending
    //           scroll events, append it.
    var ci: usize = 0;
    while (ci < state.completed.items.len) {
        const box = state.completed.items[ci];
        if (!box.document.isLive()) {
            _ = state.completed.orderedRemove(ci);
            continue;
        }
        if (box.document.instance == doc_link.instance and box.document.generation == doc_link.generation and !state.isHeld(box)) {
            _ = state.completed.orderedRemove(ci);
            state.appendEventUnique(doc_link, box.target, .scrollend, null);
            continue;
        }
        ci += 1;
    }

    // Collect and remove this document's pending events before firing script,
    // so a listener that scrolls again queues for the next rendering update
    // rather than being lost by step 3's clear (matches Blink's
    // ScriptedAnimationController::DispatchEvents).
    var batch: std.ArrayListUnmanaged(PendingEvent) = .empty;
    defer batch.deinit(state.allocator);

    var ei: usize = 0;
    while (ei < state.events.items.len) {
        const item = state.events.items[ei];
        if (!item.document.isLive()) {
            _ = state.events.orderedRemove(ei);
            continue;
        }
        if (item.document.instance == doc_link.instance and item.document.generation == doc_link.generation) {
            _ = state.events.orderedRemove(ei);
            batch.append(state.allocator, item) catch continue;
            continue;
        }
        ei += 1;
    }

    if (batch.items.len == 0) return;

    // Keep the document live across listener invocations.
    var doc_hold: node_holds.TaskHold = .{};
    doc_hold.take(document);
    defer doc_hold.release();

    // What was out of sight may be seen.
    if (batch.items.len != 0) @import("paint_timing.zig").scrolled(document);

    // Step 2: For each (target, type) in order:
    for (batch.items) |item| {
        if (doc_hold.get() == null) break;
        switch (item.target) {
            // Step 2.1: target is Document and type is "scroll" or "scrollend":
            // fire an event named type that bubbles at target.
            .document => dispatchScrollEvent(document, item.event_type, true),
            // Steps 2.2-2.3 (scrollsnapchange / scrollsnapchanging): needs-renderer.
            // Step 2.4: Otherwise, fire an event named type (not bubbling) at target.
            .other => |link| {
                if (!link.isLive()) continue;
                dispatchScrollEvent(link.instance, item.event_type, false);
            },
        }
    }
    // Step 3: doc's pending scroll events were emptied before dispatch above.
}

fn dispatchScrollEvent(target: *Instance, event_type: EventType, bubbles: bool) void {
    if (!target.ctx.hasEngine()) return;
    const event = interfaces.Event.call_constructor(
        target.ctx,
        runtime.DOMString.initInterned(@tagName(event_type)),
        webidl.Opt(dictionaries.EventInit).passed(.{ .bubbles = bubbles, .cancelable = false }),
    ) catch return;
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    _ = fire_event.dispatchTrusted(target, event) catch {};
}

test "Pending deduplicates scroll and scrollend per (document, target)" {
    var pending = Pending.init(std.testing.allocator);
    defer pending.deinit();
    var fake_doc: Instance = undefined;
    const doc_link: same_object.Link = .{ .instance = &fake_doc, .generation = 1 };

    pending.appendEventUnique(doc_link, .document, .scroll, null);
    pending.appendEventUnique(doc_link, .document, .scroll, null);
    pending.appendCompletedUnique(doc_link, .document);
    pending.appendCompletedUnique(doc_link, .document);

    try std.testing.expectEqual(@as(usize, 1), pending.events.items.len);
    try std.testing.expectEqual(@as(usize, 1), pending.completed.items.len);

    pending.appendEventUnique(doc_link, .document, .scrollend, null);
    pending.appendEventUnique(doc_link, .document, .scrollend, null);
    try std.testing.expectEqual(@as(usize, 2), pending.events.items.len);
    try std.testing.expectEqual(EventType.scroll, pending.events.items[0].event_type);
    try std.testing.expectEqual(EventType.scrollend, pending.events.items[1].event_type);
}

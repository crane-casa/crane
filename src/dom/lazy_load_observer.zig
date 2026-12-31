//! HTML 2.5.7 "Lazy loading attributes": a Document's lazy load intersection
//! observer, and "start" and "stop intersection-observing a lazy loading
//! element".
//!
//! Spec: https://html.spec.whatwg.org/multipage/urls-and-fetching.html#lazy-loading-attributes
//!
//! HTML makes the observer an IntersectionObserver with a callback that runs
//! a target's lazy load resumption steps once its entry says it intersects.
//! Crane keeps it as a list of targets in the document's rare data (one
//! field, made only for a document that has a lazy element), checked at
//! "update the rendering" step 19, "run the update intersection
//! observations steps" (src/browser/rendering.zig calls `updateObservations`
//! for each document, as it calls the other owners outside the impls), and
//! its callback is a task per target that intersects, as IntersectionObserver
//! 3.2.10's "queue an intersection observer task" makes it.
//!
//! Whether a target intersects is a geometry read, and geometry is a read on
//! the renderer (the platform layout protocol, 6.9). With one, a target
//! intersects once what the boxes and the frames around it show of it
//! (html.visible_area) intersects or touches the page's viewport, each scroll
//! container, each frame's viewport and the page's
//! grown by the lazy load scroll margin of its kind - Chrome's, as the user
//! ruled ("match chrome", [rulings lazy635-2, lazy635-3]; HTML leaves the
//! margin implementation-defined): 2500 px on every side for an iframe, and
//! 1250 px above and below and 625 px beside for an img, video or audio.
//! Those are Chrome's values for its "4G" effective connection type, the ones
//! headless Chrome uses (measured: it reports effectiveType "4g", loads a
//! frame 1500 px below the viewport and not one 3000 px below, an img 1000
//! px below and not one 2000 px below; third_party/blink/renderer/core/frame/
//! settings.json5 lazyLoadingFrameMarginPx4G and lazyLoadingImageMarginPx4G,
//! read by html/lazy_load_frame_observer.cc GetLazyLoadingFrameMarginPx and
//! html/media/lazy_load_media_observer.cc GetLazyLoadingMarginPx, which halves
//! it beside; Chromium 0e23fe244f). Crane has no network quality estimate, so
//! they are constants. A target with no box (display:none on it or an
//! ancestor, disconnected, outside the flat tree) intersects nothing until it
//! has one. Gecko uses 600 px each side (dom.lazy-loading.margin.*, as a
//! scroll margin; DOMIntersectionObserver::CreateLazyLoadObserver) and WebKit
//! one viewport (LazyLoadElementObserver, scrollMargin "100%"); none of the
//! three looks at the window's load event.
//!
//! A target whose node document is not same origin-domain with its
//! top-level origin has no margin (IntersectionObserver 2.2: "for
//! cross-origin-domain targets they are ignored") [ruling lazy635-29]: Chrome
//! holds a cross-site frame's lazy targets to the frame's visible part (its
//! remote viewport intersection), as do Firefox and Safari, and all three pass
//! html/semantics/embedded-content/the-iframe-element/cross-site/
//! iframe-loading-lazy-nested-cross-site.sub.html's "Below-viewport iframe
//! nested in a cross-site frame loads lazily", whose target is 2000 px below a
//! 100 px viewport.
//!
//! Without a renderer (a platform built without the layout capability),
//! a target that is being rendered intersects, and one that is not
//! intersects nothing (lane ifr1, the integrator's ruling of 2026-11-14;
//! "being rendered" is the layout-less answer of
//! dom.style.engine.isBeingRendered, ruling Q4): there is no geometry to ask.
//!
//! Targets are weak links (same_object.Link): the observer keeps no element
//! alive, as [[ObservationTargets]] does not and as Blink's observer keeps
//! its targets weakly ("The observer may retain an observation after its
//! weak target is garbage collected", lazy_load_media_observer.cc). Each is
//! read only after node_holds' liveness test (`targetLive`); a collected
//! target, or one whose teardown began, is dropped at the next check, and
//! the rare data's end frees the list.
//!
//! iframes, img, audio and video observe through here, an iframe at the
//! frame margin, the others at the media one.
//! A video has two sets of steps, its lazy load resumption steps and its
//! poster lazy load resumption steps, owned by two impls (HTMLMediaElement,
//! HTMLVideoElement): a target keeps both, and the callback invokes them in
//! HTML's order (its steps 7 then 8). The loading attribute turning Eager
//! and play() invoke an owner's steps directly.
//!
//! lint-impls: hook for HTMLIFrameElement, HTMLImageElement, HTMLMediaElement, HTMLVideoElement

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const same_object = @import("same_object.zig");
const document_internals = @import("document_internals.zig");
const node_holds = @import("node_holds.zig");
const update_the_rendering = @import("update_the_rendering.zig");
const style_engine = @import("style/engine.zig");
const client_rects = @import("client_rects.zig");

const log = std.log.scoped(.lazy_load_observer);

/// A target's lazy load resumption steps, invoked from the observer's
/// callback: the owning impl's, which reads and clears the element's own
/// steps (HTML's callback steps 7.1-7.2) - null steps do nothing.
pub const Resume = *const fn (element: *runtime.Instance) void;

/// One observed element: its lazy load resumption steps and, for a video,
/// its poster lazy load resumption steps (null when it has none).
pub const Target = struct {
    element: same_object.Link,
    resume_steps: ?Resume = null,
    poster_steps: ?Resume = null,
    /// The lazy load scroll margin it is held to.
    kind: Kind = .media,
};

/// Whether `link` still names the element it was taken on, read before
/// anything of it: node_holds' one liveness test - the slot's generation
/// unchanged AND its teardown not begun ([ruling lazy635-9]). The
/// generation alone passes a node whose destructor ran while its storage
/// stays (a realm's teardown, the Browser's final sweep).
fn targetLive(link: same_object.Link) bool {
    return node_holds.nodeStillLive(link.instance, link.generation);
}

/// Which of an element's resumption steps an owner observes for.
pub const Steps = enum { resume_steps, poster_steps };

/// The observer's targets, in the order `observe()` was called (IO 3.2.10
/// step 2.2's order). The document's rare data owns it.
pub const Targets = std.ArrayListUnmanaged(Target);

fn targetsOf(document: *runtime.Instance, create: bool) ?*Targets {
    const internal = document_internals.getInternal(document) orelse return null;
    if (!create) {
        const rare = internal.rareData() orelse return null;
        return &rare.lazy_load_targets;
    }
    const rare = internal.ensureRareData(document) catch return null;
    return &rare.lazy_load_targets;
}

/// "Start intersection-observing a lazy loading element" `element`, whose
/// node document is `document`: observe it (an element already observed is
/// not added again, as observe() does not), and ask for the rendering
/// opportunity that checks it. False when out of memory: the caller loads
/// at once rather than never.
/// The iframe's: held to the frame margin.
pub fn startObserving(document: *runtime.Instance, element: *runtime.Instance, resume_steps: Resume) bool {
    return observe(document, element, .resume_steps, resume_steps, .frame);
}

/// "Start intersection-observing a lazy loading element" for one of
/// `element`'s two sets of steps (a video's poster has its own owner): an
/// img, audio or video, held to the media margin.
pub fn startObservingFor(document: *runtime.Instance, element: *runtime.Instance, which: Steps, steps: Resume) bool {
    return observe(document, element, which, steps, .media);
}

fn observe(document: *runtime.Instance, element: *runtime.Instance, which: Steps, steps: Resume, kind: Kind) bool {
    const targets = targetsOf(document, true) orelse return false;
    const allocator = document.ctx.allocator;
    for (targets.items) |*target| {
        if (targetLive(target.element) and target.element.instance == element) {
            switch (which) {
                .resume_steps => target.resume_steps = steps,
                .poster_steps => target.poster_steps = steps,
            }
            update_the_rendering.requestFrame(document);
            return true;
        }
    }
    var target: Target = .{ .element = .to(element), .kind = kind };
    switch (which) {
        .resume_steps => target.resume_steps = steps,
        .poster_steps => target.poster_steps = steps,
    }
    targets.append(allocator, target) catch return false;
    update_the_rendering.requestFrame(document);
    return true;
}

/// "Stop intersection-observing a lazy loading element" `element`: unobserve
/// it in `document`'s observer (nothing when it is not observed).
pub fn stopObserving(document: *runtime.Instance, element: *runtime.Instance) void {
    const targets = targetsOf(document, false) orelse return;
    var index: usize = 0;
    while (index < targets.items.len) {
        const target = targets.items[index];
        if (targetLive(target.element) and target.element.instance == element) {
            _ = targets.orderedRemove(index);
            continue;
        }
        index += 1;
    }
}

/// HTML 2.5.7 "will lazy load element steps" for `element`: 1. false when
/// scripting is disabled for it (its node document has no browsing context,
/// or scripting is off there); 2. true when its lazy loading attribute is in
/// the Lazy state ("lazy", ASCII case-insensitive; missing and invalid are
/// Eager); 3. false. Shared by the media elements (and any later owner).
pub fn willLazyLoad(element: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    if (!@import("document_scripts.zig").scriptingEnabled(document)) return false;
    return loadingIsLazy(element);
}

/// Whether `element`'s loading attribute is in the Lazy state.
pub fn loadingIsLazy(element: *runtime.Instance) bool {
    const data = @import("element_data.zig").of(element) orelse return false;
    const attribute = data.findAttribute(null, "loading") orelse return false;
    return std.ascii.eqlIgnoreCase(attribute.value, "lazy");
}

/// Whether `document`'s observer has a target.
pub fn hasTargets(document: *runtime.Instance) bool {
    const targets = targetsOf(document, false) orelse return false;
    return targets.items.len != 0;
}

/// Whether `element` waits until it comes near the window.
pub fn isTarget(document: *runtime.Instance, element: *runtime.Instance) bool {
    const targets = targetsOf(document, false) orelse return false;
    for (targets.items) |*target| if (target.element.instance == element and targetLive(target.element)) return true;
    return false;
}

/// "Update the rendering" step 19 for `document`: the lazy load intersection
/// observer's part of "run the update intersection observations steps".
/// Each target that intersects now gets the observer's callback, in a task;
/// a collected target, or one that moved to another document, is dropped.
/// While targets remain, a change that may move a box brings another rendering
/// opportunity (dom.update_the_rendering, `look`) - un-hiding a frame is one.
pub fn updateObservations(document: *runtime.Instance) void {
    const targets = targetsOf(document, false) orelse return;
    var index: usize = 0;
    while (index < targets.items.len) {
        const target = targets.items[index];
        if (!targetLive(target.element)) {
            _ = targets.orderedRemove(index);
            continue;
        }
        const element = target.element.instance;
        const owner = interfaces.Node.get_ownerDocument(element) catch null;
        if (owner != document) {
            // Adopted elsewhere: its adopting steps start a new update or
            // processing there, which observes it in its new document.
            _ = targets.orderedRemove(index);
            continue;
        }
        if (!(interfaces.Node.get_isConnected(element) catch false)) {
            // Removed. A removed element intersects nothing. A frame's
            // insertion processes its attributes again ("process the iframe
            // attributes" with initialInsertion), which observes it again:
            // the list does not keep a frame a page removes. An img, video
            // or audio is not processed again when it is inserted - its
            // deferred load must wait for the insertion that brings it near,
            // as an IntersectionObserver keeps observing a disconnected
            // target (`new Image()` with loading=lazy, appended later): it
            // stays, weakly held, and its insertion is the mutation that asks
            // for the next check.
            if (target.kind == .frame) {
                _ = targets.orderedRemove(index);
                continue;
            }
            index += 1;
            continue;
        }
        if (intersects(document, element, target.kind)) {
            // The callback's steps 6-7 run in its task; the target is
            // unobserved there ("stop intersection-observing").
            if (!CallbackTask.queue(.{element}, .{ .resume_steps = target.resume_steps, .poster_steps = target.poster_steps })) {
                log.warn("a lazy load callback was not queued", .{});
            }
            // One entry per intersection change: it is not checked again
            // until the callback has run (the callback unobserves it).
            _ = targets.orderedRemove(index);
            continue;
        }
        index += 1;
    }
    // Not intersecting yet: another layout is the reason for the next check.
    if (targets.items.len != 0) @import("html").layout_reads.asked(document);
}

/// All targets of `document` that are in it load, wherever they are: whether there is one. A page that is printed is seen whole, so nothing of it is far away: so Chrome 160 and Firefox 161 have it, whose
/// sheets show a picture 9,000 px down; on Safari 27.3's it is missing.
pub fn loadAll(document: *runtime.Instance) bool {
    const targets = targetsOf(document, false) orelse return false;
    var any = false;
    var index: usize = 0;
    while (index < targets.items.len) {
        const target = targets.items[index];
        const is_there = targetLive(target.element) and (interfaces.Node.get_ownerDocument(target.element.instance) catch null) == document and (interfaces.Node.get_isConnected(target.element.instance) catch false);
        if (!is_there or !CallbackTask.queue(.{target.element.instance}, .{ .resume_steps = target.resume_steps, .poster_steps = target.poster_steps })) {
            index += 1;
            continue;
        }
        _ = targets.orderedRemove(index);
        any = true;
    }
    return any;
}

/// Whether `element`, a target of `document`'s observer held to `kind`'s
/// margin, intersects (the module comment), or - with no renderer - whether
/// it is being rendered. A read that cannot be made (out of memory) answers
/// yes: the element loads rather than never.
fn intersects(document: *runtime.Instance, element: *runtime.Instance, kind: Kind) bool {
    if (@import("platform").capabilities.layout == .unsupported) {
        return style_engine.isBeingRendered(element) catch false;
    } else {
        const html = @import("html");
        const visible_area = html.visible_area;
        if (!html.layout_reads.isShown(element)) return false;
        const allocator = document.ctx.allocator;
        const rects = html.layout_reads.clientRects(element, allocator) catch return true;
        defer allocator.free(rects);
        if (rects.len == 0) return false;
        const box = client_rects.boundingRect(rects);
        const margin = if (visible_area.isOfTopOrigin(document)) kind else null;
        const vertical, const horizontal = if (margin) |k| k.margins() else .{ 0, 0 };
        const shown = visible_area.shownOf(element, .of(.{ .x = box.x, .y = box.y, .width = box.width, .height = box.height }), .top, .{ .values = .{ vertical, horizontal, vertical, horizontal } }) orelse return false;
        const width, const height = visible_area.viewportOf(html.focus.topLevelDocumentOf(document)) orelse return true;
        return withinDistance(&.{shown.area.rect()}, .{ .width = width, .height = height }, margin);
    }
}

/// Which lazy load scroll margin a target is held to: an iframe's (Chrome's
/// LazyLoadFrameObserver) or an img, video or audio's (its
/// LazyLoadMediaObserver).
pub const Kind = enum {
    frame,
    media,

    /// Its margins above and below, and beside. Blink's LazyLoadMediaObserver:
    /// "top & bottom" the margin, "right & left" half of it.
    fn margins(self: Kind) [2]f64 {
        return switch (self) {
            .frame => .{ frame_margin, frame_margin },
            .media => .{ media_margin, media_margin / 2 },
        };
    }
};

/// A client rect and a viewport size, in CSS px (the platform's).
pub const Rect = @import("platform").Rect;
pub const Size = @import("platform").Size;

/// Chrome's lazy load scroll margins for its "4G" effective connection type
/// (the module comment): above and below, and beside.
const frame_margin: f64 = 2500;
const media_margin: f64 = 1250;

/// Whether one of `rects` (viewport coordinates) intersects or touches the
/// viewport of size `viewport` grown by `kind`'s margin - an
/// IntersectionObserver entry's isIntersecting with Chrome's scroll margin
/// and threshold (the smallest positive float: any intersection, an
/// edge-adjacent one included) - or, with no kind, by none (a cross-origin
/// document's target). No rect, no box: never.
pub fn withinDistance(rects: []const Rect, viewport: Size, kind: ?Kind) bool {
    const vertical: f64, const horizontal: f64 = if (kind) |k| k.margins() else .{ 0, 0 };
    const left = -horizontal;
    const top = -vertical;
    const right = viewport.width + horizontal;
    const bottom = viewport.height + vertical;
    for (rects) |rect| {
        if (rect.x <= right and rect.x + rect.width >= left and rect.y <= bottom and rect.y + rect.height >= top) return true;
    }
    return false;
}

/// The lazy load intersection observer's callback for one entry whose
/// isIntersecting is true (HTML 2.5.7, the callback steps 1-7): the
/// target's lazy load resumption steps, taken and invoked by its owner.
const CallbackPayload = struct {
    pub const held_count = 1;
    /// IntersectionObserver queues its notify task on the IntersectionObserver task source
    /// (IntersectionObserver.md:790).
    pub const task_source: @import("runtime").EventLoopTask.Source = .intersection_observer;
    /// Queued given the element's relevant global, as before lane
    /// queuetask1's batch 2: the IntersectionObserver task is no HTML
    /// element task, and nothing observable separates the two readings.
    pub const queued_given_relevant_global = true;

    resume_steps: ?Resume,
    poster_steps: ?Resume,

    pub fn steps(self: *CallbackPayload, held: []const node_holds.TaskHold) void {
        const element = held[0].get() orelse return;
        // 6. "Stop intersection-observing a lazy loading element for
        // entry.target" - done when the entry was taken. 7. "If
        // resumptionSteps is not null: set entry.target's lazy load
        // resumption steps to null; invoke resumptionSteps." 8. The same
        // for a video's posterResumptionSteps.
        if (self.resume_steps) |resume_steps| resume_steps(element);
        if (self.poster_steps) |poster_steps| poster_steps(element);
    }
};
const CallbackTask = node_holds.ElementTask(CallbackPayload);

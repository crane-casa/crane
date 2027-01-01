//! Scrolling boxes - a page's viewport, and the elements that are scroll
//! containers (CSS Overflow 3 3.1) - and the step that every caller shares:
//! scrolling the ones around something until it is in view (CSSOM View 1,
//! "scroll a target into view"; GitHub #640).
//!
//! The renderer keeps the positions (platform 6.9 scrollPosition); the events
//! are the document's (dom.scroll_events).

const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const interfaces = @import("interfaces");
const css = @import("css");
const dom = @import("dom");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const pointer_point = @import("pointer_point.zig");
const scroll_snap = @import("scroll_snap.zig");

const Instance = runtime.Instance;
const Point = platform.Point;
const smooth_scrolls = dom.smooth_scrolls;
pub const Behavior = smooth_scrolls.Behavior;

/// CSSOM View 1 "scroll an element" of `element` to (`left`, `top`) - on an axis
/// with none, where it is: clamped to its scrolling area, at once whatever
/// `scroll-behavior` says, and where it snaps from there (scroll_snap.zig).
/// Whether it moved, and so gets its scroll events; an element with no box that
/// scrolls does not.
pub fn scrollElement(element: *Instance, left: ?f64, top: ?f64) bool {
    return scrollElementWith(element, left, top, .instant);
}

/// The same with `behavior`: a smooth one has moved nothing yet where this is true
/// (dom.smooth_scrolls), and its events come with its frames.
pub fn scrollElementWith(element: *Instance, left: ?f64, top: ?f64, behavior: Behavior) bool {
    const own = documentOf(element);
    // Step 1: "Abort any ongoing smooth scroll for box."
    if (own) |document| smooth_scrolls.end(document, element);
    const before = layout_reads.scrollPosition(element);
    const to = scroll_snap.restingPlace(element, before, .{ .x = left orelse before.x, .y = top orelse before.y }, .to);
    if (to.x == before.x and to.y == before.y) return false;
    // Step 5.
    if (own) |document| if (smooth_scrolls.isWanted(document, element, behavior)) if (setOut(document, element, before, to)) |goes| return goes;
    layout_reads.setScrollPosition(element, to);
    const after = layout_reads.scrollPosition(element);
    if (after.x == before.x and after.y == before.y) return false;
    if (own) |document| dom.scroll_events.queueTargetScroll(document, element, true);
    return true;
}

/// `element`, or the page of `document`, sets out from `from` to `to` or as near as it can be: whether it goes anywhere. Null: there is no smooth scroll here, and it is to go
/// at once.
pub fn setOut(document: *Instance, element: ?*Instance, from: Point, to: Point) ?bool {
    // (The renderer alone knows how far a box goes: there and back, and no event tells of it.)
    const end = layout_reads.putAt(document, element, to) orelse return null;
    _ = layout_reads.putAt(document, element, from);
    if (std.meta.eql(end, from)) return false;
    return if (smooth_scrolls.begin(document, element, from, end)) true else null;
}

/// Where `reveal` puts something along one axis of a scrolling box.
pub const Align = enum {
    start,
    end,
    center,
    nearest,
    /// Nowhere else where it is in view, else to the nearest edge where a part of
    /// it is, else to the middle (Blink's scroll_into_view_util.cc,
    /// CenterIfNeeded): what a debugger and focus() ask for.
    if_needed,

    /// The same with the edges in the other order.
    fn mirrored(self: Align) Align {
        return switch (self) {
            .start => .end,
            .end => .start,
            .center, .nearest, .if_needed => self,
        };
    }
};

pub const Reveal = struct {
    x: Align,
    y: Align,
    /// No scrolling box but the nearest (ScrollIntoViewOptions `container`).
    nearest_only: bool = false,
    /// The pages around a frame of another origin too: for no script.
    across_origins: bool = false,
    /// This part of it, from its border box's place, and not `scroll-margin`'s.
    part: ?platform.Rect = null,
    /// How much of it in view across is all, where it is brought there only if
    /// needed (Blink's kMinIntersectForReveal); null: no less than all of it.
    enough_across: ?f64 = enough_of_one,
    /// It is what the fragment of the URL names: aligned as its `scroll-snap-align` says in a box that does not snap too.
    is_target: bool = false,
    /// The scroll margin that the area has around the box. `reveal` says so.
    margin: Area = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    /// It is a box that may have a snap position, which the nearest scroll container snaps to (CSS Scroll Snap 1 6.2). `reveal` says so.
    snaps: bool = false,
    /// Who wants to see it.
    by: dom.window_globals.Scroller = .nobody,
    /// How the boxes go there. At once for a user and a client, who go on with what they see: Chrome 160's DOM.scrollIntoViewIfNeeded too, whatever the style says.
    behavior: Behavior = .instant,
};

/// "Scroll a target into view" for `target`, an element, with `along` its block
/// axis and `across` its inline axis ("determine the scroll-into-view position").
///
/// Its steps take the edges from the direction of the scrolling box. Chrome 159,
/// Firefox 161 and Safari 27.3 all take the element's own (Blink's
/// ResolveToPhysicalAlignment has the element's style), and so does Crane:
/// `inline: "start"` shows where the element's lines begin, on a page of the
/// other direction too (docs/deviations.md).
pub fn intoView(target: *Instance, along: Align, across: Align, nearest_only: bool, by: dom.window_globals.Scroller, behavior: Behavior) void {
    var how = alignedAs(target, along, across);
    how.nearest_only = nearest_only;
    how.by = by;
    how.is_target = by == .nobody;
    how.behavior = behavior;
    _ = reveal(target, how);
}

/// `along` the lines' stacking and `across` in them, of `target`'s writing mode, as sides of a page.
fn alignedAs(target: *Instance, along: Align, across: Align) Reveal {
    const held = (dom.style.computedStyle(target, null) catch null) orelse return .{ .x = across, .y = along };
    defer held.release();
    const rtl = held.style.keyword(.direction) == .rtl;
    return switch (held.style.keyword(.writing_mode)) {
        .vertical_rl, .sideways_rl => .{ .x = along.mirrored(), .y = if (rtl) across.mirrored() else across },
        .vertical_lr => .{ .x = along, .y = if (rtl) across.mirrored() else across },
        .sideways_lr => .{ .x = along, .y = if (rtl) across else across.mirrored() },
        else => .{ .x = if (rtl) across.mirrored() else across, .y = along },
    };
}

/// The text from (`start`, `start_offset`) to (`end`, `end_offset`) in `element`, which a URL's text directive names, into view: "block" is "center" and "inline" "nearest" (URL Fragment Text
/// Directives 3.4.1). Of one that is longer than the window the beginning is seen, and not its middle (scroll-to-text-fragment.html, "should scroll the start into view").
pub fn textIntoView(element: *Instance, start: *Instance, start_offset: u32, end: *Instance, end_offset: u32, behavior: Behavior) void {
    @import("relevant_contents.zig").reveal(start);
    const allocator = element.ctx.allocator;
    const rects = @import("range_rects.zig").of(start, start_offset, end, end_offset, allocator) catch return;
    defer allocator.free(rects);
    if (rects.len == 0) return intoView(element, .center, .nearest, false, .nobody, behavior);
    const bounds = dom.client_rects.boundingRect(rects);
    var how = alignedAs(element, .center, .nearest);
    if (documentOf(element)) |document| if (@import("visible_area.zig").viewportOf(document)) |size| {
        if (if (how.y == .center) bounds.height > size[1] else bounds.width > size[0]) how = alignedAs(element, .start, .nearest);
    };
    how.behavior = behavior;
    _ = goThrough(start, .{ .left = bounds.x, .top = bounds.y, .right = bounds.x + bounds.width, .bottom = bounds.y + bounds.height }, how, .move);
}

/// scrollIntoViewIfNeeded() (specs/supplementary/scroll-into-view-if-needed.idl; Blink's
/// Element::scrollIntoViewIfNeeded): `target` is brought to the nearest edge on each axis
/// where a part of it is in view or, with `to_center`, to the middle where none is.
pub fn intoViewIfNeeded(target: *Instance, to_center: bool) void {
    const how: Align = if (to_center) .if_needed else .nearest;
    _ = reveal(target, .{ .x = how, .y = how, .enough_across = std.math.inf(f64), .by = .script, .behavior = .auto });
}

/// An area of a page, in its viewport's coordinates.
pub const Area = struct {
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,

    fn moveBy(self: *Area, x: f64, y: f64) void {
        self.left += x;
        self.right += x;
        self.top += y;
        self.bottom += y;
    }

    fn isIn(self: Area, port: Area) bool {
        return self.left >= port.left and self.right <= port.right and self.top >= port.top and self.bottom <= port.bottom;
    }
};

/// Scroll the scrolling boxes around `node`, the innermost first, until it is
/// where `how` says in each: those in its containing block chain, the viewport
/// of its page - which a box in a `position: fixed` one does not move in - and
/// the same around the frame that the page is in, while that is of its origin.
pub fn reveal(node: *Instance, how: Reveal) Revealed {
    // What is around it has its contents first, where it skips them: that is where it will be.
    @import("relevant_contents.zig").reveal(node);
    // "Let target bounding border box be the box represented by the return value
    // of invoking Element's getBoundingClientRect()", and its scroll margin
    // (CSS Scroll Snap 1 4.3 and 5.1).
    const box = boxOf(node) orelse return .no_box;
    // (What `content-visibility: hidden` skips is shown to nobody, and nothing scrolls to it: Chrome 160, Firefox 162 and Safari 27.3.)
    if (documentOf(node)) |document| if (dom.layout_source.skipsAnything(document) and dom.style.content_visibility.isInSkipped(node, .hidden)) return .no_box;
    var area = box;
    var as_a_box = how;
    if (how.part) |part| {
        area = .{ .left = box.left + part.x, .top = box.top + part.y, .right = box.left + part.x + part.width, .bottom = box.top + part.y + part.height };
    } else if (sidesOf(node, .margin, .{})) |margin| {
        area = .{ .left = box.left - margin.left, .top = box.top - margin.top, .right = box.right + margin.right, .bottom = box.bottom + margin.bottom };
        as_a_box.margin = margin;
    }
    as_a_box.snaps = how.part == null;
    return if (goThrough(node, area, as_a_box, .move)) .whole else .in_part;
}

/// What `reveal` has come to: `.in_part` where a box shows less than all of it, for which it has no room.
pub const Revealed = enum { no_box, in_part, whole };

/// Where the box of `node` is. Null where it has none.
fn boxOf(node: *Instance) ?Area {
    const allocator = node.ctx.allocator;
    const rects = layout_reads.clientRects(node, allocator) catch return null;
    defer allocator.free(rects);
    if (rects.len == 0) return null;
    const bounds = dom.client_rects.boundingRect(rects);
    return .{ .left = bounds.x, .top = bounds.y, .right = bounds.x + bounds.width, .bottom = bounds.y + bounds.height };
}

/// `reveal` of `area`, a part of the page where `node`, an element or a text, is in its boxes.
pub fn revealArea(node: *Instance, area: Area, how: Reveal) void {
    @import("relevant_contents.zig").reveal(node);
    _ = goThrough(node, area, how, .move);
}

/// Whether all of `element` is in view: in the scrolling boxes around it, in the window and in the frames that the page is in.
pub fn isSeen(element: *Instance) bool {
    return goThrough(element, boxOf(element) orelse return false, .{ .x = .nearest, .y = .nearest, .across_origins = true }, .ask);
}

/// `.move` moves `area` to where `how` says in each scrolling box; `.ask` moves nothing. Whether all of it is in what each one
/// shows then.
fn goThrough(node: *Instance, area_: Area, how: Reveal, comptime does: enum { move, ask }) bool {
    var area = area_;
    var at = node;
    var whole = true;
    var snaps = does == .move and how.snaps;
    for (0..frame_depth) |_| {
        while (layout_reads.clipAround(at, null)) |clip| : (at = clip.element) {
            if (!clip.scroll_container) continue;
            const port = lessPadding(clip.element, .{ .left = clip.left, .top = clip.top, .right = clip.right, .bottom = clip.bottom });
            if (does == .ask) {
                if (!area.isIn(port)) return false;
                continue;
            }
            const before = layout_reads.scrollPosition(clip.element);
            // The distances are the page's, and the positions its own.
            const stretch = layout_reads.stretchOf(clip.element);
            const own: [2]?Align = if (snaps) scroll_snap.alignmentIn(node, clip.element, how.is_target) else .{ null, null };
            snaps = false;
            if (scrollElementWith(clip.element, before.x + towards(how.x, own[0], area.left, area.right, port.left, port.right, how.enough_across, .{ how.margin.left, how.margin.right }) / stretch[0], before.y + towards(how.y, own[1], area.top, area.bottom, port.top, port.bottom, null, .{ how.margin.top, how.margin.bottom }) / stretch[1], how.behavior)) {
                const after = restOf(documentOf(clip.element) orelse return whole, clip.element) orelse return whole;
                area.moveBy((before.x - after.x) * stretch[0], (before.y - after.y) * stretch[1]);
            }
            whole = whole and area.isIn(port);
            if (how.nearest_only) return whole;
        }
        const document = documentOf(at) orelse return whole;
        const window = (interfaces.Document.get_defaultView(document) catch null) orelse return whole;
        var port: Area = .{ .left = 0, .top = 0, .right = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0), .bottom = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0) };
        // CSS Scroll Snap 1 4.2: the viewport's is the root element's.
        if (interfaces.Document.get_documentElement(document) catch null) |root| port = lessPadding(root, port);
        const before = layout_reads.viewportScrollPosition(document) orelse return whole;
        const own: [2]?Align = if (snaps) scroll_snap.alignmentIn(node, null, how.is_target) else .{ null, null };
        snaps = false;
        const x = before.x + towards(how.x, own[0], area.left, area.right, port.left, port.right, how.enough_across, .{ how.margin.left, how.margin.right });
        const y = before.y + towards(how.y, own[1], area.top, area.bottom, port.top, port.bottom, null, .{ how.margin.top, how.margin.bottom });
        // (Whether the boxes around it are fixed reads the style of each, so
        // it is asked last: most of what is asked for is in view.)
        if (does == .ask) {
            if (!area.isIn(port)) return false;
        } else if (x != before.x or y != before.y or smooth_scrolls.goal(document, null) != null) if (movedByViewport(at)) |moved| {
            dom.window_globals.performScroll(window, if (moved[0]) x else before.x, if (moved[1]) y else before.y, how.by, how.behavior);
            const after = restOf(document, null) orelse return whole;
            area.moveBy(before.x - after.x, before.y - after.y);
        };
        whole = whole and area.isIn(port);
        if (how.nearest_only) return whole;
        // Step 1: a document of another origin around this one is not scrolled.
        // Two that have set document.domain alike are of one origin for it, as
        // for a script.
        const container = focus.containerOf(document) orelse return whole;
        const around = documentOf(container) orelse return whole;
        if (!how.across_origins) {
            const outer = (interfaces.Document.get_defaultView(around) catch null) orelse return whole;
            if (!dom.global_settings.sameOriginDomain(window, outer)) return whole;
        }
        const outside = pointer_point.outOfContentBox(container, .{ .x = area.left, .y = area.top, .width = area.right - area.left, .height = area.bottom - area.top }) orelse return whole;
        area = .{ .left = outside.x, .top = outside.y, .right = outside.x + outside.width, .bottom = outside.y + outside.height };
        at = container;
    }
    return whole;
}

/// Where `element` of `document`, or its page, is scrolled to once it is there: what is in it is measured from there on.
fn restOf(document: *Instance, element: ?*Instance) ?Point {
    return smooth_scrolls.goal(document, element) orelse layout_reads.positionOf(document, element);
}

/// What `element` shows of what is in it: its client box. Null where it has no box.
pub fn portOf(element: *Instance) ?Area {
    const shown = layout_reads.mapRect(element, (layout_reads.boxSize(element) orelse return null).client, .out_of) orelse return null;
    return .{ .left = shown.x, .top = shown.y, .right = shown.x + shown.width, .bottom = shown.y + shown.height };
}

/// Scroll `element` alone until `area`, of what is in it, is where `how` says. Whether
/// it moved (`scrollElement`).
pub fn showWithin(element: *Instance, area: Area, how: Align) bool {
    const port = portOf(element) orelse return false;
    const before = layout_reads.scrollPosition(element);
    const stretch = layout_reads.stretchOf(element);
    return scrollElement(element, before.x + distance(how, area.left, area.right, port.left, port.right, enough_of_one, .{ 0, 0 }) / stretch[0], before.y + distance(how, area.top, area.bottom, port.top, port.bottom, enough_of_one, .{ 0, 0 }) / stretch[1]);
}

/// `Reveal.enough_across`, unless said otherwise.
const enough_of_one = 32;

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// "Determine the scroll-into-view position" step 10 on one axis: how far the
/// scrolling box's position moves to align what is from `from` to `to` with what
/// it shows, from `start` to `end`. `enough`: how much of it in view counts as
/// all, where it is asked for only if needed; `margins`: how much at its two ends
/// is scroll margin, which is no part of it that is in view.
fn distance(position: Align, from: f64, to: f64, start: f64, end: f64, enough: ?f64, margins: [2]f64) f64 {
    const near = from - start;
    const far = to - start;
    const size = end - start;
    const length = far - near;
    switch (position) {
        // "Align element edge A with scrolling box edge A."
        .start => return near,
        // "Align element edge B with scrolling box edge B."
        .end => return far - size,
        // "Align the center of target bounding border box with the center of
        // scrolling box."
        .center => return (near + far) / 2 - size / 2,
        .nearest => {
            // "If element edge A and element edge B are both outside scrolling
            // box edge A and scrolling box edge B: do nothing." (Both before A
            // and after B: the element spans the box.)
            if (near < 0 and far > size) return 0;
            // "If element edge A is outside scrolling box edge A and element
            // height is less than scrolling box height, or element edge B is
            // outside scrolling box edge B and element height is greater than
            // scrolling box height: align element edge A with scrolling box edge
            // A." The text has nothing for one that is as large as the box, which
            // fits where its two edges are the box's: Chrome, Firefox and Safari
            // put it there (WPT css/cssom-view/
            // scrollIntoView-horizontal-partially-visible.html; GitHub #1405).
            if ((near < 0 and length <= size) or (far > size and length >= size)) return near;
            // "If element edge A is outside scrolling box edge A and element
            // height is greater than scrolling box height, or element edge B is
            // outside scrolling box edge B and element height is less than
            // scrolling box height: align element edge B with scrolling box edge
            // B."
            if ((near < 0 and length > size) or (far > size and length < size)) return far - size;
            // Inside the box already: stay.
            return 0;
        },
        .if_needed => {
            if (near >= 0 and far <= size) return 0;
            // (Chrome, Firefox and Safari: WPT css/css-scroll-snap/scroll-margin-visibility-check.html.)
            const shown = @min(far - margins[1], size) - @max(near + margins[0], 0);
            if (shown <= 0) return (near + far - size) / 2;
            if (shown >= @min(size, enough orelse size)) return 0;
            return if ((far > size) == (length < size)) far - size else near;
        },
    }
}

/// `distance`, or how far it is to `own`, the alignment that the box has a snap position by. One that is where it is asked to be stays.
fn towards(position: Align, own: ?Align, from: f64, to: f64, start: f64, end: f64, enough: ?f64, margins: [2]f64) f64 {
    const as_asked = distance(position, from, to, start, end, enough, margins);
    if (as_asked == 0 and (position == .nearest or position == .if_needed)) return 0;
    return distance(own orelse return as_asked, from, to, start, end, null, margins);
}

/// "The optimal viewing region" of `element`, a scroll container.
pub fn viewingRegionOf(element: *Instance) ?Area {
    return lessPadding(element, portOf(element) orelse return null);
}

/// `port` less the `scroll-padding` of `element` ("the optimal viewing region",
/// CSS Scroll Snap 1 4.2).
pub fn lessPadding(element: *Instance, port: Area) Area {
    const padding = sidesOf(element, .padding, .{ .x = port.right - port.left, .y = port.bottom - port.top }) orelse return port;
    return .{ .left = port.left + padding.left, .top = port.top + padding.top, .right = port.right - padding.right, .bottom = port.bottom - padding.bottom };
}

/// The px of an element's `scroll-margin` or `scroll-padding`, percentages of
/// `basis`; null where it has none.
fn sidesOf(element: *Instance, which: Sides, basis: Point) ?Area {
    if (!dom.style.engine.maySetScrollSides(element)) return null;
    const held = (dom.style.computedStyle(element, null) catch return null) orelse return null;
    defer held.release();
    return sidesIn(held.style, dom.zoom.used(element), element.ctx.allocator, which, basis);
}

const Sides = enum { margin, padding };

/// `sidesOf` of an element or a pseudo-element with the style `style`. (A length is of the element's own px, each of which is `zoom` of the page's, and what is around it in those.)
pub fn sidesIn(style: *const css.computed_style.ComputedStyle, zoom: f64, allocator: std.mem.Allocator, which: Sides, basis: Point) ?Area {
    const names: [4]css.properties.Longhand = switch (which) {
        .margin => .{ .scroll_margin_left, .scroll_margin_top, .scroll_margin_right, .scroll_margin_bottom },
        .padding => .{ .scroll_padding_left, .scroll_padding_top, .scroll_padding_right, .scroll_padding_bottom },
    };
    var sides: [4]f64 = undefined;
    var any = false;
    for (&sides, names, 0..) |*side, name, i| {
        const whole = if (i % 2 == 0) basis.x else basis.y;
        side.* = zoom * dom.layout_source.usedLength(allocator, style.get(name), whole / zoom);
        any = any or side.* != 0;
    }
    return if (any) .{ .left = sides[0], .top = sides[1], .right = sides[2], .bottom = sides[3] } else null;
}

/// Whether `node` is in a box that is fixed to the viewport, which no scroll of
/// the viewport moves (css/cssom-view/scrollIntoView-fixed.html, -fixed-outside-
/// of-viewport.html) [ruling lazy635-12].
pub fn inFixedBox(node: *Instance) bool {
    return movedByViewport(node) == null;
}

/// The axes, x and y, on which a scroll of the viewport moves `node`: both, but for one in a fixed box; that goes with its anchor where it is placed by one (CSS Anchor
/// Positioning 1 3.3; css/css-anchor-position/scroll-to-anchored-fixed-001.html to -006.html: so Chrome 159 scrolls to it; Firefox 162 and Safari 27.3 do not). Null for none.
fn movedByViewport(node: *Instance) ?[2]bool {
    var at: ?*Instance = node;
    while (at) |element| : (at = dom.style.engine.flatTreeParentElement(element)) {
        const held = (dom.style.computedStyle(element, null) catch return .{ true, true }) orelse continue;
        defer held.release();
        if (held.style.keyword(.position) != .fixed) continue;
        const flags = (layout_reads.layoutBox(element) orelse continue).flags;
        if (!flags.fixed_position) continue;
        return if (flags.goes_across or flags.goes_down) .{ flags.goes_across, flags.goes_down } else null;
    }
    return .{ true, true };
}

fn documentOf(node: *Instance) ?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    return if (base.documentIsLive()) base.documentInstance() else null;
}

//! What the user scrolls: a turn of the wheel (UI Events, wheel: "the default
//! action of the wheel event ... is typically scrolling the document") and a
//! key that nothing else took (UI Events leaves a key's default action to the
//! platform; HTML 6.6.2 speaks of "keyboard ... scrolling"); CSSOM View 13;
//! GitHub #989.
//!
//! The scroll container that the pointer or the focus is in, the next one around
//! it where that one can go no further, and the page, then what is around the
//! frame it is in: a turn goes whole to one of them, as Chrome latches it
//! (InputHandler::FindNodeToLatch) and Firefox does (nsIFrame wheel
//! transactions), and a key too (Blink's ScrollManager::BubblingScroll).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const css = @import("css");
const dom = @import("dom");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const scroll_snap = @import("scroll_snap.zig");
const scrolling = @import("scrolling.zig");

const Instance = runtime.Instance;

/// What a DOM_DELTA_LINE is in pixels: Blink's kScrollbarPixelsPerLineStep.
const line = 40;

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// How far, in pixels, or to an end of what there is to scroll.
const Way = union(enum) {
    /// A turn in units of `mode` (WheelEvent.deltaMode).
    turn: struct { x: f64, y: f64, mode: u32 },
    lines: struct { x: f64 = 0, y: f64 = 0 },
    /// Pages in the block direction of the document.
    pages: f64,
    start,
    end,

    /// What it means to a box that snaps (CSS Scroll Snap 1 6.1).
    fn intent(self: Way) scroll_snap.How {
        return switch (self) {
            .turn => .by,
            .lines => .step,
            .pages => .page,
            .start, .end => .to,
        };
    }
};

/// Scroll what a turn by (`x`, `y`) in units of `mode` (WheelEvent.deltaMode)
/// over `target`, an element of `document`, scrolls: its `wheel` event was not
/// cancelled. No target: the page alone.
pub fn wheel(document: *Instance, target: ?*Instance, x: f64, y: f64, mode: u32) void {
    _ = scrollFrom(document, target, .{ .turn = .{ .x = x, .y = y, .mode = mode } }, .move);
}

/// What a finger scrolls that went down on `target`, an element of `document`, and that asks for
/// (`x`, `y`) pixels first (touch_pan.zig): a scroll container, or a document for its page. It is found
/// as a turn's is, and where nothing goes that way it is the outermost page. Nothing moves yet.
pub fn panned(document: *Instance, target: *Instance, x: f64, y: f64) *Instance {
    return scrollFrom(document, target, .{ .turn = .{ .x = x, .y = y, .mode = 0 } }, .ask);
}

/// Scroll `box`, which `panned` gave, by (`x`, `y`) pixels: it alone, at its end too, as Chrome
/// latches it.
pub fn pan(box: *Instance, x: f64, y: f64) void {
    const way: Way = .{ .turn = .{ .x = x, .y = y, .mode = 0 } };
    _ = if (box.stateAs(interfaces.Document.State) != null) scrollPage(box, way, .move) else scrollElement(box, way, .move);
}

/// Scroll what the key `key` scrolls in `document`, from `from` on - the element
/// that has the focus, or was pressed last: nobody has taken it. The keys and how far are Blink's (keyboard_event_manager.cc
/// MapKeyCodeForScroll, DefaultSpaceEventHandler), which are the other
/// browsers' but for a few pixels: a line for an arrow, a page for PageUp,
/// PageDown and Space (back with Shift), the page's ends for Home and End, with
/// Control too. With another modifier it is some other command.
pub fn byKey(document: *Instance, from: ?*Instance, key: []const u8, ctrl: bool, alt: bool, shift: bool, meta: bool) void {
    const Named = enum { ArrowUp, ArrowDown, ArrowLeft, ArrowRight, PageUp, PageDown, Home, End, @" " };
    const named = std.meta.stringToEnum(Named, key) orelse return;
    if (alt or meta or (shift and named != .@" ") or (ctrl and named != .Home and named != .End)) return;
    const way: Way = switch (named) {
        .ArrowUp => .{ .lines = .{ .y = -1 } },
        .ArrowDown => .{ .lines = .{ .y = 1 } },
        .ArrowLeft => .{ .lines = .{ .x = -1 } },
        .ArrowRight => .{ .lines = .{ .x = 1 } },
        .PageUp => .{ .pages = -1 },
        .PageDown => .{ .pages = 1 },
        .@" " => .{ .pages = if (shift) -1 else 1 },
        .Home => .start,
        .End => .end,
    };
    _ = scrollFrom(document, from, way, .move);
}

/// Whether the user can scroll `element`: a scroll container, but one that only script scrolls (`overflow: hidden`), with more in it than
/// it shows. Its page's viewport is nobody's. No without a renderer. Only what its style makes a scroll container has its document laid
/// out: who asks of every element of a page (its accessibility tree) asks for no layout where nothing scrolls.
pub fn scrolls(element: *Instance) bool {
    if (@import("platform").capabilities.layout == .unsupported) return false;
    const held = (dom.style.computedStyle(element, null) catch return false) orelse return false;
    defer held.release();
    const across = held.style.keyword(.overflow_x);
    const down = held.style.keyword(.overflow_y);
    if ((across == .visible or across == .clip) and (down == .visible or down == .clip)) return false;
    const box = layout_reads.layoutBox(element) orelse return false;
    if (!box.flags.scroll_container) return false;
    const lets: Lets = .of(held.style, across, down);
    return (lets.x and box.scroll_left_max != 0) or (lets.y and box.scroll_top_max != 0);
}

/// How much of a scrolling box `size` pixels long one page of it goes on by:
/// what was at its end is at its start then (Blink's ScrollableArea: seven
/// eighths, or all but 40 pixels where that is more, in whole pixels).
pub fn pageStep(size: f64) f64 {
    return @floor(@max(size * 0.875, size - 40, 1));
}

/// Whether a scroll moves what it finds, or only asks what that would be.
const Does = enum { move, ask };

/// What took the scroll: a scroll container, or a document for its page; the
/// outermost page where nothing could.
fn scrollFrom(document: *Instance, from: ?*Instance, way: Way, does: Does) *Instance {
    var current = document;
    var start = from;
    for (0..frame_depth) |_| {
        if (start) |element| if (isDone(scrollElement(element, way, does))) return element;
        var at = start;
        while (at) |element| {
            const clip = layout_reads.clipAround(element, null) orelse break;
            if (clip.scroll_container) if (isDone(scrollElement(clip.element, way, does))) return clip.element;
            at = clip.element;
        }
        if (isDone(scrollPage(current, way, does))) return current;
        const container = focus.containerOf(current) orelse return current;
        const base = dom.instance_bridge.getNodeBase(container) orelse return current;
        current = (if (base.documentIsLive()) base.documentInstance() else null) orelse return current;
        start = container;
    }
    return current;
}

/// What a scroll came to in one scrolling box.
const Outcome = enum {
    scrolled,
    /// It is at its end, and keeps the scroll from what is around it (CSS
    /// Overscroll Behavior 1 3: `contain` and `none`).
    kept,
    /// It is not one, or at its end.
    goes_on,
};

fn isDone(outcome: Outcome) bool {
    return outcome != .goes_on;
}

fn scrollElement(element: *Instance, way: Way, does: Does) Outcome {
    const held = (dom.style.computedStyle(element, null) catch return .goes_on) orelse return .goes_on;
    defer held.release();
    // Most elements are none, and the layout is not asked.
    if (held.style.keyword(.overflow_x) == .visible and held.style.keyword(.overflow_y) == .visible) return .goes_on;
    const box = layout_reads.layoutBox(element) orelse return .goes_on;
    if (!box.flags.scroll_container) return .goes_on;
    const lets: Lets = .of(held.style, held.style.keyword(.overflow_x), held.style.keyword(.overflow_y));
    const region = viewed(element, box.client.width, box.client.height);
    const x, const y = lets.distance(way, region.x, region.y);
    const before = layout_reads.scrollPosition(element);
    const to_x = if (lets.x) before.x + x else before.x;
    const to_y = if (lets.y) before.y + y else before.y;
    switch (does) {
        .move => {
            const rest = scroll_snap.restingPlace(element, before, .{ .x = to_x, .y = to_y }, way.intent());
            if (scrolling.scrollElement(element, rest.x, rest.y)) {
                dom.paint_timing.interacted(element);
                return .scrolled;
            }
        },
        // The renderer alone knows how far a box goes: there and back, and no event tells of it.
        .ask => {
            layout_reads.setScrollPosition(element, .{ .x = to_x, .y = to_y });
            defer layout_reads.setScrollPosition(element, before);
            if (!std.meta.eql(layout_reads.scrollPosition(element), before)) return .scrolled;
        },
    }
    return lets.atItsEnd(x, y);
}

fn scrollPage(document: *Instance, way: Way, does: Does) Outcome {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return .kept;
    const before = layout_reads.viewportScrollPosition(document) orelse return .kept;
    const lets = userScrolls(document) orelse return .kept;
    const width: f64 = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0);
    const height: f64 = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0);
    const region = if (interfaces.Document.get_documentElement(document) catch null) |root| viewed(root, width, height) else @import("platform").Point{ .x = width, .y = height };
    const x, const y = lets.distance(way, region.x, region.y);
    const to_x = before.x + if (lets.x) x else 0;
    const to_y = before.y + if (lets.y) y else 0;
    if (to_x != before.x or to_y != before.y) {
        // Clamped to what there is to scroll.
        const after = switch (does) {
            .move => after: {
                const rest = scroll_snap.restingPlace(document, before, .{ .x = to_x, .y = to_y }, way.intent());
                dom.window_globals.performScroll(window, rest.x, rest.y, .user, .instant);
                break :after layout_reads.viewportScrollPosition(document);
            },
            .ask => after: {
                defer _ = layout_reads.scrollViewportTo(document, before.x, before.y);
                break :after layout_reads.scrollViewportTo(document, to_x, to_y);
            },
        } orelse return .kept;
        if (after.x != before.x or after.y != before.y) {
            if (does == .move) dom.paint_timing.interacted(document);
            return .scrolled;
        }
    }
    return lets.atItsEnd(x, y);
}

/// How much `element` shows of what it scrolls, or the window for the root element, where that is `width` by `height`: "reduce the amount of scrolling for paging
/// operations ... so that within the optimal viewing region of the scrollport the user sees a continuous stream of content" (CSS Scroll Snap 1 4.2).
fn viewed(element: *Instance, width: f64, height: f64) @import("platform").Point {
    const region = scrolling.lessPadding(element, .{ .left = 0, .top = 0, .right = width, .bottom = height });
    return .{ .x = @max(0, region.right - region.left), .y = @max(0, region.bottom - region.top) };
}

/// Longer than any page.
const far = 1e9;

/// How a scrolling box may be scrolled by its user, by the axis: one with
/// `hidden` or `clip` is scrolled by script alone.
const Lets = struct {
    x: bool,
    y: bool,
    chains_x: bool,
    chains_y: bool,
    /// Where its next page is: its block direction.
    block: enum { down, right, left },

    /// Those of `style`, with the overflow `across` and `down`.
    fn of(style: *const css.computed_style.ComputedStyle, across: css.style_values.Keyword, down: css.style_values.Keyword) Lets {
        return .{
            .x = across != .hidden and across != .clip,
            .y = down != .hidden and down != .clip,
            .chains_x = style.keyword(.overscroll_behavior_x) == .auto,
            .chains_y = style.keyword(.overscroll_behavior_y) == .auto,
            .block = switch (style.keyword(.writing_mode)) {
                .vertical_lr, .sideways_lr => .right,
                .vertical_rl, .sideways_rl => .left,
                else => .down,
            },
        };
    }

    /// How far `way` is in a box that shows `width` by `height`.
    fn distance(self: Lets, way: Way, width: f64, height: f64) struct { f64, f64 } {
        return switch (way) {
            .turn => |turn| switch (turn.mode) {
                0 => .{ turn.x, turn.y },
                1 => .{ turn.x * line, turn.y * line },
                else => .{ turn.x * width, turn.y * height },
            },
            .lines => |lines| .{ lines.x * line, lines.y * line },
            .pages => |pages| switch (self.block) {
                .down => .{ 0, pages * pageStep(height) },
                .right => .{ pages * pageStep(width), 0 },
                .left => .{ -pages * pageStep(width), 0 },
            },
            .start => .{ 0, -far },
            .end => .{ 0, far },
        };
    }

    /// What becomes of a scroll by (`x`, `y`) that it has no room for.
    fn atItsEnd(self: Lets, x: f64, y: f64) Outcome {
        return if ((x != 0 and !self.chains_x) or (y != 0 and !self.chains_y)) .kept else .goes_on;
    }
};

/// A viewport's overflow is the root element's, or the body's where that is
/// `visible` (CSS Overflow 3 3.3), and its overscroll behavior the root
/// element's. Null for a document with no root element.
fn userScrolls(document: *Instance) ?Lets {
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return null;
    const held = (dom.style.computedStyle(root, null) catch return null) orelse return null;
    defer held.release();
    var across = held.style.keyword(.overflow_x);
    var down = held.style.keyword(.overflow_y);
    if (across == .visible and down == .visible) if (interfaces.Document.get_body(document) catch null) |body| {
        if (dom.style.computedStyle(body, null) catch null) |of_body| {
            defer of_body.release();
            across = of_body.style.keyword(.overflow_x);
            down = of_body.style.keyword(.overflow_y);
        }
    };
    return .of(held.style, across, down);
}

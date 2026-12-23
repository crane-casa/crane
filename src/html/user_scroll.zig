//! What the user scrolls: a turn of the wheel (UI Events, wheel: "the default
//! action of the wheel event ... is typically scrolling the document") and a
//! key that nothing else took (UI Events leaves a key's default action to the
//! platform; HTML 6.6.2 speaks of "keyboard ... scrolling"); CSSOM View 13;
//! GitHub #989.
//!
//! The page that the pointer or the focus is in, and the one around it where
//! that one can go no further: a turn goes whole to one page, as Chrome latches
//! it (InputHandler::FindNodeToLatch) and Firefox does (nsIFrame wheel
//! transactions), and a key too (Blink's ScrollManager::BubblingScroll).
//! (Element scroll containers do not scroll yet, GitHub #640: they come before
//! their page when they do.)

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");

const Instance = runtime.Instance;

/// What a DOM_DELTA_LINE is in pixels: Blink's kScrollbarPixelsPerLineStep.
const line = 40;

/// How deep frames go here, as in `focus.topLevelDocumentOf`.
const frame_depth = 64;

/// How far, in pixels, or to an end of the page.
const Way = union(enum) {
    /// A turn in units of `mode` (WheelEvent.deltaMode).
    turn: struct { x: f64, y: f64, mode: u32 },
    lines: struct { x: f64 = 0, y: f64 = 0 },
    /// Pages in the block direction of the document.
    pages: f64,
    start,
    end,
};

/// Scroll what a turn by (`x`, `y`) in units of `mode` (WheelEvent.deltaMode)
/// over a node of `document` scrolls: its `wheel` event was not cancelled.
pub fn wheel(document: *Instance, x: f64, y: f64, mode: u32) void {
    scroll(document, .{ .turn = .{ .x = x, .y = y, .mode = mode } });
}

/// Scroll what the key `key` scrolls with the focus in `document`: nobody has
/// taken it. The keys and how far are Blink's (keyboard_event_manager.cc
/// MapKeyCodeForScroll, DefaultSpaceEventHandler), which are the other
/// browsers' but for a few pixels: a line for an arrow, a page for PageUp,
/// PageDown and Space (back with Shift), the page's ends for Home and End, with
/// Control too. With another modifier it is some other command.
pub fn byKey(document: *Instance, key: []const u8, ctrl: bool, alt: bool, shift: bool, meta: bool) void {
    const Named = enum { ArrowUp, ArrowDown, ArrowLeft, ArrowRight, PageUp, PageDown, Home, End, @" " };
    const named = std.meta.stringToEnum(Named, key) orelse return;
    if (alt or meta or (shift and named != .@" ") or (ctrl and named != .Home and named != .End)) return;
    scroll(document, switch (named) {
        .ArrowUp => .{ .lines = .{ .y = -1 } },
        .ArrowDown => .{ .lines = .{ .y = 1 } },
        .ArrowLeft => .{ .lines = .{ .x = -1 } },
        .ArrowRight => .{ .lines = .{ .x = 1 } },
        .PageUp => .{ .pages = -1 },
        .PageDown => .{ .pages = 1 },
        .@" " => .{ .pages = if (shift) -1 else 1 },
        .Home => .start,
        .End => .end,
    });
}

/// How much of a viewport `size` pixels long one page of it goes on by: what was
/// at its end is at its start then (Blink's ScrollableArea: seven eighths, or
/// all but 40 pixels where that is more).
fn pageStep(size: f64) f64 {
    return @max(size * 0.875, size - 40, 1);
}

fn scroll(document: *Instance, way: Way) void {
    var current = document;
    for (0..frame_depth) |_| {
        const window = (interfaces.Document.get_defaultView(current) catch null) orelse return;
        const before = layout_reads.viewportScrollPosition(current) orelse return;
        const lets = userScrolls(current) orelse return;
        const width: f64 = @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0);
        const height: f64 = @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0);
        const x: f64, const y: f64 = switch (way) {
            .turn => |turn| switch (turn.mode) {
                0 => .{ turn.x, turn.y },
                1 => .{ turn.x * line, turn.y * line },
                else => .{ turn.x * width, turn.y * height },
            },
            .lines => |lines| .{ lines.x * line, lines.y * line },
            .pages => |pages| switch (lets.block) {
                .down => .{ 0, pages * pageStep(height) },
                .right => .{ pages * pageStep(width), 0 },
                .left => .{ -pages * pageStep(width), 0 },
            },
            .start => .{ 0, -far },
            .end => .{ 0, far },
        };
        const to_x = before.x + if (lets.x) x else 0;
        const to_y = before.y + if (lets.y) y else 0;
        if (to_x != before.x or to_y != before.y) {
            // Clamped to what there is to scroll.
            dom.window_globals.performScroll(window, to_x, to_y);
            const after = layout_reads.viewportScrollPosition(current) orelse return;
            if (after.x != before.x or after.y != before.y) return;
        }
        // Its end. CSS Overscroll Behavior 1 3: `contain` and `none` keep the
        // scroll from the page around it.
        if ((x != 0 and !lets.chains_x) or (y != 0 and !lets.chains_y)) return;
        const container = focus.containerOf(current) orelse return;
        const base = dom.instance_bridge.getNodeBase(container) orelse return;
        current = (if (base.documentIsLive()) base.documentInstance() else null) orelse return;
    }
}

/// Longer than any page.
const far = 1e9;

/// How the viewport of a document may be scrolled by its user, by the axis.
const Lets = struct {
    x: bool,
    y: bool,
    chains_x: bool,
    chains_y: bool,
    /// Where its next page is: the block direction of the root element.
    block: enum { down, right, left },
};

/// Its overflow is the root element's, or the body's where that is `visible`
/// (CSS Overflow 3 3.3), and its overscroll behavior the root element's: a
/// viewport with `hidden` or `clip` is scrolled by script alone. Null for a
/// document with no root element.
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
    return .{
        .x = across != .hidden and across != .clip,
        .y = down != .hidden and down != .clip,
        .chains_x = held.style.keyword(.overscroll_behavior_x) == .auto,
        .chains_y = held.style.keyword(.overscroll_behavior_y) == .auto,
        .block = switch (held.style.keyword(.writing_mode)) {
            .vertical_lr, .sideways_lr => .right,
            .vertical_rl, .sideways_rl => .left,
            else => .down,
        },
    };
}

//! What a turn of the wheel scrolls (UI Events, wheel: "the default action of
//! the wheel event ... is typically scrolling the document"; CSSOM View 13;
//! GitHub #989).
//!
//! The page that the pointer is over, and the one around it where that one can
//! go no further the way of the turn: a turn goes whole to one page, as Chrome
//! latches it (InputHandler::FindNodeToLatch) and Firefox does (nsIFrame
//! wheel transactions). (Element scroll containers do not scroll yet, GitHub
//! #640: they come before their page when they do.)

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

/// Scroll what a turn by (`x`, `y`) in units of `mode` (WheelEvent.deltaMode)
/// over a node of `document` scrolls: its `wheel` event was not cancelled.
pub fn scroll(document: *Instance, x: f64, y: f64, mode: u32) void {
    var current = document;
    for (0..frame_depth) |_| {
        const window = (interfaces.Document.get_defaultView(current) catch null) orelse return;
        const before = layout_reads.viewportScrollPosition(current) orelse return;
        const lets = userScrolls(current) orelse return;
        const unit: [2]f64 = switch (mode) {
            0 => .{ 1, 1 },
            1 => .{ line, line },
            else => .{ @floatFromInt(interfaces.Window.get_innerWidth(window) catch 0), @floatFromInt(interfaces.Window.get_innerHeight(window) catch 0) },
        };
        const to_x = before.x + if (lets.x) x * unit[0] else 0;
        const to_y = before.y + if (lets.y) y * unit[1] else 0;
        if (to_x != before.x or to_y != before.y) {
            // Clamped to what there is to scroll.
            dom.window_globals.performScroll(window, to_x, to_y);
            const after = layout_reads.viewportScrollPosition(current) orelse return;
            if (after.x != before.x or after.y != before.y) return;
        }
        // Its end. CSS Overscroll Behavior 1 3: `contain` and `none` keep the
        // turn from the page around it.
        if ((x != 0 and !lets.chains_x) or (y != 0 and !lets.chains_y)) return;
        const container = focus.containerOf(current) orelse return;
        const base = dom.instance_bridge.getNodeBase(container) orelse return;
        current = (if (base.documentIsLive()) base.documentInstance() else null) orelse return;
    }
}

/// How the viewport of a document may be scrolled by its user, by the axis.
const Lets = struct { x: bool, y: bool, chains_x: bool, chains_y: bool };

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
    };
}

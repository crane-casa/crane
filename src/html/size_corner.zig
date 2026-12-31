//! The corner by which the user makes a box larger or smaller, where its `resize` property lets him (CSS UI 4, 4.1: "whether or not an
//! element is resizable by the user, and if so, along which axis/axes"; a textarea has `both`; GitHub #1729).
//!
//! "When an element is resized by the user, the user agent sets the width and height properties to px unit length values of the size indicated
//! by the user in the element's style attribute DOM, replacing existing property declaration(s), if any, without !important, if any. If an
//! element is resized in only one dimension, only the corresponding property is set, not both" (4.1).
//!
//! The specification does not say where the corner is, nor what holds it. Asked with thirty boxes on Linux
//! (wpt-results/lanes/cmds1/t65-client/evidence/corner.mjs), Chrome 160.0.8195.19 and Firefox 162.0.1 agree in nearly all of it, and so has
//! Crane it: the last 15 px inside the border, at the right, or at the left where `direction` is `rtl`; a press there that the page does not
//! cancel holds the corner, moves no focus and selects nothing; each move writes the axes that have changed, in whole pixels, as `box-sizing`
//! counts them, and what `min-width` and its like say holds as ever. Where the two differ:
//!
//! - How small it gets: 15 by 15 px in Chrome, 20 by 20 in Firefox. Chrome's, and never below the page's own `min-width`. STATED DEVIATION (docs/deviations.md; [ruling cmds1-79]): "The user agent must allow
//!   the user to resize the element with no other constraints than what is imposed by min-width, max-width, min-height, and max-height".
//! - `transform: scale(2)`: both halve the way. `zoom: 2`: Chrome halves it, Firefox does not. Chrome's, which keeps the corner at the pointer.
//! - The middle button: Chrome's resizes too. Firefox's, for the button is the page's and no other control hears it.
//! - `block` and `inline` in a vertical writing mode, with `direction: ltr`: Chrome has the corner at the right, Firefox at the left. Chrome's.
//! - A frame: Chrome resizes it, Firefox does not. Not here yet: its page hears the press.
//!
//! Safari 27.3 (its engine in a window of a probe's own, corner.swift there) resizes the same boxes to the same sizes, and as small as 15 by 15 px.
//! Two things it does otherwise, and not Crane: a text area that is resized gets the focus, and margins in pixels into its `style`.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const layout_reads = @import("layout_reads.zig");
const pointer_point = @import("pointer_point.zig");
const user_input = @import("user_input.zig");

const Instance = runtime.Instance;
const Point = pointer_point.Point;

/// How large the corner is.
const side = 15;
/// And how small a box gets by it, with its borders.
const least = 15;

/// A corner that the primary button is down on, until it is let go of.
pub const Hold = struct {
    box: user_input.Weak,
    /// Where it went down, of the page.
    from: Point,
    ways: Ways,
    /// The left one.
    mirrored: bool,
    /// How large the box was, with its borders and without what `width` and `height` do not count.
    width: Length,
    height: Length,

    /// The pointer is at `point` of the page now.
    pub fn move(self: Hold, point: ?Point) void {
        const box = self.box.get() orelse return;
        const now = inside(box, point orelse return) orelse return;
        const then = inside(box, self.from) orelse return;
        const across = if (self.mirrored) then.x - now.x else now.x - then.x;
        const zoom = dom.zoom.used(box);
        if (self.ways.x) self.width.write(box, "width", across, zoom);
        if (self.ways.y) self.height.write(box, "height", now.y - then.y, zoom);
    }
};

const Ways = struct { x: bool, y: bool };

const Length = struct {
    whole: f64,
    /// What `width` or `height` counts of it is less by this.
    uncounted: f64,

    fn of(content: f64, padding: f64, border: f64, border_box: bool) Length {
        const around = padding + border;
        return .{ .whole = content + around, .uncounted = if (border_box) 0 else around };
    }

    fn write(self: Length, box: *Instance, comptime name: []const u8, by: f64, zoom: f64) void {
        const now = @max(self.whole + by, @min(self.whole, least)) - self.uncounted;
        // One that has not gone this way keeps what its style says.
        if (by == 0) return;
        var buffer: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}px", .{@round(@max(now, 0) / zoom)}) catch return;
        dom.style.inline_style.setProperty(box, name, text, "") catch {};
    }
};

/// The primary button went down on `target`, at `point` of the page: the corner that it holds from now on, `target`'s own or that of a box
/// around it, whose corner is over what is in it.
pub fn pressed(target: *Instance, point: ?Point) ?Hold {
    if (@import("platform").capabilities.layout == .unsupported) return null;
    const at = point orelse return null;
    var box: ?*Instance = target;
    while (box) |one| : (box = dom.style.engine.flatTreeParentElement(one)) if (holdOf(one, at)) |hold| return hold;
    return null;
}

fn holdOf(box: *Instance, point: Point) ?Hold {
    const held = (dom.style.computedStyle(box, null) catch return null) orelse return null;
    defer held.release();
    const style = held.style;
    const vertical = style.keyword(.writing_mode) != .horizontal_tb;
    const ways: Ways = switch (style.keyword(.resize)) {
        .both => .{ .x = true, .y = true },
        .horizontal => .{ .x = true, .y = false },
        .vertical => .{ .x = false, .y = true },
        .@"inline" => .{ .x = !vertical, .y = vertical },
        .block => .{ .x = vertical, .y = !vertical },
        else => return null,
    };
    // "The resize property applies to elements that are scroll containers. UAs may also apply it ... to: Replaced elements representing
    // images or videos": as in Chrome and Firefox, not here.
    switch (style.keyword(.overflow_x)) {
        .visible, .clip => return null,
        else => {},
    }
    const used = layout_reads.usedBox(box, .none) orelse return null;
    if (used.inline_box) return null;
    // (Top, right, bottom, left.)
    const border = used.border;
    const padding = used.padding;
    const border_box = style.keyword(.box_sizing) == .border_box;
    const width: Length = .of(used.content.width, padding[1] + padding[3], border[1] + border[3], border_box);
    const height: Length = .of(used.content.height, padding[0] + padding[2], border[0] + border[2], border_box);
    const mirrored = style.keyword(.direction) == .rtl and !vertical;
    const at = inside(box, point) orelse return null;
    const from_side = if (mirrored) at.x - border[3] else width.whole - border[1] - at.x;
    const from_end = height.whole - border[2] - at.y;
    if (!(from_side > 0 and from_side <= side and from_end > 0 and from_end <= side)) return null;
    return .{ .box = .of(box), .from = point, .ways = ways, .mirrored = mirrored, .width = width, .height = height };
}

/// `point` of the page from the corner of the border box of `box`, as if nothing were transformed.
fn inside(box: *Instance, point: Point) ?Point {
    const document = pointer_point.ownerDocument(box) orelse return null;
    return pointer_point.into(box, pointer_point.fromPage(document, point));
}

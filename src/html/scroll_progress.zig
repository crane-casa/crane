//! How far a scroll container is scrolled along an axis, and from where to where a box in it is in view: what a scroll and a view progress timeline go by (Scroll-driven
//! Animations 1, 2.1, 3.1 and 3.2; dom.scroll_timelines has the timelines; GitHub #1657).
//!
//! The boxes are asked of the renderer, which lays the page out where that is due. "Transforms are ignored, but relative and absolute positioning are accounted for" (3.1):
//! everything here is where the layout has it. Every length is from the start of the axis, which is the right or the bottom edge where the scroll container begins there, and
//! every position is one that the container can be scrolled to, or could if it went that far.

const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const interfaces = @import("interfaces");
const css = @import("css");
const dom = @import("dom");
const layout_reads = @import("layout_reads.zig");
const scroll_snap = @import("scroll_snap.zig");
const scrolling = @import("scrolling.zig");
const sticky_scroll = @import("sticky_scroll.zig");

const Instance = runtime.Instance;
const Pseudo = dom.layout_source.Pseudo;
const Range = css.keyframe_values.Range;

pub const Axis = css.animation_values.Axis;
pub const Insets = css.animation_values.Insets;

/// How far something is scrolled, and how far it can be.
pub const Scrolled = struct { at: f64, most: f64 };

/// From which position to which each of the named ranges is (3.1).
pub const Ranges = std.EnumArray(Range, [2]f64);

/// What is in view, or is not: an element, or a pseudo-element of it.
pub const Subject = struct { element: *Instance, pseudo: Pseudo = .none };

/// A scroll container along one axis.
pub const Scroller = struct {
    source: *Instance,
    /// Its page, whose viewport scrolls.
    is_page: bool,
    axis: scroll_snap.Axis,
    from_end: bool,

    /// Null where `source` has no box that scrolls.
    pub fn of(source: *Instance, axis: Axis) ?Scroller {
        const document = (interfaces.Node.get_ownerDocument(source) catch null) orelse return null;
        // (Which style the window's axes are from: that of its root, though the body's writing mode is the principal one, as the three browsers have it.)
        const is_page = source == (interfaces.Document.get_scrollingElement(document) catch null);
        const speaks = if (is_page) (interfaces.Document.get_documentElement(document) catch null) orelse source else source;
        const held = (dom.style.computedStyle(speaks, null) catch return null) orelse return null;
        defer held.release();
        const upright: scroll_snap.Axis = if (scroll_snap.isHorizontal(held.style)) 1 else 0;
        const along: scroll_snap.Axis = switch (axis) {
            .x => 0,
            .y => 1,
            .block => upright,
            .@"inline" => 1 - upright,
        };
        return .{ .source = source, .is_page = is_page, .axis = along, .from_end = scroll_snap.beginsAtEnd(held.style, along) };
    }

    /// Where it is now. Null for one that has no box, or whose box does not scroll whatever is in it.
    pub fn scrolled(self: Scroller) ?Scrolled {
        const box = layout_reads.layoutBox(self.source) orelse return null;
        if (!self.is_page and !box.flags.scroll_container) return null;
        return self.again(self.mostOf(box));
    }

    /// The same where the layout is the one that it was when it could go as far as `most`.
    pub fn again(self: Scroller, most: f64) Scrolled {
        return .{ .at = @min(@abs(self.position()), most), .most = most };
    }

    fn mostOf(self: Scroller, box: platform.BoxMetrics) f64 {
        if (self.is_page) return @max(0, if (self.axis == 0) box.scroll_width - box.client.width else box.scroll_height - box.client.height);
        return if (self.axis == 0) box.scroll_left_max else box.scroll_top_max;
    }

    /// As scripts read it: negative where it begins at the end.
    fn position(self: Scroller) f64 {
        const at = if (self.is_page) layout_reads.viewportScrollPosition((interfaces.Node.get_ownerDocument(self.source) catch return 0) orelse return 0) orelse return 0 else layout_reads.scrollPosition(self.source);
        return if (self.axis == 0) at.x else at.y;
    }

    fn sideOf(self: Scroller, rect: platform.Rect) [2]f64 {
        return if (self.axis == 0) .{ rect.x, rect.width } else .{ rect.y, rect.height };
    }

    /// Between which positions `subject` is in view, `insets` in from the edges of what this shows. Null for one that has no box.
    pub fn ranges(self: Scroller, subject: Subject, insets: Insets) ?Ranges {
        const box = layout_reads.layoutBox(self.source) orelse return null;
        const most = self.mostOf(box);
        const corner, const port = self.sideOf(box.client);
        const from, const size = self.sideOf(placeOf(subject) orelse return null);
        // Where it would be with nothing scrolled, from the edge that what is in the container begins at.
        const around = if (self.is_page) 0 else self.sideOf(layout_reads.mapRect(self.source, .{}, .laid_out) orelse return null)[0] + corner;
        const unscrolled = from - around + self.position() + self.scrolledBetween(subject.element);
        // And with nothing stuck.
        var room: [sticky_scroll.most_stuck]sticky_scroll.Stuck = undefined;
        const stuck = self.stuckAround(subject.element, &room);
        const path: sticky_scroll.Path = .{ .from = unscrolled - sticky_scroll.movedAt(stuck, self.position()), .size = size, .stuck = stuck, .from_end = if (self.from_end) port else null };

        // "0% progress represents the latest position at which the start border edge of the element's principal box coincides with the end edge of its view progress
        // visibility range", and so on. By where it begins: its start edge at an edge of the range, or its end edge.
        const inset = self.usedInsets(insets, port);
        const at_start = inset[0];
        const at_end = port - inset[1];
        const enters = path.when(at_end, .latest);
        const leaves = path.when(at_start - size, .earliest);
        const inside = [2]f64{ @min(path.when(at_start, .earliest), path.when(at_end - size, .earliest)), @max(path.when(at_start, .latest), path.when(at_end - size, .latest)) };
        return .init(.{
            .cover = .{ enters, leaves },
            .contain = inside,
            .entry = .{ enters, inside[0] },
            .exit = .{ inside[1], leaves },
            .entry_crossing = .{ enters, path.when(at_end - size, .earliest) },
            .exit_crossing = .{ path.when(at_start, .latest), leaves },
            .scroll = .{ 0, most },
        });
    }

    /// The boxes that stick in this one and that `element` is, or is in, the outermost first, in `room`.
    fn stuckAround(self: Scroller, element: *Instance, room: *[sticky_scroll.most_stuck]sticky_scroll.Stuck) []const sticky_scroll.Stuck {
        const allocator = element.ctx.allocator;
        const boxes = layout_reads.stickyBoxes(element, if (self.is_page) null else self.source, allocator) catch return &.{};
        defer allocator.free(boxes);
        const count = @min(boxes.len, room.len);
        for (room[0..count], boxes[0..count]) |*out, *box| out.* = .of(box, self.axis);
        return room[0..count];
    }

    /// How far the scroll containers between `element` and this one are scrolled along the axis, which moves `element` and no timeline.
    fn scrolledBetween(self: Scroller, element: *Instance) f64 {
        var sum: f64 = 0;
        var at = element;
        while (layout_reads.clipAround(at, if (self.is_page) null else self.source)) |clip| : (at = clip.element) {
            if (!clip.scroll_container) continue;
            const by = layout_reads.scrollPosition(clip.element);
            sum += if (self.axis == 0) by.x else by.y;
        }
        return sum;
    }

    /// `insets` in px, of a container that shows `port`: `auto` is its `scroll-padding` (3.4.3).
    fn usedInsets(self: Scroller, insets: Insets, port: f64) [2]f64 {
        const allocator = self.source.ctx.allocator;
        var out: [2]f64 = undefined;
        var padding: ?[2]f64 = null;
        for (&out, insets.sides, 0..) |*side, given, i| {
            if (given) |number| {
                side.* = dom.layout_source.usedNumber(allocator, number, port);
                continue;
            }
            if (padding == null) padding = self.paddingOf(port);
            side.* = padding.?[i];
        }
        return out;
    }

    /// The `scroll-padding` at the start and at the end of the axis.
    fn paddingOf(self: Scroller, port: f64) [2]f64 {
        const document = (interfaces.Node.get_ownerDocument(self.source) catch null) orelse return .{ 0, 0 };
        const speaks = if (self.is_page) (interfaces.Document.get_documentElement(document) catch null) orelse self.source else self.source;
        const less = scrolling.lessPadding(speaks, .{ .left = 0, .top = 0, .right = port, .bottom = port });
        const sides: [2]f64 = if (self.axis == 0) .{ less.left, port - less.right } else .{ less.top, port - less.bottom };
        return if (self.from_end) .{ sides[1], sides[0] } else sides;
    }
};

/// Where the box of `subject` is in the window, with nothing transformed. (What an svg element draws is where it is seen.)
fn placeOf(subject: Subject) ?platform.Rect {
    const allocator = subject.element.ctx.allocator;
    if (subject.pseudo != .none) {
        _, const rects = (layout_reads.pseudoBox(subject.element, subject.pseudo, allocator) catch return null) orelse return null;
        defer allocator.free(rects);
        return if (rects.len == 0) null else bounds(rects);
    }
    if (!layout_reads.isDrawn(subject.element)) if (layout_reads.layoutBox(subject.element)) |box| if (!box.flags.inline_box) {
        const corner = layout_reads.mapRect(subject.element, .{}, .laid_out) orelse return null;
        return .{ .x = corner.x, .y = corner.y, .width = box.offset.width, .height = box.offset.height };
    };
    const rects = layout_reads.clientRects(subject.element, allocator) catch return null;
    defer allocator.free(rects);
    return if (rects.len == 0) null else bounds(rects);
}

fn bounds(rects: []const platform.Rect) platform.Rect {
    const around = dom.client_rects.boundingRect(rects);
    return .{ .x = around.x, .y = around.y, .width = around.width, .height = around.height };
}

test {
    _ = @import("sticky_scroll.zig");
}

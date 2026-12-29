//! A finger that moves scrolls what is under it, unless the page keeps the gesture (GitHub #1028).
//!
//! Pointer Events 4, 7 "Declaring direct manipulation behavior": the user agent takes a touch for a
//! pan where `touch-action` lets it, and "right before" it does it ends the pointer's events
//! (3.1.3.3, "suppress a pointer event stream"); Touch Events, "Cancelability of touch events": a
//! canceled touchstart or first touchmove keeps the gesture the page's. When it is taken, by how
//! much and in which direction is no text's, and is Chrome 160's here, asked over CDP for 109 swipes
//! (wpt-results/lanes/str652/720-evidence/touchpan.txt to touchpan5.txt):
//!
//! - Until the finger is more than 15 pixels from where it went down it may be a tap still, and the
//!   page hears no touchmove (ui/events/gesture_detection's touch slop).
//! - The touchmove after that is the page's to cancel. Each one that it cancels puts the decision
//!   off; the first that it does not cancel decides, and no later one can be canceled.
//! - The way that it has gone by then, less the slop, is the first scroll; the box that takes it is
//!   scrolled until the finger lifts, at its end too.
//! - A finger that goes nearly straight scrolls straight.
//!
//! Two departures, in docs/deviations.md ([ruling str652-73]):
//!
//! - Nothing goes on by itself when the finger has lifted. In Chrome and Firefox 162 the page flies on
//!   by the speed of the last events, which for a client is how fast it sent them: five moves of 20
//!   pixels scroll by 85 in Chrome, and by 153 to 162 where 16 ms or less are between them.
//! - `touch-action: pan-x` is across the screen in a box that a transform has turned, as in both.
//!   7.2 asks for the coordinate space of the element.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const css = @import("css");
const dom = @import("dom");
const platform = @import("platform");
const layout_reads = @import("layout_reads.zig");
const pointer_point = @import("pointer_point.zig");
const range_control = @import("forms/range_control.zig");
const user_scroll = @import("user_scroll.zig");
const Weak = @import("user_input.zig").Weak;

const Instance = runtime.Instance;
const Point = pointer_point.Point;

/// How far from where it went down a finger may go and still be a tap, in CSS pixels: Chrome's touch
/// slop region.
pub const slop = 15;

/// What becomes of the way of one contact.
pub const Pan = struct {
    state: State = .open,
    /// Where its way is measured from: where it went down, or where the page canceled a move last.
    from: ?Point = null,
    /// It has been out of the slop region.
    is_out: bool = false,
    /// The page has canceled a move since: the slop is no part of the way any more.
    was_canceled: bool = false,
    ways: Ways = .{},
    /// The way of the slider that the finger is on: along it, it scrolls nothing.
    slider: ?range_control.Axis = null,
    rail: Rail = .{},
    /// What scrolls: a scroll container, or a document for its page.
    box: ?Weak = null,
    /// How far it scrolls first, once the pointer's events have ended.
    first: ?Point = null,

    pub const State = enum {
        /// Not decided yet.
        open,
        /// The page's: it canceled touchstart, or there is another finger. Or a slider's that the
        /// finger holds.
        the_pages,
        /// `touch-action` keeps it from scrolling: its pointer events go on.
        kept,
        /// The user agent's: it scrolls, and has no pointer events any more.
        scrolls,
    };

    /// Of a contact that goes down on `target` at `at`: before the page hears of it. What a listener
    /// of its pointerdown makes of `touch-action` is for the next one (7.2, "ignored for the
    /// duration of the action").
    pub fn begin(target: *Instance, at: ?Point) Pan {
        // Nothing scrolls without a renderer.
        if (platform.capabilities.layout == .unsupported) return .{ .state = .the_pages };
        return .{ .from = at, .ways = .of(target), .slider = range_control.axisOf(target) };
    }

    /// The page has the gesture, if nobody has it yet.
    pub fn leaveToThePage(self: *Pan) void {
        if (self.state == .open) self.state = .the_pages;
    }

    /// Whether the page is told of a move to `at` by a touchmove.
    pub fn tellsOf(self: *Pan, at: ?Point) bool {
        if (self.state != .open or self.is_out) return true;
        const way = (at orelse return true).minus(self.from orelse return true);
        self.is_out = std.math.hypot(way.x, way.y) > slop;
        return self.is_out;
    }

    /// Whether the page can keep the gesture still, by canceling the event that it hears.
    pub fn isCancelable(self: *const Pan) bool {
        return self.state == .open or self.state == .the_pages;
    }

    /// The page canceled the touchmove to `at`: the next one is asked again, from there.
    pub fn canceled(self: *Pan, at: ?Point) void {
        if (self.state != .open) return;
        self.from = at;
        self.was_canceled = true;
    }

    /// The page has heard of a move to `at` of the contact that went down on `target` in `document`, and
    /// did not cancel it. True where the user agent takes the gesture now: what scrolls is found, the
    /// caller ends the pointer's events, and then asks for the scroll. `holds`: the contact holds the
    /// slider that it is on, which a disabled one is not.
    pub fn takes(self: *Pan, document: *Instance, target: *Instance, at: Point, holds: bool) bool {
        if (self.state != .open or !self.is_out) return false;
        var way = at.minus(self.from orelse return false);
        // It was canceled.
        if (way.x == 0 and way.y == 0) return false;
        const across = @abs(way.x) > @abs(way.y);
        const slides = if (self.slider) |axis| axis == @as(range_control.Axis, if (across) .x else .y) else false;
        self.state = if (slides) (if (holds) .the_pages else .kept) else if (if (across) self.ways.x else self.ways.y) .scrolls else .kept;
        if (self.state != .scrolls) return false;
        const whole = way;
        if (!self.was_canceled) {
            const length = std.math.hypot(way.x, way.y);
            way = .{ .x = way.x * (length - slop) / length, .y = way.y * (length - slop) / length };
        }
        self.from = at;
        self.rail = .of(whole, way);
        self.first = self.ways.only(self.rail.only(way));
        // What is under a finger that goes up comes up with it.
        const box = user_scroll.panned(document, target, -self.first.?.x, -self.first.?.y);
        self.box = .of(box);
        dom.scroll_events.gestureBegins(if (box.stateAs(interfaces.Document.State) != null) box else (interfaces.Node.get_ownerDocument(box) catch null) orelse document, box);
        return true;
    }

    /// The finger has lifted, or is gone.
    pub fn ends(self: *const Pan) void {
        if (self.state != .scrolls) return;
        const box = (self.box orelse return).get() orelse return;
        dom.scroll_events.gestureEnds(box);
        @import("scroll_snap.zig").letGo(box);
    }

    /// The finger is at `at`: what it has gone since the last scroll scrolls.
    pub fn scroll(self: *Pan, at: Point) void {
        const way = self.first orelse self.ways.only(self.rail.straighten(at.minus(self.from orelse return)));
        self.first = null;
        self.from = at;
        const box = self.box orelse return;
        user_scroll.pan(box.get() orelse return, -way.x, -way.y);
    }
};

/// The directions in which the user agent may pan (Pointer Events 4, 7.3).
const Ways = struct {
    x: bool = true,
    y: bool = true,

    /// Those that `touch-action` leaves for a contact on `target`: that of "each element between the
    /// hit tested element and its nearest inclusive ancestor that is a scroll container" (7.2), in the
    /// flat tree, as every property's.
    fn of(target: *Instance) Ways {
        var ways: Ways = .{};
        var at: ?*Instance = target;
        while (at) |element| : (at = dom.style.engine.flatTreeParentElement(element)) {
            // A part of a drawing has none, nor what its contents are shown without.
            const box = layout_reads.layoutBox(element) orelse continue;
            const held = (dom.style.computedStyle(element, null) catch null) orelse continue;
            defer held.release();
            // 7.1, "Applies to: all elements except: non-replaced inline elements, table rows, row
            // groups, table columns, and column groups".
            const display = held.style.display();
            const applies = !box.flags.inline_box and (display.box != .internal or switch (display.internal) {
                .table_row, .table_row_group, .table_header_group, .table_footer_group, .table_column, .table_column_group => false,
                else => true,
            });
            if (applies) ways.lessen(held.style.at(.touch_action));
            if (box.flags.scroll_container) break;
        }
        return ways;
    }

    /// `by`, as far as they let it go.
    fn only(self: Ways, by: Point) Point {
        return .{ .x = if (self.x) by.x else 0, .y = if (self.y) by.y else 0 };
    }

    fn lessen(self: *Ways, value: *const css.style_values.Value) void {
        switch (value.*) {
            .keyword => |keyword| switch (keyword) {
                .auto, .manipulation => {},
                .pan_x => self.y = false,
                .pan_y => self.x = false,
                else => self.* = .{ .x = false, .y = false },
            },
            .text => |text| {
                if (std.mem.indexOf(u8, text.bytes, "pan-x") == null) self.x = false;
                if (std.mem.indexOf(u8, text.bytes, "pan-y") == null) self.y = false;
            },
            else => {},
        }
    }
};

/// A finger that goes nearly along an axis scrolls along it, until it has gone well off it: what
/// Chrome does so that a list does not slide sideways under a thumb.
const Rail = struct {
    way: enum { none, across, down } = .none,
    /// How far the finger is from where it last was on the rail.
    gone: Point = .{},

    /// How many times as far along the axis as beside it.
    const steep = 1.25;
    /// How far beside the rail the finger leaves it, and how far along it that is forgotten.
    const width = 48;

    /// Of a finger that has gone `way`, of which `first` scrolls.
    fn of(way: Point, first: Point) Rail {
        const x, const y = .{ @abs(way.x), @abs(way.y) };
        return .{ .way = if (x > y * steep) .across else if (y > x * steep) .down else .none, .gone = first };
    }

    fn only(self: Rail, by: Point) Point {
        return switch (self.way) {
            .none => by,
            .across => .{ .x = by.x },
            .down => .{ .y = by.y },
        };
    }

    fn straighten(self: *Rail, by: Point) Point {
        if (self.way == .none) return by;
        self.gone = self.gone.plus(by);
        const x, const y = .{ @abs(self.gone.x), @abs(self.gone.y) };
        const along, const beside = if (self.way == .across) .{ x, y } else .{ y, x };
        if (beside > width) self.way = .none else if (along > width) self.gone = .{};
        return self.only(by);
    }
};

test "Rail: a finger that goes nearly straight scrolls straight until it has gone well beside its way" {
    // Chrome 160, touchpan3.txt: up by 40 twice, and then left by 40 twice.
    var rail: Rail = .of(.{ .y = -40 }, .{ .y = -25 });
    for ([_]Point{ .{ .y = -40 }, .{ .x = -40 }, .{ .x = -40 } }, [_]Point{ .{ .y = -40 }, .{}, .{ .x = -40 } }) |by, scrolled| try std.testing.expectEqual(scrolled, rail.straighten(by));
    // Up by 40, and then aslant by 30 three times.
    rail = .of(.{ .y = -40 }, .{ .y = -25 });
    for ([_]Point{ .{ .y = -30 }, .{ .y = -30 }, .{ .x = -30, .y = -30 } }) |scrolled| try std.testing.expectEqual(scrolled, rail.straighten(.{ .x = -30, .y = -30 }));
    for ([_]struct { f64, f64, @FieldType(Rail, "way") }{ .{ -20, -30, .down }, .{ -25, -30, .none }, .{ -30, -30, .none }, .{ -30, -25, .none }, .{ -30, -20, .across } }) |row| {
        try std.testing.expectEqual(row[2], Rail.of(.{ .x = row[0], .y = row[1] }, .{}).way);
    }
}

test "Pan: the page hears of a move once the finger is out of the slop, and may cancel until one is taken" {
    var pan: Pan = .{ .from = .{ .x = 50, .y = 350 } };
    try std.testing.expect(!pan.tellsOf(.{ .x = 50, .y = 335 }));
    try std.testing.expect(pan.tellsOf(.{ .x = 50, .y = 334 }));
    // Back in it is no tap again.
    try std.testing.expect(pan.tellsOf(.{ .x = 50, .y = 350 }));
    try std.testing.expect(pan.isCancelable());
    pan.leaveToThePage();
    try std.testing.expect(pan.isCancelable());
    pan = .{ .from = .{}, .state = .kept };
    pan.leaveToThePage();
    try std.testing.expect(!pan.isCancelable() and pan.tellsOf(.{ .x = 1 }));
}

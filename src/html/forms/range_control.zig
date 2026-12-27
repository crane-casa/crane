//! What the user does to a slider, the input element's Range state (HTML
//! 4.10.5.1.13, which leaves "the user interface" to the browser; GitHub #997,
//! #1083): its keys, a press on its track, and a drag of its thumb, by a mouse or a
//! finger.
//!
//! The keys and the values are Chrome's (asked of Chrome 159; Blink's
//! RangeInputType::HandleKeydownEvent and SliderThumbElement::
//! SetPositionFromPoint): the value goes where the middle of the thumb is.
//! HTML 4.10.5.5: `input` each time that the user moves it, `change` when he is
//! done - at the release, and at each key.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("../form_associated.zig");
const layout_reads = @import("../layout_reads.zig");
const pointer_point = @import("../pointer_point.zig");
const user_input = @import("../user_input.zig");

const Instance = runtime.Instance;
const Point = pointer_point.Point;

/// How long the thumb is, along the track: Chrome's, whose control is as large as
/// Crane's (129 by 16).
const thumb = 16;

/// A slider that a pointer is pressed on, and moves until it is let go of.
pub const Hold = struct {
    slider: user_input.Weak,
    /// Its value before the press.
    from: f64,

    /// The pointer is at `point` of the page now.
    pub fn move(self: Hold, point: ?Point) void {
        const slider = self.slider.get() orelse return;
        const track = Track.of(slider) orelse return;
        _ = setValue(slider, track.valueAt(point orelse return));
    }

    /// It is let go of: a change, unless it is where it was (Chrome and Firefox
    /// compare the two values, whoever moved it), and of one that is gone from
    /// the page or disabled by now too, as in Chrome.
    pub fn end(self: Hold) void {
        const slider = self.slider.get() orelse return;
        if ((interfaces.HTMLInputElement.get_valueAsNumber(slider) catch return) != self.from) commit(slider);
    }
};

pub fn isSlider(element: *Instance) bool {
    if (!form_associated.isInput(element)) return false;
    var buffer: [16]u8 = undefined;
    return std.mem.eql(u8, form_associated.inputType(element, &buffer), "range");
}

/// A way across the page, or down it.
pub const Axis = enum { x, y };

/// The way of `element`, a slider. Null for anything else.
pub fn axisOf(element: *Instance) ?Axis {
    if (!isSlider(element)) return null;
    return if (Lines.of(element).vertical) .y else .x;
}

/// The primary button of a pointer went down on `target`, or a finger, at `point`
/// of the page: the slider that it holds from now on, moved there unless its thumb
/// is what was pressed. Null for anything else, and for a disabled one.
pub fn pressed(target: *Instance, point: ?Point) ?Hold {
    if (!isSlider(target) or form_associated.isDisabled(target)) return null;
    const hold: Hold = .{ .slider = .of(target), .from = interfaces.HTMLInputElement.get_valueAsNumber(target) catch return null };
    if (point) |at| if (Track.of(target)) |track| if (!track.onThumb(at)) hold.move(at);
    return hold;
}

/// `key` went down on `target`: whether it is one of a slider's.
pub fn keyDown(target: *Instance, key: []const u8) bool {
    const Named = enum { ArrowUp, ArrowDown, ArrowLeft, ArrowRight, PageUp, PageDown, Home, End };
    const named = std.meta.stringToEnum(Named, key) orelse return false;
    if (!isSlider(target)) return false;
    if (form_associated.isDisabled(target)) return true;
    const range: Range = .of(target);
    const lines = Lines.of(target);
    const step = range.step orelse (range.maximum - range.minimum) / 100;
    const page = @max((range.maximum - range.minimum) / 10, step);
    const to = switch (named) {
        // The way the thumb goes: a right-to-left slider has its start at the
        // right, a vertical one at the top, unless it is right-to-left.
        .ArrowUp => range.value + if (lines.vertical and !lines.reversed) -step else step,
        .ArrowDown => range.value - if (lines.vertical and !lines.reversed) -step else step,
        .ArrowRight => range.value + if (!lines.vertical and lines.reversed) -step else step,
        .ArrowLeft => range.value - if (!lines.vertical and lines.reversed) -step else step,
        .PageUp => range.value + page,
        .PageDown => range.value - page,
        .Home => range.minimum,
        .End => range.maximum,
    };
    if (setValue(target, to)) commit(target);
    return true;
}

/// The numbers of a slider (4.10.5.1.13): 0 to 100 by 1 where it does not say.
const Range = struct {
    minimum: f64,
    maximum: f64,
    /// Null for `any`.
    step: ?f64,
    value: f64,

    fn of(slider: *Instance) Range {
        const minimum = number(slider, "min") orelse 0;
        const maximum = @max(number(slider, "max") orelse 100, minimum);
        const given = number(slider, "step") orelse 1;
        const any = std.ascii.eqlIgnoreCase(attribute(slider, "step") orelse "", "any");
        return .{ .minimum = minimum, .maximum = maximum, .step = if (any) null else if (given > 0) given else 1, .value = interfaces.HTMLInputElement.get_valueAsNumber(slider) catch minimum };
    }

    fn number(slider: *Instance, comptime name: []const u8) ?f64 {
        return dom.reflection.parseFloatingPoint(attribute(slider, name) orelse return null);
    }

    /// Borrowed: read before anything of the page runs.
    fn attribute(slider: *Instance, comptime name: []const u8) ?[]const u8 {
        const data = dom.element_data.of(slider) orelse return null;
        return (data.attributeAt(data.indexOfLocal(name) orelse return null) orelse return null).value;
    }
};

/// Which way a slider goes.
const Lines = struct {
    vertical: bool = false,
    /// Its least value is at the right, or at the bottom.
    reversed: bool = false,

    fn of(slider: *Instance) Lines {
        const held = (dom.style.computedStyle(slider, null) catch return .{}) orelse return .{};
        defer held.release();
        return .{
            .vertical = held.style.keyword(.writing_mode) != .horizontal_tb,
            .reversed = held.style.keyword(.direction) == .rtl,
        };
    }
};

/// Where the thumb goes: the slider's content box.
const Track = struct {
    slider: *Instance,
    length: f64,
    lines: Lines,
    range: Range,

    fn of(slider: *Instance) ?Track {
        const inner = layout_reads.contentBox(slider) orelse return null;
        const lines: Lines = .of(slider);
        return .{
            .slider = slider,
            .length = if (lines.vertical) inner.content.height else inner.content.width,
            .lines = lines,
            .range = .of(slider),
        };
    }

    /// How far along it `point` of the page is.
    fn along(self: Track, point: Point) f64 {
        const document = (interfaces.Node.get_ownerDocument(self.slider) catch null) orelse return 0;
        const at = pointer_point.fromPage(document, point);
        const inside = pointer_point.intoContentBox(self.slider, .{ .x = at.x, .y = at.y }) orelse return 0;
        const from = if (self.lines.vertical) inside.y else inside.x;
        return if (self.lines.reversed) self.length - from else from;
    }

    /// The value for which the middle of the thumb is at `point`.
    fn valueAt(self: Track, point: Point) f64 {
        const room = self.length - thumb;
        const part = if (room > 0) std.math.clamp((self.along(point) - thumb / 2) / room, 0, 1) else 0;
        return self.range.minimum + part * (self.range.maximum - self.range.minimum);
    }

    fn onThumb(self: Track, point: Point) bool {
        const whole = self.range.maximum - self.range.minimum;
        const part = if (whole > 0) (self.range.value - self.range.minimum) / whole else 0;
        const from = self.along(point) - part * @max(self.length - thumb, 0);
        return from >= 0 and from < thumb;
    }
};

/// The user's value for the slider, which its sanitization brings into its
/// range and to its nearest step; `input` where that is another. Whether it is.
fn setValue(slider: *Instance, value: f64) bool {
    const range: Range = .of(slider);
    var buffer: [400]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{std.math.clamp(value, range.minimum, range.maximum)}) catch return false;
    if (!(dom.form_controls.userEdit(slider, .{ .text = text, .selection_start = 0, .selection_end = 0 }) catch return false)) return false;
    if ((interfaces.HTMLInputElement.get_valueAsNumber(slider) catch return false) == range.value) return false;
    form_associated.fireSimpleEvent(slider, "input", .{ .bubbles = true, .composed = true }) catch {};
    return true;
}

/// "Any time the user commits the change ... set its user validity to true and
/// fire an event named change" (4.10.5.5).
fn commit(slider: *Instance) void {
    // (A listener of `input` may have taken the frame away that the slider is in.)
    if (!user_input.isInFullyActiveDocument(slider)) return;
    dom.form_controls.setUserValidity(slider, true) catch {};
    form_associated.fireSimpleEvent(slider, "change", .{ .bubbles = true }) catch {};
}

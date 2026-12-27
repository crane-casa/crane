//! The two small arrows of a number field, which step it (HTML 4.10.5: "A text control or spinner control"; GitHub #1693): where they are, and what a press on
//! one of them does.
//!
//! No specification says where they are. In a field with letters of 16 px, on Linux: Chrome 160 has them in the last 15 px of the content box, one above the other
//! and together as high as a line of the letters; Firefox 162 in the last 18 px, 9 px each; WebKit 27.2 in the last 16 px, 12 px each; all three in the middle of
//! its height, and at the left where `direction` is `rtl`. Here they are where Chrome has them, which is a place that the others have too.
//!
//! The press steps the field, again after a quarter of a second, and then twenty times a second until the button is up or the pointer has left the arrow (all
//! three). The field's change comes with the release, as in Chrome; Firefox and WebKit have it before that.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const focus = @import("../focus.zig");
const layout_reads = @import("../layout_reads.zig");
const pointer_point = @import("../pointer_point.zig");
const user_input = @import("../user_input.zig");

const Instance = runtime.Instance;
const Point = pointer_point.Point;

const width = 15;
/// How high the two are, of the font's size: a line of its letters.
const line = 1.2;
const first_wait_ms = 250;
const next_wait_ms = 50;

/// An arrow that the primary button is down on, until it is let go of.
pub const Hold = struct {
    /// Shared with the timer: whichever is done last frees it.
    repeat: *Repeat,

    /// The pointer is at `point` of the page now.
    pub fn move(self: Hold, point: ?Point) void {
        const field = self.repeat.field.get() orelse return;
        if (arrowAt(field, point orelse return) != self.repeat.up) self.repeat.is_over = true;
    }

    /// The button is up.
    pub fn end(self: Hold) void {
        const field = self.repeat.field.get();
        self.drop();
        if (field) |still| if (user_input.isReachable(still)) focus.commitUserEdit(still);
    }

    /// The pointer is gone, and nothing is said of it.
    pub fn drop(self: Hold) void {
        self.repeat.is_over = true;
        self.repeat.release();
    }
};

const Repeat = struct {
    allocator: std.mem.Allocator,
    field: user_input.Weak,
    up: bool,
    is_over: bool = false,
    refs: u8 = 1,

    fn release(self: *Repeat) void {
        self.refs -= 1;
        if (self.refs == 0) self.allocator.destroy(self);
    }

    fn arm(self: *Repeat, wait_ms: u64) void {
        const field = self.field.get() orelse return;
        if (!user_input.isReachable(field)) return;
        const timer = field.ctx.getOptionalTimer() orelse return;
        self.refs += 1;
        if (timer.setTimeoutOwned(wait_ms, &fired, self, &dropped) == 0) self.refs -= 1;
    }

    fn fired(data: ?*anyopaque) void {
        const self: *Repeat = @ptrCast(@alignCast(data orelse return));
        defer self.release();
        if (self.is_over) return;
        const field = self.field.get() orelse return;
        // A field at its last step, or one that the page has taken away, disabled or hidden, is stepped no further.
        if (user_input.stepByUser(field, self.up) and !self.is_over) self.arm(next_wait_ms);
    }

    fn dropped(data: ?*anyopaque) void {
        const self: *Repeat = @ptrCast(@alignCast(data orelse return));
        self.release();
    }
};

/// The primary button of a pointer went down on `target` at `point` of the page: the arrow that it holds from now on, which has stepped the field. Null for
/// anything else.
pub fn pressed(target: *Instance, point: ?Point) ?Hold {
    const up = arrowAt(target, point orelse return null) orelse return null;
    const allocator = target.ctx.allocator;
    const repeat = allocator.create(Repeat) catch return null;
    repeat.* = .{ .allocator = allocator, .field = .of(target), .up = up };
    if (user_input.stepByUser(target, up)) repeat.arm(first_wait_ms);
    return .{ .repeat = repeat };
}

/// Which arrow of `target` is at `point` of the page: true for the upper one. Null where none is.
fn arrowAt(target: *Instance, point: Point) ?bool {
    if (!user_input.isNumberInput(target) or !user_input.isMutableTextControl(target)) return null;
    const held = (dom.style.computedStyle(target, null) catch return null) orelse return null;
    defer held.release();
    // `appearance: textfield` is how a page says that it wants none (Firefox; in the two others it says so of the arrows themselves, below).
    if (held.style.keyword(.appearance) == .textfield or held.style.keyword(.writing_mode) != .horizontal_tb) return null;
    const high = held.style.get(.font_size).length.value * line;
    const at_left = held.style.keyword(.direction) == .rtl;
    const inner = (layout_reads.contentBox(target) orelse return null).content;
    const document = (@import("interfaces").Node.get_ownerDocument(target) catch return null) orelse return null;
    const on_page = pointer_point.fromPage(document, point);
    const inside = pointer_point.intoContentBox(target, .{ .x = on_page.x, .y = on_page.y }) orelse return null;
    const across = if (at_left) inside.x else inner.width - inside.x;
    const down = inside.y - inner.height / 2;
    if (across < 0 or across > width or @abs(down) > @min(high, inner.height) / 2) return null;
    if (areHidden(target)) return null;
    return down < 0;
}

/// `::-webkit-inner-spin-button { appearance: none }`, or `display: none`: what a page writes that wants no arrows (Chrome and WebKit).
fn areHidden(field: *Instance) bool {
    const held = (dom.style.computedStyle(field, "-webkit-inner-spin-button") catch return false) orelse return false;
    defer held.release();
    return held.style.keyword(.appearance) == .none or held.style.display().box == .none;
}

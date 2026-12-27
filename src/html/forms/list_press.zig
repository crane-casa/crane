//! A press in a list box that is drawn as the browser draws one, and where the pointer goes with its button down (GitHub #1403).
//!
//! HTML 4.10.7 leaves it to the browser: "the user agent should allow the user to pick an option element from a select element in its list of options (either
//! through a click, ...)". Chrome 160, Firefox 162 and WebKit 27.2 were asked for all of it with a mouse on Linux, and have the same but where a line says
//! otherwise.
//!
//! - The press chooses at once. `input` and `change` are fired when the button is up again, between its mouseup and the click: once for all, and not where what
//!   is chosen is what was, nor where the page has kept the mouseup for itself.
//! - A row is chosen alone, or with Shift all rows from the one that a range begins at (`select_keys.anchorOf`). With Control, or with Command on a Mac, the
//!   others stay as they are, and a row that is chosen is let go of. Both together add a range to what is chosen, as they do with the keys in all three. (With
//!   the mouse so in Firefox; in Chrome and WebKit Control has no say beside Shift.) A list with one choice has none of this.
//! - Until the button is up the range goes on to the row that the pointer comes to; in a list with one choice, the choice. Beside the box nothing changes. Above
//!   it or below it is the row that would be there if the box showed all of them: it is brought into view. (The browsers scroll on by the clock, for as long as
//!   the pointer rests there.)
//! - A group's label, the padding, the room below the last row and a disabled option are nothing to choose, and no range begins there. (In Chrome and WebKit one
//!   that begins beside the rows goes on from the last press.)
//! - A tap of a finger takes a row of many choices to those that are chosen, or from them (Chrome, and WPT select-listbox-touch.optional.html. In Firefox it is
//!   chosen alone; Safari has no touch on a desktop: the integrator's ruling of 2026-11-14).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const associated = @import("../form_associated.zig");
const option_view = @import("option_view.zig");
const pointer_point = @import("../pointer_point.zig");
const select_keys = @import("select_keys.zig");
const select_picker = @import("select_picker.zig");
const user_input = @import("../user_input.zig");

const Instance = runtime.Instance;
const Rows = select_keys.Rows;

/// What is held down with the button.
pub const How = struct {
    /// It is a finger's, which is up again already.
    tap: bool = false,
    /// Control, or Command on a Mac.
    toggle: bool = false,
    /// Shift.
    range: bool = false,
};

/// The list box that the primary button is down in, on one of its rows.
pub const Hold = struct {
    select: user_input.Weak,
    /// The option that the range begins at.
    from: user_input.Weak,
    /// The rows out of the range are as they were before the press (`Before`); or they are not chosen.
    with_others: bool,
    /// Those in it are chosen; or they are let go of.
    chooses: bool,
    /// What was chosen before the press (`Rows.selection`).
    before: u64,

    /// The pointer has gone to `point` of the page, over `hit`.
    pub fn move(self: *const Hold, hit: ?*Instance, point: ?pointer_point.Point) void {
        const select = self.select.get() orelse return;
        if (associated.isDisabled(select)) return;
        var rows = Rows.of(select) orelse return;
        defer rows.deinit();
        const over = if (hit) |element| rowOf(element, select) else null;
        const to = if (over) |option|
            std.mem.indexOfScalar(*Instance, rows.items, option orelse return) orelse return
        else if (option_view.isBeside(select, point orelse return))
            return
        else
            option_view.rowAt(rows.items, point.?) orelse return;
        if (rows.isOfMany() or select_keys.isOffered(rows.items[to], select)) self.goTo(&rows, to);
    }

    /// The button is up, and the page has heard its mouseup and left it to the user agent: "before the relevant user interaction event is queued (e.g. before
    /// a related click event), send select update notifications" (HTML 4.10.7).
    pub fn released(self: *const Hold) void {
        if (self.changed()) |select| select_picker.tellOfChange(select);
    }

    /// The select, where another choice is made in it than was before the press.
    fn changed(self: *const Hold) ?*Instance {
        const select = self.select.get() orelse return null;
        var rows = Rows.of(select) orelse return null;
        defer rows.deinit();
        return if (rows.selection() != self.before) select else null;
    }

    fn goTo(self: *const Hold, rows: *const Rows, to: usize) void {
        const from = std.mem.indexOfScalar(*Instance, rows.items, self.from.get() orelse rows.items[to]) orelse to;
        if (rows.isOfMany()) {
            const others = if (self.with_others) &(runtime.BrowserScope.ofInstance(rows.select).of(Before) catch return).chosen else null;
            for (rows.items, 0..) |item, i| {
                const is_other = i < @min(from, to) or i > @max(from, to) or !select_keys.isOffered(item, rows.select);
                const wanted = if (is_other) others != null and i < others.?.capacity() and others.?.isSet(i) else self.chooses;
                if (select_keys.isSelected(item) != wanted) interfaces.HTMLOptionElement.set_selected(item, wanted) catch {};
            }
        } else dom.form_controls.pickOption(rows.select, rows.items[to], false) catch return;
        select_keys.cameTo(rows.select, rows.items[to], rows.items[from]);
        option_view.show(rows.select, rows.items[to]);
    }
};

/// What was chosen in the list box of a Browser that was pressed last, before that: one bit for each of its options (runtime.BrowserScope).
const Before = struct {
    allocator: std.mem.Allocator,
    chosen: std.DynamicBitSetUnmanaged = .{},

    pub fn init(allocator: std.mem.Allocator) Before {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Before) void {
        self.chosen.deinit(self.allocator);
    }

    fn remember(self: *Before, rows: *const Rows) error{OutOfMemory}!void {
        try self.chosen.resize(self.allocator, rows.items.len, false);
        for (rows.items, 0..) |item, i| self.chosen.setValue(i, select_keys.isSelected(item));
    }
};

/// The list box that `target` is in, or is: one whose rows are the browser's. Null in every other place.
pub fn around(target: *Instance) ?*Instance {
    const select = select_picker.selectOfTarget(target) orelse return null;
    return if (select_picker.isListbox(select) and !select_picker.baseAppearance(select)) select else null;
}

/// The option of `select` that `element` is, or is in: null for any other part of the select, and nothing at all for what is not in it.
fn rowOf(element: *Instance, select: *Instance) ??*Instance {
    if (select_picker.selectOfTarget(element) != select) return null;
    const option: ?*Instance = select_picker.optionOfTarget(element);
    return option;
}

/// The primary button went down on `target` in the list box `select`, and the page has left it to the user agent. What the pointer holds from now on; null where
/// there is nothing to choose.
pub fn pressed(select: *Instance, target: *Instance, how: How) ?Hold {
    const option = select_picker.optionOfTarget(target) orelse return null;
    if (associated.isDisabled(select) or !select_keys.isOffered(option, select)) return null;
    var rows = Rows.of(select) orelse return null;
    defer rows.deinit();
    const at = std.mem.indexOfScalar(*Instance, rows.items, option) orelse return null;
    const many = rows.isOfMany();
    const is_range = many and how.range and !how.tap;
    const with_others = many and (how.toggle or how.tap);
    const from = if (is_range) select_keys.anchorOf(select) orelse option else option;
    const held: Hold = .{
        .select = .of(select),
        .from = .of(from),
        .with_others = with_others,
        .chooses = is_range or !with_others or !select_keys.isSelected(option),
        .before = rows.selection(),
    };
    if (with_others) (runtime.BrowserScope.ofInstance(select).of(Before) catch return null).remember(&rows) catch return null;
    held.goTo(&rows, at);
    return held;
}

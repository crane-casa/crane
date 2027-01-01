//! The keys of a select that is drawn as the browser draws one: a drop-down box, whose picker Crane does not open, and a list box (GitHub #1692). One with
//! `appearance: base-select` has its own (select_picker.zig).
//!
//! HTML 4.10.7 leaves them to the browser: "The user agent should allow the user to pick an option element from a select element in its list of options (either
//! through a click, ... or through any other mechanism)". Chrome 160, Firefox 162 and WebKit 27.2 were asked for each on Linux and have the same but where a line
//! says otherwise. Every key that changes what is selected fires one `input` and one `change`, before its keyup, and one that changes nothing fires none.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const associated = @import("../form_associated.zig");
const options = @import("options.zig");
const option_view = @import("option_view.zig");
const select_picker = @import("select_picker.zig");
const user_input = @import("../user_input.zig");

const Instance = runtime.Instance;
const Choosing = dom.form_controls.Choosing;

const Move = enum { ArrowUp, ArrowDown, ArrowLeft, ArrowRight, PageUp, PageDown, Home, End };

/// A picker shows so many rows at most (Firefox's SelectParent.sys.mjs, MAX_ROWS): a page of a closed drop-down box is as many as that would show, but for the
/// one that stays in view. (Firefox. In Chrome and WebKit it is three options, in a box of any length.)
const rows_of_a_picker = 20;

/// `key` went down in `select` and nobody took it.
pub fn keyDown(select: *Instance, key: []const u8, modifiers: user_input.Modifiers) void {
    // (One of many choices in a popup has its keys there, and none beside it: select_picker.zig.)
    if (associated.isDisabled(select) or select_picker.isPopupOfMany(select)) return;
    if (std.mem.eql(u8, key, " ")) return if (modifiers.ctrl) {
        _ = space(select, true);
    };
    const move = std.meta.stringToEnum(Move, key) orelse return;
    var rows = Rows.of(select) orelse return;
    defer rows.deinit();
    if (select_picker.isListbox(select)) listBox(&rows, move, modifiers) else dropDown(&rows, move, modifiers);
}

/// In a drop-down box a key picks another option at once.
fn dropDown(rows: *Rows, move: Move, modifiers: user_input.Modifiers) void {
    // With Alt the arrows open the picker (Chrome, Firefox), which is not there: the next arrow is the one that goes on, as a client counts them.
    if (modifiers.alt) return;
    const from = dom.form_controls.selectedIndex(rows.select) catch return;
    const to = switch (move) {
        .ArrowUp, .ArrowDown, .ArrowLeft, .ArrowRight => arrow: {
            const along = select_picker.arrowDirection(rows.select, @tagName(move));
            // (Left and right too, in lines that go across: Chrome and Firefox. With a modifier they are the browser's.)
            if (along == 0 and (modifiers.ctrl or modifiers.meta)) return;
            break :arrow rows.on(from, 1, if (along != 0) along > 0 else move == .ArrowRight);
        },
        .PageUp, .PageDown => rows.on(from, rows_of_a_picker - 1, move == .PageDown),
        .Home => rows.on(null, 1, true),
        .End => rows.on(null, 1, false),
    } orelse return;
    if (to == from) return;
    dom.form_controls.pickOption(rows.select, rows.items[to], false) catch return;
    select_picker.tellOfChange(rows.select);
}

/// In a list box it goes to another row, which is selected alone; with Shift as many as there are from the one before it, with Control none, and Space selects
/// there. (Those two are for a box of many choices.)
fn listBox(rows: *Rows, move: Move, modifiers: user_input.Modifiers) void {
    const place = dom.form_controls.choosing(rows.select) catch return;
    const many = associated.hasAttribute(rows.select, "multiple");
    const before = rows.selection();
    const end, const anchor = rows.placesOf(place, before);
    const page = @max(option_view.rowsShown(rows.select), 2) - 1;
    const found = switch (move) {
        .ArrowUp, .ArrowDown, .ArrowLeft, .ArrowRight => arrow: {
            const along = select_picker.arrowDirection(rows.select, @tagName(move));
            if (along == 0) return;
            break :arrow rows.on(end, 1, along > 0);
        },
        .PageUp, .PageDown => rows.on(end, page, move == .PageDown),
        .Home => rows.on(null, 1, true),
        .End => rows.on(null, 1, false),
    };
    // At the last one the key still lets go of the others (Firefox and WebKit; Chrome leaves them).
    const to = found orelse end orelse return;
    const is_range = many and modifiers.shift;
    place.* = .{ .end = .of(rows.items[to]), .anchor = .of(rows.items[if (is_range) anchor orelse to else to]), .is_apart = many and !is_range and (modifiers.ctrl or modifiers.meta) };
    if (place.is_apart) {
        if (anchor) |from| place.anchor = .of(rows.items[from]);
    } else {
        const from = if (is_range) anchor orelse to else to;
        rows.choose(@min(from, to), @max(from, to), is_range and (modifiers.ctrl or modifiers.meta));
    }
    place.selection = rows.selection();
    option_view.show(rows.select, rows.items[to]);
    if (place.selection != before) select_picker.tellOfChange(rows.select);
}

/// Space where Control has gone in a list box of many, or with Control: the row there is selected, or is no more. Whether it was one of these. (WebKit has the
/// first alone.)
pub fn space(target: *Instance, with_control: bool) bool {
    if (!associated.isSelect(target) or !associated.hasAttribute(target, "multiple") or !select_picker.isListbox(target) or select_picker.baseAppearance(target) or associated.isDisabled(target)) return false;
    const place = dom.form_controls.choosing(target) catch return false;
    if (!with_control and !place.is_apart) return false;
    var rows = Rows.of(target) orelse return false;
    defer rows.deinit();
    const before = rows.selection();
    if (!with_control and place.selection != before) return false;
    const at = rows.placesOf(place, before)[0] orelse rows.on(null, 1, true) orelse return true;
    if (!isOffered(rows.items[at], target)) return true;
    interfaces.HTMLOptionElement.set_selected(rows.items[at], !isSelected(rows.items[at])) catch return true;
    place.* = .{ .end = .of(rows.items[at]), .anchor = .of(rows.items[at]), .is_apart = true, .selection = rows.selection() };
    select_picker.tellOfChange(target);
    return true;
}

/// Control+A, Command+A on a Mac: all rows of a list box of many choices. Whether `target` is one.
pub fn selectAll(target: *Instance) bool {
    if (!associated.isSelect(target) or !associated.hasAttribute(target, "multiple") or !select_picker.isListbox(target) or select_picker.baseAppearance(target)) return false;
    if (associated.isDisabled(target)) return true;
    const place = dom.form_controls.choosing(target) catch return true;
    var rows = Rows.of(target) orelse return true;
    defer rows.deinit();
    const before = rows.selection();
    if (rows.items.len == 0) return true;
    rows.choose(0, rows.items.len - 1, false);
    place.* = .{ .anchor = .of(rows.items[0]), .end = .of(rows.items[rows.items.len - 1]), .selection = rows.selection() };
    if (place.selection != before) select_picker.tellOfChange(target);
    return true;
}

/// The option that a range begins at in the list box `select`, with Shift: a press asks here too.
pub fn anchorOf(select: *Instance) ?*Instance {
    const place = dom.form_controls.choosing(select) catch return null;
    var rows = Rows.of(select) orelse return null;
    defer rows.deinit();
    return rows.items[rows.placesOf(place, rows.selection())[1] orelse return null];
}

/// A press has come to `end` in the list box `select`, and has chosen what it chooses there: the keys go on from it, and a range from `anchor`.
pub fn cameTo(select: *Instance, end: *Instance, anchor: *Instance) void {
    const place = dom.form_controls.choosing(select) catch return;
    var rows = Rows.of(select) orelse return;
    defer rows.deinit();
    place.* = .{ .end = .of(end), .anchor = .of(anchor), .selection = rows.selection() };
}

/// `option` is what a user picks in `select`, and nothing else is selected then. Whether that is a change.
pub fn pickAlone(select: *Instance, option: *Instance) bool {
    var rows = Rows.of(select) orelse return false;
    defer rows.deinit();
    const at = std.mem.indexOfScalar(*Instance, rows.items, option) orelse return false;
    const before = rows.selection();
    rows.choose(at, at, false);
    return rows.selection() != before;
}

/// Whether a user may choose `option` of `select`: it is not disabled, by itself or by its group, and it is there to be seen: no `hidden` one, nor one in a
/// group that is hidden (Chrome and Firefox; WebKit goes to those too).
pub fn isOffered(option: *Instance, select: *Instance) bool {
    if (options.isDisabled(option)) return false;
    var node: ?*Instance = option;
    while (node) |element| : (node = associated.parentOf(element)) {
        if (element == select) break;
        const held = (dom.style.computedStyle(element, null) catch null) orelse continue;
        defer held.release();
        if (held.style.display().box == .none) return false;
    }
    return true;
}

pub fn isSelected(option: *Instance) bool {
    return interfaces.HTMLOptionElement.get_selected(option) catch false;
}

/// A select's list of options, as it is now: no script runs while one is held but what `tellOfChange` fires, which comes last. (That may end the select's realm,
/// so `deinit` asks nothing of the select.)
pub const Rows = struct {
    select: *Instance,
    items: []*Instance,
    allocator: std.mem.Allocator,

    pub fn of(select: *Instance) ?Rows {
        var list: std.ArrayList(*Instance) = .empty;
        defer list.deinit(select.ctx.allocator);
        options.collect(select, select.ctx.allocator, &list) catch return null;
        return .{ .select = select, .items = list.toOwnedSlice(select.ctx.allocator) catch return null, .allocator = select.ctx.allocator };
    }

    pub fn deinit(self: *Rows) void {
        self.allocator.free(self.items);
    }

    /// Whether more than one of them may be chosen.
    pub fn isOfMany(self: *const Rows) bool {
        return associated.hasAttribute(self.select, "multiple");
    }

    /// The row `by` further on from `from`, or the first behind that which a user may choose; the last one before it where there is none so far. From before the
    /// first (behind the last) where `from` is null. Null where none is on that way.
    fn on(self: *const Rows, from: ?usize, by: usize, forward: bool) ?usize {
        var found: ?usize = null;
        var left = by;
        var at = from;
        while (true) {
            const next = if (at) |i| (if (forward) i + 1 else if (i == 0) return found else i - 1) else if (forward) 0 else if (self.items.len == 0) return found else self.items.len - 1;
            if (next >= self.items.len) return found;
            at = next;
            left -|= 1;
            if (!isOffered(self.items[next], self.select)) continue;
            found = next;
            if (left == 0) return found;
        }
    }

    /// The rows that `place` names, its end and its anchor: both the first that is selected, where something else is selected than was then, by the page's
    /// doing (a script's `selectedIndex` counts so in all three).
    fn placesOf(self: *const Rows, place: *const Choosing, now: u64) [2]?usize {
        const goes_on = place.selection == now;
        const end = (if (goes_on) self.indexOf(place.end) else null) orelse self.firstSelected();
        return .{ end, (if (goes_on) self.indexOf(place.anchor) else null) orelse end };
    }

    fn indexOf(self: *const Rows, row: Choosing.Row) ?usize {
        return std.mem.indexOfScalar(*Instance, self.items, row.get() orelse return null);
    }

    fn firstSelected(self: *const Rows) ?usize {
        for (self.items, 0..) |item, i| if (isSelected(item)) return i;
        return null;
    }

    /// Those from `first` to `last` that may be chosen are selected, and no other but what was before, if `with_others`.
    fn choose(self: *const Rows, first: usize, last: usize, with_others: bool) void {
        if (!associated.hasAttribute(self.select, "multiple")) {
            dom.form_controls.pickOption(self.select, self.items[last], false) catch {};
            return;
        }
        for (self.items, 0..) |item, i| {
            const is_selected = isSelected(item);
            const wanted = if (i >= first and i <= last) isOffered(item, self.select) else is_selected and with_others;
            if (is_selected != wanted) interfaces.HTMLOptionElement.set_selected(item, wanted) catch {};
        }
    }

    /// Which of them are selected, as one number.
    pub fn selection(self: *const Rows) u64 {
        var hash: std.hash.Wyhash = .init(self.items.len);
        for (self.items, 0..) |item, i| if (isSelected(item)) hash.update(std.mem.asBytes(&i));
        return hash.final();
    }
};

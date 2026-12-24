//! What a press in a field does to its caret and its selection (GitHub #1132).
//!
//! HTML 4.10.20 has a field's selection from the user agent and says of no press what becomes of it.
//! This is what Chrome 160 and Firefox 162 do on Linux, asked over their protocols
//! (wpt-results/lanes/str652/1067-evidence/fieldclicks.txt, fieldpresses.txt, fieldpresses2.txt):
//!
//! - The caret goes to the edge of a letter that is nearest to the pointer, on the line that it is level
//!   with (field_caret.zig `nearestTo`); with Shift the end of the selection that moves goes there.
//! - The second press takes the word (word_navigation.zig `wordAt`), the third the line, up to and with
//!   its line break (Firefox leaves the line break), and all of a field of one line.
//! - Until the button is up the selection follows the pointer, by letters, words or lines as it began,
//!   and keeps what the press took. The page hears `select` once, when the button is up, after the click.
//! - A press in what is selected leaves it, for a drag of it: the caret goes there when the button is up
//!   again at the same place and the page has not kept the mouseup for itself. That is before the click, as
//!   in Firefox: with `onclick="this.select()"` a second click selects all again. (Chrome puts the caret
//!   there after the click's listeners.)
//! - Where the page selects some of the field's text while the press gives the field the focus
//!   (`onfocus="this.select()"`), that is what is selected after the click.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const dom = @import("dom");
const field_caret = @import("field_caret.zig");
const form_associated = @import("form_associated.zig");
const pointer_point = @import("pointer_point.zig");
const user_input = @import("user_input.zig");

const Instance = runtime.Instance;
const Selection = dom.form_controls.EditorSelection;

/// What the pointer's button is held down on, in a field.
pub const Hold = struct {
    field: user_input.Weak,
    /// What the press took: from there on the selection follows the pointer.
    taken: Span,
    by: By,
    /// The press was in what was selected: the caret goes here, when the button is up with the pointer at
    /// `at` still.
    waits: ?field_caret.To = null,
    at: ?pointer_point.Point,

    /// The pointer has gone to `point` of its page.
    pub fn move(self: *Hold, point: ?pointer_point.Point) void {
        if (self.by == .nothing) {
            // It would drag the selected text along: the text stays, and is selected still.
            if (!std.meta.eql(self.at, point)) self.waits = null;
            return;
        }
        const field = self.field.get() orelse return;
        const to = placeIn(field, point) orelse return;
        const span = spanAt(field, to, self.by) orelse return;
        // Before what the press took the selection goes back from its end, and after it on from its
        // start.
        const next: Selection = if (span.start < self.taken.start)
            .{ .start = span.start, .end = self.taken.end, .backward = true }
        else
            .{ .start = self.taken.start, .end = @max(span.end, self.taken.end) };
        select(field, next, if (self.by == .letters) to else null);
    }

    /// The button is up, and the page has heard its mouseup and left it to the user agent.
    pub fn released(self: *const Hold) void {
        const to = self.waits orelse return;
        select(self.field.get() orelse return, .{ .start = to.offset, .end = to.offset }, to);
    }

    /// ... and the click after it is over: the page hears what this press has selected.
    pub fn ended(self: *const Hold) void {
        if (self.by != .nothing) user_input.fireFieldSelected(self.field.get() orelse return);
    }
};

/// Some of a field's text, in UTF-16 code units.
const Span = struct { start: u32, end: u32 };

const By = enum { letters, words, lines, nothing };

/// A button went down on `field` at `point` of the page, for the `count`th time there, and the page has
/// left it to the user agent. What the pointer holds from now on; null where the field stays as it is.
/// `is_chosen`: the page has selected in the field what it wants there, since the press gave it the focus.
pub fn pressed(field: *Instance, point: ?pointer_point.Point, count: u32, extends: bool, is_chosen: bool) ?Hold {
    if (is_chosen) return null;
    const to = placeIn(field, point) orelse return null;
    const by: By = switch (count) {
        0, 1 => .letters,
        2 => .words,
        else => .lines,
    };
    var hold: Hold = .{ .field = .of(field), .taken = .{ .start = to.offset, .end = to.offset }, .by = by, .at = point };
    if (by != .letters) {
        hold.taken = spanAt(field, to, by) orelse return null;
        select(field, .{ .start = hold.taken.start, .end = hold.taken.end }, null);
        return hold;
    }
    const before = dom.form_controls.editorSelection(field) orelse return null;
    if (!extends and isIn(before, to.offset)) {
        hold.by = .nothing;
        hold.waits = to;
        return hold;
    }
    const anchor = if (!extends) to.offset else if (before.backward) before.end else before.start;
    hold.taken = .{ .start = anchor, .end = anchor };
    select(field, .{ .start = @min(anchor, to.offset), .end = @max(anchor, to.offset), .backward = to.offset < anchor }, to);
    return hold;
}

/// The second button, which opens a menu, takes the caret with it, but not out of what is selected.
pub fn pressedForMenu(field: *Instance, point: ?pointer_point.Point) void {
    const to = placeIn(field, point) orelse return;
    const before = dom.form_controls.editorSelection(field) orelse return;
    if (!isIn(before, to.offset)) select(field, .{ .start = to.offset, .end = to.offset }, to);
}

fn isIn(selected: Selection, offset: u32) bool {
    return selected.start < selected.end and offset >= selected.start and offset <= selected.end;
}

/// The place in `field` that is nearest to `point`, which is one of the page around every frame.
fn placeIn(field: *Instance, point: ?pointer_point.Point) ?field_caret.To {
    const document = (interfaces.Node.get_ownerDocument(field) catch return null) orelse return null;
    const at = (point orelse return null).minus(pointer_point.viewportOrigin(document));
    return field_caret.nearestTo(field, at.x, at.y);
}

/// `next` is selected in `field`, where that is something else than before, and the page is not told
/// (`Hold.ended`). `caret` is where the end of it that moves stands, but for a word or a line, whose end the
/// layout was not asked for.
fn select(field: *Instance, next: Selection, caret: ?field_caret.To) void {
    const before = dom.form_controls.editorSelection(field) orelse return;
    if (std.meta.eql(before, next)) return;
    dom.form_controls.setEditorSelection(field, next);
    if (caret) |to| to.pressed(field);
}

/// The word or the line of `field`'s text that `to` is in, or the place itself.
fn spanAt(field: *Instance, to: field_caret.To, by: By) ?Span {
    if (by == .letters or by == .nothing) return .{ .start = to.offset, .end = to.offset };
    var text = (dom.form_controls.editorText(field) catch return null) orelse return null;
    defer text.deinit(field.ctx.allocator);
    const whole = text.asSlice();
    // A field of one line is one, and what a password has in it no press says.
    if (!form_associated.isTextArea(field) and (by == .lines or isPassword(field))) return .{ .start = 0, .end = form_associated.utf16Length(whole) };
    const byte = infra.wtf8.positionOfCodeUnit(whole, to.offset).byte;
    const span = if (by == .lines) lineAt(whole, byte) else @import("word_navigation.zig").wordAt(whole, byte, to.upstream);
    return .{ .start = form_associated.utf16Length(whole[0..span[0]]), .end = form_associated.utf16Length(whole[0..span[1]]) };
}

fn isPassword(field: *Instance) bool {
    return std.ascii.eqlIgnoreCase(dom.accessibility.attribute(field, "type") orelse "", "password");
}

/// The line that byte `at` is in, with the line break that ends it.
fn lineAt(whole: []const u8, at: usize) [2]usize {
    const start = if (std.mem.lastIndexOfScalar(u8, whole[0..at], '\n')) |line_break| line_break + 1 else 0;
    const end = if (std.mem.indexOfScalarPos(u8, whole, at, '\n')) |line_break| line_break + 1 else whole.len;
    return .{ start, end };
}

test "a third press takes a line with its line break" {
    const text = "one two\nthree\n\nfour";
    for ([_][3]usize{ .{ 2, 0, 8 }, .{ 7, 0, 8 }, .{ 8, 8, 14 }, .{ 14, 14, 15 }, .{ 15, 15, 19 }, .{ 19, 15, 19 } }) |row| {
        try std.testing.expectEqual([2]usize{ row[1], row[2] }, lineAt(text, row[0]));
    }
}

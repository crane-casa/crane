//! Where the caret of a field is among the lines that it shows, as the layout has them (platform 6.9
//! textPlace; GitHub #1067): where a key that goes by lines and a press take it, and that its user
//! sees it.
//!
//! A text area and a field of one line show a part of their text, and scroll it so that the caret is
//! in that part, after each key, each letter, each paste and each deletion, and after focus(). HTML
//! leaves how a field shows its text to the user agent; this is Chrome 160's, asked over CDP
//! (wpt-results/lanes/str652/1067-evidence/fieldviews.txt), and Firefox's but for a script that sets
//! the selection, which scrolls there, and focus(), which does not. What scrolls the least shows the
//! whole line of the caret, and sideways the caret; focus() has it in the middle, where it was out of
//! sight, in the field and in what is around it. (An undo scrolls in neither.)
//!
//! The text of a field is laid out for who asks for it (html_layout's control_text.zig), and that is
//! nobody in most pages that a user types into. So a letter only leaves word that the caret has moved
//! (`moved`), and the field scrolls when somebody asks where it is scrolled to (`settle`), or at once
//! where a listener would hear of it. Of several letters the last one counts: the line of the caret is
//! in view then, by the shortest way from where the field was. A key that goes by lines asks for the
//! lines anyhow.

const std = @import("std");
const runtime = @import("runtime");
const platform = @import("platform");
const infra = @import("infra");
const interfaces = @import("interfaces");
const dom = @import("dom");
const caret_sides = @import("caret_sides.zig");
const caret_view = @import("caret_view.zig");
const form_associated = @import("form_associated.zig");
const layout_reads = @import("layout_reads.zig");
const line_axes = @import("line_axes.zig");
const scrolling = @import("scrolling.zig");
const user_scroll = @import("user_scroll.zig");

const types = dom.event_listener_types;
const Instance = runtime.Instance;
const Link = dom.same_object.Link;
const Rect = platform.Rect;

/// What the user's last steps in the fields of a Browser left to be known (runtime.BrowserScope).
pub const Carets = struct {
    allocator: std.mem.Allocator,
    last: ?Last = null,
    /// The fields whose caret was moved since anybody asked where they are scrolled to.
    unseen: std.ArrayList(Link) = .empty,
    /// The field that a script selected in last, and how often scripts did so.
    by_script: ?struct { field: Link, count: u64 } = null,

    pub fn init(allocator: std.mem.Allocator) Carets {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Carets) void {
        self.unseen.deinit(self.allocator);
    }

    fn placeOf(self: *const Carets, field: *Instance) ?usize {
        return for (self.unseen.items, 0..) |link, i| (if (link.instance == field and link.isLive()) break i) else null;
    }

    fn note(self: *Carets, field: *Instance) void {
        if (self.placeOf(field) != null) return;
        // Those that are gone make room first.
        if (self.unseen.items.len == self.unseen.capacity) {
            var kept: usize = 0;
            for (self.unseen.items) |link| if (link.isLive()) {
                self.unseen.items[kept] = link;
                kept += 1;
            };
            self.unseen.shrinkRetainingCapacity(kept);
        }
        // Out of memory: the field stays where it is.
        self.unseen.append(self.allocator, .to(field)) catch {};
    }
};

/// The caret that the user has moved last, for as long as what is selected is what he has left.
const Last = struct {
    field: Link,
    selection: dom.form_controls.EditorSelection,
    caret: u32,
    /// It is at the end of a line that wraps there, where the next line begins at the same offset; or behind the letter before it, where the one behind it is
    /// seen elsewhere on the line.
    upstream: bool,
    /// How far from the start of the lines the arrows take it, over those that are shorter; null after
    /// any other step.
    column: ?f64,
};

/// How `field`'s text is laid out, in UTF-16 code units, which the DOM counts in.
pub const Place = struct {
    offset: u32,
    upstream: bool,
    caret: Rect,
    line: Rect,
    first: u32,
    last: u32,
    wraps: bool,
};

/// The text of a field as its user edits it, and what the layout has of it: the same, or of a password
/// a dot for each code point (dom.layout_source).
pub const Shown = struct {
    field: *Instance,
    text: runtime.DOMString,
    is_password: bool,

    fn of(field: *Instance) ?Shown {
        const text = (dom.form_controls.editorText(field) catch return null) orelse return null;
        return .{ .field = field, .text = text, .is_password = form_associated.isInput(field) and std.ascii.eqlIgnoreCase(dom.accessibility.attribute(field, "type") orelse "", "password") };
    }

    fn deinit(self: *Shown) void {
        self.text.deinit(self.field.ctx.allocator);
    }

    fn length(self: *const Shown) u32 {
        return form_associated.utf16Length(self.text.asSlice());
    }

    fn at(self: *const Shown, offset: u32, upstream: bool) ?Place {
        return self.ask(.{ .kind = .offset, .offset = self.shownAt(offset), .upstream = upstream });
    }

    /// Where the caret is before byte `at` of the text, which is no password, or behind the letter before it.
    pub fn caretAt(self: *const Shown, at_byte: usize, upstream: bool) ?Rect {
        return (layout_reads.textPlace(self.field, .{ .kind = .offset, .offset = at_byte, .upstream = upstream }) orelse return null).caret;
    }

    /// Where `offset`, in the units of the DOM, is in bytes of what the layout has.
    fn shownAt(self: *const Shown, offset: u32) usize {
        const text = self.text.asSlice();
        const byte = infra.wtf8.positionOfCodeUnit(text, offset).byte;
        return if (self.is_password) codePoints(text[0..byte]) * dot.len else byte;
    }

    fn near(self: *const Shown, x: f64, y: f64) ?Place {
        return self.ask(.{ .kind = .point, .point = .{ .x = x, .y = y } });
    }

    fn ask(self: *const Shown, question: platform.TextAt) ?Place {
        const found = layout_reads.textPlace(self.field, question) orelse return null;
        return .{ .offset = self.unitsAt(found.offset), .upstream = found.upstream, .caret = found.caret, .line = found.line, .first = self.unitsAt(found.first), .last = self.unitsAt(found.last), .wraps = found.wraps };
    }

    /// Where `shown`, in bytes of what the layout has, is in the text. (An empty text area shows its
    /// placeholder, which is no text of the user's.)
    fn unitsAt(self: *const Shown, shown: usize) u32 {
        const text = self.text.asSlice();
        if (!self.is_password) return form_associated.utf16Length(text[0..@min(shown, text.len)]);
        var left = shown / dot.len;
        for (text, 0..) |byte, i| {
            if (byte & 0xC0 == 0x80) continue;
            if (left == 0) return form_associated.utf16Length(text[0..i]);
            left -= 1;
        }
        return form_associated.utf16Length(text);
    }

    const dot = dom.layout_source.password_dot;

    fn codePoints(text: []const u8) usize {
        var count: usize = 0;
        for (text) |byte| count += @intFromBool(byte & 0xC0 != 0x80);
        return count;
    }
};

const has_layout = platform.capabilities.layout != .unsupported;

fn existing(field: *Instance) ?*Carets {
    return runtime.BrowserScope.ofInstance(field).existing(Carets);
}

/// A script has said what is selected in `field` ("set the selection range"), the same as before or not.
pub fn selectedByScript(field: *Instance) void {
    const carets = runtime.BrowserScope.ofInstance(field).of(Carets) catch return;
    // (Read before it is written: a literal is made in its place.)
    const count = if (carets.by_script) |last| last.count +% 1 else 1;
    carets.by_script = .{ .field = .to(field), .count = count };
}

/// How often scripts have done so, in the Browser of `node`.
pub fn selectionsByScript(node: *Instance) u64 {
    return ((existing(node) orelse return 0).by_script orelse return 0).count;
}

/// Whether the last of them, since `count` was their number, was in `field`.
pub fn isChosenSince(field: *Instance, count: u64) bool {
    const last = (existing(field) orelse return false).by_script orelse return false;
    return last.count != count and last.field.instance == field and last.field.isLive();
}

/// The user has moved the caret of `field`, by a letter, a paste, a deletion or a key: the field shows
/// it before anybody is told where it is scrolled to, and so does the page around it (caret_view.zig).
pub fn moved(field: *Instance) void {
    if (!has_layout) return;
    const carets = runtime.BrowserScope.ofInstance(field).of(Carets) catch return;
    carets.last = null;
    if (isHeard(field, types.known("scroll")) or isHeard(field, types.known("scrollend"))) bringInto(field, .nearest) else carets.note(field);
    caret_view.moved(field);
}

/// Whether anybody may hear an event of `event_type` that is fired at `field`, a field or any other
/// element, and does not bubble: a listener of its own, or one that captures around it. No is exact.
/// (Most pages listen to their window's scroll: that is not this.)
pub fn isHeard(field: *Instance, event_type: *const types.Key) bool {
    if (types.hears(field, event_type)) return true;
    var node = dom.instance_bridge.getNodeBase(field) orelse return false;
    while (node.parent_node) |parent| {
        // The way may go through a slot of its tree.
        if (parent.is_shadow_host) return true;
        node = parent;
        if (node.hasEventListenerBlock() and types.hasCapturingListenersOfType(node.instance(), event_type)) return true;
    }
    // At a shadow root it ends: the event is not composed.
    if (node.node_type != dom.NodeBase.DOCUMENT_NODE) return false;
    const window = (interfaces.Document.get_defaultView(node.instance()) catch null) orelse return false;
    return types.hasCapturingListenersOfType(window, event_type);
}

/// Somebody asks where `element` is scrolled to: a field whose caret was moved scrolls to it first.
pub fn settle(element: *Instance) void {
    if (!has_layout or !(form_associated.isTextArea(element) or form_associated.isInput(element))) return;
    const carets = existing(element) orelse return;
    if (carets.placeOf(element) != null) bringInto(element, .nearest);
}

/// focus() has come to `field`: its selection is in view. `around` says how in the boxes around it and
/// in the window, where they have no room for all of the field and may show a part without (Blink's
/// TextControlElement::UpdateSelectionOnFocus reveals the selection alone; Firefox 162 and Safari 27.3
/// show it as well: WPT textarea-scroll-selection.html).
pub fn focused(field: *Instance, around: ?scrolling.Reveal) void {
    if (!has_layout) return;
    const selection = dom.form_controls.editorSelection(field) orelse return;
    // At the start of a text that is not scrolled, which it is in most fields, the field shows it.
    if (selection.start != 0 or !layout_reads.isAtItsStart(field)) bringInto(field, .if_needed);
    if (around) |how| scrolling.revealArea(field, selected(field, .all) orelse return, how);
}

/// Scrolls `field` until its caret is in view, as far as `how` says; `.if_needed` until something of
/// its selection is.
fn bringInto(field: *Instance, how: scrolling.Align) void {
    if (existing(field)) |carets| if (carets.placeOf(field)) |i| {
        _ = carets.unseen.swapRemove(i);
    };
    _ = scrolling.showWithin(field, selected(field, if (how == .if_needed) .all else .caret) orelse return, how);
}

/// Where the caret of `field` is in its page's viewport, or `.all` that is selected, from its one end
/// to the other.
fn selected(field: *Instance, what: enum { caret, all }) ?scrolling.Area {
    const selection = dom.form_controls.editorSelection(field) orelse return null;
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    const caret = if (selection.backward) selection.start else selection.end;
    const place = shown.at(caret, isUpstream(field, caret)) orelse return null;
    const area = areaOf(&place);
    if (what == .caret or selection.start == selection.end) return area;
    const its = areaOf(&(shown.at(if (selection.backward) selection.end else selection.start, false) orelse return area));
    return .{ .left = @min(area.left, its.left), .top = @min(area.top, its.top), .right = @max(area.right, its.right), .bottom = @max(area.bottom, its.bottom) };
}

/// What is selected in `field` and where its caret is, for whoever draws them: in bytes of what the layout has of its text.
pub const Marked = struct {
    from: u32,
    to: u32,
    caret: u32,
    /// Where the letter behind the caret ends; the caret's own place where there is none.
    behind: u32,
    /// The caret is at the end of a line that wraps there.
    upstream: bool,
};

/// Null: `field` has no text that a user can go through.
pub fn marked(field: *Instance) ?Marked {
    const selection = dom.form_controls.editorSelection(field) orelse return null;
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    const unit = if (selection.backward) selection.start else selection.end;
    const caret = shown.shownAt(unit);
    const text = shown.text.asSlice();
    const byte = infra.wtf8.positionOfCodeUnit(text, unit).byte;
    const long = if (byte >= text.len or text[byte] == '\n') 0 else if (shown.is_password) Shown.dot.len else std.unicode.utf8ByteSequenceLength(text[byte]) catch 1;
    return .{ .from = @intCast(shown.shownAt(selection.start)), .to = @intCast(shown.shownAt(selection.end)), .caret = @intCast(caret), .behind = @intCast(caret + long), .upstream = isUpstream(field, unit) };
}

fn areaOf(place: *const Place) scrolling.Area {
    return line_axes.areaOf(&place.caret, &place.line);
}

/// Whether the caret of `field`, which is at `caret`, is at the end of a line that wraps there.
fn isUpstream(field: *Instance, caret: u32) bool {
    const last = lastAt(field, caret) orelse return false;
    return last.upstream;
}

fn lastAt(field: *Instance, caret: u32) ?Last {
    const last = (existing(field) orelse return null).last orelse return null;
    if (last.field.instance != field or !last.field.isLive() or last.caret != caret) return null;
    return if (std.meta.eql(dom.form_controls.editorSelection(field), last.selection)) last else null;
}

/// Where a key takes a caret by the lines that the field shows.
pub const Motion = enum { line_start, line_end, line_up, line_down, page_up, page_down };

/// A place that a caret goes to.
pub const To = struct {
    offset: u32,
    /// The layout was asked for its line (`along`, `nearestTo`): these are of that line.
    by_lines: bool = false,
    upstream: bool = false,
    column: ?f64 = null,
    /// A page key's: how far down from the line that it came from, or to its side in a vertical text. What the field shows goes along.
    page: f64 = 0,
    is_vertical: bool = false,

    /// A key has taken the caret of `field` there, and its user sees it.
    pub fn taken(self: To, field: *Instance) void {
        if (!has_layout) return;
        if (!self.by_lines) return moved(field);
        self.pressed(field);
        const scrolled = layout_reads.scrollPosition(field);
        if (self.page != 0) _ = if (self.is_vertical) scrolling.scrollElement(field, scrolled.x + self.page, null) else scrolling.scrollElement(field, null, scrolled.y + self.page);
        bringInto(field, .nearest);
        caret_view.moved(field);
    }

    /// A press has. The field stays as it is scrolled, also where its line is seen in half, until the next
    /// letter (Chrome 160 and Firefox 162: fieldpresses3.txt).
    pub fn pressed(self: To, field: *Instance) void {
        if (!has_layout) return;
        const carets = runtime.BrowserScope.ofInstance(field).of(Carets) catch return;
        const selection = dom.form_controls.editorSelection(field) orelse return;
        carets.last = .{ .field = .to(field), .selection = selection, .caret = self.offset, .upstream = self.upstream, .column = self.column };
    }
};

/// Where `motion` takes the caret of `field` from `caret`. Null where the layout knows no lines of it.
pub fn along(field: *Instance, caret: u32, motion: Motion) ?To {
    if (!has_layout) return null;
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    const last = lastAt(field, caret);
    const here = shown.at(caret, if (last) |was| was.upstream else false) orelse return null;
    const axes: line_axes.LineAxes = .of(field);
    const thick = if (axes == .across) here.line.height else here.line.width;
    const lines: f64 = switch (motion) {
        .line_start => return .{ .offset = here.first, .by_lines = true },
        .line_end => return .{ .offset = here.last, .by_lines = true, .upstream = here.wraps },
        .line_up => -1,
        .line_down => 1,
        .page_up => 0 - linesOfPage(field, axes, thick),
        .page_down => linesOfPage(field, axes, thick),
    };
    const start = scrolling.portOf(field) orelse return null;
    const scrolled = layout_reads.scrollPosition(field);
    const from = if (axes == .across) start.left - scrolled.x else start.top - scrolled.y;
    const column = (if (last) |was| was.column else null) orelse (if (axes == .across) here.caret.x else here.caret.y) - from;
    const next = axes.next(&here.line);
    // Past the first line the text begins, and past the last one it ends (platform.TextAt.point).
    const there = (if (axes == .across)
        shown.near(from + column, here.line.y + (lines + 0.5) * thick)
    else
        shown.near(here.line.x + thick / 2 + lines * next.x, from + column)) orelse return null;
    // A page that comes to the last line goes to its end, and to the first line to its start.
    const offset = switch (motion) {
        .page_down => if (there.last == shown.length()) there.last else there.offset,
        .page_up => if (there.first == 0) 0 else there.offset,
        else => there.offset,
    };
    return .{ .offset = offset, .by_lines = true, .is_vertical = axes != .across, .upstream = there.upstream and offset == there.offset, .column = column, .page = if (motion == .page_up or motion == .page_down) (if (axes == .across) there.line.y - here.line.y else there.line.x - here.line.x) else 0 };
}

/// Where an arrow to the left or to the right takes the caret of `field` from `caret`, over the letter that is seen beside it (caret_sides.zig). Null: the
/// text runs to the right, or nobody lays it out, and the letters follow each other in its order.
pub fn toSide(field: *Instance, caret: u32, side: caret_sides.Side) ?union(enum) { to: To, along: struct { from: u32, is_forward: bool } } {
    if (!has_layout) return null;
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    const text = shown.text.asSlice();
    return switch (caret_sides.stepInField(&shown, infra.wtf8.positionOfCodeUnit(text, caret).byte, isUpstream(field, caret), side)) {
        .along => |from| .{ .along = .{ .from = form_associated.utf16Length(text[0..from.at]), .is_forward = from.is_forward } },
        .to => |place| .{ .to = .{ .offset = form_associated.utf16Length(text[0..place.at]), .by_lines = true, .upstream = place.upstream } },
    };
}

/// How many lines a page of `field` goes on by: as many as there are in what a page scrolls by, so that
/// one of before stays (Blink's VerticalScrollDistance).
fn linesOfPage(field: *Instance, axes: line_axes.LineAxes, line: f64) f64 {
    const box = layout_reads.boxSize(field) orelse return 1;
    return std.math.clamp(@divFloor(user_scroll.pageStep(if (axes == .across) box.client.height else box.client.width), @max(line, 1)), 1, 10_000);
}

/// The line of the caret of `field`, in its page's viewport, once the field shows it.
pub fn lineOf(field: *Instance) ?scrolling.Area {
    if (!has_layout) return null;
    settle(field);
    return selected(field, .caret);
}

/// Where a caret stands before the code unit at `offset` of `field`'s text, in its page's viewport.
pub fn rectOf(field: *Instance, offset: u32) ?Rect {
    if (!has_layout) return null;
    settle(field);
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    return (shown.at(offset, false) orelse return null).caret;
}

/// The place in `field` that is nearest to (`x`, `y`) of its page's viewport, where a press puts the
/// caret: above the first line the start of the text, below the last one its end. Null where the layout
/// knows none.
pub fn nearestTo(field: *Instance, x: f64, y: f64) ?To {
    if (!has_layout) return null;
    settle(field);
    var shown = Shown.of(field) orelse return null;
    defer shown.deinit();
    const place = shown.near(x, y) orelse return null;
    return .{ .offset = place.offset, .by_lines = true, .upstream = place.upstream };
}

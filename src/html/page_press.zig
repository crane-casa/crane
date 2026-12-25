//! What a press on the text of a page, or of an editing host, does to the caret and to what is selected
//! (GitHub #1143).
//!
//! UI Events has "start a text selection" among the default actions of `mousedown`, and no text says
//! more. This is what Chrome 160 and Firefox 162 do on Linux, asked over their protocols
//! (wpt-results/lanes/str652/richtext-evidence/pagepresses.txt):
//!
//! - The caret goes to the edge of a letter that is nearest to the pointer (page_text.zig), in an editing
//!   host and in any other text; with Shift what is selected goes on to there.
//! - The second press takes the word, across the elements that it is in, and the third the paragraph: up
//!   to its last letter, as in Firefox (Chrome goes on to the start of the next paragraph, which would be
//!   joined to this one by the next letter).
//! - Until the button is up what is selected follows the pointer, by letters, words or paragraphs as it
//!   began.
//! - A press in what is selected leaves it until the button is up, and has its caret there then (Selection
//!   API: a user action does not make a selection empty; Chrome does, in a text that is no editing host's).
//! - `selectstart` is fired before the selection is another one, where it was empty or collapsed, and may
//!   keep it as it was (Selection API; as in Chrome; Firefox fires none for a caret).
//!
//! Nothing is selected from a control, from a link or anything else that would be dragged, from a canvas or
//! a video, on which the page draws or shows its own (both browsers: wpt-results/lanes/parse2/evidence/
//! drag-canvas-focus-chrome-firefox-linux1.txt; WPT selection/canvas-drag.html), nor from what has
//! `user-select: none` (CSS UI 4 6.1), but in an editing host. And when the page puts the focus somewhere else
//! while the button is down, the selection follows the pointer no longer.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const dom = @import("dom");
const drag_and_drop = @import("drag_and_drop.zig");
const editing = @import("execcommand/common.zig");
const find_in_page = @import("find_in_page.zig");
const focusing = @import("focus.zig");
const form_associated = @import("form_associated.zig");
const inner_text = @import("inner_text.zig");
const page_text = @import("page_text.zig");
const pointer_point = @import("pointer_point.zig");
const user_input = @import("user_input.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const Position = page_text.Position;

/// What the pointer's button is held down on, in the text of a page.
pub const Hold = struct {
    document: user_input.Weak,
    /// The editing host that the press was in: what is selected from there stays in it.
    host: ?user_input.Weak,
    by: By,
    /// What the press took: from there on the selection follows the pointer.
    start: Mark,
    end: Mark,
    /// The press was in what was selected: the caret goes to `start`, when the button is up with the pointer at
    /// `at` still.
    waits: bool = false,
    at: ?pointer_point.Point,
    /// Who has the focus from this press on.
    focused: ?user_input.Weak = null,

    /// The pointer has gone to `point` of the page around every frame.
    pub fn move(self: *Hold, point: ?pointer_point.Point) void {
        if (self.by == .nothing) {
            if (!std.meta.eql(self.at, point)) self.waits = false;
            return;
        }
        const document = self.document.get() orelse return;
        // The page has given it to a field, say, and the selection with it: it does not come back with the pointer (WPT
        // selection/textcontrols/focus.html, which all three browsers pass).
        if (focusing.designatedAreaOf(document) != if (self.focused) |weak| weak.get() else null) {
            self.by = .nothing;
            return;
        }
        const host = if (self.host) |weak| weak.get() orelse return else null;
        const to = placeAt(document, host, point) orelse return;
        const selection = selectionOf(document) orelse return;
        // From where it begins now: a page may have moved that since (an editor does).
        if (self.by == .letters) return interfaces.Selection.call_extend(selection, to.position.node, .passed(to.position.offset)) catch {};
        const taken: Span = .{ .start = self.start.get() orelse return, .end = self.end.get() orelse return };
        const span = spanAt(to, self.by) orelse Span{ .start = to.position, .end = to.position };
        // Before what the press took the selection goes back from its end, and after it on from its start.
        if (isBefore(span.start, taken.start))
            select(selection, taken.end, span.start)
        else
            select(selection, taken.start, if (isBefore(span.end, taken.end)) taken.end else span.end);
    }

    /// The button is up, and the page has heard its mouseup and left it to the user agent.
    pub fn released(self: *const Hold) void {
        if (self.waits) _ = self.selects(self.start, self.start);
    }

    /// Something is selected from `anchor` on to `focus`, or the caret put there, unless the page keeps the
    /// selection as it is. Selection API 3.1: `selectstart` is fired "prior to changing the selection if the
    /// selection was previously empty or the previously associated range was collapsed", at the node where the
    /// new range begins.
    fn selects(self: *const Hold, anchor: Mark, focus: Mark) bool {
        if (interfaces.Selection.get_isCollapsed(self.selectionNow() orelse return false) catch true) {
            if (!@import("execcommand/root.zig").fireSelectStart((anchor.get() orelse return false).node)) return false;
        }
        select(self.selectionNow() orelse return false, anchor.get() orelse return false, focus.get() orelse return false);
        return true;
    }

    fn selectionNow(self: *const Hold) ?*Instance {
        return selectionOf(self.document.get() orelse return null);
    }
};

/// A place in the page that is kept while its script runs.
const Mark = struct {
    node: user_input.Weak,
    offset: u32,

    fn of(position: Position) Mark {
        return .{ .node = .of(position.node), .offset = position.offset };
    }

    /// Null once the node has gone from the page. A text that has become shorter has it at its end.
    fn get(self: Mark) ?Position {
        const node = self.node.get() orelse return null;
        const base = dom.instance_bridge.getNodeBase(node) orelse return null;
        if (!base.is_connected) return null;
        return .{ .node = node, .offset = @min(self.offset, lengthOf(node)) };
    }
};

const Span = struct { start: Position, end: Position };

const By = enum { letters, words, paragraphs, nothing };

pub const Press = struct {
    /// For the how manieth time at the same place.
    count: u32 = 1,
    /// Shift is held down.
    extends: bool = false,
    /// A finger's: it puts a caret in an editing host, and in any other text it selects nothing.
    is_tap: bool = false,
};

/// A button went down on `hit` at `point` of the page around every frame, and the page has left it to the
/// user agent. What the pointer holds from now on; null where the selection stays as it is.
pub fn pressed(hit: *Instance, point: ?pointer_point.Point, how: Press) ?Hold {
    var hold = begun(hit, point, how) orelse return null;
    // (The press has moved the focus before, and the caret may have, into an editing host.)
    hold.focused = if (focusing.designatedAreaOf(hold.document.get() orelse return null)) |area| .of(area) else null;
    return hold;
}

fn begun(hit: *Instance, point: ?pointer_point.Point, how: Press) ?Hold {
    const host = editing.editingHostOf(hit) catch null;
    if (host == null and (how.is_tap or !startsSelection(hit))) return null;
    const document = (interfaces.Node.get_ownerDocument(hit) catch null) orelse return null;
    const selection = selectionOf(document) orelse return null;
    const to = placeFrom(hit, host, point) orelse return null;
    const by: By = switch (how.count) {
        0, 1 => .letters,
        2 => .words,
        else => .paragraphs,
    };
    var hold: Hold = .{ .document = .of(document), .host = if (host) |element| .of(element) else null, .by = by, .start = .of(to.position), .end = .of(to.position), .at = point };
    if (by != .letters) {
        const span = spanAt(to, by) orelse return hold;
        hold.start = .of(span.start);
        hold.end = .of(span.end);
        return if (hold.selects(hold.start, hold.end)) hold else null;
    }
    if (how.extends) if (interfaces.Selection.get_anchorNode(selection) catch null) |anchor| {
        // Not out of an editing host, nor into one.
        if ((editing.editingHostOf(anchor) catch null) == host) {
            const from: Mark = .of(.{ .node = anchor, .offset = interfaces.Selection.get_anchorOffset(selection) catch 0 });
            return if (hold.selects(from, hold.start)) hold else null;
        }
    };
    if (holds(selection, to.position)) {
        hold.by = .nothing;
        hold.waits = true;
        return hold;
    }
    return if (hold.selects(hold.start, hold.start)) hold else null;
}

/// The second button, which opens a menu, takes the caret with it, but not out of what is selected.
pub fn pressedForMenu(hit: *Instance, point: ?pointer_point.Point) void {
    _ = pressed(hit, point, .{}) orelse return;
}

/// Whether a press on `hit`, which is in no editing host, may select something.
fn startsSelection(hit: *Instance) bool {
    var current: ?*Instance = hit;
    while (current) |node| : (current = dom.style.engine.flatTreeParentElement(node)) {
        if (form_associated.isButton(node) or form_associated.isSelect(node) or form_associated.isInput(node)) return false;
        inline for (.{ "canvas", "video", "audio" }) |name| if (node == hit and form_associated.isElementNamed(node, name)) return false;
        if (node.stateAs(interfaces.HTMLElement.State) != null and (interfaces.HTMLElement.get_draggable(node) catch false)) return false;
    }
    return inner_text.isSelectable(hit);
}

/// The place that is nearest to `point` in `document`, or in `host` where the press was in one.
fn placeAt(document: *Instance, host: ?*Instance, point: ?pointer_point.Point) ?page_text.Nearest {
    const at = (point orelse return null).minus(pointer_point.viewportOrigin(document));
    const hit = page_text.elementAt(document, at.x, at.y) orelse host orelse (interfaces.Document.get_documentElement(document) catch null) orelse return null;
    const from = if (host) |element| (if (contains(element, hit)) hit else element) else hit;
    if (host == null and !inner_text.isSelectable(from)) return null;
    return placeFrom(from, host, point);
}

/// ... in what `element` shows. A place on the other side of an editing host's edge is the nearest one at
/// the edge.
fn placeFrom(element: *Instance, host: ?*Instance, point: ?pointer_point.Point) ?page_text.Nearest {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const at = (point orelse return null).minus(pointer_point.viewportOrigin(document));
    var found = page_text.nearestIn(element, at.x, at.y) orelse return null;
    const own = editing.editingHostOf(found.position.node) catch null;
    if (own == host) return found;
    // The outermost node around the place that is not of `host`, beside which it is then.
    var node = found.position.node;
    while (dom.instance_bridge.getNodeBase(node)) |base| {
        const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
        if ((editing.editingHostOf(parent) catch null) == host) {
            const is_behind = found.position.offset > 0;
            found = .{ .position = .{ .node = parent, .offset = @as(u32, @intCast(base.index())) + @intFromBool(is_behind) } };
            return found;
        }
        node = parent;
    }
    return null;
}

fn contains(ancestor: *Instance, node: *Instance) bool {
    return dom.pointer_states.isShadowIncludingInclusiveDescendant(dom.instance_bridge.getNodeBase(node) orelse return false, dom.instance_bridge.getNodeBase(ancestor) orelse return false);
}

/// The word or the paragraph that `at` is in. Null where there is none.
fn spanAt(at: page_text.Nearest, by: By) ?Span {
    if (by == .letters or by == .nothing) return null;
    var arena_state = std.heap.ArenaAllocator.init(at.position.node.ctx.allocator);
    defer arena_state.deinit();
    const text = (find_in_page.Shown.around(arena_state.allocator(), at.position.node) catch return null) orelse return null;
    const paragraph = text.paragraphAt(at.position.node, at.position.offset) orelse return null;
    const found = if (by == .paragraphs) paragraph.span else (wordIn(arena_state.allocator(), &text, paragraph, at.is_behind) catch return null) orelse return null;
    const first = text.source(found[0]) orelse return null;
    const last = text.source(found[1] - 1) orelse return null;
    return .{ .start = .{ .node = first.node, .offset = first.start }, .end = .{ .node = last.node, .offset = last.end } };
}

/// The word, the punctuation mark or the space behind `paragraph.at`, and at the end of a line the last word
/// there (word_navigation.zig `wordAt`).
fn wordIn(arena: std.mem.Allocator, text: *const find_in_page.Shown, paragraph: find_in_page.Shown.Paragraph, is_behind: bool) !?[2]usize {
    const chars = text.chars[paragraph.span[0]..paragraph.span[1]];
    var bytes: std.ArrayList(u8) = .empty;
    // Where each character begins in `bytes`.
    const starts = try arena.alloc(usize, chars.len + 1);
    for (chars, starts[0..chars.len]) |char, *start| {
        start.* = bytes.items.len;
        var buffer: [4]u8 = undefined;
        try bytes.appendSlice(arena, buffer[0..try std.unicode.wtf8Encode(char, &buffer)]);
    }
    starts[chars.len] = bytes.items.len;
    const word = @import("word_navigation.zig").wordAt(bytes.items, starts[paragraph.at - paragraph.span[0]], is_behind);
    if (word[0] == word[1]) return null;
    const first = std.sort.lowerBound(usize, starts, word[0], order);
    const last = std.sort.lowerBound(usize, starts, word[1], order);
    return .{ paragraph.span[0] + first, paragraph.span[0] + last };
}

fn order(a: usize, b: usize) std.math.Order {
    return std.math.order(a, b);
}

fn select(selection: *Instance, anchor: Position, focus: Position) void {
    if (anchor.node == focus.node and anchor.offset == focus.offset) {
        interfaces.Selection.call_collapse(selection, anchor.node, .passed(anchor.offset)) catch {};
    } else {
        interfaces.Selection.call_setBaseAndExtent(selection, anchor.node, anchor.offset, focus.node, focus.offset) catch {};
    }
}

/// Whether something is selected, and `at` is in it or at its edge.
fn holds(selection: *Instance, at: Position) bool {
    if (interfaces.Selection.get_isCollapsed(selection) catch true) return false;
    const range = interfaces.Selection.call_getRangeAt(selection, 0) catch return false;
    return (interfaces.Range.call_isPointInRange(range, at.node, at.offset) catch false);
}

fn isBefore(a: Position, b: Position) bool {
    const first = dom.instance_bridge.getNodeBase(a.node) orelse return false;
    const second = dom.instance_bridge.getNodeBase(b.node) orelse return false;
    return find_in_page.position(first, a.offset, second, b.offset) == .before;
}

fn selectionOf(document: *Instance) ?*Instance {
    return interfaces.Document.call_getSelection(document) catch null;
}

fn lengthOf(node: *Instance) u32 {
    if (dom.character_data.dataOf(node)) |data| return form_associated.utf16Length(data);
    const list = interfaces.Node.get_childNodes(node) catch return 0;
    return interfaces.NodeList.get_length(list) catch 0;
}

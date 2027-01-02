//! Where a caret goes one step to its right or to its left, as it is seen: Selection.modify() by "right" and "left", and the two arrow keys in an editing
//! host (Selection API, modify() steps 7 and 8, "resolved text direction"; GitHub #1921).
//!
//! In a text that runs from right to left the next letter of the text is the one to the left, and on a line with letters of both kinds the one that is seen
//! beside the caret may stand far off in the text. The layout knows where each is. Between two runs one offset is at two places of the line: behind the
//! letter before it, and before the one behind it. Which of them the caret is at goes by the letter that it has gone over (`upstream`), as in Chrome, and
//! the specification leaves it to that ("caret affinity based on the direction of cursor movement").
//!
//! A text with no such letter, and every vertical one, goes forward to the right, and nothing is asked of the layout.
//!
//! In a field the two keys do the same (GitHub #1340), as in Firefox 162. In Chrome 160 they go through its text in one direction, the field's, whatever
//! is beside the caret.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const infra = @import("infra");
const intl = @import("intl");
const platform = @import("platform");
const bidi = @import("glyphs").bidi;
const form_associated = @import("form_associated.zig");
const layout_reads = @import("layout_reads.zig");
const line_axes = @import("line_axes.zig");
const page_text = @import("page_text.zig");

const field_caret = @import("field_caret.zig");

const Instance = runtime.Instance;
const Position = page_text.Position;

pub const Side = enum { left, right };

/// What a step to a side is in the order of the text.
pub const Step = union(enum) {
    /// Forward in it, or back, from `from`.
    along: struct { from: Position, is_forward: bool },
    /// To a place on the same line.
    to: struct { position: Position, upstream: bool },
};

/// `Step` by the bytes of one text.
pub const InText = union(enum) {
    along: struct { at: usize, is_forward: bool },
    to: struct { at: usize, upstream: bool },
};

/// Whose letters they are: a Text node's, or those that a field shows.
const Letters = union(enum) {
    text: *Instance,
    field: *const field_caret.Shown,

    /// Where a caret before byte `at` is, or behind the letter before that.
    fn caretAt(self: Letters, at: usize, upstream: bool) ?platform.Rect {
        return switch (self) {
            .text => |text| (layout_reads.textPlace(text, .{ .kind = .offset, .offset = at, .upstream = upstream }) orelse return null).caret,
            .field => |field| field.caretAt(at, upstream),
        };
    }
};

/// By a letter, from a caret at `focus`, which `upstream` says is behind the letter before it.
pub fn step(focus: Position, upstream: bool, side: Side) Step {
    const is_right = side == .right;
    const block = blockAround(focus.node);
    if (block == null or line_axes.LineAxes.of(block.?) != .across) return .{ .along = .{ .from = focus, .is_forward = is_right } };
    const block_turns = runsLeft(block.?);
    const data = dom.character_data.dataOf(focus.node) orelse return .{ .along = .{ .from = focus, .is_forward = is_right != block_turns } };
    const at = infra.wtf8.positionOfCodeUnit(data, focus.offset).byte;
    const along: Step = .{ .along = .{ .from = focus, .is_forward = is_right != turnsAt(data, at, block_turns) } };
    if (!hasTurned(data, at)) return along;
    return switch (onLine(.{ .text = focus.node }, focus.node.ctx.allocator, data, at, upstream, is_right, block_turns) orelse return along) {
        .along => |from| .{ .along = .{ .from = positionAt(focus.node, data, from.at), .is_forward = from.is_forward } },
        .to => |place| .{ .to = .{ .position = positionAt(focus.node, data, place.at), .upstream = place.upstream } },
    };
}

/// The same in a field, whose text is `data`, from the caret before its byte `at`.
pub fn stepInField(field: *const field_caret.Shown, at: usize, upstream: bool, side: Side) InText {
    const is_right = side == .right;
    if (line_axes.LineAxes.of(field.field) != .across) return .{ .along = .{ .at = at, .is_forward = is_right } };
    const data = field.text.asSlice();
    const turns = runsLeft(field.field);
    // (A password is shown in dots, which go the way of the field whatever they stand for.)
    if (field.is_password) return .{ .along = .{ .at = at, .is_forward = is_right != turns } };
    const along: InText = .{ .along = .{ .at = at, .is_forward = is_right != turnsAt(data, at, turns) } };
    return if (!hasTurned(data, at)) along else onLine(.{ .field = field }, field.field.ctx.allocator, data, at, upstream, is_right, turns) orelse along;
}

/// By a word in a field: the direction of its text there. And to an end of its line, or of what is selected: its own.
pub fn isForwardInField(field: *Instance, data: []const u8, at: usize, by: enum { word, line }, side: Side) bool {
    const is_right = side == .right;
    if (line_axes.LineAxes.of(field) != .across) return is_right;
    const turns = runsLeft(field);
    return is_right != if (by == .line) turns else turnsAt(data, at, turns);
}

/// By a word, and as far as that one is asked: the direction of the text at the focus.
pub fn isForwardAt(focus: Position, side: Side) bool {
    const is_right = side == .right;
    const block = blockAround(focus.node) orelse return is_right;
    if (line_axes.LineAxes.of(block) != .across) return is_right;
    const block_turns = runsLeft(block);
    const data = dom.character_data.dataOf(focus.node) orelse return is_right != block_turns;
    return is_right != turnsAt(data, infra.wtf8.positionOfCodeUnit(data, focus.offset).byte, block_turns);
}

/// To an end of the line, or of what is selected: the direction of the block around it.
pub fn isForwardIn(focus: Position, side: Side) bool {
    const block = blockAround(focus.node) orelse return side == .right;
    if (line_axes.LineAxes.of(block) != .across) return side == .right;
    return (side == .right) != runsLeft(block);
}

/// A letter as a reader counts them.
const Letter = struct {
    first: usize,
    last: usize,
    left: f64,
    right: f64,
    /// The middle of its height.
    middle: f64,
    turns: bool,

    /// Null for what is not shown.
    fn of(letters: Letters, first: usize, last: usize, allocator: std.mem.Allocator) ?Letter {
        const begin = letters.caretAt(first, false) orelse return null;
        const left, const right, const middle = switch (letters) {
            .text => |text| rect: {
                const rects = layout_reads.textRects(text, first, last, allocator) catch return null;
                defer allocator.free(rects);
                if (rects.len == 0 or rects[0].width <= 0) return null;
                break :rect .{ rects[0].x, rects[rects.len - 1].x + rects[rects.len - 1].width, rects[0].y + rects[0].height / 2 };
            },
            .field => rect: {
                const end = letters.caretAt(last, true) orelse return null;
                // (A line break is on the line that it ends, and what is behind it on the next.)
                if (end.y != begin.y or end.x == begin.x) return null;
                break :rect .{ @min(begin.x, end.x), @max(begin.x, end.x), begin.y + begin.height / 2 };
            },
        };
        return .{ .first = first, .last = last, .left = left, .right = right, .middle = middle, .turns = @abs(begin.x - right) < @abs(begin.x - left) };
    }
};

/// How far a caret may be from the edge of the letter beside it: less than a letter is wide.
const near = 0.75;

/// How much of the text on each side is looked at, in bytes: a line that does not wrap may be as long as the document.
const reach = 2048;

/// The step over the letter that is seen beside the caret. Null: no layout shows the text there.
fn onLine(whose: Letters, allocator: std.mem.Allocator, data: []const u8, at: usize, upstream: bool, is_right: bool, block_turns: bool) ?InText {
    const caret = whose.caretAt(at, upstream) orelse return null;
    // Where the letters begin, and the last one ends; `own` is the one behind the caret.
    var edges: std.ArrayList(usize) = .empty;
    defer edges.deinit(allocator);
    const begin, const end = windowAround(data, at);
    var own: usize = 0;
    {
        var edge = begin;
        var letters = intl.segmenter.GraphemeIterator.init(data[begin..end]);
        while (letters.next()) |bytes| : (edge += bytes.len) {
            if (edge <= at) own = edges.items.len;
            edges.append(allocator, edge) catch return null;
        }
        if (edge <= at) own = edges.items.len;
        edges.append(allocator, edge) catch return null;
    }
    const letters: Around = .{ .whose = whose, .edges = edges.items, .own = own, .allocator = allocator };
    var x = caret.x;
    if (upstream) if (letters.get(.before, 0)) |before| {
        x = if (before.turns) before.left else before.right;
    };
    // The letter that is seen there is one of the two beside the caret, or at the far end of a run that begins or ends here: the nearest first, as far as the
    // line goes in the text.
    var line = [2]usize{ at, at };
    var goes_on = [2]bool{ true, true };
    var far: usize = 0;
    while (goes_on[0] or goes_on[1]) : (far += 1) for ([_]Around.Way{ .behind, .before }, &goes_on, &line) |way, *goes, *edge| {
        if (!goes.*) continue;
        if (!letters.has(way, far)) {
            goes.* = false;
            continue;
        }
        const letter = letters.get(way, far) orelse continue;
        if (letter.middle < caret.y or letter.middle > caret.y + caret.height) {
            goes.* = false;
            continue;
        }
        edge.* = if (way == .behind) letter.last else letter.first;
        if (@abs((if (is_right) letter.left else letter.right) - x) >= near) continue;
        // Over a letter to the right is behind it, where it runs to the right.
        const is_behind = is_right != letter.turns;
        return .{ .to = .{ .at = if (is_behind) letter.last else letter.first, .upstream = is_behind } };
    };
    // The end of the line that is seen there: on from the end of it that the text has.
    const is_forward = is_right != block_turns;
    return .{ .along = .{ .at = if (is_forward) line[0] else line[1], .is_forward = is_forward } };
}

/// The letters on both sides of a caret, in the order of the text.
const Around = struct {
    whose: Letters,
    edges: []const usize,
    own: usize,
    allocator: std.mem.Allocator,

    const Way = enum { behind, before };

    fn has(self: *const Around, way: Way, far: usize) bool {
        return if (way == .behind) self.own + far + 1 < self.edges.len else far < self.own;
    }

    fn get(self: *const Around, way: Way, far: usize) ?Letter {
        if (!self.has(way, far)) return null;
        const first = if (way == .behind) self.own + far else self.own - far - 1;
        return .of(self.whose, self.edges[first], self.edges[first + 1], self.allocator);
    }
};

/// The bytes around `at` that are looked at, from the start of a character to the end of one.
fn windowAround(data: []const u8, at: usize) struct { usize, usize } {
    var begin = at -| reach;
    while (begin > 0 and data[begin] & 0xC0 == 0x80) begin -= 1;
    var end = @min(at + reach, data.len);
    while (end < data.len and data[end] & 0xC0 == 0x80) end += 1;
    return .{ begin, end };
}

fn positionAt(text: *Instance, data: []const u8, byte: usize) Position {
    return .{ .node = text, .offset = form_associated.utf16Length(data[0..byte]) };
}

/// Whether the text around `at` may be shown in another order than it is written in.
fn hasTurned(data: []const u8, at: usize) bool {
    const begin, const end = windowAround(data, at);
    var it = infra.wtf8.codePoints(data[begin..end]);
    while (it.next()) |cp| if (bidi.turns(cp)) return true;
    return false;
}

/// Whether the text at `at` runs from right to left: by the first letter behind it that has a direction, by the last one before it, or by its block.
fn turnsAt(data: []const u8, at: usize, block_turns: bool) bool {
    if (form_associated.firstStrongDirection(data[at..])) |direction| return direction == .rtl;
    var end = at;
    while (end > 0) {
        var start = end - 1;
        while (start > 0 and data[start] & 0xC0 == 0x80) start -= 1;
        if (form_associated.firstStrongDirection(data[start..end])) |direction| return direction == .rtl;
        end = start;
    }
    return block_turns;
}

fn runsLeft(element: *Instance) bool {
    const hold = (dom.style.computedStyle(element, null) catch null) orelse return false;
    defer hold.release();
    return hold.style.keyword(.direction) == .rtl;
}

/// The nearest element around `node`, or itself, that is no inline box.
fn blockAround(node: *Instance) ?*Instance {
    var base = dom.instance_bridge.getNodeBase(node);
    while (base) |at| : (base = at.parent_node) {
        if (at.node_type != dom.NodeBase.ELEMENT_NODE) continue;
        const element = at.registeredInstance() orelse continue;
        const hold = (dom.style.computedStyle(element, null) catch null) orelse return element;
        defer hold.release();
        const display = hold.style.display();
        if (display.box == .contents or display.outer == .inline_ and display.box == .normal) continue;
        return element;
    }
    return null;
}

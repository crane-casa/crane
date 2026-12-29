//! The lines that a page shows, for a caret that goes over them (GitHub #1151): ArrowUp, ArrowDown, Home, End,
//! PageUp and PageDown (#1137) in an editing host, and Selection.modify() by "line" and "lineboundary" in any text.
//! No specification says more than those two words; which line is under which the layout knows (platform 6.9
//! textPlace).
//!
//! As in Chrome 160 and Firefox 162 (wpt-results/lanes/str652/richtext-evidence/arrows3.txt):
//!
//! - The caret keeps the column that it came from over the lines that are shorter, until something else moves it.
//! - From the last line it goes to the end of the text, and from the first one to the start; by a page as soon as it
//!   comes to that line.
//! - The end of a line that wraps is behind the space there, which is before the first letter of the next line too:
//!   the caret is still on its line (`Caret.upstream`).
//! - It stays in the editing host that it is in, and goes over what in it cannot be edited; and from the text of a
//!   page over what can be (as in Chrome).
//!
//! In a table and in a row of boxes it goes to the line that is under it, in its own column, as in Firefox. (In
//! Chrome to the next one in the order of the document, from the last line of a cell to the first of the cell
//! beside it.)

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const dom = @import("dom");
const invariant = @import("invariant");
const platform = @import("platform");
const editing = @import("execcommand/common.zig");
const form_associated = @import("form_associated.zig");
const layout_reads = @import("layout_reads.zig");
const line_axes = @import("line_axes.zig");
const page_text = @import("page_text.zig");

const Instance = runtime.Instance;
const Point = platform.Point;
const Position = page_text.Position;
const TextAt = platform.TextAt;
const TextPlace = platform.TextPlace;

pub const Way = union(enum) {
    down,
    up,
    line_start,
    line_end,
    /// As many lines as there are in so many pixels, and one at least: up, where they are less than 0.
    page: f64,
};

pub const Caret = struct {
    position: Position,
    /// At the end of its line, which wraps there, and not at the start of the next one.
    upstream: bool = false,
    /// The column that it is in as it goes from line to line: a place in its page's viewport that is as far along its line as it, which is how far down
    /// it is in a vertical text. Its own where none is kept.
    column: ?Point = null,
    /// By a page: how far down its line is from the one that it came from, and in a vertical text how far to its side.
    page: f64 = 0,
};

/// Where a caret at `from` goes. Null: no layout shows a line there.
pub fn moved(from: Caret, way: Way) ?Caret {
    if (platform.capabilities.layout == .unsupported) return null;
    if (way == .page) return movedByPage(from, way.page);
    const document = (interfaces.Node.get_ownerDocument(from.position.node) catch null) orelse return null;
    const host = editing.editingHostOf(from.position.node) catch return null;
    const here = startingAt(from.position, from.upstream) orelse return null;
    if (way == .line_start or way == .line_end) return endOfLine(document, host, here, way);
    const column = from.column orelse Point{ .x = here.place.caret.x, .y = here.place.caret.y };
    var at = here;
    // (Every turn is a line farther, and few are over what the caret has no place in.)
    for (0..max_lines_over) |_| {
        const place = ask(at, way, host, column) orelse break;
        const node = dom.layout_source.nodeOf(document, place.node) orelse return null;
        if ((editing.editingHostOf(node) catch null) == host) return .{ .position = positionOf(node, place) orelse return null, .column = column };
        if (besideIsland(document, host, node, place, column)) |position| return .{ .position = position, .column = column };
        at = .{ .node = node, .offset = place.offset, .place = place };
    }
    // There is none more: to the end of the text, or to its start.
    var end = endOfLine(document, host, here, if (way == .down) .line_end else .line_start) orelse return null;
    end.column = column;
    return end;
}

const max_lines_over = 1000;

/// From line to line, as far as Blink's SelectionModifier::ModifyWithPageGranularity does.
fn movedByPage(from: Caret, by: f64) ?Caret {
    const start = startOfLine(&(startingAt(from.position, from.upstream) orelse return null).place);
    var at = from;
    for (0..max_lines_over) |_| {
        var next = moved(at, if (by < 0) .up else .down) orelse break;
        if (std.meta.eql(next.position, at.position)) break;
        next.page = startOfLine(&(startingAt(next.position, next.upstream) orelse break).place) - start;
        if (@abs(next.page) > @abs(by) and at.page != 0) break;
        at = next;
    }
    return at;
}

/// Where the line of `place` begins, on the way from one to the next.
fn startOfLine(place: *const TextPlace) f64 {
    return if (line_axes.crosses(&place.caret)) place.line.x else place.line.y;
}

/// The line that a caret is on.
pub const Line = struct {
    /// The text that it is in, or what it is beside.
    node: *Instance,
    caret: platform.Rect,
    line: platform.Rect,
};

pub fn lineOf(caret: Caret) ?Line {
    if (platform.capabilities.layout == .unsupported) return null;
    const start = startingAt(caret.position, caret.upstream) orelse return null;
    return .{ .node = start.node, .caret = start.place.caret, .line = start.place.line };
}

/// A place as the layout names it: in a Text node, or beside an image, a control or a line break.
const Start = struct {
    node: *Instance,
    offset: usize,
    upstream: bool = false,
    place: TextPlace,
};

fn endOfLine(document: *Instance, host: ?*Instance, from: Start, way: Way) ?Caret {
    const place = ask(from, way, host, .{}) orelse return null;
    const node = dom.layout_source.nodeOf(document, place.node) orelse return null;
    if ((editing.editingHostOf(node) catch null) == host) return .{ .position = positionOf(node, place) orelse return null, .upstream = place.upstream };
    // What stands there cannot be edited: before it, or behind it.
    const island = around(host, node) orelse return null;
    return .{ .position = beside(island, if (way == .line_start) 0 else 1) orelse return null };
}

fn ask(from: Start, way: Way, host: ?*Instance, column: Point) ?TextPlace {
    return layout_reads.textPlace(from.node, .{
        .kind = switch (way) {
            .down => .below,
            .up => .above,
            .line_start => .line_start,
            .line_end => .line_end,
            .page => invariant.fail(@src(), "a page goes from line to line"),
        },
        .offset = from.offset,
        .upstream = from.upstream,
        .point = column,
        .within = if (host) |element| dom.layout_source.nodeId(element) else .none,
    });
}

/// Where the caret at `position` is shown. Null: nowhere, nor is what stands beside it.
fn startingAt(position: Position, upstream: bool) ?Start {
    if (dom.character_data.dataOf(position.node)) |data| {
        const offset = infra.wtf8.positionOfCodeUnit(data, position.offset).byte;
        if (placeAt(position.node, offset, upstream)) |start| return start;
        // White space that is not shown: at what is before it, or behind it.
        const base = dom.instance_bridge.getNodeBase(position.node) orelse return null;
        const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
        return besideChild(parent, @intCast(base.index()));
    }
    return besideChild(position.node, position.offset);
}

/// Before the child of `parent` at `index`, or behind the one that comes before it.
fn besideChild(parent: *Instance, index: u32) ?Start {
    const base = dom.instance_bridge.getNodeBase(parent) orelse return null;
    var before: ?*dom.NodeBase = null;
    var at = base.firstChild();
    for (0..index) |_| {
        before = at orelse break;
        at = before.?.next_sibling;
    }
    // (What is not shown stands beside nothing.)
    while (at) |child| : (at = child.next_sibling) if (firstIn(child, .start)) |start| return start;
    while (before) |child| : (before = child.previousSibling()) if (firstIn(child, .end)) |start| return start;
    return null;
}

/// The first place in what `child` shows, or the last one.
fn firstIn(child: *dom.NodeBase, side: enum { start, end }) ?Start {
    const node = child.registeredInstance() orelse return null;
    if (dom.character_data.dataOf(node)) |data| return placeAt(node, if (side == .start) 0 else data.len, false);
    if (placeAt(node, @backingInt(side), false)) |start| return start;
    const far: f64 = if (side == .start) -1e9 else 1e9;
    const place = layout_reads.textPlace(node, .{ .kind = .point, .point = .{ .x = far, .y = far } }) orelse return null;
    const document = (interfaces.Node.get_ownerDocument(node) catch null) orelse return null;
    return .{ .node = dom.layout_source.nodeOf(document, place.node) orelse return null, .offset = place.offset, .place = place };
}

fn placeAt(node: *Instance, offset: usize, upstream: bool) ?Start {
    const place = layout_reads.textPlace(node, .{ .kind = .offset, .offset = offset, .upstream = upstream }) orelse return null;
    return .{ .node = node, .offset = offset, .upstream = upstream, .place = place };
}

/// `place`, which is in or beside `node`, as the DOM counts it.
fn positionOf(node: *Instance, place: TextPlace) ?Position {
    const data = dom.character_data.dataOf(node) orelse return beside(node, place.offset);
    return .{ .node = node, .offset = form_associated.utf16Length(data[0..@min(place.offset, data.len)]) };
}

/// Before `node`, or behind it.
fn beside(node: *Instance, offset: usize) ?Position {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
    return .{ .node = parent, .offset = @as(u32, @intCast(base.index())) + @as(u32, @intCast(offset)) };
}

/// The outermost node around `node` that is not of `host`, whose parent is.
fn around(host: ?*Instance, node: *Instance) ?*Instance {
    var at = node;
    while (dom.instance_bridge.getNodeBase(at)) |base| {
        const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
        if ((editing.editingHostOf(parent) catch null) == host) return at;
        at = parent;
    }
    return null;
}

/// `place` is in `node`, which is not of `host`. Where that stands in a line of the host's, the place beside it
/// that is nearer to `column`; null where it is a block, which has none.
fn besideIsland(document: *Instance, host: ?*Instance, node: *Instance, place: TextPlace, column: Point) ?Position {
    const island = around(host, node) orelse return null;
    {
        const hold = (dom.style.computedStyle(island, null) catch null) orelse return null;
        defer hold.release();
        const display = hold.style.display();
        if (display.box != .normal or display.outer != .inline_) return null;
    }
    const allocator = document.ctx.allocator;
    const rects = layout_reads.clientRects(island, allocator) catch return null;
    defer allocator.free(rects);
    if (rects.len == 0) return null;
    // The part of it that is on the line: all of it as it is where lines go across.
    const is_vertical = line_axes.crosses(&place.caret);
    const line = if (is_vertical) line_axes.swapped(place.line) else place.line;
    const y = line.y + line.height / 2;
    var part = rects[0];
    for (rects) |found| {
        const rect = if (is_vertical) line_axes.swapped(found) else found;
        if (y >= rect.y and y < rect.y + rect.height) part = found;
    }
    if (is_vertical) part = line_axes.swapped(part);
    const is_before = (if (is_vertical) column.y else column.x) <= part.x + part.width / 2;
    // At the letter that is there, as a press would have it.
    const parent = (dom.instance_bridge.getNodeBase(island).?.parent_node orelse return null).registeredInstance() orelse return null;
    const x = if (is_before) part.x - 0.5 else part.x + part.width + 0.5;
    const beyond: Point = if (is_vertical) .{ .x = y, .y = x } else .{ .x = x, .y = y };
    if (layout_reads.textPlace(parent, .{ .kind = .point, .point = beyond })) |found| {
        const other = dom.layout_source.nodeOf(document, found.node) orelse return null;
        if ((editing.editingHostOf(other) catch null) == host) return positionOf(other, found);
    }
    return beside(island, if (is_before) 0 else 1);
}

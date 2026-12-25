//! CSSOM View 9: the rectangles of a range (GitHub #1145). "In content order", the border boxes "for each
//! element selected by the range, whose parent is not selected by the range", and "for each Text node selected
//! or partially selected by the range (including when the boundary-points are identical)" a rectangle "for the
//! part that is selected, not the whole line box". What each of them is the layout says (platform 6.9
//! clientRects, textRects).
//!
//! As in Chrome 160 and Firefox 162 (wpt-results/lanes/str652/richtext-evidence/rangerects.txt, rangerects2.txt)
//! the texts in a selected element are listed beside its boxes, the elements in one that has no box of its own
//! (`display: contents`) are listed as if they were selected themselves, a range that is collapsed in a text has
//! one rectangle of no width, and one that is collapsed between two nodes has none.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const dom = @import("dom");
const platform = @import("platform");
const layout_reads = @import("layout_reads.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;

/// Those of the range from (`start`, `start_offset`) to (`end`, `end_offset`), owned by the caller.
pub fn of(start: *Instance, start_offset: u32, end: *Instance, end_offset: u32, allocator: std.mem.Allocator) ![]platform.Rect {
    var out: std.ArrayList(platform.Rect) = .empty;
    errdefer out.deinit(allocator);
    const first = dom.instance_bridge.getNodeBase(start) orelse return out.toOwnedSlice(allocator);
    const last = dom.instance_bridge.getNodeBase(end) orelse return out.toOwnedSlice(allocator);
    // The first node that is behind the start of the range, or has it in its text, and the first one behind the end.
    var current = if (textOf(first) != null) first else childAt(first, start_offset) orelse afterSubtree(first);
    const stop = if (textOf(last) != null) afterSubtree(last) else childAt(last, end_offset) orelse afterSubtree(last);
    const is_collapsed = first == last and start_offset == end_offset;
    // Behind the selected element that the walk is in.
    var inside: ?*NodeBase = null;
    var is_inside = false;
    while (current) |node| : (current = node.firstChild() orelse afterSubtree(node)) {
        if (node == stop) break;
        if (is_inside and node == inside) is_inside = false;
        const instance = node.registeredInstance() orelse continue;
        if (textOf(node)) |data| {
            if (node.node_type != NodeBase.TEXT_NODE and node.node_type != NodeBase.CDATA_SECTION_NODE) continue;
            const from = if (node == first) letterAround(data, start_offset)[0] else 0;
            const to = if (node != last) data.len else if (is_collapsed) from else letterAround(data, end_offset)[1];
            try append(&out, try layout_reads.textRects(instance, from, to, allocator), allocator);
        } else if (node.node_type == NodeBase.ELEMENT_NODE and !is_inside and !isAround(node, last)) {
            const boxes = try layout_reads.clientRects(instance, allocator);
            is_inside = boxes.len != 0;
            inside = afterSubtree(node);
            try append(&out, boxes, allocator);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn append(out: *std.ArrayList(platform.Rect), rects: []const platform.Rect, allocator: std.mem.Allocator) !void {
    defer allocator.free(rects);
    try out.appendSlice(allocator, rects);
}

/// The letter of `data` that the code unit offset `offset` is in the middle of, from where to where in bytes;
/// twice the place itself where it is between two. "If the range covers a partial typographic character unit
/// (e.g. half a surrogate pair or part of a grapheme cluster), the full typographic character unit must be
/// included." (Chrome does so. Firefox 162 leaves out the letter whose half the range ends behind.)
fn letterAround(data: []const u8, offset: u32) [2]usize {
    const place = infra.wtf8.positionOfCodeUnit(data, offset);
    if (!place.mid_pair and surelyBegins(data, place.byte)) return .{ place.byte, place.byte };
    var first = place.byte;
    while (first > 0 and !surelyBegins(data, first)) first -= 1;
    var letters = @import("intl").segmenter.GraphemeIterator.init(data[first..]);
    while (letters.next()) |letter| {
        const end = first + letters.pos;
        if (end <= place.byte) continue;
        const begin = end - letter.len;
        return .{ begin, if (begin == place.byte and !place.mid_pair) begin else end };
    }
    return .{ data.len, data.len };
}

/// Whether a letter begins at `at` whatever stands before it: at one of ASCII, and at an ideograph (U+4000 to
/// U+9FFF).
fn surelyBegins(data: []const u8, at: usize) bool {
    if (at == 0 or at >= data.len) return true;
    return switch (data[at]) {
        '\n' => data[at - 1] != '\r',
        0...'\n' - 1, '\n' + 1...0x7f, 0xe4...0xe9 => true,
        else => false,
    };
}

test "a letter is whole: two code units, or one with marks on it" {
    const text = "ae\u{301}\u{1f320}\r\n\u{4e00}\u{1f1e9}\u{1f1ea}\u{1f1eb}\u{1f1f7}.";
    // How many code units and bytes each of its letters has.
    const letters = [_][2]usize{ .{ 1, 1 }, .{ 2, 3 }, .{ 2, 4 }, .{ 2, 2 }, .{ 1, 3 }, .{ 4, 8 }, .{ 4, 8 }, .{ 1, 1 } };
    var unit: u32 = 0;
    var byte: usize = 0;
    for (letters) |letter| {
        errdefer std.debug.print("at {d}\n", .{unit});
        try std.testing.expectEqual([2]usize{ byte, byte }, letterAround(text, unit));
        for (1..letter[0]) |inside| try std.testing.expectEqual([2]usize{ byte, byte + letter[1] }, letterAround(text, unit + @as(u32, @intCast(inside))));
        unit += @intCast(letter[0]);
        byte += letter[1];
    }
    try std.testing.expectEqual(text.len, byte);
    for ([_]u32{ unit, unit + 1 }) |after| try std.testing.expectEqual([2]usize{ byte, byte }, letterAround(text, after));
}

fn textOf(node: *NodeBase) ?[]const u8 {
    return dom.character_data.dataOf(node.registeredInstance() orelse return null);
}

fn childAt(node: *NodeBase, offset: u32) ?*NodeBase {
    var child = node.firstChild();
    for (0..offset) |_| child = (child orelse return null).next_sibling;
    return child;
}

/// The node after `node` and all that is in it, in tree order.
fn afterSubtree(node: *NodeBase) ?*NodeBase {
    var at = node;
    while (true) {
        if (at.next_sibling) |sibling| return sibling;
        at = at.parent_node orelse return null;
    }
}

/// Whether `element` has the end of the range, which is in `last`, in it: then it is not selected.
fn isAround(element: *NodeBase, last: *NodeBase) bool {
    var at: ?*NodeBase = last;
    while (at) |node| : (at = node.parent_node) if (node == element) return true;
    return false;
}

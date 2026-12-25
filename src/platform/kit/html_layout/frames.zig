//! The frames of a frameset (HTML 15.6; GitHub #1358): a set is as large as the window, or as the rectangle that the set around it gives it, and its frames
//! and the sets in it have the rectangles that its `rows` and `cols` make of that, row by row. Its style has a say in where it is and none in how large
//! (html.css).
//!
//! Between two rectangles there is a border, and the specification does not say how wide that is: 6 px, or as many as `border` says, and none where
//! `frameborder` says so, in Chrome and Firefox. A user can move it with a pointer there; here nobody can (APPROXIMATION).
//!
//! The rectangles are whole px (Chrome and Safari; the specification has both, and Firefox parts of one): then a frame's window is as large as its element.
//! Blink has this in LayoutFrameSet, or FrameSetLayoutAlgorithm, WebKit in RenderFrameSet, Gecko in nsHTMLFramesetFrame. (Read for what they do where the
//! text is silent; no code taken.)

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const LayoutNode = platform.LayoutNode;

/// An entry of `rows` or `cols` (HTML 2.3.4.7).
pub const Dimension = struct {
    value: f64,
    unit: enum { percentage, relative, absolute },
};

/// The most that `border` is taken for (Firefox): with more of it no frame would be seen.
const widest_border = 100;

/// HTML 2.3.4.7, "the rules for parsing a list of dimensions".
///
/// DEPARTURE: a part of a px, or of a share, counts for nothing (Chrome and Firefox; docs/deviations.md).
pub fn parse(allocator: Allocator, raw: []const u8, out: *std.ArrayList(Dimension)) Allocator.Error!void {
    // Step 2.
    const input = if (std.mem.endsWith(u8, raw, ",")) raw[0 .. raw.len - 1] else raw;
    if (input.len == 0) return;
    // Steps 3-5.
    var tokens = std.mem.splitScalar(u8, input, ',');
    while (tokens.next()) |spaced| {
        const token = std.mem.trim(u8, spaced, &std.ascii.whitespace);
        // 5.5.
        if (token.len == 0) {
            try out.append(allocator, .{ .value = 0, .unit = .relative });
            continue;
        }
        // 5.6 and 5.7.
        var at: usize = 0;
        var value: f64 = 0;
        while (at < token.len and std.ascii.isDigit(token[at])) : (at += 1) value = value * 10 + @as(f64, @floatFromInt(token[at] - '0'));
        const uncut = value;
        if (at < token.len and token[at] == '.') {
            at += 1;
            var part: f64 = 0.1;
            while (at < token.len and (std.ascii.isDigit(token[at]) or std.ascii.isWhitespace(token[at]))) : (at += 1) {
                if (!std.ascii.isDigit(token[at])) continue;
                value += part * @as(f64, @floatFromInt(token[at] - '0'));
                part /= 10;
            }
        }
        // 5.8 to 5.10.
        while (at < token.len and std.ascii.isWhitespace(token[at])) at += 1;
        const mark = if (at < token.len) token[at] else 0;
        const entry: Dimension = switch (mark) {
            '%' => .{ .value = value, .unit = .percentage },
            '*' => .{ .value = uncut, .unit = .relative },
            else => .{ .value = uncut, .unit = .absolute },
        };
        try out.append(allocator, .{ .value = @min(entry.value, platform.max_layout_length), .unit = entry.unit });
    }
}

/// HTML 15.6, "convert a list of dimensions to a list of pixel values", in whole px: `room` among the entries of `list`, into `out`, which is as long.
///
/// Where no entry takes a share, and those that there are leave some of the room, that goes to them too (Chrome, Firefox and Safari; the text leaves the
/// frames smaller than their set).
pub fn share(list: []const Dimension, room: f64, out: []f64) void {
    @memset(out, 0);
    if (list.len == 0) return;
    var left = @max(0, room);
    const Unit = @FieldType(Dimension, "unit");
    // Steps 3 to 5: first the absolute ones, then the percentages, each as long as it says where there is room for all of its kind, and in proportion where
    // there is not.
    for ([_]Unit{ .absolute, .percentage }) |unit| {
        var total: f64 = 0;
        for (list, out) |entry, *size| if (entry.unit == unit) {
            size.* = @floor(if (unit == .percentage) entry.value * @max(0, room) / 100 else entry.value);
            total += size.*;
        };
        const all = left;
        for (list, out) |entry, *size| if (entry.unit == unit) {
            if (total > all) size.* = @floor(size.* * all / total);
            left -= size.*;
        };
    }
    // Step 6: what is left is the shares', the last of which has the remainder. ("For any of the entries ... that have the number zero and the unit
    // relative, change the entry's number to one", 15.6 step 2.)
    var shares: f64 = 0;
    var last: ?usize = null;
    for (list, 0..) |entry, i| if (entry.unit == .relative) {
        shares += @max(1, entry.value);
        last = i;
    };
    if (last) |at| {
        const all = left;
        for (list, out) |entry, *size| if (entry.unit == .relative) {
            size.* = @floor(all * @max(1, entry.value) / shares);
            left -= size.*;
        };
        out[at] += left;
        return;
    }
    if (left <= 0) return;
    // Nobody takes it: in proportion to the percentages, or where they have no length to the absolute ones; and the remainder of that in equal parts, "first
    // to each entry whose unit is percentage, then to each entry whose unit is absolute, and finally, failing all else, to the last entry".
    var some: Unit = .absolute;
    for (list, out) |entry, size| if (entry.unit == .percentage and size > 0) {
        some = .percentage;
    };
    var total: f64 = 0;
    for (list, out) |entry, size| if (entry.unit == some) {
        total += size;
    };
    if (total > 0) {
        const all = left;
        for (list, out) |entry, *size| if (entry.unit == some) {
            const more = @floor(all * size.* / total);
            size.* += more;
            left -= more;
        };
    }
    var count: f64 = 0;
    for (list) |entry| if (entry.unit == .percentage) {
        count += 1;
    };
    some = if (count > 0) .percentage else .absolute;
    if (count == 0) count = @floatFromInt(list.len);
    const each = @floor(left / count);
    for (list, out) |entry, *size| if (entry.unit == some) {
        size.* += each;
        left -= each;
    };
    out[out.len - 1] += left;
}

/// Where a set that is in no other is, however its style says it: it fills the window.
pub noinline fn fillWindow(ctx: *block.Context, index: Index) Allocator.Error!void {
    const tree = ctx.tree;
    if (isInSet(tree, index)) return;
    (try tree.keepItem(ctx.allocator, index)).offered = .{ .width = ctx.viewport.width, .height = ctx.viewport.height, .definite = true };
}

/// Whether box `index` is a frame of a set, or a set in one.
fn isInSet(tree: *const box_tree.Tree, index: Index) bool {
    const parent = tree.get(index).parent;
    return parent != box_tree.none and tree.get(parent).html_role == .frameset;
}

/// The frames and the sets in set `index`, whose content box is `width` by `height` (15.6 steps 1 to 7).
pub noinline fn layout(ctx: *block.Context, index: Index, width: f64, height: f64) Allocator.Error!void {
    const tree = ctx.tree;
    const scratch = ctx.reader.scratch;
    const node = tree.get(index).node;
    const border = try borderOf(ctx, index);
    var axes: [2]struct { list: std.ArrayList(Dimension) = .empty, sizes: []f64 = &.{} } = .{ .{}, .{} };
    for (&axes, [_][]const u8{ "cols", "rows" }, [_]f64{ width, height }) |*axis, name, room| {
        if (try ctx.reader.attribute(node, name)) |value| try parse(scratch, value, &axis.list);
        // Step 3.
        if (axis.list.items.len == 0) try axis.list.append(scratch, .{ .value = 1, .unit = .relative });
        axis.sizes = try scratch.alloc(f64, axis.list.items.len);
        share(axis.list.items, room - border * @as(f64, @floatFromInt(axis.sizes.len - 1)), axis.sizes);
    }
    const cols = axes[0].sizes;
    const rows = axes[1].sizes;
    var column: usize = 0;
    var row: usize = 0;
    var x: f64 = 0;
    var y: f64 = 0;
    var it = tree.children(index);
    while (it.next()) |child| {
        // One that is more than there are rectangles has none.
        const has_place = row < rows.len;
        const size: [2]f64 = if (has_place) .{ cols[column], rows[row] } else .{ 0, 0 };
        (try tree.keepItem(ctx.allocator, child)).offered = .{ .width = size[0], .height = size[1], .definite = true };
        _ = try block.layoutBlockLevel(ctx, child, .{ .width = size[0], .height = size[1] }, .normal);
        const box = tree.get(child);
        box.x = if (has_place) x else 0;
        box.y = if (has_place) y else 0;
        box.margin = @splat(0);
        if (!has_place) continue;
        x += size[0] + border;
        column += 1;
        if (column < cols.len) continue;
        column = 0;
        x = 0;
        y += size[1] + border;
        row += 1;
    }
}

/// How wide the border between two rectangles of set `index` is: what it says itself, or the set that it is in.
fn borderOf(ctx: *block.Context, index: Index) Allocator.Error!f64 {
    const tree = ctx.tree;
    var at = index;
    // Whether the sets between `index` and `at` say that there is one: the nearest that says anything counts.
    var has: ?bool = null;
    while (true) {
        const node = tree.get(at).node;
        if (has == null) if (try ctx.reader.attribute(node, "frameborder")) |value| {
            has = hasBorder(value);
        };
        if (has == false) return 0;
        if (try ctx.reader.attribute(node, "border")) |value| return @min(widest_border, whole(value));
        if (!isInSet(tree, at)) return 6;
        at = tree.get(at).parent;
        // What the set around says of itself, it says of what is in it: `frameborder="1"` in one with none is of no use (Chrome and Firefox).
        if (has == true) if (try ctx.reader.attribute(tree.get(at).node, "frameborder")) |value| if (hasBorder(value) == false) return 0;
    }
}

/// What `frameborder` says (15.6, "has a border"); null for what Chrome and Firefox take for nothing said, which by the text is a no.
fn hasBorder(value: []const u8) ?bool {
    for ([_][]const u8{ "0", "no" }) |no| if (std.ascii.eqlIgnoreCase(value, no)) return false;
    for ([_][]const u8{ "1", "yes" }) |yes| if (std.ascii.eqlIgnoreCase(value, yes)) return true;
    return null;
}

/// HTML 2.3.4.1, the rules for parsing integers, as far as `border` needs them: 0 for what is none, and for one below that.
fn whole(value: []const u8) f64 {
    const from = std.mem.trimStart(u8, value, &std.ascii.whitespace);
    const digits = if (std.mem.startsWith(u8, from, "+")) from[1..] else from;
    var out: f64 = 0;
    for (digits) |c| {
        if (!std.ascii.isDigit(c)) break;
        out = @min(out * 10 + @as(f64, @floatFromInt(c - '0')), platform.max_layout_length);
    }
    return out;
}

const testing = std.testing;

fn expectSizes(raw: []const u8, room: f64, expected: []const f64) !void {
    var list: std.ArrayList(Dimension) = .empty;
    defer list.deinit(testing.allocator);
    try parse(testing.allocator, raw, &list);
    const out = try testing.allocator.alloc(f64, list.items.len);
    defer testing.allocator.free(out);
    share(list.items, room, out);
    errdefer std.debug.print("{s} in {d}\n", .{ raw, room });
    try testing.expectEqualSlices(f64, expected, out);
}

test "a list of dimensions is read as HTML 2.3.4.7 has it" {
    var list: std.ArrayList(Dimension) = .empty;
    defer list.deinit(testing.allocator);
    try parse(testing.allocator, " 100 , 20.5 %,*, 3* ,, junk,-5,1.75,2.9*,", &list);
    try testing.expectEqualSlices(Dimension, &.{
        .{ .value = 100, .unit = .absolute },
        .{ .value = 20.5, .unit = .percentage },
        .{ .value = 0, .unit = .relative },
        .{ .value = 3, .unit = .relative },
        .{ .value = 0, .unit = .relative },
        .{ .value = 0, .unit = .absolute },
        .{ .value = 0, .unit = .absolute },
        .{ .value = 1, .unit = .absolute },
        .{ .value = 2, .unit = .relative },
    }, list.items);
    list.clearRetainingCapacity();
    for ([_][]const u8{ "", "," }) |nothing| try parse(testing.allocator, nothing, &list);
    try testing.expectEqual(0, list.items.len);
    try parse(testing.allocator, " ", &list);
    try testing.expectEqualSlices(Dimension, &.{.{ .value = 0, .unit = .relative }}, list.items);
}

test "the room is the absolute entries' first, then the percentages', then the shares', and nobody leaves any of it" {
    try expectSizes("100,*", 394, &.{ 100, 294 });
    try expectSizes("100,100,100,*", 310, &.{ 100, 100, 100, 10 });
    try expectSizes("1*,2*", 394, &.{ 131, 263 });
    try expectSizes("*,*,*", 388, &.{ 129, 129, 130 });
    try expectSizes("50,10%,*,2*", 382, &.{ 50, 38, 98, 196 });
    try expectSizes("300,100,*", 388, &.{ 291, 97, 0 });
    try expectSizes("300,80%,*", 388, &.{ 300, 88, 0 });
    try expectSizes("80%,80%", 394, &.{ 197, 197 });
    try expectSizes("100,50", 394, &.{ 262, 132 });
    try expectSizes("20%,30%", 394, &.{ 156, 238 });
    try expectSizes("100,20%", 394, &.{ 100, 294 });
    try expectSizes("0,0", 394, &.{ 197, 197 });
    try expectSizes("0%,0", 394, &.{ 394, 0 });
    try expectSizes("junk,100", 394, &.{ 0, 394 });
    try expectSizes("0,0,0", 10, &.{ 3, 3, 4 });
    try expectSizes("100,*", 0, &.{ 0, 0 });
    try expectSizes("100,*", -6, &.{ 0, 0 });
    // A window that is a part of a px wide has that in its last frame.
    try expectSizes("100,*", 394.5, &.{ 100, 294.5 });
    try expectSizes("50%,50%", 100.5, &.{ 50, 50.5 });
}

test "a border is as wide as its set or one around it says, in whole px" {
    for ([_]struct { []const u8, f64 }{ .{ "8", 8 }, .{ " +5px", 5 }, .{ "2.7", 2 }, .{ "junk", 0 }, .{ "", 0 }, .{ "-5", 0 } }) |row| try testing.expectEqual(row[1], whole(row[0]));
    try testing.expectEqual(false, hasBorder("NO"));
    try testing.expectEqual(true, hasBorder("Yes"));
    try testing.expectEqual(null, hasBorder("junk"));
}

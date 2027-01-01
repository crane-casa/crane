//! The incremental layout's check (GitHub #547; [ruling geo6-1] condition
//! 2): a box tree updated in place against a whole-document layout of the
//! same input, box by box - the boxes generated, their styles, their
//! absolute geometry, their fragments and their overflow, and what the tree
//! keeps beside them (each node's box, its live boxes and styles, so a box
//! or a style an update forgot to free shows as well as a stale one).
//! Debug builds run it after every incremental layout (root.zig `check`);
//! its bugs are stale geometry, which is worse than slow geometry.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const style_mod = @import("style.zig");
const fragments = @import("fragments.zig");

const Tree = box_tree.Tree;
const Index = box_tree.Index;

/// What two layouts may differ by: arithmetic in another order.
const tolerance = 1e-6;

/// Where `differs` found its difference: the boxes of each tree.
pub const At = struct { incremental: Index = box_tree.none, whole: Index = box_tree.none };

/// The first difference between `incremental` and `whole`, described in
/// `buffer`; null when they are the same layout.
pub fn differs(incremental: *Tree, whole: *Tree, buffer: []u8) ?[]const u8 {
    var at: At = .{};
    return differsAt(incremental, whole, buffer, &at);
}

/// `differs`, and where (`at`).
pub fn differsAt(incremental: *Tree, whole: *Tree, buffer: []u8, at: *At) ?[]const u8 {
    var check: Check = .{ .a = incremental, .b = whole, .buffer = buffer, .at = at };
    if (incremental.root == box_tree.none or whole.root == box_tree.none) {
        if (incremental.root != whole.root) return check.say("one tree has a root box, the other none ({d} vs {d})", .{ incremental.root, whole.root });
        return null;
    }
    if (check.box(incremental.root, whole.root)) |difference| return difference;
    if (incremental.liveCount() != whole.liveCount()) return check.say("{d} live boxes, the whole layout {d} (a box left unlinked or unfreed)", .{ incremental.liveCount(), whole.liveCount() });
    if (incremental.by_node.count() != whole.by_node.count()) return check.say("{d} nodes with a box, the whole layout {d}", .{ incremental.by_node.count(), whole.by_node.count() });
    if (incremental.styles.count() != whole.styles.count()) return check.say("{d} distinct styles kept, the whole layout {d} (a style reference not released)", .{ incremental.styles.count(), whole.styles.count() });
    if (incremental.offsets.count() != whole.offsets.count()) return check.say("{d} boxes moved by relative positioning, the whole layout {d}", .{ incremental.offsets.count(), whole.offsets.count() });
    if (incremental.line_tops.count() != whole.line_tops.count()) return check.say("{d} blocks whose lines were put in order, the whole layout {d}", .{ incremental.line_tops.count(), whole.line_tops.count() });
    if (incremental.columns.count() != whole.columns.count()) return check.say("{d} multi-column containers, the whole layout {d}", .{ incremental.columns.count(), whole.columns.count() });
    if (incremental.suppressed.count() != whole.suppressed.count()) return check.say("{d} boxes that a line-clamp container cuts off, the whole layout {d}", .{ incremental.suppressed.count(), whole.suppressed.count() });
    if (incremental.markers.count() != whole.markers.count()) return check.say("{d} list items with a picture beside them, the whole layout {d}", .{ incremental.markers.count(), whole.markers.count() });
    if (incremental.positioned.count() != whole.positioned.count()) return check.say("{d} positioned boxes, the whole layout {d}", .{ incremental.positioned.count(), whole.positioned.count() });
    return null;
}

const Check = struct {
    a: *Tree,
    b: *Tree,
    buffer: []u8,
    at: *At,

    fn say(self: *Check, comptime format: []const u8, args: anytype) []const u8 {
        return std.fmt.bufPrint(self.buffer, format, args) catch self.buffer;
    }

    fn near(x: f64, y: f64) bool {
        if (std.math.isNan(x) or std.math.isNan(y)) return std.math.isNan(x) and std.math.isNan(y);
        return @abs(x - y) <= tolerance;
    }

    fn sameRect(a: platform.Rect, b: platform.Rect) bool {
        return near(a.x, b.x) and near(a.y, b.y) and near(a.width, b.width) and near(a.height, b.height);
    }

    fn box(self: *Check, ia: Index, ib: Index) ?[]const u8 {
        self.at.* = .{ .incremental = ia, .whole = ib };
        const a = self.a.get(ia);
        const b = self.b.get(ib);
        const node = b.node.id;
        if (a.node.id != b.node.id or a.node_kind != b.node_kind)
            return self.say("box of node {d} where the whole layout has node {d}", .{ a.node.id, b.node.id });
        if (a.kind != b.kind or a.replaced != b.replaced or a.out_of_flow != b.out_of_flow or a.html_role != b.html_role)
            return self.say("node {d}: kind {s}/{s}/{s}/{s}, the whole layout {s}/{s}/{s}/{s}", .{ node, @tagName(a.kind), @tagName(a.replaced), @tagName(a.out_of_flow), @tagName(a.html_role), @tagName(b.kind), @tagName(b.replaced), @tagName(b.out_of_flow), @tagName(b.html_role) });
        // (What the anchors of a box have made of its style is a number that was added up elsewhere, and shows in its size and its place.)
        const is_anchored = self.b.anchors.anchored.contains(ib);
        const style = if (is_anchored) self.a.nodeStyle(ia) else a.style;
        const whole_style = if (is_anchored) self.b.nodeStyle(ib) else b.style;
        if (!style_mod.sameStyle(style, whole_style)) return self.say("node {d}: a stale style ({s}) of a {t} in node {d}", .{ node, style_mod.firstDifference(style, whole_style), a.kind, if (a.parent == box_tree.none) 0 else self.a.get(a.parent).node.id });
        // (The box around what a details element shows says whose style it has, and is the element's: nobody asks for it.)
        if (a.node.id != 0 and a.node_kind != .details_content) {
            // (A Text with a ::first-letter in it has several, and is named with the first of them.)
            if (self.a.of(a.node) != ia and self.a.text_cuts.count() == 0) return self.say("node {d}: its box is not the one the node maps to", .{node});
        }
        const at_a = self.a.onPage(ia);
        const at_b = self.b.onPage(ib);
        if (!sameRect(at_a, at_b))
            return self.say("node {d} ({s}): box {d},{d} {d}x{d}, the whole layout {d},{d} {d}x{d}", .{ node, @tagName(a.kind), at_a.x, at_a.y, at_a.width, at_a.height, at_b.x, at_b.y, at_b.width, at_b.height });
        for (0..4) |side| {
            if (!near(a.margin[side], b.margin[side]) or !near(a.padding[side], b.padding[side]))
                return self.say("node {d}: margin or padding side {d}: {d}/{d}, the whole layout {d}/{d}", .{ node, side, a.margin[side], a.padding[side], b.margin[side], b.padding[side] });
        }
        // (Nobody asks for that of a turned box: the lines around it do not run as those in it.)
        if (a.html_role != .turned and !near(a.baseline, b.baseline)) return self.say("node {d}: baseline {d}, the whole layout {d}", .{ node, a.baseline, b.baseline });
        if (!near(self.a.contentShift(ia), self.b.contentShift(ib))) return self.say("node {d}: contents {d} down, the whole layout {d}", .{ node, self.a.contentShift(ia), self.b.contentShift(ib) });
        // What a box's layout gave its parent - kept for the next layout of
        // the parent (box_tree.Cache): stale, it moves the parent later.
        if (a.flags.laid_out and b.flags.laid_out) {
            // Measured, and not laid out after that (block.Midway.finish).
            if (std.math.isNan(a.cache.width) or std.math.isNan(b.cache.width))
                return self.say("node {d} ({s}): not finished ({}), the whole layout ({})", .{ node, @tagName(a.kind), std.math.isNan(a.cache.width), std.math.isNan(b.cache.width) });
            const ra = a.result();
            const rb = b.result();
            if (!near(ra.top.positive, rb.top.positive) or !near(ra.top.negative, rb.top.negative) or !near(ra.bottom.positive, rb.bottom.positive) or !near(ra.bottom.negative, rb.bottom.negative) or ra.collapses_through != rb.collapses_through)
                return self.say("node {d} ({s}): kept margins {d}/{d} {d}/{d} through={}, the whole layout {d}/{d} {d}/{d} through={}", .{ node, @tagName(a.kind), ra.top.positive, ra.top.negative, ra.bottom.positive, ra.bottom.negative, ra.collapses_through, rb.top.positive, rb.top.negative, rb.bottom.positive, rb.bottom.negative, rb.collapses_through });
        }
        const frags_a = self.a.fragmentsOf(a);
        const frags_b = self.b.fragmentsOf(b);
        if (frags_a.len != frags_b.len) return self.say("node {d}: {d} fragments, the whole layout {d}", .{ node, frags_a.len, frags_b.len });
        if (frags_a.len > 0) {
            const from_a = self.a.flowOrigin(ia);
            const from_b = self.b.flowOrigin(ib);
            for (frags_a, frags_b, 0..) |own_a, own_b, i| {
                const ra = from_a.rect(own_a);
                const rb = from_b.rect(own_b);
                if (!sameRect(ra, rb))
                    return self.say("node {d}: fragment {d} at {d},{d} {d}x{d}, the whole layout {d},{d} {d}x{d}", .{ node, i, ra.x, ra.y, ra.width, ra.height, rb.x, rb.y, rb.width, rb.height });
            }
        }
        const runs_a = self.a.runsOf(ia);
        const runs_b = self.b.runsOf(ib);
        if ((runs_a == null) != (runs_b == null)) return self.say("node {d}: put in order={}, the whole layout {}", .{ node, runs_a != null, runs_b != null });
        if (runs_a) |own| for (own, runs_b.?, 0..) |x, y, i| {
            if (!std.meta.eql(x, y)) return self.say("node {d}: fragment {d} has {d} to {d} at level {d}, the whole layout {d} to {d} at level {d}", .{ node, i, x.first, x.last, x.level, y.first, y.last, y.level });
        };
        const tops_a: []const f64 = self.a.line_tops.get(ia) orelse &.{};
        const tops_b: []const f64 = self.b.line_tops.get(ib) orelse &.{};
        if (tops_a.len != tops_b.len) return self.say("node {d}: {d} lines in order, the whole layout {d}", .{ node, tops_a.len, tops_b.len });
        for (tops_a, tops_b, 0..) |x, y, i| if (!near(x, y)) return self.say("node {d}: line {d} at {d}, the whole layout {d}", .{ node, i, x, y });
        const of_a = self.a.formulaOf(ia);
        const of_b = self.b.formulaOf(ib);
        if ((of_a == null) != (of_b == null)) return self.say("node {d}: an element of a formula={}, the whole layout {}", .{ node, of_a != null, of_b != null });
        if (of_a) |own| {
            const other = of_b.?;
            if (!std.meta.eql(own.facts, other.facts)) return self.say("node {d}: what it says as a {t} of a formula is old, the whole layout has a {t}", .{ node, own.facts.kind, other.facts.kind });
            if (!near(own.ink[0], other.ink[0]) or !near(own.ink[1], other.ink[1]) or !near(own.italic, other.italic))
                return self.say("node {d}: its letters go {d} up, {d} down and {d} over, the whole layout {d}, {d}, {d}", .{ node, own.ink[0], own.ink[1], own.italic, other.ink[0], other.ink[1], other.italic });
        }
        if (self.columns(ia, ib)) |difference| return difference;
        if (self.pieces(ia, ib)) |difference| return difference;
        if (self.a.shownFragments(ia).len != self.b.shownFragments(ib).len or self.a.isSuppressed(ia) != self.b.isSuppressed(ib))
            return self.say("node {d}: {d} fragments shown, cut off={}, the whole layout {d}, {}", .{ node, self.a.shownFragments(ia).len, self.a.isSuppressed(ia), self.b.shownFragments(ib).len, self.b.isSuppressed(ib) });
        const wa, const ha = fragments.overflow(self.a, ia);
        const wb, const hb = fragments.overflow(self.b, ib);
        if (!near(wa, wb) or !near(ha, hb)) return self.say("node {d}: overflow {d}x{d}, the whole layout {d}x{d}", .{ node, wa, ha, wb, hb });
        var ca = a.first_child;
        var cb = b.first_child;
        while (ca != box_tree.none and cb != box_tree.none) {
            if (self.box(ca, cb)) |difference| return difference;
            ca = self.a.get(ca).next_sibling;
            cb = self.b.get(cb).next_sibling;
        }
        if (ca != box_tree.none or cb != box_tree.none) {
            self.at.* = .{ .incremental = ia, .whole = ib };
            return self.say("node {d}: a different number of child boxes", .{node});
        }
        return null;
    }

    /// Where the columns of a multi-column container end: what is in them is compared as it was
    /// laid out, in one column, before it is moved to its own (columns.zig).
    fn columns(self: *Check, ia: Index, ib: Index) ?[]const u8 {
        const node = self.b.get(ib).node.id;
        const of_a = self.a.columns.getPtr(ia);
        const of_b = self.b.columns.getPtr(ib);
        if ((of_a == null) != (of_b == null)) return self.say("node {d}: a multi-column container={}, the whole layout {}", .{ node, of_a != null, of_b != null });
        const own = of_a orelse return null;
        const other = of_b.?;
        if (own.shape.count != other.shape.count or !near(own.shape.width, other.shape.width) or !near(own.shape.gap, other.shape.gap) or own.shape.from_right != other.shape.from_right)
            return self.say("node {d}: {d} columns {d} wide, the whole layout {d}, {d}", .{ node, own.shape.count, own.shape.width, other.shape.count, other.shape.width });
        if (own.rows.len != other.rows.len) return self.say("node {d}: {d} rows of columns, the whole layout {d}", .{ node, own.rows.len, other.rows.len });
        for (own.rows, other.rows, 0..) |*x, *y, i| {
            if (!near(x.y, y.y) or !near(x.height, y.height) or x.used != y.used) return self.say("node {d}: row {d} of its columns at {d}, {d} high, {d} of them used, the whole layout at {d}, {d}, {d}", .{ node, i, x.y, x.height, x.used, y.y, y.height, y.used });
        }
        return null;
    }

    /// Where a box is that is in more than one column.
    fn pieces(self: *Check, ia: Index, ib: Index) ?[]const u8 {
        const node = self.b.get(ib).node.id;
        const own: []const platform.Rect = if (self.a.pieces.getPtr(ia)) |of_a| of_a.rects else &.{};
        const other: []const platform.Rect = if (self.b.pieces.getPtr(ib)) |of_b| of_b.rects else &.{};
        if (own.len != other.len) return self.say("node {d}: in {d} pieces, the whole layout {d}", .{ node, own.len, other.len });
        for (own, other, 0..) |x, y, i| {
            if (!near(x.x, y.x) or !near(x.y, y.y) or !near(x.width, y.width) or !near(x.height, y.height))
                return self.say("node {d}: piece {d} at {d},{d} {d}x{d}, the whole layout {d},{d} {d}x{d}", .{ node, i, x.x, x.y, x.width, x.height, y.x, y.y, y.width, y.height });
        }
        return null;
    }
};

/// Debug output for a difference (root.zig `check`), into `out`: the path
/// to the box that differs and its parent's children in both trees, each
/// box with its node's name as `name` answers it.
pub fn describe(incremental: *Tree, whole: *Tree, at: At, name: anytype, out: *std.Io.Writer) void {
    out.print("path (incremental):", .{}) catch return;
    var path: [64]Index = undefined;
    var depth: usize = 0;
    var i = at.incremental;
    while (i != box_tree.none and depth < path.len) : (i = incremental.get(i).parent) {
        path[depth] = i;
        depth += 1;
    }
    while (depth > 0) {
        depth -= 1;
        const box = incremental.get(path[depth]);
        out.print(" > {s}#{d}({s})", .{ name.of(box.node), box.node.id % 100000, @tagName(box.kind) }) catch return;
    }
    for ([_]*Tree{ incremental, whole }, [_]Index{ at.incremental, at.whole }, [_][]const u8{ "incremental", "whole" }) |tree, index, label| {
        if (index == box_tree.none) continue;
        const parent = tree.get(index).parent;
        const list = if (parent == box_tree.none) index else parent;
        out.print("\n{s} level:", .{label}) catch return;
        var child = tree.get(list).first_child;
        while (child != box_tree.none) : (child = tree.get(child).next_sibling) {
            const c = tree.get(child);
            out.print(" [{s}#{d} {s}", .{ name.of(c.node), c.node.id % 100000, @tagName(c.kind) }) catch return;
            var grandchild = c.first_child;
            while (grandchild != box_tree.none) : (grandchild = tree.get(grandchild).next_sibling) {
                const g = tree.get(grandchild);
                out.print(" {s}#{d}", .{ name.of(g.node), g.node.id % 100000 }) catch return;
            }
            out.print("]", .{}) catch return;
        }
    }
}

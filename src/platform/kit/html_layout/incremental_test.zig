//! Incremental relayout pinned (GitHub #547): each kind of change Crane
//! reports, laid out from the report alone, equals a whole-document layout
//! of the same tree (verify.zig) and lays out no more than the change
//! reached - the whole-document count (`Layout.full_passes`) stays where it
//! was. And a fuzz of random mutations, each reported, each followed by
//! reads ([ruling geo6-1] condition 2).

const std = @import("std");
const platform = @import("platform");
const dropping = @import("dropping");
const sorting = @import("sorting");
const root = @import("root.zig");
const turn_mod = @import("turn.zig");
const Turn = turn_mod.Turn;
const test_tree = @import("test_tree.zig");
const smallest_page = @import("smallest_page.zig");
const test_grid = @import("test_grid.zig");
const verify = @import("verify.zig");

const testing = std.testing;
const TestTree = test_tree.TestTree;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const Rect = platform.Rect;

/// What `Fixture.expectWhole` finds wrong.
const Fault = enum { none, no_layout, styles_held, still_marked, held_back, no_end, boxes, order, containers, content_ends, number };

pub const Fixture = struct {
    tree: TestTree,
    layout: root.Layout,
    /// The fuzz's record of what it did, printed when a layout differs.
    log: std.ArrayList(u8) = .empty,
    /// The layout is told as Crane tells it (dom.layout_source `tell`): of a
    /// child list, or a text, that it said it reads again anyway, no more until
    /// it has (GitHub #1125). Off, of every change.
    marks: bool = false,
    /// How many changes it was told of none of, and of all that were made.
    held_back: usize = 0,
    changed: usize = 0,
    /// What changes now is in another document, whose layout is told.
    elsewhere: bool = false,
    /// Where `expectWhole` asks both layouts what is there.
    points: [3]platform.Point = @splat(.{ .x = -1, .y = -1 }),
    /// The whole layout that `expectWhole` made last, and the number that the kept one had then.
    last: ?struct { whole: *root.Layout, boxes: *root.DocumentLayout, number: u32 } = null,
    /// Of a round whose page is made smaller where it differs (`Model.shrinks`): its pages until now, and what the layout was told since the last one.
    pages: ?*smallest_page.Pages = null,
    reports: std.ArrayList(smallest_page.Report) = .empty,
    /// What is found wrong goes to `fault` alone: nothing is printed.
    is_quiet: bool = false,
    fault: Fault = .none,
    /// Of `boxes`, what about them: the sentence that says it, without its numbers.
    about: u64 = 0,
    /// How it is painted (`Painting.check`), of a round that is.
    painted: struct { is_extreme: bool = false, compares: Painting.Compared = .some } = .{},
    /// The source was asked to paint a box that is none (`Painting`).
    has_wrong_box: bool = false,

    pub fn init() !Fixture {
        var f: Fixture = .{ .tree = try TestTree.init(testing.allocator), .layout = .init(testing.allocator) };
        // The tests compare themselves (`expectWhole`), with a message.
        f.layout.verify_incremental = false;
        return f;
    }

    pub fn deinit(self: *Fixture) void {
        self.forgetLast();
        self.layout.deinit();
        self.tree.deinit();
        self.log.deinit(testing.allocator);
        self.reports.deinit(testing.allocator);
    }

    /// The layout is told, as `tell` and the like have it.
    fn invalidate(self: *Fixture, node: u64, reason: platform.InvalidationReason, child: u64) bool {
        if (self.pages != null and reason == .transform) self.reports.append(testing.allocator, .{ .node = node, .reason = reason, .child = child }) catch {};
        return self.layout.invalidate(TestTree.document, .{ .id = node }, reason, .{ .id = child });
    }

    fn forgetLast(self: *Fixture) void {
        const last = self.last orelse return;
        last.whole.deinit();
        testing.allocator.destroy(last.whole);
        self.last = null;
    }

    fn note(self: *Fixture, comptime format: []const u8, args: anytype) void {
        self.log.print(testing.allocator, format, args) catch {};
    }

    /// The test tree, one node a line.
    fn dump(self: *Fixture, node: u64, depth: usize) void {
        const n = self.tree.at(node);
        for (0..depth) |_| std.debug.print("  ", .{});
        const st = n.style;
        std.debug.print("{d} {s} {s}", .{ node, @tagName(n.kind), n.name });
        if (n.kind == .text) {
            std.debug.print(" \"{s}\"\n", .{n.text});
        } else if (n.has_style) {
            std.debug.print(" {s}/{s}/{s} pos={s} float={s} w={s}:{d} h={s}:{d} ws={s} fs={d}{s}", .{ @tagName(st.display.box), @tagName(st.display.outer), @tagName(st.display.inner), @tagName(st.position), @tagName(st.float), @tagName(st.width.kind), st.width.px, @tagName(st.height.kind), st.height.px, @tagName(st.white_space_collapse), st.font_size, if (st.size_container) " (a size container)" else "" });
            if (n.of_container) |percent| std.debug.print(" ({d}% of its container)", .{percent});
            if (st.display.box == .internal) std.debug.print(" {s}", .{@tagName(st.display.internal)});
            dumpRest(&st);
            std.debug.print("\n", .{});
        } else std.debug.print("\n", .{});
        for (n.children.items) |child| self.dump(child, depth + 1);
    }

    /// The first read: the whole document.
    pub fn start(self: *Fixture) !void {
        self.tree.reports = .{ .context = &self.layout, .tell = struct {
            fn tell(context: *anyopaque, node: platform.LayoutNode, reason: platform.InvalidationReason) void {
                const layout: *root.Layout = @ptrCast(@alignCast(context));
                _ = layout.invalidate(TestTree.document, node, reason, .none);
            }
        }.tell };
        self.layout.setSource(self.tree.source());
        _ = self.layout.ensure(TestTree.document) orelse return error.NoLayout;
    }

    pub fn doc(self: *Fixture) *root.DocumentLayout {
        return self.layout.documents.get(TestTree.document.id).?;
    }

    /// A DOM change: its report, and the tree part of the revision moved.
    pub fn mutated(self: *Fixture, node: u64, reason: platform.InvalidationReason) void {
        self.note("{s} {d}; ", .{ @tagName(reason), node });
        self.tell(node, reason, 0);
    }

    /// `node` changed (`reason`, `child`): the layout is told, unless it said
    /// that it reads what changed anyway, and as Crane tells it (`marks`) of no
    /// element that is in no document and never had a style: it has no boxes
    /// (refcount.mayHaveBoxes). A change that nobody is told of moves no
    /// revision (refcount.DocumentCounts.outside).
    fn tell(self: *Fixture, node: u64, reason: platform.InvalidationReason, child: u64) void {
        if (self.elsewhere) return self.note("(in another document) ", .{});
        const n = self.tree.at(node);
        if (self.marks and n.kind == .element and !n.styled and !self.tree.isIn(node) and !self.inSelect(node)) return self.note("(new) ", .{});
        const of_node = switch (reason) {
            .tree, .inserted, .removed => n.kind != .text and n.kind != .document,
            .text => n.kind == .text,
            .style, .attribute, .inherited, .adopted, .transform => false,
        };
        self.changed += 1;
        if (self.marks and of_node and n.marked) {
            self.note("(held back) ", .{});
            self.held_back += 1;
            return;
        }
        self.tree.touch();
        if (self.invalidate(node, reason, child) and self.marks and of_node) n.marked = true;
    }

    fn inSelect(self: *Fixture, node: u64) bool {
        var at = node;
        while (at != 0) : (at = self.tree.at(at).parent) if (std.mem.eql(u8, self.tree.at(at).name, "select")) return true;
        return false;
    }

    /// `child` inserted into `parent` (DOM insert): its report names both,
    /// `child` none for a node that makes no box (a comment).
    pub fn inserted(self: *Fixture, parent: u64, child: u64) void {
        self.note("inserted {d} {d}; ", .{ parent, child });
        self.tell(parent, .inserted, if (self.tree.at(child).kind == .none) 0 else child);
    }

    /// `child` removed from `parent` (DOM remove).
    pub fn removed(self: *Fixture, parent: u64, child: u64) void {
        self.note("removed {d} {d}; ", .{ parent, child });
        self.tell(parent, .removed, if (self.tree.at(child).kind == .none) 0 else child);
    }

    /// From here on the source reports each node whose style it resolves when
    /// the layout asks for it, as Crane's does (TestTree.resolves).
    fn reportWhatResolves(self: *Fixture) void {
        self.tree.resolves = .{ .context = &self.layout, .tell = struct {
            fn tell(context: *anyopaque, node: platform.LayoutNode) void {
                const layout: *root.Layout = @ptrCast(@alignCast(context));
                _ = layout.invalidate(TestTree.document, node, .inherited, .none);
            }
        }.tell };
    }

    /// Source nodes box generation has read so far.
    pub fn visits(self: *Fixture) u64 {
        return self.doc().tree.visits;
    }

    /// `node`, which was taken out, went to another document (DOM adopt): each
    /// element in it says so, and nothing says what changes there while
    /// `elsewhere` is set.
    fn adopted(self: *Fixture, node: u64) void {
        self.note("adopted {d}; ", .{node});
        self.tellAdopted(node);
    }

    fn tellAdopted(self: *Fixture, node: u64) void {
        if (self.tree.at(node).kind != .element) return;
        _ = self.invalidate(node, .adopted, 0);
        for (self.tree.at(node).children.items) |child| self.tellAdopted(child);
    }

    /// A style change narrowed to an element: its report alone.
    pub fn restyled(self: *Fixture, node: u64) void {
        self.note("style {d}; ", .{node});
        if (self.elsewhere) return self.note("(in another document) ", .{});
        _ = self.invalidate(node, .style, 0);
    }

    pub fn rect(self: *Fixture, node: u64) !Rect {
        const rects = try self.layout.clientRects(TestTree.document, .{ .id = node }, testing.allocator);
        defer testing.allocator.free(rects);
        if (rects.len == 0) return error.NoBox;
        var x0 = rects[0].x;
        var y0 = rects[0].y;
        var x1 = rects[0].x + rects[0].width;
        var y1 = rects[0].y + rects[0].height;
        for (rects[1..]) |r| {
            x0 = @min(x0, r.x);
            y0 = @min(y0, r.y);
            x1 = @max(x1, r.x + r.width);
            y1 = @max(y1, r.y + r.height);
        }
        return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
    }

    /// Lay out what was reported (a read), then compare with a whole-
    /// document layout of the same tree, which reads every style itself.
    fn sameNodes(kept: []const platform.LayoutNode, anew: []const platform.LayoutNode) bool {
        if (kept.len != anew.len) return false;
        for (kept, anew) |a, b| if (a.id != b.id) return false;
        return true;
    }

    /// Whether the two layouts agree on what is at the four points beside `point`: it is on
    /// the edge of a box then, which the last digit of a sum put on one side of it here
    /// and on the other there (verify.zig has that for the same place).
    fn isOnAnEdge(self: *Fixture, whole: *root.Layout, point: platform.Point) !bool {
        for ([_]f64{ -1, 1 }) |x| for ([_]f64{ -1, 1 }) |y| {
            const beside: platform.Point = .{ .x = point.x + x * 1e-5, .y = point.y + y * 1e-5 };
            const kept = try self.layout.hitTest(TestTree.document, beside, .all, testing.allocator);
            defer testing.allocator.free(kept);
            const anew = try whole.hitTest(TestTree.document, beside, .all, testing.allocator);
            defer testing.allocator.free(anew);
            if (!sameNodes(kept, anew)) return false;
        };
        return true;
    }

    /// Lays the document out from nothing, by `whole`. Until that is asked for nothing more the source is another one (`endWhole`).
    fn beginWhole(self: *Fixture, whole: *root.Layout) !*root.DocumentLayout {
        self.tree.keeps_marks = true;
        {
            const numbers = self.tree.numbers;
            self.tree.numbers = false;
            defer self.tree.numbers = numbers;
            // It reads everything at once, with the containers as large as the
            // layout said that they are.
            var source = self.tree.source();
            source.containerSized = null;
            source.passEnds = null;
            whole.setSource(source);
        }
        self.tree.all_told = true;
        try whole.holdTo(TestTree.document, self.doc());
        const fresh = whole.ensure(TestTree.document) orelse return error.NoLayout;
        if (self.doc().tree.lays_out_skipped) {
            // What is skipped has boxes too, once one was asked for.
            fresh.tree.lays_out_skipped = true;
            fresh.revision = null;
            fresh.clean = false;
            self.tree.all_told = true;
            // (What it was told of anchors went with the boxes that it did not have.)
            try whole.holdTo(TestTree.document, self.doc());
            _ = whole.ensure(TestTree.document) orelse return error.NoLayout;
        }
        return fresh;
    }

    /// (The next pass is held to it again that every size is said before what it decides is read.)
    fn endWhole(self: *Fixture) void {
        self.tree.keeps_marks, self.tree.all_told = .{ false, false };
    }

    /// The page is `step`'s from here on, and the layout is told what it was then, and what nobody said of a page that was made smaller since.
    fn become(self: *Fixture, step: *const smallest_page.Step) !void {
        const allocator = self.tree.allocator;
        var nodes: std.ArrayList(test_tree.Node) = .empty;
        // (Their texts are the step's.)
        try nodes.appendSlice(allocator, step.nodes);
        for (nodes.items) |*node| {
            node.children = try node.children.clone(allocator);
            node.attributes = try node.attributes.clone(allocator);
        }
        var old = self.tree.nodes;
        self.tree.nodes = nodes;
        defer {
            for (old.items) |*node| {
                node.children.deinit(allocator);
                node.attributes.deinit(allocator);
            }
            old.deinit(allocator);
        }
        for (nodes.items[0..@min(nodes.items.len, old.items.len)], 0..) |*node, n| {
            const was = &old.items[n];
            node.answered, node.resolved, node.styled, node.marked = .{ was.answered, was.resolved, was.styled, if (self.marks) node.marked else false };
            node.widths_given, node.width_given = .{ was.widths_given, was.width_given };
        }
        dropping.all(&self.tree.top_layer);
        try self.tree.top_layer.appendSlice(allocator, step.top_layer_read orelse step.top_layer);
        if (self.layout.documents.count() == 0) return;
        if (step.moves) self.tree.touch();
        const own = self.doc();
        self.layout.inputsMoved();
        for (step.reports) |report| if (report.reason == .transform) {
            _ = self.layout.invalidate(TestTree.document, .{ .id = report.node }, .transform, .none);
        } else own.reports.append(self.layout.allocator, .{ .node = .{ .id = report.node }, .reason = report.reason, .child = .{ .id = report.child } }) catch return error.OutOfMemory;
        if (step.is_overflow) {
            own.reports_overflowed = true;
            dropping.all(&own.reports);
        }
        for (nodes.items[0..@min(nodes.items.len, old.items.len)], old.items[0..@min(nodes.items.len, old.items.len)], 1..) |*node, *was, id| {
            if (node.freed or std.mem.indexOfScalar(u64, step.unsaid, id) != null) continue;
            if (!smallest_page.isTold(step.reports, node, id)) if (smallest_page.changeOf(was, node)) |reason| {
                self.tree.touch();
                _ = self.layout.invalidate(TestTree.document, .{ .id = id }, reason, .none);
            };
        }
    }

    fn work(self: *Fixture) smallest_page.Work {
        const all = &self.layout.rechecks;
        return .{ .passes = self.layout.passes, .whole_passes = self.layout.full_passes, .read = all.full, .skipped = all.skipped, .visits = self.visits(), .boxes = self.doc().tree.boxes.items.len, .styles = self.tree.styles_read };
    }

    /// `expectWhole` ends here with `fault`: whether it says so first.
    fn says(self: *Fixture, fault: Fault) bool {
        self.fault = fault;
        return !self.is_quiet;
    }

    pub fn expectWhole(self: *Fixture) !void {
        self.fault = .no_layout;
        const laid_out = self.layout.ensure(TestTree.document) orelse return error.NoLayout;
        self.fault = .styles_held;
        try self.expectStylesHeld();
        if (laid_out.stillMarked()) |node| {
            if (!self.says(.still_marked)) return error.TestUnexpectedResult;
            self.dump(TestTree.document.id, 0);
            std.debug.print("after: {s}\nnode {d} is to be laid out still, after all has been\n", .{ self.log.items, node });
            return error.TestUnexpectedResult;
        }
        if (laid_out.heldBack(&self.tree.source(), TestTree.document)) |node| {
            if (!self.says(.held_back)) return error.TestUnexpectedResult;
            self.dump(TestTree.document.id, 0);
            std.debug.print("after: {s}\nboxes of what node {d} has are kept, and its next change would not be told\n", .{ self.log.items, node.id });
            return error.TestUnexpectedResult;
        }
        defer self.endWhole();
        const whole = try testing.allocator.create(root.Layout);
        whole.* = .init(testing.allocator);
        var is_kept = false;
        defer if (!is_kept) {
            whole.deinit();
            testing.allocator.destroy(whole);
        };
        self.fault = .no_layout;
        const fresh = try self.beginWhole(whole);
        var message: [512]u8 = undefined;
        for (fresh.tree.boxes.items) |*box| if (!box.flags.free and box.flags.laid_out and !(std.math.isFinite(box.x) and std.math.isFinite(box.y) and std.math.isFinite(box.width) and std.math.isFinite(box.height))) {
            if (!self.says(.no_end)) return error.TestUnexpectedResult;
            if (!self.says(.no_end)) return error.TestUnexpectedResult;
            self.dump(TestTree.document.id, 0);
            std.debug.print("WHOLE BOXES\n", .{});
            dumpBoxes(&fresh.tree, fresh.tree.root, 0);
            std.debug.print("after: {s}\na box of node {d} has no end, or no place\n", .{ self.log.items, box.node.id });
            return error.TestUnexpectedResult;
        };
        if (verify.differs(&self.doc().tree, &fresh.tree, &message)) |difference| {
            self.about = 0;
            for (difference) |letter| if (!std.ascii.isDigit(letter) and std.mem.indexOfScalar(u8, ".-", letter) == null) {
                self.about = std.hash.Wyhash.hash(self.about, &.{letter});
            };
            if (!self.says(.boxes)) return error.TestUnexpectedResult;
            self.dump(TestTree.document.id, 0);
            std.debug.print("INCREMENTAL BOXES\n", .{});
            dumpBoxes(&self.doc().tree, self.doc().tree.root, 0);
            std.debug.print("WHOLE BOXES\n", .{});
            dumpBoxes(&fresh.tree, fresh.tree.root, 0);
            std.debug.print("after: {s}\nincremental layout differs: {s}\n", .{ self.log.items, difference });
            return error.TestUnexpectedResult;
        }
        for (self.points) |point| {
            if (point.x < 0) continue;
            const kept = try self.layout.hitTest(TestTree.document, point, .all, testing.allocator);
            defer testing.allocator.free(kept);
            const anew = try whole.hitTest(TestTree.document, point, .all, testing.allocator);
            defer testing.allocator.free(anew);
            if (sameNodes(kept, anew) or try self.isOnAnEdge(whole, point)) continue;
            if (!self.says(.order)) return error.TestUnexpectedResult;
            std.debug.print("after: {s}\nat {d},{d} is another order of nodes: {any}, the whole layout {any}, the top layer {any}\n", .{ self.log.items, point.x, point.y, kept, anew, self.tree.top_layer.items });
            return error.TestUnexpectedResult;
        }
        self.fault = .containers;
        try self.expectContainersTold(&fresh.tree);
        // Neither an end kept for a box that holds its content now or is gone,
        // nor one missing.
        if (fresh.tree.content_ends.count() != self.doc().tree.content_ends.count()) {
            if (!self.says(.content_ends)) return error.TestUnexpectedResult;
            std.debug.print("after: {s}\nthe ends kept:\n", .{self.log.items});
            dumpContentEnds(&self.doc().tree);
            std.debug.print("the whole layout's:\n", .{});
            dumpContentEnds(&fresh.tree);
            return error.TestUnexpectedResult;
        }
        // One that has the number of the last one has its boxes.
        const number = self.layout.currentNumber(TestTree.document);
        if (self.last) |last| if (number != 0 and number == last.number) if (verify.differs(&last.boxes.tree, &fresh.tree, &message)) |difference| {
            if (!self.says(.number)) return error.TestUnexpectedResult;
            std.debug.print("after: {s}\nthe layout has the number of the one before, and other boxes: {s}\n", .{ self.log.items, difference });
            return error.TestUnexpectedResult;
        };
        self.forgetLast();
        self.last = .{ .whole = whole, .boxes = fresh, .number = number };
        is_kept = true;
        self.fault = .none;
    }

    fn sizeOf(tree: *const root.box_tree.Tree, index: root.box_tree.Index) platform.Size {
        return tree.sizeOf(index);
    }

    /// The source knows how large each size container in `tree` is, and of no
    /// other one.
    fn expectContainersTold(self: *Fixture, tree: *root.box_tree.Tree) !void {
        var count: usize = 0;
        var nodes = tree.by_node.iterator();
        while (nodes.next()) |entry| {
            const node, const index = .{ entry.id, entry.value };
            const box = tree.get(index);
            if (!box.isSizeContainer()) continue;
            count += 1;
            // (One in several columns is as wide as each of its pieces.)
            const size = root.Layout.contentSize(tree, index, sizeOf);
            const told = self.tree.told.get(node) orelse platform.Size{ .width = -1, .height = -1 };
            if (@abs(told.width - size.width) < 1.0 / 64.0 + 1e-6 and @abs(told.height - size.height) < 1.0 / 64.0 + 1e-6) continue;
            if (self.doc().unsettled.contains(node)) continue;
            if (self.is_quiet) return error.TestUnexpectedResult;
            self.dump(TestTree.document.id, 0);
            std.debug.print("BOXES\n", .{});
            dumpBoxes(tree, tree.root, 0);
            std.debug.print("after: {s}\ncontainer {d} is {d}x{d}, and was said to be {d}x{d}\n", .{ self.log.items, node, size.width, size.height, told.width, told.height });
            return error.TestUnexpectedResult;
        }
        if (count == self.tree.told.count()) return;
        if (self.is_quiet) return error.TestUnexpectedResult;
        std.debug.print("after: {s}\n{d} containers, {d} known to the source\n", .{ self.log.items, count, self.tree.told.count() });
        return error.TestUnexpectedResult;
    }

    /// Every style the layout keeps has one reference for each box that holds
    /// it, and none besides: a pass gives back those it held (GitHub #847).
    fn expectStylesHeld(self: *Fixture) !void {
        const tree = &self.doc().tree;
        var holders: std.AutoHashMapUnmanaged(*const LayoutStyle, u32) = .empty;
        defer holders.deinit(testing.allocator);
        for (tree.boxes.items) |*box| {
            if (box.flags.free) continue;
            const count = try holders.getOrPutValue(testing.allocator, box.style, 0);
            count.value_ptr.* += 1;
        }
        // (And one that a box has in another's place: `Tree.useStyle`.)
        for (tree.node_styles.values()) |style| {
            const count = try holders.getOrPutValue(testing.allocator, style, 0);
            count.value_ptr.* += 1;
        }
        // (Nor are those that the boxes on a first line have there theirs: first_line.zig `Kept`.)
        for (tree.first_lines.values()) |*line| for (line.boxes.items) |*one| {
            const count = try holders.getOrPutValue(testing.allocator, one.style, 0);
            count.value_ptr.* += 1;
        };
        for (tree.styles.set.keys()) |kept| if (self.is_quiet) {
            if ((holders.get(&kept.style) orelse 0) != kept.refs) return error.TestExpectedEqual;
        } else try testing.expectEqual(holders.get(&kept.style) orelse 0, kept.refs);
    }
};

/// The boxes whose content's end the tree keeps, one a line.
fn dumpContentEnds(tree: *root.box_tree.Tree) void {
    for (tree.content_ends.keys(), tree.content_ends.values()) |index, end| {
        const box = tree.get(index);
        std.debug.print("  box {d}, node {d}, {s}{s}, {d}x{d}, laid out {}: its content ends at {d}, its lines at {d}\n", .{ index, box.node.id, @tagName(box.kind), if (box.flags.free) " (free)" else "", box.width, box.height, box.flags.laid_out, end.all, end.lines });
    }
}

/// What else `style` says, but for initial values.
fn dumpRest(style: *const LayoutStyle) void {
    const initial: LayoutStyle = .{};
    inline for (.{ "direction", "writing_mode", "box_sizing", "overflow_x", "overflow_y", "aspect_ratio", "min_width", "max_width", "min_height", "max_height", "flex_direction", "flex_wrap", "align_items", "align_content", "row_gap", "column_gap", "align_self", "justify_self", "justify_items", "justify_content", "flex_basis", "flex_grow", "flex_shrink", "order", "column_count", "column_width", "column_fill_auto", "column_span", "break_before", "break_after", "avoids_break", "orphans", "widows", "text_box_trim_start", "text_box_trim_end", "text_box_over", "text_box_under" }) |name| {
        const value = @field(style, name);
        // (A width of columns that is `auto` is no number, which is equal to none.)
        if (!std.meta.eql(value, @field(initial, name)) and (@TypeOf(value) != f64 or value == value)) switch (@TypeOf(value)) {
            LayoutLength => std.debug.print(" {s}={t}:{d}+{d}%", .{ name, value.kind, value.px, value.percent }),
            platform.LayoutAlign => std.debug.print(" {s}={t}{s}", .{ name, value.position, if (value.safe) " safe" else "" }),
            else => |T| std.debug.print(if (@typeInfo(T) == .@"enum") " {s}={t}" else " {s}={any}", .{ name, value }),
        };
    }
}

/// A box tree, one box a line: its node, kind, position (relative and
/// absolute), size and first fragment.
fn dumpBoxes(tree: *root.box_tree.Tree, index: root.box_tree.Index, depth: usize) void {
    if (index == root.box_tree.none) return;
    const box = tree.get(index);
    for (0..depth) |_| std.debug.print("  ", .{});
    const at = tree.cornerOf(index);
    std.debug.print("[{d}] node {d} {s} rel {d},{d} abs {d},{d} {d}x{d} m={d},{d} b={d} laid={} frags={d}", .{ index, box.node.id, @tagName(box.kind), box.x, box.y, at.x, at.y, box.width, box.height, box.margin[0], box.margin[3], box.baseline, box.flags.laid_out, box.fragment_count });
    if (box.part() != .none) std.debug.print(" {s}", .{@tagName(box.part())});
    if (box.style.display.inner.isNoFlow()) std.debug.print(" {t}", .{box.style.display.inner});
    if (tree.formulaOf(index)) |record| {
        std.debug.print(" {t} ink={d},{d}", .{ record.facts.kind, record.ink[0], record.ink[1] });
        const own = &record.operator;
        if (record.facts.kind == .operator) std.debug.print(" \"{u}\" stretchy={} target={any}{s}", .{ own.character orelse ' ', own.stretchy, own.target, if (own.sign != null) " (a sign)" else "" });
    }
    if (tree.itemOf(index)) |item| std.debug.print(" widths={d}..{d} line={d}->{d} room={d} held={}", .{ item.least, item.most, item.across.height, item.across.width, item.measured.available_height, item.widths_hold });
    if (box.fragment_count > 0) {
        const r = tree.fragmentsOf(box)[0];
        std.debug.print(" f0={d},{d} {d}x{d}", .{ r.x, r.y, r.width, r.height });
    }
    std.debug.print("\n", .{});
    var child = box.first_child;
    while (child != root.box_tree.none) : (child = tree.get(child).next_sibling) dumpBoxes(tree, child, depth + 1);
}

fn sized(style: LayoutStyle, width: ?f64, height: ?f64) LayoutStyle {
    var s = style;
    if (width) |w| s.width = LayoutLength.fixed(w);
    if (height) |h| s.height = LayoutLength.fixed(h);
    return s;
}

test "a text change lays out its line boxes' block alone; a wider text that wraps grows it and moves what follows" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    const text = try f.tree.text(p, "XX");
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 10), (try f.rect(after)).y);
    // Same height: nothing above the paragraph lays out again.
    f.tree.at(text).text = "XXXX";
    f.mutated(text, .text);
    const layouts = f.doc().tree.layouts;
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(layouts + 1, f.doc().tree.layouts);
    try testing.expectEqual(@as(f64, 40), (try f.rect(text)).width);
    // Two lines: the paragraph grows, the div after it moves down.
    f.tree.at(text).text = "XXXXXXX XXXXXXX";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(@as(f64, 20), (try f.rect(after)).y);
}

test "a class toggle that changes a width lays the element out again and its siblings move" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const row = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    const label = try f.tree.element(row, "span", test_tree.inlineBlock());
    _ = try f.tree.text(label, "XXXXXXXXXX XXXXXXXXXX");
    const next = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 10), (try f.rect(next)).y);
    // Narrower: the inline-block wraps, the row is taller.
    f.tree.at(row).style.width = LayoutLength.fixed(150);
    f.restyled(row);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(@as(f64, 150), (try f.rect(row)).width);
    try testing.expectEqual(@as(f64, 20), (try f.rect(next)).y);
}

test "a change of a value no box reads (a colour) lays nothing out" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const card = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    _ = try f.tree.text(card, "XX");
    try f.start();
    const full = f.layout.full_passes;
    const layouts = f.doc().tree.layouts;
    // The source answers the same LayoutStyle: a colour is not in it.
    f.restyled(card);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(layouts, f.doc().tree.layouts);
}

/// How many texts the layout reads for what was told.
fn readsFor(f: *Fixture) !u64 {
    const texts = f.doc().contexts.texts;
    _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
    const read = f.doc().contexts.texts - texts;
    try f.expectWhole();
    return read;
}

test "a text is read once for how wide it wants to be and for its lines, in a flex item and in the cells of a table (GitHub #2287)" {
    // ("deep": a block in the item, whose lines are made before the item is asked.)
    for ([_][]const u8{ "flex", "deep", "table", "float", "absolute" }) |kind| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var around = sized(test_tree.block(), 200, null);
        var style = test_tree.block();
        if (std.mem.eql(u8, kind, "flex") or std.mem.eql(u8, kind, "deep")) around.display.inner = .flex;
        if (std.mem.eql(u8, kind, "float")) style.float = .left;
        if (std.mem.eql(u8, kind, "absolute")) style.position = .absolute;
        var box = try f.tree.element(body, "div", around);
        if (std.mem.eql(u8, kind, "table")) {
            var table = test_tree.block();
            table.display.inner = .table;
            box = try f.tree.element(box, "table", table);
            style.display = .{ .box = .internal, .internal = .table_cell };
        }
        var item = try f.tree.element(box, "div", style);
        if (std.mem.eql(u8, kind, "deep")) item = try f.tree.element(item, "p", test_tree.block());
        const text = try f.tree.text(item, "XXXX XX XXXXX XX XXXX XX XXXXX XX XXXX XX XXXXX XX ");
        const mark = try f.tree.element(item, "b", test_tree.inlineBox());
        const marked = try f.tree.text(mark, "XX XXX");
        _ = try f.tree.text(item, "XXX XX XXXX XX XXXXX XX XXXX XX XXXXX");
        try f.start();
        errdefer std.debug.print("in a {s}\n", .{kind});
        // Three texts, in one block.
        try testing.expectEqual(3, f.doc().contexts.texts);
        const full = f.layout.full_passes;
        f.tree.at(text).text = "XXXX XX XXXXX XX XXXX XX XXXXX XX XXXX XX XXXX XXX ";
        f.mutated(text, .text);
        try testing.expectEqual(3, try readsFor(&f));
        f.tree.at(marked).text = "XX XXX XXXXXXXXXXXXXX XX";
        f.mutated(marked, .text);
        try testing.expectEqual(3, try readsFor(&f));
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "nothing is kept of a text that is read for its lines alone, whatever else is on the page (GitHub #2287)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const text = try f.tree.text(try f.tree.element(body, "p", test_tree.block()), "XX XXX XXXX XX XXX");
    try f.start();
    const contexts = &f.doc().contexts;
    f.tree.at(text).text = "XX XXX XXXX XX";
    f.mutated(text, .text);
    try testing.expectEqual(1, try readsFor(&f));
    // (No memory was asked for.)
    try testing.expect(contexts.readings.memory == null and contexts.readings.of.capacity() == 0);
    // A text in a flex item changes in the same pass, and its pieces are the only ones that are kept.
    var around = test_tree.block();
    around.display.inner = .flex;
    const other = try f.tree.text(try f.tree.element(try f.tree.element(try f.tree.element(body, "div", around), "div", test_tree.block()), "p", test_tree.block()), "XX XX");
    f.inserted(body, f.tree.at(body).children.items[1]);
    _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
    for ([_]u64{ text, other }) |one| {
        f.tree.at(one).text = "XX XXXX XX XX";
        f.mutated(one, .text);
    }
    const kept = contexts.kept;
    try testing.expectEqual(2, try readsFor(&f));
    try testing.expectEqual(1, contexts.kept - kept);
}

test "what was read of the texts for their widths is gone when the pass ends, by an error too, and is four megabytes at the most (GitHub #2287)" {
    const Readings = root.inline_layout.Readings;
    const words: [2][200][12]u8 = .{ @splat("XX XXX XXXX ".*), @splat("XX XXXX XXX ".*) };
    var at: usize = 0;
    while (true) : (at += 1) {
        errdefer std.debug.print("allocation {d} of the pass\n", .{at});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var f = try Fixture.init();
        defer f.deinit();
        f.layout.allocator = failing.allocator();
        _, const body = try test_tree.page(&f.tree);
        var around = sized(test_tree.block(), 200, null);
        around.display.inner = .flex;
        const text = try f.tree.text(try f.tree.element(try f.tree.element(body, "div", around), "p", test_tree.block()), std.mem.asBytes(&words[0]));
        try f.start();
        f.tree.at(text).text = std.mem.asBytes(&words[1]);
        f.mutated(text, .text);
        // (What the pass works in comes from the allocator, and not from what the first one left it.)
        const contexts = &f.doc().contexts;
        contexts.trim(0);
        failing.fail_index = failing.alloc_index + at;
        _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
        failing.fail_index = std.math.maxInt(usize);
        const readings = &contexts.readings;
        try testing.expectEqual(0, readings.of.count() + readings.bytes);
        if (readings.memory) |*memory| try testing.expect(memory.queryCapacity() <= 8 * 1024);
        try f.expectWhole();
        if (!failing.has_induced_failure) break;
    }
    try testing.expect(at > 3);

    var readings: Readings = .{};
    defer readings.deinit(testing.allocator);
    var pieces: [1000]@import("inline.zig").Piece = @splat(.{ .kind = .word, .box = 1 });
    const collector: @import("inline.zig").Collector = .{ .ctx = undefined, .allocator = undefined, .available = .{ .width = 0, .height = null }, .container_width = 0, .pieces = .initBuffer(&pieces) };
    var full = collector;
    full.pieces.items.len = pieces.len;
    for (0..500) |index| {
        try readings.keep(testing.allocator, @intCast(index), &full);
        try testing.expect(readings.of.contains(@intCast(index)));
        try testing.expect(readings.bytes <= Readings.most and readings.memory.?.queryCapacity() <= 2 * Readings.most);
    }
}

test "a new inset lays nothing out where the box is not positioned, and nothing in one that is and has the room it had (GitHub #2282)" {
    for ([_]platform.LayoutStyle.Position{ .static, .relative, .absolute, .fixed, .sticky }) |position| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = sized(test_tree.block(), 300, null);
        style.position = position;
        const box = try f.tree.element(body, "div", style);
        for (0..30) |_| _ = try f.tree.text(try f.tree.element(box, "p", test_tree.block()), "XXXX XXXX");
        try f.start();
        const full = f.layout.full_passes;
        for ([_][4]LayoutLength{
            .{ .fixed(7), .{ .kind = .auto }, .{ .kind = .auto }, .{ .kind = .auto } },
            .{ .fixed(9), .{ .kind = .auto }, .{ .kind = .auto }, .fixed(5) },
            .{ .{ .kind = .auto }, .fixed(3), .fixed(4), .{ .kind = .auto } },
            .{ .percentage(10), .{ .kind = .auto }, .{ .kind = .auto }, .percentage(10) },
        }) |inset| {
            const layouts = f.doc().tree.layouts;
            f.tree.at(box).style.inset = inset;
            f.restyled(box);
            _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
            const more = f.doc().tree.layouts - layouts;
            errdefer std.debug.print("{t}: {d} boxes laid out\n", .{ position, more });
            // (The box itself, and what it is in.)
            try testing.expect(more <= if (position == .static) @as(u64, 0) else 3);
            try f.expectWhole();
        }
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "what a new inset moves is where the whole layout has it, whatever the box is and holds (GitHub #2282)" {
    const auto: LayoutLength = .{ .kind = .auto };
    for ([_]platform.LayoutStyle.Position{ .static, .relative, .absolute, .sticky }) |position| for (0..6) |way| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var around = sized(test_tree.block(), 200, 90);
        if (way == 1) around.display = .{ .inner = .flex, .outer = .block };
        if (way == 2) around.position = .relative;
        const holder = try f.tree.element(body, "div", around);
        _ = try f.tree.text(holder, "XX ");
        var style = if (way == 3) test_tree.inlineBox() else if (way == 4) test_tree.inlineBlock() else test_tree.block();
        style.position = position;
        const box = try f.tree.element(holder, "div", style);
        _ = try f.tree.text(box, "XXXXX XXXXX XXXXX XXXXX XXXXX");
        const inner = try f.tree.element(box, "div", sized(test_tree.block(), null, 12));
        _ = try f.tree.text(inner, "XX");
        // One in it that stands by a box further out, from where it would be in the flow.
        var apart = test_tree.block();
        apart.position = .absolute;
        _ = try f.tree.text(try f.tree.element(if (way == 5) inner else box, "div", apart), "X");
        _ = try f.tree.text(holder, " XX");
        try f.start();
        for ([_][4]LayoutLength{
            .{ .fixed(7), auto, auto, auto },
            .{ .fixed(7), .fixed(20), auto, .fixed(30) },
            .{ auto, .fixed(20), .fixed(3), auto },
            .{ .percentage(10), auto, auto, .percentage(50) },
            .{ .fixed(-4), .fixed(0), .fixed(8), .fixed(0) },
            .{ auto, auto, auto, auto },
        }) |inset| {
            errdefer std.debug.print("{t}, way {d}\n", .{ position, way });
            f.tree.at(box).style.inset = inset;
            f.restyled(box);
            try f.expectWhole();
        }
    };
}

test "a positioned box is asked whether it is to be placed only where the pass laid out or moved something between it and its containing block (GitHub #2285)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var relative = sized(test_tree.block(), 100, 20);
    relative.position = .relative;
    var absolute = sized(test_tree.block(), 10, 10);
    absolute.position = .absolute;
    absolute.inset[1] = .fixed(3);
    const list = try f.tree.element(body, "ul", test_tree.block());
    const elsewhere = try f.tree.element(body, "div", test_tree.block());
    var first: u64 = 0;
    for (0..1000) |i| {
        const card = try f.tree.element(elsewhere, "div", relative);
        // (Some of them are deeper in it.)
        const own = try f.tree.element(if (i % 2 == 0) card else try f.tree.element(card, "p", test_tree.block()), "div", absolute);
        if (i == 0) first = own;
    }
    try f.start();
    const full = f.layout.full_passes;
    // A row with a mark of its own, which is the last thing of its page.
    for (0..3) |_| {
        const row = try f.tree.create(.{ .kind = .element, .name = "li", .style = relative });
        try f.tree.insertBefore(list, row, 0);
        const mark = try f.tree.element(row, "span", absolute);
        f.mutated(list, .tree);
        const asked = f.doc().tree.asked;
        const placed = f.layout.rechecks.placed;
        _ = try f.rect(mark);
        try testing.expectEqual(placed + 1, f.layout.rechecks.placed);
        const more = f.doc().tree.asked - asked;
        errdefer std.debug.print("{d} asked\n", .{more});
        try testing.expect(more <= 6);
        try f.expectWhole();
    }
    // What is asked is asked still: its own style, what it is in, and what that is in.
    f.tree.at(first).style.width = .fixed(12);
    f.restyled(first);
    try f.expectWhole();
    f.tree.at(f.tree.at(first).parent).style.width = .fixed(140);
    f.restyled(f.tree.at(first).parent);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a layout has the number of the one before it where no box is another one, so that nobody asks for the boxes again because of a colour (GitHub #1396)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    const text = try f.tree.text(div, "text");
    const placed = try f.tree.element(body, "div", sized(test_tree.block(), 5, 5));
    f.tree.at(placed).style.position = .absolute;
    try f.start();
    try f.expectWhole();
    const first = f.layout.currentNumber(TestTree.document);
    try testing.expect(first != 0);
    // It is told of three styles that are the same ones to it.
    for ([_]u64{ div, placed, body }) |node| f.restyled(node);
    try testing.expectEqual(@as(u32, 0), f.layout.currentNumber(TestTree.document));
    const passes = f.layout.passes;
    try f.expectWhole();
    try testing.expectEqual(passes + 1, f.layout.passes);
    try testing.expectEqual(first, f.layout.currentNumber(TestTree.document));
    // Each of these has another box, or the same one elsewhere, or over another one.
    var last = first;
    for (0..5) |which| {
        switch (which) {
            0 => {
                f.tree.at(div).style.height = LayoutLength.fixed(20);
                f.restyled(div);
            },
            1 => {
                f.tree.at(placed).style.z_index_auto = false;
                f.tree.at(placed).style.z_index = 1;
                f.restyled(placed);
            },
            2 => {
                f.tree.at(text).text = "a longer text";
                f.tell(text, .text, 0);
            },
            3 => {
                f.tree.remove(placed);
                f.removed(body, placed);
            },
            else => f.inserted(div, try f.tree.element(div, "b", .{})),
        }
        try f.expectWhole();
        const next = f.layout.currentNumber(TestTree.document);
        try testing.expect(next != 0 and next != last);
        last = next;
    }
}

test "a restyle that tells of a whole page asks nothing about what is hidden but the style of what hides it, and makes no level again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const first = f.tree.nodes.items.len;
    const card = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    // Three hundred elements in a menu, four deep, and as many in a closed details.
    const menu = try f.tree.element(body, "ul", test_tree.none());
    var closed = test_tree.block();
    closed.details = true;
    const more = try f.tree.element(body, "details", closed);
    _ = try f.tree.text(try f.tree.element(more, "summary", sized(test_tree.block(), null, 10)), "X");
    for ([_]u64{ menu, more }) |hides| for (0..75) |_| {
        const item = try f.tree.element(hides, "li", test_tree.block());
        const link = try f.tree.element(try f.tree.element(item, "a", test_tree.inlineBox()), "b", test_tree.inlineBox());
        _ = try f.tree.text(try f.tree.element(link, "i", test_tree.inlineBox()), "XX");
    };
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const top = (try f.rect(after)).y;
    const told = f.tree.nodes.items.len;
    // In the order of the tree, and from its end: what is told of an element comes before what is told of the one that hides it.
    for ([_]bool{ false, true }) |backwards| {
        for (first..told) |i| {
            const node = 1 + if (backwards) told - 1 - (i - first) else i;
            if (f.tree.at(node).kind == .element) f.restyled(node);
        }
        const styles, const lists, const parents = .{ f.tree.styles_read, f.tree.lists_read, f.tree.parents_asked };
        const visits, const layouts = .{ f.visits(), f.doc().tree.layouts };
        _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
        // Those of the four that have a box, and the menu's: once for what is told of before it, and once for itself.
        try testing.expect(f.tree.styles_read - styles <= 4 + 2);
        // (A Debug build reads those of the four that have a box, to see that nothing in them moved: the details' in two parts.)
        try testing.expect(f.tree.lists_read - lists <= 4 + 1);
        try testing.expectEqual(visits, f.visits());
        try testing.expectEqual(layouts, f.doc().tree.layouts);
        // In the order of the tree, one for each of them.
        if (!backwards) try testing.expect(f.tree.parents_asked - parents <= 2 * 75 * 4 + 8);
        try f.expectWhole();
    }
    // What is shown has its boxes, whatever was told of what is in it.
    f.tree.at(f.tree.at(menu).children.items[7]).style = sized(test_tree.block(), null, 30);
    f.restyled(f.tree.at(menu).children.items[7]);
    f.tree.at(menu).style = test_tree.block();
    f.restyled(menu);
    try f.expectWhole();
    try testing.expectEqual(top + 74 * 10 + 30, (try f.rect(after)).y);
    f.tree.at(menu).style = test_tree.contents();
    f.restyled(menu);
    try f.expectWhole();
    f.tree.at(menu).style = test_tree.none();
    f.restyled(f.tree.at(menu).children.items[7]);
    f.restyled(menu);
    try f.expectWhole();
    try testing.expectEqual(top, (try f.rect(after)).y);
    _ = card;
}

test "an element inserted before 1,000 siblings lays out itself and its parent, not the siblings" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var first: u64 = 0;
    for (0..1000) |i| {
        const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 2));
        if (i == 0) first = div;
    }
    const last = f.tree.nodes.items.len;
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 1998), (try f.rect(last)).y);
    const inserted = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 5) });
    try f.tree.insertBefore(body, inserted, first);
    f.mutated(body, .tree);
    const layouts = f.doc().tree.layouts;
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    // The new div, the body, the root - the 1,000 answer from their caches.
    try testing.expect(f.doc().tree.layouts - layouts <= 4);
    try testing.expectEqual(@as(f64, 2003), (try f.rect(last)).y);
}

test "a removed element's boxes are freed and what followed it moves up" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    const b = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    _ = try f.tree.text(b, "XX");
    const c = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    const boxes = f.doc().tree.liveCount();
    f.tree.remove(b);
    f.mutated(body, .tree);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(boxes - 2, f.doc().tree.liveCount());
    try testing.expectEqual(@as(f64, 10), (try f.rect(c)).y);
    try testing.expectError(error.NoBox, f.rect(b));
    _ = a;
}

// ---------------------------------------------------------------------------
// One child inserted or removed (GitHub #584): the report names the child,
// and the layout generates its boxes alone - its parent's level is read
// again only when the change adds, splits or merges an anonymous block.
// ---------------------------------------------------------------------------

/// A body of `count` blocks 2px high, and the node ids of the first and last.
fn blocks(f: *Fixture, count: usize) !struct { u64, u64, u64 } {
    _, const body = try test_tree.page(&f.tree);
    var first: u64 = 0;
    var last: u64 = 0;
    for (0..count) |i| {
        const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 2));
        if (i == 0) first = div;
        last = div;
    }
    return .{ body, first, last };
}

test "an empty Text node appended to a parent of 1,000 blocks generates and lays out nothing" {
    var f = try Fixture.init();
    defer f.deinit();
    const body, _, _ = try blocks(&f, 1000);
    try f.start();
    const full = f.layout.full_passes;
    const visits = f.visits();
    const layouts = f.doc().tree.layouts;
    for (0..50) |_| {
        const text = try f.tree.create(.{ .kind = .text, .text = "", .has_style = false });
        try f.tree.insertBefore(body, text, 0);
        f.inserted(body, text);
        try f.expectWhole();
    }
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(visits, f.visits());
    try testing.expectEqual(layouts, f.doc().tree.layouts);
}

test "a comment, collapsible white space between blocks and a display: none element inserted generate and lay out nothing" {
    var f = try Fixture.init();
    defer f.deinit();
    const body, const first, _ = try blocks(&f, 1000);
    try f.start();
    const full = f.layout.full_passes;
    const visits = f.visits();
    const layouts = f.doc().tree.layouts;
    const comment = try f.tree.create(.{ .kind = .none, .has_style = false });
    try f.tree.insertBefore(body, comment, first);
    f.inserted(body, comment);
    try f.expectWhole();
    const space = try f.tree.create(.{ .kind = .text, .text = " \n\t ", .has_style = false });
    try f.tree.insertBefore(body, space, first);
    f.inserted(body, space);
    try f.expectWhole();
    const hidden = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.none() });
    _ = try f.tree.text(hidden, "XX");
    try f.tree.insertBefore(body, hidden, 0);
    f.inserted(body, hidden);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(visits, f.visits());
    try testing.expectEqual(layouts, f.doc().tree.layouts);
}

test "an element prepended or appended to 1,000 blocks generates itself alone; removing it generates nothing" {
    var f = try Fixture.init();
    defer f.deinit();
    const body, const first, const last = try blocks(&f, 1000);
    try f.start();
    const full = f.layout.full_passes;
    for ([_]u64{ first, 0 }) |before| {
        const div = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 5) });
        _ = try f.tree.text(div, "XX");
        const visits = f.visits();
        const layouts = f.doc().tree.layouts;
        try f.tree.insertBefore(body, div, before);
        f.inserted(body, div);
        try f.expectWhole();
        // The div and its text: no sibling read again.
        try testing.expectEqual(visits + 2, f.visits());
        // The div, its line, the body, the root.
        try testing.expect(f.doc().tree.layouts - layouts <= 4);
        try testing.expectEqual(@as(f64, if (before == 0) 1998 else 2003), (try f.rect(last)).y);
        f.tree.remove(div);
        f.removed(body, div);
        try f.expectWhole();
        try testing.expectEqual(visits + 2, f.visits());
        try testing.expectEqual(@as(f64, 1998), (try f.rect(last)).y);
        try testing.expectError(error.NoBox, f.rect(div));
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a span inserted into a paragraph's inline content generates itself alone; one taken out frees its boxes" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    const a = try f.tree.text(p, "XX ");
    _ = try f.tree.text(p, "XX");
    for (0..200) |_| _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 2));
    try f.start();
    const full = f.layout.full_passes;
    const visits = f.visits();
    const span = try f.tree.create(.{ .kind = .element, .name = "span", .style = test_tree.inlineBox() });
    _ = try f.tree.text(span, "XXXXXXX");
    try f.tree.insertBefore(p, span, f.tree.at(p).children.items[1]);
    f.inserted(p, span);
    try f.expectWhole();
    try testing.expectEqual(visits + 2, f.visits());
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).height);
    f.tree.remove(span);
    f.removed(p, span);
    try f.expectWhole();
    try testing.expectEqual(visits + 2, f.visits());
    try testing.expectEqual(@as(f64, 10), (try f.rect(p)).height);
    try testing.expectEqual(full, f.layout.full_passes);
    _ = a;
}

test "an insertion or removal that changes a level's anonymous blocks generates the level again, correctly" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "div", sized(test_tree.block(), 100, null));
    _ = try f.tree.text(p, " ");
    const t = try f.tree.text(p, "XX");
    _ = try f.tree.text(p, " ");
    const q = try f.tree.element(body, "div", test_tree.block());
    const b1 = try f.tree.element(q, "div", sized(test_tree.block(), null, 3));
    _ = try f.tree.text(q, "\n  ");
    const b2 = try f.tree.element(q, "div", sized(test_tree.block(), null, 3));
    try f.start();
    const full = f.layout.full_passes;
    // A block into inline content: the inline runs are wrapped, the white
    // space beside the block dropped.
    const block = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 4) });
    try f.tree.insertBefore(p, block, t);
    f.inserted(p, block);
    try f.expectWhole();
    // Text into a level of blocks: an anonymous block around it, the white
    // space beside it in it.
    const text = try f.tree.create(.{ .kind = .text, .text = "YY", .has_style = false });
    try f.tree.insertBefore(q, text, b2);
    f.inserted(q, text);
    try f.expectWhole();
    // The block between two inline runs goes: they merge.
    f.tree.remove(block);
    f.removed(p, block);
    try f.expectWhole();
    // The last blocks go: the white space has boxes again.
    f.tree.remove(text);
    f.removed(q, text);
    try f.expectWhole();
    f.tree.remove(b1);
    f.removed(q, b1);
    try f.expectWhole();
    f.tree.remove(b2);
    f.removed(q, b2);
    try f.expectWhole();
    // An inline box that holds a block now (block-in-inline).
    const span = try f.tree.create(.{ .kind = .element, .name = "span", .style = test_tree.inlineBox() });
    const inner = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 4) });
    try f.tree.insertBefore(span, inner, 0);
    try f.tree.insertBefore(p, span, 0);
    f.inserted(p, span);
    try f.expectWhole();
    // A display: contents element's children are the level's.
    const contents = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.contents() });
    _ = try f.tree.text(contents, "ZZ");
    try f.tree.insertBefore(body, contents, q);
    f.inserted(body, contents);
    try f.expectWhole();
    f.tree.remove(contents);
    f.removed(body, contents);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a removed node freed by the read: its boxes still go - by the id kept, or its parent's level read again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", sized(test_tree.block(), null, 3));
    const contents = try f.tree.element(body, "div", test_tree.contents());
    _ = try f.tree.element(contents, "div", sized(test_tree.block(), null, 7));
    const c = try f.tree.element(body, "div", sized(test_tree.block(), null, 3));
    try f.start();
    const full = f.layout.full_passes;
    f.tree.remove(a);
    f.tree.free(a);
    f.removed(body, a);
    try f.expectWhole();
    f.tree.remove(contents);
    f.tree.free(contents);
    f.removed(body, contents);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(c)).y);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a details element's first summary removed with no box leaves its place to the next summary, and the last one's to the user agent's line (GitHub #713)" {
    for ([_]LayoutStyle{ test_tree.block(), test_tree.contents() }) |of| for ([_]bool{ false, true }) |freed| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = of;
        style.line_height = .{ .kind = .length, .value = 18 };
        style.details = true;
        const details = try f.tree.element(body, "details", style);
        const hidden = try f.tree.element(details, "summary", test_tree.none());
        const next = try f.tree.element(details, "summary", sized(test_tree.block(), null, 7));
        const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
        try f.start();
        const full = f.layout.full_passes;
        // Closed: nothing but the first summary has a box, and it has none.
        try testing.expectEqual(@as(f64, 0), (try f.rect(after)).y);
        f.tree.remove(hidden);
        if (freed) f.tree.free(hidden);
        f.removed(details, hidden);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 7), (try f.rect(next)).height);
        try testing.expectEqual(@as(f64, 7), (try f.rect(after)).y);
        // The other one hidden, then removed. It was display: contents once, in
        // the body: that is not where it is missed.
        f.tree.remove(next);
        f.removed(details, next);
        f.tree.at(next).style = test_tree.contents();
        try f.tree.insertBefore(body, next, after);
        f.inserted(body, next);
        f.restyled(next);
        try f.expectWhole();
        f.tree.remove(next);
        f.removed(body, next);
        f.tree.at(next).style = test_tree.none();
        try f.tree.insertBefore(details, next, 0);
        f.inserted(details, next);
        f.restyled(next);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 0), (try f.rect(after)).y);
        f.tree.remove(next);
        if (freed) f.tree.free(next);
        f.removed(details, next);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 18), (try f.rect(after)).y);
        try testing.expectEqual(full, f.layout.full_passes);
    };
}

test "a display: contents element removed with no box regenerates the level it was generated into, found by that level's node - never by a box index another box has taken since" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const contents = try f.tree.element(body, "div", test_tree.contents());
    _ = try f.tree.text(contents, "A");
    _ = try f.tree.text(body, "XX");
    _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 4));
    try f.start();
    const full = f.layout.full_passes;
    // display: none now, and the body's box made again (a structural style
    // change) in the same batch: the new level never meets the element as
    // display: contents, and the slot the body's old box had is the new
    // level's anonymous block around "XX" (box_tree's free list hands out
    // the last slot freed first).
    f.tree.at(contents).style = test_tree.none();
    f.restyled(contents);
    f.tree.at(body).style.white_space_collapse = .preserve;
    f.restyled(body);
    try f.expectWhole();
    // Removed with no box of its own: the level its children were in is the
    // body's, whatever box holds it now.
    f.tree.remove(contents);
    f.removed(body, contents);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "children removed from a display: contents element made display: none in the same batch lose their boxes: its children's level is the one kept for it, not read from its children as they are now" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const contents = try f.tree.element(body, "div", test_tree.contents());
    const a = try f.tree.text(contents, "XX");
    const b = try f.tree.text(contents, "YY");
    _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 4));
    try f.start();
    const full = f.layout.full_passes;
    // Two changes to the body's level (its regeneration's path), then the
    // element hidden: no report's node has the texts among its children.
    f.tree.remove(a);
    f.removed(contents, a);
    f.tree.remove(b);
    f.removed(contents, b);
    f.tree.at(contents).style = test_tree.none();
    f.restyled(contents);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a node moved into an element generated again in the same batch keeps one box and its map entry: a box whose node has a newer one is never linked again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const contents = try f.tree.element(body, "div", test_tree.contents());
    const moved = try f.tree.element(contents, "div", sized(test_tree.block(), null, 3));
    const host = try f.tree.element(body, "div", test_tree.block());
    try f.start();
    const full = f.layout.full_passes;
    // A new child of the host, read first: the host's level, generated again
    // from the source, gives the moved node (in the host by the read) a new
    // box while its last one still stands in the body's level.
    const fresh = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 5) });
    try f.tree.insertBefore(host, fresh, 0);
    f.inserted(host, fresh);
    // The host made again (a structural style change): the body's level,
    // whose reusable boxes include the moved node's last one.
    f.tree.at(host).style.position = .relative;
    f.restyled(host);
    // The move itself.
    f.tree.remove(moved);
    f.removed(contents, moved);
    try f.tree.insertBefore(host, moved, 0);
    f.inserted(host, moved);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a node moved into a parent whose list is read again anyway, which then leaves the document, keeps no box where it was (GitHub #1125)" {
    // What the moved node makes: a box, its children's boxes in its parent's
    // level, or none from now on.
    for ([_]enum { box, contents, hidden }{ .box, .contents, .hidden }) |makes| {
        var f = try Fixture.init();
        defer f.deinit();
        f.marks = true;
        _, const body = try test_tree.page(&f.tree);
        const moved = try f.tree.element(body, "div", if (makes == .contents) test_tree.contents() else sized(test_tree.block(), null, 7));
        _ = try f.tree.element(moved, "div", sized(test_tree.block(), null, 4));
        const around = try f.tree.element(body, "div", test_tree.block());
        const host = try f.tree.element(around, "div", test_tree.block());
        const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
        try f.start();
        const full = f.layout.full_passes;
        // The host's list is read again, which its report says of no child: the
        // layout is not told that the moved node is there now.
        try addRow(&f, host, 3);
        try addRow(&f, host, 3);
        f.tree.remove(moved);
        f.removed(body, moved);
        try f.tree.insertBefore(host, moved, 0);
        f.inserted(host, moved);
        try testing.expectEqual(1, f.held_back);
        if (makes == .hidden) {
            f.tree.at(moved).style = test_tree.none();
            f.restyled(moved);
        }
        // In no document at the read, with everything in it; its box, which
        // still stands then, has its children made first.
        f.tree.remove(host);
        f.removed(around, host);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 0), (try f.rect(after)).y);
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "a box that is in another one now has the baseline that this one asks for, though it changes itself: the last line's in an inline-block, the first one's in a grid in it (GitHub #1276)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const line = try f.tree.element(body, "div", test_tree.block());
    // It stands on the line with its bottom edge.
    _ = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 10, 30));
    const block = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 30, null));
    const passes = try f.tree.element(block, "div", test_tree.contents());
    const text = try f.tree.text(try f.tree.element(passes, "p", test_tree.block()), "XX XX");
    try f.start();
    // Two lines of 10 px, whose baselines are 2 px above their ends.
    try testing.expectEqual(@as(f64, 20), (try f.rect(block)).height);
    try testing.expectEqual(@as(f64, 32), (try f.rect(line)).height);
    f.tree.at(passes).style = test_tree.block();
    f.tree.at(passes).style.display.inner = .grid;
    f.restyled(passes);
    f.tree.at(text).text = "AB AB";
    f.mutated(text, .text);
    try testing.expectEqual(@as(f64, 42), (try f.rect(line)).height);
    try f.expectWhole();
}

test "... and what is in a details element there, whose contents get a new box in the place of the old one, has the baseline that this one asks for (GitHub #1276, #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const line = try f.tree.element(body, "div", test_tree.block());
    _ = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 10, 30));
    const block = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 30, null));
    const passes = try f.tree.element(block, "div", test_tree.contents());
    const details = try f.tree.element(passes, "details", test_tree.block());
    f.tree.at(details).style.details = true;
    f.tree.at(details).style.details_open = true;
    _ = try f.tree.element(details, "summary", test_tree.block());
    _ = try f.tree.text(try f.tree.element(details, "p", test_tree.block()), "XX XX");
    try f.start();
    try testing.expectEqual(@as(f64, 20), (try f.rect(block)).height);
    try testing.expectEqual(@as(f64, 32), (try f.rect(line)).height);
    f.tree.at(passes).style = test_tree.block();
    f.tree.at(passes).style.display.inner = .grid;
    f.restyled(passes);
    const more = try f.tree.element(details, "p", test_tree.block());
    f.inserted(details, more);
    try testing.expectEqual(@as(f64, 42), (try f.rect(line)).height);
    try f.expectWhole();
}

test "the last block in an inline-block puts the baseline on its bottom edge from when it scrolls, and back on its last line when it does no longer, though it is as large as before (GitHub #1439)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const line = try f.tree.element(body, "div", test_tree.block());
    // It stands on the line with its bottom edge.
    _ = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 10, 30));
    const chip = try f.tree.element(line, "span", sized(test_tree.inlineBlock(), 30, null));
    const label = try f.tree.element(try f.tree.element(chip, "div", test_tree.block()), "div", sized(test_tree.block(), null, 15));
    _ = try f.tree.text(label, "XX");
    try f.start();
    const style = &f.tree.at(label).style;
    // The baseline of its text is 7 px above its bottom edge; any line goes 2 px below its own.
    for ([_]struct { platform.LayoutStyle.Overflow, platform.LayoutStyle.BaselineSource, f64 }{
        .{ .visible, .auto, 37 },
        .{ .hidden, .auto, 32 },
        .{ .hidden, .last, 37 },
        .{ .hidden, .auto, 32 },
        .{ .visible, .auto, 37 },
    }) |step| {
        style.overflow_x, style.baseline_source, _ = step;
        style.overflow_y = style.overflow_x;
        f.restyled(label);
        try testing.expectEqual(step[2], (try f.rect(line)).height);
        try f.expectWhole();
    }
}

test "a node that went to another document and came back has the boxes of what is in it then, which nobody told: where it was, elsewhere, or a child of it alone" {
    for ([_]enum { box, contents }{ .box, .contents }) |makes| for ([_]enum { back, last, new_parent, child }{ .back, .last, .new_parent, .child }) |place| {
        var f = try Fixture.init();
        defer f.deinit();
        f.marks = true;
        _, const body = try test_tree.page(&f.tree);
        const away = try f.tree.element(body, "div", if (makes == .contents) test_tree.contents() else test_tree.block());
        const inner = try f.tree.element(away, "div", test_tree.block());
        const deep = try f.tree.element(inner, "div", test_tree.block());
        _ = try f.tree.element(deep, "div", sized(test_tree.block(), null, 3));
        const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
        try f.start();
        const full = f.layout.full_passes;
        f.tree.remove(away);
        f.removed(body, away);
        f.adopted(away);
        // Two levels below it, where no report of the document says anything.
        f.elsewhere = true;
        try addRow(&f, deep, 4);
        f.elsewhere = false;
        const node = if (place == .child) inner else away;
        if (place == .child) f.tree.remove(inner);
        const parent = if (place == .new_parent) try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() }) else body;
        try f.tree.insertBefore(parent, node, if (place == .back or place == .child) after else 0);
        f.inserted(parent, node);
        if (place == .new_parent) {
            try f.tree.insertBefore(body, parent, after);
            f.inserted(body, parent);
        }
        try f.expectWhole();
        try testing.expectEqual(@as(f64, if (place == .last) 0 else 7), (try f.rect(after)).y);
        try testing.expectEqual(@as(f64, 7), (try f.rect(inner)).height);
        // Of what has no box, the whole document is laid out.
        try testing.expectEqual(full + @intFromBool(makes == .contents), f.layout.full_passes);
        // One that has no box here says nothing.
        const other = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
        f.adopted(other);
        try testing.expectEqual(0, f.doc().reports.items.len);
    };
}

test "so it is in a size container whose children are read before what is in it, for one that is elsewhere by now (GitHub #1046, #1125)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.marks = true;
    _, const body = try test_tree.page(&f.tree);
    const container = try f.tree.element(body, "div", sizeContainer(200));
    const away = try f.tree.element(container, "div", test_tree.block());
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    const elsewhere = try f.tree.element(body, "div", test_tree.block());
    var others: [4]u64 = undefined;
    for (&others) |*other| other.* = try f.tree.element(body, "div", test_tree.block());
    try f.start();
    const guest = try f.tree.element(container, "p", sized(test_tree.block(), null, 5));
    f.inserted(container, guest);
    // So many changes lie between that and what follows, that they are not one report.
    for (others) |other| f.restyled(other);
    f.tree.remove(away);
    f.removed(container, away);
    f.adopted(away);
    f.elsewhere = true;
    try addRow(&f, away, 4);
    f.elsewhere = false;
    // In an element that was in no document before.
    const around = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
    try f.tree.insertBefore(around, away, 0);
    f.inserted(around, away);
    try f.tree.insertBefore(container, around, 0);
    f.inserted(container, around);
    f.tree.remove(guest);
    f.removed(container, guest);
    try f.tree.insertBefore(elsewhere, guest, 0);
    f.inserted(elsewhere, guest);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 4), (try f.rect(after)).y);
}

test "a row that came into what went to another document, got a child there and came back alone, in one batch, has the box of that child" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const row = try f.tree.element(body, "div", test_tree.block());
    const away = try f.tree.element(body, "div", test_tree.block());
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    f.tree.remove(row);
    f.removed(body, row);
    try f.tree.insertBefore(away, row, 0);
    f.inserted(away, row);
    f.tree.remove(away);
    f.removed(body, away);
    f.adopted(away);
    f.elsewhere = true;
    try addRow(&f, row, 4);
    f.elsewhere = false;
    f.tree.remove(row);
    try f.tree.insertBefore(body, row, after);
    f.inserted(body, row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 4), (try f.rect(after)).y);
}

test "insertions and removals read together: a box whose node a later report moves is never an insertion's anchor" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const s = try f.tree.element(body, "div", sized(test_tree.block(), null, 3));
    const a = try f.tree.element(body, "div", sized(test_tree.block(), null, 5));
    try f.start();
    const full = f.layout.full_passes;
    // [s, a] -> append c: [s, a, c] -> move s before c: [a, s, c]; one read.
    const c = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 7) });
    try f.tree.insertBefore(body, c, 0);
    f.inserted(body, c);
    f.tree.remove(s);
    f.removed(body, s);
    try f.tree.insertBefore(body, s, c);
    f.inserted(body, s);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 8), (try f.rect(c)).y);
    try testing.expectEqual(full, f.layout.full_passes);
    _ = a;
}

// ---------------------------------------------------------------------------
// Many children of one parent changed in one batch (GitHub #821): each is a
// report, and the parent's level is read from the source once. What box
// generation read (`visits`) counts the times: a childless row is one node.
// ---------------------------------------------------------------------------

const many_rows = 300;

/// A list of `many_rows` childless blocks 2px high under the body, and a block
/// after it, laid out: the ids of the list and of what follows it.
fn rowList(f: *Fixture) !struct { u64, u64 } {
    _, const body = try test_tree.page(&f.tree);
    const list = try f.tree.element(body, "div", test_tree.block());
    for (0..many_rows) |_| _ = try f.tree.element(list, "div", sized(test_tree.block(), null, 2));
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    return .{ list, after };
}

/// `textContent = ''`: every child of `parent` taken out, from the front.
fn clearRows(f: *Fixture, parent: u64) void {
    while (f.tree.at(parent).children.items.len != 0) {
        const row = f.tree.at(parent).children.items[0];
        f.tree.remove(row);
        f.removed(parent, row);
    }
}

/// A new row at the end of `parent`.
fn addRow(f: *Fixture, parent: u64, height: f64) !void {
    const row = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, height) });
    try f.tree.insertBefore(parent, row, 0);
    f.inserted(parent, row);
}

test "a list cleared and filled again between two reads has its level generated once in the pass, and once in the next (GitHub #821)" {
    var f = try Fixture.init();
    defer f.deinit();
    const list, const after = try rowList(&f);
    const full = f.layout.full_passes;
    for ([_]f64{ 3, 4, 5 }) |height| {
        const visits = f.visits();
        clearRows(&f, list);
        for (0..many_rows) |_| try addRow(&f, list, height);
        try f.expectWhole();
        // Each new row read once, of 600 reports.
        try testing.expectEqual(visits + many_rows, f.visits());
        try testing.expectEqual(many_rows * height, (try f.rect(after)).y);
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a list whose rows are put in another order has its level generated once in the pass (GitHub #821)" {
    var f = try Fixture.init();
    defer f.deinit();
    const list, _ = try rowList(&f);
    const first = f.tree.at(list).children.items[0];
    f.tree.at(first).style = sized(test_tree.block(), null, 9);
    f.restyled(first);
    try f.expectWhole();
    const full = f.layout.full_passes;
    const visits = f.visits();
    const layouts = f.doc().tree.layouts;
    // appendChild of each row, the last first, as a sort puts them back: a removal and an insertion each.
    var i: usize = many_rows;
    while (i > 0) {
        i -= 1;
        const row = f.tree.at(list).children.items[i];
        f.tree.remove(row);
        f.removed(list, row);
        try f.tree.insertBefore(list, row, 0);
        f.inserted(list, row);
    }
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(visits + many_rows, f.visits());
    // The rows are the boxes they were: the list and what holds it are laid out, no row.
    try testing.expect(f.doc().tree.layouts - layouts <= 4);
    try testing.expectEqual(@as(f64, (many_rows - 1) * 2), (try f.rect(first)).y);
}

test "a parent whose own box is generated again in the pass has its new children whichever report comes first, and its level is generated twice at most (GitHub #821)" {
    for ([_]usize{ 0, many_rows / 2, many_rows }) |before| {
        var f = try Fixture.init();
        defer f.deinit();
        const list, const after = try rowList(&f);
        const full = f.layout.full_passes;
        const visits = f.visits();
        clearRows(&f, list);
        for (0..before) |_| try addRow(&f, list, 3);
        // The list is made again, in its parent's level, as what holds its floats.
        var style = test_tree.block();
        style.display.inner = .flow_root;
        f.tree.at(list).style = style;
        f.restyled(list);
        for (before..many_rows) |_| try addRow(&f, list, 3);
        f.expectWhole() catch |err| {
            std.debug.print("the list's own report after {d} of its rows'\n", .{before});
            return err;
        };
        try testing.expectEqual(full, f.layout.full_passes);
        // Twice its rows, and once the two boxes of the body's level.
        try testing.expect(f.visits() - visits <= 2 * many_rows + 2);
        try testing.expectEqual(@as(f64, many_rows * 3), (try f.rect(after)).y);
    }
}

test "rows moved between two lists in one batch: each list's level is generated once (GitHub #821)" {
    var f = try Fixture.init();
    defer f.deinit();
    const list, const after = try rowList(&f);
    const body = f.tree.at(list).parent;
    const other = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
    try f.tree.insertBefore(body, other, 0);
    f.inserted(body, other);
    try f.expectWhole();
    const full = f.layout.full_passes;
    const visits = f.visits();
    for (0..many_rows / 2) |_| {
        const row = f.tree.at(list).children.items[0];
        f.tree.remove(row);
        f.removed(list, row);
        try f.tree.insertBefore(other, row, 0);
        f.inserted(other, row);
    }
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(visits + many_rows, f.visits());
    try testing.expectEqual(@as(f64, many_rows), (try f.rect(after)).y);
    try testing.expectEqual(@as(f64, many_rows), (try f.rect(other)).height);
}

test "a row restyled and put into another list in one batch: the two lists are laid out, not the document, and the row is read where it is (GitHub #824)" {
    for ([_]bool{ true, false }) |before| {
        errdefer std.debug.print("restyled {s} its move\n", .{if (before) "before" else "at"});
        var f = try Fixture.init();
        defer f.deinit();
        const list, const after = try rowList(&f);
        const body = f.tree.at(list).parent;
        const other = try f.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
        try f.tree.insertBefore(body, other, 0);
        f.inserted(body, other);
        try f.expectWhole();
        const full = f.layout.full_passes;
        const read = f.layout.rechecks.full;
        const row = f.tree.at(list).children.items[1];
        const beside = f.tree.at(list).children.items[2];
        f.tree.at(row).style = sized(test_tree.block(), null, 7);
        if (before) f.restyled(row);
        f.tree.remove(row);
        f.removed(list, row);
        try f.tree.insertBefore(other, row, 0);
        f.inserted(other, row);
        // Crane reports the style of each element it inserts.
        f.restyled(row);
        f.tree.at(beside).style = sized(test_tree.block(), null, 3);
        f.restyled(beside);
        try testing.expectEqual(@as(f64, (many_rows - 1) * 2 + 1), (try f.rect(after)).y);
        try testing.expectEqual(@as(f64, 7), (try f.rect(other)).height);
        // The one beside it is read for the box it has; the row only where its own report came before its move.
        try testing.expectEqual(read + 1 + @intFromBool(before), f.layout.rechecks.full);
        try testing.expectEqual(full, f.layout.full_passes);
        try f.expectWhole();
    }
}

/// Every `every`th row of `list` given `style`, a report each, the first first.
fn restyleRows(f: *Fixture, list: u64, every: usize, style: LayoutStyle) void {
    for (f.tree.at(list).children.items, 0..) |row, i| if (i % every == 0) {
        f.tree.at(row).style = style;
        f.restyled(row);
    };
}

test "a list hidden row by row, shown again, or made of other boxes has its level generated once in the pass (GitHub #824)" {
    var f = try Fixture.init();
    defer f.deinit();
    const list, const after = try rowList(&f);
    const full = f.layout.full_passes;
    const shown = sized(test_tree.block(), null, 2);
    var floated = sized(test_tree.block(), 1, 2);
    floated.float = .left;
    for ([_]struct { every: usize, style: LayoutStyle, height: f64 }{
        .{ .every = 1, .style = test_tree.none(), .height = 0 },
        .{ .every = 1, .style = shown, .height = many_rows * 2 },
        .{ .every = 2, .style = test_tree.none(), .height = many_rows },
        .{ .every = 2, .style = shown, .height = many_rows * 2 },
        // Out of the flow and back, and in an anonymous block beside the others.
        .{ .every = 3, .style = floated, .height = many_rows * 2 / 3 * 2 },
        .{ .every = 3, .style = sized(test_tree.inlineBlock(), 1, 2), .height = -1 },
        .{ .every = 1, .style = shown, .height = many_rows * 2 },
    }, 0..) |step, i| {
        errdefer std.debug.print("step {d}\n", .{i});
        const visits = f.visits();
        restyleRows(&f, list, step.every, step.style);
        try f.expectWhole();
        // Each row read once, of as many reports.
        try testing.expectEqual(visits + many_rows, f.visits());
        if (step.height >= 0) try testing.expectEqual(step.height, (try f.rect(after)).y);
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

test "rows hidden, shown, put in and taken out in one batch, whichever comes first: the list's level is generated once (GitHub #824)" {
    for (0..4) |first| {
        errdefer std.debug.print("the changes from the {d}. on\n", .{first});
        var f = try Fixture.init();
        defer f.deinit();
        const list, const after = try rowList(&f);
        restyleRows(&f, list, 4, test_tree.none());
        try f.expectWhole();
        const full = f.layout.full_passes;
        const visits = f.visits();
        for (0..4) |k| switch ((first + k) % 4) {
            // One row in four was hidden: shown, and the next one of each four hidden.
            0 => restyleRows(&f, list, 4, sized(test_tree.block(), null, 2)),
            1 => for (f.tree.at(list).children.items, 0..) |row, i| if (i % 4 == 1) {
                f.tree.at(row).style = test_tree.none();
                f.restyled(row);
            },
            2 => for (0..many_rows / 10) |_| {
                const row = f.tree.at(list).children.items[many_rows / 2];
                f.tree.remove(row);
                f.removed(list, row);
            },
            else => for (0..many_rows / 10) |_| try addRow(&f, list, 5),
        };
        try f.expectWhole();
        try testing.expectEqual(full, f.layout.full_passes);
        try testing.expectEqual(visits + many_rows, f.visits());
        _ = after;
    }
}

test "a value the rows inherit that makes other boxes of them, and attributes that do: their level is generated once (GitHub #824)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const list = try f.tree.element(body, "div", test_tree.block());
    for (0..many_rows) |i| {
        const row = try f.tree.element(list, if (i % 2 == 0) "div" else "img", sized(test_tree.block(), 10, null));
        if (i % 2 == 0) _ = try f.tree.text(row, "X  X");
    }
    try f.start();
    const full = f.layout.full_passes;
    // One report: the children's styles read a value the list has.
    var visits = f.visits();
    for (f.tree.at(list).children.items) |row| f.tree.at(row).style.white_space_collapse = .preserve;
    _ = f.layout.invalidate(TestTree.document, .{ .id = list }, .inherited, .none);
    try f.expectWhole();
    // Each row, and the text of each other one.
    try testing.expectEqual(visits + many_rows + many_rows / 2, f.visits());
    // Every image loaded: each says that its natural size moved.
    visits = f.visits();
    for (f.tree.at(list).children.items, 0..) |row, i| if (i % 2 == 1) {
        f.tree.setNatural(row, .{ .has_width = true, .has_height = true, .width = 7, .height = 9 });
        f.mutated(row, .attribute);
    };
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(visits + many_rows, f.visits());
}

test "a level made again for a changed style asks the source for no child's parent, one made for a child list for each child's once (GitHub #821)" {
    var f = try Fixture.init();
    defer f.deinit();
    const list, const after = try rowList(&f);
    const row = f.tree.at(list).children.items[many_rows / 2];
    for ([_]LayoutStyle{ test_tree.none(), sized(test_tree.block(), null, 2) }) |style| {
        f.tree.at(row).style = style;
        f.restyled(row);
        const asked = f.tree.parents_asked;
        _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
        // A row with no box asks for its own.
        try testing.expect(f.tree.parents_asked - asked <= 1);
        try f.expectWhole();
    }
    for ([_]usize{ 0, many_rows / 2 }) |at| {
        const gone = f.tree.at(list).children.items[at];
        f.tree.remove(gone);
        f.removed(list, gone);
    }
    const asked = f.tree.parents_asked;
    _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
    try testing.expect(f.tree.parents_asked - asked <= many_rows);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, (many_rows - 2) * 2), (try f.rect(after)).y);
}

// ---------------------------------------------------------------------------
// More changes in one batch than the layout keeps reports for. Crane resolves
// a style when the layout reads it, and reports that its children inherit
// another one: the list of reports grows while a pass reads it, and can pass
// its limit there.
// ---------------------------------------------------------------------------

/// So many rows that two reports of each are kept, and not one more of each.
const many_changes = 400;

/// Rows 2px high in as many lists under the body, each in a parent of its own
/// when `alone`, and a block after the lists: laid out, its source reporting
/// what it resolves. The rows, and what follows them.
fn changingRows(f: *Fixture, lists: usize, alone: bool) !struct { [many_changes]u64, u64 } {
    _, const body = try test_tree.page(&f.tree);
    var rows: [many_changes]u64 = undefined;
    var list: u64 = 0;
    for (&rows, 0..) |*row, i| {
        if (i % (many_changes / lists) == 0) list = try f.tree.element(body, "div", test_tree.block());
        const parent = if (alone) try f.tree.element(list, "div", test_tree.block()) else list;
        row.* = try f.tree.element(parent, "div", sized(test_tree.block(), null, 2));
    }
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    f.reportWhatResolves();
    try f.start();
    return .{ rows, after };
}

/// Every row given `style`, with the two reports Crane makes of
/// `row.style.display = ..`: fewer than are kept, and more with one of each
/// row's while it is read.
fn changeRows(f: *Fixture, rows: []const u64, style: LayoutStyle) !void {
    for (rows) |row| {
        f.tree.at(row).style = style;
        f.mutated(row, .attribute);
        f.restyled(row);
    }
    const reports = f.doc().reports.items.len;
    try testing.expectEqual(2 * rows.len, reports);
    try testing.expect(reports < f.doc().reportLimit() and reports + rows.len > f.doc().reportLimit());
}

test "more changes than the layout keeps reports for, the last of them reported while the pass reads the others: the whole document is laid out, and none is lost (GitHub #844)" {
    for ([_]struct { lists: usize, alone: bool }{ .{ .lists = 1, .alone = false }, .{ .lists = 2, .alone = false }, .{ .lists = 2, .alone = true } }) |of| {
        errdefer std.debug.print("{d} lists, a parent for each row: {}\n", .{ of.lists, of.alone });
        var f = try Fixture.init();
        defer f.deinit();
        const rows, const after = try changingRows(&f, of.lists, of.alone);
        for ([_]struct { LayoutStyle, f64 }{ .{ test_tree.none(), 0 }, .{ sized(test_tree.block(), null, 2), 2 }, .{ sized(test_tree.block(), null, 3), 3 } }) |change| {
            const style, const height = change;
            const outgrown = f.layout.outgrown_passes;
            const full = f.layout.full_passes;
            try changeRows(&f, &rows, style);
            try f.expectWhole();
            try testing.expectEqual(many_changes * height, (try f.rect(after)).y);
            try testing.expectEqual(outgrown + 1, f.layout.outgrown_passes);
            try testing.expectEqual(full + 1, f.layout.full_passes);
        }
    }
}

test "a pass that learns that a report was not kept reads no further row and makes no level (GitHub #824, #844)" {
    var f = try Fixture.init();
    defer f.deinit();
    const rows, _ = try changingRows(&f, 1, false);
    // What a whole layout reads, of styles and of nodes.
    const styles = f.tree.styles_read;
    const visits = f.visits();
    const full = f.layout.full_passes;
    try changeRows(&f, &rows, test_tree.none());
    const kept = f.doc().reportLimit() - f.doc().reports.items.len;
    _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
    try testing.expectEqual(full + 1, f.layout.full_passes);
    errdefer std.debug.print("{d} styles read beside the whole layout's {d}, {d} reports fitted; {d} nodes visited, {d} by a whole layout\n", .{ f.tree.styles_read - 2 * styles, styles, kept, f.visits() - visits, visits });
    try testing.expect(f.tree.styles_read - styles <= styles + kept + 1);
    try testing.expectEqual(2 * visits, f.visits());
}

// ---------------------------------------------------------------------------
// What the styles of many changed rows cost a pass (GitHub #847). The source
// answers one by copying it out, and the layout finds the kept style equal to
// it by a hash of all of its values: a row's is asked for once, and one that
// the source says is another row's is not asked for at all.
// ---------------------------------------------------------------------------

test "a changed row's style is read once in the pass, for its report and for its box, and once for all the rows that have it where the source numbers its styles (GitHub #847)" {
    const shown = sized(test_tree.block(), null, 2);
    var floated = sized(test_tree.block(), 1, 2);
    floated.float = .left;
    const changed = many_rows / 2;
    for ([_]bool{ false, true }) |numbers| {
        var f = try Fixture.init();
        defer f.deinit();
        f.tree.numbers = numbers;
        // With them, the source also says that the rows' children inherit
        // another style, as Crane's can.
        if (numbers) f.reportWhatResolves();
        const list, const after = try rowList(&f);
        const full = f.layout.full_passes;
        for ([_]struct { LayoutStyle, f64 }{
            .{ test_tree.none(), changed * 2 },
            .{ shown, many_rows * 2 },
            // The same box with another height, one out of the flow, and one
            // in an anonymous block beside the others.
            .{ sized(test_tree.block(), null, 3), changed * (2 + 3) },
            .{ floated, changed * 2 },
            .{ sized(test_tree.inlineBlock(), 1, 2), -1 },
            .{ shown, many_rows * 2 },
        }, 0..) |step, i| {
            errdefer std.debug.print("step {d}, a source that numbers its styles: {}\n", .{ i, numbers });
            const style, const height = step;
            restyleRows(&f, list, 2, style);
            const read = f.tree.styles_read;
            _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
            try testing.expectEqual(@as(u64, if (numbers) 1 else changed), f.tree.styles_read - read);
            try f.expectWhole();
            if (height >= 0) try testing.expectEqual(height, (try f.rect(after)).y);
        }
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "a whole layout reads each style once, however many elements have it, where the source numbers its styles (GitHub #847)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.numbers = true;
    _ = try rowList(&f);
    // What the html, the body and the list have; the rows; what follows them.
    try testing.expectEqual(@as(u64, 3), f.tree.styles_read);
    try f.expectWhole();
}

test "a pass that runs out of memory at any of its allocations keeps no reference on a style it read (GitHub #847)" {
    for ([_]bool{ false, true }) |numbers| {
        var at: usize = 0;
        while (true) : (at += 1) {
            errdefer std.debug.print("allocation {d} of the pass, a source that numbers its styles: {}\n", .{ at, numbers });
            var failing: testing.FailingAllocator = .init(testing.allocator, .{});
            var f = try Fixture.init();
            defer f.deinit();
            f.layout.allocator = failing.allocator();
            f.tree.numbers = numbers;
            f.reportWhatResolves();
            _, const body = try test_tree.page(&f.tree);
            var rows: [12]u64 = undefined;
            for (&rows) |*row| row.* = try f.tree.element(body, "div", sized(test_tree.block(), null, 2));
            try f.start();
            // Hidden, wider, and beside the others in an anonymous block.
            for (rows, 0..) |row, i| {
                f.tree.at(row).style = switch (i % 4) {
                    0 => test_tree.none(),
                    1 => sized(test_tree.block(), 5, 2),
                    2 => sized(test_tree.inlineBlock(), 3, 2),
                    else => continue,
                };
                f.restyled(row);
            }
            // What the pass works in comes from the allocator too, not from
            // what the first one left it.
            _ = f.doc().scratch.reset(.free_all);
            failing.fail_index = failing.alloc_index + at;
            _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
            failing.fail_index = std.math.maxInt(usize);
            const kept = f.doc().revision != null;
            if (!kept) try testing.expectEqual(@as(usize, 0), f.doc().tree.styles.count());
            try f.expectWhole();
            if (!failing.has_induced_failure) break;
        }
        try testing.expect(at > 5);
    }
}

test "a space between two elements is a space without another look at any text: each is read once for its lines (GitHub #2257)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    // <p><span>X</span> <span>X</span> <span>X</span></p>
    var words: [3]u64 = undefined;
    for (&words, 0..) |*word, i| {
        if (i != 0) _ = try f.tree.text(p, " ");
        word.* = try f.tree.text(try f.tree.element(p, "span", test_tree.inlineBox()), "X");
    }
    try f.start();
    for ([_]struct { []const u8, u64 }{
        // The one that changed, as the pass hears of it, and the five texts for the lines.
        .{ "XX", 1 + 5 },
        // Between it and an ideograph a space is one as well: it is no end of a line.
        .{ "\u{4E00}", 1 + 5 },
    }) |case| {
        f.tree.at(words[1]).text = case[0];
        const before = f.tree.texts_read;
        f.mutated(words[1], .text);
        _ = try f.rect(p);
        try testing.expectEqual(case[1], f.tree.texts_read - before);
        try f.expectWhole();
    }
}

test "a list cleared and filled again takes the places its old boxes had: the tree's lists hold one generation of them, not two (GitHub #821)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const list = try f.tree.element(body, "div", test_tree.block());
    const fill = struct {
        fn run(fixture: *Fixture, parent: u64) !void {
            for (0..many_rows) |_| {
                const row = try fixture.tree.create(.{ .kind = .element, .name = "div", .style = test_tree.block() });
                _ = try fixture.tree.text(row, "XX XX");
                try fixture.tree.insertBefore(parent, row, 0);
                fixture.inserted(parent, row);
            }
        }
    }.run;
    try fill(&f, list);
    try f.start();
    const full = f.layout.full_passes;
    const tree = &f.doc().tree;
    // A list this short is worth no compacting; a page's is.
    tree.compact_at = 1;
    const boxes = tree.boxes.items.len;
    const nodes = tree.by_node.count();
    const fragments = tree.fragments.items.len;
    for (0..3) |_| {
        clearRows(&f, list);
        try fill(&f, list);
        try f.expectWhole();
        try testing.expectEqual(boxes, tree.boxes.items.len);
        try testing.expectEqual(nodes, tree.by_node.count());
        try testing.expectEqual(fragments, tree.fragments.items.len);
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

/// How a node moved into a level another report generates first makes no
/// box there (GitHub #671): the cases of box_tree.Builder.childOf.
const NoBox = enum { contents, none, outside_marker, no_style };

/// `x` (with a child, and for `.outside_marker` an inside ::marker before
/// it) under `a` under the body: what the #671 tests start from, laid out.
/// Its ids: body, a, x, the marker (0 for none), the child.
fn noBoxPage(f: *Fixture, case: NoBox) !struct { u64, u64, u64, u64, u64 } {
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", sized(test_tree.block(), null, 3));
    const x = try f.tree.element(a, "div", test_tree.block());
    var inside = test_tree.inlineBox();
    inside.list_style_position = .inside;
    const marker = if (case == .outside_marker) try f.tree.pseudo(x, .marker, "X", inside) else 0;
    const child = try f.tree.element(x, "div", sized(test_tree.block(), null, 7));
    try f.start();
    return .{ body, a, x, marker, child };
}

/// `x` (or its ::marker) made to make no box as `case` says.
fn makeNoBox(f: *Fixture, case: NoBox, x: u64, marker: u64) void {
    switch (case) {
        .contents => f.tree.at(x).style = test_tree.contents(),
        .none => f.tree.at(x).style = test_tree.none(),
        .outside_marker => f.tree.at(marker).style.list_style_position = .outside,
        .no_style => f.tree.at(x).has_style = false,
    }
}

test "a node made to make no box and moved into a level an earlier report generates again, in one batch: its style report reads it where it is now, never the box it left behind (GitHub #671: display: contents, display: none, an outside ::marker, no style)" {
    for ([_]NoBox{ .contents, .none, .outside_marker, .no_style }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const body, const a, const x, const marker, const child = try noBoxPage(&f, case);
        const full = f.layout.full_passes;
        // A new child of the body: with the move below, the batch changes the
        // body's level twice, so its first report generates that level again
        // from the source - which meets x where it is by the read, making no
        // box for it (or, for the marker, a new box for x with none for its
        // ::marker), its style read.
        const n = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 5) });
        try f.tree.insertBefore(body, n, 0);
        f.inserted(body, n);
        // x restyled before it moves: its report is read after that
        // regeneration answered its style, and before the report of its
        // leaving a, whose level still holds the box it had.
        makeNoBox(&f, case, x, marker);
        f.restyled(x);
        f.tree.remove(x);
        f.removed(a, x);
        try f.tree.insertBefore(body, x, 0);
        f.inserted(body, x);
        f.restyled(x);
        f.expectWhole() catch |err| {
            std.debug.print("case {t}\n", .{case});
            return err;
        };
        try testing.expectEqual(full, f.layout.full_passes);
        switch (case) {
            // Its child in the body's level, after a (3) and the new child (5).
            .contents, .outside_marker => try testing.expectEqual(@as(f64, 8), (try f.rect(child)).y),
            .none, .no_style => try testing.expectError(error.NoBox, f.rect(child)),
        }
    }
}

test "the box generator keeps no map entry for a node it reads where it makes no box: a box the map named for it, in a level it left, is not its box (GitHub #671: display: contents, display: none, an outside ::marker, no style)" {
    for ([_]NoBox{ .contents, .none, .outside_marker, .no_style }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const body, _, const x, const marker, _ = try noBoxPage(&f, case);
        const tree = &f.doc().tree;
        // What reads as making no box: x, or (for the marker case) x's
        // ::marker under the new box x gets.
        const read: platform.LayoutNode = .{ .id = if (case == .outside_marker) marker else x };
        try testing.expect(tree.of(read) != null);
        makeNoBox(&f, case, x, marker);
        f.tree.remove(x);
        try f.tree.insertBefore(body, x, 0);
        // The body's level generated again meets x where it is now.
        var scratch = std.heap.ArenaAllocator.init(testing.allocator);
        defer scratch.deinit();
        const src = f.tree.source();
        var builder: root.box_tree.Builder = .{
            .allocator = testing.allocator,
            .reader = .{ .source = &src, .scratch = scratch.allocator() },
            .tree = tree,
        };
        const body_box = tree.of(.{ .id = body }).?;
        try builder.childOf(body_box, .{ .id = x }, tree.get(body_box).style);
        if (tree.of(read)) |left| {
            std.debug.print("case {t}: the map still names box [{d}] for node {d}\n", .{ case, left, read.id });
            return error.TestUnexpectedResult;
        }
    }
    // And a Text node moved into the body, empty now: no box either.
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", test_tree.block());
    const text = try f.tree.text(a, "XX");
    try f.start();
    const tree = &f.doc().tree;
    try testing.expect(tree.of(.{ .id = text }) != null);
    f.tree.at(text).text = "";
    f.tree.remove(text);
    try f.tree.insertBefore(body, text, 0);
    var scratch = std.heap.ArenaAllocator.init(testing.allocator);
    defer scratch.deinit();
    const src = f.tree.source();
    var builder: root.box_tree.Builder = .{
        .allocator = testing.allocator,
        .reader = .{ .source = &src, .scratch = scratch.allocator() },
        .tree = tree,
    };
    const body_box = tree.of(.{ .id = body }).?;
    try builder.childOf(body_box, .{ .id = text }, tree.get(body_box).style);
    try testing.expectEqual(@as(?root.box_tree.Index, null), tree.of(.{ .id = text }));
}

test "a float's width change lays out its formatting context: the lines beside it move" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var container_style = sized(test_tree.block(), 200, null);
    container_style.overflow_x = .hidden;
    container_style.overflow_y = .hidden;
    const container = try f.tree.element(body, "div", container_style);
    var float_style = sized(test_tree.block(), 50, 30);
    float_style.float = .left;
    const float = try f.tree.element(container, "div", float_style);
    const p = try f.tree.element(container, "p", test_tree.block());
    const text = try f.tree.text(p, "XXXX XXXX XXXX");
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 50), (try f.rect(text)).x);
    f.tree.at(float).style.width = LayoutLength.fixed(80);
    f.restyled(float);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(@as(f64, 80), (try f.rect(text)).x);
}

test "a block beside a float that starts a formatting context of its own narrows to the band beside the float (CSS 2 9.5)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var container_style = sized(test_tree.block(), 200, null);
    container_style.overflow_x = .hidden;
    container_style.overflow_y = .hidden;
    const container = try f.tree.element(body, "div", container_style);
    var float_style = sized(test_tree.block(), 50, 30);
    float_style.float = .left;
    _ = try f.tree.element(container, "div", float_style);
    const beside = try f.tree.element(container, "div", sized(test_tree.block(), null, 10));
    try f.start();
    try testing.expectEqual(@as(f64, 200), (try f.rect(beside)).width);
    f.tree.at(beside).style.overflow_x = .hidden;
    f.tree.at(beside).style.overflow_y = .hidden;
    f.restyled(beside);
    try f.expectWhole();
    const rect = try f.rect(beside);
    try testing.expectEqual(@as(f64, 50), rect.x);
    try testing.expectEqual(@as(f64, 150), rect.width);
}

/// `parent` gets two floats on the left, the lower one wider, and a box beside them with a formatting context of its own.
fn betweenTwo(f: *Fixture, parent: u64, widths: [2]f64) !struct { upper: u64, lower: u64, beside: u64 } {
    var upper = sized(test_tree.block(), widths[0], 20);
    upper.float = .left;
    var lower = sized(test_tree.block(), widths[1], 50);
    lower.float = .left;
    lower.clear = .left;
    var beside = test_tree.block();
    beside.overflow_x = .hidden;
    beside.overflow_y = .hidden;
    return .{ .upper = try f.tree.element(parent, "div", upper), .lower = try f.tree.element(parent, "div", lower), .beside = try f.tree.element(parent, "div", beside) };
}

test "a scroll box that takes no room while the cell that it is in is measured is not held to have the height there that it had beside a float (GitHub #2213)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    // (What was too high for a room is kept in a document with one of these.)
    _ = try f.tree.element(body, "div", sizeContainer(300));
    var style = sized(test_tree.block(), 100, 1);
    style.display = .{ .outer = .block, .inner = .table };
    const table = try f.tree.element(body, "div", style);
    style = sized(test_tree.block(), 50, 40);
    style.float = .left;
    _ = try f.tree.element(table, "div", style);
    // Its margin takes it above the float, where there is room for it as long as it has no height.
    style = sized(test_tree.block(), 80, null);
    style.height = platform.LayoutLength.percentage(100);
    style.overflow_x = .auto;
    style.overflow_y = .auto;
    style.margin[0] = platform.LayoutLength.fixed(-1);
    style.margin[2] = platform.LayoutLength.fixed(7);
    const scrolls = try f.tree.element(table, "div", style);
    _ = try f.tree.element(scrolls, "div", sized(test_tree.block(), null, 20));
    const last = try f.tree.element(table, "div", test_tree.block());
    try f.start();
    const high = (try f.rect(table)).height;
    const at = (try f.rect(scrolls)).y;
    // The table and its cell are laid out again, and nothing in the box.
    f.inserted(last, try f.tree.element(last, "div", sized(test_tree.block(), null, 0)));
    try f.expectWhole();
    try testing.expectEqual(high, (try f.rect(table)).height);
    try testing.expectEqual(at, (try f.rect(scrolls)).y);
}

test "a box that was too high for its room beside a float when its container was measured is not held to be so high in that one's own height, whatever else is on the page (GitHub #2213)" {
    for ([_]bool{ false, true }) |has_container| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        if (has_container) _ = try f.tree.element(body, "div", sizeContainer(300));
        var style = sized(test_tree.block(), 160, 40);
        style.display.inner = .flex;
        style.flex_direction = .column;
        const container = try f.tree.element(body, "div", style);
        style = test_tree.block();
        style.flex_grow = 1;
        style.min_height = platform.LayoutLength.fixed(0);
        const item = try f.tree.element(container, "div", style);
        for ([_]f64{ 50, 100 }) |width| {
            style = sized(test_tree.block(), width, 50);
            style.float = .left;
            style.clear = .left;
            _ = try f.tree.element(item, "div", style);
        }
        // As high as its contents while nobody knows how high the item is, and 20 then.
        style = test_tree.block();
        style.height = platform.LayoutLength.percentage(50);
        style.overflow_x = .hidden;
        style.overflow_y = .hidden;
        const half = try f.tree.element(item, "div", style);
        _ = try f.tree.element(half, "div", sized(test_tree.block(), null, 100));
        try f.start();
        const at = try f.rect(half);
        try testing.expectEqual([3]f64{ 50, 110, 20 }, [3]f64{ at.x, at.width, at.height });
    }
}

test "a fuzz round that once differed (version 51): a scroll box beside a float, with a height in percent, in a cell that was measured after it was laid out (GitHub #2213)" {
    try fuzzRoundWith(0x4cc51246e3ed02ae, 51, .{ .marks = true, .changes = 40 });
}

test "a box beside two floats, too high for the room beside the upper one, is laid out again where it or that room is another one, and not for a word in a float (GitHub #1819)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var holds = sized(test_tree.block(), 400, null);
    holds.overflow_x = .hidden;
    holds.overflow_y = .hidden;
    const container = try f.tree.element(body, "div", holds);
    const all = try betweenTwo(&f, container, .{ 100, 200 });
    const word = try f.tree.text(all.lower, "XX");
    var texts: [40]u64 = undefined;
    for (&texts) |*text| text.* = try f.tree.text(try f.tree.element(all.beside, "p", test_tree.block()), "XX XX XX");
    try f.start();
    try testing.expectEqual(@as(f64, 200), (try f.rect(all.beside)).x);
    // It is offered the wider room first, and nobody lays it out in that again to see that it is too high.
    f.tree.at(word).text = "XY";
    try testing.expect(try laidOutBy(&f, word, .text) <= 4);
    // Another room beside the lower one: it is laid out in that alone.
    f.tree.at(all.lower).style.width = LayoutLength.fixed(250);
    try testing.expect(try laidOutBy(&f, all.lower, .style) <= 50);
    try testing.expectEqual(@as(f64, 250), (try f.rect(all.beside)).x);
    // Another one beside the upper one, in which nobody knows how high it is.
    f.tree.at(all.upper).style.width = LayoutLength.fixed(370);
    _ = try laidOutBy(&f, all.upper, .style);
    try testing.expectEqual(@as(f64, 370), (try f.rect(all.beside)).x);
    f.tree.at(all.upper).style.width = LayoutLength.fixed(100);
    _ = try laidOutBy(&f, all.upper, .style);
    // Lower, and it has room above the lower float; higher again, and it has not.
    var shown = f.tree.at(all.beside).style;
    f.tree.at(all.beside).style.height = LayoutLength.fixed(20);
    _ = try laidOutBy(&f, all.beside, .style);
    try testing.expectEqual(@as(f64, 100), (try f.rect(all.beside)).x);
    f.tree.at(all.beside).style = shown;
    _ = try laidOutBy(&f, all.beside, .style);
    try testing.expectEqual(@as(f64, 250), (try f.rect(all.beside)).x);
    // Without the lower float, and with it.
    shown = f.tree.at(all.lower).style;
    f.tree.at(all.lower).style.display.box = .none;
    f.restyled(all.lower);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(all.beside)).x);
    f.tree.at(texts[7]).text = "XX XX XX XX XX XX XX XX XX XX XX XX XX XX";
    f.mutated(texts[7], .text);
    try f.expectWhole();
    f.tree.at(all.lower).style = shown;
    f.restyled(all.lower);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 250), (try f.rect(all.beside)).x);
}

test "boxes in one another that stand beside two floats each cost each level as many layouts as the next, however deep (GitHub #1819)" {
    var counts: [3]u64 = undefined;
    for ([_]usize{ 10, 20, 40 }, &counts) |deep, *count| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var at = body;
        // (No two of them are as wide as another, so that no answer is one of before.)
        for (0..deep) |i| at = (try betweenTwo(&f, at, .{ 1 + 0.37 * @as(f64, @floatFromInt(i)), 3 + 0.71 * @as(f64, @floatFromInt(i)) })).beside;
        _ = try f.tree.text(at, "X XX XXX");
        try f.start();
        count.* = f.doc().tree.layouts;
    }
    // Sixteen times each, with its two floats, but for the first few.
    if (2 * (counts[1] - counts[0]) == counts[2] - counts[1] and counts[2] - counts[1] <= 20 * 16 * 3) return;
    std.debug.print("10, 20 and 40 deep: {any}\n", .{counts});
    return error.TestUnexpectedResult;
}

test "display: none to block generates the element's boxes; back to none frees them" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const hidden = try f.tree.element(body, "div", sized(test_tree.none(), null, 10));
    const inner = try f.tree.element(hidden, "span", test_tree.inlineBox());
    _ = try f.tree.text(inner, "XX");
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 0), (try f.rect(after)).y);
    f.tree.at(hidden).style = sized(test_tree.block(), null, 10);
    f.restyled(hidden);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(after)).y);
    f.tree.at(hidden).style = sized(test_tree.none(), null, 10);
    f.restyled(hidden);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(after)).y);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a text is named at a point where the element around it has no box, and not where that has one, whatever others have or had (GitHub #1271)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const link = try f.tree.element(body, "a", test_tree.contents());
    const in_link = try f.tree.text(link, "XX");
    const other = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    _ = try f.tree.text(other, "XX");
    try f.start();
    const at_link: platform.Point = .{ .x = 5, .y = 5 };
    const Named = struct {
        fn at(fixture: *Fixture, point: platform.Point) !u64 {
            const hits = try fixture.layout.hitTest(TestTree.document, point, .all, testing.allocator);
            defer testing.allocator.free(hits);
            return if (hits.len == 0) 0 else hits[0].id;
        }
    };
    try testing.expectEqual(in_link, try Named.at(&f, at_link));
    try testing.expectEqual(other, try Named.at(&f, .{ .x = 5, .y = (try f.rect(other)).y + 5 }));
    // The link has a box now, and nothing in the page is without one.
    f.tree.at(link).style = test_tree.inlineBox();
    f.restyled(link);
    try testing.expectEqual(link, try Named.at(&f, at_link));
    f.points = .{ at_link, .{ .x = -1, .y = 0 }, .{ .x = -1, .y = 0 } };
    try f.expectWhole();
}

test "a block in an inline box follows the block container around them: its direction, its width and its lines" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 200, null));
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    const block = try f.tree.element(span, "div", sized(test_tree.block(), 50, 10));
    // Beside another block, the span is in an anonymous one.
    const q = try f.tree.element(body, "div", sized(test_tree.block(), 200, null));
    _ = try f.tree.element(q, "div", sized(test_tree.block(), null, 5));
    const other_span = try f.tree.element(q, "span", test_tree.inlineBox());
    const other = try f.tree.element(other_span, "div", sized(test_tree.block(), 50, 10));
    try f.start();
    const full = f.layout.full_passes;
    for ([_]u64{ p, q }, [_]u64{ block, other }) |container, inner| {
        try testing.expectEqual(@as(f64, 0), (try f.rect(inner)).x);
        f.tree.at(container).style.direction = .rtl;
        f.restyled(container);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 150), (try f.rect(inner)).x);
        f.tree.at(container).style.width = LayoutLength.fixed(120);
        f.restyled(container);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 70), (try f.rect(inner)).x);
    }
    // An edge of the span makes a line before the block, and lets it go again.
    const y = (try f.rect(block)).y;
    f.tree.at(span).style.padding[3] = LayoutLength.fixed(3);
    f.restyled(span);
    try f.expectWhole();
    try testing.expect((try f.rect(block)).y > y);
    f.tree.at(span).style.padding[3] = LayoutLength.fixed(0);
    f.restyled(span);
    try f.expectWhole();
    try testing.expectEqual(y, (try f.rect(block)).y);
    // What the block gives the lines after it.
    f.tree.at(block).style.margin[2] = LayoutLength.fixed(7);
    f.restyled(block);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a block in an inline box follows the block that comes to be around them, and goes: a display: contents element" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", sized(test_tree.block(), 200, null));
    f.tree.at(outer).style.direction = .rtl;
    const holder = try f.tree.element(outer, "div", test_tree.contents());
    const span = try f.tree.element(holder, "span", test_tree.inlineBox());
    const bold = try f.tree.element(span, "b", test_tree.inlineBox());
    const block = try f.tree.element(bold, "div", sized(test_tree.block(), 50, 10));
    // Beside another block, the span is in an anonymous one, which each change makes again.
    const other = try f.tree.element(outer, "div", test_tree.contents());
    _ = try f.tree.element(other, "div", sized(test_tree.block(), null, 5));
    const other_span = try f.tree.element(other, "span", test_tree.inlineBox());
    const inner = try f.tree.element(other_span, "div", sized(test_tree.block(), 50, 10));
    try f.start();
    const full = f.layout.full_passes;
    for (0..2) |_| {
        try testing.expectEqual(@as(f64, 150), (try f.rect(block)).x);
        try testing.expectEqual(@as(f64, 150), (try f.rect(inner)).x);
        // As wide, and of the other direction: nothing that the blocks were offered is another.
        for ([_]u64{ holder, other }) |around| {
            f.tree.at(around).style = test_tree.block();
            f.restyled(around);
            try f.expectWhole();
        }
        try testing.expectEqual(@as(f64, 0), (try f.rect(block)).x);
        try testing.expectEqual(@as(f64, 0), (try f.rect(inner)).x);
        for ([_]u64{ holder, other }) |around| {
            f.tree.at(around).style = test_tree.contents();
            f.restyled(around);
            try f.expectWhole();
        }
    }
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a block in an inline box stands where that says that the blocks in it do: in the middle, at one end, or nowhere, from each time that it says so (GitHub #1489)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", sized(test_tree.block(), 200, null));
    const span = try f.tree.element(outer, "span", test_tree.inlineBox());
    const block = try f.tree.element(span, "div", sized(test_tree.block(), 50, 10));
    // One in a box that is no block's: its own says it.
    const holder = try f.tree.element(outer, "div", test_tree.contents());
    const inner = try f.tree.element(holder, "div", sized(test_tree.block(), 50, 10));
    // And one that is in the span as well, further in.
    const bold = try f.tree.element(span, "b", test_tree.inlineBox());
    const further = try f.tree.element(bold, "div", sized(test_tree.block(), 50, 10));
    try f.start();
    const full = f.layout.full_passes;
    const Step = struct { aligns: bool, to: LayoutStyle.TextAlign, x: f64 };
    for ([_]Step{ .{ .aligns = true, .to = .center, .x = 75 }, .{ .aligns = true, .to = .right, .x = 150 }, .{ .aligns = false, .to = .right, .x = 0 }, .{ .aligns = true, .to = .center, .x = 75 }, .{ .aligns = true, .to = .left, .x = 0 } }) |step| {
        for ([_]u64{ span, holder }) |around| {
            f.tree.at(around).style.aligns_blocks = step.aligns;
            f.tree.at(around).style.text_align = step.to;
            f.restyled(around);
            try f.expectWhole();
        }
        try testing.expectEqual(step.x, (try f.rect(block)).x);
        try testing.expectEqual(@as(f64, 0), (try f.rect(inner)).x);
        try testing.expectEqual(@as(f64, 0), (try f.rect(further)).x);
    }
    // The element that has no box gets one, which aligns what is in it, and goes again.
    f.tree.at(holder).style = test_tree.inlineBox();
    f.tree.at(holder).style.aligns_blocks = true;
    f.tree.at(holder).style.text_align = .center;
    f.restyled(holder);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 75), (try f.rect(inner)).x);
    f.tree.at(holder).style = test_tree.contents();
    f.restyled(holder);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(inner)).x);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a block inserted into an inline box stands among its lines, and goes again" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    _ = try f.tree.text(p, "XX ");
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "YY");
    _ = try f.tree.text(p, " ZZ");
    try f.start();
    const full = f.layout.full_passes;
    const block = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), null, 10) });
    try f.tree.insertBefore(span, block, 0);
    f.mutated(span, .tree);
    try f.expectWhole();
    // And out again.
    f.tree.remove(block);
    f.mutated(span, .tree);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a display: contents element's children are its parent's: a change to them regenerates that level" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const contents = try f.tree.element(body, "div", test_tree.contents());
    const a = try f.tree.element(contents, "div", sized(test_tree.block(), null, 10));
    const text = try f.tree.text(contents, "XX");
    try f.start();
    const full = f.layout.full_passes;
    f.tree.at(text).text = "";
    f.mutated(text, .text);
    try f.expectWhole();
    f.tree.at(text).text = "XXX";
    f.mutated(text, .text);
    try f.expectWhole();
    f.tree.remove(a);
    f.mutated(contents, .tree);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "an absolutely positioned box follows its containing block; a fixed one stays where the viewport puts it" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const top = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    var cb_style = sized(test_tree.block(), null, 50);
    cb_style.position = .relative;
    const cb = try f.tree.element(body, "div", cb_style);
    var abs_style = sized(test_tree.block(), 10, 10);
    abs_style.position = .absolute;
    abs_style.inset[2] = LayoutLength.fixed(0);
    abs_style.inset[3] = LayoutLength.fixed(5);
    const abs = try f.tree.element(cb, "div", abs_style);
    var fixed_style = sized(test_tree.block(), 10, 10);
    fixed_style.position = .fixed;
    fixed_style.inset[0] = LayoutLength.fixed(100);
    const fixed = try f.tree.element(cb, "div", fixed_style);
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 50), (try f.rect(abs)).y);
    f.tree.at(top).style.height = LayoutLength.fixed(30);
    f.restyled(top);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 70), (try f.rect(abs)).y);
    try testing.expectEqual(@as(f64, 100), (try f.rect(fixed)).y);
    f.tree.at(cb).style.height = LayoutLength.fixed(80);
    f.restyled(cb);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(abs)).y);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "an html element that is absolutely positioned is laid out again with what is in it, and for its own margin" {
    for ([_]LayoutStyle.Position{ .absolute, .fixed }) |position| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(html).style.position = position;
        const box = try f.tree.element(body, "div", sized(test_tree.block(), 300, 50));
        // One in it that is placed after it, by the size that it has then.
        var corner = sized(test_tree.block(), 10, 10);
        corner.position = .absolute;
        corner.inset[1] = LayoutLength.fixed(0);
        corner.inset[2] = LayoutLength.fixed(0);
        const placed = try f.tree.element(body, "div", corner);
        try f.start();
        const full = f.layout.full_passes;
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 300, .height = 50 }, try f.rect(html));
        f.tree.at(box).style.height = LayoutLength.fixed(80);
        f.restyled(box);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 80), (try f.rect(html)).height);
        try testing.expectEqual(Rect{ .x = 290, .y = 70, .width = 10, .height = 10 }, try f.rect(placed));
        f.tree.at(box).style.width = LayoutLength.fixed(200);
        f.restyled(box);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 200), (try f.rect(html)).width);
        for ([_]f64{ 5, 0 }) |margin| {
            f.tree.at(html).style.margin[0] = LayoutLength.fixed(margin);
            f.restyled(html);
            try f.expectWhole();
            try testing.expectEqual(Rect{ .x = 0, .y = margin, .width = 200, .height = 80 }, try f.rect(html));
        }
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "an absolutely positioned box moved under a box that clips and does not contain it reaches its containing block's extent and no other's (CSS Overflow 3 2; GitHub #797)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var outer_style = sized(test_tree.block(), 300, 100);
    outer_style.position = .relative;
    const outer = try f.tree.element(body, "div", outer_style);
    var clipping_style = sized(test_tree.block(), 200, 20);
    clipping_style.overflow_x = .hidden;
    clipping_style.overflow_y = .hidden;
    const clipping = try f.tree.element(outer, "div", clipping_style);
    const in_flow = try f.tree.element(clipping, "div", sized(test_tree.block(), 10, 30));
    var abs_style = sized(test_tree.block(), 10, 10);
    abs_style.position = .absolute;
    abs_style.inset[0] = LayoutLength.fixed(50);
    const abs = try f.tree.element(clipping, "div", abs_style);
    try f.start();
    const height = struct {
        fn of(fixture: *Fixture, node: u64) f64 {
            return fixture.layout.layoutBox(TestTree.document, .{ .id = node }).?.scroll_height;
        }
    }.of;
    try testing.expectEqual(@as(f64, 100), height(&f, outer));
    try testing.expectEqual(@as(f64, 30), height(&f, clipping));
    f.tree.at(abs).style.inset[0] = LayoutLength.fixed(150);
    f.restyled(abs);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 160), height(&f, outer));
    try testing.expectEqual(@as(f64, 30), height(&f, clipping));
    // No longer its containing block: the document is.
    f.tree.at(outer).style.position = .static;
    f.restyled(outer);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), height(&f, outer));
    f.tree.at(abs).style.inset[0] = LayoutLength.fixed(3000);
    f.restyled(abs);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 3010), height(&f, html));
    f.tree.at(in_flow).style.height = LayoutLength.fixed(70);
    f.restyled(in_flow);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 70), height(&f, clipping));
    try testing.expectEqual(@as(f64, 100), height(&f, outer));
}

test "an inline-block's text change reaches its shrink-to-fit width, and the line it sits on" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    const button = try f.tree.element(p, "a", test_tree.inlineBlock());
    const inner = try f.tree.element(button, "div", test_tree.block());
    const label = try f.tree.text(inner, "XX");
    const after = try f.tree.text(p, " YY");
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 20), (try f.rect(button)).width);
    f.tree.at(label).text = "XXXX";
    f.mutated(label, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(button)).width);
    try testing.expectEqual(@as(f64, 40), (try f.rect(after)).x);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a relatively positioned box's inset changed moves it and its subtree, and lays out no sibling; the ancestors' extents follow (GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 50, 10);
    style.position = .relative;
    style.inset[0] = LayoutLength.fixed(5);
    const moved = try f.tree.element(body, "div", style);
    const inside = try f.tree.element(moved, "div", sized(test_tree.block(), 10, 5));
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 5), (try f.rect(inside)).y);
    f.tree.at(moved).style.inset[0] = LayoutLength.fixed(300);
    f.restyled(moved);
    const layouts = f.doc().tree.layouts;
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    // The box and its child, which reads its parent's style.
    try testing.expect(f.doc().tree.layouts - layouts <= 2);
    try testing.expectEqual(@as(f64, 300), (try f.rect(inside)).y);
    try testing.expectEqual(@as(f64, 10), (try f.rect(after)).y);
    try testing.expectEqual(@as(f64, 310), f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_height);
    // Back to where the flow puts it.
    f.tree.at(moved).style.inset[0] = .{};
    f.restyled(moved);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(inside)).y);
    try testing.expectEqual(@as(f64, 20), f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_height);
}

test "a body put before the first one: the other's overflow is its own from then on, and its in-flow children count in its scroll size where the flow put them (CSS Overflow 3 3.1.4 and 3.3; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 200, 100);
    style.overflow_x = .hidden;
    style.overflow_y = .hidden;
    f.tree.at(body).style = style;
    // Moved from 490 back to 40: a scroll container's own size counts it at
    // 490, any other box's at 40.
    var wide = sized(test_tree.block(), 10, 40);
    wide.margin[3] = LayoutLength.fixed(490);
    wide.position = .relative;
    wide.inset[3] = LayoutLength.fixed(-450);
    _ = try f.tree.element(body, "div", wide);
    try f.start();
    // The viewport's overflow: the body is no scroll container.
    try testing.expectEqual(@as(f64, 200), f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_width);
    const first = try f.tree.create(.{ .kind = .element, .name = "body", .style = sized(test_tree.block(), null, 10) });
    try f.tree.insertBefore(html, first, body);
    f.inserted(html, first);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 500), f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_width);
    f.tree.remove(first);
    f.removed(html, first);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 200), f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_width);
}

test "no place of a box is kept once the root element has none (GitHub #2054)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var container = sized(test_tree.block(), 300, 20);
    container.size_container = true;
    _ = try f.tree.element(body, "div", container);
    // (The viewport's.)
    f.tree.at(body).style.overflow_x = .hidden;
    f.tree.at(body).style.overflow_y = .auto;
    try f.start();
    const shown = f.tree.at(html).style.display;
    for (0..3) |_| {
        try testing.expect(f.doc().tree.viewport_body != @import("box_tree.zig").none);
        f.tree.at(html).style.display = .{ .box = .none };
        f.restyled(html);
        try f.expectWhole();
        try testing.expectEqual(@as(?[]const u8, null), f.doc().tree.strayPlace());
        // And one round more, as where the size of the container was still to be told.
        f.restyled(html);
        try f.expectWhole();
        f.tree.at(html).style.display = shown;
        f.restyled(html);
        try f.expectWhole();
        try testing.expectEqual(@as(?[]const u8, null), f.doc().tree.strayPlace());
    }
}

test "a page whose root element has no box is laid out once more where what is told of a container is still to be read, whichever way its lines go (GitHub #2054, #1431)" {
    for ([_]LayoutStyle.WritingMode{ .horizontal_tb, .vertical_lr }) |mode| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(body).style.writing_mode = mode;
        const container = try f.tree.element(body, "div", sizeContainer(300));
        // (Told of the container, which has no box any more when it is read: nothing asks for the whole page then.)
        const before = try f.tree.pseudo(container, .before, "X", test_tree.block());
        f.tree.at(before).of_container = 50;
        try f.start();
        const shown = f.tree.at(html).style.display;
        for (0..3) |_| {
            try testing.expect(f.doc().tree.root != @import("box_tree.zig").none);
            f.tree.at(html).style.display = .{ .box = .none };
            f.restyled(html);
            try f.expectWhole();
            try testing.expectEqual(@import("box_tree.zig").none, f.doc().tree.root);
            f.tree.at(html).style.display = shown;
            f.restyled(html);
            try f.expectWhole();
        }
        try testing.expectEqual(mode, f.doc().tree.principal().lines);
    }
}

test "a page goes by its body as long as that has no containment, and by its root element alone after it, whichever of the two is heard of first and whichever way the lines run (CSS Writing Modes 4 8; GitHub #2378)" {
    const Row = struct { mode: LayoutStyle.WritingMode, direction: LayoutStyle.Direction, x: f64 };
    for ([_]Row{
        .{ .mode = .horizontal_tb, .direction = .rtl, .x = 500 },
        .{ .mode = .vertical_rl, .direction = .ltr, .x = 500 },
        .{ .mode = .vertical_rl, .direction = .rtl, .x = 500 },
        .{ .mode = .vertical_lr, .direction = .ltr, .x = 0 },
    }) |row| for ([_]bool{ true, false }) |body_first| {
        errdefer std.debug.print("{t} {t}, the body first: {}\n", .{ row.mode, row.direction, body_first });
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(html).style.width = LayoutLength.fixed(300);
        f.tree.at(body).style.writing_mode = row.mode;
        f.tree.at(body).style.direction = row.direction;
        _ = try f.tree.element(body, "div", sized(test_tree.block(), 100, 20));
        try f.start();
        try testing.expectEqual(row.x, (try f.rect(html)).x);
        for ([_]bool{ true, false, true }) |contained| {
            const whole = f.layout.full_passes;
            f.tree.at(body).style.contained = contained;
            // (The root element is made anew too, and is as it was.)
            for ([_]u64{ if (body_first) body else html, if (body_first) html else body }) |node| f.restyled(node);
            try f.expectWhole();
            try testing.expectEqual(@as(f64, if (contained) 0 else row.x), (try f.rect(html)).x);
            // All of it is laid out again for that.
            try testing.expectEqual(whole + 1, f.layout.full_passes);
        }
        // What the root element says itself is looked at all the same.
        f.tree.at(html).style.direction = .rtl;
        f.restyled(html);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 500), (try f.rect(html)).x);
    };
}

test "a body holds the margins and the floats in it where its overflow is its own, and that follows the root element's style and the bodies before it (CSS Overflow 3 3.1.4; GitHub #1469)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var title = sized(test_tree.block(), null, 20);
    title.margin[0] = LayoutLength.fixed(30);
    title.margin[2] = LayoutLength.fixed(30);
    _ = try f.tree.element(body, "div", title);
    var floating = sized(test_tree.block(), 20, 90);
    floating.float = .left;
    _ = try f.tree.element(body, "div", floating);
    f.tree.at(body).style.overflow_x = .hidden;
    f.tree.at(body).style.overflow_y = .auto;
    const first = try f.tree.create(.{ .kind = .element, .name = "body", .style = sized(test_tree.block(), null, 10) });
    try f.start();
    // The viewport's: the margins go through the body, and the float out of it.
    try testing.expectEqual(platform.Rect{ .x = 0, .y = 30, .width = 800, .height = 20 }, try f.rect(body));
    f.tree.at(html).style.overflow_x = .clip;
    f.restyled(html);
    try f.expectWhole();
    try testing.expectEqual(platform.Rect{ .x = 0, .y = 0, .width = 800, .height = 170 }, try f.rect(body));
    f.tree.at(html).style.overflow_x = .visible;
    f.restyled(html);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(body)).height);
    try f.tree.insertBefore(html, first, body);
    f.inserted(html, first);
    try f.expectWhole();
    try testing.expectEqual(platform.Rect{ .x = 0, .y = 10, .width = 800, .height = 170 }, try f.rect(body));
    f.tree.remove(first);
    f.removed(html, first);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(body)).height);
    // Any of that after any other, one at a time and some together.
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const r = prng.random();
    var is_first_in = false;
    for (0..80) |_| {
        for (0..1 + r.uintLessThan(usize, 3)) |_| switch (r.uintLessThan(u8, 6)) {
            0, 1 => {
                const style = &f.tree.at(if (r.boolean()) html else body).style;
                style.overflow_x = r.enumValue(LayoutStyle.Overflow);
                style.overflow_y = if (style.overflow_x == .visible or style.overflow_x == .clip) style.overflow_x else .auto;
                f.restyled(html);
                f.restyled(body);
            },
            2 => {
                const node = if (r.boolean()) html else body;
                f.tree.at(node).style.contained = r.boolean();
                f.restyled(node);
            },
            3 => {
                const node = if (r.boolean()) html else body;
                f.tree.at(node).style.display.inner = if (r.boolean()) .flow else .flow_root;
                f.restyled(node);
            },
            else => {
                if (is_first_in) f.tree.remove(first) else try f.tree.insertBefore(html, first, if (r.boolean()) body else 0);
                if (is_first_in) f.removed(html, first) else f.inserted(html, first);
                is_first_in = !is_first_in;
            },
        };
        try f.expectWhole();
    }
}

test "how far a scroll container scrolls follows its last child, its lines and its own height as they change (CSS Overflow 3 3.3; GitHub #839)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 200, 40);
    style.overflow_x = .hidden;
    style.overflow_y = .hidden;
    style.padding[2] = LayoutLength.fixed(5);
    style.line_height = .{ .kind = .length, .value = 20 };
    const box = try f.tree.element(body, "div", style);
    var row_style = sized(test_tree.block(), null, 50);
    row_style.margin[2] = LayoutLength.fixed(30);
    const row = try f.tree.element(box, "div", row_style);
    try f.start();
    const height = struct {
        fn of(fixture: *Fixture, node: u64) f64 {
            return fixture.layout.layoutBox(TestTree.document, .{ .id = node }).?.scroll_height;
        }
    }.of;
    try testing.expectEqual(@as(f64, 85), height(&f, box));
    // Its last child as high as the box has room for, and higher again.
    f.tree.at(row).style.height = LayoutLength.fixed(5);
    f.restyled(row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 45), height(&f, box));
    f.tree.at(row).style.height = LayoutLength.fixed(60);
    f.restyled(row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 95), height(&f, box));
    // A margin alone.
    f.tree.at(row).style.margin[2] = LayoutLength.fixed(10);
    f.restyled(row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 75), height(&f, box));
    // Its height its content's, and its own again.
    f.tree.at(box).style.height = .{};
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 75), height(&f, box));
    f.tree.at(box).style.height = LayoutLength.fixed(30);
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 75), height(&f, box));
    // Lines in the place of the child.
    f.tree.remove(row);
    f.removed(box, row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 35), height(&f, box));
    const text = try f.tree.create(.{ .kind = .text, .text = "XXXXXXXXXXXX XXXXXXXXXXXX XXXXXXXXXXXX", .has_style = false });
    try f.tree.insertBefore(box, text, 0);
    f.inserted(box, text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 65), height(&f, box));
    f.tree.at(text).text = "XXXXXXXXXXXX";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 35), height(&f, box));
    // Gone, and its place in the tree another box's.
    f.tree.at(text).text = "XXXXXXXXXXXX XXXXXXXXXXXX XXXXXXXXXXXX";
    f.mutated(text, .text);
    try f.expectWhole();
    f.tree.remove(box);
    f.removed(body, box);
    const other = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(style, null, 40) });
    try f.tree.insertBefore(body, other, 0);
    f.inserted(body, other);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 45), height(&f, other));
}

test "a box that becomes right-to-left is scrolled to the left from then on, and follows its children's changes there; one that is no longer so is scrolled to the right (GitHub #895)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 200, 40);
    style.overflow_x = .hidden;
    style.overflow_y = .hidden;
    const box = try f.tree.element(body, "div", style);
    const wide = try f.tree.element(box, "div", sized(test_tree.block(), 300, 20));
    var off_right = sized(test_tree.block(), 10, 10);
    off_right.position = .relative;
    off_right.inset[3] = LayoutLength.fixed(400);
    const beyond = try f.tree.element(box, "div", off_right);
    try f.start();
    const width = struct {
        fn of(fixture: *Fixture, node: u64) f64 {
            return fixture.layout.layoutBox(TestTree.document, .{ .id = node }).?.scroll_width;
        }
    }.of;
    try testing.expectEqual(@as(f64, 410), width(&f, box));
    f.tree.at(box).style.direction = .rtl;
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 300), width(&f, box));
    f.tree.at(wide).style.width = LayoutLength.fixed(350);
    f.restyled(wide);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 350), width(&f, box));
    // More boxes than the tree had when it got its first one.
    var last: u64 = 0;
    for (0..40) |i| {
        last = try f.tree.create(.{ .kind = .element, .name = "div", .style = sized(test_tree.block(), @floatFromInt(300 + 10 * i), 1) });
        try f.tree.insertBefore(box, last, beyond);
        f.inserted(box, last);
    }
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 690), width(&f, box));
    f.tree.remove(last);
    f.removed(box, last);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 680), width(&f, box));
    f.tree.at(box).style.direction = .ltr;
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 680), width(&f, box));
}

test "where the content ends is kept for the boxes that are lower than it, and for no other: one of 3,000 rows in a scroller (GitHub #839)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 200, 100);
    style.overflow_x = .auto;
    style.overflow_y = .auto;
    const box = try f.tree.element(body, "div", style);
    for (0..3000) |_| {
        const row = try f.tree.element(box, "div", test_tree.block());
        _ = try f.tree.text(row, "X");
    }
    try f.start();
    try testing.expectEqual(@as(usize, 1), f.doc().tree.content_ends.count());
    try testing.expectEqual(@as(f64, 30000), f.layout.layoutBox(TestTree.document, .{ .id = box }).?.scroll_height);
    f.tree.at(box).style.height = .{};
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 0), f.doc().tree.content_ends.count());
}

test "a <br>'s clear changed moves the lines after it, and its block's height, in place (GitHub #709)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    var float = sized(test_tree.block(), 50, 80);
    float.float = .left;
    _ = try f.tree.element(p, "div", float);
    _ = try f.tree.text(p, "XXX");
    const br = try f.tree.element(p, "br", test_tree.inlineBox());
    const line = try f.tree.text(p, "XX");
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 10), (try f.rect(line)).y);
    f.tree.at(br).style.clear = .both;
    f.restyled(br);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 80), (try f.rect(line)).y);
    try testing.expectEqual(@as(f64, 90), (try f.rect(after)).y);
    f.tree.at(br).style.clear = .right;
    f.restyled(br);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(line)).y);
    try testing.expectEqual(@as(f64, 20), (try f.rect(after)).y);
    try testing.expectEqual(full, f.layout.full_passes);
}

test "a change nothing reported (the tree's version moved alone) lays out the whole document; a document-wide one too" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    f.tree.at(div).style.height = LayoutLength.fixed(20);
    f.tree.touch();
    try testing.expectEqual(@as(f64, 20), (try f.rect(div)).height);
    try testing.expectEqual(full + 1, f.layout.full_passes);
    f.tree.at(div).style.height = LayoutLength.fixed(30);
    f.tree.touchDocument();
    f.restyled(div);
    try testing.expectEqual(@as(f64, 30), (try f.rect(div)).height);
    try testing.expectEqual(full + 2, f.layout.full_passes);
}

test "a pseudo-element's content change lays out its line; one that appears generates its box" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    const before = try f.tree.pseudo(p, .before, "> ", test_tree.inlineBox());
    _ = try f.tree.text(p, "XX");
    try f.start();
    const full = f.layout.full_passes;
    f.tree.at(before).text = ">>> ";
    f.restyled(p);
    try f.expectWhole();
    f.tree.at(before).text = "";
    f.restyled(p);
    try f.expectWhole();
    f.tree.at(before).text = "> ";
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
}

test "what is written in a pseudo-element that is a table, a flex or a grid container is what it was, and has a box or none as white space has (GitHub #1825)" {
    for ([_]platform.LayoutDisplay.Inner{ .table, .flex, .grid, .flow }) |inner| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const p = try f.tree.element(body, "div", test_tree.block());
        var style = test_tree.block();
        style.display.inner = inner;
        const before = try f.tree.pseudo(p, .before, " ", style);
        _ = try f.tree.text(p, "XX");
        try f.start();
        for ([_][]const u8{ " ", "XX", "XX XXX", "  ", "", " ", "X" }) |written| {
            f.tree.at(before).text = written;
            f.restyled(p);
            try f.expectWhole();
            // Another color for all: nothing is laid out again, and no box is made again.
            const layouts = f.doc().tree.layouts;
            const visits = f.visits();
            f.mutated(body, .inherited);
            try f.expectWhole();
            try testing.expectEqual(layouts, f.doc().tree.layouts);
            try testing.expectEqual(visits, f.visits());
            // And another style of its own that is none to a layout.
            f.restyled(p);
            try f.expectWhole();
            try testing.expectEqual(layouts, f.doc().tree.layouts);
            try testing.expectEqual(visits, f.visits());
        }
    }
}

test "a pseudo-element with display: contents has no box, and what is written in it is a text of its element's (GitHub #1946)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "div", test_tree.block());
    var style = test_tree.block();
    style.display.box = .contents;
    const before = try f.tree.pseudo(p, .before, "XX", style);
    _ = try f.tree.text(p, "XX");
    try f.start();
    for ([_][]const u8{ "XX", "XX XXX", "", "X" }) |written| {
        f.tree.at(before).text = written;
        f.restyled(p);
        try f.expectWhole();
        // Another style of the element's that is none to a layout: nothing is laid out again.
        const layouts = f.doc().tree.layouts;
        f.restyled(p);
        try f.expectWhole();
        try testing.expectEqual(layouts, f.doc().tree.layouts);
    }
}

test "compacting the fragment list leaves no box pointing past its end: a box with no fragments keeps no place in it" {
    var tree: root.box_tree.Tree = .{};
    defer tree.deinit(testing.allocator);
    const text: root.box_tree.Box = .{ .node = .none, .node_kind = .text, .kind = .text, .style = undefined };
    const long = try tree.add(testing.allocator, text);
    const gone = try tree.add(testing.allocator, text);
    // A text on 1,100 lines, then one after it on 2 that has none now (its
    // text emptied), then the first on one line: 1,099 slots of garbage.
    _ = try tree.reserveFragments(testing.allocator, long, 1100);
    _ = try tree.reserveFragments(testing.allocator, gone, 2);
    _ = try tree.reserveFragments(testing.allocator, gone, 0);
    _ = try tree.reserveFragments(testing.allocator, long, 1);
    try tree.compactFragments(testing.allocator);
    try testing.expectEqual(@as(usize, 1), tree.fragments.items.len);
    try testing.expectEqual(@as(usize, 1), tree.fragmentsOf(tree.get(long)).len);
    try testing.expectEqual(@as(usize, 0), tree.fragmentsOf(tree.get(gone)).len);
    try testing.expectEqual(@as(usize, 0), (try tree.reserveFragments(testing.allocator, gone, 0)).len);
}

test "Debug builds check every incremental layout against the whole document's" {
    var f = try Fixture.init();
    defer f.deinit();
    f.layout.verify_incremental = true;
    _, const body = try test_tree.page(&f.tree);
    const text = try f.tree.text(body, "XX");
    try f.start();
    f.tree.at(text).text = "XXXX";
    f.mutated(text, .text);
    _ = try f.rect(text);
    try testing.expectEqual(@as(u64, 1), f.layout.verifications);
}

test "a select is as wide as what it has to show now: an option inserted, removed, called something else or in another font (GitHub #1050)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = test_tree.inlineBlock();
    style.appearance_none = false;
    const select = try f.tree.element(body, "select", style);
    const first = try f.tree.element(select, "option", test_tree.block());
    const says = try f.tree.text(first, "XX");
    try f.start();
    try testing.expectEqual(@as(f64, 40), (try f.rect(select)).width);
    const measured = struct {
        fn of(fixture: *Fixture) u64 {
            return fixture.doc().tree.measured_labels;
        }
    }.of;
    // Its text.
    f.tree.at(says).text = "XXXX";
    f.mutated(says, .text);
    try testing.expectEqual(@as(f64, 60), (try f.rect(select)).width);
    try f.expectWhole();
    // Another option, and a text put into it once it is there.
    const second = try f.tree.create(.{ .kind = .element, .name = "option", .style = test_tree.block() });
    try f.tree.insertBefore(select, second, 0);
    f.inserted(select, second);
    f.restyled(second);
    try testing.expectEqual(@as(f64, 60), (try f.rect(select)).width);
    const more = try f.tree.create(.{ .kind = .text, .text = "XXXXXXXX", .has_style = false });
    try f.tree.insertBefore(second, more, 0);
    f.inserted(second, more);
    try testing.expectEqual(@as(f64, 100), (try f.rect(select)).width);
    try f.expectWhole();
    // Its font.
    f.tree.at(select).style.font_size = 20;
    f.restyled(select);
    try testing.expectEqual(@as(f64, 180), (try f.rect(select)).width);
    try f.expectWhole();
    // What is no part of a label measures none again.
    const before = measured(&f);
    f.tree.at(select).style.margin[0] = LayoutLength.fixed(5);
    f.restyled(select);
    f.restyled(second);
    try testing.expectEqual(@as(f64, 180), (try f.rect(select)).width);
    try testing.expectEqual(before, measured(&f));
    try f.expectWhole();
    // An option that goes.
    f.tree.remove(second);
    f.removed(select, second);
    try testing.expectEqual(@as(f64, 100), (try f.rect(select)).width);
    try testing.expectEqual(before + 1, measured(&f));
    try f.expectWhole();
    // A list of several rows, in which the options have boxes, a font of their own among it, and no list any more.
    try f.tree.setAttribute(select, "size", "3");
    f.mutated(select, .attribute);
    f.restyled(select);
    try testing.expectEqual(@as(f64, 55), (try f.rect(select)).width);
    try testing.expectEqual(@as(f64, 55), (try f.rect(first)).width);
    try f.expectWhole();
    f.tree.at(select).style.display.box = .none;
    f.restyled(select);
    try testing.expectError(error.NoBox, f.rect(select));
    f.tree.at(says).text = "X";
    f.mutated(says, .text);
    try f.expectWhole();
}

// ---------------------------------------------------------------------------
// Size containers (LayoutStyle.size_container, LayoutSource.containerSized)
// ---------------------------------------------------------------------------

/// A size container of `width`, or one that fills its place.
fn sizeContainer(width: ?f64) LayoutStyle {
    var s = sized(test_tree.block(), width, null);
    s.size_container = true;
    s.size_containment = .inline_size;
    s.contained = true;
    return s;
}

/// A child of `parent` that is as wide as `percent` of the container that it is
/// in, and 10 high.
fn ofContainer(f: *Fixture, parent: u64, percent: f64, style: LayoutStyle) !u64 {
    const id = try f.tree.element(parent, "p", style);
    f.tree.at(id).of_container = percent;
    f.tree.at(id).style.height = LayoutLength.fixed(10);
    return id;
}

test "what is in a size container is read once the container was laid out and told, the innermost last (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const before = try f.tree.element(body, "div", sized(test_tree.block(), 20, 5));
    const outer = try f.tree.element(body, "div", sizeContainer(300));
    const p = try ofContainer(&f, outer, 50, test_tree.block());
    const inner = try ofContainer(&f, outer, 80, sizeContainer(null));
    const q = try ofContainer(&f, inner, 25, test_tree.block());
    const innermost = try ofContainer(&f, inner, 50, sizeContainer(null));
    const s = try ofContainer(&f, innermost, 10, test_tree.block());
    const after = try f.tree.element(body, "div", sized(test_tree.block(), 20, 5));
    try f.start();
    try f.expectWhole();
    const widths = [_]struct { u64, f64 }{ .{ p, 150 }, .{ inner, 240 }, .{ q, 60 }, .{ innermost, 120 }, .{ s, 12 } };
    for (widths) |case| {
        try testing.expectEqual(case[1], (try f.rect(case[0])).width);
        // Read once, as it is.
        try testing.expectEqual(@as(u32, 1), f.tree.at(case[0]).widths_given);
    }
    try testing.expectEqual(@as(f64, 5), (try f.rect(before)).height);
    try testing.expectEqual(@as(f64, 5 + 10 + 10), (try f.rect(after)).y);
    try testing.expectEqual(@as(u64, 0), f.tree.asked_early);
    try testing.expectEqual(@as(u64, 1), f.layout.passes);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
    // Another size of the outermost goes down, a container at a time.
    f.tree.at(outer).style.width = LayoutLength.fixed(100);
    f.restyled(outer);
    try f.expectWhole();
    for (widths) |case| {
        try testing.expectApproxEqAbs(case[1] / 3, (try f.rect(case[0])).width, 1e-6);
        try testing.expectEqual(@as(u32, 2), f.tree.at(case[0]).widths_given);
    }
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
    // A change that leaves them as large tells nothing.
    const told = f.tree.times_told;
    f.tree.at(p).style.font_size = 20;
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(told, f.tree.times_told);
}

test "columns in a size container: the page is laid out whole once more for the first ones, and never again (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = test_tree.block();
    columns.column_count = 2;
    // It has no style before the container is told how large it is, nor has the last one in it.
    const outer = try f.tree.element(body, "div", sizeContainer(300));
    const container = try ofContainer(&f, outer, 50, columns);
    f.tree.at(container).style.height = .{};
    var items: [3]u64 = undefined;
    for (&items) |*item| item.* = try f.tree.element(container, "p", sized(test_tree.block(), null, 10));
    const last = try ofContainer(&f, container, 10, test_tree.block());
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(u64, 2), f.layout.full_passes);
    try testing.expectEqual(platform.Rect{ .x = 75, .y = 10, .width = 30, .height = 10 }, try f.rect(last));
    // A change in them, and other columns, are laid out by themselves.
    f.tree.at(items[0]).style.height = LayoutLength.fixed(30);
    f.restyled(items[0]);
    try f.expectWhole();
    try testing.expectEqual(platform.Rect{ .x = 75, .y = 20, .width = 30, .height = 10 }, try f.rect(last));
    const others = try f.tree.element(body, "div", columns);
    _ = try f.tree.text(others, "XX XX");
    f.inserted(body, others);
    try f.expectWhole();
    try testing.expectEqual(@as(u64, 2), f.layout.full_passes);
}

test "an item that has another baseline once a text in it is gone moves the row that it shares, though its grid was laid out before the item was asked (GitHub #512, #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var row = sizeContainer(200);
    row.display.inner = .grid;
    row.align_items = .{ .position = .baseline };
    row.min_height = .{ .kind = .stretch };
    const beside_each_other: platform.LayoutGrid = .{ .by_columns = true };
    row.grid = &beside_each_other;
    const grid = try f.tree.element(body, "div", row);
    const line = try f.tree.element(grid, "p", test_tree.block());
    _ = try f.tree.text(line, "X");
    // (What is in the two is read once it is known how large they are; and both are laid out whenever what is around them is, for a height that is of that.)
    var item = sizeContainer(50);
    item.display.inner = .flex;
    item.height = LayoutLength.fixed(40);
    item.max_height = .{ .kind = .stretch };
    const container = try f.tree.element(grid, "div", item);
    const first = try f.tree.text(container, "X");
    const second = try ofContainer(&f, container, 10, test_tree.block());
    f.tree.at(second).style.height = LayoutLength.fixed(40);
    try f.start();
    try f.expectWhole();
    // The letters of the two items are on one line.
    try testing.expectEqual(@as(f64, 0), (try f.rect(line)).y);
    f.tree.at(body).style.padding[2] = LayoutLength.fixed(4);
    f.restyled(body);
    f.tree.remove(first);
    f.removed(container, first);
    f.tree.free(first);
    try f.expectWhole();
    // 8 px of the letter that is left are above the line, and all 40 of the box in the other item. (The item said so when the page was laid out for its body, with
    // no text any more; but what its grid had measured before was what the row went by.)
    try testing.expectEqual(@as(f64, 32), (try f.rect(line)).y);
}

test "in one batch, what a container's new size decides is read with that size: what is new in it, what else changed in it, and what came from another (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const one = try f.tree.element(body, "div", sizeContainer(300));
    const two = try f.tree.element(body, "div", sizeContainer(100));
    const p = try ofContainer(&f, one, 50, test_tree.block());
    const mover = try ofContainer(&f, one, 10, test_tree.block());
    try f.start();
    try f.expectWhole();
    f.tree.at(p).style.font_size = 20;
    f.restyled(p);
    const new = try ofContainer(&f, one, 20, test_tree.block());
    f.inserted(one, new);
    f.tree.remove(mover);
    f.removed(one, mover);
    try f.tree.insertBefore(two, mover, 0);
    f.inserted(two, mover);
    for ([_]u64{ one, two }) |container| {
        f.tree.at(container).style.width = LayoutLength.fixed(200);
        f.restyled(container);
    }
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(p)).width);
    try testing.expectEqual(@as(u32, 2), f.tree.at(p).widths_given);
    try testing.expectEqual(@as(f64, 40), (try f.rect(new)).width);
    try testing.expectEqual(@as(u32, 1), f.tree.at(new).widths_given);
    try testing.expectEqual(@as(f64, 20), (try f.rect(mover)).width);
    try testing.expectEqual(@as(u32, 2), f.tree.at(mover).widths_given);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "an element comes to be a size container, and is none again; one that has no box is told to have none (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", sizeContainer(300));
    const div = try f.tree.element(outer, "div", sized(test_tree.block(), 200, null));
    const p = try ofContainer(&f, div, 10, test_tree.block());
    try f.start();
    try testing.expectEqual(@as(f64, 30), (try f.rect(p)).width);
    f.tree.at(div).style = sizeContainer(200);
    f.restyled(div);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).width);
    try testing.expectEqual(@as(usize, 2), f.tree.told.count());
    f.tree.at(outer).style.display = .{ .box = .none };
    f.restyled(outer);
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 0), f.tree.told.count());
    f.tree.at(outer).style.display = .{ .outer = .block };
    f.restyled(outer);
    f.tree.at(div).style = sized(test_tree.block(), 200, null);
    f.restyled(div);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(p)).width);
    // A layout of the whole document keeps what it knows, and tells what went.
    const told = f.tree.times_told;
    f.tree.touchDocument();
    try f.expectWhole();
    try testing.expectEqual(told, f.tree.times_told);
    f.tree.remove(outer);
    f.tree.touchDocument();
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 0), f.tree.told.count());
    try testing.expectEqual(@as(u64, 0), f.tree.asked_early);
}

test "the pseudo-elements of a size container are in it (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const container = try f.tree.element(body, "div", sizeContainer(300));
    const pseudo = try f.tree.pseudo(container, .before, "X", test_tree.inlineBlock());
    f.tree.at(pseudo).of_container = 50;
    _ = try f.tree.element(container, "p", sized(test_tree.block(), 10, 10));
    try f.start();
    try testing.expectEqual(@as(f64, 150), (try f.rect(pseudo)).width);
    f.tree.at(container).style.width = LayoutLength.fixed(100);
    f.tree.at(pseudo).text = "XX";
    f.restyled(container);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(pseudo)).width);
    try testing.expectEqual(@as(u32, 2), f.tree.at(pseudo).widths_given);
    // One that comes, and one that goes.
    const last = try f.tree.pseudo(container, .after, "X", test_tree.inlineBlock());
    f.tree.at(last).of_container = 10;
    f.restyled(container);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(last)).width);
    f.tree.remove(pseudo);
    f.restyled(container);
    try f.expectWhole();
    try testing.expectError(error.NoBox, f.rect(pseudo));
}

test "a list in what becomes a size container, read before the report that says so: the ::before of its row has no size yet, and has it once the container's is said (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", sized(test_tree.block(), 200, null));
    const list = try f.tree.element(around, "div", test_tree.block());
    const row = try f.tree.element(list, "div", test_tree.block());
    const pseudo = try f.tree.pseudo(row, .before, "X", test_tree.inlineBlock());
    f.tree.at(pseudo).of_container = 50;
    try f.start();
    try f.expectWhole();
    // In this order: the list's level asks its row for its style, which is the
    // one that it had.
    try addRow(&f, list, 3);
    f.restyled(row);
    f.tree.at(around).style = sizeContainer(200);
    f.restyled(around);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(pseudo)).width);
}

test "a row moved into what was display: contents and is a size container now, in one batch: it is read there, and not in the level that its old box is in (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", test_tree.contents());
    _ = try f.tree.element(around, "div", sized(test_tree.block(), null, 2));
    const row = try f.tree.element(body, "div", test_tree.block());
    const pseudo = try f.tree.pseudo(row, .before, "X", test_tree.inlineBlock());
    f.tree.at(pseudo).of_container = 50;
    try f.start();
    try f.expectWhole();
    f.tree.at(around).style = sizeContainer(200);
    f.restyled(around);
    f.tree.remove(row);
    f.removed(body, row);
    try f.tree.insertBefore(around, row, 0);
    f.inserted(around, row);
    f.restyled(row);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(pseudo)).width);
}

test "what left a size container for contents that are skipped has no box there: the one that it had is asked nothing until it goes with its place (GitHub #1366)" {
    // The details element is a child of what skips its contents, or of an element with
    // display: contents in that.
    for ([_]bool{ false, true }) |passed_on| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const container = try f.tree.element(body, "div", sizeContainer(300));
        const mover = try f.tree.element(container, "div", test_tree.block());
        const skips = try f.tree.element(mover, "div", test_tree.block());
        const parent = if (passed_on) try f.tree.element(skips, "div", test_tree.contents()) else skips;
        const details = try ofContainer(&f, parent, 50, test_tree.block());
        f.tree.at(details).name = "details";
        f.tree.at(details).style.details = true;
        // As Crane does: that the children of an element inherit other values is told when
        // the layout asks for its style.
        f.reportWhatResolves();
        try f.start();
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 150), (try f.rect(details)).width);
        // Read where it is now before its old place is: the body is in no container.
        f.tree.at(skips).style.content_visibility_hidden = true;
        f.restyled(skips);
        for ([_]u64{ skips, parent }) |node| f.mutated(node, .inherited);
        f.tree.remove(mover);
        f.removed(container, mover);
        try f.tree.insertBefore(body, mover, 0);
        f.inserted(body, mover);
        f.restyled(mover);
        try f.expectWhole();
        try testing.expect(f.doc().tree.of(.{ .id = details }) == null);
        // Shown, it is as wide as the page: no container decides that any more.
        f.tree.at(skips).style.content_visibility_hidden = false;
        f.restyled(skips);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 800), (try f.rect(details)).width);
        try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
    }
}

test "an element in a size container comes to pass its children on, and a report of what it holds is read before its own is, with what is around the container: its children have boxes (GitHub #1366)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const guest = try f.tree.element(body, "div", test_tree.contents());
    _ = try f.tree.element(guest, "div", sized(test_tree.block(), null, 5));
    const container = try f.tree.element(body, "div", sizeContainer(300));
    const passes_on = try f.tree.element(container, "div", test_tree.none());
    const hidden = try f.tree.element(passes_on, "div", test_tree.none());
    const shown = try ofContainer(&f, passes_on, 50, test_tree.block());
    try f.start();
    try f.expectWhole();
    // The guest's children were in the body's level: where it is now nothing has a box, so
    // that is the last place that is known of them.
    f.tree.remove(guest);
    f.removed(body, guest);
    try f.tree.insertBefore(hidden, guest, 0);
    f.inserted(hidden, guest);
    try f.expectWhole();
    f.tree.at(passes_on).style = test_tree.contents();
    f.restyled(passes_on);
    f.tree.remove(guest);
    f.removed(hidden, guest);
    // (Another change of the body's level: neither is read alone.)
    f.inserted(body, try f.tree.element(body, "div", sized(test_tree.block(), null, 5)));
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 150), (try f.rect(shown)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "what left a size container in the batch has its old box there until the container's level is made again, by a report that names no list (GitHub #1366)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const container = try f.tree.element(body, "div", sizeContainer(300));
    const passes_on = try f.tree.element(container, "div", test_tree.contents());
    const inner = try f.tree.element(passes_on, "div", test_tree.contents());
    const mover = try ofContainer(&f, inner, 50, test_tree.block());
    _ = try ofContainer(&f, inner, 10, test_tree.block());
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 150), (try f.rect(mover)).width);
    f.tree.at(passes_on).style = test_tree.none();
    f.restyled(passes_on);
    f.tree.remove(mover);
    f.removed(inner, mover);
    try f.tree.insertBefore(body, mover, 0);
    f.inserted(body, mover);
    f.restyled(mover);
    // (Another change of the body's level: neither is read alone.)
    f.inserted(body, try f.tree.element(body, "div", sized(test_tree.block(), null, 5)));
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 800), (try f.rect(mover)).width);
    try testing.expectEqual(@as(f64, 0), (try f.rect(container)).height);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "what moves into a size container has its new style there, and not in the place that it left beside it, by which the container is as wide as it is (GitHub #1366)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var float = test_tree.block();
    float.float = .left;
    const around = try f.tree.element(body, "div", float);
    const beside = try f.tree.element(around, "div", test_tree.contents());
    const mover = try ofContainer(&f, beside, 50, sized(test_tree.block(), 200, null));
    const container = try f.tree.element(around, "div", sizeContainer(null));
    const elsewhere = try f.tree.element(body, "div", sizeContainer(300));
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 200), (try f.rect(container)).width);
    const told = f.tree.times_told;
    f.tree.remove(mover);
    f.removed(beside, mover);
    try f.tree.insertBefore(container, mover, 0);
    f.inserted(container, mover);
    f.restyled(mover);
    // What it was in goes too, so that its old box stands until that one's leaving is read.
    f.tree.remove(beside);
    f.removed(around, beside);
    try f.tree.insertBefore(elsewhere, beside, 0);
    f.inserted(elsewhere, beside);
    f.restyled(beside);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(container)).width);
    try testing.expectEqual(@as(f64, 0), (try f.rect(mover)).width);
    // Said once: how wide the container is by what is beside it now.
    try testing.expectEqual(told + 1, f.tree.times_told);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a size container that is too high for its room beside a float for what is in it by its own size is told twice how large it is, and is not offered that room again (GitHub #2074)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var float = sized(test_tree.block(), 258, 198);
    float.float = .left;
    _ = try f.tree.element(body, "div", float);
    // (Below that one, and as wide as the page.)
    float = sized(test_tree.block(), 800, 60);
    float.float = .left;
    _ = try f.tree.element(body, "div", float);
    const above = try f.tree.element(body, "div", sized(test_tree.block(), null, 172));
    var style = sizeContainer(null);
    style.display.inner = .flow_root;
    style.min_height = platform.LayoutLength.fixed(26);
    const container = try f.tree.element(body, "div", style);
    var square = test_tree.block();
    square.aspect_ratio = 1;
    const inside = try ofContainer(&f, container, 10, square);
    f.tree.at(inside).style.height = .{};
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(platform.Rect{ .x = 800, .y = 172, .width = 0, .height = 26 }, try f.rect(container));
    try testing.expectEqual(@as(f64, 0), (try f.rect(inside)).height);
    // Of the first room, and of none.
    try testing.expectEqual(@as(u64, 2), f.tree.times_told);
    // What it is in is laid out again, and nothing in it: it says so without a word.
    f.inserted(above, try f.tree.element(above, "div", sized(test_tree.block(), null, 5)));
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(container)).width);
    try testing.expectEqual(@as(u64, 2), f.tree.times_told);
    // There is room for it from higher up on.
    f.tree.at(above).style.height = platform.LayoutLength.fixed(100);
    f.restyled(above);
    try f.expectWhole();
    const now = try f.rect(container);
    try testing.expectEqual([3]f64{ 258, 100, 542 }, [3]f64{ now.x, now.y, now.width });
    try testing.expectApproxEqAbs(@as(f64, 54.2), now.height, 1e-9);
    try testing.expectEqual(@as(u64, 3), f.tree.times_told);
}

test "a size container that is as wide as its cell, whose line goes by what is a part of that width, comes to an end (GitHub #1431)" {
    // (The cell's lines go down, and so what is on one makes the cell wider: by a part of the container's width, which is that of the cell. Firefox 162 goes round so
    // too, and Safari 27.3 in an item of a grid; Chrome 160 has it as large as it was with nothing said of the container: root.zig `tooMany`.)
    var inline_block = test_tree.block();
    inline_block.display = .{ .outer = .inline_, .inner = .flow_root };
    for ([_]f64{ 60, 97 }) |percent| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = test_tree.block();
        style.display.inner = .table;
        const table = try f.tree.element(body, "div", style);
        style = test_tree.block();
        style.display = .{ .box = .internal, .internal = .table_cell };
        style.writing_mode = .sideways_rl;
        const cell = try f.tree.element(table, "div", style);
        style = sizeContainer(null);
        style.display = .{ .outer = .inline_, .inner = .flex };
        style.size_containment = .size;
        style.contained = false;
        style.writing_mode = .sideways_rl;
        style.flex_direction = .column;
        style.align_items = .{ .position = .flex_end };
        style.width = .{ .kind = .stretch };
        style.height = LayoutLength.fixed(60);
        const container = try f.tree.element(cell, "div", style);
        _ = try ofContainer(&f, container, percent, inline_block);
        // As much as 100 px of this one are on the other side of the line's baseline.
        style = sized(test_tree.block(), 100, 10);
        style.display = .{ .outer = .inline_, .inner = .flow_root };
        style.writing_mode = .sideways_rl;
        _ = try f.tree.text(try f.tree.element(cell, "span", style), "X");
        try f.start();
        try f.expectWhole();
        // Each round adds so much of what the one before did. By 60 % that is less than the browsers tell apart after some; by 97 % the pass is at its limit first, and
        // what is in the container goes by the size that was said last, in the whole layout too.
        const now = try f.rect(container);
        const settles = percent == 60;
        try testing.expectEqual(@intFromBool(!settles), f.doc().unsettled.count());
        if (settles) try testing.expectApproxEqAbs(@as(f64, 230), now.width, 1.0 / 32.0) else try testing.expect(now.width > 1000 and now.width < 92.0 / 0.03);
        try testing.expect(f.tree.times_told < 24);
        f.inserted(cell, try f.tree.element(cell, "span", inline_block));
        try f.expectWhole();
        // A pass that has nothing to do with the container leaves it as it is, and what was said of it (GitHub #2296).
        const said = f.tree.times_told;
        f.inserted(body, try f.tree.element(body, "div", sized(test_tree.block(), 10, 10)));
        try f.expectWhole();
        try testing.expectEqual(said, f.tree.times_told);
    }
    // A page of a grid that is a size container, in which a smaller one is 47 px wide where it was said to be 57, and 57 where it was said to be 47, round after round.
    try fuzzRoundWith(0x494125ee163914ce, 33, .{ .subgrids = true, .marks = false, .changes = 1 });
}

test "what moves into a new element of its level, in a document with a size container, has there what was said of what is in it before (GitHub #1366)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    _ = try f.tree.element(body, "div", sizeContainer(300));
    const around = try f.tree.element(body, "div", test_tree.block());
    const mover = try f.tree.element(around, "div", test_tree.block());
    const inner = try f.tree.element(mover, "div", sized(test_tree.block(), null, 10));
    try f.start();
    try f.expectWhole();
    f.tree.at(inner).style.height = LayoutLength.fixed(30);
    f.restyled(inner);
    f.tree.remove(mover);
    f.removed(around, mover);
    const wrapper = try f.tree.element(around, "div", test_tree.block());
    f.inserted(around, wrapper);
    try f.tree.insertBefore(wrapper, mover, 0);
    f.inserted(wrapper, mover);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(wrapper)).height);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "what moves into an element that passed its children on until it got a box comes there without its own old box, when both move in one batch, and a size container with them (GitHub #1366)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", test_tree.block());
    const holder = try f.tree.element(around, "div", test_tree.contents());
    // The only one of the document.
    const container = try f.tree.element(holder, "div", sizeContainer(300));
    _ = try f.tree.element(container, "div", sized(test_tree.block(), null, 5));
    const mover = try f.tree.element(body, "div", test_tree.block());
    const gone = try f.tree.element(mover, "div", sized(test_tree.block(), null, 30));
    _ = try f.tree.element(mover, "div", sized(test_tree.block(), null, 10));
    try f.start();
    f.tree.at(holder).style = test_tree.block();
    f.restyled(holder);
    try f.expectWhole();
    f.tree.remove(gone);
    f.removed(mover, gone);
    f.tree.remove(holder);
    f.removed(around, holder);
    try f.tree.insertBefore(body, holder, 0);
    f.inserted(body, holder);
    f.tree.remove(mover);
    f.removed(body, mover);
    try f.tree.insertBefore(holder, mover, 0);
    f.inserted(holder, mover);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(mover)).height);
    try testing.expectEqual(@as(f64, 15), (try f.rect(holder)).height);
}

test "what the source had no style of when its level was made has a box as soon as there is one, though that is the style that it had in another place (GitHub #1366, #1117)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    // A size container, whose foreignObject is made at once, before anybody knows how
    // large the container is.
    const drawing = try f.tree.element(body, "svg", sizeContainer(200));
    f.tree.at(drawing).namespace = .svg;
    const shown = try f.tree.element(drawing, "foreignObject", test_tree.block());
    f.tree.at(shown).foreign = .{ .width = 100, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const inside = try ofContainer(&f, shown, 50, test_tree.block());
    try f.start();
    try f.expectWhole();
    try testing.expect(f.doc().tree.of(.{ .id = inside }) != null);
    // It goes into another container, and has no box until that one is laid out.
    f.tree.remove(drawing);
    f.removed(body, drawing);
    const around = try f.tree.element(body, "div", sizeContainer(300));
    f.inserted(body, around);
    try f.tree.insertBefore(around, drawing, 0);
    f.inserted(around, drawing);
    try f.expectWhole();
    try testing.expect(f.doc().tree.of(.{ .id = inside }) != null);
    try testing.expectEqual(@as(f64, 100), (try f.rect(inside)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a foreignObject is no size container, whatever its style says: while a pseudo-element of it waits for the size of its drawing, something of the foreignObject is another one (GitHub #1366, #1117)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", sizeContainer(100));
    f.tree.at(around).style.width = LayoutLength.fixed(400);
    const drawing = try f.tree.element(around, "svg", sized(test_tree.block(), 200, 50));
    f.tree.at(drawing).namespace = .svg;
    const shown = try f.tree.element(drawing, "foreignObject", sizeContainer(null));
    f.tree.at(shown).foreign = .{ .width = 400, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const before = try f.tree.create(.{ .kind = .before, .text = "X", .style = test_tree.block(), .of_container = 50 });
    try f.tree.insertBefore(shown, before, 0);
    const beside = try f.tree.element(body, "p", sized(test_tree.block(), null, 10));
    try f.start();
    try testing.expectEqual(@as(f64, 200), (try f.rect(before)).width);
    // (Something in no container, so that a round of the pass comes before the one that reads the others.)
    f.tree.at(beside).style.height = LayoutLength.fixed(20);
    f.restyled(beside);
    f.restyled(shown);
    f.tree.at(drawing).style = sizeContainer(50);
    f.tree.at(drawing).style.width = LayoutLength.fixed(200);
    f.restyled(drawing);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(before)).width);
}

test "a foreignObject that had a box elsewhere for a while, and is in its drawing again, is made again there (GitHub #1117)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    const drawing = try f.tree.element(body, "svg", test_tree.block());
    f.tree.at(drawing).namespace = .svg;
    const shown = try f.tree.element(drawing, "foreignObject", test_tree.block());
    f.tree.at(shown).foreign = .{ .width = 100, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const holder = try f.tree.element(body, "div", test_tree.block());
    const group = try f.tree.element(holder, "g", test_tree.block());
    const passes = try f.tree.element(group, "g", test_tree.block());
    try f.start();
    // It goes into an element that has no box any more, in one that comes to the drawing: it has a box where that one was, until its leaving is read.
    f.tree.remove(shown);
    try f.tree.insertBefore(passes, shown, 0);
    f.tree.remove(group);
    try f.tree.insertBefore(drawing, group, 0);
    f.tree.at(passes).style = test_tree.contents();
    f.restyled(passes);
    f.removed(drawing, shown);
    f.inserted(passes, shown);
    f.removed(holder, group);
    f.inserted(drawing, group);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(shown)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a foreignObject that left its drawing and came back has another box there: what was said of what is in it while it was elsewhere was said of no box (GitHub #1366, #1117)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    // (A document with a size container: what a node left in another place is of no use there.)
    _ = try f.tree.element(body, "div", sizeContainer(200));
    const drawing = try f.tree.element(body, "svg", test_tree.block());
    f.tree.at(drawing).namespace = .svg;
    const shown = try f.tree.element(drawing, "foreignObject", test_tree.block());
    f.tree.at(shown).foreign = .{ .width = 100, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const inside = try f.tree.element(shown, "div", test_tree.contents());
    const group = try f.tree.element(body, "g", test_tree.block());
    try f.start();
    try f.expectWhole();
    f.tree.at(inside).style = test_tree.block();
    f.restyled(inside);
    // It goes into an element that comes to the drawing, and has its box where it was until the report of its leaving is read.
    f.tree.remove(shown);
    f.removed(drawing, shown);
    try f.tree.insertBefore(group, shown, 0);
    f.inserted(group, shown);
    f.tree.remove(group);
    f.removed(body, group);
    try f.tree.insertBefore(drawing, group, 0);
    f.inserted(drawing, group);
    try f.expectWhole();
    try testing.expect(f.doc().tree.of(.{ .id = inside }) != null);
    try testing.expectEqual(@as(f64, 100), (try f.rect(inside)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a foreignObject that comes to a drawing in an element that was in another drawing's one, which leaves that in the same batch, has its box there (GitHub #1117)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    // (A document with a size container: what a node left in another place is of no use there.)
    _ = try f.tree.element(body, "div", sizeContainer(200));
    // The drawing that it comes to is asked before the one that it was in.
    const to = try f.tree.element(body, "svg", test_tree.block());
    const from = try f.tree.element(body, "svg", test_tree.block());
    const holder = try f.tree.element(from, "foreignObject", test_tree.block());
    const group = try f.tree.element(holder, "g", test_tree.block());
    const shown = try f.tree.element(group, "foreignObject", test_tree.block());
    for ([_]u64{ to, from }) |drawing| f.tree.at(drawing).namespace = .svg;
    for ([_]u64{ holder, shown }) |foreign| f.tree.at(foreign).foreign = .{ .width = 100, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const elsewhere = try f.tree.element(body, "div", test_tree.block());
    try f.start();
    f.tree.remove(group);
    f.removed(holder, group);
    try f.tree.insertBefore(to, group, 0);
    f.inserted(to, group);
    f.tree.remove(holder);
    f.removed(from, holder);
    try f.tree.insertBefore(elsewhere, holder, 0);
    f.inserted(elsewhere, holder);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(shown)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a foreignObject that comes so to a drawing with a new one of its own before it has its box there too (GitHub #1482)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    // (A document with a size container: what a node left in another place is of no use there.)
    _ = try f.tree.element(body, "div", sizeContainer(200));
    // The drawing that it comes to is asked before the one that it was in.
    const to = try f.tree.element(body, "svg", test_tree.block());
    const from = try f.tree.element(body, "svg", test_tree.block());
    const holder = try f.tree.element(from, "foreignObject", test_tree.block());
    const group = try f.tree.element(holder, "g", test_tree.block());
    const shown = try f.tree.element(group, "foreignObject", test_tree.block());
    for ([_]u64{ to, from }) |drawing| f.tree.at(drawing).namespace = .svg;
    for ([_]u64{ holder, shown }) |foreign| f.tree.at(foreign).foreign = .{ .width = 100, .height = 50, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    const elsewhere = try f.tree.element(body, "div", test_tree.block());
    try f.start();
    f.tree.remove(group);
    f.removed(holder, group);
    // (With this one the drawing's boxes are others whatever else is in it, and are made again before the other drawing gives the element's box up.)
    const own = try f.tree.element(to, "foreignObject", test_tree.block());
    f.tree.at(own).foreign = f.tree.at(shown).foreign;
    f.inserted(to, own);
    try f.tree.insertBefore(to, group, 0);
    f.inserted(to, group);
    f.tree.remove(holder);
    f.removed(from, holder);
    try f.tree.insertBefore(elsewhere, holder, 0);
    f.inserted(elsewhere, holder);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(shown)).width);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "an element that goes into a new one beside it, right after its parent's children got another style, is laid out in that (GitHub #1125)" {
    // The new element was in no document and never had a style: nobody is told of what comes into it. And that its old parent's children have another
    // style is said of those that are there by now.
    for ([_]bool{ false, true }) |tells_less| {
        var f = try Fixture.init();
        defer f.deinit();
        f.marks = tells_less;
        _, const body = try test_tree.page(&f.tree);
        const list = try f.tree.element(body, "div", test_tree.block());
        const row = try f.tree.element(list, "div", test_tree.block());
        const word = try f.tree.element(row, "span", test_tree.inlineBox());
        _ = try f.tree.text(word, "XXXX");
        const other = try f.tree.element(list, "div", test_tree.block());
        _ = try f.tree.text(other, "X");
        try f.start();
        // What is in the row has another style because the row has: that is said when the row's is read.
        f.reportWhatResolves();
        try testing.expectEqual(@as(f64, 40), (try f.rect(word)).width);
        const full = f.layout.full_passes;
        for ([_]u64{ row, word }) |id| f.tree.at(id).style.font_size = 20;
        f.mutated(list, .inherited);
        const around = try f.tree.create(.{ .kind = .element, .name = "section", .has_style = true, .style = test_tree.block() });
        f.tree.remove(row);
        f.removed(list, row);
        try f.tree.insertBefore(around, row, 0);
        f.inserted(around, row);
        try f.tree.insertBefore(list, around, other);
        f.inserted(list, around);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 80), (try f.rect(word)).width);
        try testing.expectEqual(full, f.layout.full_passes);
    }
}

test "a details element that was display: contents elsewhere and is in a select now: what leaves it has the select's labels measured again (GitHub #1050)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const select = try f.tree.element(body, "select", test_tree.inlineBlock());
    const option = try f.tree.element(select, "option", test_tree.block());
    _ = try f.tree.text(option, "X");
    const details = try f.tree.element(body, "details", test_tree.contents());
    const long = try f.tree.element(details, "div", test_tree.block());
    _ = try f.tree.text(long, "XXXXXXXXXXXX");
    try f.start();
    const narrow = (try f.rect(select)).width;
    f.tree.remove(details);
    f.removed(body, details);
    try f.tree.insertBefore(option, details, 0);
    f.inserted(option, details);
    try f.expectWhole();
    try testing.expect((try f.rect(select)).width > narrow);
    f.tree.remove(long);
    f.removed(details, long);
    try f.expectWhole();
    try testing.expectEqual(narrow, (try f.rect(select)).width);
}

test "a `display: contents` in a size container that is `none` now takes its children's boxes, where a round of the pass before its own asked it for its style (GitHub #1121, #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const container = try f.tree.element(body, "div", sizeContainer(null));
    const around = try f.tree.element(container, "div", test_tree.contents());
    _ = try f.tree.element(around, "p", sized(test_tree.block(), null, 10));
    const hidden = try f.tree.element(around, "div", test_tree.none());
    const leaves = try f.tree.element(hidden, "p", sized(test_tree.block(), null, 5));
    try f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(container)).height);
    // Its leaving is read once it has a box where it is now, which is in no
    // container, and asks what it was in.
    f.tree.remove(leaves);
    f.removed(hidden, leaves);
    try f.tree.insertBefore(body, leaves, 0);
    f.inserted(body, leaves);
    f.restyled(leaves);
    f.tree.at(around).style.display.box = .none;
    f.restyled(around);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 0), (try f.rect(container)).height);
}

test "what is in a details element that a batch opens takes its style, though the batch told of it before it opened (GitHub #1121)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var closed = test_tree.block();
    closed.details = true;
    const details = try f.tree.element(body, "details", closed);
    const inside = try f.tree.element(details, "div", test_tree.block());
    const passes = try f.tree.element(body, "div", test_tree.contents());
    const p = try f.tree.element(passes, "p", test_tree.block());
    _ = try f.tree.text(p, "XX");
    try f.start();
    // Told of while it is closed: something in it, and something in what will be in it
    // when that is read.
    for ([_]u64{ inside, passes }) |parent| {
        const more = try f.tree.element(parent, "p", test_tree.none());
        f.inserted(parent, more);
        f.restyled(more);
    }
    f.tree.remove(passes);
    f.removed(body, passes);
    try f.tree.insertBefore(inside, passes, 0);
    f.inserted(inside, passes);
    // Its box is made anew: open, and on a line. `p` has its box in it still, and
    // another font.
    f.tree.at(details).style = test_tree.inlineBox();
    f.tree.at(details).style.details = true;
    f.tree.at(details).style.details_open = true;
    f.restyled(details);
    f.tree.at(p).style.font_size = 20;
    f.restyled(passes);
    f.tell(passes, .inherited, 0);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).height);
}

test "a details without a box of its own in an inline box whose style is another one: what it holds is laid out again with the box of nobody around that, closed or open (GitHub #2464)" {
    for ([_]bool{ false, true }) |is_open| for (0..5) |way| {
        errdefer std.debug.print("{s}, way {d}\n", .{ if (is_open) "open" else "closed", way });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const around = try f.tree.element(body, "span", test_tree.inlineBox());
        var style = test_tree.contents();
        style.details = true;
        style.details_open = is_open;
        const details = try f.tree.element(around, "details", style);
        _ = try f.tree.text(try f.tree.element(details, "summary", test_tree.block()), "X");
        const outer = try f.tree.element(details, "div", test_tree.block());
        const inner = try f.tree.element(outer, "div", sized(test_tree.block(), null, 10));
        try f.start();
        // (Asked for, it is laid out also where nobody sees it.)
        _ = try f.rect(inner);
        try f.expectWhole();
        const own = &f.tree.at(around).style;
        switch (way) {
            0 => own.margin[3] = LayoutLength.fixed(5),
            1 => own.font_size = 20,
            2 => own.line_height = .{ .kind = .length, .value = 30 },
            3 => own.text_align = .center,
            else => own.direction = .rtl,
        }
        f.restyled(around);
        try f.expectWhole();
        // What is in there has its own changes, before and behind.
        f.tree.at(inner).style.height = LayoutLength.fixed(30);
        f.restyled(inner);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 30), (try f.rect(outer)).height);
    };
}

test "a table whose borders collapse is an item: its container hears that they are others, though what is in it wants the width that it did (GitHub #2472)" {
    for ([_]bool{ false, true }) |by_style| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        // (Between two sides, so that nothing else in the page has it laid out again.)
        var row_of = flexbox(.row);
        row_of.position = .fixed;
        row_of.inset = .{ LayoutLength.fixed(30), LayoutLength.fixed(200), LayoutLength.fixed(200), LayoutLength.fixed(14) };
        const around = try f.tree.element(body, "div", row_of);
        var table_style = test_tree.block();
        table_style.display.inner = .table;
        table_style.border_collapse = true;
        const table = try f.tree.element(around, "div", table_style);
        _ = try f.tree.text(table, "XXXX");
        var style = test_tree.block();
        style.display = .{ .box = .internal, .internal = .table_row };
        style.border = .{ 0, 4, 0, 4 };
        const row = try f.tree.element(table, "div", style);
        try f.start();
        try testing.expectEqual(@as(f64, 44), (try f.rect(table)).width);
        if (by_style) {
            f.tree.at(row).style.border = @splat(0);
            f.restyled(row);
        } else {
            f.tree.remove(row);
            f.removed(table, row);
        }
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 40), (try f.rect(table)).width);
    }
}

test "a fuzz round that once ended with a box that was to be laid out still (version 32, with subgrids; GitHub #2491)" {
    try fuzzRoundWith(0x9c21b6884a347ace, 32, .{ .subgrids = true, .marks = false, .changes = 40 });
}

test "a fuzz round that once differed (version 28): how wide a list box was whose lines go down was compared with all that is in it, and not with the rows that it shows (GitHub #2451)" {
    try fuzzRoundWith(0xc5b5f4062787a0aa, 28, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 47): the borders of a table that is an item were others, and its container was not told (GitHub #2472)" {
    try fuzzRoundWith(0xba966352516e1821, 47, .{ .marks = true, .changes = 3 });
}

test "a pass that the source finds outdated is made again, whole (GitHub #1046)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 10, 10));
    try f.start();
    f.tree.at(p).style.width = LayoutLength.fixed(20);
    f.restyled(p);
    f.tree.outdated = true;
    try f.expectWhole();
    try testing.expectEqual(@as(u64, 2), f.layout.passes);
    try testing.expectEqual(@as(u64, 2), f.layout.full_passes);
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).width);
}

// ---------------------------------------------------------------------------
// The fuzz: random trees, random reported mutations, reads between them.
// ---------------------------------------------------------------------------

const Fuzz = struct {
    f: *Fixture,
    rand: std.Random,
    /// The live elements and texts (not the html and body), by id.
    elements: std.ArrayList(u64) = .empty,
    texts: std.ArrayList(u64) = .empty,
    pseudos: std.ArrayList(u64) = .empty,
    /// Version 36: the containers of columns that the round begins with, and the blocks in them.
    blocks: std.ArrayList(u64) = .empty,
    /// Version 20: what was taken out, to be put back.
    out: std.ArrayList(u64) = .empty,
    /// Version 30: the grids that the styles have.
    grids: std.heap.ArenaAllocator = .init(testing.allocator),
    body: u64,
    /// The generator's version: a seed that once differed replays under the
    /// version it was found with (1: no pseudo-elements, no quirks, the
    /// first properties; 2: the rest of the properties, pseudo-elements,
    /// quirks; 3: insertions and removals reported with the child, comments,
    /// subtrees built before their insertion, removed nodes freed; 4: an
    /// element inserted under a connected parent is also reported `.style`,
    /// as Crane's style invalidation reports it - style/invalidation.zig
    /// markInserted: its new place may restyle it, which nothing else
    /// reports when it moved out of the element whose `.inherited` change
    /// reached it; 5: relatively positioned boxes are moved, by lengths and
    /// percentages, both sides of an axis at once now and then; 6: a quarter
    /// of the boxes clip and a quarter are out of the flow, so that they are
    /// in one another at every depth, with and without a containing block
    /// between them; 7: the same changes, from a source that reports what it
    /// resolves while a pass reads it, to a layout that keeps few reports; 8:
    /// from one that numbers its styles, which few of the elements have to
    /// themselves; 9: some elements are details or summaries, some boxes skip
    /// their contents, and now and then a box is asked for that has none for
    /// being skipped; 10: the boxes of 8, of which a third clip or scroll, by
    /// the axis, and a third are lower than what is in them; 11: and a third
    /// are right-to-left; 12: all of 9 and 11; 13: and where a box clips is
    /// another edge, moved out, and some boxes have layout or paint
    /// containment, which hold the fixed ones in them; 14: the positioned
    /// boxes have insets on any side, automatic margins and sizes; 15: a third
    /// of the elements are buttons and fields, on lines and higher than what is
    /// in them, some boxes are inline-blocks, flex or grid containers, and a
    /// positioned one knows whether it was inline; 16: and some lengths are
    /// calculations, whose steps are at one place or another; 17: and half of
    /// the positioned ones are in the top layer, some with a ::backdrop, in an
    /// order that changes; what is at a point is compared too; 18: and a fifth
    /// of the blocks are size containers, which decide the width of a third of
    /// what is in them; 19: and some elements are selects, of the options that
    /// are put into them; 20: and what is taken out may be put back, now or after a
    /// read, half of it from another document, where it changed and nobody was
    /// told; 21: and a third of the blocks are list items, and a quarter of the
    /// boxes have a least height above most of their contents'; 22: soft hyphens and
    /// `<wbr>`s; 23: boxes that are transformed, or hold or stack what is in them;
    /// 24: and a third of the block containers are held to so many lines; 25: and
    /// words of Hebrew, Arabic and numbers, in boxes with any `unicode-bidi`; 26:
    /// and half of the boxes that can be one are flex containers, of every kind,
    /// whose items have factors, bases, orders and alignments; 27: and the least or
    /// the largest size of some is what is in them, and the height of some a part of
    /// another's; 28: and positioned boxes are aligned in their containing blocks, in
    /// grids too; 29: and a fifth of the elements are svg elements, in which half of the
    /// others are foreignObjects, which the drawing makes larger, turns and moves; 30: and
    /// some sizes are `stretch`, and what is in some blocks stands in their middle or at
    /// their end; 31: and half of those that were flex containers are grids, which say
    /// something of their tracks, and some of the boxes say where they are to be in one;
    /// 34: and half of the elements are fieldsets and legends; 37: and pseudo-elements have
    /// pictures among what is written in them, and a third of them are markers, in their
    /// items or beside them;
    /// 44: and some boxes have columns, and say where these end; 45: with tables in them; 46:
    /// and most have the style that an element has of itself but for a few properties, of which
    /// a change is one: the others change all of a style, and what one property does alone is
    /// hidden by the rest; 47: 45, with fieldsets, legends and pictures among them; 50: 46, and
    /// half of the elements are selects, most of which show their options in rows, options,
    /// groups of these and legends, with labels and numbers of rows that change; 51: 45, and the
    /// first and the last line of many boxes end with their letters; 52: 46, in which the lines of
    /// a quarter of the elements run in any of the five ways, and those of the page now and then in
    /// another than before; 53: 47 with such lines).
    version: u8 = 2,
    /// `Model.subgrids`.
    subgrids: bool = false,
    /// `Model.lines`.
    lines: bool = false,
    /// `Model.anchors`: how many questions it has made so.
    anchors: ?*usize = null,
    /// The page's own fonts of a round with extremes.
    fonts: ?*[font_scales.len]TestFonts = null,
    /// `Model.extremes`: how many numbers it has made so.
    extremes: ?*usize = null,
    /// Version 8: the styles most of the elements have.
    few: [6]LayoutStyle = undefined,
    /// `chooseFew`; none in a round of few changes, whose random numbers stay
    /// what they were.
    few_nodes: [3]u64 = undefined,
    few_count: usize = 0,
    /// An element inserted or moved under a connected parent is also
    /// reported `.style` (`insertedStyle`), whatever the version: the random
    /// rounds of version 2 since GitHub #606 (version 4 always). Off for a
    /// replay of a seed found without it, which keeps its exact reports.
    inserted_style: bool = false,

    /// min(10%, 30px) and max(20%, 50px), twice, and others.
    const calculations = [_][6]platform.LayoutStep{
        .{ .{ .percent = 10 }, .{ .px = 30 }, .{ .kind = .min }, .{ .percent = 20 }, .{ .px = 50 }, .{ .kind = .max } },
        .{ .{ .percent = 10 }, .{ .px = 30 }, .{ .kind = .min }, .{ .percent = 20 }, .{ .px = 50 }, .{ .kind = .max } },
        .{ .{ .percent = 10 }, .{ .px = 5 }, .{ .kind = .min }, .{ .percent = 60 }, .{ .px = 50 }, .{ .kind = .max } },
    };

    const words = [_][]const u8{ "X", "XX", "XXX XX", "X X X X", "XXXXXXXXXXXX", " ", "  X  ", "" };

    fn deinit(self: *Fuzz) void {
        self.elements.deinit(testing.allocator);
        self.texts.deinit(testing.allocator);
        self.pseudos.deinit(testing.allocator);
        self.out.deinit(testing.allocator);
        self.blocks.deinit(testing.allocator);
        self.grids.deinit();
    }

    fn hasLegends(self: *const Fuzz) bool {
        return self.version >= 34 and self.version < 44 or self.version == 47 or self.version == 53;
    }

    fn hasPictures(self: *const Fuzz) bool {
        return self.version >= 37 and self.version < 44 or self.version == 47 or self.version == 53;
    }

    /// Whether most of the styles differ from the element's own in a few properties.
    fn isCalm(self: *const Fuzz) bool {
        return self.version >= 46 and self.version != 47 and self.version != 51 and self.version != 53;
    }

    /// Whether lines run in more ways than one all over the page.
    fn hasTurns(self: *const Fuzz) bool {
        return self.version == 53 or self.version == 52;
    }

    fn chooseLines(self: *Fuzz) LayoutStyle.WritingMode {
        return ([_]LayoutStyle.WritingMode{ .horizontal_tb, .vertical_rl, .vertical_lr, .sideways_rl, .sideways_lr })[self.rand.uintLessThan(usize, 5)];
    }

    /// Whether the version has details elements and contents that are skipped.
    fn skipsContents(self: *const Fuzz) bool {
        return self.version == 9 or self.version >= 12;
    }

    /// A style for an element called `local`.
    fn styleOf(self: *Fuzz, local: []const u8) LayoutStyle {
        var s = if (self.isCalm()) self.calmStyleOf(local) else self.wildStyleOf(local);
        if (self.hasTurns() and self.rand.uintLessThan(u8, 4) == 0) {
            s.writing_mode = self.chooseLines();
            s.combines = (s.writing_mode == .vertical_rl or s.writing_mode == .vertical_lr) and self.rand.uintLessThan(u8, 3) == 0;
        }
        if (self.extremes != null and self.rand.boolean()) for (0..1 + self.rand.uintLessThan(usize, 3)) |_| self.asExtreme(&s);
        if (self.anchors != null) self.asAnchored(&s) catch {};
        return s;
    }

    /// Names, and boxes that are placed by them: the insets, the margins and the sizes by an anchor's sides and sizes, an area beside it, other ways where there is no room.
    fn asAnchored(self: *Fuzz, s: *LayoutStyle) !void {
        const r = self.rand;
        const room = self.grids.allocator();
        const Anchors = platform.LayoutAnchors;
        const Name = Anchors.Name;
        var out: Anchors = .{};
        const some = try room.alloc(Name, 4);
        for (some) |*name| name.* = .{ .name = 1 + r.uintLessThan(u64, 3), .tree = r.uintLessThan(u64, 2) };
        if (r.uintLessThan(u8, 3) == 0) {
            out.names = some.ptr;
            out.name_count = 1 + r.uintLessThan(u32, 2);
        }
        if (r.uintLessThan(u8, 8) == 0) {
            if (r.boolean()) some[3].name = 0;
            out.scopes = some[2..].ptr;
            out.scope_count = 1 + r.uintLessThan(u32, 2);
        }
        out.sight = @bitCast(r.uintLessThan(u8, 8));
        if (r.uintLessThan(u8, 3) == 0) {
            self.anchors.?.* += 1;
            s.position = if (r.uintLessThan(u8, 4) == 0) .fixed else .absolute;
            // ("The box is ... blockified", as whoever says a style has it: CSS Display 4 2.7. No positioned box is a part of a table.)
            s.float = .none;
            if (s.display.box == .internal) s.display = .{ .outer = .block, .inner = .flow } else if (s.display.box == .normal and s.display.outer == .inline_) {
                s.display.outer = .block;
                s.display.was_inline = true;
                if (s.display.inner == .flow_root) s.display.inner = .flow;
            }
            out.around = &[1]Name{.{ .tree = 1, .name = 0 }};
            out.around_count = 1;
            const plain = s.*;
            try self.askAnchors(s, &out);
            if (r.boolean()) {
                const options = try room.alloc(Anchors.Option, 1 + r.uintLessThan(usize, 3));
                for (options) |*option| {
                    option.* = .{};
                    // (As an `@position-try` rule has it, whose name may be nobody's: the box's style with other insets, sizes and anchors.)
                    const way = r.uintLessThan(u8, 8);
                    if (way < 3) {
                        const its = try room.create(LayoutStyle);
                        its.* = plain;
                        for (&its.inset) |*side| if (r.boolean()) {
                            side.* = if (r.boolean()) .{} else .fixed(@floatFromInt(r.uintLessThan(u32, 60)));
                        };
                        for ([_]*LayoutLength{ &its.width, &its.height }) |size| if (r.uintLessThan(u8, 3) == 0) {
                            size.* = .fixed(@floatFromInt(r.uintLessThan(u32, 90)));
                        };
                        var says: Anchors = .{ .around = out.around, .around_count = out.around_count };
                        if (r.boolean()) try self.askAnchors(its, &says);
                        const kept = try room.create(Anchors);
                        kept.* = says;
                        its.anchors = kept;
                        option.style = its;
                    }
                    option.is_none = way == 3;
                    if (way == 4) option.area = self.areaOf() else if (way > 4 or r.boolean()) {
                        option.tactic_count = 1 + r.uintLessThan(u8, 3);
                        for (&option.tactics) |*tactic| tactic.* = r.enumValue(Anchors.Tactic);
                    }
                }
                out.options = options.ptr;
                out.option_count = @intCast(options.len);
                out.order = r.enumValue(Anchors.Order);
            }
        }
        const kept = try room.create(Anchors);
        kept.* = out;
        s.anchors = kept;
    }

    /// What box `s` asks for as `out` says it: its default anchor, its insets, its margins and its sizes by an anchor's, an area beside it or the middle of it.
    fn askAnchors(self: *Fuzz, s: *LayoutStyle, out: *platform.LayoutAnchors) !void {
        const r = self.rand;
        const room = self.grids.allocator();
        const Anchors = platform.LayoutAnchors;
        out.default = r.enumValue(Anchors.Default);
        out.default_name = .{ .name = 1 + r.uintLessThan(u64, 3), .tree = r.uintLessThan(u64, 2) };
        if (self.elements.items.len != 0) out.implicit = .{ .id = self.elements.items[r.uintLessThan(usize, self.elements.items.len)] };
        const questions = try room.alloc(Anchors.Question, 6);
        var steps: std.ArrayList(platform.LayoutStep) = .empty;
        if (s.step_count != 0) try steps.appendSlice(room, s.steps.?[0..s.step_count]);
        for (questions, 0..) |*question, i| {
            question.* = .{ .name = if (r.boolean()) .{} else .{ .name = 1 + r.uintLessThan(u64, 3), .tree = r.uintLessThan(u64, 2) }, .what = r.enumValue(Anchors.Question.What), .part = r.float(f64) };
            if (i > 2) question.what = @fromBackingInt(@backingInt(Anchors.Question.What.size) + r.uintLessThan(u8, 7));
            const slots = [_]*platform.LayoutLength{ &s.width, &s.height, &s.min_width, &s.min_height, &s.max_width, &s.max_height };
            const own = if (i < 3) &s.inset[r.uintLessThan(usize, 4)] else if (r.uintLessThan(u8, 4) == 0) &s.margin[r.uintLessThan(usize, 4)] else slots[r.uintLessThan(usize, 6)];
            if (r.uintLessThan(u8, 3) == 0) continue;
            const first = steps.items.len;
            const instead = r.boolean();
            if (instead) try steps.append(room, .{ .px = 7, .percent = if (r.boolean()) 10 else 0 });
            try steps.append(room, .{ .kind = .question, .px = @floatFromInt(i), .count = @intFromBool(instead) });
            if (r.boolean()) try steps.appendSlice(room, &.{ .{ .px = 20, .percent = if (r.boolean()) 30 else 0 }, .{ .kind = if (r.boolean()) .max else .add } });
            own.* = .{ .kind = .length, .has_percent = true, .first_step = @intCast(first), .step_count = @intCast(steps.items.len - first) };
        }
        s.steps = steps.items.ptr;
        s.step_count = @intCast(steps.items.len);
        out.questions = questions.ptr;
        out.question_count = 6;
        if (r.boolean()) out.area = self.areaOf();
        for ([_]*platform.LayoutAlign{ &s.justify_self, &s.align_self }) |own| if (r.uintLessThan(u8, 4) == 0) {
            own.* = .{ .position = .center, .by_anchor = true, .safe = r.uintLessThan(u8, 4) == 0 };
        };
    }

    fn areaOf(self: *Fuzz) platform.LayoutAnchors.Area {
        const keywords = [_][]const u8{ "start", "span-end", "self-end", "span-self-start", "center", "span-all" };
        const sides = [2][5][]const u8{ .{ "left", "span-right", "x-start", "self-x-end", "span-all" }, .{ "top", "span-bottom", "span-y-end", "self-y-start", "center" } };
        const r = self.rand;
        if (r.boolean()) return .of(keywords[r.uintLessThan(usize, 6)], keywords[r.uintLessThan(usize, 6)]);
        return .of(sides[0][r.uintLessThan(usize, 5)], sides[1][r.uintLessThan(usize, 5)]);
    }

    /// The numbers of a style that a page can make as large and as small as a number is, each within what the protocol says of it (`platform.max_layout_length`; what is no number is 0 by then).
    const Numbers = struct {
        const lengths = .{ "width", "height", "min_width", "min_height", "max_width", "max_height", "padding", "column_gap", "row_gap", "flex_basis" };
        const signed_lengths = .{ "margin", "inset", "text_indent" };
        const sizes = .{ "border", "font_size", "aspect_ratio", "contain_intrinsic_width", "contain_intrinsic_height", "column_width", "column_height", "border_spacing", "flex_grow", "flex_shrink", "box_flex", "tab_size", "overflow_clip_margin" };
        const signed = .{ "letter_spacing", "word_spacing" };
        const counts = .{ "column_count", "orphans", "widows", "flex_line_count", "line_clamp" };
        const orders = .{ "order", "box_order", "z_index" };
        const all = lengths ++ signed_lengths ++ sizes ++ signed ++ counts ++ orders;
    };

    fn extremeSize(self: *Fuzz, signed: bool) f64 {
        const most = platform.max_layout_length;
        const sizes = [_]f64{ 0, std.math.floatTrueMin(f64), 1e-9, 1.0 / 3.0, 32_767.984375, 1e7 / 3.0, most / 2, most - 0.1, most };
        const size = sizes[self.rand.uintLessThan(usize, sizes.len)];
        return if (signed and self.rand.boolean()) -size else size;
    }

    fn asExtreme(self: *Fuzz, s: *LayoutStyle) void {
        self.extremes.?.* += 1;
        const chosen = self.rand.uintLessThan(usize, Numbers.all.len + 4);
        if (chosen == Numbers.all.len) s.line_height = .{ .kind = if (self.rand.boolean()) .number else .length, .value = self.extremeSize(false) };
        if (chosen == Numbers.all.len + 1) s.vertical_align = .{ .kind = .length, .length = self.extreme(LayoutLength, true) };
        // (These two are together more often than not: an installed font that stands beside the page's own has letters of another size by the second.)
        if (chosen > Numbers.all.len + 1) {
            if (self.rand.boolean()) s.fonts = &self.fonts.?[self.rand.uintLessThan(usize, self.fonts.?.len)].fonts;
            if (self.rand.boolean()) s.font_size_adjust = ([_]f64{ 0, std.math.floatTrueMin(f64), 0.5, 1e7, 1e300, std.math.inf(f64) })[self.rand.uintLessThan(usize, 6)];
        }
        inline for (Numbers.all, 0..) |name, i| if (i == chosen) {
            const is_signed = comptime isAmong(name, Numbers.signed_lengths ++ Numbers.signed);
            const own = &@field(s, name);
            switch (@typeInfo(@TypeOf(own.*))) {
                .array => own[self.rand.uintLessThan(usize, own.len)] = self.extreme(std.meta.Child(@TypeOf(own.*)), is_signed),
                else => own.* = self.extreme(@TypeOf(own.*), is_signed),
            }
        };
    }

    fn isAmong(comptime name: []const u8, comptime names: anytype) bool {
        for (names) |one| if (std.mem.eql(u8, one, name)) return true;
        return false;
    }

    fn extreme(self: *Fuzz, comptime Number: type, signed: bool) Number {
        const r = self.rand;
        if (Number == LayoutLength) return switch (r.uintLessThan(u8, 3)) {
            0 => .fixed(self.extremeSize(signed)),
            1 => .percentage(self.extremeSize(signed)),
            else => .{ .kind = .length, .has_percent = true, .px = self.extremeSize(true), .percent = self.extremeSize(true) },
        };
        return switch (@typeInfo(Number)) {
            .float => @floatCast(self.extremeSize(signed)),
            // (A count is one at least, and an order any.)
            else => if (@typeInfo(Number).int.signedness == .signed) ([_]Number{ std.math.minInt(Number), -1, 0, std.math.maxInt(Number) })[r.uintLessThan(usize, 4)] else ([_]Number{ 1, 2, 1000, std.math.maxInt(u16) })[r.uintLessThan(usize, 4)],
        };
    }

    /// Version 36: that of a block, or of an inline box, but for a few properties, as most elements of a page have it.
    fn calmStyleOf(self: *Fuzz, local: []const u8) LayoutStyle {
        const r = self.rand;
        const wild = self.wildStyleOf(local);
        var s = if (r.uintLessThan(u8, 5) == 0) test_tree.inlineBox() else test_tree.block();
        if (r.uintLessThan(u8, 4) == 0 or wild.details) self.take(&s, &wild, "display");
        const is_block = s.display.box == .normal and s.display.outer == .block and s.display.inner == .flow;
        if (is_block and r.uintLessThan(u8, 4) == 0) s.column_count = 1 + r.uintLessThan(u32, 4);
        if (is_block) s.column_span = r.uintLessThan(u8, 6) == 0;
        for (0..r.uintLessThan(usize, 3)) |_| self.takeOne(&s, &wild);
        if (self.hasFormulas()) self.asFormula(&s);
        return s;
    }

    fn wildStyleOf(self: *Fuzz, local: []const u8) LayoutStyle {
        var s = self.style();
        if (self.lines) self.asOnLines(&s);
        if (!self.skipsContents()) return s;
        if (std.mem.eql(u8, local, "fieldset")) asFieldset(&s);
        if (std.mem.eql(u8, local, "details")) {
            s.details = true;
            s.details_open = self.rand.boolean();
        } else if (self.rand.uintLessThan(u8, 20) == 0) {
            s.content_visibility_hidden = true;
            s.size_containment = .size;
            s.contained = true;
            s.paint_containment = true;
            s.layout_containment = true;
        }
        return s;
    }

    /// Most of the elements are floats of several sizes, one below the other or not, or stand on a line: boxes that are lower and higher than its letters, and
    /// letters of several sizes.
    fn asOnLines(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        const width = LayoutLength.fixed(@floatFromInt(10 + 10 * r.uintLessThan(u32, 24)));
        const height = LayoutLength.fixed(@floatFromInt(1 + r.uintLessThan(u32, 60)));
        switch (r.uintLessThan(u8, 8)) {
            0, 1 => {
                s.* = test_tree.block();
                s.float = if (r.uintLessThan(u8, 3) == 0) .right else .left;
                if (r.boolean()) s.clear = if (r.boolean()) .left else .both;
            },
            2, 3 => {
                s.* = test_tree.inlineBlock();
                s.vertical_align = .{ .kind = ([_]platform.LayoutVerticalAlign.Kind{ .baseline, .baseline, .top, .bottom, .middle, .sub })[r.uintLessThan(usize, 6)] };
            },
            4, 5 => {
                s.* = test_tree.inlineBox();
                s.font_size = @floatFromInt(4 + r.uintLessThan(u32, 50));
                return;
            },
            // Blocks around those whose lines begin and end with their letters, with something between now and then.
            6 => {
                s.* = test_tree.block();
                s.text_box_trim_start = r.uintLessThan(u8, 3) != 0;
                s.text_box_trim_end = r.uintLessThan(u8, 3) != 0;
                s.text_box_over = r.enumValue(platform.TextEdge);
                s.text_box_under = r.enumValue(platform.TextEdge);
                if (r.uintLessThan(u8, 6) == 0) s.padding[r.uintLessThan(usize, 4)] = LayoutLength.fixed(3);
                return;
            },
            else => return,
        }
        s.width = width;
        if (r.uintLessThan(u8, 5) != 0) s.height = height;
        if (r.uintLessThan(u8, 5) == 0) s.margin[r.uintLessThan(usize, 4)] = LayoutLength.fixed(@floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 40))) - 10));
    }

    /// The `display` that the layout is told for a fieldset (dom.layout_source `asFieldset`).
    fn asFieldset(s: *LayoutStyle) void {
        const display = &s.display;
        if (display.box == .none or display.box == .contents or (display.box == .normal and (display.inner == .flex or display.inner == .grid))) return;
        const on_a_line = display.box == .normal and display.outer == .inline_;
        display.* = .{ .outer = if (on_a_line) .inline_ else .block, .inner = .flow_root, .list_item = display.list_item, .was_inline = display.was_inline };
    }

    /// On which side of its fieldset legend `id` is.
    fn alignLegend(self: *Fuzz, id: u64) !void {
        const sides = [_][]const u8{ "left", "center", "right", "Right", "justify", "" };
        try self.f.tree.setAttribute(id, "align", sides[self.rand.uintLessThan(usize, sides.len)]);
    }

    /// What a new element is called.
    fn newName(self: *Fuzz) []const u8 {
        if (!self.skipsContents()) return "div";
        if (self.version == 50 and self.rand.boolean()) return ([_][]const u8{ "select", "select", "option", "option", "option", "option", "optgroup", "optgroup", "legend" })[self.rand.uintLessThan(usize, 9)];
        if (self.isCalm() and self.rand.uintLessThan(u8, 4) != 0) return "div";
        if (self.hasLegends() and self.rand.boolean()) return if (self.rand.boolean()) "fieldset" else "legend";
        if (self.drawsTables() and self.rand.boolean()) return ([_][]const u8{ "td", "th", "td", "col", "colgroup", "table" })[self.rand.uintLessThan(usize, 6)];
        if (self.version >= 29 and self.rand.uintLessThan(u8, 5) == 0) return "svg";
        if (self.version >= 22 and self.rand.uintLessThan(u8, 5) == 0) return "wbr";
        if (self.version >= 19 and self.rand.uintLessThan(u8, 5) == 0) return "select";
        if (self.version >= 15 and self.rand.uintLessThan(u8, 3) == 0) return if (self.rand.uintLessThan(u8, 3) == 0) "input" else "button";
        return switch (self.rand.uintLessThan(u8, 8)) {
            0, 1 => "details",
            2, 3 => "summary",
            else => "div",
        };
    }

    fn style(self: *Fuzz) LayoutStyle {
        if (self.version == 8 and self.rand.uintLessThan(u8, 4) != 0) return self.few[self.rand.uintLessThan(usize, self.few.len)];
        return self.styleOfItsOwn();
    }

    fn styleOfItsOwn(self: *Fuzz) LayoutStyle {
        const r = self.rand;
        var s = switch (r.uintLessThan(u8, 10)) {
            0, 1, 2, 3 => test_tree.block(),
            4, 5 => test_tree.inlineBox(),
            6 => test_tree.inlineBlock(),
            7 => test_tree.contents(),
            8 => test_tree.none(),
            else => test_tree.block(),
        };
        if (r.uintLessThan(u8, 3) == 0) s.width = LayoutLength.fixed(@floatFromInt(20 + r.uintLessThan(u32, 200)));
        if (r.uintLessThan(u8, 4) == 0) s.height = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 40)));
        if (r.uintLessThan(u8, 4) == 0) {
            for (0..4) |side| s.margin[side] = LayoutLength.fixed(@floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 12))) - 3));
        }
        if (r.uintLessThan(u8, 5) == 0) {
            for (0..4) |side| s.padding[side] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 4)));
        }
        if (r.uintLessThan(u8, 6) == 0) s.border = .{ 1, 1, 1, 1 };
        if (r.uintLessThan(u8, 10) == 0) s.float = if (r.boolean()) .left else .right;
        if (r.uintLessThan(u8, 12) == 0) {
            s.position = if (r.uintLessThan(u8, 3) == 0) .fixed else .absolute;
            s.inset[0] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 50)));
            s.inset[3] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 50)));
        } else if (r.uintLessThan(u8, 10) == 0) {
            s.position = .relative;
        }
        if (r.uintLessThan(u8, 10) == 0) {
            s.overflow_x = .hidden;
            s.overflow_y = .hidden;
        }
        if (r.uintLessThan(u8, 8) == 0) s.font_size = @floatFromInt(8 + r.uintLessThan(u32, 10));
        if (r.uintLessThan(u8, 12) == 0) s.white_space_collapse = .preserve;
        if (r.uintLessThan(u8, 10) == 0) s.text_align = .center;
        if (self.version < 2) return s;
        if (r.uintLessThan(u8, 12) == 0) s.width = LayoutLength.percentage(@floatFromInt(10 + r.uintLessThan(u32, 90)));
        if (r.uintLessThan(u8, 14) == 0) s.height = LayoutLength.percentage(@floatFromInt(10 + r.uintLessThan(u32, 90)));
        if (r.uintLessThan(u8, 14) == 0) s.min_height = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 30)));
        if (r.uintLessThan(u8, 14) == 0) s.max_width = LayoutLength.fixed(@floatFromInt(20 + r.uintLessThan(u32, 100)));
        if (r.uintLessThan(u8, 10) == 0) s.box_sizing = .border_box;
        if (r.uintLessThan(u8, 14) == 0) s.line_height = .{ .kind = .number, .value = 1.5 };
        if (r.uintLessThan(u8, 14) == 0) s.text_indent = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 20)));
        if (r.uintLessThan(u8, 14) == 0) s.vertical_align = .{ .kind = if (r.boolean()) .middle else .sub };
        if (r.uintLessThan(u8, 16) == 0) s.aspect_ratio = 2;
        if (r.uintLessThan(u8, 16) == 0) s.margin_trim_block_start = true;
        if (r.uintLessThan(u8, 16) == 0) s.clear = .both;
        if (r.uintLessThan(u8, 16) == 0) s.direction = .rtl;
        if (r.uintLessThan(u8, 20) == 0) s.size_containment = .size;
        if (self.version < 5) return s;
        if (s.position == .static and r.uintLessThan(u8, 5) == 0) s.position = .relative;
        if (s.position == .relative) for (&s.inset) |*inset| {
            const value: f64 = @floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 80))) - 30);
            switch (r.uintLessThan(u8, 5)) {
                0, 1 => {},
                2, 3 => inset.* = LayoutLength.fixed(value),
                else => inset.* = LayoutLength.percentage(value),
            }
        };
        if (self.version < 6) return s;
        if (r.uintLessThan(u8, 4) == 0) {
            s.overflow_x = .hidden;
            s.overflow_y = .hidden;
        }
        if (s.position == .static and r.uintLessThan(u8, 4) == 0) {
            s.position = if (r.uintLessThan(u8, 4) == 0) .fixed else .absolute;
            if (r.boolean()) s.inset[0] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 400)));
            if (r.boolean()) s.inset[3] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 400)));
        }
        if (self.version < 10) return s;
        if (r.uintLessThan(u8, 3) == 0) {
            const axes = [_][2]LayoutStyle.Overflow{ .{ .hidden, .hidden }, .{ .auto, .scroll }, .{ .clip, .clip }, .{ .clip, .visible }, .{ .visible, .clip } };
            s.overflow_x, s.overflow_y = axes[r.uintLessThan(usize, axes.len)];
        }
        if (r.uintLessThan(u8, 3) == 0) s.height = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 20)));
        if (r.uintLessThan(u8, 6) == 0) s.max_height = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 30)));
        if (r.uintLessThan(u8, 3) == 0) s.line_height = .{ .kind = .length, .value = @floatFromInt(r.uintLessThan(u32, 50)) };
        if (r.uintLessThan(u8, 3) == 0) {
            s.margin[1] = LayoutLength.fixed(@floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 200))) - 50));
            s.margin[2] = LayoutLength.fixed(@floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 60))) - 20));
        }
        if (r.uintLessThan(u8, 16) == 0) s.margin_trim_block_end = true;
        if (self.version < 11) return s;
        if (r.uintLessThan(u8, 3) == 0) s.direction = .rtl;
        if (self.version < 13) return s;
        if (r.boolean()) {
            s.overflow_clip_box = r.enumValue(LayoutStyle.ClipBox);
            s.overflow_clip_margin = @floatFromInt(r.uintLessThan(u32, 30));
        }
        // No effect on an inline box: the source does not give it one.
        if (r.uintLessThan(u8, 5) == 0 and (s.display.outer == .block or s.display.inner != .flow)) {
            s.paint_containment = r.boolean();
            s.layout_containment = !s.paint_containment or r.boolean();
            s.contained = true;
        }
        if (self.version < 14) return s;
        if (s.position == .absolute or s.position == .fixed) {
            for (&s.inset) |*inset| if (r.boolean()) {
                const value: f64 = @floatFromInt(r.uintLessThan(u32, 60));
                inset.* = if (r.boolean()) LayoutLength.fixed(value) else LayoutLength.percentage(value);
            };
            for (&s.margin) |*margin| if (r.boolean()) {
                margin.* = if (r.boolean()) .{} else LayoutLength.percentage(@floatFromInt(r.uintLessThan(u32, 20)));
            };
            if (r.boolean()) s.width = .{};
            if (r.boolean()) s.height = .{};
        }
        if (self.version < 15) return s;
        if (s.display.box == .normal and s.display.outer == .inline_ and r.boolean()) s.display.inner = switch (r.uintLessThan(u8, 4)) {
            0 => .flex,
            1 => .grid,
            else => .flow_root,
        };
        if (r.uintLessThan(u8, 3) == 0) s.height = LayoutLength.fixed(@floatFromInt(30 + r.uintLessThan(u32, 60)));
        if (r.uintLessThan(u8, 6) == 0) s.text_wrap_mode = .nowrap;
        if (r.uintLessThan(u8, 8) == 0) s.width = .{ .kind = .min_content };
        // As the source has a positioned one: a block's, that knows if it was inline.
        if (s.display.box == .normal and s.display.outer == .inline_ and (s.position == .absolute or s.position == .fixed)) {
            s.display.was_inline = true;
            s.display.outer = .block;
            if (s.display.inner == .flow_root) s.display.inner = .flow;
        }
        if (r.uintLessThan(u8, 5) == 0) s.baseline_source = if (r.boolean()) .first else .last;
        if (r.uintLessThan(u8, 8) == 0) s.min_width = .{ .kind = if (r.boolean()) .min_content else .fit_content };
        if (r.uintLessThan(u8, 8) == 0) s.max_width = .{ .kind = if (r.boolean()) .min_content else .max_content };
        if (s.display.box == .normal and s.display.outer == .block and r.uintLessThan(u8, 10) == 0) s.display.inner = .table;
        if (self.version < 16) return s;
        if (r.uintLessThan(u8, 6) == 0) {
            s.steps = &calculations[r.uintLessThan(usize, calculations.len)];
            s.step_count = calculations[0].len;
            const least: LayoutLength = .{ .kind = .length, .has_percent = true, .step_count = 3 };
            const most: LayoutLength = .{ .kind = .length, .has_percent = true, .first_step = 3, .step_count = 3 };
            if (r.boolean()) s.width = if (r.boolean()) least else most;
            if (r.boolean()) s.max_width = most;
            if (r.uintLessThan(u8, 3) == 0) s.height = least;
            if (r.boolean()) s.margin[r.uintLessThan(usize, 4)] = least;
            if (r.uintLessThan(u8, 3) == 0) s.padding[r.uintLessThan(usize, 4)] = least;
            if (r.uintLessThan(u8, 3) == 0) s.inset[r.uintLessThan(usize, 4)] = most;
            if (r.uintLessThan(u8, 3) == 0) s.text_indent = least;
        }
        if (self.version < 17) return s;
        // (One with `display: contents` is a block there: no source has it.)
        if ((s.position == .absolute or s.position == .fixed) and r.boolean() and s.display.box != .contents) s.top_layer = true;
        if (self.version < 18) return s;
        const holds = s.display.box == .normal and (s.display.outer == .block or s.display.inner != .flow) and s.display.inner != .table;
        if (holds and s.size_containment == .none and r.uintLessThan(u8, 4) == 0) {
            s.size_container = true;
            s.contained = true;
            s.size_containment = if (r.boolean()) .inline_size else .size;
        }
        if (self.version < 21) return s;
        if (s.display.box == .normal and s.display.outer == .block and (s.display.inner == .flow or s.display.inner == .flow_root) and r.uintLessThan(u8, 3) == 0) {
            s.display.list_item = true;
            if (r.uintLessThan(u8, 4) == 0) s.list_style_position = .inside;
            s.list_style_none = r.uintLessThan(u8, 4) == 0;
        }
        if (r.uintLessThan(u8, 4) == 0) s.min_height = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 60)));
        if (self.version < 22) return s;
        if (r.uintLessThan(u8, 8) == 0) s.hyphens = .none;
        if (s.position == .static and r.uintLessThan(u8, 4) == 0) s.position = .relative;
        if (self.version < 23) return s;
        switch (r.uintLessThan(u8, 6)) {
            // A filter, a transform, an opacity.
            0 => s.holds = ([_]LayoutStyle.Holds{ .absolute, .any })[r.uintLessThan(usize, 2)],
            1, 2 => {
                s.holds = .transformable;
                s.transformed = true;
                s.preserves_3d = r.uintLessThan(u8, 4) == 0;
            },
            3 => s.stacks = true,
            else => {},
        }
        s.clip_path = r.uintLessThan(u8, 12) == 0;
        s.stacks = s.stacks or s.holds != .nothing or s.clip_path;
        if (self.version < 24) return s;
        const is_block_container = s.display.box == .normal and (s.display.inner == .flow_root or (s.display.inner == .flow and s.display.outer == .block));
        if (is_block_container and r.uintLessThan(u8, 3) == 0) s.line_clamp = if (r.uintLessThan(u8, 8) == 0) std.math.maxInt(u32) else 1 + r.uintLessThan(u32, 4);
        // (Most of the boxes have a height by now.)
        if (r.uintLessThan(u8, 3) != 0) s.height = .{};
        if (self.version < 25) return s;
        if (r.uintLessThan(u8, 3) == 0) s.unicode_bidi = r.enumValue(LayoutStyle.UnicodeBidi);
        if (self.version < 26) return s;
        // (As an item it would be as wide as its contents make it high, and they are
        // as wide as it: no size container's width is of what it holds.)
        if (s.size_container) s.aspect_ratio = 0;
        self.asContainer(&s);
        self.asItem(&s);
        if (self.version < 27) return s;
        self.asHeld(&s);
        if (self.version < 28) return s;
        if (r.uintLessThan(u8, 3) == 0) s.justify_items = self.alignment();
        if (s.display.box == .normal and s.display.outer == .block and s.display.inner == .flow and r.uintLessThan(u8, 8) == 0) {
            s.display.inner = .grid;
            s.display.list_item = false;
            if (r.boolean()) s.align_items = self.alignment();
        }
        if (s.position == .absolute or s.position == .fixed) {
            if (r.uintLessThan(u8, 4) != 0) s.justify_self = self.alignment();
            if (r.uintLessThan(u8, 4) != 0) s.align_self = self.alignment();
        }
        if (self.version < 30) return s;
        self.asStretched(&s);
        if (self.drawsTables()) self.asPart(&s);
        if (self.version < 32) return s;
        self.asGrid(&s) catch @panic("a grid of the fuzz is none");
        if (self.version < 44) return s;
        if (self.version == 54) {
            self.asArranged(&s);
            if (r.boolean()) return s;
        }
        self.asColumns(&s);
        if (self.version == 51) self.asTrimmed(&s);
        if (self.version == 55 and (s.column_count != 0 or !std.math.isNan(s.column_width))) self.asRows(&s);
        if (self.version == 56) self.asFitting(&s);
        if (self.version == 59) {
            // (A page's font, in its own size and in half of it, and lines that are as wide as a few letters.)
            s.fonts = &self.fonts.?[2 + r.uintLessThan(usize, 2)].fonts;
            s.spacing_trim = r.enumValue(platform.LayoutSpacingTrim);
            if (r.uintLessThan(u8, 3) == 0) s.width = LayoutLength.fixed(s.font_size * 0.25 * @as(f64, @floatFromInt(1 + r.uintLessThan(usize, 24))));
            if (r.uintLessThan(u8, 3) == 0) s.overflow_wrap = .anywhere;
        }
        if (self.hasFormulas()) self.asFormula(&s);
        return s;
    }

    /// Two of three boxes are elements of a formula, whatever is in them and around them: what one says beside its style is `sayFormula`'s.
    fn asFormula(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        if (self.version == 58) {
            // (Its source has told both: which element is a table or a cell, and what its box is.)
            if (s.display.box == .normal and s.display.inner == .table) return;
            if (s.display.box == .normal and r.uintLessThan(u8, 6) == 0) {
                s.display = .{ .outer = s.display.outer, .inner = .table, .was_inline = s.display.was_inline };
                return;
            }
            if (s.display.box == .internal and s.display.internal == .table_cell and r.boolean()) s.display.inner = .math;
            s.math_compact = r.uintLessThan(u8, 3) == 0;
        }
        if (s.display.box != .normal or r.uintLessThan(u8, 3) == 0) return;
        s.display = .{ .outer = if (s.display.outer == .inline_ and r.boolean()) .inline_ else .block, .inner = if (r.boolean()) .math else .math_text, .was_inline = s.display.was_inline };
        s.text_wrap_mode = .nowrap;
        if (r.uintLessThan(u8, 3) != 0) s.width = .{};
        if (r.uintLessThan(u8, 3) != 0) s.height = .{};
    }

    fn hasFormulas(self: *const Fuzz) bool {
        return self.version == 57 or self.version == 58;
    }

    /// Which element of a formula `id` is, and what its attributes say.
    fn sayFormula(self: *Fuzz, id: u64) void {
        const r = self.rand;
        const n = self.f.tree.at(id);
        // (What has a layout by its name is no element of MathML.)
        if (!std.mem.eql(u8, n.name, "div")) return;
        const was = n.*;
        n.namespace = .mathml;
        n.math = .{ .kind = r.enumValue(platform.LayoutMath.Kind), .form = r.enumValue(platform.LayoutMath.Form) };
        if (self.version == 58 and r.boolean()) n.math.kind = .operator;
        // (What an element is called it is called for good.)
        if (self.version == 58 and was.namespace == .mathml) n.math.kind = was.math.kind;
        inline for (.{ "stretchy", "symmetric", "largeop", "movablelimits" }) |name| {
            if (r.uintLessThan(u8, 3) == 0) @field(n.math, name) = r.enumValue(platform.LayoutMath.Said);
        }
        inline for (.{ "accent", "accent_under" }) |name| @field(n.math, name) = r.uintLessThan(u8, 3) == 0;
        inline for (.{ "lspace", "rspace", "min_size", "max_size", "line_thickness", "height", "depth", "voffset" }) |name| {
            if (r.uintLessThan(u8, 3) == 0) @field(n.math, name) = LayoutLength.fixed(@floatFromInt(@as(i32, r.uintLessThan(u8, 60)) - 10));
        }
    }

    /// Sizes along the lines of a box are `fit-content()` of a length or a percentage.
    fn asFitting(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        const along = if (s.writing_mode == .horizontal_tb) [_]*LayoutLength{ &s.width, &s.min_width, &s.max_width, &s.flex_basis } else [_]*LayoutLength{ &s.height, &s.min_height, &s.max_height, &s.flex_basis };
        for (along) |length| if (r.uintLessThan(u8, 4) == 0) {
            length.* = if (r.boolean()) LayoutLength.percentage(@floatFromInt(r.uintLessThan(u32, 150))) else LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 200)));
            length.kind = .fit_content;
            length.says_room = true;
        };
    }

    /// Some blocks have a first letter that is twice as large, or as high as several lines, or a first line of their own style; some boxes are parts of rubies, and some have their edges in each piece.
    fn asArranged(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        s.frames_each_piece = r.uintLessThan(u8, 4) == 0;
        if (s.display.box != .normal) return;
        const is_block = s.display.outer == .block and (s.display.inner == .flow or s.display.inner == .flow_root);
        if (is_block and r.uintLessThan(u8, 5) == 0) s.first_letter = if (r.boolean()) .of_one else .of_two;
        if (s.first_letter != .as_it_is and r.boolean()) {
            s.initial_size = 1 + @as(f32, @floatFromInt(r.uintLessThan(u8, 7))) / 2;
            s.initial_sink = r.uintLessThan(u8, 4);
        }
        if (is_block and r.uintLessThan(u8, 5) == 0) s.has_first_line = true;
        if (s.display.outer != .inline_ or s.display.inner != .flow) return;
        switch (r.uintLessThan(u8, 12)) {
            0, 1 => s.display.inner = .ruby,
            2 => s.display = .{ .box = .internal, .internal = .ruby_base },
            3, 4 => s.display = .{ .box = .internal, .internal = .ruby_text },
            5 => s.display = .{ .box = .internal, .internal = if (r.boolean()) .ruby_base_container else .ruby_text_container },
            else => {},
        }
    }

    /// A third of the boxes have their first line end with its letters, and a third the last one, at any of their edges (CSS Inline 3 6).
    fn asTrimmed(self: *Fuzz, s: *LayoutStyle) void {
        s.text_box_trim_start = self.rand.uintLessThan(u8, 3) == 0;
        s.text_box_trim_end = self.rand.uintLessThan(u8, 3) == 0;
        s.text_box_over = self.rand.enumValue(platform.TextEdge);
        s.text_box_under = self.rand.enumValue(platform.TextEdge);
    }

    /// A third of the block containers have what is in them in columns, and some boxes say
    /// where these end, or stand across them.
    fn asColumns(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        const is_block_container = s.display.box == .normal and (s.display.inner == .flow_root or (s.display.inner == .flow and s.display.outer == .block));
        if (is_block_container and r.uintLessThan(u8, 3) == 0) {
            s.column_count = if (r.uintLessThan(u8, 4) == 0) 0 else 1 + r.uintLessThan(u32, 4);
            if (s.column_count == 0 or r.uintLessThan(u8, 4) == 0) s.column_width = @floatFromInt(r.uintLessThan(u32, 90));
            if (r.boolean()) s.column_gap = self.amount(20);
            s.column_fill_auto = r.uintLessThan(u8, 3) == 0;
            // (One that scrolls or is clamped to some lines is in columns all the same, but what
            // is in a page is seldom so.)
            if (r.boolean()) s.line_clamp = 0;
        }
        if (r.uintLessThan(u8, 8) == 0) s.break_before = columnBreak(r);
        if (r.uintLessThan(u8, 8) == 0) s.break_after = columnBreak(r);
        s.avoids_break = r.uintLessThan(u8, 6) == 0;
        s.column_span = r.uintLessThan(u8, 8) == 0;
        if (r.uintLessThan(u8, 3) == 0) s.orphans = 1 + r.uintLessThan(u16, 4);
        if (r.uintLessThan(u8, 3) == 0) s.widows = 1 + r.uintLessThan(u16, 4);
    }

    /// Element `node` has another style; from version 46 on, most of the time, one that differs in a single property: what a layout reads of that one alone
    /// is not hidden then by all that another width, or another display, has it do.
    fn restyle(self: *Fuzz, node: u64) void {
        const own = self.f.tree.at(node);
        if (self.isCalm() and self.rand.boolean()) return self.changeColumns(&own.style);
        const other = self.styleOf(own.name);
        if (self.isCalm() and self.rand.uintLessThan(u8, 4) != 0) self.takeOne(&own.style, &other) else own.style = other;
    }

    /// The columns of three in four containers are in rows, one below the other, or have a height for the only one.
    fn asRows(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        s.column_height = if (r.boolean()) std.math.nan(f64) else @floatFromInt(r.uintLessThan(u32, 60));
        s.columns_wrap = if (r.uintLessThan(u8, 2) == 0) r.boolean() else !std.math.isNan(s.column_height);
        if (r.boolean()) s.row_gap = self.amount(20);
    }

    /// One thing in `s` is another one that says where columns are, or what is in them.
    fn changeColumns(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        if (self.version == 55 and r.uintLessThan(u8, 4) == 0) return self.asRows(s);
        switch (r.uintLessThan(u8, 12)) {
            0 => s.column_count = r.uintLessThan(u32, 5),
            1 => s.column_width = if (r.boolean()) std.math.nan(f64) else @floatFromInt(20 + r.uintLessThan(u32, 90)),
            2 => s.column_gap = self.amount(20),
            3 => s.column_fill_auto = !s.column_fill_auto,
            4, 5 => s.column_span = !s.column_span,
            6 => s.break_before = columnBreak(r),
            7 => s.break_after = columnBreak(r),
            8 => s.avoids_break = !s.avoids_break,
            9 => if (r.boolean()) {
                s.orphans = 1 + r.uintLessThan(u16, 4);
            } else {
                s.widows = 1 + r.uintLessThan(u16, 4);
            },
            10 => {
                const hides: LayoutStyle.Overflow = if (s.overflow_x == .visible) .hidden else .visible;
                s.overflow_x, s.overflow_y = .{ hides, hides };
            },
            else => {
                s.transformed = !s.transformed;
                s.holds = if (s.transformed) .transformable else .nothing;
                s.stacks = s.transformed or s.clip_path;
                s.preserves_3d = false;
            },
        }
    }

    /// No source says one of these without the others.
    const joined = [_][]const []const u8{
        &.{ "display", "position", "float", "top_layer", "size_container", "contained", "size_containment", "paint_containment", "layout_containment", "content_visibility_hidden", "line_clamp", "details", "details_open", "aspect_ratio", "aspect_ratio_auto" },
        &.{ "holds", "transformed", "preserves_3d", "stacks", "clip_path" },
        &.{ "overflow_x", "overflow_y" },
        &.{ "border", "border_hidden" },
        &.{ "steps", "step_count", "anchors" },
    };

    /// The first field of the group that field `name` of a style is in. (`calculates`: the lengths have steps, which are the style's: they are one group.)
    fn groupOf(comptime name: []const u8, calculates: bool) usize {
        const first = comptime group: {
            for (joined) |names| for (names) |one| if (std.mem.eql(u8, one, name)) break :group std.meta.fieldIndex(LayoutStyle, names[0]).?;
            break :group std.meta.fieldIndex(LayoutStyle, name).?;
        };
        const Field = @FieldType(LayoutStyle, name);
        return if (calculates and (Field == LayoutLength or Field == [4]LayoutLength)) comptime std.meta.fieldIndex(LayoutStyle, "steps").? else first;
    }

    /// One property of `s`, of those in which the two differ, is as `other` has it.
    fn takeOne(self: *Fuzz, s: *LayoutStyle, other: *const LayoutStyle) void {
        const names = comptime std.meta.fieldNames(LayoutStyle);
        const calculates = s.step_count != 0 or other.step_count != 0;
        var differ: [names.len]bool = @splat(false);
        inline for (names) |name| {
            const one = @field(s, name);
            const two = @field(other, name);
            // (A width of columns that is `auto` is no number, which is equal to none.)
            const same = std.meta.eql(one, two) or (@TypeOf(one) == f64 and one != one and two != two);
            if (!same) differ[groupOf(name, calculates)] = true;
        }
        const count = std.mem.countScalar(bool, &differ, true);
        if (count == 0) return;
        var left = self.rand.uintLessThan(usize, count);
        const chosen = for (differ, 0..) |is, n| {
            if (!is) continue;
            if (left == 0) break n;
            left -= 1;
        } else return;
        self.f.note("[{s}] ", .{names[chosen]});
        self.takeGroup(s, other, chosen, calculates);
    }

    /// Property `name` of `s` is as `other` has it.
    fn take(self: *Fuzz, s: *LayoutStyle, other: *const LayoutStyle, comptime name: []const u8) void {
        const calculates = s.step_count != 0 or other.step_count != 0;
        self.takeGroup(s, other, groupOf(name, calculates), calculates);
    }

    fn takeGroup(_: *Fuzz, s: *LayoutStyle, other: *const LayoutStyle, group: usize, calculates: bool) void {
        inline for (comptime std.meta.fieldNames(LayoutStyle)) |name| if (groupOf(name, calculates) == group) {
            @field(s, name) = @field(other, name);
        };
    }

    /// Version 31 has tables, 32 grids, 33 both, 34 grids in columns, 35 all of them, and so has 36, on pages like others.
    fn drawsTables(self: *const Fuzz) bool {
        return self.version >= 31 and self.version != 32 and self.version != 44;
    }

    /// Two thirds of the boxes in the flow are tables, or parts of one, wherever they are.
    fn asPart(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        s.border_spacing = if (r.boolean()) @splat(0) else .{ @floatFromInt(r.uintLessThan(u32, 8)), @floatFromInt(r.uintLessThan(u32, 8)) };
        s.border_collapse = r.uintLessThan(u8, 3) == 0;
        s.caption_bottom = r.uintLessThan(u8, 4) == 0;
        if (r.uintLessThan(u8, 6) == 0) s.border_hidden = r.uintLessThan(u8, 16);
        for (&s.border, 0..) |*border, side| if (s.border_hidden >> @intCast(side) & 1 != 0) {
            border.* = 0;
        };
        if (s.display.box != .normal or s.float != .none or (s.position != .static and s.position != .relative) or r.uintLessThan(u8, 3) == 0) return;
        if (r.uintLessThan(u8, 3) == 0) s.visibility = .visible;
        if (r.uintLessThan(u8, 4) == 0) {
            s.display.inner = .table;
            s.display.list_item = false;
            s.table_layout_fixed = r.uintLessThan(u8, 3) == 0;
        } else {
            const kinds = [_]platform.LayoutDisplay.Internal{ .table_row, .table_row, .table_row, .table_cell, .table_cell, .table_cell, .table_cell, .table_row_group, .table_row_group, .table_header_group, .table_footer_group, .table_caption, .table_column, .table_column_group };
            s.display = .{ .box = .internal, .internal = kinds[r.uintLessThan(usize, kinds.len)] };
            s.vertical_align = .{ .kind = ([_]platform.LayoutVerticalAlign.Kind{ .baseline, .top, .middle, .bottom })[r.uintLessThan(usize, 4)] };
        }
        // (None of these is of a table or of a part of one: dom.layout_source. A table that said how large it is to what is in it
        // would be as wide as that makes it.)
        s.size_containment = .none;
        s.size_container = false;
        s.line_clamp = 0;
        if (r.uintLessThan(u8, 3) == 0) s.width = self.amount(150);
        if (r.uintLessThan(u8, 3) == 0) s.height = self.amount(100);
        if (r.uintLessThan(u8, 8) == 0) s.visibility = .collapse;
    }

    /// Over how many columns and rows cell or column `id` is.
    fn span(self: *Fuzz, id: u64) !void {
        const r = self.rand;
        const counts = [_][]const u8{ "1", "2", "3", "0", " +2", "-1", "x", "5" };
        try self.f.tree.setAttribute(id, ([_][]const u8{ "colspan", "rowspan", "span" })[r.uintLessThan(usize, 3)], counts[r.uintLessThan(usize, counts.len)]);
    }

    /// Sizes that fill what the box is in, and contents that stand in the middle of their
    /// block or at its end.
    fn asStretched(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        // (Most boxes are in one whose height is automatic, which has nothing to fill.)
        if (s.height.kind == .auto and r.uintLessThan(u8, 3) == 0) s.height = LayoutLength.fixed(@floatFromInt(40 + r.uintLessThan(u32, 100)));
        for ([_]*LayoutLength{ &s.width, &s.height, &s.min_width, &s.max_width, &s.min_height, &s.max_height }, [_]u8{ 5, 3, 10, 10, 8, 8 }) |size, each| {
            if (r.uintLessThan(u8, each) == 0) size.* = .{ .kind = .stretch };
        }
        if (r.uintLessThan(u8, 3) == 0) s.align_content = self.alignment();
        // (A table's rounds are drawn after these.)
        if (self.version != 30 or r.uintLessThan(u8, 5) != 0) return;
        s.aligns_blocks = true;
        s.text_align = ([_]LayoutStyle.TextAlign{ .left, .right, .center, .justify })[r.uintLessThan(usize, 4)];
        if (r.uintLessThan(u8, 3) == 0) s.text_align_last = r.enumValue(LayoutStyle.TextAlignLast);
        if (r.uintLessThan(u8, 3) == 0) s.text_wrap_style = r.enumValue(LayoutStyle.TextWrapStyle);
    }

    /// Some transform, of a box and of what is in it.
    fn moves(self: *Fuzz) platform.BoxTransforms {
        const r = self.rand;
        var out: platform.BoxTransforms = .{};
        const turn: f64 = if (r.uintLessThan(u8, 3) == 0) @as(f64, @floatFromInt(r.uintLessThan(u32, 64))) / 10 else 0;
        const size: f64 = if (r.uintLessThan(u8, 3) == 0) @as(f64, @floatFromInt(r.uintLessThan(u32, 9))) / 4 else 1;
        out.own[0], out.own[1] = .{ size * @cos(turn), size * @sin(turn) };
        out.own[4], out.own[5] = .{ -size * @sin(turn), size * @cos(turn) };
        for (out.own[12..15]) |*step| step.* = @floatFromInt(@as(i32, @intCast(r.uintLessThan(u32, 90))) - 30);
        if (r.uintLessThan(u8, 5) == 0) out.contents[2 * 4 + 3] = -1.0 / 200.0;
        if (self.isExtreme()) (if (r.boolean()) &out.own else &out.contents)[r.uintLessThan(usize, 16)] = ([_]f64{ 0, 1e-300, 1e7, -1e7, 1e150, -1e300, 1e300 })[r.uintLessThan(usize, 7)];
        return out;
    }

    /// Half of the flex containers are grids, and a third of all boxes have a place in one.
    fn asGrid(self: *Fuzz, s: *LayoutStyle) !void {
        const r = self.rand;
        const allocator = self.grids.allocator();
        const tracks = [_][]const u8{
            "20px 1fr",             "auto auto",   "min-content max-content auto", "repeat(auto-fill, minmax(30px, 1fr))", "fit-content(40px) 2fr minmax(10px, auto)",
            "[a] 30% [b] auto [c]", "1fr 1fr 1fr", "repeat(auto-fit, 50px)",       "50px",                                 "minmax(0px, 1fr) minmax(auto, 60px)",
        };
        const implicit = [_][]const u8{ "auto", "20px", "1fr", "min-content 30px", "minmax(20px, auto)", "10%" };
        // (The most that the source hands on, or a little less: 2^25 px and 10,000 lines.)
        const wide = [_][]const u8{
            "33554432px", "33554432fr 0.000001fr", "0fr 0px", "minmax(33554432px, 1fr) auto", "minmax(0px, 33554432px) 33554432%", "repeat(auto-fill, 33554432px)", "repeat(auto-fit, minmax(33554432px, 33554432fr))", "fit-content(33554432px) 1fr", "0.000001px 33554432px 1fr",
        };
        const far = [_][]const u8{ "10000", "-10000", "span 10000", "9999 / 2", "-10000 / 10000" };
        const lines = [_][]const u8{ "1", "2", "3 / 5", "span 2", "-1", "span 3 / 2", "a", "b / c", "auto / span 2", "2 / span a" };
        if (s.display.inner == .flex and s.display.box == .normal and r.boolean()) {
            s.display.inner = .grid;
            if (r.uintLessThan(u8, 5) != 0) _ = try test_grid.declare(allocator, s, "grid-template-columns", (if (self.isExtreme()) wide[r.uintLessThan(usize, wide.len)] else tracks[r.uintLessThan(usize, tracks.len)]));
            if (r.boolean()) _ = try test_grid.declare(allocator, s, "grid-template-rows", (if (self.isExtreme()) wide[r.uintLessThan(usize, wide.len)] else tracks[r.uintLessThan(usize, tracks.len)]));
            if (r.uintLessThan(u8, 3) == 0) _ = try test_grid.declare(allocator, s, "grid-auto-rows", (if (self.isExtreme()) wide[r.uintLessThan(usize, 5)] else implicit[r.uintLessThan(usize, implicit.len)]));
            if (r.uintLessThan(u8, 3) == 0) _ = try test_grid.declare(allocator, s, "grid-auto-columns", (if (self.isExtreme()) wide[r.uintLessThan(usize, 5)] else implicit[r.uintLessThan(usize, implicit.len)]));
            if (r.uintLessThan(u8, 4) == 0) _ = try test_grid.declare(allocator, s, "grid-auto-flow", if (r.boolean()) "column" else "dense");
            if (r.uintLessThan(u8, 6) == 0) _ = try test_grid.declare(allocator, s, "grid-template-areas", "'a a b' 'c . b'");
            if (r.uintLessThan(u8, 3) == 0) s.justify_items = self.alignment();
        }
        if (r.uintLessThan(u8, 4) == 0) s.justify_self = self.alignment();
        if (r.uintLessThan(u8, 3) == 0) _ = try test_grid.declare(allocator, s, "grid-column", (if (self.isExtreme() and r.uintLessThan(u8, 8) == 0) far[r.uintLessThan(usize, far.len)] else lines[r.uintLessThan(usize, lines.len)]));
        if (r.uintLessThan(u8, 3) == 0) _ = try test_grid.declare(allocator, s, "grid-row", (if (self.isExtreme() and r.uintLessThan(u8, 8) == 0) far[r.uintLessThan(usize, far.len)] else lines[r.uintLessThan(usize, lines.len)]));
        if (!self.subgrids) return;
        if (s.display.inner == .grid and r.boolean()) _ = try test_grid.declare(allocator, s, "grid-template-rows", "subgrid");
        if (r.uintLessThan(u8, 3) == 0) s.align_self = .{ .position = .baseline };
    }

    /// Sizes that the contents of a box say, and one that is a part of what the box is in.
    fn asHeld(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        for ([_]*LayoutLength{ &s.min_height, &s.max_height, &s.min_width, &s.max_width }, [_]u8{ 5, 6, 12, 12 }) |limit, each| {
            if (r.uintLessThan(u8, each) == 0) limit.* = .{ .kind = ([_]LayoutLength.Kind{ .min_content, .max_content, .fit_content })[r.uintLessThan(usize, 3)] };
        }
        if (r.uintLessThan(u8, 5) == 0) s.height = LayoutLength.percentage(@floatFromInt(r.uintLessThan(u32, 150)));
    }

    /// Half of the boxes that can be one are flex containers.
    fn asContainer(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        if (s.display.box != .normal or (s.display.outer != .block and s.display.inner == .flow) or r.boolean()) return;
        s.display.inner = .flex;
        s.display.list_item = false;
        s.flex_direction = r.enumValue(LayoutStyle.FlexDirection);
        if (r.boolean()) s.flex_wrap = r.enumValue(LayoutStyle.FlexWrap);
        if (r.boolean()) s.justify_content = self.alignment();
        if (r.boolean()) s.align_items = self.alignment();
        if (r.boolean()) s.align_content = self.alignment();
        if (r.uintLessThan(u8, 3) == 0) s.column_gap = self.amount(20);
        if (r.uintLessThan(u8, 3) == 0) s.row_gap = self.amount(20);
    }

    /// What a box says as an item, whatever it is in.
    fn asItem(self: *Fuzz, s: *LayoutStyle) void {
        const r = self.rand;
        if (r.uintLessThan(u8, 3) == 0) s.flex_grow = ([_]f32{ 0.3, 1, 2 })[r.uintLessThan(usize, 3)];
        if (r.uintLessThan(u8, 4) == 0) s.flex_shrink = ([_]f32{ 0, 0.3, 3 })[r.uintLessThan(usize, 3)];
        if (r.uintLessThan(u8, 3) == 0) s.flex_basis = switch (r.uintLessThan(u8, 4)) {
            0 => .{ .kind = .content },
            1 => .{ .kind = .min_content },
            else => self.amount(120),
        };
        if (r.uintLessThan(u8, 4) == 0) s.align_self = self.alignment();
        if (r.uintLessThan(u8, 6) == 0) s.order = @as(i32, r.uintLessThan(u8, 4)) - 2;
        if (r.boolean()) s.min_width = .{};
        if (r.boolean()) s.min_height = .{};
        if (r.uintLessThan(u8, 8) == 0) s.margin[r.uintLessThan(usize, 4)] = .{};
        if (r.uintLessThan(u8, 12) == 0) s.visibility = .collapse;
        if (r.uintLessThan(u8, 12) == 0) s.writing_mode = @fromBackingInt(r.uintLessThan(u8, 5));
    }

    fn alignment(self: *Fuzz) platform.LayoutAlign {
        const position = self.rand.enumValue(platform.LayoutAlign.Position);
        const kept = self.rand.uintLessThan(u8, 4);
        return .{ .position = position, .safe = kept == 0, .unsafe = kept == 1 };
    }

    fn amount(self: *Fuzz, most: u32) LayoutLength {
        const value: f64 = @floatFromInt(self.rand.uintLessThan(u32, most));
        return if (self.rand.uintLessThan(u8, 3) == 0) LayoutLength.percentage(value) else LayoutLength.fixed(value);
    }

    /// What a new element of that name has besides a style.
    fn dress(self: *Fuzz, id: u64) !void {
        self.decide(id);
        if (self.drawsTables() and self.rand.uintLessThan(u8, 3) == 0) try self.span(id);
        if (self.version >= 29) {
            const n = self.f.tree.at(id);
            if (std.mem.eql(u8, n.name, "svg")) n.namespace = .svg else if (self.rand.boolean()) self.draw(id);
        }
        if (self.version == 50) return self.dressList(id);
        if (self.hasFormulas()) return self.sayFormula(id);
        if (std.mem.eql(u8, self.f.tree.at(id).name, "legend")) return if (self.rand.uintLessThan(u8, 3) == 0) self.alignLegend(id);
        if (std.mem.eql(u8, self.f.tree.at(id).name, "select") and self.rand.uintLessThan(u8, 3) == 0) return self.f.tree.setAttribute(id, "size", "2");
        if (self.version < 15 or !std.mem.eql(u8, self.f.tree.at(id).name, "input")) return;
        if (self.rand.boolean()) return;
        self.f.tree.at(id).text = self.word();
        try self.f.tree.setAttribute(id, "type", "button");
    }

    /// Version 40: how many rows a select shows, or what an option or a group is called.
    fn dressList(self: *Fuzz, id: u64) !void {
        const r = self.rand;
        const n = self.f.tree.at(id);
        if (std.mem.eql(u8, n.name, "select")) {
            n.style.base_select = r.uintLessThan(u8, 6) == 0;
            return self.f.tree.setAttribute(id, "size", ([_][]const u8{ "1", "2", "3", "5" })[r.uintLessThan(usize, 4)]);
        }
        if (std.mem.eql(u8, n.name, "option") or std.mem.eql(u8, n.name, "optgroup")) n.text = if (r.boolean()) self.word() else "";
    }

    /// How large foreignObject `id` is, and where, in a drawing.
    fn draw(self: *Fuzz, id: u64) void {
        const r = self.rand;
        const own = self.moves().own;
        self.f.tree.at(id).foreign = .{
            .width = @floatFromInt(r.uintLessThan(u32, 200)),
            .height = @floatFromInt(r.uintLessThan(u32, 120)),
            .in_percent = r.uintLessThan(u8, 4) == 0,
            .matrix = .{ .a = own[0], .b = own[1], .c = own[4], .d = own[5], .e = own[12], .f = own[13] },
        };
    }

    /// Whether the container that `id` is in decides how wide it is.
    fn decide(self: *Fuzz, id: u64) void {
        if (self.version < 18) return;
        self.f.tree.at(id).of_container = if (self.rand.uintLessThan(u8, 3) == 0) @floatFromInt(10 + self.rand.uintLessThan(u32, 90)) else null;
    }

    /// A pseudo-element box (::before first, ::after last, as Crane lists
    /// them) under a random element now and then.
    fn addPseudo(self: *Fuzz, parent: u64) !void {
        const r = self.rand;
        const kind: platform.LayoutNodeKind = if (self.hasPictures() and r.uintLessThan(u8, 3) == 0) .marker else if (self.version >= 17 and r.uintLessThan(u8, 3) == 0) .backdrop else if (r.boolean()) .before else .after;
        // One of each kind at most, as an element has.
        for (self.f.tree.at(parent).children.items) |child| if (self.f.tree.at(child).kind == kind) return;
        var pseudo_style = if (r.boolean()) test_tree.inlineBox() else test_tree.inlineBlock();
        if (r.uintLessThan(u8, 4) == 0) pseudo_style.width = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 30)));
        if (kind == .backdrop) {
            pseudo_style = test_tree.block();
            pseudo_style.position = if (r.boolean()) .fixed else .absolute;
            pseudo_style.inset = @splat(LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 300))));
            pseudo_style.top_layer = true;
        }
        if (kind == .marker) pseudo_style = test_tree.inlineBox();
        const id = try self.f.tree.create(.{ .kind = kind, .text = if (kind == .backdrop) "" else self.word(), .style = pseudo_style });
        if (self.hasPictures() and kind != .backdrop) try self.illustrate(id);
        const children = self.f.tree.at(parent).children.items;
        // A ::backdrop stands before a ::marker, and that before a ::before.
        const before = for (children) |child| {
            if (rank(self.f.tree.at(child).kind) > rank(kind)) break child;
        } else 0;
        self.decide(id);
        try self.f.tree.insertBefore(parent, id, before);
        try self.pseudos.append(testing.allocator, id);
    }

    /// Which of an element's children comes first.
    fn rank(kind: platform.LayoutNodeKind) u8 {
        return switch (kind) {
            .backdrop => 0,
            .marker => 1,
            .before => 2,
            .after => 4,
            else => 3,
        };
    }

    /// Version 37: other pictures are among what is written in pseudo-element `id`, or none, each before one of its letters or behind them all; and a
    /// marker is on the one side of the edge of its item, or on the other.
    fn illustrate(self: *Fuzz, id: u64) !void {
        const r = self.rand;
        const own = self.f.tree.at(id);
        if (own.kind == .marker and r.boolean()) own.style.list_style_position = if (r.boolean()) .inside else .outside;
        const pictures = try self.grids.allocator().alloc(platform.LayoutPicture, r.uintLessThan(usize, 4));
        var at: u32 = 0;
        for (pictures) |*picture| {
            while (at < own.text.len and r.boolean()) at += std.unicode.utf8ByteSequenceLength(own.text[at]) catch 1;
            const side: f64 = if (self.isExtreme()) self.extremeSize(false) else @floatFromInt(r.uintLessThan(u32, 40));
            picture.* = .{ .at = at, .size = switch (r.uintLessThan(u8, 6)) {
                0 => .{ .ratio = 2 },
                1 => .{ .has_width = true, .width = side },
                2 => .{},
                else => .{ .has_width = true, .has_height = true, .width = side, .height = @floatFromInt(r.uintLessThan(u32, 40)) },
            } };
        }
        own.style.pictures = pictures.ptr;
        own.style.picture_count = @intCast(pictures.len);
    }

    /// Where a child inserted into `parent` before `before` (0: last)
    /// goes as Crane's source lists an element's children: after its
    /// ::before, before its ::after (a tree that lists them elsewhere is
    /// one Crane never reads).
    fn slot(self: *Fuzz, parent: u64, before: u64) u64 {
        const tree = &self.f.tree;
        const children = tree.at(parent).children.items;
        var at = before;
        if (at != 0) {
            var i = std.mem.indexOfScalar(u64, children, at).?;
            while (i < children.len and rank(tree.at(children[i]).kind) < 3) i += 1;
            at = if (i < children.len) children[i] else 0;
        }
        if (at == 0 and children.len > 0 and tree.at(children[children.len - 1]).kind == .after) at = children[children.len - 1];
        return at;
    }

    fn word(self: *Fuzz) []const u8 {
        if (self.isExtreme()) return any_words[self.rand.uintLessThan(usize, any_words.len)];
        if (self.version == 59 and self.rand.uintLessThan(u8, 4) != 0) return mark_words[self.rand.uintLessThan(usize, mark_words.len)];
        if (self.version == 58 and self.rand.uintLessThan(u8, 3) != 0) return operator_words[self.rand.uintLessThan(usize, operator_words.len)];
        if (self.version >= 25 and self.rand.uintLessThan(u8, 3) != 0) return turned_words[self.rand.uintLessThan(usize, turned_words.len)];
        if (self.version >= 22 and self.rand.uintLessThan(u8, 3) == 0) return soft_words[self.rand.uintLessThan(usize, soft_words.len)];
        return words[self.rand.uintLessThan(usize, words.len)];
    }

    /// Whether what is made now is to have an extreme number, or for text letters whose widths are found in other ways than an X's.
    fn isExtreme(self: *Fuzz) bool {
        if (self.extremes == null or self.rand.uintLessThan(u8, 3) != 0) return false;
        self.extremes.?.* += 1;
        return true;
    }

    /// Syllables of India, Thailand and Cambodia, joined letters, ideographs with and without marks between them, Hangul in parts, pictures that several characters are, marks upon marks, and what
    /// has a width of its own: tabs, line ends and spaces of several sizes.
    const any_words = [_][]const u8{
        "\u{915}\u{930}\u{94D}\u{924}\u{94D}\u{924}\u{935}\u{94D}\u{92F} \u{915}\u{94D}\u{937}\u{93F}",
        "\u{BA8}\u{BBF} \u{BB2}\u{BC8}\u{D15}\u{D4D}\u{D37}",
        "\u{E20}\u{E32}\u{E29}\u{E32}\u{E44}\u{E17}\u{E22}\u{E17}\u{E35}\u{E48}\u{E19}\u{E35}\u{E48}",
        "\u{1781}\u{17D2}\u{1798}\u{17C2}\u{179A}",
        "\u{627}\u{644}\u{633}\u{651}\u{644}\u{627}\u{645} \u{639}\u{644}\u{64A}\u{643}\u{645}",
        "\u{6F22}\u{5B57}\u{3001}\u{304B}\u{306A}\u{4EA4}\u{3058}\u{308A}\u{6587}\u{3002}\u{300C}\u{5B57}\u{300D}",
        "\u{1112}\u{1161}\u{11AB}\u{AE00} X",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{1F1EC}\u{1F1E7}\u{2764}\u{FE0F}",
        "e\u{301}\u{301}\u{301}\u{301}\u{301} \u{301}",
        "X\tX\t\tX\nX\n\n \u{3000}\u{2003}\u{A0}X",
        "ffi fl AVAVA To. 1/2",
        "\u{0}\u{FFFD}\u{FEFF}\u{10FFFF}",
    };

    /// Marks that have an empty half, in every order, among ideographs and by themselves, and narrow ones.
    const mark_words = [_][]const u8{
        "\u{300C}",                 "\u{300D}",           "\u{300D}\u{300C}",                                 "\u{300D}\u{300D}\u{3002}",                                 "\u{300C}\u{300C}\u{6F22}",
        "\u{6F22}\u{300D}\u{3000}", "\u{3000}\u{300C}",   "\u{6F22}\u{3001}\u{300C}\u{5B57}\u{300D}\u{3001}", "\u{30FB}\u{300C}\u{5B57}\u{300D}\u{30FB}",                 "(\u{300C}\u{6F22}\u{300D})",
        "\u{300D} \u{300C}",        "\u{300D}\n\u{300C}", "\u{300C}\u{5D0}\u{300D}",                          "\u{6F22}\u{5B57}\u{6F22}\u{5B57}\u{6F22}\u{300D}\u{300D}", "X\u{300D}\u{300C}X",
    };

    /// Letters from both sides, what has none of its own, and characters that say
    /// how what follows them runs.
    const turned_words = [_][]const u8{
        "\u{5D0}\u{5D1}\u{5D2}",
        "XX \u{5D0}\u{5D1} XXX \u{5D2}\u{5D3} X",
        "\u{5D0}\u{5D1} 12 (X) \u{5D2}",
        "\u{627}\u{628} 3,4 X",
        "[\u{5D0}",
        "XX] \u{AD}\u{5D0}",
        " 12 ",
        "\u{200F}",
        "\u{2067}XX \u{5D0}",
        "\u{202E}X\u{2069} X",
        "\u{5D0}\u{5D1}\u{5D2}\u{5D3}\u{5D4}\u{5D5}\u{5D6}\u{5D7}XX",
    };

    /// What an operator of a formula may be: one that grows along either side, one that is large, one that does neither, and no operator.
    const operator_words = [_][]const u8{ "(", ")", "|", " { ", "\u{2211}", "\u{222B}", "\u{2192}", "\u{23DF}", "^", "=", "+", "\u{2062}", "X", "&&" };

    const soft_words = [_][]const u8{ "XX\u{AD}XXXX", "XXX\u{AD}XX\u{AD}XXXXX XX", "\u{AD}", "XX\u{AD}", "\u{AD}XXXX\u{AD}XX" };

    /// A few elements that most of the changes before the next read are of.
    fn chooseFew(self: *Fuzz) void {
        self.few_count = 0;
        for (&self.few_nodes) |*node| {
            if (self.elements.items.len == 0) return;
            node.* = self.elements.items[self.rand.uintLessThan(usize, self.elements.items.len)];
            self.few_count += 1;
        }
    }

    /// A container element for a new child: the body or a live element.
    fn container(self: *Fuzz) u64 {
        if (self.few_count != 0 and self.rand.uintLessThan(u8, 4) != 0) {
            const node = self.few_nodes[self.rand.uintLessThan(usize, self.few_count)];
            // It may have been freed since.
            if (std.mem.indexOfScalar(u64, self.elements.items, node) != null) return node;
        }
        if (self.elements.items.len == 0 or self.rand.uintLessThan(u8, 4) == 0) return self.body;
        return self.elements.items[self.rand.uintLessThan(usize, self.elements.items.len)];
    }

    fn addElement(self: *Fuzz, parent: u64) !u64 {
        const tree = &self.f.tree;
        const called = self.newName();
        const id = try tree.element(parent, called, self.styleOf(called));
        try self.dress(id);
        try self.elements.append(testing.allocator, id);
        return id;
    }

    fn addText(self: *Fuzz, parent: u64) !u64 {
        const id = try self.f.tree.text(parent, self.word());
        try self.texts.append(testing.allocator, id);
        return id;
    }

    fn build(self: *Fuzz, count: usize) !void {
        if (self.hasTurns() and self.rand.uintLessThan(u8, 3) == 0) self.f.tree.at(if (self.rand.boolean()) self.body else self.f.tree.at(self.body).parent).style.writing_mode = self.chooseLines();
        if (self.isCalm()) try self.buildColumns();
        for (0..count) |_| {
            const parent = self.container();
            if (self.rand.uintLessThan(u8, 3) == 0) {
                _ = try self.addText(parent);
            } else {
                _ = try self.addElement(parent);
            }
        }
        if (self.version >= 2) for (0..count / 8) |_| {
            if (self.elements.items.len == 0) break;
            try self.addPseudo(self.elements.items[self.rand.uintLessThan(usize, self.elements.items.len)]);
        };
    }

    /// Version 36: containers of columns, with blocks in the blocks in them, of which most of the changes are.
    fn buildColumns(self: *Fuzz) !void {
        const r = self.rand;
        for (0..1 + r.uintLessThan(usize, 2)) |_| {
            var columns = test_tree.block();
            columns.column_count = 1 + r.uintLessThan(u32, 4);
            const holder = try self.addBlock(self.body, columns);
            for (0..1 + r.uintLessThan(usize, 3)) |_| {
                const around = try self.addBlock(holder, test_tree.block());
                for (0..1 + r.uintLessThan(usize, 3)) |_| {
                    const inner = try self.addBlock(around, test_tree.block());
                    if (r.uintLessThan(u8, 3) != 0) _ = try self.addText(inner);
                }
            }
        }
    }

    fn addBlock(self: *Fuzz, parent: u64, own: LayoutStyle) !u64 {
        const r = self.rand;
        var s = own;
        if (r.uintLessThan(u8, 3) == 0) s.margin[0] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 10)));
        if (r.uintLessThan(u8, 3) == 0) s.margin[2] = LayoutLength.fixed(@floatFromInt(r.uintLessThan(u32, 10)));
        s.column_span = r.uintLessThan(u8, 6) == 0;
        const id = try self.f.tree.element(parent, "div", s);
        try self.elements.append(testing.allocator, id);
        try self.blocks.append(testing.allocator, id);
        return id;
    }

    /// An element whose style changes.
    fn pick(self: *Fuzz) u64 {
        const r = self.rand;
        const all = if (self.isCalm() and r.uintLessThan(u8, 4) != 0) self.blocks.items else self.elements.items;
        // (Not of one that is gone.)
        const one = all[r.uintLessThan(usize, all.len)];
        return if (std.mem.indexOfScalar(u64, self.elements.items, one) != null) one else self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
    }

    /// Whether `node` is `ancestor` or under it.
    fn inside(self: *Fuzz, node: u64, ancestor: u64) bool {
        var at = node;
        while (at != 0) : (at = self.f.tree.at(at).parent) {
            if (at == ancestor) return true;
        }
        return false;
    }

    /// `node`, of which a style is told, is seen a little lower too.
    fn lower(self: *Fuzz, node: u64) void {
        var moves_now = self.f.tree.at(node).moves;
        moves_now.own[13] += 3;
        self.f.tree.movedBeside(node, moves_now);
    }

    fn connected(self: *Fuzz, node: u64) bool {
        return self.inside(node, TestTree.document.id);
    }

    fn mutate(self: *Fuzz) !void {
        const f = self.f;
        const r = self.rand;
        if (self.version >= 23 and self.elements.items.len != 0 and r.uintLessThan(u8, 4) == 0) {
            // A transform, which moves no revision: the layout stays current.
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            f.tree.at(element).moves = self.moves();
            f.note("transform {d}; ", .{element});
            _ = f.invalidate(element, .transform, 0);
            return;
        }
        if (self.version >= 29 and self.elements.items.len != 0 and r.uintLessThan(u8, 4) == 0) {
            // An attribute of a foreignObject, which has no box to report it of.
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            if (f.tree.at(element).foreign == null) return;
            self.draw(element);
            return f.mutated(element, .attribute);
        }
        if (self.hasTurns() and r.uintLessThan(u8, 40) == 0) {
            const element = if (r.boolean()) self.body else f.tree.at(self.body).parent;
            const own = &f.tree.at(element).style;
            own.writing_mode = self.chooseLines();
            own.combines = (own.writing_mode == .vertical_rl or own.writing_mode == .vertical_lr) and r.boolean();
            return f.restyled(element);
        }
        if (self.hasFormulas() and self.elements.items.len != 0 and r.uintLessThan(u8, 5) == 0) {
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            if (f.tree.at(element).namespace != .mathml) return;
            self.sayFormula(element);
            return f.mutated(element, .attribute);
        }
        if (self.version == 50 and self.elements.items.len != 0 and r.uintLessThan(u8, 5) == 0) {
            // Crane tells of the attribute, and of the style that it decides.
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            try self.dressList(element);
            f.mutated(element, .attribute);
            return f.restyled(element);
        }
        if (self.drawsTables() and self.elements.items.len != 0 and r.uintLessThan(u8, 6) == 0) {
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            try self.span(element);
            return f.mutated(element, .attribute);
        }
        if (self.hasLegends() and self.elements.items.len != 0 and r.uintLessThan(u8, 8) == 0) {
            const element = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
            try self.alignLegend(element);
            return f.mutated(element, .attribute);
        }
        switch (r.uintLessThan(u8, if (self.version >= 2) 7 else 6)) {
            // A pseudo-element's content or style: its element's style
            // report (Crane invalidates an element's pseudo-elements with it).
            6 => {
                if (self.pseudos.items.len == 0) return;
                const pseudo = self.pseudos.items[r.uintLessThan(usize, self.pseudos.items.len)];
                const owner = f.tree.at(pseudo).parent;
                if (owner == 0) return;
                const illustrated = self.hasPictures() and f.tree.at(pseudo).kind != .backdrop;
                if (illustrated and r.boolean()) {
                    try self.illustrate(pseudo);
                } else if (r.boolean()) {
                    f.tree.at(pseudo).text = self.word();
                    // (Those that it had stood in the other text.)
                    if (illustrated) try self.illustrate(pseudo);
                } else {
                    f.tree.at(pseudo).style.font_size = @floatFromInt(8 + r.uintLessThan(u32, 10));
                }
                if (self.version >= 23) self.lower(pseudo);
                f.restyled(owner);
            },
            // A text's data.
            0 => {
                if (self.texts.items.len == 0) return;
                const text = self.texts.items[r.uintLessThan(usize, self.texts.items.len)];
                f.tree.at(text).text = self.word();
                f.mutated(text, .text);
            },
            // An element's style, its children's inherited ones with it now
            // and then (an `.inherited` report).
            1, 2 => {
                if (self.elements.items.len == 0) return;
                const element = if (self.isCalm()) self.pick() else self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
                // A button that says something else: its attribute's report.
                if (self.version >= 15 and std.mem.eql(u8, f.tree.at(element).name, "input") and r.boolean()) {
                    f.tree.at(element).text = self.word();
                    return f.mutated(element, .attribute);
                }
                const was = f.tree.at(element).style;
                self.restyle(element);
                self.decide(element);
                const now = f.tree.at(element).style;
                // It may be the same to the layout, and is somewhere else (GitHub #513).
                if (self.version >= 23) self.lower(element);
                f.note("({s}/{s}/{s} {s} {s} -> {s}/{s}/{s} {s} {s}) ", .{ @tagName(was.display.box), @tagName(was.display.outer), @tagName(was.display.inner), @tagName(was.position), @tagName(was.float), @tagName(now.display.box), @tagName(now.display.outer), @tagName(now.display.inner), @tagName(now.position), @tagName(now.float) });
                f.restyled(element);
                if (r.boolean()) {
                    for (f.tree.at(element).children.items) |child| {
                        if (f.tree.at(child).kind != .element) continue;
                        if (!r.boolean()) continue;
                        f.tree.at(child).style.font_size = f.tree.at(element).style.font_size;
                        if (!self.connected(element)) f.tree.at(child).inherited_outside = true;
                    }
                    f.note("inherited {d}; ", .{element});
                    _ = f.invalidate(element, .inherited, 0);
                }
            },
            // An element or a text inserted.
            3 => {
                const parent = self.container();
                const children = f.tree.at(parent).children.items;
                const before: u64 = if (children.len == 0 or r.boolean()) 0 else children[r.uintLessThan(usize, children.len)];
                if (self.version >= 20 and self.out.items.len != 0 and r.boolean()) return self.putBack(parent, before);
                const node = if (self.version >= 3 and r.uintLessThan(u8, 10) == 0)
                    // A comment: a node that makes no box.
                    try f.tree.create(.{ .kind = .none, .has_style = false })
                else if (r.uintLessThan(u8, 3) == 0) blk: {
                    const id = try f.tree.create(.{ .kind = .text, .text = self.word(), .has_style = false });
                    try self.texts.append(testing.allocator, id);
                    break :blk id;
                } else blk: {
                    const called = self.newName();
                    const id = try f.tree.create(.{ .kind = .element, .name = called, .style = self.styleOf(called) });
                    try self.dress(id);
                    try self.elements.append(testing.allocator, id);
                    // Now and then with children of its own, made before it
                    // is inserted (their reports before its own).
                    if (self.version >= 3 and r.uintLessThan(u8, 3) == 0) {
                        for (0..1 + r.uintLessThan(usize, 3)) |_| {
                            const inner = if (r.boolean()) try self.addText(id) else try self.addElement(id);
                            f.inserted(id, inner);
                        }
                    }
                    break :blk id;
                };
                try f.tree.insertBefore(parent, node, self.slot(parent, before));
                if (self.version < 3) {
                    f.mutated(parent, .tree);
                    return self.insertedStyle(parent, node);
                }
                f.inserted(parent, node);
                self.insertedStyle(parent, node);
            },
            // A node removed.
            4 => {
                const pool = if (r.boolean()) self.elements.items else self.texts.items;
                if (pool.len == 0) return;
                const node = pool[r.uintLessThan(usize, pool.len)];
                const parent = f.tree.at(node).parent;
                if (parent == 0) return;
                f.tree.remove(node);
                if (self.version < 3) return f.mutated(parent, .tree);
                f.removed(parent, node);
                // Freed before the read now and then: its id names nothing
                // when the report is read.
                if (r.uintLessThan(u8, 4) == 0) {
                    f.note("free {d}; ", .{node});
                    self.forget(node);
                    f.tree.free(node);
                } else if (self.version >= 20) {
                    if (r.boolean()) try self.away(node);
                    if (r.boolean()) return self.out.append(testing.allocator, node);
                    // Where it was, or beside it.
                    const siblings = f.tree.at(parent).children.items;
                    try self.out.append(testing.allocator, node);
                    try self.putBack(parent, if (siblings.len == 0) 0 else siblings[r.uintLessThan(usize, siblings.len)]);
                }
            },
            // A connected node moved elsewhere (never into itself).
            else => {
                if (self.elements.items.len == 0) return;
                const node = self.elements.items[r.uintLessThan(usize, self.elements.items.len)];
                const old_parent = f.tree.at(node).parent;
                if (old_parent == 0) return;
                const parent = self.container();
                if (self.inside(parent, node)) return;
                f.tree.remove(node);
                if (self.version >= 3) f.removed(old_parent, node);
                try f.tree.insertBefore(parent, node, self.slot(parent, 0));
                if (self.version >= 3) {
                    f.inserted(parent, node);
                    return self.insertedStyle(parent, node);
                }
                f.mutated(old_parent, .tree);
                f.mutated(parent, .tree);
                self.insertedStyle(parent, node);
            },
        }
    }

    /// Version 4: an element inserted under a connected parent, reported
    /// `.style` as well, as Crane's style invalidation does (markInserted). And each
    /// element in it that inherits other values than when it was in a document
    /// last: the styles in it are made anew, which says so of each that is
    /// another one (GitHub #2452).
    fn insertedStyle(self: *Fuzz, parent: u64, node: u64) void {
        if (self.version < 4 and !self.inserted_style) return;
        if (self.f.tree.at(node).kind != .element or !self.connected(parent)) return;
        self.f.restyled(node);
        self.inheritedOutside(node);
    }

    fn inheritedOutside(self: *Fuzz, node: u64) void {
        for (self.f.tree.at(node).children.items) |child| {
            const at = self.f.tree.at(child);
            if (at.kind != .element) continue;
            if (at.inherited_outside) self.f.restyled(child);
            at.inherited_outside = false;
            self.inheritedOutside(child);
        }
    }

    /// One of those that are out, under `parent` before `before`.
    fn putBack(self: *Fuzz, parent: u64, before: u64) !void {
        const node = self.out.swapRemove(self.rand.uintLessThan(usize, self.out.items.len));
        const f = self.f;
        if (f.tree.at(node).freed or f.tree.at(node).parent != 0 or self.inside(parent, node)) return;
        try f.tree.insertBefore(parent, node, self.slot(parent, before));
        f.inserted(parent, node);
        self.insertedStyle(parent, node);
    }

    /// `node`, which was taken out, goes to another document, where what is in
    /// it changes one to three times.
    fn away(self: *Fuzz, node: u64) !void {
        const f = self.f;
        const r = self.rand;
        f.adopted(node);
        if (f.tree.at(node).kind != .element) return;
        f.elsewhere = true;
        defer f.elsewhere = false;
        for (0..1 + r.uintLessThan(usize, 3)) |_| {
            var in = node;
            while (r.uintLessThan(u8, 4) != 0) {
                const children = f.tree.at(in).children.items;
                if (children.len == 0) break;
                const child = children[r.uintLessThan(usize, children.len)];
                if (f.tree.at(child).kind != .element) break;
                in = child;
            }
            const children = f.tree.at(in).children.items;
            switch (r.uintLessThan(u8, 4)) {
                0 => {
                    const new = if (r.boolean()) try self.addText(in) else try self.addElement(in);
                    // Before a ::after, which the source lists last.
                    f.tree.remove(new);
                    try f.tree.insertBefore(in, new, self.slot(in, 0));
                    f.inserted(in, new);
                },
                1 => {
                    self.restyle(in);
                    self.decide(in);
                    f.restyled(in);
                },
                else => {
                    if (children.len == 0) continue;
                    const child = children[r.uintLessThan(usize, children.len)];
                    switch (f.tree.at(child).kind) {
                        .text => {
                            f.tree.at(child).text = self.word();
                            f.mutated(child, .text);
                        },
                        .element, .none => {
                            f.tree.remove(child);
                            f.removed(in, child);
                        },
                        else => {},
                    }
                },
            }
        }
    }

    /// Drop `node`'s subtree from the pools: it is freed.
    fn forget(self: *Fuzz, node: u64) void {
        for ([_]*std.ArrayList(u64){ &self.elements, &self.texts, &self.pseudos }) |pool| {
            if (std.mem.indexOfScalar(u64, pool.items, node)) |i| _ = pool.swapRemove(i);
        }
        for (self.f.tree.at(node).children.items) |child| self.forget(child);
    }

    /// A read of a random node's box, whatever it answers.
    fn read(self: *Fuzz) !void {
        const pool = if (self.rand.boolean() or self.texts.items.len == 0) self.elements.items else self.texts.items;
        if (pool.len == 0) return;
        const node = pool[self.rand.uintLessThan(usize, pool.len)];
        // A read that lays out what is skipped does so for the rest of the
        // round: seldom, so that rounds go on without.
        if (self.skipsContents()) {
            if (self.f.pages) |pages| pages.steps[pages.steps.len - 1].asked = node;
            if (!self.f.layout.isRendered(TestTree.document, .{ .id = node }) and self.rand.uintLessThan(u8, 30) != 0) return;
        }
        if (self.f.pages) |pages| pages.steps[pages.steps.len - 1].read = node;
        _ = self.f.layout.layoutBox(TestTree.document, .{ .id = node });
    }
};

/// (Those that there were before the breaks of pages: the pages of the rounds that once differed are made by these.)
fn columnBreak(r: std.Random) LayoutStyle.ColumnBreak {
    return switch (r.enumValue(enum { auto, avoid, always })) {
        inline else => |own| @field(LayoutStyle.ColumnBreak, @tagName(own)),
    };
}

/// What is seen of a random page, as it is and on paper: the list is a good one each time, whatever its source leaves open, and nothing of a layout for paper is left in the page's own, which
/// `Fixture.expectWhole` compares next.
const Painting = struct {
    const Compared = enum { all, some };

    fn paint(context: ?*anyopaque, node: platform.LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) callconv(.c) i32 {
        return write(node, what, to) catch |err| {
            const f: *Fixture = @alignCast(@fieldParentPtr("tree", @as(*TestTree, @ptrCast(@alignCast(context)))));
            f.has_wrong_box = f.has_wrong_box or err == error.WrongBox;
            return -1;
        };
    }

    fn write(node: platform.LayoutNode, what: *const platform.BoxToPaint, to: *platform.display_list.Builder) !i32 {
        // A layout's numbers are any that a page can say, but no box is nowhere.
        for ([_]platform.Rect{ what.box, what.whole }) |rect| for ([_]f64{ rect.x, rect.y, rect.width, rect.height }) |n| if (!std.math.isFinite(n)) return isWrong(node, what);
        // (What adding up lengths may be off by is less than nothing too.)
        if (what.box.width < -0.001 or what.box.height < -0.001) return isWrong(node, what);
        const box: platform.display_list.Rect = .of(number(what.box.x), number(what.box.y), @max(0, number(what.box.width)), @max(0, number(what.box.height)));
        switch (what.part) {
            .group => {
                const opened: i32 = @intCast(node.id % 3);
                for (0..@intCast(opened)) |_| try to.add(.layer, .{ .bounds = box, .opacity = 0.5 });
                return opened;
            },
            .group_end => {},
            .has_outline => return @intFromBool(node.id % 5 == 0),
            .reach => {},
            .link => try to.add(.link, .{ .rect = box, .target = try to.textOf("#x") }),
            // (Its colour says whose it is.)
            else => try to.add(.fill_rect, .{ .rect = box, .paint = .of(.hex(@intCast(node.id % (1 << 24)))) }),
        }
        return 0;
    }

    fn isWrong(node: platform.LayoutNode, what: *const platform.BoxToPaint) error{WrongBox} {
        std.debug.print("node {d} has a box {t} that is none: {any} of {any}\n", .{ node.id, what.part, what.box, what.whole });
        return error.WrongBox;
    }

    fn number(n: f64) f32 {
        return @floatCast(std.math.clamp(n, -1e9, 1e9));
    }

    /// (Sheets of many heights, and an element in seven has a page of another name.)
    fn sheetLook(_: ?*anyopaque, n: u32, printed: *const platform.PrintedSheet, out: *platform.PrintPage) callconv(.c) void {
        out.height = @floatFromInt(1 + (n *% 97 +% printed.name *% 31) % 700);
        out.around = @splat(@floatFromInt(printed.name % 3 * 10));
    }

    fn pageName(_: ?*anyopaque, node: platform.LayoutNode) callconv(.c) u32 {
        return if (node.id % 7 == 0) @intCast(node.id % 5) else 0;
    }

    /// (To the layout every error of its source is a want of memory: a box that is none has its own name here.)
    /// `which`: how many of its prints are compared with one that is written some sheets at a time, which is laid out twice more.
    fn check(f: *Fixture, r: std.Random, is_extreme: bool, which: Compared) !void {
        return draw(f, r, is_extreme, which) catch |err| if (f.has_wrong_box) error.WrongBox else err;
    }

    /// `is_extreme`: a page as high as there can be goes on for 10,001 small sheets, which is as many as there are at the most (column_breaks.zig), and each costs as much as one of any other page does
    /// (GitHub #2566). So its sheets are high ones, of which it has a hundred or two, after one read in three, and what is drawn there ends sooner than it does in
    /// a program.
    fn draw(f: *Fixture, r: std.Random, is_extreme: bool, which: Compared) !void {
        f.layout.source.?.paint = paint;
        f.layout.source.?.pageName = pageName;
        {
            var to: platform.display_list.Builder = .init(testing.allocator);
            defer to.deinit();
            try testing.expect(try f.layout.displayList(TestTree.document, .{ .width = 800, .height = 600 }, &to));
            var list = try to.finish(.{ .x = 800, .y = 600 });
            defer list.deinit();
            try platform.display_list.check(&list.list);
        }
        if (is_extreme and r.uintLessThan(u32, 3) != 0) return;
        var to: platform.display_list.Builder = .init(testing.allocator);
        defer to.deinit();
        if (is_extreme) to.own = .{ .commands = 100_000, .bytes = 64 << 20 };
        const width: f64 = @floatFromInt(1 + r.uintLessThan(u32, 900));
        const height: f64 = @floatFromInt(1 + r.uintLessThan(u32, if (r.boolean()) 1200 else 60));
        var sheet: platform.PrintSheet = .{ .width = width, .height = height, .step = 1500, .most = if (r.boolean()) 2 else 1, .window = .{ .width = @floatFromInt(1 + r.uintLessThan(u32, 900)), .height = @floatFromInt(1 + r.uintLessThan(u32, 700)) }, .look = if (r.uintLessThan(u32, 3) == 0) sheetLook else null };
        if (is_extreme) {
            sheet.height = @min(height * (1 << 18), platform.max_layout_length);
            sheet.step, sheet.look = .{ sheet.height + 300, null };
        }
        errdefer std.debug.print("on sheets of {d} by {d}\n", .{ sheet.width, sheet.height });
        const made = f.layout.printList(TestTree.document, sheet, &to) catch |err| return if (is_extreme and to.isFull()) {} else err;
        try testing.expect(made.count != 0 and made.times >= 1 and made.times <= sheet.most);
        var list = try to.finish(.{ .x = 1, .y = 1 });
        defer list.deinit();
        try platform.display_list.check(&list.list);
        // The same is on each sheet where they are written some at a time. (Of very many it would take too long here.)
        if (is_extreme or made.count > 200 or made.is_vertical or which == .some and @mod(sheet.width, 4) != 0) return;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const highest = made.times * @as(f64, if (sheet.look != null) 700 else sheet.height);
        var all: Sheets = .{ .allocator = arena.allocator(), .count = made.count, .step = sheet.step * made.times, .height = highest };
        try all.take(&list.list, 0, made.count);
        var some: Some = .{ .sheets = .{ .allocator = arena.allocator(), .count = made.count, .step = sheet.step * made.times, .height = highest }, .asked = sheet, .builder = &to };
        to = .init(testing.allocator);
        var few = sheet;
        // (One, two or three, and mostly of many as many as make six lists.)
        few.at_once, few.context, few.written = .{ @max(1 + made.count % 3, if (which == .all) 1 else made.count / 6), &some, Some.written };
        try testing.expectEqual(made, try f.layout.printList(TestTree.document, few, &to));
        try some.failure;
        const own, const other = .{ all.sorted(), some.sheets.sorted() };
        for (0..@max(own.len, other.len)) |i| {
            if (i < own.len and i < other.len and std.mem.eql(f32, &own[i], &other[i])) continue;
            std.debug.print("of {d} sheets, {d} at a time, in the order of sheet, left, top, width, height, how deep and node: {any} and all at once {any}\n", .{ made.count, few.at_once, if (i < other.len) other[i] else null, if (i < own.len) own[i] else null });
            return error.TestExpectedEqual;
        }
    }

    /// What is seen on each sheet: for each command that says where it draws the sheet, its rectangle there, how deep it is and whose.
    const Sheets = struct {
        allocator: std.mem.Allocator,
        count: u32,
        step: f64,
        /// How high the highest of them may be: what is below that is between it and the next one, and is on none.
        height: f64,
        all: std.ArrayList([7]f32) = .empty,

        fn take(self: *Sheets, list: *const platform.display_list.List, first: u32, count: u32) !void {
            const At = struct { by: [6]f64, clip: Shape, is_known: bool };
            var stack: std.ArrayList(At) = .empty;
            try stack.append(self.allocator, .{ .by = .{ 1, 0, 0, 1, 0, 0 }, .clip = &.{ .{ -1e9, -1e9 }, .{ 1e9, -1e9 }, .{ 1e9, 1e9 }, .{ -1e9, 1e9 } }, .is_known = true });
            for (list.commandsOf(list.main)) |command| {
                var now = stack.items[stack.items.len - 1];
                switch (list.item(command)) {
                    .pop => {
                        _ = stack.pop();
                        continue;
                    },
                    .transform => |m| {
                        const b = now.by;
                        now.by = .{ b[0] * m.a + b[2] * m.b, b[1] * m.a + b[3] * m.b, b[0] * m.c + b[2] * m.d, b[1] * m.c + b[3] * m.d, b[0] * m.e + b[2] * m.f + b[4], b[1] * m.e + b[3] * m.f + b[5] };
                        try stack.append(self.allocator, now);
                    },
                    .clip_rect => |clip| {
                        now.clip = try self.both(now.clip, &seen(&now.by, clip.shape.rect));
                        try stack.append(self.allocator, now);
                    },
                    .projection => {
                        now.is_known = false;
                        try stack.append(self.allocator, now);
                    },
                    .clip_path, .layer => try stack.append(self.allocator, now),
                    .fill_rect => |fill| if (now.is_known) {
                        const shape = try self.both(now.clip, &seen(&now.by, fill.rect));
                        const whole = boundsOf(shape) orelse continue;
                        const from_sheet: u32 = @intFromFloat(std.math.clamp(@floor(whole.y / self.step), @as(f64, @floatFromInt(first)), @as(f64, @floatFromInt(first + count))));
                        const to_sheet: u32 = @intFromFloat(std.math.clamp(@floor((whole.y + whole.height) / self.step) + 1, @as(f64, @floatFromInt(from_sheet)), @as(f64, @floatFromInt(first + count))));
                        for (from_sheet..to_sheet) |n| {
                            const from: f64 = @as(f64, @floatFromInt(n)) * self.step;
                            const at = boundsOf(try self.both(shape, &.{ .{ -2e9, from }, .{ 2e9, from }, .{ 2e9, from + self.height }, .{ -2e9, from + self.height } })) orelse continue;
                            try self.all.append(self.allocator, .{ @floatFromInt(n), tenths(at.x), tenths(at.y - from), tenths(at.width), tenths(at.height), @floatFromInt(stack.items.len), @round(fill.paint.color.blue * 255) + 256 * @round(fill.paint.color.green * 255) });
                        }
                    },
                    else => {},
                }
            }
        }

        /// The corners of what is seen of a rectangle, which other ones cut and a matrix may turn: a rectangle around it would have more in it than is seen, and a box that is all cut off would count.
        const Shape = []const [2]f64;

        fn seen(by: *const [6]f64, rect: platform.display_list.Rect) [4][2]f64 {
            var out: [4][2]f64 = undefined;
            for (&out, [4][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*corner, at| {
                const x = rect.x + at[0] * rect.width;
                const y = rect.y + at[1] * rect.height;
                corner.* = .{ by[0] * x + by[2] * y + by[4], by[1] * x + by[3] * y + by[5] };
            }
            return out;
        }

        /// What is in both: of `a` what is on the inner side of each edge of `b`.
        fn both(self: *Sheets, a: Shape, b: Shape) !Shape {
            const side = areaOf(b);
            if (side == 0) return &.{};
            var left = a;
            for (b, 0..) |from, n| {
                const to = b[(n + 1) % b.len];
                var out: std.ArrayList([2]f64) = .empty;
                for (left, 0..) |one, k| {
                    const next = left[(k + 1) % left.len];
                    const here, const there = .{ std.math.sign(side) * beside(from, to, one), std.math.sign(side) * beside(from, to, next) };
                    if (here >= 0) try out.append(self.allocator, one);
                    if ((here >= 0) == (there >= 0)) continue;
                    const part = here / (here - there);
                    try out.append(self.allocator, .{ one[0] + part * (next[0] - one[0]), one[1] + part * (next[1] - one[1]) });
                }
                left = out.items;
            }
            return left;
        }

        fn beside(from: [2]f64, to: [2]f64, at: [2]f64) f64 {
            return (to[0] - from[0]) * (at[1] - from[1]) - (to[1] - from[1]) * (at[0] - from[0]);
        }

        /// Twice that, and less than nothing where the corners go the other way around.
        fn areaOf(shape: Shape) f64 {
            var out: f64 = 0;
            for (shape, 0..) |one, n| {
                const next = shape[(n + 1) % shape.len];
                out += one[0] * next[1] - next[0] * one[1];
            }
            return out;
        }

        /// Null for one that is no wider than half a pixel, whichever way it lies: what rounding leaves of two that touch.
        fn boundsOf(shape: Shape) ?platform.Rect {
            if (shape.len < 3) return null;
            var from, var to = .{ shape[0], shape[0] };
            for (shape[1..]) |one| for (one, &from, &to) |at, *least, *most| {
                least.*, most.* = .{ @min(least.*, at), @max(most.*, at) };
            };
            const size: [2]f64 = .{ to[0] - from[0], to[1] - from[1] };
            if (!(@abs(areaOf(shape)) / 2 > 0.5 * @max(size[0], size[1]))) return null;
            return .{ .x = from[0], .y = from[1], .width = size[0], .height = size[1] };
        }

        fn tenths(n: f64) f32 {
            return @floatCast(@round(n * 10) / 10);
        }

        fn sorted(self: *Sheets) []const [7]f32 {
            sorting.unstable([7]f32, self.all.items, {}, struct {
                fn isBefore(_: void, a: [7]f32, b: [7]f32) bool {
                    return std.mem.order(f32, &a, &b) == .lt;
                }
            }.isBefore);
            return self.all.items;
        }
    };

    const Some = struct {
        sheets: Sheets,
        asked: platform.PrintSheet,
        builder: *platform.display_list.Builder,
        failure: anyerror!void = {},

        fn written(context: ?*anyopaque, first: u32, count: u32) callconv(.c) platform.PrintSheet.Next {
            const self: *Some = @ptrCast(@alignCast(context));
            self.take(first, count) catch |err| {
                self.failure = err;
                return .ends;
            };
            return .goes_on;
        }

        fn take(self: *Some, first: u32, count: u32) !void {
            var list = try self.builder.finish(.{ .x = 1, .y = 1 });
            defer list.deinit();
            self.builder.* = .init(testing.allocator);
            try platform.display_list.check(&list.list);
            try self.sheets.take(&list.list, first, count);
        }
    };
};

test "pages of random rounds that were painted, and laid out in another way than a whole layout has them (GitHub #717)" {
    for ([_]bool{ true, false }) |marks| {
        try fuzzRoundWith(0x747315e8f2499f2b, 37, .{ .paints = true, .marks = marks, .changes = 3 });
        try fuzzRoundWith(0xa32d205972eb70dd, 34, .{ .paints = true, .marks = marks, .changes = 3 });
        try fuzzRoundWith(0xa175a30aedba5d15, 53, .{ .paints = true, .marks = marks, .changes = 3 });
        // #2310: on paper a row in a box that clips below its end went down to the end of a column that has none.
        try fuzzRoundWith(0x379695df510a1385, 53, .{ .paints = true, .marks = marks, .changes = 3 });
        // #2411: a float below another one in a box that clips was on a sheet too far, and the box around them without an end on the one before.
        try fuzzRoundWith(0xa64704583fc9509b, 17, .{ .paints = true, .marks = marks, .changes = 3 });
        // #2311: a box that is moved in each of its columns by itself, on paper.
        try fuzzRoundWith(0x44972abb56b84545, 31, .{ .subgrids = false, .paints = true, .marks = marks, .changes = 40 });
        try fuzzRoundWith(0x1364d245c227e13, 47, .{ .subgrids = false, .paints = true, .marks = marks, .changes = 3 });
        try fuzzRoundWith(0x8111c0317a5b52ce, 31, .{ .paints = true, .marks = marks, .changes = 3 });
    }
    // #2487: a box that is moved in each of its pieces to another sheet than its own, and one of those in another that is moved.
    try fuzzRoundWith(0x68f83793a8a152eb, 25, .{ .paints = true, .changes = 3, .compares = .all });
    try fuzzRoundWith(0xf1ed0dd89f6e71ce, 45, .{ .paints = true, .changes = 3, .compares = .all });
    // A header that goes on over two sheets and more, on the later ones too, and is moved in others.
    try fuzzRoundWith(0x231658b49478a089, 31, .{ .paints = true, .changes = 3, .compares = .all });
    try fuzzRoundWith(0xe32ac20af9b7b982, 47, .{ .paints = true, .changes = 3, .compares = .all });
    // Half of a border of a table in a header is on the sheet behind the header's.
    try fuzzRoundWith(0x6ca7a9ee0b7783f7, 51, .{ .paints = true, .changes = 3, .compares = .all });
    // A `<wbr>` in the top layer, which has no box of its own there, was painted without what moves the box around it.
    try fuzzRoundWith(0xf17432363d6206bf, 24, .{ .paints = true, .changes = 3, .compares = .all });
    // And those of a table around one that is painted several times are there once.
    try fuzzRoundWith(0x8ce26ee50c22fc1b, 37, .{ .paints = true, .changes = 3, .compares = .all });
    // What is in a drawing that is a size container had the size of that in the window.
    try fuzzRoundWith(0xec80c7d96145ab62, 44, .{ .paints = true, .changes = 3, .compares = .all });
    // The backdrop of a box whose inside is skipped, which is in no box.
    try fuzzRoundWith(0xd7d751874e9b90a4, 17, .{ .paints = true, .changes = 3, .compares = .all });
    // #2646: no fault of these, but of who compares them: a clip that is turned, and a box that it cuts off.
    try fuzzRoundWith(0x6f37f3973b195336, 57, .{ .paints = true, .changes = 40 });
}

test "what a turned clip cuts off of a turned box is not seen on any sheet, though upright rectangles around the two meet (GitHub #2646)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // Of a box of 800 by 1,000 px, turned by six degrees: what is in its first 100 px down, or in the 100 px that begin 50 px below it.
    for ([_]f32{ 0, 1050 }, [_]usize{ 1, 0 }) |top, count| {
        var to: platform.display_list.Builder = .init(testing.allocator);
        defer to.deinit();
        try to.add(.transform, .{ .a = 0.995, .b = 0.0998, .c = -0.0998, .d = 0.995 });
        try to.add(.clip_rect, .{ .shape = .{ .rect = .of(0, top, 800, 100) } });
        try to.add(.fill_rect, .{ .rect = .of(0, 0, 800, 1000), .paint = .of(.hex(1)) });
        try to.pop();
        try to.pop();
        var list = try to.finish(.{ .x = 1, .y = 1 });
        defer list.deinit();
        var sheets: Painting.Sheets = .{ .allocator = arena.allocator(), .count = 1, .step = 2000, .height = 1500 };
        try sheets.take(&list.list, 0, 1);
        errdefer std.debug.print("{any}\n", .{sheets.sorted()});
        try testing.expectEqual(count, sheets.sorted().len);
        if (count != 0) try testing.expectEqual([7]f32{ 0, -10, 0, 806, 179.3, 3, 1 }, sheets.sorted()[0]);
    }
}

test "fuzz: random pages of each kind are painted, on a screen and on paper (GitHub #717)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x717);
    for ([_]u8{ 4, 9, 12, 13, 17, 18, 19, 23, 24, 25, 29, 31, 33, 34, 37, 44, 45, 47, 50, 51, 52, 53 }) |version| {
        for (0..3) |n| try fuzzRoundWith(prng.random().int(u64), version, .{ .paints = true, .paths = n == 1, .marks = n % 2 == 0, .changes = 3 });
    }
}

/// One fuzz round from `seed`: a random tree, then 30 times one to three
/// random reported mutations and a read, each compared with a whole layout.
fn fuzzRound(seed: u64, version: u8) !void {
    return fuzzRoundModel(seed, version, false);
}

/// `fuzzRound`, with an inserted or moved element reported `.style` too
/// (`Fuzz.inserted_style`) when `inserted_style`.
fn fuzzRoundModel(seed: u64, version: u8, inserted_style: bool) !void {
    return fuzzRoundWith(seed, version, .{ .inserted_style = inserted_style });
}

const Model = struct {
    inserted_style: bool = false,
    /// `Fixture.marks`.
    marks: bool = false,
    /// The most changes between two reads, three where nothing says more:
    /// with more, most are made to a few nodes (`Fuzz.few_nodes`).
    changes: usize = 3,
    /// The rows of half the grids (version 32) are those of the grid around, and more items stand by a line.
    subgrids: bool = false,
    /// Lines with something high on them stand beside floats of several sizes (`Fuzz.asOnLines`).
    lines: bool = false,
    /// Where the round adds what its layout was told of.
    held_back: ?*usize = null,
    /// It is painted after each read (`Painting`).
    paints: bool = false,
    compares: Painting.Compared = .some,
    /// Half of the elements that are transformed are on a path in what contains them (`TestTree.paths`).
    paths: bool = false,
    /// Half of the styles have one number or a few that are as large or as small as a page can make them (`Fuzz.Numbers`), and this has how many there were.
    extremes: ?*usize = null,
    /// Boxes have names, and a third of all are positioned and placed by such ones (`Fuzz.asAnchored`); this has how many asked.
    anchors: ?*usize = null,
    /// A page that differs is made as small as it gets and printed, which takes a minute or two. For who looks for a cause: no test that stays says so.
    shrinks: bool = false,
    /// Its steps are gone through once more in the end, as `shrinks` does, and the layout has to do the same again.
    goes_again: bool = false,
    /// Each read comes after one in which an allocation fails, one of the first thousand that it makes: this has how many did.
    failures: ?*usize = null,

    fn keepsPages(self: *const Model) bool {
        return self.shrinks or self.goes_again;
    }
};

const TestFonts = @import("page_fonts.zig").TestFonts;

/// `size-adjust` of the fonts that `Fuzz.fonts` has: what a page writes in percent, whatever that is.
const font_scales = [_]f32{ 0, 1e-30, 0.5, 1, 1e7, 1e30, std.math.floatMax(f32) };

/// Each character is a syllable, as wide as a syllable can be.
fn syllablesOf(_: *anyopaque, characters: []const u21, each: []i32) usize {
    @memset(each[0..characters.len], 9_000);
    return characters.len;
}

/// Whether a layout that goes through `steps`, as that of `round` did, has the same fault in the end, and none before.
fn differsAfter(round: *const Fixture, steps: []const smallest_page.Step) !bool {
    const again = try goThrough(round, steps, false);
    return again.fault == round.fault and again.about == round.about and again.at + 1 == steps.len;
}

const Again = struct {
    /// What was wrong, and at which step.
    fault: Fault = .none,
    about: u64 = 0,
    at: usize,
    /// The first step at which the layout had done something else than in the round, and what.
    other: ?usize = null,
    work: smallest_page.Work = .{},
};

/// `prints`: what is wrong at the last step is printed, as the round does.
fn goThrough(round: *const Fixture, steps: []const smallest_page.Step, prints: bool) !Again {
    var f = try Fixture.init();
    defer f.deinit();
    f.marks = round.marks;
    f.painted = round.painted;
    f.tree.draws, f.tree.paths, f.tree.quirks, f.tree.viewport, f.tree.numbers = .{ round.tree.draws, round.tree.paths, round.tree.quirks, round.tree.viewport, round.tree.numbers };
    try f.become(&steps[0]);
    if (round.tree.resolves != null) f.reportWhatResolves();
    try f.start();
    f.doc().tree.compact_at = 1;
    var out: Again = .{ .at = 0 };
    if (!std.meta.eql(f.work(), steps[0].work)) out.other = 0;
    for (steps[1..], 1..) |*step, n| {
        if (step.report_limit) |limit| f.doc().report_limit = limit;
        if (step.has_frame) f.layout.noteFallbacks(TestTree.document);
        try f.become(step);
        if (step.asked != 0 and !f.tree.at(step.asked).freed) _ = f.layout.isRendered(TestTree.document, .{ .id = step.asked });
        if (step.read != 0 and !f.tree.at(step.read).freed) _ = f.layout.layoutBox(TestTree.document, .{ .id = step.read });
        dropping.all(&f.tree.top_layer);
        try f.tree.top_layer.appendSlice(testing.allocator, step.top_layer);
        f.points = step.points;
        f.is_quiet = !prints or n + 1 != steps.len;
        out.at = n;
        f.expectWhole() catch {
            out.fault, out.about = .{ f.fault, f.about };
        };
        if (out.other == null and !std.meta.eql(f.work(), step.work)) out.other, out.work = .{ n, f.work() };
        if (out.fault != .none) return out;
        if (step.paints) |numbers| {
            var own = numbers;
            Painting.check(&f, own.random(), f.painted.is_extreme, f.painted.compares) catch {};
        }
    }
    return out;
}

/// The page of a round that failed, `f`, as small as its fault allows; or what stands in the way of that.
fn shrink(f: *const Fixture, pages: *smallest_page.Pages) !void {
    if (try pages.smallest(f, differsAfter)) {
        pages.print();
        _ = try goThrough(f, pages.steps, true);
        return;
    }
    const again = try goThrough(f, pages.steps, false);
    const last = pages.steps.len - 1;
    std.debug.print("gone through again, its {d} steps end otherwise: {t} at step {d}, and it was {t} at step {d}\n", .{ last, again.fault, again.at, f.fault, last });
    // (`Step` has not all of what the round did then.)
    if (again.other) |n| std.debug.print("  the layout has done something else from step {d} on: {any}, and in the round {any}\n", .{ n, again.work, pages.steps[n].work }) else std.debug.print("  it did the same at each of them\n", .{});
}

fn fuzzRoundWith(seed: u64, version: u8, model: Model) !void {
    // (A layout lets go of them as it ends.)
    var fonts: [font_scales.len]TestFonts = undefined;
    // Small letters and all from 128 on in one, those before that in another.
    if (version == 59) {
        const halves = [_]platform.FontHalf{ .{ .character = 0x3001, .moves = 0, .narrows = -500 }, .{ .character = 0x3002, .moves = 0, .narrows = -500 }, .{ .character = 0x300C, .moves = -500, .narrows = -500 }, .{ .character = 0x300D, .moves = 0, .narrows = -500 }, .{ .character = 0x30FB, .moves = -250, .narrows = -500 } };
        for (&fonts, font_scales) |*own, scale| own.init(&.{ .{ .units = 1000, .scale = scale, .ranges = &.{.{ .first = 0x80, .last = 0xFFFF }}, .tops = &@as([0x100]u16, @splat(1)), .halves = &halves }, .{ .units = 1500, .to = 0x7F, .scale = 1 } });
    } else for (&fonts, font_scales) |*own, scale| own.init(&.{ .{ .units = 1000, .scale = scale, .ranges = &.{ .{ .first = 'a', .last = 'z' }, .{ .first = 0x80, .last = 0x2FFF } }, .tops = &@as([0x30]u16, @splat(1)), .syllables = .{ .context = undefined, .widths = syllablesOf } }, .{ .units = 1500, .to = 0x7F, .scale = 1 } });
    defer for (&fonts) |*own| own.deinit();
    const inserted_style = model.inserted_style;
    var prng = std.Random.DefaultPrng.init(seed);
    const rand = prng.random();
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var f = try Fixture.init();
    defer f.deinit();
    if (model.failures != null) f.layout.allocator = failing.allocator();
    f.marks = model.marks;
    f.tree.draws = version >= 29;
    f.tree.paths = model.paths;
    defer if (model.held_back) |count| {
        count.* += f.held_back;
    };
    if (version >= 2 and rand.uintLessThan(u8, 4) == 0) f.tree.quirks = .quirks;
    _, const body = try test_tree.page(&f.tree);
    var fuzz: Fuzz = .{ .f = &f, .rand = rand, .body = body, .version = version, .subgrids = model.subgrids, .lines = model.lines, .extremes = model.extremes, .anchors = model.anchors, .fonts = &fonts, .inserted_style = inserted_style };
    defer fuzz.deinit();
    if (version == 8) {
        for (&fuzz.few) |*style| style.* = fuzz.styleOfItsOwn();
        f.tree.numbers = true;
    }
    if (fuzz.isExtreme()) f.tree.viewport = .{ .width = fuzz.extremeSize(false), .height = fuzz.extremeSize(false) };
    try fuzz.build(10 + rand.uintLessThan(usize, 50));
    if (version >= 7) f.reportWhatResolves();
    var pages: smallest_page.Pages = .init(testing.allocator);
    defer pages.deinit();
    if (model.keepsPages()) {
        f.pages = &pages;
        f.painted = .{ .is_extreme = model.extremes != null, .compares = model.compares };
        try pages.add(&f.tree, &.{});
    }
    try f.start();
    if (model.keepsPages()) pages.steps[0].work = f.work();
    // Compacted whenever half the fragment list is garbage: thirty steps
    // never reach the 1,024 slots a page's does.
    f.doc().tree.compact_at = 1;
    for (0..30) |_| {
        if (version == 7) f.doc().report_limit = 1 + rand.uintLessThan(usize, 12);
        if (model.changes > 3) fuzz.chooseFew();
        // (A frame, now and then.)
        const has_frame = model.anchors != null and rand.boolean();
        if (has_frame) f.layout.noteFallbacks(TestTree.document);
        for (0..1 + rand.uintLessThan(usize, model.changes)) |_| try fuzz.mutate();
        if (model.failures) |count| {
            // (What the pass works in comes from the allocator, and not from what the last one left it.)
            f.doc().contexts.trim(0);
            _ = f.doc().scratch.reset(.free_all);
            // (Most of what a pass takes it takes at its begin, and a small pass takes some dozens.)
            failing.has_induced_failure = false;
            failing.fail_index = failing.alloc_index + rand.uintLessThan(usize, @as(usize, 1) << @intCast(1 + rand.uintLessThan(u32, 10)));
            defer failing.fail_index = std.math.maxInt(usize);
            _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
            count.* += @intFromBool(failing.has_induced_failure);
            f.note("read with a failure at {d} | ", .{failing.fail_index});
        }
        if (model.keepsPages()) {
            for (f.doc().reports.items) |*report| try f.reports.append(testing.allocator, .{ .node = report.node.id, .reason = report.reason, .child = report.child.id });
            try pages.add(&f.tree, f.reports.items);
            pages.steps[pages.steps.len - 1].is_overflow = f.doc().reports_overflowed;
            pages.steps[pages.steps.len - 1].has_frame = has_frame;
            pages.steps[pages.steps.len - 1].report_limit = f.doc().report_limit;
            dropping.all(&f.reports);
        }
        try fuzz.read();
        f.note("read | ", .{});
        if (version >= 17) {
            for (&f.points) |*point| point.* = .{ .x = @floatFromInt(rand.uintLessThan(u32, 800)), .y = @floatFromInt(rand.uintLessThan(u32, 200)) };
            // The top layer in another order: reported by nobody. (Which anchor a box has goes by it, and whoever comes into it has another style.)
            if (model.anchors == null) f.tree.top_layer.clearRetainingCapacity();
            if (model.anchors == null) for (0..rand.uintLessThan(usize, 6)) |_| if (fuzz.elements.items.len > 0) {
                const node = fuzz.elements.items[rand.uintLessThan(usize, fuzz.elements.items.len)];
                if (std.mem.indexOfScalar(u64, f.tree.top_layer.items, node) == null) try f.tree.top_layer.append(testing.allocator, node);
            };
        }
        // (Nobody tells of the top layer.)
        if (model.keepsPages()) pages.steps[pages.steps.len - 1].top_layer = try pages.kept.allocator().dupe(u64, f.tree.top_layer.items);
        if (model.keepsPages()) pages.steps[pages.steps.len - 1].points = f.points;
        const is_whole = f.expectWhole();
        if (model.keepsPages()) pages.steps[pages.steps.len - 1].work = f.work();
        is_whole catch |err| {
            if (model.shrinks) {
                f.pages = null;
                try shrink(&f, &pages);
            }
            std.debug.print("fuzz round seed 0x{x}, version {d}{s}{s}{s}{s}, at most {d} changes between two reads\n", .{ seed, version, if (inserted_style and version < 4) " (an inserted element restyled)" else "", if (model.marks) ", told as Crane tells" else "", if (model.subgrids) ", with subgrids" else "", if (model.lines) ", with lines beside floats" else "", model.changes });
            return err;
        };
        if (model.keepsPages() and model.paints) pages.steps[pages.steps.len - 1].paints = prng;
        if (model.paints) Painting.check(&f, rand, model.extremes != null, model.compares) catch |err| {
            f.dump(1, 0);
            std.debug.print("painted in fuzz round seed 0x{x}, version {d}\n", .{ seed, version });
            return err;
        };
    }
    if (!model.goes_again) return;
    f.pages = null;
    const again = try goThrough(&f, pages.steps, false);
    if (again.fault == .none and again.other == null) return;
    std.debug.print("fuzz round seed 0x{x}, version {d}, gone through again: {t} at step {d}", .{ seed, version, again.fault, again.at });
    if (again.other) |n| std.debug.print("; the layout has done something else from step {d} on: {any}, and in the round {any}", .{ n, again.work, pages.steps[n].work });
    std.debug.print("\n", .{});
    return error.TestUnexpectedResult;
}

test "the steps of a round are all of what its layout was told and asked: another one that goes through them does the same at each" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2628);
    var asked: usize = 0;
    for ([_]u8{ 2, 4, 7, 8, 14, 17, 22, 24, 27, 29, 32, 34, 37, 46, 47, 51, 53, 55, 57, 58 }, 0..) |version, at| {
        for ([_]usize{ at % 4, (at + 2) % 4 }) |n| try fuzzRoundWith(prng.random().int(u64), version, .{ .goes_again = true, .marks = n % 2 == 0, .changes = if (n == 3) 40 else 3, .paints = n == 1, .anchors = if (n == 2 and version >= 17) &asked else null });
    }
}

test "fuzz: the layout is told as Crane tells it, of no change of a list or a text that it reads again anyway: every incremental layout equals the whole document's (GitHub #1125)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1125);
    var held_back: usize = 0;
    for ([_]u8{ 4, 6, 7, 8, 9, 10, 12, 13, 14, 15, 16, 17, 18, 19, 20 }) |version| {
        for (0..8) |_| try fuzzRoundWith(prng.random().int(u64), version, .{ .marks = true, .held_back = &held_back });
    }
    try testing.expect(held_back > 0);
}

test "fuzz: many changes between two reads, most of them of a few nodes, told as Crane tells them (GitHub #1125)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x51125);
    var held_back: usize = 0;
    for ([_]u8{ 4, 6, 7, 8, 9, 10, 12, 13, 14, 15, 16, 17, 18, 19, 20 }) |version| {
        for (0..8) |_| try fuzzRoundWith(prng.random().int(u64), version, .{ .marks = true, .changes = 40, .held_back = &held_back });
    }
    // Most rounds hold back dozens.
    errdefer std.debug.print("{d} changes were held back\n", .{held_back});
    try testing.expect(held_back > 2000);
}

test "fuzz: random mutations, each reported, then reads: every incremental layout equals the whole document's" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    // An inserted or moved element restyled, as Crane's style invalidation
    // reports it (markInserted): without it, a child moved out of the element
    // whose .inherited change reached it was a stale style Crane never
    // produces (GitHub #606; seed 0x946b36fdf9752650).
    for (0..60) |_| try fuzzRoundModel(prng.random().int(u64), 2, true);
}

test "fuzz (version 4): insertions and removals reported with the child - every kind at every position, comments, subtrees built before their insertion, removed nodes freed before the read, an inserted element restyled" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x584);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 4);
}

test "fuzz (version 5): relatively positioned boxes moved, in flow, inline, floated and around positioned ones, their insets changed (GitHub #647)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x647);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 5);
}

test "fuzz (version 6): positioned boxes in boxes that clip, at every depth, with and without their containing block between them: every box's overflow is the whole layout's (GitHub #797)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x797);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 6);
}

test "fuzz (version 7): a source that reports what it resolves in the middle of a pass, to a layout that keeps few reports: no change is lost where one is not kept (GitHub #844)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x844);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 7);
}

test "fuzz (version 8): a source that numbers its styles, most of them many elements': every box has the style a read in full gives it (GitHub #847)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x847);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 8);
}

test "fuzz (version 9): details and summaries, contents that are skipped and those asked for all the same (GitHub #713)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x713);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 9);
}

test "fuzz (version 10): boxes that scroll and boxes that clip, by the axis, lower than what is in them, their margins and line heights changed: every box's overflow is the whole layout's (GitHub #839)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x839);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 10);
}

test "fuzz (version 11): the same boxes, a third of them right-to-left: every box's overflow to its left is the whole layout's (GitHub #895)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x895);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 11);
}

test "a fuzz round that once differed (version 12): in a document with right-to-left boxes, one that comes to skip its contents reaches out to no side (GitHub #713, #895)" {
    try fuzzRound(0xbb9f063362d3b119, 12);
}

test "fuzz (version 12): boxes that scroll, clip and are right-to-left, with details, summaries and contents that are skipped in and around them (GitHub #713, #839, #895)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x839713);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 12);
}

test "a fuzz round that once differed (version 12): a relatively positioned block in a details element that had no box is moved by the side its new container says (GitHub #640)" {
    try fuzzRound(0x99250075ca1ecfda, 12);
}

test "fuzz rounds that once differed (versions 13 and 9): a fixed box is made again when a box around it comes to hold it, or holds it no more (GitHub #959)" {
    try fuzzRound(0xf8340112340dd00a, 13);
    try fuzzRound(0xfa304fed8297e5c6, 9);
}

test "fuzz (version 13): boxes that clip at each edge of theirs, moved out, and boxes with layout or paint containment, which hold the absolute and the fixed ones in them: every box's overflow is the whole layout's (GitHub #898, #958, #959)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x898);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 13);
}

test "fuzz (version 14): absolutely positioned boxes that fill their insets, take their size from what they hold, or are centred by automatic margins, in boxes whose size changes (GitHub #980)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x980);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 14);
}

test "fuzz (version 15): buttons and fields, inline-blocks, flex and grid containers, on lines that wrap and lines that do not, in boxes that are sized by them: every baseline and every place is the whole layout's (GitHub #1029, #1049, #1058)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1029);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 15);
}

test "fuzz (version 16): the same boxes with sizes, margins, paddings, insets and indents that are calculations, each style with its steps (GitHub #1047)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1047);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 16);
}

test "a fuzz round that once had no end (version 17): a word whose float's bottom, less its block's top and plus it again, is a little above that bottom (GitHub #1126)" {
    try fuzzRound(0x63ca2ed83acd8b6f, 17);
}

test "fuzz (version 17): boxes in the top layer and their backdrops, in and around boxes that clip, scroll, hold and are fixed, in one order and another: they are where a whole layout has them, and above what it has them above (GitHub #1048)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1048);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 17);
}

test "fuzz (version 18): size containers in one another, of whose size what is in them takes its width: every size is told, before what it decides is read (GitHub #1046)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1046);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 18);
}

test "a fuzz round that once differed (version 19): an element that had `display: contents` came into a select, and left it again with a label's text (GitHub #1050)" {
    try fuzzRound(0x6634b252a1ee79ec, 19);
}

test "fuzz (version 20): what was taken out is put back, from another document half the time, where it changed: nothing that was kept of it is there again" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x20);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 20, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz (version 19): selects among them, whose options come and go and say something else: each is as wide as the whole layout has it (GitHub #1050)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1050);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 19);
}

test "fuzz (version 21): list items with blocks, lines or nothing in them, and boxes with a least height: what a margin adjoins and how high an item is are the whole layout's (GitHub #1155, #1156)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1155);
    for (0..60) |_| try fuzzRound(prng.random().int(u64), 21);
}

test "fuzz (version 22): words with soft hyphens, `<wbr>`s, and positioned boxes in positioned inline boxes: every line ends, and every box is held, where the whole layout has it (GitHub #1150, #1208, #1284)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1150);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 22, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz (version 23): transformed boxes and boxes that hold and stack what is in them, whose transforms change with nothing laid out: every box reaches as far, and is hit, as in the whole layout (GitHub #513)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x513);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 23, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "a fuzz round that once differed (version 23): a turned box reaches as far as in a page that never had a right-to-left box, whose boxes keep how far left they reach (GitHub #513)" {
    for ([_]bool{ true, false }) |marks| try fuzzRoundWith(0x2415c6652a4dc1a4, 23, .{ .marks = marks, .changes = 3 });
}

test "fuzz (version 24): boxes that are held to so many lines, in one another and in floats, whose lines come and go: what is cut off and how high each box is are the whole layout's (GitHub #1326)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1326);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 24, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz (version 25): words of Hebrew, Arabic and numbers among the others, in boxes with any direction and any `unicode-bidi`: every line is in the order that the whole layout puts it in (GitHub #1324)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1324);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 25, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

/// A relatively positioned box of `style` whose left and right insets are both
/// set: the containing block's direction says which one moves it (CSS 2 9.4.3) -
/// 10px to the right in an ltr one, 30px to the left in an rtl one.
fn movedBySide(style: LayoutStyle) LayoutStyle {
    var s = sized(style, 20, 10);
    s.position = .relative;
    s.inset[3] = LayoutLength.fixed(10);
    s.inset[1] = LayoutLength.fixed(30);
    return s;
}

test "a fuzz round that once differed (version 8): of an element that the layout had the style of by its number alone it hears what leaves it, out of the document too (GitHub #847, #1125)" {
    try fuzzRoundWith(0xc8b7109dad66396c, 8, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 10): an inline box that was laid out as a block and is an inline box again keeps no end of its content (GitHub #839)" {
    try fuzzRound(0x85eadef650e342f8, 10);
}

test "fuzz rounds that once differed (versions 4, 5, 7 and 11): a right-to-left inline box is scrolled nowhere (GitHub #895)" {
    try fuzzRound(0x1e427fff57587ce8, 4);
    try fuzzRound(0x39d3e5788f4bd44b, 5);
    try fuzzRound(0x9a0e2ae87c1b5111, 7);
    try fuzzRound(0x45247b06879eb40, 11);
}

test "fuzz rounds that once differed (versions 4 and 8): a block in an inline box whose container is another one now (GitHub #993)" {
    try fuzzRound(0x3ac56acf4089cc2d, 4);
    try fuzzRound(0x9d6c1f41c2a0b49, 8);
}

test "a relatively positioned inline-block with both sides set, in an inline box, is moved by the other one when its block's direction changes (GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    const moved = try f.tree.element(span, "b", movedBySide(test_tree.inlineBlock()));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 10), (try f.rect(moved)).x);
    // Its own style and what it is offered are as they were.
    f.tree.at(p).style.direction = .rtl;
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    // The line starts at the right edge: at 80, then 30 to the left.
    try testing.expectEqual(@as(f64, 50), (try f.rect(moved)).x);
}

test "a relatively positioned float with both sides set is moved by the other one when a new box with another direction holds it (GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const level = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    const holder = try f.tree.element(level, "div", test_tree.contents());
    _ = try f.tree.text(holder, "XX");
    var style = movedBySide(test_tree.block());
    style.float = .left;
    const moved = try f.tree.element(holder, "b", style);
    // A block beside them: the text and the float are in an anonymous block.
    _ = try f.tree.element(level, "div", sized(test_tree.block(), null, 10));
    try f.start();
    const full = f.layout.full_passes;
    try testing.expectEqual(@as(f64, 10), (try f.rect(moved)).x);
    f.tree.at(holder).style = test_tree.block();
    f.tree.at(holder).style.direction = .rtl;
    f.restyled(holder);
    try f.expectWhole();
    try testing.expectEqual(full, f.layout.full_passes);
    try testing.expectEqual(@as(f64, -30), (try f.rect(moved)).x);
}

test "a relatively positioned block with both sides set, in a details element that comes to have a box with another direction, is moved by the other one (GitHub #640)" {
    // The box that holds the element's contents is made again, and the new one may have the old one's place in the tree's list: it has beside one
    // of these numbers of anonymous blocks.
    for (0..4) |others| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const level = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
        var style = test_tree.contents();
        style.details = true;
        style.details_open = true;
        const details = try f.tree.element(level, "details", style);
        const moved = try f.tree.element(details, "p", movedBySide(test_tree.block()));
        for (0..others) |_| {
            _ = try f.tree.text(details, "XX");
            _ = try f.tree.element(details, "div", sized(test_tree.block(), null, 10));
        }
        try f.start();
        const full = f.layout.full_passes;
        try testing.expectEqual(@as(f64, 10), (try f.rect(moved)).x);
        style.display = test_tree.block().display;
        style.direction = .rtl;
        f.tree.at(details).style = style;
        f.restyled(details);
        try f.expectWhole();
        try testing.expectEqual(full, f.layout.full_passes);
        // At the right edge, 280, then 30 to the left.
        try testing.expectEqual(@as(f64, 250), (try f.rect(moved)).x);
    }
}

test "a fuzz round that once differed (version 5): relatively positioned boxes under an element that is a block with its own direction now (GitHub #647; launch seed 0xe938f34f3cad8a86)" {
    try fuzzRound(0x2d2a698f3dc8e73e, 5);
}

test "fuzz rounds that once differed: a float that is a block now, display: contents to none, a chain under a float's context root" {
    try fuzzRound(0x58f4c3f8bfa1a969, 1);
    try fuzzRound(0x9102210b53287098, 1);
    try fuzzRound(0xbf424132963fe08d, 1);
}

test "fuzz rounds that once differed (version 2): a positioned box kept from a pass before placed ahead of the positioned box it is in now; an atomic inline restyled in place and the line it sits on" {
    try fuzzRound(0x96cc261f68985856, 2);
    try fuzzRound(0xb47a78f2ec492cac, 2);
}

test "a fuzz round that once differed (version 2, an inserted element reported by its style too): the last block of an inline-block, which scrolls no longer (GitHub #1439)" {
    try fuzzRoundModel(0x12f33c92acc163c2, 2, true);
}

test "fuzz rounds that once differed (version 3): a display: contents element made a box by a report before its removal's, in the level it was moved to" {
    try fuzzRound(0x4ce800fa0c6ee957, 3);
}

test "fuzz rounds that once differed (version 3): a Text node taken out of a display: contents parent made display: none in the same batch" {
    try fuzzRound(0xf7202e154e42f366, 3);
}

test "fuzz rounds that once differed (version 3): a child taken out of an element whose box another report had made again elsewhere" {
    try fuzzRound(0x9e6286c18594cb0d, 3);
}

test "fuzz rounds that once differed (version 3): a display: contents child taken out of a display: contents parent that had moved out of the document" {
    try fuzzRound(0xcafb8a82d23443ed, 3);
    try fuzzRound(0xafcea5b8636dbead, 3);
    try fuzzRound(0x1912dc1126d3c5b2, 3);
    try fuzzRound(0x318d44cea7d7f222, 3);
}

test "fuzz rounds that once differed (version 3): a child with no box moved from one element to another, in a batch that restyles detached elements" {
    try fuzzRound(0x22ce696a284c6eb7, 3);
}

test "fuzz rounds that once differed (version 3): a child freed after its removal and another moved into the same parent, read in one batch" {
    try fuzzRound(0x816c7ddf730b2d9f, 3);
}

test "fuzz rounds that once differed (version 3): two children moved in one batch, one into an element that had been display: contents" {
    try fuzzRound(0x13b4a836756c519b, 3);
}

test "fuzz rounds that once differed (version 3), on the regeneration path too: a display: contents element made display: none in the batch a child of it moved out" {
    try fuzzRound(0xf49239654e15d506, 3);
    try fuzzRound(0x845d3186b8e1b069, 3);
}

test "fuzz rounds that once differed (version 3), on the regeneration path too: a node moved into an element made again, its last box still in a display: contents sibling's level" {
    try fuzzRound(0x1580fa72d30704e1, 3);
}

test "fuzz rounds that once differed (version 2, an inserted element restyled): a node moved into the body and made display: contents, read there by the body's level generated again before its style report (GitHub #671; launch seed 0x4bd6424f4ba13401)" {
    try fuzzRoundModel(0xf1bf3516f2e8cef5, 2, true);
}

test "fuzz rounds that differed only without the inserted element's style report: a node moved out of the element whose .inherited change reached it" {
    try fuzzRoundModel(0x946b36fdf9752650, 2, true);
    try fuzzRound(0x946b36fdf9752650, 4);
    try fuzzRound(0x870029610bb44bb, 4);
    try fuzzRound(0x65ef452a382ebdb5, 4);
}

// ---------------------------------------------------------------------------
// Flex items (box_tree.Item, flex.answersAsBefore; GitHub #512)
// ---------------------------------------------------------------------------

fn flexbox(direction: LayoutStyle.FlexDirection) LayoutStyle {
    var s = test_tree.block();
    s.display.inner = .flex;
    s.flex_direction = direction;
    return s;
}

/// A grid container with those columns, and with rows of that kind.
fn gridbox(allocator: std.mem.Allocator, columns: []const u8, rows: []const u8) !LayoutStyle {
    var s = test_tree.block();
    s.display.inner = .grid;
    _ = try test_grid.declare(allocator, &s, "grid-template-columns", columns);
    _ = try test_grid.declare(allocator, &s, "grid-auto-rows", rows);
    return s;
}

/// A block with the automatic least sizes that a page's have.
fn itemStyle() LayoutStyle {
    var s = test_tree.block();
    s.min_width = .{};
    s.min_height = .{};
    return s;
}

/// How many boxes a read after `node`'s report lays out.
fn laidOutBy(f: *Fixture, node: u64, reason: platform.InvalidationReason) !u64 {
    const before = f.doc().tree.layouts;
    if (reason == .style) f.restyled(node) else f.mutated(node, reason);
    try f.expectWhole();
    return f.doc().tree.layouts - before;
}

test "containers in one another cost each level as many layouts as the next, however deep and whichever way they go (GitHub #512)" {
    // `twenty`: how many for twenty levels, each of them a container and a block beside
    // the next one.
    // (`height`: that of the first, and of each in it 10px less.)
    const Nest = struct { what: []const u8, twenty: u64, outer: LayoutStyle, inner: ?LayoutStyle = null, height: ?f64 = null, fits: bool = false, beside: LayoutStyle = sized(test_tree.block(), 10, 10) };
    const row = flexbox(.row);
    const column = flexbox(.column);
    var wrapping = column;
    wrapping.flex_wrap = .wrap;
    var middle = row;
    middle.align_items = .{ .position = .center };
    var by_baseline = row;
    by_baseline.align_items = .{ .position = .baseline };
    var column_middle = column;
    column_middle.align_items = .{ .position = .center };
    var as_high = row;
    as_high.height = LayoutLength.percentage(100);
    var column_by_baseline = column;
    column_by_baseline.align_items = .{ .position = .baseline };
    var going_on = row;
    going_on.flex_wrap = .wrap;
    // As wide as it is high, and that is half of what it is in.
    var of_height = sized(test_tree.block(), null, null);
    of_height.height = LayoutLength.percentage(50);
    of_height.aspect_ratio = 1;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const grid = try gridbox(arena.allocator(), "auto 1fr", "auto");
    var grid_by_baseline = grid;
    grid_by_baseline.align_items = .{ .position = .baseline };
    var grid_middle = grid;
    grid_middle.align_items = .{ .position = .center };
    grid_middle.justify_items = .{ .position = .center };
    var grid_as_high = try gridbox(arena.allocator(), "1fr auto", "1fr");
    grid_as_high.height = LayoutLength.percentage(100);
    var failed: usize = 0;
    for ([_]Nest{
        .{ .what = "rows", .twenty = 80, .outer = row },
        .{ .what = "rows that put their items in the middle", .twenty = 60, .outer = middle },
        .{ .what = "rows that align them by their baselines", .twenty = 40, .outer = by_baseline },
        .{ .what = "rows as high as what they are in", .twenty = 60, .outer = as_high },
        .{ .what = "columns", .twenty = 60, .outer = column },
        .{ .what = "columns that put them in the middle", .twenty = 60, .outer = column_middle },
        .{ .what = "a row in a column in a row", .twenty = 90, .outer = row, .inner = column },
        .{ .what = "columns that go on beside themselves", .twenty = 100, .outer = wrapping, .height = 2000 },
        .{ .what = "the same in a box that is as wide as they are", .twenty = 100, .outer = wrapping, .height = 2000, .fits = true },
        .{ .what = "a row in a column that goes on beside itself", .twenty = 80, .outer = wrapping, .inner = row, .height = 2000, .fits = true },
        .{ .what = "columns that align them by their baselines", .twenty = 60, .outer = column_by_baseline },
        .{ .what = "the same, each with a height", .twenty = 100, .outer = column_by_baseline, .height = 2000 },
        .{ .what = "a column that does so in a row that goes on below itself", .twenty = 100, .outer = going_on, .inner = column_by_baseline },
        .{ .what = "columns with something in them that is as wide as they are high", .twenty = 260, .outer = column_by_baseline, .height = 2000, .beside = of_height },
        .{ .what = "the same in columns that go on beside themselves", .twenty = 100, .outer = wrapping, .height = 2000, .fits = true, .beside = of_height },
        .{ .what = "grids", .twenty = 60, .outer = grid },
        .{ .what = "grids in a box that is as wide as they are", .twenty = 60, .outer = grid, .fits = true },
        .{ .what = "grids that put their items in the middle", .twenty = 60, .outer = grid_middle },
        .{ .what = "grids that align them by their baselines", .twenty = 60, .outer = grid_by_baseline },
        .{ .what = "grids as high as what they are in", .twenty = 60, .outer = grid_as_high },
        .{ .what = "a grid in a row in a grid", .twenty = 80, .outer = grid, .inner = row },
        .{ .what = "a grid in a column in a grid", .twenty = 80, .outer = grid, .inner = column },
        .{ .what = "grids with something in them that is as wide as they are high", .twenty = 480, .outer = grid, .beside = of_height },
        .{ .what = "the same in a box that is as wide as they are", .twenty = 380, .outer = grid, .beside = of_height, .fits = true },
    }) |nest| {
        var counts: [3]u64 = undefined;
        for ([_]usize{ 10, 20, 40 }, &counts) |deep, *count| {
            var f = try Fixture.init();
            defer f.deinit();
            _, const body = try test_tree.page(&f.tree);
            var fit = test_tree.block();
            if (nest.fits) fit.float = .left;
            var at = try f.tree.element(body, "div", fit);
            for (0..deep) |i| {
                var s = if (i % 2 == 1) nest.inner orelse nest.outer else nest.outer;
                s.min_width = .{};
                s.min_height = .{};
                if (nest.height) |height| s.height = LayoutLength.fixed(height - @as(f64, @floatFromInt(10 * i)));
                at = try f.tree.element(at, "div", s);
                _ = try f.tree.element(at, "p", nest.beside);
            }
            _ = try f.tree.text(try f.tree.element(at, "p", itemStyle()), "X XX XXX");
            try f.start();
            count.* = f.doc().tree.layouts;
        }
        if (2 * (counts[1] - counts[0]) == counts[2] - counts[1] and counts[2] - counts[1] <= nest.twenty) continue;
        std.debug.print("{s}, 10, 20 and 40 deep: {any}\n", .{ nest.what, counts });
        failed += 1;
    }
    if (failed != 0) return error.TestUnexpectedResult;
}

test "an item that answers as before is laid out alone; one that does not, with its container, and no other item (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", flexbox(.column));
    const row = try f.tree.element(outer, "div", flexbox(.row));
    var items: [30]u64 = undefined;
    var texts: [30]u64 = undefined;
    for (&items, &texts) |*item, *text| {
        item.* = try f.tree.element(row, "div", itemStyle());
        text.* = try f.tree.text(try f.tree.element(item.*, "p", test_tree.block()), "XX");
    }
    _ = try f.tree.element(outer, "p", sized(itemStyle(), null, 10));
    try f.start();
    // As wide as it was: the paragraph, and the item that is asked for its widths,
    // and that is measured and laid out.
    f.tree.at(texts[3]).text = "AB";
    try testing.expect(try laidOutBy(&f, texts[3], .text) <= 3);
    // Wider: the row moves the others, and lays out none of them.
    f.tree.at(texts[3]).text = "ABC";
    try testing.expect(try laidOutBy(&f, texts[3], .text) <= 8);
    try testing.expectEqual(@as(f64, 90), (try f.rect(items[4])).x);
    // Higher: each is as high as the row, and its contents stay.
    f.tree.at(texts[3]).text = "ABC ABC";
    f.tree.at(items[3]).style.width = LayoutLength.fixed(30);
    f.restyled(items[3]);
    f.mutated(texts[3], .text);
    const before = f.doc().tree.layouts;
    try testing.expectEqual(@as(f64, 20), (try f.rect(items[20])).height);
    try testing.expect(f.doc().tree.layouts - before <= 10);
    try f.expectWhole();
}

test "what an item says of itself is its container's to read: its order, how it flexes, where it stands (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = flexbox(.row);
    style.width = LayoutLength.fixed(300);
    style.height = LayoutLength.fixed(50);
    const row = try f.tree.element(body, "div", style);
    const a = try f.tree.element(row, "a", sized(itemStyle(), 50, null));
    const b = try f.tree.element(row, "b", sized(itemStyle(), 50, null));
    try f.start();
    const of_a = &f.tree.at(a).style;
    of_a.order = 1;
    _ = try laidOutBy(&f, a, .style);
    try testing.expectEqual(@as(f64, 50), (try f.rect(a)).x);
    try testing.expectEqual(@as(f64, 0), (try f.rect(b)).x);
    of_a.flex_grow = 1;
    _ = try laidOutBy(&f, a, .style);
    try testing.expectEqual(@as(f64, 250), (try f.rect(a)).width);
    of_a.align_self = .{ .position = .flex_end };
    of_a.height = LayoutLength.fixed(10);
    _ = try laidOutBy(&f, a, .style);
    try testing.expectEqual(@as(f64, 40), (try f.rect(a)).y);
    of_a.margin[3] = .{};
    of_a.flex_grow = 0;
    _ = try laidOutBy(&f, a, .style);
    try testing.expectEqual(@as(f64, 250), (try f.rect(a)).x);
    of_a.float = .left;
    f.tree.at(row).style.flex_direction = .row_reverse;
    f.restyled(row);
    _ = try laidOutBy(&f, a, .style);
    try testing.expectEqual(@as(f64, 250), (try f.rect(b)).x);
}

test "what an item answered goes with all that it was of: a picture that has its size late, a font, a container that is wider, a viewport (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", flexbox(.column));
    const row = try f.tree.element(outer, "div", flexbox(.row));
    const first = try f.tree.element(row, "div", itemStyle());
    const second = try f.tree.element(row, "div", itemStyle());
    var picture = test_tree.inlineBox();
    picture.min_width = .{};
    const img = try f.tree.element(try f.tree.element(first, "p", test_tree.block()), "img", picture);
    const text = try f.tree.element(first, "p", test_tree.block());
    _ = try f.tree.text(text, "XX");
    // One that is half as wide as a size container around it is.
    const query = try f.tree.element(try f.tree.element(first, "section", sizeContainer(200)), "div", flexbox(.row));
    var rigid = itemStyle();
    rigid.flex_shrink = 0;
    const half = try ofContainer(&f, query, 50, rigid);
    try f.start();
    try testing.expectEqual(@as(f64, 200), (try f.rect(second)).x);
    try testing.expectEqual(@as(f64, 100), (try f.rect(half)).width);
    // The picture's data came.
    f.tree.setNatural(img, .{ .has_width = true, .has_height = true, .width = 250, .height = 40 });
    _ = try laidOutBy(&f, img, .attribute);
    try testing.expectEqual(@as(f64, 250), (try f.rect(second)).x);
    try testing.expect((try f.rect(row)).height >= 50);
    // The text's font.
    f.tree.at(text).style.font_size = 200;
    _ = try laidOutBy(&f, text, .style);
    try testing.expectEqual(@as(f64, 400), (try f.rect(second)).x);
    // The container's width, which its item's is of.
    const section = f.tree.at(query).parent;
    f.tree.at(section).style.width = LayoutLength.fixed(500);
    _ = try laidOutBy(&f, section, .style);
    try testing.expectEqual(@as(f64, 250), (try f.rect(half)).width);
    try testing.expectEqual(@as(f64, 500), (try f.rect(second)).x);
    // Another viewport is another document: nothing is kept.
    f.tree.viewport.width = 300;
    f.tree.at(second).style.min_width = LayoutLength.percentage(50);
    f.tree.touchDocument();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 150), (try f.rect(second)).width);
}

test "an item beside a collapsed one is measured with that one on its line and without it: its container hears that either answer is another one (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = flexbox(.row);
    style.width = LayoutLength.fixed(100);
    const row = try f.tree.element(body, "div", style);
    var aside = sized(itemStyle(), 60, 10);
    aside.visibility = .collapse;
    aside.flex_shrink = 0;
    _ = try f.tree.element(row, "p", aside);
    const item = try f.tree.element(row, "div", itemStyle());
    const text = try f.tree.text(item, "XX X XXX");
    try f.start();
    try f.expectWhole();
    // Two lines in the 40px beside it, and one in the 80px that the item has: the line of the
    // container is as high as the first says.
    try testing.expectEqual(@as(f64, 80), (try f.rect(item)).width);
    try testing.expectEqual(@as(f64, 20), (try f.rect(row)).height);
    // As long, its longest word too, and as high where it stands.
    f.tree.at(text).text = "XX XXX X";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(row)).height);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "an item that was measured at two widths is asked again when a block in it changes, though that is as high as it was where it stands (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = flexbox(.row);
    style.width = LayoutLength.fixed(100);
    const row = try f.tree.element(body, "div", style);
    // 40px are left beside this one, and all of the 100px once it has collapsed.
    var aside = sized(itemStyle(), 60, 10);
    aside.visibility = .collapse;
    aside.flex_shrink = 0;
    _ = try f.tree.element(row, "p", aside);
    var fills = itemStyle();
    fills.flex_grow = 1;
    fills.flex_basis = LayoutLength.fixed(0);
    fills.min_width = LayoutLength.fixed(0);
    const item = try f.tree.element(row, "div", fills);
    const text = try f.tree.text(try f.tree.element(item, "p", test_tree.block()), "XX X XXX");
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(item)).width);
    try testing.expectEqual(@as(f64, 20), (try f.rect(row)).height);
    // One line in 100px, as before, and three in 40px.
    f.tree.at(text).text = "XX XXX X";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(row)).height);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "an item in which something is another one is measured again where a change that is deeper in the tree has its container laid out first (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = flexbox(.column);
    style.width = LayoutLength.fixed(100);
    style.height = LayoutLength.fixed(100);
    const column = try f.tree.element(body, "div", style);
    var grows = itemStyle();
    grows.flex_grow = 1;
    // (A container itself: its contents are laid out where it gets another height.)
    var row = grows;
    row.display.inner = .flex;
    const first = try f.tree.element(column, "div", row);
    const text = try f.tree.text(try f.tree.element(first, "p", test_tree.block()), "XXX");
    const second = try f.tree.element(column, "div", grows);
    var deep = second;
    for (0..3) |_| deep = try f.tree.element(deep, "div", test_tree.block());
    const deeper = try f.tree.text(deep, "XXX");
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(first)).height);
    // Two lines in the first, four in the second: 20 and 40 of the 100px, and a half each
    // of what is left. The second one's text is laid out first, and with it the column,
    // which makes the first item less high and so lays that text out too.
    f.tree.at(text).text = "XXXXXXXX XXXXXXXX";
    f.tree.at(deeper).text = "XXXXXXXX XXXXXXXX XXXXXXXX XXXXXXXX";
    f.mutated(text, .text);
    f.mutated(deeper, .text);
    try f.expectWhole();
    try testing.expectEqual([2]f64{ 40, 60 }, [2]f64{ (try f.rect(first)).height, (try f.rect(second)).height });
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "what is a flex container's item now is as high as what is in it, where a box below a block that did not change has one more child, and something deeper in the container changed too" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const container = try f.tree.element(body, "div", test_tree.contents());
    const item = try f.tree.element(container, "div", itemStyle());
    const inner = try f.tree.element(try f.tree.element(item, "div", test_tree.block()), "div", test_tree.block());
    _ = try f.tree.element(inner, "p", sized(test_tree.block(), 10, 10));
    var deep = try f.tree.element(container, "div", itemStyle());
    for (0..6) |_| deep = try f.tree.element(deep, "div", test_tree.block());
    const deeper = try f.tree.element(deep, "p", sized(test_tree.block(), 10, 10));
    try f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(item)).height);
    // This one is laid out first, and the container with it.
    f.tree.at(deeper).style.height = LayoutLength.fixed(20);
    f.restyled(deeper);
    // A column as wide as the page was, so that the block in the item is asked for nothing new. Nobody
    // knows of a box that is an item now whether what is in it goes by its height: it is asked how
    // high it is, and a second time with that.
    f.tree.at(container).style = sized(flexbox(.column), null, 200);
    f.restyled(container);
    f.inserted(inner, try f.tree.element(inner, "p", sized(test_tree.block(), 10, 30)));
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(item)).height);
}

test "an item that is a size container and has another text in its ::before, laid out with that in a round that does not read it yet: its container hears how high it is (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    // (Where an item with another height has its contents laid out again.)
    f.tree.quirks = .quirks;
    _, const body = try test_tree.page(&f.tree);
    const row = try f.tree.element(body, "div", flexbox(.row));
    // (With no automatic least width, for which the row would ask what is in it.)
    var style = sizeContainer(30);
    style.min_width = LayoutLength.fixed(0);
    const container = try f.tree.element(row, "div", style);
    const pseudo = try f.tree.pseudo(container, .before, "XX", test_tree.block());
    const beside = try f.tree.element(row, "p", sized(itemStyle(), 10, 10));
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(row)).height);
    // The item beside it is higher, so that the container is laid out again as high as that,
    // before what is in it is read.
    f.tree.at(pseudo).text = "XX XX XX";
    f.mutated(container, .inherited);
    f.tree.at(beside).style.height = LayoutLength.fixed(15);
    f.restyled(beside);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 30), (try f.rect(row)).height);
    try testing.expectEqual(@as(u64, 1), f.layout.full_passes);
}

test "a measure leaves nothing behind it: what stands, is scrolled and is placed in an item is where its layout has it (GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var around = test_tree.block();
    around.width = LayoutLength.fixed(60);
    const narrow = try f.tree.element(body, "div", around);
    var fit = test_tree.block();
    fit.float = .left;
    const box = try f.tree.element(narrow, "div", fit);
    const beside = try f.tree.text(try f.tree.element(box, "p", test_tree.block()), "XX");
    // Its width is asked for with each of the box: its items are measured as wide as
    // their contents are at the most, and laid out in less.
    var column = flexbox(.column);
    column.flex_wrap = .wrap;
    column.height = LayoutLength.fixed(100);
    const wrapping = try f.tree.element(try f.tree.element(box, "div", test_tree.block()), "div", column);
    const item = try f.tree.element(wrapping, "div", itemStyle());
    _ = try f.tree.text(try f.tree.element(item, "p", test_tree.block()), "XXXX XXXX");
    // In it a row, with one that scrolls and one that is placed.
    const inner = try f.tree.element(item, "div", flexbox(.row));
    var scrolls = sized(itemStyle(), 30, 15);
    scrolls.overflow_x = .scroll;
    scrolls.overflow_y = .scroll;
    const scroller = try f.tree.element(inner, "div", scrolls);
    const tall = try f.tree.text(try f.tree.element(scroller, "p", test_tree.block()), "X X X");
    var relative = itemStyle();
    relative.position = .relative;
    const holder = try f.tree.element(inner, "div", relative);
    _ = try f.tree.text(holder, "X");
    var absolute = test_tree.block();
    absolute.position = .absolute;
    absolute.inset[2] = LayoutLength.fixed(0);
    const placed = try f.tree.element(holder, "i", absolute);
    _ = try f.tree.text(placed, "X");
    try f.start();
    try f.expectWhole();
    const was = .{ try f.rect(item), try f.rect(placed), f.layout.layoutBox(test_tree.TestTree.document, .{ .id = scroller }).?.scroll_height };
    try testing.expectEqual(@as(f64, 60), was[0].width);
    // The width of the box is asked again, and is the same.
    f.tree.at(beside).text = "AB";
    _ = try laidOutBy(&f, beside, .text);
    try testing.expectEqual(was[0], try f.rect(item));
    try testing.expectEqual(was[1], try f.rect(placed));
    // The item is asked again, and answers the same.
    f.tree.at(tall).text = "A B C";
    _ = try laidOutBy(&f, tall, .text);
    try testing.expectEqual(was[0], try f.rect(item));
    try testing.expectEqual(was[1], try f.rect(placed));
    try testing.expectEqual(was[2], f.layout.layoutBox(test_tree.TestTree.document, .{ .id = scroller }).?.scroll_height);
}

test "in quirks mode a float and an inline-block that are stretched down in the body have the room that the body fills, whatever the html element and the body come to say of their heights (Quirks Mode 3.6, 3.7; GitHub #1746)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.quirks = .quirks;
    const html, const body = try test_tree.page(&f.tree);
    // (Which is as much as a percentage in it is of, or not.)
    f.tree.at(body).style.margin[0] = LayoutLength.fixed(30);
    f.tree.at(body).style.margin[2] = LayoutLength.fixed(20);
    var stretched = sized(test_tree.block(), 20, null);
    stretched.height = .{ .kind = .stretch };
    stretched.float = .left;
    const floated = try f.tree.element(body, "div", stretched);
    _ = try f.tree.text(floated, "XX");
    stretched.float = .none;
    stretched.display = test_tree.inlineBlock().display;
    const on_line = try f.tree.element(body, "b", stretched);
    _ = try f.tree.text(on_line, "XX");
    try f.start();
    const Step = struct { node: u64, height: LayoutLength = .{}, min: LayoutLength = .{}, max: LayoutLength = .{ .kind = .none }, high: f64 };
    // (Chrome 160 and Safari 27.3.)
    for ([_]Step{
        .{ .node = html, .high = 550 },
        .{ .node = html, .height = LayoutLength.percentage(100), .high = 550 },
        .{ .node = html, .height = LayoutLength.fixed(300), .high = 250 },
        .{ .node = html, .height = LayoutLength.fixed(300), .min = LayoutLength.fixed(400), .high = 350 },
        .{ .node = html, .min = LayoutLength.fixed(700), .high = 650 },
        .{ .node = html, .max = LayoutLength.fixed(100), .high = 50 },
        .{ .node = body, .max = LayoutLength.fixed(20), .high = 20 },
        .{ .node = html, .high = 20 },
        .{ .node = body, .min = LayoutLength.fixed(800), .high = 800 },
        .{ .node = body, .high = 550 },
    }) |step| {
        const style = &f.tree.at(step.node).style;
        style.height, style.min_height, style.max_height = .{ step.height, step.min, step.max };
        f.restyled(step.node);
        try f.expectWhole();
        for ([_]u64{ floated, on_line }) |node| try testing.expectEqual(step.high, (try f.rect(node)).height);
    }
}

test "in quirks mode a percentage is of an item's height past a block between them, and the item is measured again when what has it changes (Quirks Mode 3.5; GitHub #512)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.quirks = .quirks;
    _, const body = try test_tree.page(&f.tree);
    var style = flexbox(.column);
    style.height = LayoutLength.fixed(100);
    const column = try f.tree.element(body, "div", style);
    const item = try f.tree.element(column, "div", itemStyle());
    const between = try f.tree.element(item, "div", test_tree.block());
    var half = test_tree.block();
    half.height = LayoutLength.percentage(50);
    half.width = LayoutLength.fixed(20);
    const p = try f.tree.element(between, "p", half);
    const text = try f.tree.text(p, "XX");
    try f.start();
    try f.expectWhole();
    // (Chrome 160 and Firefox 162.)
    try testing.expectEqual(@as(f64, 10), (try f.rect(item)).height);
    try testing.expectEqual(@as(f64, 5), (try f.rect(p)).height);
    f.tree.at(text).text = "XX XX";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(item)).height);
    try testing.expectEqual(@as(f64, 10), (try f.rect(p)).height);
    // Another, which had none until now.
    f.tree.at(p).style.height = .{};
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).height);
    const late = try f.tree.element(between, "p", half);
    _ = try f.tree.text(late, "XX XX XX");
    f.inserted(between, late);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(item)).height);
    try testing.expectEqual(@as(f64, 25), (try f.rect(late)).height);
}

test "what a line-clamp container cut off is there again in a flex container that takes it in (GitHub #1326)" {
    try takesIn(.flex);
}

test "and in a grid container (GitHub #1326, #512)" {
    try takesIn(.grid);
}

fn takesIn(inner: platform.LayoutDisplay.Inner) !void {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var clamps = test_tree.block();
    clamps.width = LayoutLength.fixed(50);
    clamps.line_clamp = 1;
    const around = try f.tree.element(body, "div", clamps);
    const between = try f.tree.element(around, "div", test_tree.contents());
    _ = try f.tree.text(between, "aaaaa bbbbb");
    var low = test_tree.block();
    low.height = LayoutLength.fixed(10);
    const last = try f.tree.element(between, "div", low);
    const out = try f.tree.element(between, "div", low);
    f.tree.at(out).style.position = .absolute;
    try f.start();
    try testing.expect(f.doc().tree.isSuppressed(f.doc().tree.of(.{ .id = last }).?));
    f.tree.at(between).style = clamps;
    f.tree.at(between).style.line_clamp = 0;
    f.tree.at(between).style.display.inner = inner;
    f.tree.at(between).style.position = .fixed;
    f.restyled(between);
    try f.expectWhole();
    try testing.expect(!f.doc().tree.isSuppressed(f.doc().tree.of(.{ .id = last }).?));
}

test "what a line-clamp container cut off is there again when the container has no clamp any more, though it changed itself and is laid out before its container is (GitHub #1326)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var clamps = test_tree.block();
    clamps.width = LayoutLength.fixed(50);
    clamps.line_clamp = 1;
    const around = try f.tree.element(body, "div", clamps);
    _ = try f.tree.text(try f.tree.element(around, "p", test_tree.block()), "aaaaa bbbbb");
    const last = try f.tree.element(around, "p", test_tree.block());
    const text = try f.tree.text(last, "aaa");
    try f.start();
    try f.expectWhole();
    try testing.expect(f.doc().tree.isSuppressed(f.doc().tree.of(.{ .id = last }).?));
    // As high as it was: its container is laid out for its own change, and has nothing to
    // ask of it but its place.
    f.tree.at(text).text = "bbb";
    f.mutated(text, .text);
    f.tree.at(around).style.line_clamp = 0;
    f.restyled(around);
    try f.expectWhole();
    try testing.expect(!f.doc().tree.isSuppressed(f.doc().tree.of(.{ .id = last }).?));
    try testing.expectEqual(@as(f64, 30), (try f.rect(around)).height);
}

test "fuzz (version 26): flex containers in one another, rows and columns that wrap or not, whose items grow, shrink, are ordered, aligned and measured: every box is where the whole layout has it (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x512);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 26, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz rounds that once differed (version 27): a `<wbr>` that floats, and is a part of the text around it all the same, came into a block of blocks" {
    try fuzzRoundWith(0x15bf9d5932fa6008, 27, .{ .marks = true, .changes = 1 });
}

test "fuzz (version 27): the same, with sizes that are held by what is in the box, and heights in percent: every box is where the whole layout has it (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2512);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 27, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 28): positioned boxes that are aligned between their insets or where they were met, in blocks, on lines, in flex and in grid containers: every one is where the whole layout has it (GitHub #1325)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1325);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 28, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz rounds that once differed (version 29): a list in a drawing that changed twice between two layouts was told of no more; a box came to a drawing that had been elsewhere; a foreignObject's box is another one by its style; an svg element skipped what is in it; a foreignObject inherits from an element that has no box; an svg element, or what had a box and has none in a drawing, went into one out of a size container; a foreignObject was another box in a drawing that was elsewhere by then, which a later round read; the report of one was read after a round had asked for its style, in a drawing that was elsewhere (GitHub #1117)" {
    for ([_]u64{ 0x89b1c875884e4a0a, 0x7bc19054598930f7, 0x415fd371c4cb0303, 0x580209b9ec86fa51, 0x3ff6a7759df791c9, 0xe614a619116c0191, 0xe79fb0893352526b, 0x11fd07db3f479a19 }) |seed| try fuzzRoundWith(seed, 29, .{ .marks = true, .changes = 40 });
    for ([_]u64{ 0x750dcd7b35cbd4bf, 0x4a6921cf33b01fed, 0x247b48296835577b }) |seed| try fuzzRoundWith(seed, 29, .{ .marks = true });
    for ([_]u64{ 0x677879f870337a92, 0xcb3fbbfe616d54cc, 0x286c3cb717d8081e, 0x275cba96df4bc671 }) |seed| try fuzzRoundWith(seed, 29, .{ .changes = 40 });
}

test "fuzz (version 29): drawings whose foreignObjects come and go, grow, turn and move with anything in them: each box is where the whole layout has it, and is hit there (GitHub #1117)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1117);
    for (0..90) |n| try fuzzRoundWith(prng.random().int(u64), 29, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz (version 32): grids among them, their tracks of every kind, their items placed by lines, names, spans or not at all: every box is where the whole layout has it (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x3512);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 32, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a group of options has its label again when a legend goes that had no box (GitHub #1403)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const select = try f.tree.element(body, "select", test_tree.inlineBlock());
    try f.tree.setAttribute(select, "size", "3");
    const group = try f.tree.element(select, "optgroup", test_tree.block());
    f.tree.at(group).text = "XX";
    var hidden = test_tree.block();
    hidden.display = .{ .box = .none };
    const legend = try f.tree.element(group, "legend", hidden);
    const option = try f.tree.element(group, "option", test_tree.block());
    f.tree.at(option).text = "X";
    try f.start();
    try f.expectWhole();
    const without = (try f.rect(group)).height;
    f.tree.remove(legend);
    f.removed(group, legend);
    f.tree.free(legend);
    try f.expectWhole();
    try testing.expect((try f.rect(group)).height > without);
}

test "the button of a select that the page draws has what is written before it, its text and its icon, and an option the mark before it, while its picker is shown (GitHub #1403, #2447)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var drawn = test_tree.inlineBlock();
    drawn.base_select = true;
    const select = try f.tree.element(body, "select", drawn);
    const before = try f.tree.pseudo(select, .before, "XX", test_tree.inlineBox());
    const label = try f.tree.add(select, .{ .kind = .label, .text = "XXX", .has_style = false });
    const option = try f.tree.element(select, "option", test_tree.block());
    const mark = try f.tree.pseudo(option, .checkmark, "X", test_tree.inlineBox());
    _ = try f.tree.text(option, "XX");
    const icon = try f.tree.pseudo(select, .picker_icon, "X", test_tree.inlineBox());
    var anchors: platform.LayoutAnchors = undefined;
    const picker = try f.tree.pseudo(select, .picker, "", test_tree.picker(select, &anchors));
    try f.start();
    try f.expectWhole();
    const height = (try f.rect(before)).height;
    // XXXXXX, on one line: as many letters are 1 em each.
    try testing.expectEqual(6 * height, (try f.rect(select)).width);
    try testing.expect(f.doc().tree.of(.{ .id = option }) == null and f.doc().tree.of(.{ .id = mark }) == null);
    // Its style is asked for again, and is the same; then the mark, the text and the icon are others.
    _ = f.layout.invalidate(TestTree.document, .{ .id = body }, .inherited, .none);
    try f.expectWhole();
    f.tree.at(label).text = "X";
    _ = f.layout.invalidate(TestTree.document, .{ .id = select }, .tree, .none);
    try f.expectWhole();
    try testing.expectEqual(4 * height, (try f.rect(select)).width);
    f.tree.at(icon).text = "XX";
    f.restyled(select);
    try f.expectWhole();
    try testing.expectEqual(5 * height, (try f.rect(select)).width);
    f.tree.at(select).style.picker_open = true;
    try f.tree.top_layer.append(testing.allocator, picker);
    f.restyled(select);
    try f.expectWhole();
    try testing.expectEqual(5 * height, (try f.rect(select)).width);
    try testing.expectEqual((try f.rect(mark)).x, (try f.rect(option)).x);
    f.tree.at(mark).text = "XXX";
    f.restyled(option);
    try f.expectWhole();
    try testing.expectEqual(3 * height, (try f.rect(mark)).width);
    f.tree.at(select).style.picker_open = false;
    @import("dropping").all(&f.tree.top_layer);
    f.restyled(select);
    try f.expectWhole();
    try testing.expect(f.doc().tree.of(.{ .id = option }) == null and f.doc().tree.of(.{ .id = icon }) != null);
}

test "a group of options in the picker of a select that the page draws has its name in a line above them (GitHub #2447)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var drawn = test_tree.inlineBlock();
    drawn.base_select = true;
    drawn.picker_open = true;
    const select = try f.tree.element(body, "select", drawn);
    const first = try f.tree.element(select, "option", test_tree.block());
    _ = try f.tree.text(first, "XX");
    const group = try f.tree.element(select, "optgroup", test_tree.block());
    f.tree.at(group).text = "XXX";
    const second = try f.tree.element(group, "option", test_tree.block());
    _ = try f.tree.text(second, "XX");
    var anchors: platform.LayoutAnchors = undefined;
    const picker = try f.tree.pseudo(select, .picker, "", test_tree.picker(select, &anchors));
    try f.tree.top_layer.append(testing.allocator, picker);
    try f.start();
    try f.expectWhole();
    const line = (try f.rect(first)).height;
    try testing.expect(line > 0);
    try testing.expectEqual((try f.rect(first)).y + line, (try f.rect(group)).y);
    try testing.expectEqual((try f.rect(group)).y + line, (try f.rect(second)).y);
    try testing.expectEqual(2 * line, (try f.rect(group)).height);
}

test "fuzz (version 50): list boxes, with options, groups of them and anything else in them, that show another number of rows, are drop-down boxes for a while, and have labels that change (GitHub #1403)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1403);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 50, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "a fuzz round that once differed (version 32, with subgrids): the margin in percent of a subgrid with other lines was of the column that it had been in before (GitHub #1486)" {
    try fuzzRoundWith(0xdd832244fa58a46, 32, .{ .subgrids = true, .changes = 40 });
}

test "a fuzz round that once differed (version 31): where the line of an item is that goes down a column was asked, and its width was held to be of its height from then on (GitHub #1431)" {
    try fuzzRoundWith(0x255bdb7dce510a2c, 31, .{ .changes = 1 });
}

test "a fuzz round that once differed (version 32, with subgrids): the height of one at a width that it was asked for before was taken, with what it had told the rows around it at another width (GitHub #1486)" {
    try fuzzRoundWith(0x8ced49b5c337ff99, 32, .{ .subgrids = true, .changes = 40 });
}

test "a fuzz round that once differed (version 30): a float before a picture stood where the margin of that would have had it, until it was laid out again" {
    try fuzzRoundWith(0x2c13bae4ba10fb12, 30, .{ .changes = 1 });
}

test "fuzz (version 32, with subgrids): their first row shares its line with the items beside it: every box is where the whole layout has it (GitHub #1486)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x34512);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 32, .{ .subgrids = true, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 26), of few changes: what a container keeps of its items is old once something in one of them is another one (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1512);
    for (0..60) |_| try fuzzRoundWith(prng.random().int(u64), 26, .{ .changes = 1 });
}

test "fuzz (version 30): boxes that fill what they are in, blocks whose contents stand in their middle or at their end, and boxes that align the blocks in them: every one is where the whole layout has it (GitHub #1395, #1390, #1489)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1395);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 30, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3 });
}

test "fuzz (version 31): tables and their parts, in one another and in anything else, over some columns and rows, with borders that collapse, hidden rows and columns: every box is where the whole layout has it (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x3512);
    for (0..90) |n| try fuzzRoundWith(prng.random().int(u64), 31, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 33): tables and grids in one another and in anything else: every box is where the whole layout has it (GitHub #512)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x33512);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 33, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 37): pictures in what pseudo-elements have written, and markers in and beside their items, which come, go and are others: every box is where the whole layout has it (GitHub #1708)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1708);
    for (0..90) |n| try fuzzRoundWith(prng.random().int(u64), 37, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a positioned box between two insets fills them by the alignment that is along the lines of its containing block, whose lines go another way now (GitHub #1325)" {
    for ([_]bool{ false, true }) |down| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var holder = sized(test_tree.block(), 200, 100);
        holder.position = .relative;
        holder.writing_mode = .vertical_rl;
        const around = try f.tree.element(body, "div", holder);
        // (What is in this one is laid out again when it changes itself.)
        const between = try f.tree.element(around, "div", test_tree.block());
        var held = test_tree.block();
        held.position = .absolute;
        held.inset = @splat(LayoutLength.fixed(0));
        // Down it is its height that is of the insets with the one of the two, and with the other it is that of its contents.
        if (down) held.align_self = .{ .position = .center } else held.justify_self = .{ .position = .center };
        const box = try f.tree.element(between, "div", held);
        _ = try f.tree.element(box, "div", sized(test_tree.block(), 30, 10));
        try f.start();
        const before = try f.rect(box);
        try testing.expectEqual(@as(f64, 200), if (down) before.width + 170 else before.width);
        f.tree.at(around).style.writing_mode = .horizontal_tb;
        f.restyled(around);
        try f.expectWhole();
        const after = try f.rect(box);
        try testing.expectEqual(@as(f64, if (down) 200 else 30), after.width);
        try testing.expectEqual(@as(f64, if (down) 10 else 100), after.height);
    }
}

test "an item of a grid that is aligned by its baseline, and no less high than its contents, is so by those that it has now (GitHub #512)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var grid = test_tree.block();
    grid.display.inner = .grid;
    try testing.expect(try test_grid.declare(arena.allocator(), &grid, "grid-template-rows", "20px"));
    const around = try f.tree.element(body, "div", grid);
    var held = test_tree.block();
    held.align_self = .{ .position = .baseline };
    held.height = .{ .kind = .stretch };
    held.min_height = .{ .kind = .min_content };
    const item = try f.tree.element(around, "div", held);
    const high = try f.tree.element(item, "div", sized(test_tree.block(), null, 100));
    var half = test_tree.block();
    half.height = LayoutLength.percentage(50);
    _ = try f.tree.element(item, "div", half);
    try f.start();
    // Its contents are laid out in the row, of which the second is a half, 10, and hold it (Chrome 160. Firefox 162 has 100 and 30, half of nothing that is known, and in Safari 27.3 it is as high as the row: GitHub #1601).
    try testing.expectEqual(@as(f64, 110), (try f.rect(item)).height);
    f.tree.at(high).style.height = LayoutLength.fixed(30);
    f.restyled(high);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(item)).height);
}

test "fuzz rounds that once differed (version 33): a caption in a table of nobody's, whose direction is another one with that of the inline box it is in; a table left what is around it to be laid out; an item that is aligned by its baseline was first given a height of what had been in it (GitHub #512)" {
    try fuzzRoundWith(0xd298bd6649ba7d36, 33, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0x41222b6d9db6512e, 33, .{ .marks = false, .changes = 40 });
    try fuzzRoundWith(0xd8fee709b4c10744, 33, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0xdd623d322bdac51a, 33, .{ .marks = false, .changes = 40 });
}

test "fuzz rounds that once differed (version 31): something in an item was still to be laid out when its container asked it again; cells had the borders of a table that they were in no longer; what stood in a cell had been moved with its contents; a table had been measured at another width; one was asked how wide it is before it heard of a cell; what takes no room in a cell that is measured was as high as in one that is not; a box in a cell of nobody's did not hear of a row that begins at the other side; a group of rows forgot that it had such a cell; and a details element had boxes in a group of columns (GitHub #512)" {
    try fuzzRoundWith(0x35afd301d15c387d, 31, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0xd217e52e97f8abf, 31, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0x6d5526e945884d76, 31, .{ .marks = false, .changes = 40 });
    try fuzzRoundWith(0xc4259546589361c, 31, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0x441bd7b59640e148, 31, .{ .marks = false, .changes = 3 });
    try fuzzRoundWith(0x345b850579e1e06a, 31, .{ .marks = false, .changes = 3 });
    try fuzzRoundWith(0x36bf356549f82adb, 31, .{ .marks = false, .changes = 1 });
    try fuzzRoundWith(0x6909c96f4493f33d, 31, .{ .marks = false, .changes = 40 });
    try fuzzRoundWith(0x1a2ba573ddf0b243, 31, .{ .marks = true, .changes = 3 });
    try fuzzRoundWith(0x3697a294e5dbd9e3, 31, .{ .marks = false, .changes = 1 });
    // (How high a box is that says it, below one that nobody knows the height of: block.zig `heightOf`.)
    try fuzzRoundWith(0x7ae9cd6b060aab59, 31, .{ .marks = false, .changes = 40 });
    // (What waited in the inner cell was laid out for the second question that its table was asked: incremental.zig `markAround`.)
    try fuzzRoundWith(0xca84449ea75d128a, 31, .{ .marks = true, .changes = 40 });
    // (What came to one drawing out of another, whose own boxes went after the first one was asked: incremental.zig `readDrawings`.)
    try fuzzRoundWith(0x987bd0f89ff5dc98, 31, .{ .marks = false, .changes = 40 });
    // (A pseudo-element had its first style when its container's size was known, and the source of these tests said that nothing had changed:
    // test_tree.zig `mix`.)
    try fuzzRoundWith(0x714b8d1ca8232bdc, 31, .{ .marks = false, .changes = 1 });
    // (A `<wbr>` that is called a column was one in a group of columns, with all that was in it, and is an inline box: box_tree.zig `isNoPart`.)
    try fuzzRoundWith(0x486bbde63741b9d5, 31, .{ .marks = false, .changes = 40 });
    // (The insets of a positioned box made its width no more, since the lines of its containing block go another way: block.zig `placePositioned`.)
    try fuzzRoundWith(0x607bebd8cfbd630b, 31, .{ .marks = true, .changes = 40 });
}

test "fuzz rounds that once differed (version 44): the first columns of a page are in a size container; nothing but a box across is in them; what stands beside something has nothing solid in it; an item with columns was measured before its height was known, and what is in it was not placed; a positioned box is in another one; a box across is in one with its own height (GitHub #1372)" {
    const Round = struct { u64, bool, usize };
    for ([_]Round{
        .{ 0x299ad3931e108f88, false, 40 }, .{ 0xee757e90744c0214, false, 1 }, .{ 0xf80824b24f9e68aa, false, 40 }, .{ 0xb478e03b63c14156, true, 40 },
        .{ 0x707c7d67c4e876a5, true, 3 },   .{ 0x322c6090419d525, true, 40 },  .{ 0x9dda05a10a1e67ff, false, 1 },  .{ 0x21d4469a86f644e1, false, 1 },
    }) |round| try fuzzRoundWith(round[0], 44, .{ .marks = round[1], .changes = round[2] });
}

test "a fuzz round that once differed (version 46): a container of columns is scrolled over a column more, where a box was met that has its place elsewhere, wherever that was last time (GitHub #1372)" {
    try fuzzRoundWith(0x31f8edae68f42a92, 46, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once differed (version 46): how high a box across the columns is was taken off an inline box around it each time that somebody asked how far something can be scrolled (GitHub #2298)" {
    try fuzzRoundWith(0xb6410eec3582ef05, 46, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once had a box without an end (version 47): a float stands where it is, and not where it was when the columns were tried with more above it (GitHub #1372)" {
    try fuzzRoundWith(0x37b6df32f051c2e0, 47, .{ .marks = false, .changes = 1 });
}

test "a fuzz round that once read a box that was gone (version 46): a positioned box in a box across the columns of a container that is in the columns of another one (GitHub #1372)" {
    try fuzzRoundWith(0xdf1d8b8ebdab6c2e, 46, .{ .marks = true, .changes = 40 });
}

test "what stands in the columns of a container is known until something in it is another one: a change beside it shares nothing out again (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    var items: [4]u64 = undefined;
    for (&items) |*item| item.* = try f.tree.element(container, "p", sized(test_tree.block(), null, 20));
    // It is held by the page, and stands at the bottom of that.
    var absolute = sized(test_tree.block(), 5, 5);
    absolute.position = .absolute;
    absolute.inset[2] = LayoutLength.fixed(0);
    const placed = try f.tree.element(items[3], "i", absolute);
    var holds = test_tree.block();
    holds.position = .relative;
    f.tree.at(body).style = holds;
    const beside = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    try f.expectWhole();
    const kept = &f.doc().tree.columns.values()[0];
    try testing.expectEqual(Rect{ .x = 50, .y = 20, .width = 50, .height = 20 }, try f.rect(items[3]));
    // The page is higher: the one at its bottom is elsewhere.
    f.tree.at(beside).style.height = LayoutLength.fixed(40);
    f.restyled(beside);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 75), (try f.rect(placed)).y);
    // With that at the top nothing in the container is another one: no list is made of what is in it.
    f.tree.at(placed).style.inset[0] = LayoutLength.fixed(0);
    f.tree.at(placed).style.inset[2] = .{};
    f.restyled(placed);
    try f.expectWhole();
    const known = kept.moves.?.boxes.ptr;
    for ([_]f64{ 30, 50, 70 }) |height| {
        f.tree.at(beside).style.height = LayoutLength.fixed(height);
        f.restyled(beside);
        try f.expectWhole();
        try testing.expectEqual(known, kept.moves.?.boxes.ptr);
    }
    // One of them is higher, and the next column begins with another one.
    f.tree.at(items[0]).style.height = LayoutLength.fixed(60);
    f.restyled(items[0]);
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .width = 50, .height = 20 }, try f.rect(items[1]));
}

test "a positioned box is where the columns around have it, though the container in these that it was met in is as it was (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 200, 100);
    columns.column_count = 2;
    columns.column_fill_auto = true;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    const above = try f.tree.element(container, "p", sized(test_tree.block(), null, 30));
    var holds = test_tree.block();
    holds.position = .relative;
    const holder = try f.tree.element(container, "div", holds);
    // No column parts an inline-block, and what is in it is in columns of its own.
    var whole = sized(test_tree.block(), 100, null);
    whole.display = .{ .outer = .inline_, .inner = .flow_root };
    const around = try f.tree.element(holder, "div", whole);
    columns.width, columns.height = .{ .{}, .{} };
    columns.column_fill_auto = false;
    const inner = try f.tree.element(around, "div", columns);
    _ = try f.tree.element(inner, "p", sized(test_tree.block(), null, 10));
    const met = try f.tree.element(inner, "p", sized(test_tree.block(), null, 10));
    // It has no room below where it was met, and goes on in the second column of the outer ones.
    var absolute = sized(test_tree.block(), 5, 90);
    absolute.position = .absolute;
    const placed = try f.tree.element(met, "i", absolute);
    try f.start();
    try f.expectWhole();
    for ([_]f64{ 40, 20, 60 }) |height| {
        f.tree.at(above).style.height = LayoutLength.fixed(height);
        f.restyled(above);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 0), (try f.rect(placed)).y);
    }
}

test "columns are shared out by a table's rows as they are now, though the box around that is only seen elsewhere from now on, and another change has them laid out first (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    _ = try f.tree.element(container, "p", sized(test_tree.block(), null, 10));
    const around = try f.tree.element(container, "div", test_tree.block());
    // (In a table of nobody's, and what is in it in a cell of nobody's, which is another box when the text is another one.)
    var rows = test_tree.block();
    rows.display = .{ .box = .internal, .internal = .table_row_group };
    const group = try f.tree.element(around, "div", rows);
    const text = try f.tree.text(group, "X");
    var deep = try f.tree.element(body, "div", test_tree.block());
    for (0..8) |_| deep = try f.tree.element(deep, "div", test_tree.block());
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .width = 10, .height = 10 }, try f.rect(group));
    // The deepest one is climbed from first, up to the page's body.
    f.tree.at(deep).style.height = LayoutLength.fixed(5);
    f.restyled(deep);
    f.tree.at(around).style.stacks = true;
    f.restyled(around);
    f.tree.at(text).text = "XX";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .width = 20, .height = 10 }, try f.rect(group));
}

test "balanced columns are as high as a positioned box in them asks for, when that one has changed alone (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    var holds = sized(test_tree.block(), null, 40);
    holds.position = .relative;
    const holder = try f.tree.element(container, "div", holds);
    var absolute = sized(test_tree.block(), 10, 20);
    absolute.position = .absolute;
    absolute.inset[0] = LayoutLength.fixed(10);
    const menu = try f.tree.element(holder, "i", absolute);
    const below = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(below)).y);
    // 10 and 90 high: 50 in each of the two.
    f.tree.at(menu).style.height = LayoutLength.fixed(90);
    f.restyled(menu);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(below)).y);
    // It is further down.
    f.tree.at(menu).style.inset[0] = LayoutLength.fixed(30);
    f.restyled(menu);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 60), (try f.rect(below)).y);
    // The page holds it: it is in none of them.
    holds.position = .static;
    f.tree.at(holder).style = holds;
    f.restyled(holder);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(below)).y);
}

test "columns are as high as a positioned box in them is now, though a change elsewhere that is further in has them laid out before that box is (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_fill_auto = true;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    var holds = sized(test_tree.block(), null, 10);
    holds.position = .relative;
    const holder = try f.tree.element(container, "div", holds);
    // (As wide as it says: one that is as wide as its contents is laid out again for any change in it.)
    var absolute = sized(test_tree.block(), 20, null);
    absolute.position = .absolute;
    absolute.inset[0] = LayoutLength.fixed(10);
    const menu = try f.tree.element(holder, "i", absolute);
    const list = try f.tree.element(menu, "div", test_tree.block());
    const item = try f.tree.element(list, "p", sized(test_tree.block(), 10, 40));
    const below = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    var deep = below;
    for (0..8) |_| deep = try f.tree.element(deep, "div", test_tree.block());
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(below)).y);
    for ([_]f64{ 90, 20, 60 }, 1..) |high, n| {
        // The deepest one is climbed from first, up to the page's body, which lays out all in it that is marked.
        f.tree.at(deep).style.height = LayoutLength.fixed(@floatFromInt(n));
        f.restyled(deep);
        f.tree.at(below).style.height = .{};
        f.restyled(below);
        f.tree.at(item).style.height = LayoutLength.fixed(high);
        f.restyled(item);
        try f.expectWhole();
        try testing.expectEqual(10 + high, (try f.rect(below)).y);
    }
}

test "a positioned box in a box across the columns of a container in other columns is laid out before these are filled: nothing is read of it that is gone (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 400, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const outer = try f.tree.element(body, "div", columns);
    columns.width = .{};
    const middle = try f.tree.element(outer, "div", columns);
    // The middle one's own layout has this box as a row of its own: what is in it is parted by the outer one alone.
    var spans = test_tree.block();
    spans.column_span = true;
    const across = try f.tree.element(middle, "div", spans);
    var holds = sized(test_tree.block(), null, 10);
    holds.position = .relative;
    const holder = try f.tree.element(across, "div", holds);
    // (As wide as it says: one that is as wide as its contents is laid out again for any change in it.)
    var absolute = sized(test_tree.block(), 20, null);
    absolute.position = .absolute;
    absolute.inset[0] = LayoutLength.fixed(0);
    const menu = try f.tree.element(holder, "i", absolute);
    // A block in an inline box has a line to itself: the list of these names it.
    const line = try f.tree.element(menu, "span", test_tree.inlineBox());
    var items: [3]u64 = undefined;
    for (&items) |*item| item.* = try f.tree.element(line, "p", sized(test_tree.block(), 10, 40));
    try f.start();
    try f.expectWhole();
    for (items) |item| {
        f.tree.remove(item);
        f.removed(line, item);
        f.tree.free(item);
        try f.expectWhole();
    }
}

test "a box stands across the columns from a change on, or no longer: what it is in is laid out again, and the margins above and below it are its own (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    const around = try f.tree.element(container, "div", test_tree.block());
    var own = sized(test_tree.block(), null, 20);
    own.margin[0] = LayoutLength.fixed(5);
    own.margin[2] = LayoutLength.fixed(5);
    const box = try f.tree.element(around, "p", own);
    const below = try f.tree.element(around, "div", sized(test_tree.block(), null, 40));
    try f.start();
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(box)).width);
    f.tree.at(box).style.column_span = true;
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 0, .y = 5, .width = 100, .height = 20 }, try f.rect(box));
    try testing.expectEqual(Rect{ .x = 0, .y = 30, .width = 100, .height = 20 }, try f.rect(below));
    // A box around it holds what is fixed in it from now on: what is in that stands across nothing (CSS Multicol 1 6.1).
    f.tree.at(around).style.transformed = true;
    f.tree.at(around).style.holds = .any;
    f.restyled(around);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(box)).width);
    f.tree.at(around).style.transformed = false;
    f.tree.at(around).style.holds = .nothing;
    f.restyled(around);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 100), (try f.rect(box)).width);
    f.tree.at(box).style.column_span = false;
    f.restyled(box);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(box)).width);
}

test "a container of columns is parted in those around it or not by how many these are: one of them more, or none any more, is heard in all (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var around = test_tree.block();
    around.column_count = 1;
    const outer = try f.tree.element(body, "div", around);
    const middle = try f.tree.element(outer, "div", around);
    var columns = sized(test_tree.block(), 100, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(middle, "div", columns);
    const last = try f.tree.element(container, "div", around);
    for (0..4) |_| _ = try f.tree.element(last, "p", sized(test_tree.block(), null, 10));
    try f.start();
    try f.expectWhole();
    // It is in three others, and in one column with all of it.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 50, .height = 40 }, try f.rect(last));
    // In two others it is in two columns. (The one between is as wide as it was, and nothing asks what is in it again.)
    f.tree.at(outer).style.column_count = 0;
    f.restyled(outer);
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 100, .height = 20 }, try f.rect(last));
    f.tree.at(outer).style.column_count = 1;
    f.restyled(outer);
    try f.expectWhole();
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .width = 50, .height = 40 }, try f.rect(last));
}

test "a foreignObject stands across no columns, whatever its style says: a box that its drawing is in is as high as all that is in it, however often it was asked (GitHub #1372)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.draws = true;
    _, const body = try test_tree.page(&f.tree);
    var columns = sized(test_tree.block(), 200, null);
    columns.column_count = 2;
    columns.column_gap = LayoutLength.fixed(0);
    const container = try f.tree.element(body, "div", columns);
    const parted = try f.tree.element(container, "div", sized(test_tree.block(), null, 100));
    const drawing = try f.tree.element(parted, "svg", sized(test_tree.block(), 50, 30));
    f.tree.at(drawing).namespace = .svg;
    var across = test_tree.block();
    across.column_span = true;
    const shown = try f.tree.element(drawing, "foreignObject", across);
    f.tree.at(shown).foreign = .{ .width = 40, .height = 20, .matrix = .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = 0, .f = 0 } };
    _ = try f.tree.element(parted, "div", sized(test_tree.block(), 10, 90));
    try f.start();
    const read = struct {
        fn high(of: *Fixture, id: u64) f64 {
            return of.layout.layoutBox(TestTree.document, .{ .id = id }).?.scroll_height;
        }
    };
    try testing.expectEqual(@as(f64, 120), read.high(&f, parted));
    // Something is laid out, and nothing in the container.
    const beside = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    f.inserted(body, beside);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 120), read.high(&f, parted));
}

test "fuzz (version 44): columns in one another, in floats, items and positioned boxes, whose contents come, go, grow and ask for breaks: every box has its pieces where the whole layout has them, and is hit there (GitHub #1372)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1372);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 44, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 54): first letters, first lines, rubies, and boxes whose edges are on each line and in each column, among all others: every box is where the whole layout has it" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x54);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 54, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 46): one property of a box is another one, and all else is as it was: every box is where the whole layout has it (GitHub #1372)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x61372);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 46, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 47): fieldsets and legends in columns and around them, and pictures in what is written before and behind what is in these: every box has its pieces where the whole layout has them (GitHub #1372, #1432, #1708)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1372_0047);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 47, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 45): tables and grids in columns: every box has its pieces where the whole layout has them, and is hit there (GitHub #512, #1372)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x51372);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 45, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (versions 52 and 53): lines that run in any way in one another, in all that boxes can be, and a page whose lines turn: every box is where the whole layout has it (GitHub #1431)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1431_0051);
    for (0..80) |n| try fuzzRoundWith(prng.random().int(u64), if (n % 4 < 2) 53 else 52, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a fuzz round that once differed (version 53): a vertical box with a ratio was as wide as the lines made it that somebody had asked for last, where its own widths were kept (GitHub #1431)" {
    try fuzzRoundWith(0xf2c3499d31e630fa, 53, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once ended the layout (version 53): a vertical table with a ratio that is as high as something says was asked for its lines before it had a record (GitHub #1431)" {
    try fuzzRoundWith(0xbe2ec9ac07e8d0c7, 53, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once differed (version 53): the line of a vertical item of a grid was asked in another height than its width (GitHub #1431)" {
    try fuzzRoundWith(0xf31beadb409ada, 53, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once differed (version 53): the paddings in percent of a vertical fieldset that a ratio says the width of, asked how wide it is in between (GitHub #1431)" {
    try fuzzRoundWith(0x4b615567b88ad3b9, 53, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once differed (version 52): a transform in a box whose lines turn, which was asked how wide it is and not laid out (GitHub #1431)" {
    try fuzzRoundWith(0x441f161ee871c231, 52, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 37): what is as high as there is room for it was as wide as the height of a box farther out makes it, which was another one each time (GitHub #2620)" {
    try fuzzRoundWith(0x6f921d1292ea63c1, 37, .{ .changes = 40 });
}

test "a fuzz round that once differed (version 37): what a vertical item of a column says in percent counted for nothing when it was asked the first time (GitHub #1431)" {
    try fuzzRoundWith(0x7813d8f3eec76974, 37, .{ .marks = true, .changes = 3 });
}

test "a fuzz round that once differed (version 34): the cells of a table in a grid were asked how wide they are with the height of the table around them, and the grid read what they had said last (GitHub #512)" {
    try fuzzRoundWith(0xb1bd85be6a4dff54, 34, .{ .marks = true, .changes = 3 });
}

test "a fuzz round that once differed (version 33): what a moved box with no width has left of it ended a hair beside its edge after one layout, and on it after another (GitHub #513)" {
    try fuzzRoundWith(0x36cd868f47a7bc3c, 33, .{ .marks = true, .changes = 40 });
}

test "fuzz (version 4, with lines beside floats): what stands on them reaches down to floats further down, or no more: every box is where the whole layout has it (GitHub #1866)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1866);
    for (0..90) |n| try fuzzRoundWith(prng.random().int(u64), 4, .{ .lines = true, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a fuzz round that once differed (version 4): what is in an element inherited another font size from it while it was in no document, and the test told that to nobody when it came into one (GitHub #2452)" {
    for ([_]bool{ true, false }) |marks| for ([_]usize{ 1, 3, 40 }) |changes| try fuzzRoundWith(0x65d42d3d2a702666, 4, .{ .lines = true, .marks = marks, .changes = changes });
}

test "a fuzz round that once differed (version 55): a table with a break in it was without an end in columns that wrap in columns (GitHub #2306)" {
    try fuzzRoundWith(0x5ccef96353e30036, 55, .{ .marks = true, .changes = 40 });
}

test "fuzz (version 56): widths, limits and flex bases that are fit-content() of a length or a percentage: every box is where the whole layout has it (GitHub #1745)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1745);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 56, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a fuzz round that once differed (version 57): what a line-clamp container had cut off was not there in the formula that it came to be in (GitHub #2435)" {
    try fuzzRoundWith(0xfa0e8af3593473e9, 57, .{ .marks = true, .changes = 40 });
}

test "fuzz rounds that once differed (version 57): a button that came into a formula stood on a line of its own there, one that left it stood on none, and a formula in a grid was as wide as its contents were the time before (GitHub #2435)" {
    try fuzzRoundWith(0x5df8e073c4b9114a, 57, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0xfcde0fdb5779d20e, 57, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0x8f3d536267c8229f, 57, .{ .changes = 40 });
    try fuzzRoundWith(0x1cd6a6fe8171ebfd, 57, .{ .changes = 40 });
}

test "fuzz (version 57): formulas in everything, and everything in them: every box is where the whole layout has it (GitHub #2435)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2435);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 57, .{ .paints = n % 4 == 0, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "a fuzz round that once differed (version 58): a formula in a cell was as high as if the table in it had its baseline at its top, which is what one is measured with (GitHub #2435)" {
    try fuzzRoundWith(0x441fc688f80c7d84, 58, .{ .changes = 40 });
}

test "a fuzz round that once differed (version 58): an operator alone in a part of a formula that is positioned kept what it was in the formula's row, and had nothing in a whole layout (GitHub #2655)" {
    try fuzzRoundWith(0x1795b1a5304ea6bf, 58, .{ .changes = 40 });
}

test "fuzz (version 58): formulas and their tables in everything, and everything in them (GitHub #2435)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x52435);
    for (0..40) |n| try fuzzRoundWith(prng.random().int(u64), 58, .{ .paints = n % 4 == 0, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 59): marks of Chinese and Japanese that lose their empty halves, by what is beside them and by where a line begins and ends: every box is where the whole layout has it (GitHub #2657)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2657);
    for (0..100) |n| try fuzzRoundWith(prng.random().int(u64), 59, .{ .paints = n % 4 == 0, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 55): rows of columns, one below the other, in one another and with boxes across them: every box has its pieces where the whole layout has them (GitHub #1602)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1602);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 55, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz (version 51): boxes whose first or last line ends with its letters, in one another, in columns, beside floats and across: every box is where the whole layout has it (GitHub #1495)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1495);
    for (0..60) |n| try fuzzRoundWith(prng.random().int(u64), 51, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

test "fuzz rounds that once differed (versions 34 and 51): the unseen box of a details element that has none itself had the lines of an older style of that (GitHub #1431)" {
    try fuzzRoundWith(0xcac7cd7147694787, 34, .{ .marks = false, .changes = 3 });
    try fuzzRoundWith(0xf70659a6a81e7c0, 51, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 34): how high the contents of a cell are whose lines run in another way than its table's, with a float among them, hung on what it was laid out for last (GitHub #2341)" {
    try fuzzRoundWith(0x6b60540ef1082692, 34, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 37): how high a vertical box is that has a height and one of `fit-content` at the least was not asked again in the row that it was given (GitHub #1431)" {
    try fuzzRoundWith(0xf5f73c4490818028, 37, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once stopped (version 53): what the lines of a vertical box with a ratio need was asked with no word of who asks, and all around it was laid out once more (GitHub #1431)" {
    try fuzzRoundWith(0x5d6cb7794f3238c5, 53, .{ .marks = false, .changes = 3 });
}

test "a fuzz round that once stopped (version 37): what the lines of a vertical item need was asked in a positioned box in another one, and that one was to be laid out for it still when all had been (GitHub #2445)" {
    try fuzzRoundWith(0xef097cb3b4411d68, 37, .{ .marks = true, .changes = 40 });
}

test "what is measured in a positioned box has nothing around that laid out again (GitHub #2445)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = test_tree.block();
    style.position = .absolute;
    const outer = try f.tree.element(body, "div", style);
    const inner = try f.tree.element(outer, "div", style);
    const measured = try f.tree.element(inner, "div", test_tree.block());
    _ = try f.tree.text(measured, "XX");
    try f.start();
    _ = try f.rect(measured);
    const doc = f.doc();
    var ctx: @import("block.zig").Context = .{ .tree = &doc.tree, .reader = .{ .source = &f.layout.source.?, .scratch = doc.scratch.allocator() }, .allocator = testing.allocator, .scratch = &doc.contexts, .viewport = doc.frame.viewport, .quirks = doc.frame.quirks };
    try @import("flex.zig").layOutAfter(&ctx, doc.tree.of(.{ .id = measured }).?);
    for ([_]struct { u64, bool }{ .{ measured, true }, .{ inner, true }, .{ outer, false }, .{ body, false } }) |one| {
        try testing.expectEqual(one[1], doc.tree.get(doc.tree.of(.{ .id = one[0] }).?).flags.needs_layout);
    }
}

test "a fuzz round that once differed (version 34): the rows of a vertical table that says its width went by how wide it became, and not by what it says (GitHub #1431)" {
    try fuzzRoundWith(0xc87029077806293d, 34, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 21): a text that went into an option of a select in no document was told in the later versions alone" {
    try fuzzRoundWith(0xae87b170ffd30198, 21, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 37): a grid item that is a rounding error wide counted for how far the box around it is scrolled (GitHub #2312)" {
    for ([_]bool{ false, true }) |marks| try fuzzRoundWith(0xbee470d95f124a00, 37, .{ .subgrids = true, .marks = marks, .changes = 40 });
}

test "a fuzz round that once differed (version 53): how wide a vertical table is was kept with no word of the room that it was asked in, and was read in another (GitHub #1431)" {
    try fuzzRoundWith(0xc6306e9253113d21, 53, .{});
}

test "a fuzz round that once differed (version 52): how long the lines of a vertical item want to be was asked in the width that it was laid out in last, and not in that which it was measured in (GitHub #1431)" {
    try fuzzRoundWith(0xc4f6800c79bb3da6, 52, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 34): what a vertical box had said in a room that nobody knew was forgotten once it was asked in one that is known, and a box around it that scrolls now was not heard (GitHub #1431)" {
    try fuzzRoundWith(0xf2cc909ecb974f51, 34, .{});
}

test "a fuzz round that once differed (version 47): the vertical item of a column whose lines want to be longer than before was as high as it was, and the column did not hear of it (GitHub #1431)" {
    try fuzzRoundWith(0xd8fcb20ae2251d68, 47, .{ .marks = true, .changes = 3 });
}

test "a fuzz round that once differed (version 31): a size container beside a float went round to the limit of a pass, and was another one than in the whole layout (GitHub #2074)" {
    try fuzzRoundWith(0xda89ff64000f9c0b, 31, .{ .marks = true });
}

test "fuzz (version 34): fieldsets and legends in one another and in anything else: every box is where the whole layout has it (GitHub #1432)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1432);
    for (0..90) |n| try fuzzRoundWith(prng.random().int(u64), 34, .{ .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else if (n % 3 == 1) 3 else 1 });
}

// ----------------------------------------------------------------------------
// Lines that do not run as those around them (turn.zig)
// ----------------------------------------------------------------------------

/// `natural`, with 300 by 150 px where it says none.
fn withASize(natural: *platform.NaturalSize) void {
    if (natural.ratio > 0) return;
    if (!natural.has_width) natural.width = 300;
    if (!natural.has_height) natural.height = 150;
    natural.has_width = true;
    natural.has_height = true;
}

/// The page of a tree as it is with all of it turned: each box's sides and sizes are the others, and its lines run so that they lie in the page as they did.
fn turnPage(tree: *TestTree, by: Turn) void {
    tree.viewport = by.size(tree.viewport);
    for (tree.nodes.items) |*node| {
        if (node.freed) continue;
        turn_mod.turnStyle(&node.style, by.back());
        node.style.space = 0;
        // Letters stand on `vertical-lr` with their tops to where the lines go on to, and to where they come from on every other: what is over a line is
        // under it on the other page.
        if (by.crosses != by.from_right and !by.from_below) turnOver(&node.style.vertical_align);
        const natural = &node.natural;
        if (by.crosses) {
            std.mem.swap(f64, &natural.width, &natural.height);
            std.mem.swap(bool, &natural.has_width, &natural.has_height);
            if (natural.ratio > 0) natural.ratio = 1 / natural.ratio;
            // (Its own: each of the two pages has made them for itself.)
            for (@constCast(@import("style.zig").picturesOf(&node.style))) |*picture| {
                std.mem.swap(f64, &picture.size.width, &picture.size.height);
                std.mem.swap(bool, &picture.size.has_width, &picture.size.has_height);
                if (picture.size.ratio > 0) picture.size.ratio = 1 / picture.size.ratio;
            }
        }
    }
}

test "an item whose lines go down is asked again how wide it is in the room that its container had (GitHub #1431)" {
    // A button of 6 px whose item, a size container with lines of `sideways-lr`, has other contents and another style in one read: it was 10 px narrower than in the whole layout.
    try fuzzRoundWith(0xaeb52ed89e1a109, 29, .{ .marks = false, .changes = 3 });
}

test "the root element's lines begin where the ones of its body do, whichever that is, and whenever one says something else (GitHub #1431)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    f.tree.at(body).style.width = LayoutLength.fixed(100);
    f.tree.at(body).style.height = LayoutLength.fixed(20);
    try f.start();
    try testing.expectEqual(0, (try f.rect(body)).x);
    for (0..2) |_| {
        f.tree.at(body).style.direction = .rtl;
        f.restyled(body);
        try f.expectWhole();
        try testing.expectEqual(700, (try f.rect(body)).x);
        // It says of itself what it is told already.
        f.tree.at(html).style.direction = .rtl;
        f.restyled(html);
        try f.expectWhole();
        // Another body before it, whose lines begin on the other side, and none again.
        const other = try f.tree.element(html, "body", f.tree.at(body).style);
        f.tree.at(other).style.direction = .ltr;
        f.tree.remove(other);
        try f.tree.insertBefore(html, other, body);
        f.inserted(html, other);
        try f.expectWhole();
        try testing.expectEqual(0, (try f.rect(body)).x);
        f.tree.at(other).style.display.box = .none;
        f.restyled(other);
        try f.expectWhole();
        try testing.expectEqual(700, (try f.rect(body)).x);
        f.tree.at(html).style.direction = .ltr;
        f.restyled(html);
        try f.expectWhole();
        try testing.expectEqual(700, (try f.rect(body)).x);
        f.tree.remove(other);
        f.removed(html, other);
        f.tree.at(body).style.direction = .ltr;
        f.restyled(body);
        try f.expectWhole();
        try testing.expectEqual(0, (try f.rect(body)).x);
    }
}

test "random pages that lines of another way had wrong once (GitHub #1431)" {
    // A size container in a column whose lines go across those around it is as high as if it were empty, and not as what is in it wants to be.
    try fuzzRoundWith(0x555d342f14f04851, 26, .{ .marks = false, .changes = 3 });
    try fuzzRoundWith(0xef1d6ee698749959, 26, .{ .marks = true, .changes = 40 });
    // A button whose display is that of a cell stands on its line as `vertical-align` says.
    try expectTurned(0xaf49ba9e0e122e06, 33, .{ .horizontal_tb, .vertical_lr }, .of(.vertical_lr));
    // Where the edge of a control in `vertical-lr` is that a baseline is made of, whether any box of the page has turned contents or not.
    try fuzzRoundWith(0x7225ea1c69b18368, 30, .{ .marks = false, .changes = 40 });
    // A list box in a cell whose height a length says: along its rows it scrolls, and only where these go down does it take no room there.
    try expectTurned(0x99afbf667cbab930, 45, .{ .horizontal_tb, .sideways_rl }, .of(.sideways_lr));
    // A size container whose lines go down is as wide as they are where they have no room, whatever its container's is while it is measured.
    try fuzzRoundWith(0xae676c3cc0bc3c0, 44, .{ .marks = true, .changes = 40 });
    // #2293: a `<col>` that is a grid with lines of `vertical-lr`: an item without a line in it, with others across it, stands by an edge of the grid's lines.
    try expectTurned(0xe7d2941880117266, 33, .{ .horizontal_tb, .vertical_lr }, .of(.vertical_lr));
}

/// What stands at the one side of a line stands so at the other. (The middle, `sub` and `super` are not as far from the line's own middle on both.)
fn turnOver(at: *platform.LayoutVerticalAlign) void {
    at.kind = switch (at.kind) {
        .top => .bottom,
        .bottom => .top,
        .text_top => .text_bottom,
        .text_bottom => .text_top,
        .baseline, .length, .middle, .sub, .super => .baseline,
    };
}

/// A picture that says no size, or whose place asks for that in percent (`replaced.contentSize`), says the one that it has then.
fn sayUsualSize(natural: *platform.NaturalSize, is_in_percent: bool) void {
    if (natural.ratio > 0 and !is_in_percent) return;
    if (!natural.has_width) natural.width = 300;
    if (!natural.has_height) natural.height = 150;
    natural.has_width = true;
    natural.has_height = true;
}

/// A random page of `version`, some of whose elements have lines of the second of `modes` and all others of the first. (`fuzz` has its grids.)
fn chooseTurned(f: *Fixture, fuzz: *Fuzz, seed: u64, version: u8, modes: [2]LayoutStyle.WritingMode) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const rand = prng.random();
    f.tree.draws = false;
    _, const body = try test_tree.page(&f.tree);
    fuzz.* = .{ .f = f, .rand = rand, .body = body, .version = version };
    try fuzz.build(8 + rand.uintLessThan(usize, 25));
    // Matrices and the sizes of containers are the page's own, whichever way it lies.
    for (f.tree.nodes.items) |*node| {
        node.of_container = null;
        node.style.size_container = false;
        node.style.transformed = false;
        node.style.clip_path = false;
        node.corners = null;
        node.style.writing_mode = modes[0];
        // So are the 300 by 150 px of a picture that says no size.
        withASize(&node.natural);
        for (@constCast(@import("style.zig").picturesOf(&node.style))) |*picture| withASize(&picture.size);
        // The left and the right side of a column of items are those of the page, whichever way that lies.
        switch (node.style.justify_content.position) {
            .left, .right => node.style.justify_content.position = .start,
            else => {},
        }
        // A line of `vertical-lr` is that of any other mode in a mirror where all on it goes by its middle.
        if (modes[0] == .vertical_lr or modes[1] == .vertical_lr) {
            node.style.letters = .mixed;
            switch (node.style.vertical_align.kind) {
                .top, .bottom, .text_top, .text_bottom, .baseline => {},
                .length, .middle, .sub, .super => node.style.vertical_align = .{},
            }
            // An item with nothing on a line has the edge for its baseline that is under the lines, which is at the left on both pages.
            withoutBaseline(&node.style.align_items);
            withoutBaseline(&node.style.align_self);
            // (In a cell it says how far down in that all is, and is as it was.)
            if (node.style.display.box == .internal) node.style.vertical_align = .{};
        }
        // (A drawing knows nothing of lines.)
        if (node.namespace == .svg) node.style.display = .{ .box = .none };
        // A picture that says no size is 300 by 150 px whichever way the page lies.
        sayUsualSize(&node.natural, node.style.width.has_percent or node.style.height.has_percent);
        for (@constCast(@import("style.zig").picturesOf(&node.style))) |*picture| sayUsualSize(&picture.size, false);
    }
    try chooseModes(&f.tree, rand, TestTree.document.id, modes[0], modes);
    chooseEdges(&f.tree, TestTree.document.id, .{});
}

/// An item whose lines do not lie along those of the others that it shares a baseline with has that made of one of its edges, and which one that is the page says and not its lines (block.zig
/// `standOf`, flex.zig `baselineOf`): it asks for something else here.
fn chooseEdges(tree: *TestTree, id: u64, around: LayoutStyle) void {
    for (tree.at(id).children.items) |child| {
        const style = &tree.at(child).style;
        for ([_]*platform.LayoutAlign{ &style.justify_items, &style.align_items }, [_]bool{ true, style.display.inner == .flex and isColumn(style) }) |own, is_across| if (is_across) withoutBaseline(own);
        if (Turn.of(style.writing_mode).crosses == Turn.of(around.writing_mode).crosses) {
            withoutBaseline(&style.justify_self);
            if (around.display.inner == .flex and isColumn(&around)) withoutBaseline(&style.align_self);
        }
        chooseEdges(tree, child, if (style.display.box == .contents) around else style.*);
    }
}

fn isColumn(style: *const LayoutStyle) bool {
    return style.flex_direction == .column or style.flex_direction == .column_reverse;
}

fn withoutBaseline(own: *platform.LayoutAlign) void {
    if (own.position == .baseline or own.position == .last_baseline) own.position = .start;
}

/// What is in `id` has the lines of that, or some others.
fn chooseModes(tree: *TestTree, rand: std.Random, id: u64, around: LayoutStyle.WritingMode, modes: [2]LayoutStyle.WritingMode) !void {
    for (tree.at(id).children.items) |child| {
        const node = tree.at(child);
        const is_page = node.kind == .element and (std.mem.eql(u8, node.name, "html") or std.mem.eql(u8, node.name, "body"));
        const own = if (!is_page and rand.uintLessThan(u8, 5) == 0) modes[rand.uintLessThan(usize, 2)] else around;
        node.style.writing_mode = own;
        try chooseModes(tree, rand, child, own, modes);
    }
}

/// Each box of a page is where the page has it that is the same one turned.
fn expectTurned(seed: u64, version: u8, modes: [2]LayoutStyle.WritingMode, by: Turn) !void {
    var straight = try Fixture.init();
    defer straight.deinit();
    var other = try Fixture.init();
    defer other.deinit();
    var made: [2]Fuzz = undefined;
    for (&made, [_]*Fixture{ &straight, &other }) |*fuzz, f| fuzz.* = .{ .f = f, .rand = undefined, .body = 0 };
    defer for (&made) |*fuzz| fuzz.deinit();
    for (&made, [_]*Fixture{ &straight, &other }) |*fuzz, f| try chooseTurned(f, fuzz, seed, version, modes);
    turnPage(&other.tree, by);
    try straight.start();
    try other.start();
    const window = straight.tree.viewport;
    for (straight.tree.nodes.items, 1..) |*node, id| {
        if (node.freed or node.kind == .document) continue;
        const rects = try straight.layout.clientRects(TestTree.document, .{ .id = id }, testing.allocator);
        defer testing.allocator.free(rects);
        const turned = try other.layout.clientRects(TestTree.document, .{ .id = id }, testing.allocator);
        defer testing.allocator.free(turned);
        const differs = rects.len != turned.len or for (rects, turned) |*one, *is| {
            const want = by.rectIn(one.*, window);
            if (@abs(want.x - is.x) > 1e-6 or @abs(want.y - is.y) > 1e-6 or @abs(want.width - is.width) > 1e-6 or @abs(want.height - is.height) > 1e-6) break true;
        } else false;
        const own = straight.layout.layoutBox(TestTree.document, .{ .id = id });
        const its = other.layout.layoutBox(TestTree.document, .{ .id = id });
        const scrolls_else = if (own) |a| (if (its) |b| other_scroll: {
            const size = by.size(.{ .width = a.scroll_width, .height = a.scroll_height });
            // (The root's is the window.)
            const is_window = a.client.width == window.width and a.client.height == window.height;
            const client = if (a.flags.inline_box) a.client else if (is_window) by.rectIn(a.client, window) else by.rectIn(a.client, .{ .width = a.offset.width, .height = a.offset.height });
            break :other_scroll @abs(size.width - b.scroll_width) > 1e-6 or @abs(size.height - b.scroll_height) > 1e-6 or
                @abs(client.x - b.client.x) > 1e-6 or @abs(client.y - b.client.y) > 1e-6 or @abs(client.width - b.client.width) > 1e-6 or @abs(client.height - b.client.height) > 1e-6;
        } else true) else its != null;
        if (!differs and !scrolls_else) continue;
        straight.dump(TestTree.document.id, 0);
        std.debug.print("INCREMENTAL BOXES\n", .{});
        dumpBoxes(&straight.doc().tree, straight.doc().tree.root, 0);
        std.debug.print("WHOLE BOXES\n", .{});
        dumpBoxes(&other.doc().tree, other.doc().tree.root, 0);
        std.debug.print("node {d} is at {any} on the page, and at {any} on the turned one; its box {any} and {any}\n", .{ id, rects, turned, own, its });
        std.debug.print("fuzz round seed 0x{x}, version {d}, turned {t} {t} {d}\n", .{ seed, version, modes[0], modes[1], @as(u8, @bitCast(by)) });
        return error.TestUnexpectedResult;
    }
}

const turned_versions = [_]u8{ 14, 21, 26, 27, 28, 30, 31, 32, 33, 34, 37, 44, 45, 46, 47 };

test "a page that is turned is laid out as the page is: horizontal lines and those of `sideways-rl` as those of `sideways-lr` and horizontal ones (GitHub #1431)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1431);
    for (turned_versions) |version| for (0..6) |_| try expectTurned(prng.random().int(u64), version, .{ .horizontal_tb, .sideways_rl }, .of(.sideways_lr));
    for (turned_versions) |version| for (0..6) |_| try expectTurned(prng.random().int(u64), version, .{ .horizontal_tb, .sideways_lr }, .of(.sideways_rl));
}

test "a page that is seen in a mirror is laid out as the page is: vertical lines from the left as those from the right, and those as these (GitHub #1431)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x51431);
    for (turned_versions) |version| for (0..6) |_| try expectTurned(prng.random().int(u64), version, .{ .vertical_lr, .vertical_rl }, .{ .from_right = true });
    for (turned_versions) |version| for (0..6) |_| try expectTurned(prng.random().int(u64), version, .{ .horizontal_tb, .vertical_lr }, .of(.vertical_lr));
}

test "fuzz rounds that once differed (versions 32, 45 and 53): what its contents hold in an area is laid out in the height of that whatever was in it before, and a box that is turned in one that is turned as before (GitHub #1601)" {
    try fuzzRoundWith(0xfab026248fd82883, 32, .{ .subgrids = true, .marks = true, .changes = 3 });
    try fuzzRoundWith(0x90165a72acc80e18, 45, .{ .marks = true, .changes = 40 });
    try fuzzRoundWith(0x90165a72acc80e18, 45, .{ .marks = false, .changes = 40 });
    try fuzzRoundWith(0x55a08b74c5904a2b, 53, .{ .marks = false, .changes = 40 });
    try fuzzRoundWith(0x55a08b74c5904a2b, 53, .{ .marks = true, .changes = 40 });
}

test "fuzz: transformed boxes whose place is one in what contains them, in columns too: they reach as far as in the whole layout (GitHub #2332)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2332);
    for ([_]u8{ 23, 25, 27, 28, 30, 32, 34, 37, 44, 45, 46, 47, 50, 51, 52, 53, 54, 55 }) |version| {
        for (0..8) |_| try fuzzRoundWith(prng.random().int(u64), version, .{ .paths = true });
    }
}

test "fuzz: numbers as large and as small as a page can make them: every incremental layout ends, and is the whole document's (GitHub #2316)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2316);
    var made: usize = 0;
    for ([_]u8{ 2, 5, 10, 14, 15, 16, 21, 25, 28, 30, 32, 34, 37, 44, 45, 46, 47, 50, 51, 52, 53, 54, 55 }) |version| {
        for (0..4) |n| try fuzzRoundWith(prng.random().int(u64), version, .{ .extremes = &made, .paints = n % 2 == 1 });
    }
    // (Some dozens in each round.)
    errdefer std.debug.print("{d} numbers\n", .{made});
    try testing.expect(made > 2_000);
}

test "a fuzz round that once differed (version 52): a box across a container goes on behind the last column that there may be, with a piece without an end (GitHub #2339)" {
    var made: usize = 0;
    try fuzzRoundWith(0xe1345ff15bc4bc6a, 52, .{ .extremes = &made });
}

test "a fuzz round that once differed (version 32): a drawing whose ratio is the least number there is was infinitely high, and all below it nowhere (GitHub #2340)" {
    var made: usize = 0;
    try fuzzRoundWith(0x4f5867d92c545bdf, 32, .{ .extremes = &made });
}

test "nothing is less high than nothing by its ratio, nor less wide, where a sum left a hair under 0 (CSS Sizing 4 5.1.1; GitHub #2430)" {
    for ([_]bool{ true, false }) |with_auto| {
        const style: LayoutStyle = .{ .aspect_ratio = std.math.floatTrueMin(f64), .aspect_ratio_auto = with_auto };
        try testing.expectEqual(0, @import("block.zig").ratioHeight(&style, -1e-30, 0, 0).?);
        const wide: LayoutStyle = .{ .aspect_ratio = std.math.floatMax(f64), .aspect_ratio_auto = with_auto };
        try testing.expectEqual(0, @import("block.zig").ratioWidth(&wide, -1e-30, 0, 0));
    }
}

test "a point on a page with boxes so far down that two numbers of that size are a pixel apart: the map of the boxes adds the same places up in another order (GitHub #2463)" {
    var page = try @import("test_page.zig").Page.init(
        \\<div style="position:relative;top:7.3px"><div style="position:relative;top:4503599627370496px"><div t=a style="position:relative;top:-4503599627370496px;width:20px;height:20px"></div></div></div>
    , "");
    defer page.deinit();
    const a = try page.bounds(page.node("a"));
    const hits = try page.layout.hitTest(TestTree.document, .{ .x = a.x + 5, .y = a.y + 5 }, .all, testing.allocator);
    defer testing.allocator.free(hits);
    try testing.expect(hits.len > 0);
}

test "a fuzz round that once differed (version 53): how far down the last line of a vertical item of a grid is was taken from when it was asked how wide its contents make it, though it says its width (GitHub #2368)" {
    for ([_]bool{ true, false }) |marks| try fuzzRoundWith(0x4eac0f31348e220a, 53, .{ .marks = marks, .changes = 1 });
}

test "a fuzz round that once differed (version 32): a subgrid with other lines than the grid that it is in was laid out by itself after a change in it (GitHub #2369)" {
    for ([_]bool{ true, false }) |marks| try fuzzRoundWith(0xa12b74ead5709c91, 32, .{ .subgrids = true, .marks = marks, .changes = 1 });
}

test "a stretched item that its contents hold is laid out as high as its line or its area is once something with a percentage of its height came into it, or came to have one (GitHub #2345, #2349)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]platform.LayoutDisplay.Inner{ .flex, .grid }) |inner| for ([_]bool{ true, false }) |comes| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var row = sized(test_tree.block(), 200, 100);
        row.display.inner = inner;
        if (inner == .grid) try testing.expect(try test_grid.declare(arena.allocator(), &row, "grid-template-rows", "100px"));
        const around = try f.tree.element(body, "div", row);
        var held = test_tree.block();
        held.max_height = .{ .kind = .min_content };
        const item = try f.tree.element(around, "div", held);
        _ = try f.tree.element(item, "div", sized(test_tree.block(), 30, 20));
        const there = if (comes) null else try f.tree.element(item, "div", sized(test_tree.block(), 10, null));
        try f.start();
        try testing.expectEqual(@as(f64, 20), (try f.rect(item)).height);
        var half = sized(test_tree.block(), 10, null);
        half.height = LayoutLength.percentage(50);
        const part = there orelse try f.tree.element(item, "div", half);
        if (comes) f.inserted(item, part) else {
            f.tree.at(part).style = half;
            f.restyled(part);
        }
        try f.expectWhole();
        // It is half of the 100 px that the item is stretched to, and the two hold that one: in Chrome 159. (So it is with the part in there from the first in each: Firefox 162 has 50 and an item of 100; Safari 27.3 50
        // and 100 in the grid, 10 and 20 in the flex container.)
        try testing.expectEqual(@as(f64, 50), (try f.rect(part)).height);
        try testing.expectEqual(@as(f64, 70), (try f.rect(item)).height);
    };
}

test "fuzz rounds that once differed (versions 28, 32 and 37): something with a percentage of its height came into an item that its contents hold (GitHub #2345, #2349)" {
    for ([_]bool{ true, false }) |marks| {
        try fuzzRoundWith(0xbed64a80a476f201, 28, .{ .marks = marks, .changes = 3 });
        try fuzzRoundWith(0x68007a636121651, 32, .{ .marks = marks, .changes = 40 });
        try fuzzRoundWith(0xa60194d1a428338b, 37, .{ .marks = marks, .changes = 40 });
    }
}

test "a fuzz round that once differed (version 32): `max-height: stretch` was the room of the container for an item in which something had had a percentage of its height, and else its line" {
    for ([_]bool{ true, false }) |marks| try fuzzRoundWith(0xbc8ae49760f4677e, 32, .{ .marks = marks, .changes = 3 });
}

test "fuzz: boxes that are placed by anchors, whose names and places change: every one is where the whole layout has it, and in the way that it has it (GitHub #1749, #643)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1749);
    var asked: usize = 0;
    for ([_]u8{ 17, 23, 28, 32, 45, 46, 47, 52, 53 }) |version| {
        for (0..6) |n| try fuzzRoundWith(prng.random().int(u64), version, .{ .anchors = &asked, .marks = n % 2 == 0, .changes = if (n % 3 == 0) 40 else 3, .paints = n == 1 });
    }
    try testing.expect(asked > 100);
}

test "a table whose lines cross those of its container, with a ratio and a width in percent, says how wide its contents are and not how wide its rows are, whoever asks first (GitHub #2473)" {
    // (max(20%, 50px), of the 800 px of the page.)
    const steps = [_]platform.LayoutStep{ .{ .percent = 20 }, .{ .px = 50 }, .{ .kind = .max } };
    for ([_]f64{ 100, 50, 10 }) |high| {
        errdefer std.debug.print("{d}%\n", .{high});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var s = flexbox(.column);
        s.writing_mode = .sideways_rl;
        s.max_height = LayoutLength.fixed(26);
        s.flex_wrap = .wrap;
        const around = try f.tree.element(body, "button", s);
        var of_table = test_tree.block();
        of_table.display.inner = .table;
        of_table.aspect_ratio = 2;
        of_table.steps = &steps;
        of_table.width = .{ .kind = .length, .has_percent = true, .first_step = 0, .step_count = 3 };
        of_table.height = LayoutLength.percentage(high);
        const table = try f.tree.element(around, "div", of_table);
        const select = try f.tree.element(table, "select", test_tree.inlineBox());
        const beside = try f.tree.element(around, "div", test_tree.block());
        _ = try f.tree.text(beside, "X");
        try f.start();
        // (As high as the line, which is 26 px and not the 80 px of the ratio: Chrome 159 and Firefox 162. Safari 27.3 has 21 px for it, and for the container.)
        const first = try f.rect(beside);
        f.mutated(select, .attribute);
        try f.expectWhole();
        try testing.expectEqual(first, try f.rect(beside));
        try testing.expectEqual(@as(f64, 26), first.height);
    }
}

test "a fuzz round that once differed (version 29): a table in a container whose lines go down was as high as its room or as its ratio has it, by who asked first (GitHub #2473)" {
    try fuzzRoundWith(0xeffc3ae1a3bfa514, 29, .{ .marks = false, .changes = 3 });
}

test "how wide a table is that says it to what is around it counts the percentages of its columns, or does not any more, where a cell or a container of items comes around both, or goes (GitHub #2508)" {
    for ([_]bool{ false, true }) |is_row| for ([_]bool{ false, true }) |begins_so| for ([_]bool{ false, true }) |in_float| {
        errdefer std.debug.print("a {s}, {s}, {s}\n", .{ if (is_row) "flex container" else "cell", if (begins_so) "at first" else "later", if (in_float) "a float" else "lines that go down" });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const plain = test_tree.block();
        var other = plain;
        if (is_row) other = flexbox(.row) else other.display = .{ .box = .internal, .internal = .table_cell };
        const around = try f.tree.element(body, "div", if (begins_so) other else test_tree.contents());
        // (It says so to a box whose lines go down, and to a float.)
        var outer = sized(plain, if (in_float) 300 else null, null);
        if (!in_float) outer.writing_mode = .sideways_rl;
        var inner = plain;
        if (in_float) inner.float = .left;
        const holder = try f.tree.element(try f.tree.element(around, "div", outer), "div", inner);
        var of_cell = plain;
        of_cell.display = .{ .box = .internal, .internal = .table_cell };
        of_cell.width = LayoutLength.percentage(20);
        _ = try f.tree.text(try f.tree.element(holder, "div", of_cell), "XXX");
        try f.start();
        try testing.expectEqual(@as(f64, if (begins_so) 30 else 150), (try f.rect(holder)).width);
        f.tree.at(around).style = if (begins_so) test_tree.contents() else other;
        f.restyled(around);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, if (begins_so) 150 else 30), (try f.rect(holder)).width);
    };
}

test "a fuzz round that once differed (version 53): a cell came around a table whose columns have percentages, and what was around that kept its width (GitHub #2508)" {
    var count: usize = 0;
    try fuzzRoundWith(0x9b0ab12b0097edae, 53, .{ .marks = true, .changes = 3, .extremes = &count });
}

test "a fuzz round that once differed (version 31): a cell came around a table in lines that go down, of which a column has a width in percent (GitHub #2509)" {
    try fuzzRoundWith(0xf0cad4846d89d1ce, 31, .{ .marks = true, .changes = 40 });
}

test "a padding in percent of a table whose lines run in another way than those around it stays of what the table is in, where something in it is another one (GitHub #2517)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    f.tree.at(body).style.writing_mode = .sideways_rl;
    var of_table = test_tree.block();
    of_table.display.inner = .table;
    var outer = of_table;
    outer.padding[3] = LayoutLength.percentage(10);
    const table = try f.tree.element(body, "div", outer);
    // A table that is out of the flow, whose lines begin to turn, and a word more in another one: so the outer one is laid out by itself and is as large as it was.
    var out = test_tree.block();
    out.position = .absolute;
    const turned_one = try f.tree.element(try f.tree.element(try f.tree.element(table, "div", out), "div", of_table), "span", test_tree.inlineBox());
    const block = try f.tree.element(try f.tree.element(table, "div", of_table), "div", test_tree.block());
    try f.start();
    // A tenth of how long the lines around it are: Chrome 159, Firefox 162 and Safari 27.3.
    const at = (try f.rect(block)).x;
    try testing.expect(at >= 60);
    f.inserted(block, try f.tree.element(block, "wbr", test_tree.inlineBox()));
    f.tree.at(turned_one).style.writing_mode = .vertical_rl;
    f.restyled(turned_one);
    try f.expectWhole();
    try testing.expectEqual(at, (try f.rect(block)).x);
}

test "a fuzz round that once differed (version 53): a padding in percent of a table in lines that turn was of the table itself (GitHub #2517)" {
    try fuzzRoundWith(0xbb039f1385bceeb9, 53, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 53): a part of a table in lines that turn was as wide as before a cell came around it (GitHub #2432)" {
    try fuzzRoundWith(0x4deebec4b8df2a88, 53, .{ .marks = true, .changes = 40 });
}

test "a caption with a height in percent counts as high for its table in a column as it was when that was measured (GitHub #2519)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const around = try f.tree.element(body, "div", sized(flexbox(.column), 0, 60));
    var of_table = test_tree.block();
    of_table.display.inner = .table;
    of_table.min_height = LayoutLength.fixed(40);
    const table = try f.tree.element(around, "div", of_table);
    var of_caption = test_tree.block();
    of_caption.display = .{ .box = .internal, .internal = .table_caption };
    of_caption.height = LayoutLength.percentage(50);
    of_caption.aspect_ratio = 2;
    _ = try f.tree.element(table, "div", of_caption);
    const beside = try f.tree.element(around, "div", sized(test_tree.block(), null, 5));
    try f.start();
    const before = try f.rect(table);
    f.tree.at(beside).style.height = LayoutLength.fixed(7);
    f.restyled(beside);
    try f.expectWhole();
    try testing.expectEqual(before, try f.rect(table));
}

test "what goes into another box is made anew there where the first size container of the document comes with it (GitHub #2521)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const holder = try f.tree.element(body, "b", test_tree.inlineBox());
    var atomic = test_tree.inlineBox();
    atomic.display.inner = .flow_root;
    const outer = try f.tree.element(body, "i", test_tree.inlineBox());
    const words = try f.tree.pseudo(outer, .before, "X", test_tree.inlineBox());
    const first = try f.tree.element(outer, "u", atomic);
    const second = try f.tree.element(body, "i", test_tree.inlineBox());
    const after = try f.tree.pseudo(second, .after, "XX", test_tree.inlineBox());
    try f.start();
    // Both go into the first one, which is out of the flow now; one is a size container from now on, and what stands behind the other one has larger letters.
    for ([_]u64{ outer, second }) |one| {
        f.tree.remove(one);
        f.removed(body, one);
        try f.tree.insertBefore(holder, one, 0);
        f.inserted(holder, one);
        f.restyled(one);
    }
    f.tree.at(holder).style.position = .absolute;
    f.restyled(holder);
    f.tree.at(first).style.size_container = true;
    f.restyled(first);
    // (Another word before it, so that what is in the first one is made again while it is looked at, and the container with it.)
    f.tree.at(words).text = "XXX";
    f.restyled(words);
    f.tree.at(after).style.font_size = 20;
    f.restyled(after);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 70), (try f.rect(holder)).width);
}

test "a fuzz round that once differed (version 34): a caption was as high as it was last (GitHub #2519)" {
    try fuzzRoundWith(0x2d3cd490378f5d26, 34, .{ .marks = true, .changes = 40 });
}

test "a fuzz round that once differed (version 23): what went into another box while the first size container came had its old letters (GitHub #2521)" {
    try fuzzRoundWith(0x70ff8d4720340561, 23, .{ .changes = 40 });
}

test "a fuzz round that once differed (version 32): a subgrid left its grid and kept the tracks of that (GitHub #2518)" {
    try fuzzRoundWith(0xd2ca1622963c48d2, 32, .{ .subgrids = true, .marks = false, .changes = 1 });
}

test "a fuzz round that once differed (version 32): a subgrid said how wide it is as it had before, and the grid around had what it told it of another height (GitHub #2551)" {
    try fuzzRoundWith(0xbb4c775579af17f6, 32, .{ .subgrids = true, .marks = true, .changes = 1 });
}

test "a layout that runs out of memory at any of its allocations gives back each style that it took, and is none where its columns were not filled (GitHub #2522)" {
    var at: usize = 0;
    while (true) : (at += 1) {
        errdefer std.debug.print("allocation {d} of the pass\n", .{at});
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var f = try Fixture.init();
        defer f.deinit();
        f.layout.allocator = failing.allocator();
        _, const body = try test_tree.page(&f.tree);
        const line = try f.tree.element(body, "p", test_tree.block());
        _ = try f.tree.text(line, "XX");
        var of_columns = sized(test_tree.block(), 200, null);
        of_columns.column_count = 2;
        const inside = try f.tree.element(try f.tree.element(body, "div", of_columns), "p", test_tree.block());
        const words = try f.tree.text(inside, "XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX");
        try f.start();
        // A frame on a line, one whose lines go down, and a word less in the columns.
        f.inserted(line, try f.tree.element(line, "iframe", sized(test_tree.inlineBlock(), 30, 20)));
        var down = sized(test_tree.inlineBlock(), 30, 20);
        down.writing_mode = .vertical_rl;
        f.inserted(line, try f.tree.element(line, "span", down));
        f.tree.at(words).text = "XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX XX";
        f.mutated(words, .text);
        // (What the pass works in comes from the allocator, and not from what the first one left it.)
        f.doc().contexts.trim(0);
        _ = f.doc().scratch.reset(.free_all);
        failing.fail_index = failing.alloc_index + at;
        _ = f.layout.ensure(TestTree.document) orelse return error.NoLayout;
        failing.fail_index = std.math.maxInt(usize);
        try f.expectStylesHeld();
        try f.expectWhole();
        if (!failing.has_induced_failure) break;
    }
    try testing.expect(at > 20);
}

test "fuzz: a layout in which an allocation fails keeps nothing that the next one does not have (GitHub #2522)" {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x2522);
    var failures: usize = 0;
    for ([_]u8{ 2, 5, 10, 14, 15, 16, 21, 25, 28, 30, 32, 34, 37, 44, 45, 46, 47, 50, 51, 52, 53, 54, 55 }) |version| {
        for (0..4) |n| try fuzzRoundWith(prng.random().int(u64), version, .{ .failures = &failures, .marks = n % 2 == 1 });
    }
    errdefer std.debug.print("{d} failures\n", .{failures});
    try testing.expect(failures > 500);
}

test "painted rounds that once differed, with boxes on a path: a header that a matrix has on another sheet, and the borders of a row that is there, were missing where a few sheets are made at a time (GitHub #2706)" {
    for ([_]struct { u64, u8, bool, usize }{
        .{ 0x27a09ef25fa73703, 47, false, 40 }, .{ 0x3103743f38d34727, 53, true, 1 }, .{ 0x33e94cb595022b95, 38, true, 3 },
        .{ 0x78b04e239965ac70, 39, false, 1 },  .{ 0x1e3067173061edb, 33, true, 3 },  .{ 0x4e1074e28f9b3576, 28, false, 40 },
        .{ 0xbd9d80e7ca80ba7f, 35, false, 3 },  .{ 0x5b73160f6ef0692, 31, true, 3 },  .{ 0x73acb5247590116f, 41, true, 3 },
    }) |row| try fuzzRoundWith(row[0], row[1], .{ .paints = true, .compares = .all, .paths = true, .marks = row[2], .changes = row[3] });
}

test "a painted round that once differed (version 33): what `position: relative` has above a box with a clip path is on the sheet that it comes to, where a few sheets are made at a time (GitHub #2701)" {
    try fuzzRoundWith(0x847ca8150bab0cd3, 33, .{ .paints = true, .compares = .all, .marks = true, .changes = 3 });
}

test "painted rounds that once differed: what a ::first-line has behind its letters was painted once, and not in each part of a line that is on two sheets (GitHub #2707)" {
    for ([_]struct { u64, u8, bool, usize }{
        .{ 0x7e752f113a850a19, 54, true, 40 }, .{ 0x13e519f2d4f1a8f3, 54, false, 40 }, .{ 0x2a65637f17361820, 54, true, 3 }, .{ 0x13013f1409d6cdf, 43, true, 40 },
    }) |row| try fuzzRoundWith(row[0], row[1], .{ .paints = true, .compares = .all, .marks = row[2], .changes = row[3] });
}

test "a fuzz round that once differed (version 47): a table with a padding in percent, whose lines cross its grid's, has another width by its contents in its own layout, and that was kept as the grid's (GitHub #2628)" {
    try fuzzRoundWith(0xfc706aabe425f041, 47, .{ .paths = true });
}

test "a fuzz round that once differed (version 47): an element of a drawing kept a name to what is in it, which a layout knew only of one that had no box before (GitHub #2648)" {
    var asked: usize = 0;
    try fuzzRoundWith(0xb5846f878ab9c39c, 47, .{ .anchors = &asked, .changes = 40 });
}

test "a fuzz round that once differed (version 26): an item whose lines cross those of its column was asked how wide it is in its own layout, where its padding in percent is known, and that was kept for its container (GitHub #1483)" {
    try fuzzRoundWith(0x1e6443225d4c4abc, 26, .{ .changes = 1 });
}

test "a fuzz round that once differed (version 27): a collapsed item got higher at the width that its strut is of, and not at the one that it is laid out at, and its container did not hear of it (GitHub #1483)" {
    try fuzzRoundWith(0xf4631a96f294581, 27, .{ .changes = 1 });
}

test "an item whose lines cross those of its grid, with a ratio, and that is to stand by its baseline there, is as wide as what is in it also once its line was asked for (GitHub #2663)" {
    for ([_]bool{ false, true }) |stands| {
        errdefer std.debug.print("it stands by its baseline: {}\n", .{stands});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var grid = sized(test_tree.block(), 30, null);
        grid.display.inner = .grid;
        _ = try test_grid.declare(arena.allocator(), &grid, "grid-template-columns", "20px 1fr");
        const outer = try f.tree.element(body, "div", grid);
        var down = test_tree.block();
        down.writing_mode = .sideways_lr;
        down.aspect_ratio = 2;
        down.width = LayoutLength.percentage(96);
        if (stands) down.justify_self = .{ .position = .baseline };
        const item = try f.tree.element(outer, "div", down);
        _ = try f.tree.element(item, "div", sized(test_tree.inlineBlock(), 111, null));
        try f.start();
        try f.expectWhole();
        // It goes into the second column then, which is as wide as it needs.
        const words = try f.tree.text(outer, "XX");
        _ = f.tree.at(outer).children.pop();
        try f.tree.at(outer).children.insert(f.tree.allocator, 0, words);
        f.inserted(outer, words);
        try f.expectWhole();
        try testing.expect((try f.rect(item)).width > 100);
    }
}

test "a fuzz round that once differed (version 53): an item was asked where its line is, and that was kept for how wide it is, 0 px by its ratio and not what its contents need (GitHub #2663)" {
    var asked: usize = 0;
    try fuzzRoundWith(0xa1ad6a3bb8026cf1, 53, .{ .anchors = &asked, .marks = true });
}

test "a fuzz round that once differed (version 34): where the line of a fieldset in a grid is was asked before how wide it is, and with its ratio that said another width (GitHub #2675)" {
    try fuzzRoundWith(0x2f398e3ddac394c9, 34, .{});
}

test "an item whose lines cross those of its container, with a ratio and a largest or a least width in percent, is as large after a change beside it as on the page made anew (GitHub #2663)" {
    const Case = struct { tracks: ?[]const u8, width: f64, height: ?f64 = null, least: f64 = 0, most: f64 = 0 };
    for ([_]Case{
        // Laid out in its area it knew what the percentage is, and that width was kept for its container, in which it says nothing.
        .{ .tracks = "20px 1fr", .width = 30, .most = 20 },
        // How long its lines are at the least was asked after it was laid out as high as the column made it, where its ratio said how wide it is.
        .{ .tracks = null, .width = 60, .height = 70, .least = 70 },
    }) |case| {
        errdefer std.debug.print("{any}\n", .{case});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var around = if (case.tracks == null) flexbox(.column) else test_tree.block();
        if (case.tracks) |tracks| {
            around.display.inner = .grid;
            _ = try test_grid.declare(arena.allocator(), &around, "grid-template-columns", tracks);
        }
        around.width = LayoutLength.fixed(case.width);
        if (case.height) |height| around.height = LayoutLength.fixed(height);
        const outer = try f.tree.element(body, "div", around);
        var down = test_tree.block();
        down.writing_mode = .vertical_rl;
        down.aspect_ratio = 2;
        down.align_self = .{ .position = .center };
        if (case.least != 0) down.min_width = LayoutLength.percentage(case.least);
        if (case.most != 0) down.max_width = LayoutLength.percentage(case.most);
        const item = try f.tree.element(outer, "div", down);
        _ = try f.tree.element(item, "div", sized(test_tree.inlineBlock(), 111, 17));
        _ = try f.tree.text(item, "XX XX");
        const beside = try f.tree.element(outer, "p", sized(test_tree.block(), 20, 10));
        try f.start();
        try f.expectWhole();
        f.tree.at(beside).style.height = LayoutLength.fixed(44);
        f.restyled(beside);
        try f.expectWhole();
        const words = try f.tree.text(outer, "XX");
        _ = f.tree.at(outer).children.pop();
        try f.tree.at(outer).children.insert(f.tree.allocator, 0, words);
        f.inserted(outer, words);
        try f.expectWhole();
    }
}

test "a fuzz round that once differed (version 53): two positioned boxes of one legend in columns went there in another order than they have in the document, and the one behind was cut (GitHub #2677)" {
    var asked: usize = 0;
    try fuzzRoundWith(0x26787012ed85cf4c, 53, .{ .marks = true, .changes = 40, .anchors = &asked });
}

test "a fuzz round that once differed (version 37): the room of a legend was taken twice off a fieldset that contains its size and is only given another height (GitHub #2678)" {
    try fuzzRoundWith(0xe24bd7f30b4edc17, 37, .{ .marks = true, .changes = 40 });
}

test "a fieldset that contains its size holds what is in it below its legend, as an item that is given its height as well (GitHub #2678)" {
    for ([_]bool{ false, true }) |is_item| {
        errdefer std.debug.print("an item: {}\n", .{is_item});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const outer = try f.tree.element(body, "div", if (is_item) flexbox(.row) else test_tree.block());
        var of_size = sized(test_tree.block(), 100, null);
        of_size.display.inner = .flow_root;
        of_size.size_containment = .size;
        of_size.min_height = LayoutLength.fixed(30);
        const fieldset = try f.tree.element(outer, "fieldset", of_size);
        const legend = try f.tree.element(fieldset, "legend", test_tree.block());
        _ = try f.tree.text(legend, "X");
        _ = try f.tree.element(fieldset, "p", sized(test_tree.block(), 10, 15));
        try f.start();
        try testing.expectEqual(@as(f64, 30), (try f.rect(fieldset)).height);
        // (10 px of the legend, and 15.)
        try testing.expectEqual(@as(usize, 0), f.doc().tree.content_ends.count());
    }
}

test "a fuzz round that once differed (version 54): a grid in the text over a ruby was asked how wide it is once more after its layout, and waited for another one (GitHub #2681)" {
    try fuzzRoundWith(0x9fafdef126656805, 54, .{ .marks = true, .changes = 40 });
}

test "what is over a ruby and measures its items for its width is laid out behind that, and no box of it is to be laid out still (GitHub #2681)" {
    for ([_]enum { grid, columns }{ .grid, .columns }) |kind| {
        errdefer std.debug.print("of the {s}\n", .{@tagName(kind)});
        var f = try Fixture.init();
        defer f.deinit();
        var tracks = std.heap.ArenaAllocator.init(testing.allocator);
        defer tracks.deinit();
        _, const body = try test_tree.page(&f.tree);
        var around = test_tree.inlineBox();
        around.display.inner = .ruby;
        const ruby = try f.tree.element(try f.tree.element(body, "div", test_tree.block()), "ruby", around);
        _ = try f.tree.text(ruby, "XXXXXXXXXX");
        var over = test_tree.inlineBox();
        over.display = .{ .box = .internal, .internal = .ruby_text };
        const note = try f.tree.element(ruby, "rt", over);
        const item = switch (kind) {
            .grid => item: {
                var style = itemStyle();
                style.width = LayoutLength.percentage(50);
                style.min_height = LayoutLength.percentage(10);
                const image = try f.tree.element(try f.tree.element(note, "div", try gridbox(tracks.allocator(), "none", "auto")), "img", style);
                f.tree.setNatural(image, .{ .has_width = true, .has_height = true, .width = 20, .height = 20, .ratio = 1 });
                break :item image;
            },
            .columns => item: {
                var style = flexbox(.column);
                style.flex_wrap = .wrap;
                style.height = LayoutLength.fixed(50);
                const first = try f.tree.element(try f.tree.element(note, "div", style), "p", itemStyle());
                _ = try f.tree.text(first, "X");
                break :item first;
            },
        };
        try f.start();
        try testing.expectEqual(@as(?u64, null), f.doc().stillMarked());
        // (As wide as what it is over, which is ten letters.)
        try testing.expectEqual(@as(f64, if (kind == .grid) 50 else 100), (try f.rect(item)).width);
        f.tree.at(item).style.width = LayoutLength.fixed(150);
        f.restyled(item);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 150), (try f.rect(item)).width);
    }
}

test "the root element begins its lines where the body says, also where the same change brings the first box whose lines run in another way (GitHub #2684)" {
    // (Another way to the same: the level of the body is made again by the same change, for a child of the root element that comes.)
    for (0..8) |case| {
        const is_turned, const is_beside, const comes = .{ case & 1 != 0, case & 2 != 0, case & 4 != 0 };
        errdefer std.debug.print("lines that go down before: {}, beside the body: {}, a child comes: {}\n", .{ is_turned, is_beside, comes });
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(body).style.width = LayoutLength.fixed(300);
        const inner = try f.tree.element(if (is_beside) html else body, "div", test_tree.block());
        _ = try f.tree.text(inner, "X");
        if (is_turned) f.tree.at(inner).style.writing_mode = .vertical_rl;
        try f.start();
        try testing.expectEqual(@as(f64, 0), (try f.rect(body)).x);
        for ([_]LayoutStyle.Direction{ .rtl, .ltr }) |direction| {
            f.tree.at(body).style.direction = direction;
            f.restyled(body);
            f.tree.at(inner).style.writing_mode = .vertical_rl;
            f.restyled(inner);
            if (comes) f.inserted(html, try f.tree.element(html, "div", test_tree.block()));
            try f.expectWhole();
            // (The window is 800 px wide.)
            try testing.expectEqual(@as(f64, if (direction == .rtl) 500 else 0), (try f.rect(body)).x);
        }
        // The lines of the whole page go down, as those of the body do.
        f.tree.at(body).style.writing_mode = .vertical_lr;
        f.restyled(body);
        if (comes) f.inserted(html, try f.tree.element(html, "div", test_tree.block()));
        try f.expectWhole();
    }
}

test "how large a picture is, and what is around it (GitHub #2726)" {
    for ([_]bool{ false, true }) |is_quirky| for ([_]f64{ 0, 50, 100 }) |percent| for ([_]LayoutStyle.WritingMode{ .vertical_rl, .sideways_lr }) |lines| {
        errdefer std.debug.print("quirks {}, {d}, {t}\n", .{ is_quirky, percent, lines });
        var f = try Fixture.init();
        defer f.deinit();
        if (is_quirky) f.tree.quirks = .quirks;
        _, const body = try test_tree.page(&f.tree);
        var around = test_tree.block();
        around.float = .left;
        const outer = try f.tree.element(body, "div", around);
        var style = test_tree.inlineBlock();
        style.writing_mode = lines;
        style.height = .{ .kind = .fit_content, .says_room = true, .has_percent = true, .percent = percent };
        const image = try f.tree.element(outer, "img", style);
        f.tree.setNatural(image, .{ .has_width = true, .has_height = true, .width = 40, .height = 30, .ratio = 40.0 / 30.0 });
        try f.start();
        try testing.expectEqual([2]f64{ 40, 30 }, [2]f64{ (try f.rect(image)).width, (try f.rect(image)).height });
        f.tree.setNatural(image, .{ .has_width = true, .has_height = true, .width = 80, .height = 60, .ratio = 40.0 / 30.0 });
        f.mutated(image, .attribute);
        try f.expectWhole();
        try testing.expectEqual(@as(f64, 80), (try f.rect(outer)).width);
    };
}

test "a fuzz round (version 56, GitHub #2726)" {
    try fuzzRoundWith(0x7fd12a9421e979d5, 56, .{ .marks = true, .changes = 40 });
}

test "a space that is combined across its line is a letter behind something on the line and none where the line begins, also when that comes, goes or leaves the flow (GitHub #2693)" {
    for ([_]bool{ false, true }) |is_in_contents| for ([_]enum { box, words, contents }{ .box, .words, .contents }) |kind| {
        errdefer std.debug.print("in a box that is none: {}, behind {t}\n", .{ is_in_contents, kind });
        var f = try Fixture.init();
        defer f.deinit();
        // (The lines of the whole page go down, so that what is in the block is in no turned box.)
        _, const body = try test_tree.page(&f.tree);
        f.tree.at(body).style.writing_mode = .vertical_lr;
        var down = test_tree.block();
        down.writing_mode = .vertical_lr;
        down.combines = !is_in_contents;
        const block = try f.tree.element(body, "div", down);
        const around = if (is_in_contents) around: {
            var none = test_tree.contents();
            none.writing_mode = .vertical_lr;
            none.combines = true;
            break :around try f.tree.element(block, "span", none);
        } else block;
        const space = try f.tree.text(around, " ");
        try f.start();
        try testing.expectError(error.NoBox, f.rect(space));
        var style = switch (kind) {
            .box => sized(test_tree.inlineBlock(), 10, 10),
            .words => test_tree.inlineBox(),
            .contents => test_tree.contents(),
        };
        style.writing_mode = .vertical_lr;
        const before = try f.tree.create(.{ .kind = .element, .name = "b", .style = style });
        if (kind != .box) _ = try f.tree.text(before, "X");
        try f.tree.insertBefore(block, before, f.tree.at(block).children.items[0]);
        f.inserted(block, before);
        try f.expectWhole();
        if (kind == .box) {
            f.tree.at(before).style.position = .absolute;
            f.restyled(before);
            try f.expectWhole();
            f.tree.at(before).style.position = .static;
            f.restyled(before);
            try f.expectWhole();
        }
        f.tree.remove(before);
        f.removed(block, before);
        try f.expectWhole();
        try testing.expectError(error.NoBox, f.rect(space));
    };
}

test "a block that is to `stretch` stands beside a float wherever there is room for its frame, whatever its contents need and however it is aligned, on a page made anew and after a change (GitHub #2692)" {
    for ([_]enum { start, aligned, across, by_ratio }{ .start, .aligned, .across, .by_ratio }) |kind| {
        errdefer std.debug.print("{t}\n", .{kind});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var floated = sized(test_tree.block(), 100, 30);
        floated.float = .right;
        _ = try f.tree.element(body, "b", floated);
        var style = test_tree.block();
        style.width = .{ .kind = .stretch };
        style.overflow_x = .hidden;
        style.overflow_y = .hidden;
        switch (kind) {
            .start => {},
            .aligned => style.justify_self = .{ .position = .center },
            .across => style.writing_mode = .vertical_rl,
            .by_ratio => {
                style.aspect_ratio = 10;
                style.height = LayoutLength.fixed(75);
            },
        }
        const block = try f.tree.element(body, "div", style);
        const inner = try f.tree.element(block, "i", sized(test_tree.block(), 750, 10));
        try f.start();
        // (The window is 800 px wide. So in Chrome 159; Safari 27.3 has the aligned one 50 px further right, over the float, and the one whose lines go down below it; Firefox 162 does not know `stretch`.)
        for ([_]f64{ 10, 760, 20 }) |width| {
            const at = try f.rect(block);
            try testing.expectEqual([3]f64{ 0, 0, 700 }, [3]f64{ at.x, at.y, at.width });
            f.tree.at(inner).style.width = LayoutLength.fixed(width);
            f.restyled(inner);
            try f.expectWhole();
        }
    }
}

test "a fuzz round that once differed (version 52): a box came before a combined space that had none at the beginning of the line (GitHub #2693)" {
    var asked: usize = 0;
    try fuzzRoundWith(0x43d5c45ad0282c8a, 52, .{ .marks = true, .changes = 40, .anchors = &asked });
}

test "a fuzz round that once differed (version 47): a block that is to `stretch` was put below a float for what was in it, and stayed there when that was smaller (GitHub #2692)" {
    var asked: usize = 0;
    try fuzzRoundWith(0x8b74798ace2786b6, 47, .{ .marks = false, .changes = 1, .anchors = &asked });
}

test "nobody is at a point in a box whose height, or whose width, is too little to add to its place, and that the map of the boxes has nowhere (GitHub #2431)" {
    for ([_]struct { f64, bool }{ .{ std.math.floatTrueMin(f64), false }, .{ 1e-20, false }, .{ 1.0 / 1024.0, true }, .{ 1, true } }) |case| for ([_]bool{ false, true }) |is_wide| {
        const size, const is_there = case;
        errdefer std.debug.print("{d} px, of its {s}\n", .{ size, if (is_wide) "width" else "height" });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = sized(test_tree.block(), if (is_wide) size else 50, if (is_wide) 50 else size);
        style.margin = @splat(LayoutLength.fixed(10.5));
        const box = try f.tree.element(body, "div", style);
        try f.start();
        const hits = try f.layout.hitTest(TestTree.document, .{ .x = if (is_wide) 10 else 30, .y = if (is_wide) 30 else 10 }, .all, testing.allocator);
        defer testing.allocator.free(hits);
        var found = false;
        for (hits) |node| found = found or node.id == box;
        try testing.expectEqual(is_there, found);
    };
}

test "a fuzz round that once differed (version 52): a box 5e-324 px high was at a point where the map of the boxes had none (GitHub #2431)" {
    var made: usize = 0;
    try fuzzRoundWith(0xadbbdbe6e8c4a82c, 52, .{ .extremes = &made, .paints = true });
}

test "where the line of an item with a ratio is, whose lines cross those of its grid, is asked for the same width each time, a width of 0 among them (GitHub #2703)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var grid = test_tree.block();
    grid.display.inner = .grid;
    var style = itemStyle();
    style.writing_mode = .sideways_rl;
    style.aspect_ratio = 2;
    const item = try f.tree.element(try f.tree.element(body, "div", grid), "div", style);
    _ = try f.tree.text(item, "XX");
    try f.start();
    _ = try f.rect(item);
    const doc = f.doc();
    var ctx: @import("block.zig").Context = .{ .tree = &doc.tree, .reader = .{ .source = &f.layout.source.?, .scratch = doc.scratch.allocator() }, .allocator = testing.allocator, .scratch = &doc.contexts, .viewport = doc.frame.viewport, .quirks = doc.frame.quirks };
    const turned = @import("turned.zig");
    const index = doc.tree.of(.{ .id = item }).?;
    for ([_]f64{ 0, 30 }) |width| {
        errdefer std.debug.print("{d} px wide\n", .{width});
        _ = try turned.widths(&ctx, index, null);
        var answers: [3]f64 = undefined;
        for (&answers) |*answer| {
            _ = try turned.widths(&ctx, index, .{ .baseline = .last, .width = width });
            const across = doc.tree.itemOf(doc.tree.turnedIn(index)).?.across;
            try testing.expectEqual(width, across.available_width);
            answer.* = across.baseline;
        }
        try testing.expectEqual([3]f64{ answers[0], answers[0], answers[0] }, answers);
    }
}

test "a fuzz round that once differed (version 44): an item whose lines cross those of its grid, with a ratio, said where its line is for another width than was asked (GitHub #2703)" {
    try fuzzRoundWith(0x715804aabde925bf, 44, .{ .marks = true, .changes = 40 });
}

test "a name that an element has for anchors, one that it scopes and one of those around it are three styles, and not one by their hash" {
    const names = [_]platform.LayoutAnchors.Name{.{ .name = 1, .tree = 1 }};
    const all = [_]platform.LayoutAnchors{
        .{ .names = &names, .name_count = 1 },
        .{ .scopes = &names, .scope_count = 1 },
        .{ .around = &names, .around_count = 1 },
    };
    const hashStyle = @import("style.zig").hashStyle;
    for (&all, 0..) |*one, i| for (all[0..i]) |*other| {
        try testing.expect(hashStyle(&.{ .anchors = one }) != hashStyle(&.{ .anchors = other }));
    };
}

test "fuzz rounds that once differed (version 8): a box had the style of another one, whose name for anchors was a scope of its own" {
    for ([_]struct { u64, bool, usize }{ .{ 0x5d39625b2049674c, true, 40 }, .{ 0xe426d5b1b444efbe, false, 1 }, .{ 0x461fb81e4cea9671, false, 40 }, .{ 0x464970a716080600, true, 40 } }) |one| {
        var asked: usize = 0;
        try fuzzRoundWith(one[0], 8, .{ .marks = one[1], .changes = one[2], .anchors = &asked });
    }
}

test "a fuzz round that once differed (version 52): what was before a combined space went, and the line of that space stayed (GitHub #2721)" {
    try fuzzRoundWith(0x100c9abfa83da289, 52, .{ .marks = true, .changes = 40 });
}

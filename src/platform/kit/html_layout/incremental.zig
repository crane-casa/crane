//! Incremental relayout (GitHub #547; tmp/plans/geo-design.md 6 item 5):
//! what Crane reported changed since the last layout (root.zig `Report`,
//! protocol 6.9 invalidateLayout), turned into the boxes to generate again
//! and the boxes to lay out again, and laid out from there up only as far as
//! a box's outcome changed.
//!
//! The three engines, read for the design (no code taken; Blink's and
//! WebKit's older layout files are LGPL, Gecko is MPL):
//! - Blink: LayoutObject::SetNeedsLayout marks the object and
//!   MarkContainerChainForLayout its containing blocks up to a relayout
//!   boundary (ObjectIsRelayoutBoundary: a box whose size cannot depend on
//!   its content); LayoutNG lays out from the root again and reuses each
//!   cached LayoutResult whose constraint space is unchanged.
//! - WebKit: RenderObject::setNeedsLayout and markContainingBlocksForLayout,
//!   the same chain, its layout descending only where a child needs it.
//! - Gecko: PresShell::FrameNeedsReflow sets NS_FRAME_IS_DIRTY on the frame
//!   and NS_FRAME_HAS_DIRTY_CHILDREN up its ancestors to a reflow root.
//! Crane's: each report marks the box it reaches (its own layout to run
//! again: `needs_layout`), and each marked box is laid out again in what it
//! was offered last (box_tree.Cache) - its unchanged children answering
//! from their caches (block.cacheHit) - and when its size, margins,
//! baseline or collapsing margins come out as before, nothing above it
//! moves and the walk stops there; when they changed, the box that placed
//! it is laid out again, and so on up. Positions are relative to the frame
//! (box_tree), so a box that moves moves its subtree with it. Blink's walk
//! marks the chain first and lays out from the top; walking up from the
//! change stops at the first box whose outcome is the same, so a change in
//! one of 3,000 cards costs the card, not its 249 siblings.
//!
//! What lays out the whole document instead (`error.Whole`): a change of the
//! document's own children (its root element), the root box generated
//! again.

const std = @import("std");
const hot = @import("invariant").hot;
const sorting = @import("sorting");
const builtin = @import("builtin");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const columns = @import("columns.zig");
const Few = @import("few.zig").Few;
const NodeTable = @import("node_table.zig").NodeTable;
const block = @import("block.zig");
const math = @import("math.zig");
const flex = @import("flex.zig");
const table = @import("table.zig");
const table_borders = @import("table_borders.zig");
const turned = @import("turned.zig");
const foreign = @import("foreign.zig");
const fragments = @import("fragments.zig");
const source_mod = @import("source.zig");
const style_mod = @import("style.zig");
const root_mod = @import("root.zig");

const Tree = box_tree.Tree;
const Box = box_tree.Box;
const Index = box_tree.Index;
const none = box_tree.none;
const LayoutNode = platform.LayoutNode;
const LayoutStyle = platform.LayoutStyle;
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{Whole};

/// Lay out again what `doc`'s reports reach; `rechecks` counts how the
/// reported styles were checked; `verify_numbers`: box_tree.ReadStyles.verify.
///
/// In a document with size containers (LayoutStyle.size_container) one call
/// reads what is in as many of them as anything that is to be read is, and lays
/// that out: how large the containers in it are is known then, which the source
/// is told (root.zig `tellContainers`) before what is in them is read. The rest
/// of the reports stay in `doc.reports`. So a style that a container's size
/// decides is computed once in an update, however deep the containers stand in
/// one another. (WebKit's Style::TreeResolver goes on below a query container in
/// a later round, after a layout: `hasUnresolvedQueryContainers`. Blink computes
/// the styles in one in the middle of its layout: StyleEngine::
/// UpdateStyleAndLayoutTreeForSizeContainer. Gecko lays all of it out first and then
/// again: nsPresContext::UpdateContainerQueryStyles.)
pub fn relayout(doc: *root_mod.DocumentLayout, allocator: Allocator, src: *const platform.LayoutSource, document: LayoutNode, rechecks: *root_mod.Rechecks, verify_numbers: bool) Error!bool {
    const scratch = doc.scratch.allocator();
    const reader: source_mod.Reader = .{ .source = src, .scratch = scratch };
    // The viewport and the mode are the document part of the revision,
    // unchanged when this runs.
    var pass: Pass = .{
        .doc = doc,
        .tree = &doc.tree,
        .allocator = allocator,
        .scratch = scratch,
        .reader = reader,
        .builder = .{ .allocator = allocator, .reader = reader, .tree = &doc.tree, .quirks = doc.frame.quirks },
        .ctx = .{ .tree = &doc.tree, .reader = reader, .allocator = allocator, .scratch = &doc.contexts, .viewport = doc.frame.viewport, .quirks = doc.frame.quirks },
        .document = document,
        .rechecks = rechecks,
        .read = .{ .verify = verify_numbers },
    };
    pass.tree.passes +%= 1;
    doc.contexts.begin();
    const had_columns = pass.tree.has_columns;
    const arranged = pass.tree.arranged;
    pass.builder.read = &pass.read;
    pass.builder.seen = &pass.checked;
    defer pass.read.deinit(&doc.tree, allocator);
    // The reports, in order; reading a style again may report more (a
    // resolution whose values its children inherit moved: `.inherited`),
    // read in the same pass - or one more than are kept (`allKept`).
    try pass.planChildChanges();
    pass.builder.moved = pass.lists_moved;
    if (doc.tree.containers != 0) try pass.beginLevel();
    // A node that went to another document has no box of its own any more, and is
    // made again where it is now: nobody told what changed in it there. (One whose report a
    // later round reads too: its level may be generated by this one, for a child that is
    // elsewhere by now.)
    for ([_][]const root_mod.Report{ doc.reports.items, doc.postponed.items }) |reports| {
        for (reports) |report| if (report.reason == .adopted) try pass.remade.put(scratch, report.node);
    }
    var i: usize = 0;
    while (true) {
        while (i < doc.reports.items.len) : (i += 1) {
            const report = doc.reports.items[i];
            // (Asked of each: one before it may have made a container.)
            if (doc.tree.containers != 0 and try pass.postpones(report)) continue;
            try pass.process(report);
            try pass.allKept();
        }
        if (pass.reads_drawings) break;
        // What a style that is read for them brings is read too.
        try pass.readDrawings();
        try pass.allKept();
    }
    doc.reports.clearRetainingCapacity();
    std.mem.swap(std.ArrayList(root_mod.Report), &doc.reports, &doc.postponed);
    reader.boxesMade(document);
    // (Nobody has said where the lines are of what was laid out while there were no columns:
    // columns.zig.)
    if (pass.tree.has_columns and !had_columns or pass.tree.has_run_ins or pass.tree.arranged != arranged) return error.Whole;
    for (try table_borders.resolveAll(pass.tree, allocator, scratch)) |index| {
        try pass.markLayout(index);
        // (Its container adds its borders to what is in it, as it does those that its own style says: `restyle`.)
        const up = pass.tree.get(index).parent;
        if (up != none and pass.tree.get(up).isItemContainer()) try pass.markLayout(up);
    }
    // The fragments of the boxes that went, before the new ones' are added.
    try pass.tree.compactFragments(allocator);
    var fresh: block.Fresh = try .init(scratch, pass.tree);
    for (pass.marked.items) |index| try fresh.marks(index);
    pass.ctx.fresh = &fresh;
    try pass.markBodies();
    try pass.markAcross();
    if (pass.tree.containers_moved) try pass.markNested();
    if (pass.tree.has_turned and pass.rooms_moved) try pass.markRooms();
    if (pass.tree.percent_tables.count() != 0 and pass.rooms_moved) try pass.markPercentTables();
    try pass.layOutRoots();
    try block.layoutPositioned(&pass.ctx);
    rechecks.placed += pass.ctx.placed;
    try pass.tree.compactFragments(allocator);
    if (pass.paint_order_stale) pass.tree.invalidatePaintOrder(allocator);
    return pass.is_another or pass.paint_order_stale or pass.ctx.placed != 0;
}

const Pass = struct {
    doc: *root_mod.DocumentLayout,
    tree: *Tree,
    allocator: Allocator,
    scratch: Allocator,
    reader: source_mod.Reader,
    builder: box_tree.Builder,
    ctx: block.Context,
    document: LayoutNode,
    /// The boxes to lay out again (each `needs_layout`), each once, and
    /// which those are (`markLayout`).
    roots: std.ArrayList(Index) = .empty,
    rooted: Few(Index) = .{},
    /// The boxes that are marked for a root in them alone, which waits (`markAround`), once
    /// a climb went on while some did.
    around: std.AutoArrayHashMapUnmanaged(Index, void) = .empty,
    marked_around: bool = false,
    /// The elements and pseudo-element boxes whose style this pass read
    /// again, for a report or for the level they are in: once each.
    checked: Few(u64) = .{},
    /// The styles it read, until it ends.
    read: box_tree.ReadStyles = .{},
    paint_order_stale: bool = false,
    /// Some box may be another one than before, or elsewhere: something was laid out or
    /// made, or the pass was told of more than a style, or of one that is another to it.
    is_another: bool = false,
    /// The positioned boxes that were marked before the pass lays out (`marks`).
    marked: std.ArrayList(Index) = .empty,
    /// What is around a box whose lines go down says another room for these than it did, or may: its style is another one, or it is another box (`markRooms`).
    rooms_moved: bool = false,
    /// How many size containers what this call reads is in (`relayout`).
    level: u32 = 0,
    /// The nodes whose level of boxes this pass has generated from the
    /// source (`regenerateLevel`), for `regenerateOnce`. The pass's own: the
    /// next one starts with none.
    generated: NodeTable(void) = .empty,
    /// A child of the root element came or went by itself (`noteRoot`).
    root_changed: bool = false,
    /// The nodes the batch's reports say may have another style, or other
    /// attributes, of the first `noted` of them (`noteChanges`): the children
    /// of an element whose inherited values moved too. Read only where a box
    /// is made again, for the others of its level.
    restyled: NodeTable(void) = .empty,
    attributed: NodeTable(void) = .empty,
    noted: usize = 0,
    /// The nodes whose box was made again for their attributes.
    attributes_read: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The nodes with no box that this pass asked for their style, and whether
    /// it was another one than the boxes are made with (`unboxedMoved`).
    unboxed: std.AutoHashMapUnmanaged(u64, bool) = .empty,
    /// The nodes that have no box, nor has anything in them, as this pass found
    /// out: what hides something, and what it was told of in there; and by which
    /// box, 0 where a `display: none` does it (`isHidden`).
    hidden: NodeTable(u64) = .empty,
    /// The nodes whose box is another one now and stands in its level until
    /// that is generated again, which takes them out of here.
    remade: Remade = .{},
    /// Whether the batch says that some child list changed, or what a slot is
    /// assigned (`planChildChanges`). Otherwise no node left the flat tree.
    lists_moved: bool = false,
    /// Whether each of these boxes stands where its node is (`stands`), until some box
    /// is made or goes.
    standing: std.AutoHashMapUnmanaged(Index, bool) = .empty,
    /// The Browser's count of how reported styles were checked.
    rechecks: *root_mod.Rechecks,
    /// The drawings are being read, or were (`readDrawings`).
    reads_drawings: bool = false,

    /// `by_contents`: something around it is as wide as its contents, and asks for the widths of these when its lines are made.
    const Root = struct { depth: u32, box: Index, by_contents: bool };

    const Remade = struct {
        nodes: NodeTable(void) = .empty,
        /// One bit of 64 for each of them, by its id: tells most other boxes
        /// of a level from them.
        some: u64 = 0,

        fn put(self: *Remade, allocator: Allocator, node: LayoutNode) Allocator.Error!void {
            try self.nodes.put(allocator, node.id, {});
            self.some |= bitOf(node);
        }

        /// Whether `node` is one of them, which it is no more.
        inline fn take(self: *Remade, node: LayoutNode) bool {
            return self.some & bitOf(node) != 0 and self.nodes.remove(node.id);
        }

        inline fn bitOf(node: LayoutNode) u64 {
            return @as(u64, 1) << @truncate((node.id *% 0x9e3779b97f4a7c15) >> 58);
        }
    };

    fn process(self: *Pass, report: root_mod.Report) Error!void {
        switch (report.reason) {
            .style, .inherited, .transform => {},
            .inserted, .removed => if (report.child.id != 0) {
                self.is_another = true;
            },
            .text, .tree, .attribute, .adopted => self.is_another = true,
        }
        if (self.tree.hasArranged()) {
            // (What has no box may be a part of a ruby all the same: one that is hidden, or a container whose parts stand in columns.)
            var node = report.node;
            while (node.id != 0) : (node = self.reader.parent(node)) if (self.tree.of(node)) |boxed| {
                try self.meetsArranged(boxed);
                break;
            };
        }
        if (self.leavesNone()) if (self.tree.of(report.node)) |boxed| if (!try self.stands(boxed)) return;
        switch (report.reason) {
            .text => try self.textChanged(report.node),
            .tree => try self.childrenChanged(report.node),
            // A child that makes no box (`.none`: neither an element nor a
            // Text node, which the source never lists) changes no box. One
            // that does is attached or detached alone when it is its level's
            // only change in the batch; otherwise its parent's children are
            // read as they are now, as a `.tree` report reads them.
            .inserted => if (report.child.id == 0) {} else if (report.alone)
                try self.inserted(report.node, self.noteRoot(report))
            else
                try self.childrenChanged(report.node),
            .removed => if (report.child.id == 0) {} else if (report.alone)
                try self.removed(report.node, self.noteRoot(report))
            else
                try self.childrenChanged(report.node),
            .style => try self.recheck(report.node),
            .attribute => try self.attributeChanged(report.node),
            .inherited => try self.inheritedChanged(report.node),
            // Its box goes when its level is generated again (`relayout`).
            .adopted => {},
            // (Heard as it was told: Layout.boxMoved.)
            .transform => {},
        }
    }

    /// The child that `report` is of. One of the root element may be its first body, and its level is not made again for it (`markBodies`).
    fn noteRoot(self: *Pass, report: root_mod.Report) LayoutNode {
        const root = self.tree.root;
        if (root != none and self.tree.get(root).node.id == report.node.id) self.root_changed = true;
        return report.child;
    }

    /// Something is another one in box `index`. A first letter, a first line and a ruby are arranged when all that is around them has its boxes, and by all of that (first_letter.zig, first_line.zig,
    /// ruby.zig): a change in there lays out the whole document, and one beside it does not.
    fn meetsArranged(self: *const Pass, index: Index) error{Whole}!void {
        if (self.tree.isInArranged(index)) return error.Whole;
    }

    /// What the drawings of the document show of foreignObject elements is asked for
    /// again: a report of anything that says which, how large or where names an
    /// element that has no box (foreign.zig).
    noinline fn readDrawings(self: *Pass) Error!void {
        self.reads_drawings = true;
        const tree = self.tree;
        if (tree.drawings.count() == 0 or !self.reader.hasForeignObjects(self.document)) return;
        // What is in an element that has a box still where it came from is in no drawing yet
        // (foreign.isReached). It may have been in another drawing, whose boxes are made again
        // here: each is asked once more then, until none gives one up.
        for (0..tree.drawings.count() + 1) |_| {
            self.builder.unreached = false;
            var made = false;
            for (try self.scratch.dupe(Index, tree.drawings.keys())) |index| {
                if (try self.readDrawing(index)) made = true;
            }
            if (!made or !self.builder.unreached) return;
        }
    }

    /// Whether the boxes in drawing `index` were made again.
    fn readDrawing(self: *Pass, index: Index) Error!bool {
        const tree = self.tree;
        // (One that is in another's may be gone by now.)
        if (!tree.drawings.contains(index) or tree.get(index).more.waits or tree.skips(tree.get(index).style)) return false;
        // (Nor one that is elsewhere by now, in another drawing it may be, whose
        // leaving a later round reads: what is in it would have two boxes. What this
        // round found to be another box in it, that one makes again: the source says
        // that of a style once.)
        if (!try self.stands(index)) {
            var it = tree.children(index);
            while (it.next()) |child| if (self.remade.nodes.contains(tree.get(child).node.id)) {
                tree.drawings.getPtr(index).?.* = true;
            };
            return false;
        }
        if (tree.drawings.get(index).?) {
            tree.drawings.getPtr(index).?.* = false;
            try self.regenerateLevel(index, false);
            return true;
        }
        // They inherit from elements that have no box either: a report that says so
        // of one of those reaches none of them (`inheritedChanged`).
        var it = tree.children(index);
        while (it.next()) |child| {
            const node = tree.get(child).node;
            // (Not of one that is elsewhere by now, whose style is that of its box there.)
            if (self.stale(child) or !self.lists(index, child)) continue;
            if (try self.checked.add(self.scratch, node.id) and try self.check(child)) try self.remade.put(self.scratch, node);
        }
        var state = try foreign.stateOf(tree, self.reader, index, if (self.lists_moved) &self.builder.unreached else null);
        it = tree.children(index);
        // (Nor is a box one for its node that had another meanwhile, in a place that is gone.)
        while (it.next()) |child| if (self.remade.nodes.contains(tree.get(child).node.id) or self.stale(child)) {
            state = .others;
        };
        switch (state) {
            .same => {},
            .resized => try self.markLayout(index),
            .others => try self.regenerateLevel(index, true),
        }
        it = tree.children(index);
        while (it.next()) |child| self.doc.moves.forget(child);
        return state == .others;
    }

    /// `error.Whole` once a report was not kept: the source resolved a style
    /// the pass asked for and reported it, one more than there is room for
    /// (`DocumentLayout.reportLimit`), and every report was let go with it,
    /// read or not. Asked after each report, and wherever the pass would read
    /// or make much more: none of that would stand.
    inline fn allKept(self: *const Pass) error{Whole}!void {
        if (self.doc.reports_overflowed) return error.Whole;
    }

    // ------------------------------------------------------------------
    // Marks
    // ------------------------------------------------------------------

    /// `Tree.mark`, and a positioned box is found for that when they are placed, whatever is laid out around it (block.Fresh).
    fn marks(self: *Pass, index: Index) Error!void {
        self.tree.mark(index);
        if (!self.tree.get(index).out_of_flow.isPositioned()) return;
        if (self.ctx.fresh) |fresh| try fresh.marks(index) else try self.marked.append(self.scratch, index);
    }

    /// Lay out `index` again - or, for inline flow content, the block
    /// container whose lines it is in.
    fn markLayout(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        if (tree.hasArranged()) try self.meetsArranged(index);
        const at = if (tree.get(index).isFrame()) index else tree.frameOf(index);
        if (at == none) return error.Whole;
        self.is_another = true;
        if (builtin.mode == .debug) {
            self.rechecks.marks += 1;
            self.rechecks.marked_read += 1;
        }
        // Marked is not enough: `climb` and the layout of a box's parent mark
        // boxes that are no roots. A set tells which are, beside the list
        // that is ordered when it is read: Gecko's DepthOrderedFrameList (Add,
        // BuildSortedList). Blink and WebKit keep no list, but bits on the
        // object and all its containers (LayoutObject::MarkContainerChainForLayout,
        // RenderObject::markContainingBlocksForLayout), and lay out from the top.
        try self.marks(at);
        if (try self.rooted.add(self.scratch, at)) try self.roots.append(self.scratch, at);
    }

    /// The box whose generated level `index` is part of: the one whose
    /// node's flat children made it - its parent, past an anonymous box.
    fn levelParent(self: *Pass, index: Index) Index {
        const tree = self.tree;
        var at = tree.get(index).parent;
        while (at != none and tree.get(at).node.id == 0) at = tree.get(at).parent;
        return at;
    }

    // ------------------------------------------------------------------
    // Reports
    // ------------------------------------------------------------------

    /// A Text node's data changed.
    fn textChanged(self: *Pass, node: LayoutNode) Error!void {
        const tree = self.tree;
        const index = tree.of(node) orelse return self.unboxedChanged(node, .text);
        // Empty: it has no box now. Inside an anonymous block: its run may
        // be white space alone now, which has none.
        if (self.reader.text(node).len == 0) return self.regenerateOnce(self.levelParent(index));
        const parent = tree.get(index).parent;
        if (parent != none and tree.get(parent).node.id == 0) return self.regenerateOnce(self.levelParent(index));
        // Between two parts of tables on a line, which one of white space alone does not part.
        if (parent != none and tree.get(parent).kind == .inline_box and self.holdsWrapper(parent)) return self.regenerateOnce(parent);
        try self.markLayout(index);
    }

    /// A node's flat-tree children changed.
    fn childrenChanged(self: *Pass, node: LayoutNode) Error!void {
        if (node.id == self.document.id) return error.Whole;
        const index = self.tree.of(node) orelse return self.unboxedChanged(node, .tree);
        // A Text node has no children (a report of one moved between
        // documents names it): nothing of its own changed.
        if (self.tree.get(index).node_kind == .text) return;
        try self.regenerateOnce(index);
    }

    /// One of an element's attributes changed, or what is read of it that
    /// is not its style (a natural size, what an object represents): a box
    /// its attributes decide is generated again; any other is decided by its
    /// style, whose changes are reported apart.
    fn attributeChanged(self: *Pass, node: LayoutNode) Error!void {
        const index = self.tree.of(node) orelse {
            _ = try self.relabels(node);
            return;
        };
        if (!self.tree.get(index).flags.reads_attributes) return;
        const read = try self.attributes_read.getOrPut(self.scratch, node.id);
        if (read.found_existing) return;
        if (try self.anotherByAttributes(index)) try self.regenerate(index);
    }

    /// Whether an attribute that changed makes another box of `index`'s element. That of a cell or a column says how many it is over,
    /// and that of an option what it is called, which is read here.
    fn anotherByAttributes(self: *Pass, index: Index) Error!bool {
        const box = self.tree.get(index);
        if (isSpanned(box)) {
            try self.readSpan(index);
            return false;
        }
        return if (box.html_role.isInList()) self.readLabel(index) else true;
    }

    /// What the option or the group `index` of a list box is called may be something else. Whether that is something now and was nothing, or
    /// the other way round: its boxes are others then.
    fn readLabel(self: *Pass, index: Index) Error!bool {
        const tree = self.tree;
        const box = tree.get(index);
        const row = switch (box.html_role) {
            .option => index,
            .option_group => tree.groupLabel(index),
            else => none,
        };
        if (row == none) return false;
        const content = self.reader.text(box.node);
        // (In the boxes that are around the parts of a table, if the row is one.)
        var text = tree.get(row).first_child;
        while (text != none and tree.get(text).isWrapper()) text = tree.get(text).first_child;
        if ((content.len > 0) != (text != none)) return true;
        if (text == none) return false;
        if (tree.get(text).saysText(content)) return false;
        // (White space is nothing between the parts of a table.)
        if (tree.get(row).part().isTabular()) return true;
        tree.get(text).cache.width = Box.textHash(content);
        try self.markLayout(text);
        return false;
    }

    /// Whether what the attributes of `box`'s element say to the layout is `Tree.spanOf`.
    fn isSpanned(box: *const Box) bool {
        return box.html_role == .cell or box.html_role == .column;
    }

    /// An attribute of cell or column `index` changed: its table is laid out again if that said over how many columns or rows it is.
    fn readSpan(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        if (!try self.builder.readSpan(index)) return;
        const up = tree.tableOf(index) orelse return;
        tree.collapseAgain(up);
        try self.markLayout(up);
    }

    /// `node`, or what is in it, changed: where it is in a drop-down box, that may be
    /// as wide as another label now (LayoutSource.text), and in an option of a list
    /// box that is called something else. Whether it is in one of these.
    fn relabels(self: *Pass, node: LayoutNode) Error!bool {
        const tree = self.tree;
        if (tree.selects == 0) return false;
        var at = node;
        while (at.id != 0) : (at = self.reader.parent(at)) {
            const index = tree.of(at) orelse continue;
            if (tree.get(index).html_role == .option) {
                if (try self.readLabel(index)) try self.regenerate(index);
                return true;
            }
            if (tree.get(index).replaced != .select) return false;
            try self.relabel(index);
            return true;
        }
        return false;
    }

    fn relabel(self: *Pass, index: Index) Error!void {
        self.tree.relabel(index);
        try self.markLayout(index);
    }

    // ------------------------------------------------------------------
    // One child inserted or removed (GitHub #584)
    // ------------------------------------------------------------------
    //
    // The engines attach the one node: Blink builds the inserted node's
    // LayoutObject alone (Node::AttachLayoutTree through LayoutTreeBuilder-
    // ForElement / ForText, before the next layout object in the flat tree)
    // and marks the container chain for layout; Gecko's
    // nsCSSFrameConstructor::ContentRangeInserted constructs frames for the
    // new content at its insertion point; WebKit's RenderTreeUpdater creates
    // the renderer at RenderTreePosition's next sibling. Each falls back to
    // rebuilding the parent's boxes when the insertion changes the structure
    // around it (Gecko's WipeContainingBlock, Blink's reattach). Crane's: a
    // child that makes no box changes nothing (an empty Text node, a comment,
    // display: none, collapsible white space between blocks - Blink's
    // Text::TextLayoutObjectIsNeeded); one whose box goes into a level of
    // blocks alone, or of inline content alone, is generated and linked
    // after the box of the flat-tree sibling before it; anything that would
    // add, split or merge an anonymous block, or promote an inline box to a
    // block, generates the level again (`regenerateLevel`).
    //
    // Only for a level the batch changes once ([ruling geo7-5]). The engines
    // attach and detach inside the DOM change, so the node, its siblings and
    // the boxes agree when they do. Crane reads its reports at the next
    // read, against the source as it is then, while the boxes still stand
    // where the last layout left them for every node whose report is not
    // read yet: with two changes to one level, the one read first finds the
    // other's node where it no longer is (an anchor that moved since, a box
    // that left, a sibling's box not made yet). So an insertion or removal
    // is read alone only when no other child-list report of the batch
    // changes its level and no other report names its child (a child moved
    // is a removal and an insertion); every other one generates its parent's
    // level again from the source as it is now - the path every child-list
    // change took before #584 - which reads nothing the boxes say about the
    // nodes that moved.

    /// What a child-list report changes, as the pass begins: the box whose
    /// level its child's boxes go into or come out of, or - when there is
    /// none - the node it names (a box-less parent's report generates
    /// nothing in place: it is read as the level of its nearest boxed
    /// ancestor, from the source, `unboxedChanged`).
    const Level = struct { box: Index = none, node: u64 = 0 };

    /// Which of the batch's insertions and removals are read alone: one whose
    /// level no other child-list report changes, and whose child no other
    /// report names. Read once, before the first report - the boxes as the
    /// last layout left them and the source as it is now (no report read in
    /// the pass changes the source, and none it adds is a child-list one) - and
    /// kept with those that a later round of the pass reads (`relayout`).
    ///
    /// A list that changed more than once is one report, which names no child
    /// (`Layout.invalidate`; GitHub #1125). So a child that went from here and
    /// came to such a list is asked for where it is now: its removal read alone
    /// would take the box that the other list's report has made for it, and
    /// leave the one it had here.
    fn planChildChanges(self: *Pass) Error!void {
        const reports = self.doc.reports.items;
        var any = false;
        // How many are of a child list, and the last of them.
        var of_lists: usize = 0;
        var last: *root_mod.Report = undefined;
        for (reports) |*report| switch (report.reason) {
            .tree, .inserted, .removed => {
                of_lists += 1;
                last = report;
                if (report.reason != .tree and report.child.id != 0) any = true;
            },
            else => {},
        };
        if (of_lists != 0) self.doc.lists_moved = true;
        self.lists_moved = self.doc.lists_moved;
        if (!any or self.doc.children_planned) return;
        self.doc.children_planned = true;
        // One change alone, which most batches are, has no other to be told from.
        if (of_lists == 1) {
            const level = self.levelNamed(last.*);
            for (reports) |*report| report.alone = false;
            last.alone = (level.box != none or level.node != 0) and self.isAttachedOrOut(last.*);
            return;
        }
        const levels = try self.scratch.alloc(Level, reports.len);
        var changes: std.AutoHashMapUnmanaged(Level, u32) = .empty;
        var named: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        for (reports, levels) |report, *level| {
            level.* = self.levelNamed(report);
            if (level.box == none and level.node == 0) continue;
            const count = try changes.getOrPut(self.scratch, level.*);
            count.value_ptr.* = if (count.found_existing) count.value_ptr.* + 1 else 1;
            if (report.reason == .tree) continue;
            const times = try named.getOrPut(self.scratch, report.child.id);
            times.value_ptr.* = if (times.found_existing) times.value_ptr.* + 1 else 1;
        }
        for (reports, levels) |*report, level| report.alone = switch (report.reason) {
            .inserted, .removed => report.child.id != 0 and (changes.get(level) orelse 0) == 1 and (named.get(report.child.id) orelse 0) == 1 and self.isAttachedOrOut(report.*),
            else => false,
        };
    }

    /// The level whose children `report` changes; none for one that changes no child list, or names no child.
    fn levelNamed(self: *Pass, report: root_mod.Report) Level {
        return switch (report.reason) {
            .inserted => if (report.child.id == 0) .{} else self.insertionLevel(report),
            .removed => if (report.child.id == 0) .{} else self.removalLevel(report),
            .tree => self.levelOf(report.node),
            else => .{},
        };
    }

    /// Whether the child of `report` came, or went and is in nothing that has a box now.
    fn isAttachedOrOut(self: *Pass, report: root_mod.Report) bool {
        return report.reason == .inserted or !self.isUnderBox(report.child);
    }

    // ------------------------------------------------------------------
    // Size containers (`relayout`)
    // ------------------------------------------------------------------

    /// How many size containers box `index` is in, itself one of them where
    /// what is meant is `inside` it.
    fn depthOf(self: *const Pass, index: Index, inside: bool) u32 {
        const tree = self.tree;
        var depth: u32 = 0;
        var at = if (inside) index else tree.get(index).parent;
        while (at != none) : (at = tree.get(at).parent) depth += @intFromBool(tree.get(at).isSizeContainer());
        return depth;
    }

    /// Where a report is read.
    const Place = union(enum) {
        depth: u32,
        /// In no flat tree, so that it says nothing.
        nowhere,
        /// In a container whose contents are still to be made, from the source as it
        /// is then.
        waiting,
    };

    fn placeOf(self: *Pass, report: root_mod.Report) Allocator.Error!Place {
        const tree = self.tree;
        // What went is where its box still stands, or those of its children do.
        if (report.reason == .removed) {
            if (tree.of(report.child)) |boxed| return .{ .depth = self.depthOf(boxed, false) };
            if (tree.contents.get(report.child.id)) |entry| if (tree.of(.{ .id = entry.level })) |level| return .{ .depth = self.depthOf(level, true) };
        }
        var node = report.node;
        // A slotted child is in its slot, not in the parent that the report names.
        if (report.reason == .inserted and report.child.id != 0) {
            const flat = self.reader.parent(report.child);
            if (flat.id != 0) node = flat;
        }
        var inside = switch (report.reason) {
            .tree, .inserted, .removed, .inherited => true,
            // (`.adopted`: where its own box still stands.)
            .style, .attribute, .text, .adopted, .transform => false,
        };
        while (true) {
            if (try self.boxOf(node)) |boxed| {
                if (inside and tree.get(boxed).more.waits) return .waiting;
                // What is in a select is a part of the select's own box.
                return .{ .depth = self.depthOf(boxed, inside and !tree.get(boxed).holdsNoBox()) };
            }
            node = self.reader.parent(node);
            inside = true;
            if (node.id == 0) return .nowhere;
            if (node.id == self.document.id) return .{ .depth = 0 };
        }
    }

    /// The box of `node` where `node` is now: null where it has none there yet, or none at
    /// all.
    fn boxOf(self: *Pass, node: LayoutNode) Allocator.Error!?Index {
        const boxed = self.tree.of(node) orelse return null;
        return if (try self.stands(boxed)) boxed else null;
    }

    /// Whether box `index` is where its node is now, and not one that the node left in
    /// another place, or that is in such a one.
    ///
    /// In a document with size containers a box of that kind may stand through more rounds
    /// than one, until the report that its level has another list is read. What is said of
    /// the node is not about it: a style that the container around the node's new place
    /// decides would be given to the box in the old one, and may decide there how wide the
    /// container is. So nothing is read for it, it is linked nowhere again
    /// (`regenerateLevel`), and what the level that has the node now makes of it is of the
    /// source as it is then. (The engines have none: Blink's Node::DetachLayoutTree,
    /// Gecko's nsCSSFrameConstructor::ContentWillBeRemoved and WebKit's RenderTreeUpdater::
    /// tearDownRenderers take a node's boxes with it when it goes.) In one round it is
    /// another matter: whichever report is read first, the box takes what it says to where
    /// it goes.
    fn stands(self: *Pass, index: Index) Allocator.Error!bool {
        if (!self.leavesNone()) return true;
        var at = index;
        const answer = while (true) {
            if (self.standing.get(at)) |known| break known;
            const level = self.levelParent(at);
            if (level == none) break true;
            const drawn = self.tree.drawings.getPtr(level);
            if (self.levelNow(self.tree.get(at).node, drawn != null) != level) {
                // (No report says to a drawing that it has another list: one that finds the node in it again would
                // take the box for the node's, of which something was said that nobody read.)
                if (drawn) |again| again.* = true;
                break false;
            }
            at = level;
        };
        // (Those around it are around most of the others that are asked about.)
        var known = index;
        while (known != at) : (known = self.levelParent(known)) try self.standing.put(self.scratch, known, answer);
        try self.standing.put(self.scratch, at, answer);
        return answer;
    }

    /// Whether what a node left in another place is of no use any more (`stands`).
    fn leavesNone(self: *Pass) bool {
        if (!self.lists_moved) return false;
        // (For the rest of the pass, if the last container goes.)
        if (self.tree.containers != 0) self.doc.leaves_none = true;
        return self.doc.leaves_none;
    }

    /// The box whose level `node` is in now: that of its flat parent, past the display:
    /// contents elements, whose children are in it. (As they were at the last layout: one
    /// that has a box of its own by now is that box.) `drawn`: that of the drawing which
    /// `node` is a foreignObject of, and nothing between the two has a box (foreign.zig).
    fn levelNow(self: *Pass, node: LayoutNode, drawn: bool) ?Index {
        const tree = self.tree;
        var up = self.reader.parent(node);
        while (up.id != 0) : (up = self.reader.parent(up)) {
            if (tree.of(up)) |boxed| return boxed;
            if (!drawn and !tree.contents.contains(up.id)) return null;
        }
        return null;
    }

    /// The least depth that anything to be read is at, and first of that the
    /// contents of the containers that wait for their size.
    fn beginLevel(self: *Pass) Error!void {
        const tree = self.tree;
        const reports = &self.doc.reports;
        var least: u32 = std.math.maxInt(u32);
        for (tree.waiting.items) |node| if (tree.of(node)) |index| if (tree.get(index).more.waits) {
            least = @min(least, self.depthOf(index, true));
        };
        const places = try self.scratch.alloc(Place, reports.items.len);
        for (reports.items, places) |report, *place| {
            place.* = try self.placeOf(report);
            if (place.* == .depth) least = @min(least, place.depth);
        }
        var now: usize = 0;
        for (reports.items, places) |report, place| {
            switch (place) {
                .depth => |depth| if (depth != least) {
                    try self.postpone(report);
                    continue;
                },
                .nowhere => {},
                .waiting => continue,
            }
            reports.items[now] = report;
            now += 1;
        }
        reports.shrinkRetainingCapacity(now);
        self.level = least;
        try self.readWaiting();
    }

    /// Whether `report` is of something in more containers than what this round
    /// reads: a later one reads it.
    fn postpones(self: *Pass, report: root_mod.Report) Error!bool {
        switch (try self.placeOf(report)) {
            .depth => |depth| if (depth <= self.level) return false,
            .nowhere => return false,
            .waiting => return true,
        }
        try self.postpone(report);
        return true;
    }

    /// `report` is read in a later round. A text that says something else is laid out
    /// as it is now by this one already, if anything lays out the lines that it is on:
    /// what the items around it answered is not what they would answer. So is the text
    /// that a pseudo-element of an element has generated.
    fn postpone(self: *Pass, report: root_mod.Report) Error!void {
        const tree = self.tree;
        try self.doc.postponed.append(self.allocator, report);
        if (tree.items.items.len == 0) return;
        const index = tree.of(report.node) orelse return;
        switch (report.reason) {
            .text => tree.outdateAround(index),
            .style, .inherited, .attribute => {
                // (Those in an anonymous box too, beside a block.)
                var it = tree.boxesOf(index);
                while (it.next()) |child| switch (tree.get(child).node_kind) {
                    .before, .after, .marker, .checkmark, .picker_icon, .legend => tree.outdateAround(child),
                    else => {},
                };
            },
            .tree, .inserted, .removed, .adopted, .transform => {},
        }
    }

    /// Make the boxes of what is in the containers of this depth that wait for
    /// their size, which the source knows by now.
    fn readWaiting(self: *Pass) Error!void {
        const tree = self.tree;
        const count = tree.waiting.items.len;
        if (count == 0) return;
        // What the source says of the nodes it is asked about for the first time
        // is in the boxes that are made of them.
        self.doc.reading_contents = true;
        defer self.doc.reading_contents = false;
        var later: usize = 0;
        for (0..count) |i| {
            // (The list grows: a container in one waits too.)
            const node = tree.waiting.items[i];
            const index = tree.of(node) orelse continue;
            if (!tree.get(index).more.waits) continue;
            if (self.depthOf(index, true) != self.level) {
                tree.waiting.items[later] = node;
                later += 1;
                continue;
            }
            tree.get(index).more.waits = false;
            try self.regenerateLevel(index, false);
        }
        const came = tree.waiting.items[count..];
        std.mem.copyForwards(LayoutNode, tree.waiting.items[later..], came);
        tree.waiting.shrinkRetainingCapacity(later + came.len);
    }

    /// Whether a report of the batch may make boxes of `node` where it is now:
    /// one of the nodes above it has a box, or passes its children to a level
    /// that a box has. So it is in the document, and so it is under a parent
    /// that left the document in the batch: that one's box stands until the
    /// report of its leaving is read, and a report of its children read before
    /// makes theirs, from the source as it is now.
    fn isUnderBox(self: *Pass, node: LayoutNode) bool {
        const tree = self.tree;
        var at = self.reader.parent(node);
        while (at.id != 0) : (at = self.reader.parent(at)) {
            if (at.id == self.document.id or tree.of(at) != null or tree.contents.contains(at.id)) return true;
        }
        return false;
    }

    /// The level an inserted child's boxes go into: its flat parent's (the
    /// parent the report names when it is in no flat tree now).
    fn insertionLevel(self: *Pass, report: root_mod.Report) Level {
        const flat = self.reader.parent(report.child);
        return self.levelOf(if (flat.id == 0) report.node else flat);
    }

    /// The level a removed child's boxes come out of: the one its box is in
    /// (past an anonymous box), a display: contents child's children's
    /// (`Tree.contents`), else its parent's.
    fn removalLevel(self: *Pass, report: root_mod.Report) Level {
        const tree = self.tree;
        if (self.detailsOf(report.node)) |level| return .{ .box = level };
        if (tree.of(report.child)) |boxed| {
            const level = self.levelParent(boxed);
            if (level != none) return .{ .box = level };
        }
        if (tree.contents.get(report.child.id)) |entry| if (tree.of(.{ .id = entry.level })) |level| return .{ .box = level };
        return self.levelOf(report.node);
    }

    /// The box whose level holds the two parts of `node`'s children, if `node` is a details element: its own, or the one that its
    /// children's boxes are in where it has `display: contents`.
    fn detailsOf(self: *Pass, node: LayoutNode) ?Index {
        const tree = self.tree;
        if (tree.of(node)) |index| return if (tree.get(index).node_kind == .element and tree.get(index).style.details) index else null;
        const entry = tree.contents.get(node.id) orelse return null;
        return if (self.isHtml(node, "details")) tree.of(.{ .id = entry.level }) else null;
    }

    fn levelOf(self: *Pass, node: LayoutNode) Level {
        if (self.tree.of(node)) |boxed| return .{ .box = boxed };
        return .{ .node = node.id };
    }

    /// `child` was inserted into `parent`, the batch's only change to its
    /// level (`planChildChanges`).
    fn inserted(self: *Pass, parent: LayoutNode, child: LayoutNode) Error!void {
        const reader = self.reader;
        const kind = reader.kind(child);
        switch (kind) {
            .text, .element => {},
            // A node the source no longer names: gone since, which its
            // removal's report would say (that report names it too, so this
            // one is not read alone) - a guard.
            .none => return,
            else => return self.childrenChanged(parent),
        }
        const flat = reader.parent(child);
        // In no flat tree now: a shadow host's child no slot takes (a
        // slot's report says if one does), or in a subtree taken out since
        // (that removal's report frees what is there).
        if (flat.id == 0) return;
        if (flat.id == self.document.id) return error.Whole;
        const tree = self.tree;
        if (tree.of(child)) |existing| {
            // Generated already: by a report before this one, which read the
            // source as it is now.
            if (tree.of(flat)) |at| if (self.levelParent(existing) == at) return;
            return self.childrenChanged(flat);
        }
        const p = tree.of(flat) orelse {
            // Its flat parent has no box: a display: contents one passes its
            // children to its nearest boxed ancestor's level; any other
            // makes none, or makes them with its own (its report).
            if (try self.relabels(flat)) return;
            if (try self.producesBoxes(flat)) return self.unboxedChanged(flat, .tree);
            return;
        };
        if (!try self.stands(p)) return;
        const parent_box = tree.get(p);
        if (parent_box.node_kind == .text or parent_box.more.waits) return;
        // A replaced element's children, a hidden content's, a customizable
        // select's, a details element's: the level as before.
        if (parent_box.node_kind != .element or parent_box.holdsNoBox() or parent_box.style.content_visibility_hidden or hasPicker(parent_box) or parent_box.style.details)
            return self.regenerateLevel(p, true);
        // No text that is right in a list box is shown (`Builder.elementsAmong`), and a group of options that has a legend has no other label.
        if (parent_box.html_role == .list_box and kind == .text) return;
        if (parent_box.html_role == .option_group and self.isHtml(child, "legend")) return self.regenerateLevel(p, true);
        // Which legend of a fieldset is the rendered one may be another now.
        if (parent_box.html_role == .fieldset and self.isHtml(child, "legend")) return self.regenerateLevel(p, true);
        if (tree.turnedIn(p) != none or (tree.has_combined_spaces and parent_box.kind != .inline_box)) return self.regenerateLevel(p, true);
        const part = parent_box.part();
        // The parts of a table stand in it with others: beside one of nobody's, or in the line that one is on.
        if (part == .column_group or (parent_box.kind == .inline_box and self.holdsWrapper(p))) return self.regenerateLevel(p, true);
        // An inline box has blocks and lines beside each other as they are:
        // no anonymous blocks to move, and none whose white space goes.
        const wraps = parent_box.kind != .inline_box;
        const level_block = wraps and parent_box.flags.level_block;
        const level_inline = wraps and parent_box.flags.level_inline;
        // What box it makes: none, a block-level one or an inline-level one,
        // in flow or not.
        var block_level = false;
        var in_flow = true;
        if (kind == .text) {
            const data = reader.text(child);
            if (data.len == 0) return;
            if (parent_box.style.combines) return self.regenerateLevel(p, true);
            // An item of its own, or a part of the one beside it.
            if (parent_box.isItemContainer()) return self.regenerateLevel(p, true);
            if (part.isTabular()) return if (!level_inline and isWhite(data)) {} else self.regenerateLevel(p, true);
            // White space alone between blocks: no box (CSS 2 9.2.1.1, CSS
            // Text 3 4.1.1; box_tree.wrapInlineRuns drops the run).
            if (level_block and !level_inline and collapsible(parent_box.style, data)) return;
        } else {
            _ = try self.unboxedMoved(child);
            const style = (try self.builder.styleOf(child)) orelse return;
            // Its box takes it.
            try self.keepFor(child, style);
            // (An inline element whose lines do not run as those that it is on is a block there.)
            if (style.writing_mode != .horizontal_tb) return self.regenerateLevel(p, true);
            switch (style.display.box) {
                .none => return,
                // Its children are this level's.
                .contents => return self.regenerateLevel(p, true),
                else => {},
            }
            // (An inline-level one in the flow is on a line whatever it is; what a part of a table would be is a block here.)
            const is_on_line = style.display.outer != .block and style.display.box != .internal and style.float == .none and style.position != .absolute and style.position != .fixed;
            const what = if (is_on_line) .other else self.builder.breakIn(child);
            const box_kind, const out_of_flow = box_tree.Builder.kindOf(style, .no, what, !parent_box.isItemContainer());
            in_flow = out_of_flow == .no;
            block_level = box_kind == .block;
            // One that cannot stand there as it is, or that is on a line whatever part of a table its `display` names: a button, a picture, a line break.
            if (!part.holds(.ofDisplay(&style.display)) or (part.isTabular() and !in_flow)) return self.regenerateLevel(p, true);
            if (style.display.box == .internal and kind == .element and try self.builder.isNoPart(child)) return self.regenerateLevel(p, true);
        }
        // A level of blocks and anonymous blocks: its runs move.
        if (level_block and level_inline) return self.regenerateLevel(p, true);
        if (in_flow) {
            if (block_level) {
                // Its inline content would be wrapped.
                if (level_inline) return self.regenerateLevel(p, true);
            } else if (level_block or parent_box.isItemContainer()) {
                // An anonymous block around it, and the white space beside it.
                return self.regenerateLevel(p, true);
            }
        }
        // Where: after the box of the nearest flat-tree sibling before it
        // that has one.
        const siblings = try reader.children(flat);
        const index = position(siblings, child) orelse return self.regenerateLevel(p, true);
        var anchor: Index = none;
        var k = index;
        while (k > 0) {
            k -= 1;
            const sibling = siblings[k];
            if (tree.of(sibling)) |boxed| {
                if (tree.get(boxed).parent != p) return self.regenerateLevel(p, true);
                anchor = boxed;
                break;
            }
            // A display: contents element's children have boxes in this
            // level: after the last of them.
            if (reader.kind(sibling) == .element and try self.displayOf(sibling) == .contents) return self.regenerateLevel(p, true);
        }
        // (The label of a group is above what is in it.)
        if (anchor == none and parent_box.html_role == .option_group) {
            anchor = tree.groupLabel(p);
            if (anchor != none and tree.get(anchor).parent != p) return self.regenerateLevel(p, true);
        }
        // (That one is before them all, wherever it is among them.)
        const legend = tree.legendOf(p);
        if (legend != none and (anchor == none or anchor == legend)) return self.regenerateLevel(p, true);
        self.paint_order_stale = true;
        const last = tree.get(p).last_child;
        var builder = self.builder;
        defer self.builder.unreached = builder.unreached;
        builder.begin(p);
        builder.offered = null;
        try builder.childOf(p, child, tree.nodeStyle(p));
        const made = tree.get(p).last_child;
        if (made == last) return;
        // Appended: moved after its anchor.
        if (anchor != last) {
            tree.get(last).next_sibling = none;
            tree.get(p).last_child = last;
            tree.linkAfter(p, anchor, made);
        }
        try builder.fixup(made);
        // (What says that it is a part of a table and is replaced is none.)
        if (!part.holds(tree.get(made).part())) return self.regenerateLevel(p, true);
        tree.collapseAgain(p);
        if (in_flow) {
            if (block_level) tree.get(p).flags.level_block = true else tree.get(p).flags.level_inline = true;
        }
        try self.markLayout(p);
    }

    /// `child` was taken out of `parent`, the batch's only change to its
    /// level (`planChildChanges`). Read lazily: `child` may be freed by now,
    /// its id naming nothing - its boxes are found by the id they were kept
    /// under, never through the source.
    fn removed(self: *Pass, parent: LayoutNode, child: LayoutNode) Error!void {
        // The parent is what a renderer that keeps no boxes reads (`.tree`
        // on it); the boxes kept say where the child's were.
        const tree = self.tree;
        self.standing.clearRetainingCapacity();
        // In a select there is no level but the select's own box, whatever is
        // known of the one that the parent was in before it came there.
        if (tree.of(parent) == null and try self.relabels(parent)) {
            _ = tree.contents.swapRemove(child.id);
            return;
        }
        // A details element's first summary has its place whether it has a box
        // or none, and another one, or the user agent's line, takes it: the
        // level is generated again. Freed, the child no longer says what it was.
        if (self.detailsOf(parent)) |at| {
            _ = tree.contents.swapRemove(child.id);
            return self.regenerateLevel(at, true);
        }
        // The box it had at the last layout, in the level it left (its
        // parent's, or past a display: contents parent its nearest boxed
        // ancestor's): it goes. No report of the batch gave it another: it
        // is in no flat tree now (put back anywhere, another report would
        // name it), so none read it from the source.
        if (tree.of(child)) |boxed| return self.detach(boxed);
        // One without a box may have been the legend of a group of options, in the place of its label (`detach`).
        if (tree.of(parent)) |at| if (tree.get(at).html_role == .option_group and tree.groupLabel(at) == none) {
            _ = tree.contents.swapRemove(child.id);
            return self.regenerateLevel(at, true);
        };
        // No box of its own: a display: contents element's children have
        // theirs in the level it was generated into (`Tree.contents`), which
        // is generated again; anything else made none (a Text node with no
        // box, display: none, a node freed since that was neither). The
        // level is found by its node: the box it had when the entry was made
        // may be freed, and its slot another box's since.
        // (One that came into a select has its old level's still: nothing under a
        // select was read for boxes since.)
        const entry = tree.contents.fetchSwapRemove(child.id);
        if (try self.relabels(parent)) return;
        const level = tree.of(.{ .id = (entry orelse return).value.level }) orelse return;
        if (tree.get(level).node_kind == .text) return;
        return self.regenerateLevel(level, true);
    }

    /// Take box `index` out of its level, its subtree freed - or generate
    /// the level again when its going changes the level's anonymous blocks.
    fn detach(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        if (index == tree.root) return error.Whole;
        const up = tree.get(index).parent;
        if (up == none) return error.Whole;
        const parent_box = tree.get(up);
        // Inside an anonymous block: the run it was in may go.
        if (parent_box.node.id == 0) {
            const level = self.levelParent(index);
            if (level == none) return error.Whole;
            return self.regenerateLevel(level, true);
        }
        if (parent_box.node_kind != .element or parent_box.isChildless() or hasPicker(parent_box) or parent_box.style.details)
            return self.regenerateLevel(up, true);
        // (It may have been the legend of a group of options, in the place of its label.)
        if (parent_box.html_role == .option_group and tree.groupLabel(up) == none) return self.regenerateLevel(up, true);
        if (if (parent_box.kind == .inline_box) self.holdsWrapper(up) else tree.has_combined_spaces) return self.regenerateLevel(up, true);
        const box = tree.get(index);
        // Another legend may be the rendered one of the fieldset then.
        if (box.out_of_flow == .legend) return self.regenerateLevel(up, true);
        // Between two texts of a flex container, which are one item then; or between two
        // parts of tables, which are in one then.
        if (!box.inFlow() and parent_box.isItemContainer() and parent_box.flags.level_inline) return self.regenerateLevel(up, true);
        if (!box.inFlow() and box.next_sibling != none and tree.get(box.next_sibling).isWrapper() and tree.get(box.next_sibling).part() == .table) return self.regenerateLevel(up, true);
        if (box.inFlow() and box.isBlockLevel() and parent_box.kind != .inline_box) {
            // Between anonymous blocks, which merge; or the last block,
            // whose going gives the white space beside it boxes.
            if (parent_box.flags.level_inline or !self.otherBlock(up, index)) return self.regenerateLevel(up, true);
        }
        self.paint_order_stale = true;
        _ = tree.unlink(index);
        tree.freeSubtree(self.allocator, index);
        tree.collapseAgain(up);
        try self.markLayout(up);
    }

    /// Whether `box` is a customizable select's whose children are in two places (`Builder.selectChildren`).
    fn hasPicker(box: *const Box) bool {
        return (box.style.base_select or box.style.picker_open) and box.html_role != .list_box and box.html_role != .foreign_object;
    }

    /// Whether a box of nobody is in `index`'s level, an inline box's: a table around parts that stand on the line.
    fn holdsWrapper(self: *const Pass, index: Index) bool {
        const tree = self.tree;
        var it = tree.children(index);
        while (it.next()) |child| if (tree.get(child).isWrapper()) return true;
        return false;
    }

    /// Whether box `index` stands for a node that has another box now, or
    /// none: one made in this pass where the node is now - or, where it
    /// makes none, no map entry at all (box_tree.Builder.noBox) - while this
    /// one stands where it was until the report of its leaving frees it (a
    /// node moved: its new level generated first, or its new subtree
    /// attached first).
    fn stale(self: *Pass, index: Index) bool {
        const node = self.tree.get(index).node;
        if (node.id == 0) return false;
        const current = self.tree.of(node) orelse return true;
        return current != index;
    }

    /// Whether `level` holds an in-flow block-level box besides `except`.
    fn otherBlock(self: *Pass, level: Index, except: Index) bool {
        const tree = self.tree;
        var it = tree.children(level);
        while (it.next()) |child| {
            if (child == except) continue;
            const c = tree.get(child);
            if (c.inFlow() and c.isBlockLevel()) return true;
        }
        return false;
    }

    /// Where `child` is in `siblings`, looked for from both ends (an append
    /// is last, a prepend first).
    fn position(siblings: []const LayoutNode, child: LayoutNode) ?usize {
        var front: usize = 0;
        var back: usize = siblings.len;
        while (front < back) {
            if (siblings[front].id == child.id) return front;
            back -= 1;
            if (siblings[back].id == child.id) return back;
            front += 1;
        }
        return null;
    }

    /// Whether text `data` under a box of `style` is white space that
    /// collapses away (CSS Text 3 4.1.1), as box_tree's
    /// collapsibleWhiteSpace reads a text box.
    fn collapsible(style: *const LayoutStyle, data: []const u8) bool {
        return style.white_space_collapse == .collapse and isWhite(data);
    }

    fn isWhite(data: []const u8) bool {
        for (data) |c| switch (c) {
            ' ', '\t', '\n', '\r', 0x0c => {},
            else => return false,
        };
        return true;
    }

    /// An element's style changed in a value its children inherit or read:
    /// each child's style read again.
    fn inheritedChanged(self: *Pass, node: LayoutNode) Error!void {
        const index = self.tree.of(node) orelse {
            // No box: a display: contents element's children are its
            // nearest boxed ancestor's level; a display: none one's have no
            // box at all.
            if (self.isHidden(node) or !try self.producesBoxes(node)) return;
            return self.recheckChildren(node);
        };
        if (self.tree.get(index).node_kind != .element) return;
        // Nothing in it has a box where it is now. The boxes that its children had where it
        // was stand until the report of its leaving is read, in a later round where that was
        // a size container: what the source says of the children is not about those.
        if (self.skipsContents(index)) return;
        // Which pseudo-elements a container has is read with what is in it
        // (`check`).
        if (self.tree.get(index).isSizeContainer()) {
            try self.recheckPseudos(index);
            if (self.tree.of(node) == null) return;
        }
        try self.recheckChildren(node);
    }

    fn recheckChildren(self: *Pass, node: LayoutNode) Error!void {
        const children = try self.reader.children(node);
        for (children) |child| try self.restyled.put(self.scratch, child.id, {});
        for (children) |child| {
            switch (self.reader.kind(child)) {
                .element, .backdrop, .before, .after, .marker, .checkmark, .picker_icon, .legend => try self.recheck(child),
                else => {},
            }
        }
    }

    /// An element's (or pseudo-element box's) computed style may have
    /// changed: read again, and compared with its box's - what reaches no
    /// box value (a colour) changes nothing; what decides the box
    /// generates it again; the rest lays it out again.
    fn recheck(self: *Pass, node: LayoutNode) Error!void {
        if (!try self.checked.add(self.scratch, node.id)) return;
        const index = self.tree.of(node) orelse return self.unboxedChanged(node, .style);
        if (!try self.stands(index)) return;
        if (try self.check(index)) try self.regenerate(index);
    }

    /// `recheck` of box `index`: true when its style decides another box now,
    /// which its level makes when it is generated again (`regenerate`); any
    /// other change is taken here.
    fn check(self: *Pass, index: Index) Error!bool {
        const tree = self.tree;
        const box = tree.get(index);
        const node = box.node;
        if (box.node_kind == .text) return false;
        // The drawing that it is in is made again when it is read next (`readDrawings`):
        // an earlier round asked the source for the style already, which says that it
        // changed once, and left the box as it was.
        if (tree.drawings.count() != 0 and box.parent != none) if (tree.drawings.get(box.parent)) |again| if (again) return false;
        // Whether a value a box reads moved, asked first (GitHub #637): the
        // style engine decided it when it resolved the style, as Blink's
        // LayoutObject::SetStyle, Gecko's RestyleManager and WebKit's
        // RenderElement::setStyle do at their style recalc - a colour lays
        // nothing out and reads nothing. Debug builds read it in full anyway
        // and check that nothing moved.
        const changed = self.reader.styleChanged(node);
        try self.allKept();
        if (!changed) {
            self.rechecks.skipped += 1;
            if (builtin.mode == .debug) try self.verifyUnchanged(index);
            return false;
        }
        self.is_another = true;
        self.rechecks.full += 1;
        // No style now: out of the flat tree, or under display: none.
        const read = (try self.builder.styleOf(node)) orelse return true;
        const had_own = tree.nodeStyle(index).details_own or tree.nodeStyle(index).picker_open;
        if (tree.has_turned or read.writing_mode != .horizontal_tb) {
            if (try self.checkTurned(index, read)) return true;
        } else if (try self.takesStyle(index, read)) return true;
        if (tree.get(index).node_kind != .element) return self.recheckGeneratedText(index);
        // The box of what a details element holds has a style of its own, or had one: its level is made again with it.
        if (tree.nodeStyle(index).details_own or tree.nodeStyle(index).picker_open or had_own) {
            try self.regenerateLevel(index, true);
            return false;
        }
        // A container's are in it: the source says apart that they may have
        // changed (`.inherited`), and they are read once it is laid out.
        if (!tree.get(index).isSizeContainer()) try self.recheckPseudos(index);
        return false;
    }

    /// Box `index` takes `read`, the style that its element has now, and the caller's reference on it: true where that makes another box (`check`).
    fn takesStyle(self: *Pass, index: Index, read: *const LayoutStyle) callconv(hot) Error!bool {
        const tree = self.tree;
        const new = if (index == tree.root) root: {
            defer tree.styles.release(self.allocator, read);
            // Whatever it is but none it is a block.
            if (read.display.box == .none) return true;
            tree.lines_of.root = .of(read);
            var blockified = box_tree.Builder.rootStyle(read);
            // (Another body than this is by is found once all have been read: `markBodies`.)
            blockified.direction = tree.principal().direction;
            break :root try tree.styles.intern(self.allocator, &blockified);
        } else read;
        // Equal values are one kept style (box_tree.StyleStore).
        const old = tree.nodeStyle(index);
        if (new == old) {
            tree.styles.release(self.allocator, new);
            // (No kept style says where a transform has its box, and the source tells of that apart only where nothing else is another: dom.style.engine
            // `resolvedStyleWith`.)
            if (old.transformed) tree.invalidateOverflow(index);
        } else if (structural(tree.get(index), old, new) or
            old.holds != new.holds and tree.hasPositionedIn(index))
        {
            try self.keepFor(tree.get(index).node, new);
            return true;
        } else try self.restyle(index, new);
        return false;
    }

    /// Whether a report still to be read may make another box of one that
    /// `index` is in, or its node is in one that has none yet.
    fn isUndecided(self: *Pass, index: Index) Error!bool {
        try self.noteChanges();
        const tree = self.tree;
        var at = tree.get(index).parent;
        while (at != none) : (at = tree.get(at).parent) if (self.unread(at)) return true;
        var up = self.reader.parent(tree.get(index).node);
        while (up.id != 0 and up.id != self.document.id) : (up = self.reader.parent(up)) if (tree.of(up) == null) return true;
        return false;
    }

    /// Debug builds: whether a report of this pass says something of the attributes of box `index`'s element, or of what is read of them
    /// besides the style: its box is made again for that, before its style is looked at or behind it, or right then with its level
    /// (`readLevel`). None is noted for the question, since a release build asks nothing here.
    fn attributesTold(self: *const Pass, index: Index) bool {
        const box = self.tree.get(index);
        if (!box.flags.reads_attributes) return false;
        for (self.doc.reports.items) |report| if (report.reason == .attribute and report.node.id == box.node.id) return true;
        return false;
    }

    /// Debug builds: whether a report of this pass says that the children of box `index`'s element changed, for which its level is made again.
    fn childrenTold(self: *const Pass, index: Index) bool {
        const node = self.tree.get(index).node;
        for (self.doc.reports.items) |report| switch (report.reason) {
            .tree, .inserted, .removed => if (report.node.id == node.id) return true,
            else => {},
        };
        return false;
    }

    /// `takesStyle` of a box whose lines do not run as all others do, or that is in a space that is turned (turn.zig).
    noinline fn checkTurned(self: *Pass, index: Index, read: *const LayoutStyle) Error!bool {
        const tree = self.tree;
        defer tree.styles.release(self.allocator, read);
        if (index == tree.root and read.display.box == .none) return true;
        const box = tree.get(index);
        const node = box.node;
        if (index == tree.root or box.node.id == tree.lines_of.node) try self.checkPage(index, read);
        var own = read.*;
        if (index == tree.root) {
            own = box_tree.Builder.rootStyle(read);
            const flow = tree.principal();
            own.writing_mode = flow.lines;
            own.direction = flow.direction;
        }
        const new = try self.builder.seat(&own, @bitCast(box.style.space), box.html_role, box.replaced);
        const old = tree.nodeStyle(index);
        const inside = tree.turnedIn(index);
        if (inside != none or box_tree.Builder.turnsInside(new, box.html_role, box.replaced)) {
            // (All of it is made again for any change: what is in it is turned with it.)
            defer tree.styles.release(self.allocator, new);
            if (new == old) {
                const same = inside == none or same: {
                    const held = box_tree.Builder.insideStyle(box, read);
                    break :same style_mod.sameStyle(&held, tree.get(inside).style);
                };
                if (same) {
                    if (old.transformed) tree.invalidateOverflow(index);
                    return false;
                }
            }
            tree.styles.retain(read);
            try self.keepFor(node, read);
            return true;
        }
        if (new == old) {
            tree.styles.release(self.allocator, new);
            if (old.transformed) tree.invalidateOverflow(index);
            return false;
        }
        if (structural(box, old, new) or old.holds != new.holds and tree.hasPositionedIn(index)) {
            tree.styles.release(self.allocator, new);
            tree.styles.retain(read);
            try self.keepFor(node, read);
            return true;
        }
        try self.restyle(index, new);
        return false;
    }

    /// The style of the root element's box or of its body's, `index`, is `read`: how the lines of the page run is by these two, and says how all of it lies.
    fn checkPage(self: *Pass, index: Index, read: *const LayoutStyle) Error!void {
        const tree = self.tree;
        const own = if (index == tree.root) &tree.lines_of.root else &tree.lines_of.body;
        if (!own.eql(.of(read)) or tree.get(index).style.contained != read.contained and !tree.lines_of.root.eql(tree.lines_of.body)) return error.Whole;
    }

    /// Debug builds: box `index`, whose node the source answered unchanged
    /// (LayoutSource.styleChanged false), read in full - its style, which
    /// pseudo-element boxes it has, theirs and their generated text - must
    /// be what its boxes hold: a wrong answer would leave a stale box, and
    /// no whole-document comparison sees one the whole layout reads stale
    /// too (GitHub #637). A re-read that comes back empty because the source
    /// ran out of memory (protocol 6.9 passRanOutOfMemory: it answered "no
    /// style", no pseudo-element, no text) proves nothing, and the pass is
    /// failed whole anyway (root.zig `ensure`): the check stops there. Any
    /// other difference still panics ([ruling lazy635-26]).
    fn verifyUnchanged(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        const node = tree.get(index).node;
        const node_kind = tree.get(index).node_kind;
        var value: LayoutStyle = undefined;
        if (!self.reader.style(node, &value)) {
            if (self.ranOutOfMemory()) return;
            // A size that nobody has said yet decides it: that of a box around it
            // which its own report, still to be read, makes a size container. What is in
            // that is made again then.
            if (try self.isUndecided(index)) return;
            std.debug.panic("html_layout: styleChanged answered unchanged for a node with no style now ({t})", .{node_kind});
        }
        if (index == tree.root) {
            // (By a body that has no box now: `markBodies` finds what it is by.)
            if (tree.lines_of.node != 0 and tree.of(.{ .id = tree.lines_of.node }) == null) return;
            // How its lines run is by its body too, which may have been read already in this pass, and come to have containment or have none any more: that is looked at once all have been read (`markBodies`,
            // GitHub #2378). What the element says itself is what the tree has of it.
            if (!tree.lines_of.root.eql(.of(&value))) std.debug.panic("html_layout: styleChanged answered unchanged for the root element, whose lines run in another way", .{});
            const flow = tree.principal();
            value = box_tree.Builder.rootStyle(&value);
            value.writing_mode = flow.lines;
            value.direction = if (tree.has_turned) flow.direction else tree.nodeStyle(index).direction;
        }
        if (tree.has_turned or value.writing_mode != .horizontal_tb) {
            const seated = try self.builder.seat(&value, @bitCast(tree.get(index).style.space), tree.get(index).html_role, tree.get(index).replaced);
            defer tree.styles.release(self.allocator, seated);
            if (!style_mod.sameStyle(tree.nodeStyle(index), seated) and !self.attributesTold(index)) std.debug.panic("html_layout: styleChanged answered unchanged for a {t} whose style changed, whose lines are turned ({s})", .{ node_kind, style_mod.firstDifference(tree.nodeStyle(index), seated) });
            value = tree.nodeStyle(index).*;
        }
        if (!style_mod.sameStyle(tree.nodeStyle(index), &value)) {
            // An element that shows its text in the place of its picture is laid out in another way, and its style says nothing of
            // that: a report of its own does, for which its box is made again (GitHub #1713).
            if (self.attributesTold(index)) return;
            std.debug.panic("html_layout: styleChanged answered unchanged for a {t} whose style changed ({s})", .{ node_kind, style_mod.firstDifference(tree.nodeStyle(index), &value) });
        }
        switch (node_kind) {
            .element => {
                if (self.skipsContents(index) or tree.get(index).isSizeContainer()) return;
                const children = try self.reader.children(node);
                for (self.pseudosAmong(children), 0..) |pseudo, slot| {
                    // Which child of a details element is its summary is no matter of style: what it shows without one goes and comes with its children.
                    if (pseudo_kinds[slot] == .legend and self.childrenTold(index)) continue;
                    if (pseudo.id == 0) {
                        if (self.ownPseudoBox(index, slot)) {
                            if (self.ranOutOfMemory()) return;
                            std.debug.panic("html_layout: styleChanged answered unchanged for an element whose pseudo-element {d} went", .{slot});
                        }
                        continue;
                    }
                    const boxed = tree.of(pseudo) orelse {
                        if (self.isBoxless(index, pseudo, slot, &value)) {
                            if (slot == 0 and value.list_style_position == .outside and !std.meta.eql(tree.markerBeside(tree.insideOf(index), &value), tree.markers.get(tree.insideOf(index))))
                                std.debug.panic("html_layout: styleChanged answered unchanged for a list item whose marker is as high as another", .{});
                            continue;
                        }
                        std.debug.panic("html_layout: styleChanged answered unchanged for an element whose pseudo-element {d} came", .{slot});
                    };
                    try self.verifyUnchanged(boxed);
                }
            },
            .backdrop, .before, .after, .marker, .checkmark, .picker_icon, .legend => {
                switch (self.written(index)) {
                    .as_before => {},
                    .came_or_went => {
                        if (self.ranOutOfMemory()) return;
                        // An element around it that is hidden now takes it along, once its own report is read: nothing counts in one, so a text
                        // with a counter is none already (GitHub #2581).
                        if (try self.isUndecided(index)) return;
                        std.debug.panic("html_layout: styleChanged answered unchanged for a pseudo-element whose text came or went", .{});
                    },
                    .other => std.debug.panic("html_layout: styleChanged answered unchanged for a pseudo-element whose text changed", .{}),
                }
            },
            else => {},
        }
    }

    /// Whether a read of this pass ran out of memory (protocol 6.9
    /// LayoutSource.passRanOutOfMemory; never, for a source without it).
    fn ranOutOfMemory(self: *const Pass) bool {
        const read = self.reader.source.passRanOutOfMemory orelse return false;
        return read(self.reader.source.context, self.document);
    }

    /// `kindsIn` for the element's own pseudo-element (Debug's
    /// `verifyUnchanged`): a box of that kind in its level whose node the
    /// source still names as the element's. Its level may hold a display:
    /// contents child's pseudo-element boxes too, and a pseudo-element taken
    /// out with its report not read yet names another parent, or none.
    fn ownPseudoBox(self: *Pass, index: Index, slot: usize) bool {
        const kind = pseudo_kinds[slot];
        const tree = self.tree;
        const element = tree.get(index).node;
        var it = tree.boxesOf(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.node_kind == kind and self.reader.parent(c.node).id == element.id) return true;
        }
        return false;
    }

    /// A pseudo-element box's generated text (its `content`, read when laid
    /// out): its box comes and goes with it (true), and its width may differ.
    /// Beside pictures it is boxes of its own, which are made again.
    fn recheckGeneratedText(self: *Pass, index: Index) Error!bool {
        switch (self.written(index)) {
            .as_before => return false,
            .came_or_went => return true,
            .other => |text| {
                if (self.tree.get(index).style.picture_count != 0) return true;
                self.tree.get(text.box).cache.width = text.hash;
                try self.markLayout(text.box);
                return false;
            },
        }
    }

    /// What is written in pseudo-element box `index` now, beside what its boxes were made of. They are not its children where it is a table, a flex or a grid
    /// container: its text is in boxes of nobody's there, and one of white space alone has none (`Builder.wrapParts`, `wrapInlineRuns`).
    fn written(self: *Pass, index: Index) union(enum) { as_before, came_or_went, other: struct { box: Index, hash: f64 } } {
        const tree = self.tree;
        const box = tree.get(tree.insideOf(index));
        const content = self.reader.text(tree.get(index).node);
        // (Nothing is made of what is in one that skips its contents.)
        const has_box = content.len > 0 and !self.tree.skips(tree.nodeStyle(index)) and !((box.part().isTabular() or box.isItemContainer()) and isWhite(content));
        const text = tree.textIn(index);
        if (has_box != (text != null)) return .came_or_went;
        const there = text orelse return .as_before;
        if (tree.get(there).saysText(content)) return .as_before;
        return .{ .other = .{ .box = there, .hash = Box.textHash(content) } };
    }

    /// The marker beside the list item of box `index` is as `style` says, null for none, which may be another than it was: its first line is laid
    /// out again then.
    fn recheckMarker(self: *Pass, index: Index, style: ?*const LayoutStyle) Error!void {
        const tree = self.tree;
        const inside = tree.insideOf(index);
        if (!try tree.setMarker(self.allocator, inside, if (style) |its| tree.markerBeside(inside, its) else null)) return;
        try self.markLayout(inside);
        // (That line may be of the first block of nobody's in it.)
        var it = tree.children(inside);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (!c.inFlow()) continue;
            if (c.kind == .anonymous_block) try self.markLayout(child);
            return;
        }
    }

    /// An element's pseudo-elements, which its style report covers too
    /// (Crane invalidates them with it): which it has, and each one's style.
    fn recheckPseudos(self: *Pass, index: Index) Error!void {
        if (self.skipsContents(index)) return;
        const tree = self.tree;
        const node = tree.get(index).node;
        const children = try self.reader.children(node);
        // (Which kinds have a box in the level, until something is made again in it.)
        var there: ?std.EnumSet(platform.LayoutNodeKind) = null;
        for (self.pseudosAmong(children), pseudo_kinds, 0..) |pseudo, kind, slot| {
            const boxed = if (pseudo.id != 0) tree.of(pseudo) else null;
            if (pseudo.id == 0) {
                // None now: a box of that kind under the element goes.
                if (there == null) there = self.kindsIn(index);
                if (there.?.contains(kind)) return self.regenerateLevel(index, true);
                if (slot == 0) try self.recheckMarker(index, null);
                continue;
            }
            if (boxed == null) {
                // One now with no box: some have none; any other makes one.
                var style: LayoutStyle = undefined;
                if (!self.isBoxless(index, pseudo, slot, &style)) return self.regenerateLevel(index, true);
                if (slot == 0) try self.recheckMarker(index, if (style.list_style_position == .outside) &style else null);
                continue;
            }
            try self.recheck(pseudo);
            there = null;
        }
    }

    const pseudo_kinds = [_]platform.LayoutNodeKind{ .marker, .before, .after, .backdrop, .checkmark, .picker_icon, .legend };

    /// Those of `children` that are an element's pseudo-elements with boxes of their own, each where `pseudo_kinds` has its kind. The source lists ::backdrop, ::marker, ::checkmark
    /// ::before and the legend of a details element first, and ::after, ::picker-icon and ::picker(select) last.
    fn pseudosAmong(self: *Pass, children: []const LayoutNode) [pseudo_kinds.len]LayoutNode {
        var out: [pseudo_kinds.len]LayoutNode = @splat(.none);
        var first: usize = 0;
        while (first < children.len) : (first += 1) if (!self.isPseudo(children[first], &out)) break;
        var last = children.len;
        while (last > first) : (last -= 1) if (!self.isPseudo(children[last - 1], &out)) break;
        return out;
    }

    fn isPseudo(self: *Pass, child: LayoutNode, out: *[pseudo_kinds.len]LayoutNode) bool {
        const kind = self.reader.kind(child);
        const slot = std.mem.indexOfScalar(platform.LayoutNodeKind, &pseudo_kinds, kind) orelse return kind == .picker;
        out[slot] = child;
        return true;
    }

    /// Whether `pseudo`, a pseudo-element of box `index`'s element, has no box though it has a style, which goes to `style`: a ::marker outside of its list
    /// item, and in a group of columns what is no column. (Nor has any in a list box: `Builder.elementsAmong`.)
    fn isBoxless(self: *Pass, index: Index, pseudo: LayoutNode, slot: usize, style: *LayoutStyle) bool {
        const box = self.tree.get(index);
        if (box.html_role == .list_box) {
            // (None is beside a list item there.)
            style.* = .{ .list_style_position = .inside };
            return true;
        }
        const in_group = box.part() == .column_group;
        if (slot != 0 and !in_group) return false;
        if (!self.reader.style(pseudo, style) or style.display.box == .none) return false;
        return (slot == 0 and style.list_style_position == .outside) or (in_group and box_tree.Part.ofDisplay(&style.display) != .column);
    }

    /// Whether nothing in the element of box `index` has a box, its pseudo-elements among it: it skips its contents (CSS Contain 2 4),
    /// or has none (`Box.holdsNoBox`).
    fn skipsContents(self: *const Pass, index: Index) bool {
        const box = self.tree.get(index);
        return box.holdsNoBox() or box.more.waits or self.tree.skips(box.style);
    }

    /// Of which kinds the boxes of the level of element box `index` are.
    fn kindsIn(self: *Pass, index: Index) std.EnumSet(platform.LayoutNodeKind) {
        const tree = self.tree;
        var out: std.EnumSet(platform.LayoutNodeKind) = .empty;
        var it = tree.boxesOf(index);
        while (it.next()) |child| out.insert(tree.get(child).node_kind);
        return out;
    }

    fn isHtml(self: *Pass, node: LayoutNode, local: []const u8) bool {
        if (self.reader.kind(node) != .element) return false;
        const named = self.reader.name(node);
        return named[1] == .html and std.mem.eql(u8, named[0], local);
    }

    /// Whether `child` has no box for being in what a closed details of `style` skips: all of its children but a summary, which may be
    /// its first.
    fn isSkipped(self: *Pass, style: *const LayoutStyle, child: LayoutNode) bool {
        return style.details and !style.details_open and !self.tree.lays_out_skipped and !self.isHtml(child, "summary");
    }

    /// A node with no box changed (`reason`): whether it now makes boxes,
    /// read from its nearest boxed ancestor down - each display: contents
    /// element on the way passes the question on, a display: none one ends
    /// it (nothing under it is read: [ruling geo6-1] condition 3).
    ///
    /// A change that reaches a whole page tells of everything in its closed
    /// menus. What is below an element that was found hidden is hidden with it,
    /// and asks for its parent alone (`hidden`): the browsers go to no element
    /// there either, which has no layout object, frame or renderer to tell.
    fn unboxedChanged(self: *Pass, node: LayoutNode, reason: platform.InvalidationReason) Error!void {
        if (reason != .style and try self.relabels(node)) return;
        // The chain up to the nearest boxed ancestor.
        var chain: std.ArrayList(LayoutNode) = .empty;
        var at = node;
        var ancestor: Index = none;
        while (true) {
            const up = self.reader.parent(at);
            if (up.id == 0) return; // out of every flat tree
            if (self.isHidden(up)) {
                try chain.append(self.scratch, at);
                return self.hide(chain.items, self.hidden.get(up.id).?);
            }
            try chain.append(self.scratch, at);
            if (up.id == self.document.id) {
                // A child of the document with no box: the root element
                // with none (the whole document then), or a comment.
                if (self.tree.root == none) return error.Whole;
                return;
            }
            if (self.tree.of(up)) |boxed| {
                if (!try self.stands(boxed)) return;
                ancestor = boxed;
                break;
            }
            at = up;
        }
        const boxed = self.tree.get(ancestor);
        // None yet in a container that waits for its size.
        if (boxed.more.waits) return;
        // A replaced element's children, a hidden content's: no box.
        if (self.skipsAll(ancestor) or self.isSkipped(boxed.style, chain.items[chain.items.len - 1])) return self.hide(chain.items, boxed.node.id);
        // From the top: the chain's elements under the boxed ancestor.
        var k = chain.items.len;
        while (k > 0) {
            k -= 1;
            const link = chain.items[k];
            const last = k == 0;
            switch (self.reader.kind(link)) {
                .text => {
                    if (!last) return;
                    // Its data: a box when it has any.
                    if (reason != .text and reason != .tree) return;
                    return self.regenerateOnce(ancestor);
                },
                .element => {
                    // The node itself, which the level was made with - or as
                    // none of it: where no value that a layout reads of it is
                    // another one, no box of the level is, as for a node with
                    // a box (`check`). A theme gives the slots of every
                    // component another colour (GitHub #1121). Blink makes
                    // layout objects again only where
                    // ComputedStyle::NeedsReattachLayoutTree says so
                    // (Element::RecalcOwnStyle), WebKit for
                    // Style::Change::Renderer (RenderTreeUpdater::
                    // updateElementRenderer) and Gecko for a change hint that
                    // reconstructs frames; none of them for a colour. What is
                    // above it was asked first: below display: none nothing
                    // is read.
                    const moved = try self.unboxedMoved(link);
                    if (last and reason == .style and !moved) {
                        self.rechecks.skipped += 1;
                        return;
                    }
                    const style = (try self.builder.styleOf(link)) orelse return;
                    // A box it makes now takes it.
                    try self.keepFor(link, style);
                    switch (style.display.box) {
                        .none => {
                            try self.hide(chain.items[0 .. k + 1], 0);
                            // None now, display: contents before: its
                            // children's boxes go. They are in the level it
                            // was generated into, which the entry kept for it
                            // names (`Tree.contents`) - a child removed in this
                            // batch is no longer among its children, and
                            // still has its box there (GitHub #606). One with
                            // no entry has made none for them, and where that
                            // level has no box now, they went with it.
                            if (!last) return;
                            const entry = self.tree.contents.fetchSwapRemove(link.id) orelse return;
                            const level = self.tree.of(.{ .id = entry.value.level }) orelse return;
                            return self.regenerateLevel(level, true);
                        },
                        .contents => {
                            if (last) {
                                // Its children are the ancestor's level: a
                                // child list or a style its text inherits.
                                if (reason == .tree) return self.regenerateOnce(ancestor);
                                return self.regenerateLevel(ancestor, true);
                            }
                            if (self.isSkipped(style, chain.items[k - 1])) return self.hide(chain.items[0..k], 0);
                        },
                        // It makes a box now.
                        else => return self.regenerateLevel(ancestor, true),
                    }
                },
                else => return self.regenerateLevel(ancestor, true),
            }
        }
    }

    /// `nodes` have no box, nor has anything in them, for `by` (`Pass.hidden`).
    fn hide(self: *Pass, nodes: []const LayoutNode, by: u64) Error!void {
        for (nodes) |node| try self.hidden.put(self.scratch, node.id, by);
    }

    /// Whether `node` was found to be `hidden`, and is. What the source says of a
    /// style it says for all of the pass; a box may take another style by a report
    /// that is read after that, as of a details element that is open now.
    fn isHidden(self: *const Pass, node: LayoutNode) bool {
        const by = self.hidden.get(node.id) orelse return false;
        if (by == 0) return true;
        const index = self.tree.of(.{ .id = by }) orelse return false;
        const style = self.tree.get(index).style;
        return self.skipsAll(index) or (style.details and !style.details_open and !self.tree.lays_out_skipped);
    }

    /// Whether nothing that is in the node of box `index` has a box.
    fn skipsAll(self: *const Pass, index: Index) bool {
        const box = self.tree.get(index);
        return box.holdsNoBox() or box.node_kind != .element or self.tree.skips(box.style);
    }

    /// Whether `node` (with no box) is display: contents with boxes up to
    /// its nearest boxed ancestor: its children then have boxes.
    fn producesBoxes(self: *Pass, node: LayoutNode) Error!bool {
        var at = node;
        while (true) {
            if (self.reader.kind(at) != .element or try self.displayOf(at) != .contents) return false;
            const up = self.reader.parent(at);
            if (up.id == 0 or up.id == self.document.id) return false;
            if (self.tree.of(up)) |boxed| return self.tree.get(boxed).node_kind == .element and !self.skipsContents(boxed) and try self.stands(boxed);
            at = up;
        }
    }

    // ------------------------------------------------------------------
    // Style
    // ------------------------------------------------------------------

    /// `style`, `node`'s, and the caller's reference on it, for the box that
    /// the pass makes of `node` next (box_tree.ReadStyles.waiting).
    fn keepFor(self: *Pass, node: LayoutNode, style: *const LayoutStyle) Error!void {
        errdefer self.tree.styles.release(self.allocator, style);
        if (try self.read.waiting.fetchPut(self.scratch, node.id, style)) |was| self.tree.styles.release(self.allocator, was.value);
    }

    /// Whether a value that a layout reads of `node`, which has no box, is
    /// another one than the boxes around it are made with: asked of the source
    /// once in a pass, before the pass reads the style for whatever else. That
    /// read is an answer, with which the source compares from then on
    /// (LayoutSource.styleChanged), and the node's own report may come after
    /// it: to its child's, `display: none` says that there is nothing to do;
    /// to its own, which was `display: contents`, that its children's boxes go.
    /// Where there are size containers that may be a later round's. And one that the
    /// source had no style of is another one once it has (`Tree.unsaid`).
    fn unboxedMoved(self: *Pass, node: LayoutNode) Error!bool {
        const asked = try self.unboxed.getOrPut(self.scratch, node.id);
        if (!asked.found_existing) {
            const changed = self.reader.styleChanged(node);
            asked.value_ptr.* = changed or self.doc.unboxed_moved.contains(node.id) or (self.tree.unsaid.count() != 0 and self.tree.unsaid.contains(node.id));
            if (changed and self.tree.containers != 0) try self.doc.unboxed_moved.put(self.scratch, node.id, {});
            try self.allKept();
        }
        return asked.value_ptr.*;
    }

    /// What `node`'s display makes: a box, none, or its children's; null where
    /// it has no style.
    fn displayOf(self: *Pass, node: LayoutNode) Error!?platform.LayoutDisplay.Box {
        _ = try self.unboxedMoved(node);
        const style = (try self.builder.styleOf(node)) orelse return null;
        defer self.tree.styles.release(self.allocator, style);
        return style.display.box;
    }

    /// Whether a style change changes what box the element makes, or its
    /// level's anonymous boxes: generated again, not laid out again.
    fn structural(box: *const Box, old: *const LayoutStyle, new: *const LayoutStyle) bool {
        // The sign beside its text is made from its style (box_tree.Builder.signIn), and so is
        // the row with the label of a group of options (`groupIn`).
        if (box.html_role == .alternative or box.html_role == .option_group) return true;
        // In quirks mode it has none where it has both of its sizes.
        if (box.replaced == .image and ((old.width.kind == .auto) != (new.width.kind == .auto) or (old.height.kind == .auto) != (new.height.kind == .auto))) return true;
        if (!std.meta.eql(old.display, new.display)) return true;
        if (old.position != new.position or old.float != new.float or old.top_layer != new.top_layer) return true;
        // (What is laid out again for it is beside it.)
        if (old.float_shape != new.float_shape) return true;
        // (How large its picture is by itself is read when the box is made.)
        if (old.object_view != new.object_view) return true;
        if (old.content_visibility_hidden != new.content_visibility_hidden) return true;
        // What the fixed boxes in it are placed in (box_tree.OutOfFlow).
        if (old.layout_containment != new.layout_containment or old.paint_containment != new.paint_containment) return true;
        if (old.is_picture != new.is_picture or (new.is_picture and !std.meta.eql(old.pictures.?[0].size, new.pictures.?[0].size))) return true;
        if (old.holds_generated != new.holds_generated or old.base_select != new.base_select or old.picker_open != new.picker_open) return true;
        // When its contents are read.
        if (old.size_container != new.size_container) return true;
        // Open or closed; and the block its contents are in is made from its style.
        if (new.details) return true;
        // Which runs of white space have boxes (box_tree's anonymous blocks).
        if (old.white_space_collapse != new.white_space_collapse) return true;
        // Each of its texts has a box of its own style (`Builder.combined`).
        if (old.combines or new.combines) return true;
        if (old.list_style_position != new.list_style_position) return true;
        // The marker of a pseudo-element has its style from this one, and nothing is told of it by itself.
        if (new.display.list_item and (box.node_kind == .before or box.node_kind == .after)) return true;
        // Which pictures it has, and the boxes of those are made from its style (box_tree.Builder.write).
        if (old.picture_count != 0 or new.picture_count != 0) return true;
        return false;
    }

    /// Whether `old` and `new` differ in no more than where a box is seen, what
    /// it holds and what it is painted with: nothing is laid out for that where
    /// nothing positioned is in it.
    fn isLaidOutAs(old: *const LayoutStyle, new: *const LayoutStyle) bool {
        const effects = [_][]const u8{ "holds", "stacks", "blends", "transformed", "preserves_3d", "hides_back", "clip_path" };
        const differ = inline for (effects) |field| {
            if (@field(old, field) != @field(new, field)) break true;
        } else false;
        if (!differ) return false;
        var same = new.*;
        inline for (effects) |field| @field(same, field) = @field(old, field);
        return style_mod.sameStyle(&same, old);
    }

    /// Whether they differ in the insets alone (`top`, `right`, `bottom`, `left`), of which nothing in the box is laid out.
    fn isMovedAlone(old: *const LayoutStyle, new: *const LayoutStyle) bool {
        for (&old.inset, &new.inset) |*was, *now| {
            if (!std.meta.eql(was.*, now.*)) break;
        } else return false;
        var same = new.*;
        same.inset = old.inset;
        return style_mod.sameStyle(&same, old);
    }

    /// What element `index`, whose style is `new` now, says of its place in a formula, and the box in it whose lines run in another way with it.
    noinline fn readFacts(self: *Pass, index: Index, new: *const LayoutStyle) void {
        const tree = self.tree;
        const record = tree.formulaOf(index) orelse return;
        record.facts = self.builder.formulaIn(tree.get(index).node, new) orelse return;
        const own = tree.turnedIn(index);
        if (own != none) if (tree.formulaOf(own)) |inside| {
            inside.facts = record.facts;
        };
    }

    /// The element box `index` takes the kept style `new`, and the caller's
    /// reference on it: its text and anonymous children with it (theirs is its,
    /// or made from its), and it lays out again - its block children too, which
    /// read their parent's direction and display.
    fn restyle(self: *Pass, index: Index, new: *const LayoutStyle) Error!void {
        // (A change that is met with the level that it is in, and not by a report of its own.)
        if (self.tree.hasArranged() and self.tree.isInArranged(index)) {
            self.tree.styles.release(self.allocator, new);
            return error.Whole;
        }
        const tree = self.tree;
        // (Which borders a cell and its table have where those collapse is found again.)
        if (tree.node_styles.count() != 0) tree.useNodeStyle(self.allocator, index);
        const old = tree.get(index).style;
        const on_edge = block.endsOnEdge(tree, index);
        tree.get(index).style = new;
        // (Its texts take their style from it, and are known by the old one.)
        defer tree.styles.release(self.allocator, old);
        try self.restyledPart(index, old, new);
        // (What a text area's lines are made of is more than how wide a text is: white space, hyphens.)
        if (old.fits_contents or new.fits_contents or tree.get(index).replaced == .select and !style_mod.sameText(old, new)) tree.relabel(index);
        // (What it holds no more has its way further up.)
        if (old.holds != new.holds and tree.ways.passes(index) and tree.get(index).parent != none) tree.tellWay(tree.get(index).parent, index);
        const is_moved = isMovedAlone(old, new);
        // (An inset says nothing of a box that is not positioned: CSS Position 3 3.1.)
        const moves_only = if (is_moved) new.position == .static else isLaidOutAs(old, new);
        try self.restyleLevel(index, old, new, !moves_only and !is_moved);
        if (old.z_index != new.z_index or old.z_index_auto != new.z_index_auto or old.stacks != new.stacks or old.holds != new.holds or old.order != new.order or old.display.inner != new.display.inner) self.paint_order_stale = true;
        if (new.clip_path) tree.has_clip_paths = true;
        if (new.blends) tree.any_blends = true;
        try tree.hearColumns(self.allocator, index, new);
        // (Its attributes' lengths are by its font.)
        if (new.display.inner.isNoFlow()) self.readFacts(index, new);
        if (columns.asksFor(old)) tree.containers_moved = true;
        if (old.transformed or new.transformed) {
            // Where it is seen, what is around it reaches (fragments.extent).
            tree.any_moved = true;
            tree.invalidateOverflow(index);
        }
        const aligns_anew = old.aligns_blocks != new.aligns_blocks or (new.aligns_blocks and old.text_align != new.text_align);
        if (tree.has_turned and turned.saysRoom(old, new)) self.rooms_moved = true;
        if (moves_only) return;
        try self.markLayout(index);
        // An atomic inline's line reads its style besides its size - its
        // vertical-align, its font for sub and super, its overflow for its
        // baseline (inline.alignOf, atomicBaseline): the lines it sits on
        // are laid out again whatever its own layout gives.
        if (tree.get(index).kind == .atomic_inline) {
            const lines = tree.frameOf(index);
            if (lines == none) return error.Whole;
            try self.markLayout(lines);
        }
        // The box that a block is in reads its style too, where it asks for the last
        // line's baseline, as an inline-block does (block.baselineGiven): one that
        // scrolls from now on, or no longer, gives another baseline, and is as large
        // as before with the same lines in it.
        if (on_edge != block.endsOnEdge(tree, index)) {
            const around = tree.frameOf(index);
            if (around != none and tree.get(around).more.asked_inside == .last_line) try self.markLayout(around);
        }
        // A flex container reads of its items' styles how they flex, which is first
        // and where each stands on its line, and of a positioned child's its static
        // position.
        const up = tree.get(index).parent;
        if (up != none and tree.get(up).isItemContainer()) try self.markLayout(up);
        // So a table does of its parts' how wide and how high they are to be.
        if (tree.get(index).part().isInTable()) if (tree.tableOf(index)) |around| try self.markLayout(around);
        // (What is in it has the room that it had, unless its own layout gives it another: two insets may say how large an absolutely positioned one is.)
        if (is_moved) return;
        if (tree.get(index).isFrame()) return self.layOutBlocksOf(index);
        // An inline box places no block, but it says where in the room beside them those in it stand (`block.alignedBeside`); and a table of nobody's in
        // it places some, whose style is made from this one (`restyleLevel`).
        // (So does the box of nobody around what a details holds that has no box itself: with it, for nobody comes to what is in one that is as before.)
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.isFrame() and (aligns_anew or c.isWrapper())) try self.marks(child);
            if (c.isWrapper()) try self.layOutBlocksOf(child);
        }
    }

    /// What box `index` is told of its table where it is one or a part of one: `restyle`.
    fn restyledPart(self: *Pass, index: Index, old: *const LayoutStyle, new: *const LayoutStyle) Error!void {
        const tree = self.tree;
        switch (tree.get(index).part()) {
            .none => return,
            .table => if (old.border_collapse != new.border_collapse) try tree.collapsing.put(self.allocator, index, true),
            .column, .column_group => if (new.visibility == .collapse) {
                tree.hides_columns = true;
            },
            else => {},
        }
        tree.collapseAgain(index);
    }

    /// The boxes that `index`'s contents are laid out in read its style: each
    /// lays out again, one in an inline box too.
    fn layOutBlocksOf(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.isFrame()) try self.marks(child);
            if (c.kind == .inline_box or c.isWrapper()) try self.layOutBlocksOf(child);
        }
    }

    /// The boxes of `index`'s level that hold `old` (its text) or are made
    /// from it (its anonymous blocks): `new`, or made from it. `lays_out`: these are laid out again, as `index` is. (One that was marked with nobody told of
    /// it would answer from its last layout for the boxes around it: `markAround` ends at what is marked.)
    fn restyleLevel(self: *Pass, index: Index, old: *const LayoutStyle, new: *const LayoutStyle, lays_out: bool) Error!void {
        const tree = self.tree;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.kind == .text and c.style == old) {
                tree.styles.retain(new);
                c.style = new;
                tree.styles.release(self.allocator, old);
            } else if (c.isWrapper() and (c.kind == .anonymous_block or c.part() != .none)) {
                const has_collapsed = tree.node_styles.count() != 0;
                if (has_collapsed) tree.useNodeStyle(self.allocator, child);
                const was = tree.get(child).style;
                var value = box_tree.anonymousStyle(new);
                value.display = was.display;
                // (Of a box that is wider now, or in another place, it inherits what it had. Which borders it has where those collapse is found again.)
                if (has_collapsed or !style_mod.sameStyle(&value, was)) {
                    const anonymous = try tree.styles.intern(self.allocator, &value);
                    tree.get(child).style = anonymous;
                    defer tree.styles.release(self.allocator, was);
                    try self.restyledPart(child, was, anonymous);
                }
                if (lays_out) try self.marks(child);
                try self.restyleLevel(child, old, new, lays_out);
            }
        }
    }

    // ------------------------------------------------------------------
    // Generating boxes again
    // ------------------------------------------------------------------

    /// Generate the level of `index`, the box its node has now, again for a
    /// report of what the source lists there - a child list, a text's data -
    /// unless this pass has generated it already, for another report (GitHub
    /// #821).
    ///
    /// The source does not change while a pass runs, and each such report
    /// reads it as it is now: the second one about a node would make the
    /// level the first one made. What a pass finds out about a child after
    /// that generates the level again by itself: a style report whose box is
    /// another kind now (`regenerate`), a child whose own level moved its
    /// kind (the end of `regenerateLevel`). And a node whose own box is made
    /// again later takes its children from the source with it, so the level
    /// of its new box is as new as the marked one was.
    ///
    /// A list of 1,000 rows cleared and filled again is 2,000 reports: its
    /// level was generated 2,000 times, and the pass's arena held each,
    /// 200 MB. The three engines mark at the change and read the mark once.
    /// Blink: Element::RebuildChildrenLayoutTrees, one walk of a container's
    /// children however many need a reattach. WebKit: RenderTreeUpdater,
    /// one walk of a parent's children under an update root. Gecko: lazy
    /// frame construction, NODE_DESCENDANTS_NEED_FRAMES on the parent, its
    /// children walked once by the next restyle.
    fn regenerateOnce(self: *Pass, index: Index) Error!void {
        if (self.generated.contains(self.tree.get(index).node.id)) return;
        try self.regenerateLevel(index, true);
    }

    /// Generate `index`'s box again: its level, `index` not linked again.
    fn regenerate(self: *Pass, index: Index) Error!void {
        if (index == self.tree.root) return error.Whole;
        const parent = self.levelParent(index);
        if (parent == none) return error.Whole;
        try self.remade.put(self.scratch, self.tree.get(index).node);
        try self.regenerateLevel(parent, true);
    }

    /// The reports still to be read of the boxes of `index`'s level, read now,
    /// before it is generated: those that are another box now are `remade` with
    /// it. A batch can change many children of one parent - a list hidden row
    /// by row, sorted and filtered - and its level is generated once for all of
    /// them (GitHub #824; `regenerateOnce` for the child lists alone). The
    /// engines walk a parent's children once too, each child's changed style on
    /// it already (`regenerateOnce` says where).
    fn readLevel(self: *Pass, index: Index) Error!void {
        const tree = self.tree;
        try self.noteChanges();
        if (self.restyled.count() + self.attributed.count() < 2) return;
        // By their nodes: what one of them has to do here may generate a level
        // again, this one too.
        var changed: std.ArrayList(LayoutNode) = .empty;
        var it = tree.boxesOf(index);
        while (it.next()) |child| if (self.unread(child) and self.lists(index, child)) try changed.append(self.scratch, tree.get(child).node);
        for (changed.items) |node| if (try self.changedKind(node)) try self.remade.put(self.scratch, node);
    }

    /// The boxes of `index`'s level that are not offered to the new one, a child list having changed: those whose node is in no flat tree now,
    /// which no level lists, and those whose node is in another element that is to be made without them.
    ///
    /// One that went into an element of this level may have its box there (`Builder.takeOffered`): an element that is put around what was
    /// there. Nobody says that it has another style. That its old parent's children may have one is said of those that are there by now, and
    /// of what comes into an element that was in no document the layout is not told (protocol 6.9 invalidateLayout): so its style is read here,
    /// as one is that changed.
    ///
    /// (A question to the source for every child, so asked only where one can have left: one row hidden among a thousand paid a fifth more for it.)
    noinline fn goneFrom(self: *Pass, index: Index) Error!std.AutoHashMapUnmanaged(Index, void) {
        const tree = self.tree;
        const node = tree.get(index).node;
        const leaves_none = self.leavesNone();
        var gone: std.AutoHashMapUnmanaged(Index, void) = .empty;
        var moved: std.ArrayList(LayoutNode) = .empty;
        var it = tree.boxesOf(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (c.node_kind != .element or self.stale(child)) continue;
            const parent = self.reader.parent(c.node);
            if (parent.id == node.id) continue;
            if (parent.id == 0 or (leaves_none and !self.lists(index, child))) {
                try gone.put(self.scratch, child, {});
            } else if (!self.checked.contains(c.node.id)) try moved.append(self.scratch, c.node);
        }
        // By their nodes: what one of them has to do here may make boxes. What went into one that is another box now is made with it.
        var again = true;
        while (again) {
            again = false;
            for (moved.items) |*slot| {
                const other = slot.*;
                if (other.id == 0 or !self.isMadeWith(index, self.reader.parent(other))) continue;
                slot.* = .none;
                const at = tree.of(other) orelse continue;
                if (!try self.checked.add(self.scratch, other.id)) continue;
                const is_another = try self.check(at);
                // (The document's first size container may have come of that: from then on no box that is in its old place has anything read for it, `stands`, nor is it linked again.)
                if (!leaves_none and self.leavesNone()) {
                    if (is_another) try self.remade.put(self.scratch, other);
                    return self.goneFrom(index);
                }
                if (!is_another) continue;
                try self.remade.put(self.scratch, other);
                again = true;
            }
        }
        return gone;
    }

    /// Whether the children of `node` are made with the level of box `index`, and offered its old boxes: it has no box yet, or one around it there is
    /// another one now. Any other element's level is generated by its own report, and makes a new box of what came into it.
    fn isMadeWith(self: *Pass, index: Index, node: LayoutNode) bool {
        const tree = self.tree;
        var at = tree.of(node) orelse return true;
        while (at != none and at != index) : (at = tree.get(at).parent) if (self.remade.nodes.contains(tree.get(at).node.id)) return true;
        return false;
    }

    /// Whether the node of `child`, a box of `index`'s level, is in that level
    /// still. One that the batch put elsewhere is read there, by its own
    /// report, and its box here goes with the level's old ones.
    fn lists(self: *Pass, index: Index, child: Index) bool {
        return !self.lists_moved or self.levelNow(self.tree.get(child).node, self.tree.get(index).isDrawing()) == index;
    }

    /// `restyled` and `attributed`, of the reports there are by now.
    fn noteChanges(self: *Pass) Error!void {
        try self.allKept();
        for (self.doc.reports.items[self.noted..]) |report| switch (report.reason) {
            .style => try self.restyled.put(self.scratch, report.node.id, {}),
            .attribute => try self.attributed.put(self.scratch, report.node.id, {}),
            else => {},
        };
        self.noted = self.doc.reports.items.len;
    }

    /// Whether a report still to be read may make another box of `index`.
    fn unread(self: *Pass, index: Index) bool {
        const box = self.tree.get(index);
        if (box.node.id == 0 or box.node_kind == .text) return false;
        if (self.restyled.contains(box.node.id) and !self.checked.contains(box.node.id)) return true;
        return box.flags.reads_attributes and self.attributed.contains(box.node.id) and !self.attributes_read.contains(box.node.id);
    }

    /// What `node`'s reports still to be read say, read now: whether its box is
    /// another one. Theirs find it done.
    fn changedKind(self: *Pass, node: LayoutNode) Error!bool {
        const index = self.tree.of(node) orelse return false;
        var another = false;
        if (self.tree.get(index).flags.reads_attributes and self.attributed.contains(node.id)) {
            const read = try self.attributes_read.getOrPut(self.scratch, node.id);
            if (!read.found_existing) another = try self.anotherByAttributes(index);
        }
        if (!self.restyled.contains(node.id)) return another;
        if (!try self.checked.add(self.scratch, node.id)) return another;
        return try self.check(index) or another;
    }

    /// Generate the children of element (or pseudo-element) box `index`
    /// again from the source: the element boxes it had linked again as they
    /// are when `reuse` (but the `remade`), every other box made again, the old
    /// ones freed; then its anonymous blocks, and `index` laid out again.
    fn regenerateLevel(self: *Pass, index: Index, reuse: bool) Error!void {
        const tree = self.tree;
        const allocator = self.allocator;
        if (tree.hasArranged()) try self.meetsArranged(index);
        self.paint_order_stale = true;
        // A box whose node has another now (`stale`): it stands where its
        // node was, and the report of the node's leaving frees it -
        // generating its level from the source would give the node's
        // children a second box each, and the box map would follow them
        // into a subtree about to go. A removal read alone reaches one: the
        // removed child's box is under a node an insertion read before it
        // gave a new box (the node moved into the inserted subtree).
        if (self.stale(index) or !try self.stands(index)) return;
        // It is made when the source knows how large the container is; and that of a column
        // never is.
        if (tree.get(index).more.waits or tree.get(index).isBarren()) return;
        // (What a drawing holds is asked for once, at the end: `readDrawings`.)
        if (tree.get(index).html_role == .option) {
            if (try self.readLabel(index)) try self.regenerate(index);
            return;
        }
        if (tree.get(index).isChildless() and !(self.reads_drawings and tree.get(index).isDrawing())) return self.relabel(index);
        self.rooms_moved = true;
        const node = tree.get(index).node;
        // What is in a turned box is by the element's own style, which is read for it here: another one makes the element's box again too.
        if (tree.turnedIn(index) != none and try self.checked.add(self.scratch, node.id) and try self.check(index)) return self.regenerate(index);
        try self.readLevel(index);
        const can_reuse = reuse and tree.get(index).node_kind == .element and !hasPicker(tree.get(index));
        const gone = if (can_reuse and self.lists_moved) try self.goneFrom(index) else std.AutoHashMapUnmanaged(Index, void).empty;
        // What one of its reports did gave its node another box, whose level is
        // the source's now, or none.
        if (tree.of(node) != index) return;
        // A copy: boxes added below may move the list.
        const box = tree.get(index).*;
        const style = tree.nodeStyle(index);
        const level_space = tree.spaceOf(tree.insideOf(index));
        // The level's old boxes, those of nobody around them taken apart.
        var old: std.ArrayList(Index) = .empty;
        var wrappers: std.ArrayList(Index) = .empty;
        {
            var it = tree.boxesOf(index);
            while (it.next()) |child| try old.append(self.scratch, child);
            try self.wrappersIn(index, &wrappers);
        }
        // Element boxes linked again where they are wanted, with their old
        // parents (a box whose parent changes lays out again); the others go.
        var offered: box_tree.Offered = .{ .level = index, .has_fixed = tree.has_fixed };
        var dropped: std.ArrayList(Index) = .empty;
        for (old.items) |child| {
            const c = tree.get(child);
            const kept = kept: {
                // A box whose node has a newer one (`stale`) is never linked
                // again: the newer box was generated from the source as it is
                // now, and linking the old one would leave the map on the newer
                // box, freed with the subtree it is in (GitHub #606). The source
                // can ask for it: a node moved out of a display: contents child
                // of this level into an element this level makes again keeps its
                // last box here, while a report read earlier gave it a new one in
                // that element - and the builder offers this level's boxes to
                // the new element's children too. A node is in a second level
                // only where it moved from one to the other - or did in an earlier round,
                // which did not read this drawing (`readDrawings`).
                if (self.lists_moved or box.isDrawing()) {
                    if (self.stale(child)) break :kept false;
                } else if (builtin.mode == .debug and self.stale(child)) std.debug.panic("html_layout: a node is in two levels, and no child list changed", .{});
                // Nor one that is another box now.
                if (self.remade.take(c.node)) break :kept false;
                if (!can_reuse or c.node_kind != .element) break :kept false;
                // Nor one whose node is none of the level's now.
                break :kept !gone.contains(child);
            };
            if (kept) {
                try offered.entries.append(self.scratch, .{ .node = c.node.id, .box = child, .parent = c.parent, .around = .of(tree.get(c.parent)), .deeper = self.countedBetween(index, c.parent), .held = offered.has_fixed and offered.held_before.of(tree, c.parent) });
            } else try dropped.append(self.scratch, child);
        }
        for (wrappers.items) |wrapper| {
            tree.get(wrapper).first_child = none;
            tree.get(wrapper).last_child = none;
        }
        for (old.items) |child| tree.get(child).next_sibling = none;
        for (wrappers.items) |wrapper| tree.freeSubtree(allocator, wrapper);
        tree.get(index).first_child = none;
        tree.get(index).last_child = none;
        // What was not offered goes before the new boxes are made, which take
        // its slots: a list filled anew would hold its old boxes and its new
        // ones at once, in a box list that never shrinks (GitHub #821) - 1.4
        // MB for good in a page of 1,000 rows. A whole layout clears first
        // too.
        for (dropped.items) |child| tree.freeSubtree(allocator, child);
        // The new level.
        var builder = self.builder;
        // (What it left out is asked for again: `readDrawings`.)
        defer self.builder.unreached = builder.unreached;
        builder.begin(index);
        builder.level_space = level_space;
        builder.offered = if (can_reuse) &offered else null;
        const turns = style.writing_mode != .horizontal_tb and !tree.skips(style) and box_tree.Builder.turnsInside(style, box.html_role, box.replaced);
        if (turns) {
            const own = (try builder.styleOf(node)) orelse return error.Whole;
            defer tree.styles.release(allocator, own);
            _ = try builder.turnedInside(index, own);
        }
        // (Its ::marker says it again, if it has one.)
        _ = try tree.setMarker(allocator, index, null);
        if (box.node_kind == .element) {
            if (tree.skips(style)) {
                // No children.
            } else if (turns) {
                try builder.turnedChildren(tree.get(index).first_child, node);
            } else if (hasPicker(&box)) {
                try builder.selectChildren(index, node, style);
            } else if (box.isDrawing()) {
                try builder.foreignIn(index, node, style);
            } else if (box.html_role == .option_group) {
                try builder.groupIn(index, node, style);
            } else {
                try builder.childrenOf(index, node, style);
            }
        } else if (box.node_kind.isWritten()) {
            try builder.write(index);
        }
        // The boxes offered and not linked again - their nodes have another
        // place now - freed with their subtrees.
        for (offered.entries.items) |entry| if (!entry.linked) tree.freeSubtree(allocator, entry.box);
        // The new boxes' own levels first, then this one's.
        if (can_reuse) {
            for (offered.made.items) |child| try builder.fixup(child);
            var inner = std.mem.reverseIterator(offered.inner.items);
            while (inner.next()) |box_of_contents| try builder.fixupLevel(box_of_contents);
        } else {
            var it = tree.children(index);
            while (it.next()) |child| try builder.fixup(child);
        }
        try builder.fixupLevel(index);
        self.standing.clearRetainingCapacity();
        try self.generated.put(self.scratch, node.id, {});
        // A linked box in another parent (a new anonymous block, or none
        // now) reads another parent: laid out again, and with an inline box the
        // blocks in it, whose container is another one now. So it is for one that
        // was in an anonymous block, whatever its parent's index says: the old
        // anonymous blocks are gone, and a new box may have the place of one -
        // which any other box reads as it read that one, or it lays out again.
        for (offered.entries.items) |entry| {
            if (!entry.linked) continue;
            const linked = tree.get(entry.box);
            const moved = linked.parent != entry.parent or
                entry.parent != index and !std.meta.eql(entry.around, box_tree.Offered.Around.of(tree.get(linked.parent)));
            if (moved) {
                tree.putElsewhere(self.allocator, entry.box);
                try self.marks(entry.box);
            }
            if (tree.node_styles.count() != 0 and linked.part().isInTable()) tree.parts_moved = true;
            if (linked.kind == .inline_box and (moved or entry.parent != index)) try self.layOutBlocksOf(entry.box);
        }
        tree.collapseAgain(index);
        try self.markLayout(index);
    }

    /// Every box of nobody in `index`'s level, those in one another too.
    fn wrappersIn(self: *Pass, index: Index, out: *std.ArrayList(Index)) Error!void {
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.tree.get(child).isWrapper()) {
            try out.append(self.scratch, child);
            try self.wrappersIn(child, out);
        };
    }

    /// How many boxes that `max_depth` counts are around what is in `parent`, up to `index`.
    fn countedBetween(self: *const Pass, index: Index, parent: Index) u8 {
        var count: u8 = 0;
        var at = parent;
        while (at != index) : (at = self.tree.get(at).parent) count += @intFromBool(self.tree.get(at).isCounted());
        return count;
    }

    // ------------------------------------------------------------------
    // Laying out
    // ------------------------------------------------------------------

    /// Lay the marked boxes out, deepest first, each walking up while its
    /// outcome changed (`climb`). A box whose width comes from its content's
    /// (shrink-to-fit) above a marked one is laid out too: the change may
    /// change its width with no size below changing. So is a flex item that was
    /// measured as high as its contents, with something in it that has a percentage
    /// of the height it got (`flex.isMeasuredOtherwise`).
    fn layOutRoots(self: *Pass) Error!void {
        const tree = self.tree;
        const has_items = tree.items.items.len != 0;
        var r: usize = 0;
        while (r < self.roots.items.len) : (r += 1) {
            const root = self.roots.items[r];
            // (It may have such a percentage since now.)
            if (has_items and tree.get(root).kind != .text) block.readsHeight(&self.ctx, root);
            var at = tree.get(root).parent;
            // What the items around it answered is old, and not only once it is climbed from: a
            // change that is deeper in the tree may have their container laid out before that.
            if (at != none) tree.outdateAround(at);
            // How long the lines of a turned box are is by what is in it, and asked in the layout of the box around it (turned.zig).
            var is_turned_so = tree.get(root).html_role == .turned;
            while (at != none) : (at = tree.get(at).parent) {
                // (A table hears of what is in a cell from that: `table.answersAsBefore`. Where a column
                // ends is of all that is in it: columns.zig.)
                const by_contents = (tree.get(at).flags.shrink or is_turned_so) and tree.get(at).part() != .table;
                is_turned_so = tree.get(at).html_role == .turned;
                // (So is a list box, of the highest row that is in it, however deep: list_box.zig.)
                if (by_contents or tree.get(at).html_role == .list_box or (has_items and flex.isMeasuredOtherwise(tree, at)) or (tree.has_columns and tree.columns.contains(at)) or
                    // (The tracks of a grid may be of what is in a subgrid in it.)
                    (tree.subgrids.count() != 0 and tree.get(at).isGridContainer())) try self.markLayout(at);
            }
        }
        var order: std.ArrayList(Root) = .empty;
        for (self.roots.items) |root| {
            var depth: u32 = 0;
            var by_contents = false;
            var at = tree.get(root).parent;
            while (at != none) : (at = tree.get(at).parent) {
                depth += 1;
                by_contents = by_contents or tree.get(at).flags.shrink;
            }
            try order.append(self.scratch, .{ .depth = depth, .box = root, .by_contents = by_contents });
        }
        sorting.stable(Root, order.items, {}, struct {
            fn deeperFirst(_: void, a: Root, b: Root) bool {
                if (a.depth != b.depth) return a.depth > b.depth;
                return a.box < b.box;
            }
        }.deeperFirst);
        for (order.items, 1..) |root, next| {
            if (!tree.get(root.box).flags.needs_layout) continue;
            self.ctx.widths_follow = root.by_contents;
            try self.climb(root.box, order.items[next..]);
        }
        self.ctx.widths_follow = false;
        // (Nobody asked these since, and what is in them moved nothing around it.)
        for (self.around.keys()) |index| tree.get(index).flags.needs_layout = false;
    }

    /// A box is laid out next that is around the one that was climbed from, and some of `waiting`
    /// may be in it, which nobody climbed from yet. The boxes around those are not as they were:
    /// one that is asked twice would answer from its last layout first, and then lay out what is
    /// new in it - and nobody climbs from what is laid out, so the first answer stood. Blink and
    /// WebKit mark so for every change, up to the root (LayoutObject::MarkContainerChainForLayout,
    /// RenderObject::markContainingBlocksForLayout). Here it is for what is still to come when a
    /// climb goes on: what came before moved nothing around it. (Nor does what is in a
    /// positioned box, which is placed after them all. But one in columns has its place before
    /// these have their height, which is of it: columns.zig `takePlaced`.)
    noinline fn markAround(self: *Pass, waiting: []const Root) Error!void {
        const tree = self.tree;
        for (waiting) |root| {
            if (!tree.get(root.box).flags.needs_layout) continue;
            var at = root.box;
            while (!tree.get(at).out_of_flow.isPositioned()) {
                at = tree.frameOf(at);
                // (Around one that is marked they are too, or will be: it waits itself.)
                if (at == none or tree.get(at).flags.needs_layout) break;
                if (tree.get(at).out_of_flow.isPositioned() and (!tree.has_columns or columns.containerAround(tree, at) == none)) break;
                try self.marks(at);
                try self.around.put(self.scratch, at, {});
            }
        }
    }

    /// A climb marks box `index`: where it is not laid out before this ends, that is still to come.
    fn markClimbed(self: *Pass, index: Index) Error!void {
        try self.marks(index);
        if (self.around.count() != 0) _ = self.around.swapRemove(index);
    }

    /// The box of the first body in box `around`, or in one of nobody there: of an inline body, or one beside a text.
    fn firstBody(tree: *const Tree, around: Index) Index {
        var it = tree.children(around);
        while (it.next()) |child| {
            const box = tree.get(child);
            if (box.html_role == .body) return child;
            if (box.node.id != 0 or box.first_child == none) continue;
            const inside = firstBody(tree, child);
            if (inside != none) return inside;
        }
        return none;
    }

    /// The viewport may have the overflow of another body than before, or of none: the
    /// root element's style says so, and which body is the first one. A body whose overflow
    /// it had or has holds its margins and its floats now where it did not, or the other way
    /// around (block.establishesBfc).
    fn markBodies(self: *Pass) Error!void {
        const tree = self.tree;
        // (The page was laid out with nothing in it in the round before: its root element has no box.)
        if (tree.root == none) return;
        const root = tree.get(tree.root).node;
        if (tree.get(tree.root).html_role == .root and (self.root_changed or self.generated.contains(root.id))) tree.body = self.reader.bodyAmong(try self.reader.children(root));
        // How the lines of the page run may be by another body now.
        const first = firstBody(tree, tree.root);
        const node = if (first == none) 0 else tree.get(first).node.id;
        if (tree.has_turned) {
            if (node != tree.lines_of.node) return error.Whole;
            // (The first turned box may have come in this pass, behind the body's new style, which nobody looked at then: `checkPage`.)
            if (first != none) tree.lines_of.body.direction = tree.get(first).style.direction;
        } else {
            tree.lines_of.node = node;
            tree.lines_of.body = if (first == none) .{} else .of(tree.get(first).style);
        }
        if (tree.get(tree.root).style.direction != tree.principalBy(first).direction) return error.Whole;
        const before = tree.viewport_body;
        const now = fragments.bodyOfViewport(tree);
        if (now == before) return;
        tree.viewport_body = now;
        // (The box of the one before may be gone, and its place be another one's.)
        for ([_]Index{ before, now }) |body| {
            if (body != none and !tree.get(body).flags.free and tree.get(body).html_role == .body) try self.markLayout(body);
        }
    }

    /// A box stands across the columns of another container than it did, or of none any more, for what its own style says or that of a box between the two
    /// (`columns.spannedBy`): it is as wide as something else then, and its margins are one with others. So it is laid out again, and what it is in.
    fn markAcross(self: *Pass) Error!void {
        const tree = self.tree;
        var n = tree.across.count();
        while (n != 0) {
            n -= 1;
            const index = tree.across.keys()[n];
            const was = tree.across.values()[n];
            const now = columns.spannedBy(tree, tree.get(index));
            if (tree.get(index).style.column_span) tree.across.values()[n] = now else tree.across.swapRemoveAt(n);
            if (now == was) continue;
            // (Up to both, where one is in the other. The one before may be gone.)
            var ends = @as(u8, @intFromBool(now != none)) + @intFromBool(was != none);
            var at = index;
            while (at != none and ends != 0) : (at = tree.get(at).parent) {
                try self.markLayout(at);
                if (at == now or at == was) ends -= 1;
            }
        }
    }

    /// A multi-column container is in more others than it was, or in fewer: what is in its own columns may be parted there now, or not any more.
    noinline fn markNested(self: *Pass) Error!void {
        const tree = self.tree;
        tree.containers_moved = false;
        for (tree.columns.keys(), tree.columns.values()) |index, *kept| {
            if (columns.countAround(tree, index) != kept.around) try self.markLayout(index);
        }
    }

    /// What is around a table that was laid out may be another box now, or one of another kind: where the percentages of its columns count because of that, or count no more, how wide it is at
    /// the most is asked again, and what is around it up to who asked is laid out again (`table.isByPercent`).
    noinline fn markPercentTables(self: *Pass) Error!void {
        const tree = self.tree;
        for (tree.percent_tables.keys(), tree.percent_tables.values()) |index, *is_inside| {
            if (table.isInContainer(tree, index) == is_inside.*) continue;
            is_inside.* = !is_inside.*;
            try self.markLayout(index);
        }
    }

    /// The lines of a turned box go as far as the boxes around it say, where nothing there is so high for sure (`turned.roomAround`): one of which they say
    /// something else now is laid out again.
    noinline fn markRooms(self: *Pass) Error!void {
        const tree = self.tree;
        for (tree.boxes.items) |*box| {
            if (box.html_role != .turned or box.flags.free) continue;
            const item = tree.itemOf(tree.turnedIn(box.parent)) orelse continue;
            const room = item.measured.available_height;
            if (std.math.isNan(room) or room == turned.roomAround(tree, self.ctx.viewport, box.parent)) continue;
            // (Nobody may ask that again.)
            item.measured.available_height = std.math.nan(f64);
            try self.markLayout(box.parent);
        }
    }

    /// The box `index` lays out again in what it was offered last; while
    /// what it gives the box that placed it changed, that box does too. `waiting`
    /// is climbed from after it.
    fn climb(self: *Pass, start: Index, waiting: []const Root) Error!void {
        const tree = self.tree;
        var x = start;
        while (true) {
            if (x != start and !self.marked_around) {
                self.marked_around = true;
                try self.markAround(waiting);
            }
            const box = tree.get(x);
            try self.markClimbed(x);
            // Positioned: laid out where it is placed (block.layoutPositioned);
            // its size moves nothing in the flow.
            if (box.out_of_flow.isPositioned()) return;
            if (x == tree.root) {
                try block.layoutRoot(&self.ctx);
                return;
            }
            // A part of a table: the cell or the caption is asked what its table asked, as an item is (below), and the table lays out whatever else is one.
            const part = box.part();
            if (part.isInTable()) {
                if ((part == .cell or part == .caption) and try table.answersAsBefore(&self.ctx, x)) {
                    tree.invalidateOverflow(tree.get(x).parent);
                    return;
                }
                x = try self.upTo(x, tree.tableOf(x) orelse return error.Whole);
                continue;
            }
            // Never laid out (a box its parent's layout has not reached):
            // its parent's layout lays it out.
            if (!box.flags.laid_out) {
                x = try self.upTo(x, tree.frameOf(x));
                continue;
            }
            // An item: its container is laid out again where it answers one of the
            // container's questions in another way, and else it is as it was. (Its
            // container has heard the new answers when it asks.)
            if (tree.get(box.parent).isItemContainer() and box.out_of_flow != .legend and tree.get(box.parent).style.display.inner != .math) {
                const container = box.parent;
                if (try flex.answersAsBefore(&self.ctx, x)) {
                    tree.invalidateOverflow(container);
                    return;
                }
                x = container;
                continue;
            }
            // A subgrid whose lines run in another way than those around it, by its turned box: its tracks are those of the grid that it is in, which hands them to it.
            if (box.html_role == .turned and tree.subgridNumber(x) != 0) {
                x = try self.upTo(x, box.parent);
                continue;
            }
            const bfc = block.establishesBfc(tree, box);
            // A float, or a box in a formatting context with floats - one
            // that establishes its own too, whose room is the band beside
            // them (CSS 2 9.5): where the floats are decides it - the
            // context's root lays out. So it does for the lines that a
            // line-clamp container counts.
            if (box.out_of_flow != .no or self.contextIsOne(x)) {
                x = try self.upTo(x, self.contextRoot(box.parent));
                continue;
            }
            const before = Outcome.of(box);
            const said = math.answersOf(tree, x);
            var floats: block.FloatContext = .{};
            defer floats.deinit(self.allocator);
            const cache = box.cache;
            const available: block.Available = .{
                .width = cache.width,
                .height = block.heightAround(box),
                .quirk_height = if (std.math.isNan(cache.quirk_height)) null else cache.quirk_height,
                .floats = if (bfc) null else &floats,
                .baseline = box.more.asked,
                .trims = tree.trimsOf(x),
            };
            const heights_read = tree.heights_read;
            box.flags.needs_layout = true;
            const restricted = self.ctx.restricted;
            if (block.wasPressed(box)) self.ctx.restricted = box.parent;
            defer self.ctx.restricted = restricted;
            // (The paddings in percent of a table or a fieldset whose lines run in another way than those around it are of what the box around it is in, and not of that one: turned.zig `layout`, which
            // says so here.)
            const sides = self.ctx.sides;
            defer self.ctx.sides = sides;
            if (box.html_role == .turned and style_mod.hasPercentSides(box.style)) if (tree.itemOf(x)) |item| {
                self.ctx.sides = .{ .box = x, .of = item.measured.available_width };
            };
            _ = try block.layoutBlockLevel(&self.ctx, x, available, if (box.flags.mode_shrink) .shrink else .normal);
            // Something in it has a percentage of the height of an item around it, which
            // nothing had until now: what is in that was laid out when it was measured, with
            // no height, and is laid out again.
            if (tree.heights_read != heights_read) if (measuredAround(tree, x)) |item| {
                x = try self.upTo(x, item);
                continue;
            };
            // It placed floats in its context, which had none: the context's
            // root lays them out.
            if (floats.count > 0) {
                x = try self.upTo(x, self.contextRoot(tree.get(x).parent));
                continue;
            }
            if (tree.get(x).parent != none) tree.invalidateOverflow(tree.get(x).parent);
            if (Outcome.of(tree.get(x)).eql(before) and math.answersOf(tree, x) == said) return;
            // (What was laid out just now is asked again, and most boxes are laid out for that again: what is in them answers from what it knows. A container
            // of columns answers so itself, for these are filled in each of its layouts.)
            const answers = tree.has_columns and tree.columns.contains(x);
            x = try self.upTo(if (answers) tree.get(x).parent else x, tree.frameOf(x));
        }
    }

    /// The outermost flex item around box `index` that is not as high as it was measured
    /// with something in it that has a percentage of its height (`flex.
    /// isMeasuredOtherwise`).
    noinline fn measuredAround(tree: *const Tree, index: Index) ?Index {
        var found: ?Index = null;
        var at = tree.get(index).parent;
        while (at != none) : (at = tree.get(at).parent) if (flex.isMeasuredOtherwise(tree, at)) {
            found = at;
        };
        return found;
    }

    /// Walk up from `from` to its ancestor `to`, each box on the way marked
    /// to lay out again (Blink's MarkContainerChainForLayout): a box between
    /// them answering from its cache would not reach `from`.
    fn upTo(self: *Pass, from: Index, to: Index) Error!Index {
        if (to == none) return error.Whole;
        const tree = self.tree;
        var at = from;
        while (at != none) : (at = tree.get(at).parent) {
            try self.markClimbed(at);
            if (at == to) return to;
        }
        return error.Whole;
    }

    /// The root of the block formatting context box `index` (or, from its
    /// parent, a float) is in: the nearest box at or above it that
    /// establishes one.
    fn contextRoot(self: *Pass, index: Index) Index {
        const tree = self.tree;
        var at = index;
        while (at != none) : (at = tree.get(at).parent) {
            if (block.establishesBfc(tree, tree.get(at))) return at;
        }
        return none;
    }

    /// Whether the boxes of the formatting context that box `index` is in are laid
    /// out together: it has floats, or is a line-clamp container's.
    fn contextIsOne(self: *Pass, index: Index) bool {
        const tree = self.tree;
        var at = tree.get(index).parent;
        while (at != none) : (at = tree.get(at).parent) {
            const a = tree.get(at);
            if (block.establishesBfc(tree, a)) return a.flags.bfc_floats or a.style.line_clamp != 0;
        }
        return false;
    }
};

/// What a box's layout gives the box that places it: its size, margins,
/// baseline and collapsing margins.
const Outcome = struct {
    width: f64,
    height: f64,
    margin: [4]f64,
    baseline: f64,
    result: box_tree.Result,
    placed_floats: bool,

    fn of(box: *const Box) Outcome {
        return .{ .width = box.width, .height = box.height, .margin = box.margin, .baseline = box.baseline, .result = box.result(), .placed_floats = box.flags.placed_floats };
    }

    fn eql(self: Outcome, other: Outcome) bool {
        if (self.width != other.width or self.height != other.height) return false;
        for (self.margin, other.margin) |a, b| if (a != b) return false;
        const a_nan = std.math.isNan(self.baseline);
        if (a_nan != std.math.isNan(other.baseline)) return false;
        if (!a_nan and self.baseline != other.baseline) return false;
        if (self.placed_floats != other.placed_floats) return false;
        return std.meta.eql(self.result, other.result);
    }
};

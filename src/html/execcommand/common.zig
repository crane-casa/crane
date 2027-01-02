//! The Editing spec's common definitions and assorted common algorithms
//! (specs/w3c/execCommand.md "Common definitions", "Assorted common
//! algorithms", "Allowed children", "Block formatting command definitions").
//!
//! Every definition here reads the DOM through the generated interfaces and
//! the dom hook modules, never an impl (AGENTS.md "The impls boundary").
//! Offsets are UTF-16 code units, as the spec's boundary points are.
//!
//! The spec defines "collapsed line break" and "extraneous line break" by
//! layout (a br's effect on its block's height). Crane has no layout, so
//! those two are the DOM rules Gecko's editor uses for the same questions
//! (editor/libeditor/HTMLEditUtils.cpp): a br is collapsed when it is
//! followed by a block boundary (IsBRElementFollowedByBlockBoundary), and
//! extraneous - Gecko's "unnecessary" br - when it is followed by a block
//! boundary but does not itself follow a line boundary
//! (IsUnnecessaryBRElement). See `isCollapsedLineBreak`.

const std = @import("std");
const runtime = @import("runtime");
const address_map = @import("infra").address_map;
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const webidl = @import("webidl");
const ComputedStyle = @import("css").computed_style.ComputedStyle;
const undo = @import("undo.zig");
const history = @import("html_core").editing.history;

pub const Instance = runtime.Instance;
const DOMString = runtime.DOMString;
const NodeBase = dom.NodeBase;

pub const html_namespace = "http://www.w3.org/1999/xhtml";

/// A boundary point: (node, offset).
pub const Point = struct {
    node: *Instance,
    offset: u32,

    pub fn eql(a: Point, b: Point) bool {
        return a.node == b.node and a.offset == b.offset;
    }
};

/// The state one command action carries: the document and its selection,
/// and whether any step changed the DOM (the input event fires only then,
/// execCommand() step 7).
pub const Edit = struct {
    document: *Instance,
    selection: *Instance,
    allocator: std.mem.Allocator,
    modified: bool = false,
    /// The delete or forwardDelete action built the range it deletes from a
    /// collapsed selection (their steps after step 1): the browser rules for
    /// a user's range (delete.zig rangeKeepsChildBlock) do not apply.
    range_from_caret: bool = false,
    /// The delete or forwardDelete command is running: after a join the
    /// caret goes into the start line's inline content (delete.zig, before
    /// step 41). Commands that replace the selection with content
    /// (insertImage, insertHTML, insertText) keep the spec's caret at the
    /// join: all three browsers insert `<p><b>foo[bar</b><p>baz]quz` +
    /// insertImage outside the b (editing/run/insertimage.html, PPP at
    /// wpt.fyi 2358bd4835; Blink ReplaceSelectionCommand's
    /// PositionAvoidingPrecedingNodes).
    caret_into_joined_line: bool = false,
    /// insertText is applying the overrides to the text it just typed
    /// (insert_text.zig step 15): a <font> the chain makes for one override
    /// is not a wrapper the next background colour goes onto
    /// (inline.zig valueOntoWrapper).
    applying_typing_style: bool = false,
    /// An arena for the values one command produces - effective and
    /// specified command values, recorded overrides and recorded values -
    /// set by root.zig for exactly the command, query or key action and
    /// freed at its end, so the algorithms that hold them need no frees.
    scratch: ?std.mem.Allocator = null,
    /// The undo step this command's primitives record into (undo.zig), or
    /// null: set by root.zig for the commands that record.
    step: ?*history.Step = null,

    /// The scratch arena, or the edit's allocator when none was set (a
    /// caller that sets none frees what it asks for).
    pub fn scratchAllocator(self: *const Edit) std.mem.Allocator {
        return self.scratch orelse self.allocator;
    }

    /// The active range: the selection's range, or null.
    pub fn activeRange(self: *Edit) !?*Instance {
        return dom.selection.rangeOf(self.selection);
    }

    pub fn rangeStart(self: *Edit) !?Point {
        const range = (try self.activeRange()) orelse return null;
        return .{ .node = try interfaces.AbstractRange.get_startContainer(range), .offset = try interfaces.AbstractRange.get_startOffset(range) };
    }

    pub fn rangeEnd(self: *Edit) !?Point {
        const range = (try self.activeRange()) orelse return null;
        return .{ .node = try interfaces.AbstractRange.get_endContainer(range), .offset = try interfaces.AbstractRange.get_endOffset(range) };
    }

    pub fn rangeCollapsed(self: *Edit) !bool {
        const range = (try self.activeRange()) orelse return true;
        return try interfaces.AbstractRange.get_collapsed(range);
    }

    /// Selection.collapse(node, offset).
    pub fn collapse(self: *Edit, node: *Instance, offset: u32) !void {
        try dom.selection.collapse(self.selection, node, offset);
    }

    /// Selection.extend(node, offset).
    pub fn extend(self: *Edit, node: *Instance, offset: u32) !void {
        try dom.selection.extend(self.selection, node, offset);
    }

    pub fn collapseToStart(self: *Edit) !void {
        try dom.selection.collapseTo(self.selection, .start);
    }

    pub fn collapseToEnd(self: *Edit) !void {
        try dom.selection.collapseTo(self.selection, .end);
    }

    // ---- DOM mutation primitives: every change goes through one of these,
    // so `modified` is exact, and each records itself into the command's
    // undo step (undo.zig) - Blink's SimpleEditCommands.

    /// Remove `node` from its parent (no-op without one): RemoveNodeCommand.
    pub fn removeNode(self: *Edit, node: *Instance) !void {
        const p = (try parent(node)) orelse return;
        const next = try nextSibling(node);
        _ = try interfaces.Node.call_removeChild(p, node);
        self.modified = true;
        if (self.step) |step| try undo.recordChild(self.allocator, step, .remove, p, node, next);
    }

    /// Insert `node` into `new_parent` before `reference` (null: append):
    /// InsertNodeBeforeCommand / AppendNodeCommand. A node that has a parent
    /// is removed from it first, and a DocumentFragment inserts its
    /// children, as the DOM's insert does; each is recorded so.
    pub fn insertBefore(self: *Edit, new_parent: *Instance, node: *Instance, reference_in: ?*Instance) !void {
        // DOM pre-insert step 3: a reference that is the node itself means
        // the node's next sibling.
        const reference = if (reference_in != null and reference_in.? == node) try nextSibling(node) else reference_in;
        const step = self.step orelse {
            _ = try interfaces.Node.call_insertBefore(new_parent, node, reference);
            self.modified = true;
            return;
        };
        if (isDocumentFragment(node)) {
            var children: std.ArrayList(*Instance) = .empty;
            defer children.deinit(self.allocator);
            var child = try firstChild(node);
            while (child) |c| : (child = try nextSibling(c)) try children.append(self.allocator, c);
            _ = try interfaces.Node.call_insertBefore(new_parent, node, reference);
            self.modified = true;
            for (children.items) |c| try undo.recordChild(self.allocator, step, .insert, new_parent, c, reference);
            return;
        }
        if (try parent(node)) |old_parent| {
            const old_next = try nextSibling(node);
            _ = try interfaces.Node.call_insertBefore(new_parent, node, reference);
            self.modified = true;
            try undo.recordChild(self.allocator, step, .remove, old_parent, node, old_next);
        } else {
            _ = try interfaces.Node.call_insertBefore(new_parent, node, reference);
            self.modified = true;
        }
        try undo.recordChild(self.allocator, step, .insert, new_parent, node, reference);
    }

    pub fn appendChild(self: *Edit, new_parent: *Instance, node: *Instance) !void {
        try self.insertBefore(new_parent, node, null);
    }

    /// CharacterData.deleteData(offset, count): DeleteFromTextNodeCommand.
    pub fn deleteData(self: *Edit, node: *Instance, offset: u32, count: u32) !void {
        if (count == 0) return;
        const step = self.step orelse {
            try interfaces.CharacterData.call_deleteData(node, offset, count);
            self.modified = true;
            return;
        };
        var deleted = try interfaces.CharacterData.call_substringData(node, offset, count);
        defer deleted.deinit(node.ctx.allocator);
        try interfaces.CharacterData.call_deleteData(node, offset, count);
        self.modified = true;
        try undo.recordText(self.allocator, step, .delete, node, offset, deleted.asSlice());
    }

    /// CharacterData.insertData(offset, data): InsertIntoTextNodeCommand.
    pub fn insertData(self: *Edit, node: *Instance, offset: u32, data: []const u8) !void {
        try interfaces.CharacterData.call_insertData(node, offset, DOMString.initInterned(data));
        self.modified = true;
        if (self.step) |step| try undo.recordText(self.allocator, step, .insert, node, offset, data);
    }

    /// Text.splitText(offset) (DOM "split a Text node"): the new node goes
    /// in after `text` and the data from `offset` on leaves it - recorded as
    /// that insertion and that deletion, in the DOM's order. The new node.
    pub fn splitText(self: *Edit, text: *Instance, offset: u32) !*Instance {
        const p = try parent(text);
        const next = try nextSibling(text);
        const length = try nodeLength(text);
        const count = length -| offset;
        var tail_data: ?DOMString = if (self.step != null and count > 0) try interfaces.CharacterData.call_substringData(text, offset, count) else null;
        defer if (tail_data) |*d| d.deinit(text.ctx.allocator);
        const new_node = try interfaces.Text.call_splitText(text, offset);
        self.modified = true;
        if (self.step) |step| {
            if (p) |parent_node| try undo.recordChild(self.allocator, step, .insert, parent_node, new_node, next);
            if (tail_data) |d| try undo.recordText(self.allocator, step, .delete, text, offset, d.asSlice());
        }
        return new_node;
    }

    /// Range.insertNode(node) on `range` (DOM "insert" into a range), by
    /// the DOM's own steps over this Edit's primitives, so the split and the
    /// insertion are recorded. Callers insert into editable content, where
    /// the steps' validity checks hold (a failing insertBefore still throws).
    pub fn insertNode(self: *Edit, range: *Instance, node: *Instance) !void {
        const start_node = try interfaces.AbstractRange.get_startContainer(range);
        const start_offset = try interfaces.AbstractRange.get_startOffset(range);
        // Step 1: a ProcessingInstruction or Comment start, a parentless Text
        // start, or the node itself.
        if (isCommentOrProcessingInstruction(start_node) or start_node == node or (isText(start_node) and (try parent(start_node)) == null)) return error.HierarchyRequestError;
        // Steps 2-5: the reference node and the parent.
        var reference: ?*Instance = if (isText(start_node)) start_node else try childAt(start_node, start_offset);
        const insert_parent = if (reference) |r| (try parent(r)).? else start_node;
        // Step 7: a Text start is split at the start offset.
        if (isText(start_node)) reference = try self.splitText(start_node, start_offset);
        // Step 8.
        if (reference != null and reference.? == node) reference = try nextSibling(node);
        // Step 9: node leaves its parent.
        const collapsed = try interfaces.AbstractRange.get_collapsed(range);
        if ((try parent(node)) != null) try self.removeNode(node);
        // Steps 10-11: the new offset.
        var new_offset: u32 = if (reference) |r| try indexOf(r) else try childCount(insert_parent);
        new_offset += if (isDocumentFragment(node)) try childCount(node) else 1;
        // Step 12.
        try self.insertBefore(insert_parent, node, reference);
        // Step 13.
        if (collapsed) try interfaces.Range.call_setEnd(range, insert_parent, new_offset);
    }

    /// DOM "extract" a live range (start, end), by the DOM's own steps
    /// over this Edit's primitives (specs/whatwg/dom.md "To extract a live
    /// range"), so every change - the partially selected texts' replaced
    /// data, each contained node's move into the fragment or into a clone of
    /// its partially contained ancestor - is recorded for undo, the moves
    /// into the detached fragment and clones too (redo puts the nodes back
    /// there before the fragment goes into the document). The live ranges
    /// move with the same mutations as Range.extractContents makes; the
    /// caller's own range is not updated (step 15): the editing callers
    /// discard it. The new DocumentFragment.
    pub fn extractContents(self: *Edit, start: Point, end: Point) !*Instance {
        const document = (try interfaces.Node.get_ownerDocument(start.node)) orelse self.document;
        // Step 1.
        const fragment = try interfaces.Document.call_createDocumentFragment(document);
        // Step 2.
        if (start.node == end.node and start.offset == end.offset) return fragment;
        try self.extractInto(fragment, start, end);
        return fragment;
    }

    /// Steps 3-20 of "extract" for (start, end), appending to `fragment`.
    fn extractInto(self: *Edit, fragment: *Instance, start: Point, end: Point) anyerror!void {
        if (start.node == end.node and start.offset == end.offset) return;
        // Step 4: one CharacterData node.
        if (start.node == end.node and isCharacterData(start.node)) {
            const clone = try clonePartOfCharacterData(start.node, start.offset, end.offset - start.offset);
            try self.appendChild(fragment, clone);
            try self.deleteData(start.node, start.offset, end.offset - start.offset);
            return;
        }
        // Step 5.
        const common_ancestor = try commonAncestorOf(start.node, end.node);
        // Steps 6-9: the first and last partially contained children.
        const first_partial = try childHolding(common_ancestor, start.node);
        const last_partial = try childHolding(common_ancestor, end.node);
        // Step 10: contained children.
        var contained: std.ArrayList(*Instance) = .empty;
        defer contained.deinit(self.allocator);
        try self.childrenBetween(
            if (first_partial) |partial| try nextSibling(partial) else try childAt(start.node, start.offset),
            if (last_partial) |partial| partial else try childAt(end.node, end.offset),
            &contained,
        );
        // Step 11.
        for (contained.items) |c| if (isDocumentType(c)) return error.HierarchyRequestError;
        // Steps 12-15 set the caller's range; see extractContents.
        // Steps 16-17.
        if (first_partial) |partial| try self.extractPartial(fragment, partial, start, .after);
        // Step 18.
        for (contained.items) |c| try self.appendChild(fragment, c);
        // Steps 19-20.
        if (last_partial) |partial| try self.extractPartial(fragment, partial, end, .before);
    }

    /// The child of `ancestor` that is, or holds, `node`; null when `node` is
    /// `ancestor`.
    fn childHolding(ancestor: *Instance, node: *Instance) !?*Instance {
        if (node == ancestor) return null;
        var at = node;
        while (try parent(at)) |p| : (at = p) if (p == ancestor) return at;
        return null;
    }

    /// `first` and the siblings after it before `stop` (null: all of them),
    /// at the end of `out`.
    fn childrenBetween(self: *Edit, first: ?*Instance, stop: ?*Instance, out: *std.ArrayList(*Instance)) !void {
        var child = first;
        while (child) |c| : (child = try nextSibling(c)) {
            if (c == stop) return;
            try out.append(self.allocator, c);
        }
    }

    /// Steps 16-17 (`.after`: what `partial` has after `point`) or 19-20
    /// (`.before`: what it has before it), appending to `fragment`.
    ///
    /// Step 17 extracts "subrange" into `partial`'s clone, whose own first
    /// partially contained child is extracted the same way, down to the node of
    /// the point. Here that is a loop down and one back up over a list of the
    /// clones begun, with no frame a level, and in the steps' own order
    /// (GitHub #796): inline elements nest as deep as a page's script makes
    /// them.
    fn extractPartial(self: *Edit, fragment: *Instance, partial: *Instance, point: Point, side: enum { after, before }) anyerror!void {
        // The nodes from the point's up to `partial`.
        var path: std.ArrayList(*Instance) = .empty;
        defer path.deinit(self.allocator);
        try path.append(self.allocator, point.node);
        while (path.items[path.items.len - 1] != partial) try path.append(self.allocator, (try parent(path.items[path.items.len - 1])) orelse return error.InvalidStateError);
        const Begun = struct { clone: *Instance, subfragment: *Instance, generation: u64, contained: usize };
        var begun: std.ArrayList(Begun) = .empty;
        defer {
            // The creator's reference ends here; an undo step that names the
            // emptied fragment holds its own.
            for (begun.items) |level| dom.node_creation.releaseIfUnwrapped(level.subfragment, level.generation);
            begun.deinit(self.allocator);
        }
        // Step 10 of each level: the children its subrange contains.
        var contained: std.ArrayList(*Instance) = .empty;
        defer contained.deinit(self.allocator);
        var into = fragment;
        while (path.pop()) |node| {
            if (isCharacterData(node)) {
                const from = if (side == .after) point.offset else 0;
                const count = if (side == .after) (try nodeLength(node)) - point.offset else point.offset;
                const clone = try clonePartOfCharacterData(node, from, count);
                try self.appendChild(into, clone);
                try self.deleteData(node, from, count);
                break;
            }
            const clone = try cloneNode(node, false);
            try self.appendChild(into, clone);
            const subfragment = try interfaces.Document.call_createDocumentFragment((try interfaces.Node.get_ownerDocument(node)).?);
            const generation = runtime.SlabAllocator.generationOf(subfragment);
            begun.append(self.allocator, .{ .clone = clone, .subfragment = subfragment, .generation = generation, .contained = contained.items.len }) catch |err| {
                dom.node_creation.releaseIfUnwrapped(subfragment, generation);
                return err;
            };
            into = subfragment;
            const held = if (path.items.len != 0) path.items[path.items.len - 1] else null;
            switch (side) {
                .after => try self.childrenBetween(if (held) |child| try nextSibling(child) else try childAt(node, point.offset), null, &contained),
                // They go in before what is under the partial child.
                .before => {
                    try self.childrenBetween(try firstChild(node), if (held) |child| child else try childAt(node, point.offset), &contained);
                    for (contained.items) |c| try self.appendChild(subfragment, c);
                    contained.clearRetainingCapacity();
                },
            }
        }
        while (begun.pop()) |level| {
            defer dom.node_creation.releaseIfUnwrapped(level.subfragment, level.generation);
            for (contained.items[level.contained..]) |c| try self.appendChild(level.subfragment, c);
            contained.shrinkRetainingCapacity(level.contained);
            try self.appendChild(level.clone, level.subfragment);
        }
    }

    /// createElement(name) on the document.
    pub fn createElement(self: *Edit, name: []const u8) !*Instance {
        return try interfaces.Document.call_createElement(self.document, DOMString.initInterned(name), .notPassed());
    }

    /// Where a move of `moved` can change an end of a live range: in it or under it, and in the two parents (dom.range_boundaries).
    fn placesOfMove(ranges: *const dom.document_internals.LiveObjects, moved: *Instance, old_parent: ?*Instance, new_parent: *Instance) dom.range_boundaries.Places {
        const base = dom.instance_bridge.getNodeBase;
        return .of(ranges, &.{ base(new_parent), if (old_parent) |old| base(old) else null }, base(moved));
    }

    /// Move `node` to (new_parent, new_index), preserving ranges ("Assorted
    /// common algorithms"): the live ranges' boundary points follow the
    /// spec's four rules instead of the insert and remove algorithms'.
    pub fn movePreservingRanges(self: *Edit, node: *Instance, new_parent: *Instance, new_index_in: u32) !void {
        var new_index = new_index_in;
        const count = try childCount(new_parent);
        if (new_index > count) new_index = count;
        // Step 1: node, old parent and old index, new parent and new index.
        const old_parent = try parent(node);
        const old_index: u32 = if (old_parent != null) try indexOf(node) else 0;
        // The adjusted points (steps 2-5) of the live ranges that the move can
        // change, then the move, then the points written to those that the list
        // still holds. An end that is in none of the moved node, its old parent
        // and its new one stays where it is, by these steps and by those of the
        // DOM's removal and insertion, and most ranges have only such ends: a
        // page's dropped ones are on the list until they are collected. The list
        // holds its ranges weakly (src/dom/live_range_list.zig): insertBefore
        // can run script and allocate, and a collection's second passes then
        // free the ranges script let go of - so nothing here keeps a range
        // across the move. Walk 1 records each range's values under its
        // address; the address is only ever compared, never dereferenced, once
        // that walk ends. Walk 2 visits the entries the list holds at that
        // moment and writes to the one it is on. Its writes (Range's
        // setStartBoundary / setEndBoundary through dom.range_boundaries)
        // redraw the range's traced edge to its node - an engine call that can
        // allocate and start a collection - so walk 2 runs under a teardown
        // hold (engine.holdTeardowns, as the mutation algorithms' live-range
        // walks do, dom/mutation.zig holdTeardownsFor): what a write lets the
        // collector take is torn down when the hold ends, after the walk,
        // neither the entry being written nor a later one under it; and the
        // list's cursor survives an entry that leaves anyway. The hold spans
        // no script: the writes dispatch nothing and run no microtasks. The
        // slab generation recorded with each address is an identity check
        // against a freed range's slot reused by a new range between the
        // walks - a teardown net, not a proof of liveness: liveness is the
        // list's.
        var adjusted: address_map.AddressHashMapUnmanaged(*Instance, AdjustedRange) = .empty;
        defer adjusted.deinit(self.allocator);
        const ranges = dom.document_internals.liveRanges(self.document);
        const live = dom.range_boundaries.liveRange();
        const places: dom.range_boundaries.Places = if (ranges) |list| placesOfMove(list, node, old_parent, new_parent) else .{};
        if (ranges != null and live != null and !places.isNone()) {
            const reach: Reach = .{ .moved = node, .old_parent = old_parent, .new_parent = new_parent };
            var walk: dom.document_internals.LiveObjects.Walk = undefined;
            ranges.?.beginWalk(&walk);
            defer ranges.?.endWalk(&walk);
            while (places.next(live.?, &walk)) |range| {
                const points = live.?.points(range) orelse continue;
                const start_node = points.start_container orelse continue;
                const end_node = points.end_container orelse continue;
                if (!reach.has(start_node) and !reach.has(end_node)) continue;
                var entry: AdjustedRange = .{
                    .generation = runtime.SlabAllocator.generationOf(range),
                    .start = .{ .node = start_node, .offset = points.start_offset },
                    .end = .{ .node = end_node, .offset = points.end_offset },
                };
                adjustPoint(&entry.start, node, old_parent, old_index, new_parent, new_index);
                adjustPoint(&entry.end, node, old_parent, old_index, new_parent, new_index);
                try adjusted.put(self.allocator, range, entry);
            }
        }
        // The same-parent move: the reference child is read before the
        // removal, as the reference implementation does.
        const reference = try childAt(new_parent, new_index);
        try self.insertBefore(new_parent, node, if (reference == node) try nextSibling(node) else reference);
        if (ranges != null and live != null and adjusted.count() > 0) {
            const hold = engine.holdTeardowns(self.document.ctx);
            defer hold.release();
            var walk: dom.document_internals.LiveObjects.Walk = undefined;
            ranges.?.beginWalk(&walk);
            defer ranges.?.endWalk(&walk);
            // Each has an end in one of the two parents now, or under the moved node still where that had none: the removal took those in it to its place. (A
            // script that ran meanwhile may have put one elsewhere: there it stays.)
            const after = placesOfMove(ranges.?, node, old_parent, new_parent);
            while (after.next(live.?, &walk)) |range| {
                const entry = adjusted.get(range) orelse continue;
                if (runtime.SlabAllocator.generationOf(range) != entry.generation) continue;
                dom.work_counts.add(.ranges_rewritten);
                live.?.set_start(range, entry.start.node, entry.start.offset);
                live.?.set_end(range, entry.end.node, entry.end.offset);
            }
        }
    }

    const AdjustedRange = struct { generation: u64, start: Point, end: Point };

    /// Where an end of a range is that a move can change.
    const Reach = struct {
        moved: *Instance,
        old_parent: ?*Instance,
        new_parent: *Instance,

        fn has(self: *const Reach, node: *Instance) bool {
            if (node == self.new_parent or node == self.moved) return true;
            if (self.old_parent) |old| if (node == old) return true;
            const moved = dom.instance_bridge.getNodeBase(self.moved) orelse return true;
            return moved.firstChild() != null and dom.tree_helpers.isDescendant(moved, dom.instance_bridge.getNodeBase(node) orelse return true);
        }
    };

    fn adjustPoint(point: *Point, moved: *Instance, old_parent: ?*Instance, old_index: u32, new_parent: *Instance, new_index: u32) void {
        // Step 2: a point in the moved node or its descendants moves with it.
        if (point.node == moved) return;
        if (isDescendantOf(point.node, moved)) return;
        // Step 3: a point in new parent past new index shifts right by one.
        if (point.node == new_parent and point.offset > new_index) point.offset += 1;
        // Step 4: a point at or just after the node in old parent follows it.
        if (old_parent != null and point.node == old_parent.? and (point.offset == old_index or point.offset == old_index + 1)) {
            point.node = new_parent;
            point.offset = point.offset + new_index - old_index;
            return;
        }
        // Step 5: a point in old parent past the node shifts left by one.
        if (old_parent != null and point.node == old_parent.? and point.offset > old_index + 1) point.offset -= 1;
    }

    /// "set the tag name" of `element` to `new_name`; the element to use
    /// afterwards.
    pub fn setTagName(self: *Edit, element: *Instance, new_name: []const u8) !*Instance {
        // Step 1: already that HTML element.
        if (try isHtmlElementNamed(element, new_name)) return element;
        // Step 2: no parent.
        const p = (try parent(element)) orelse return element;
        // Steps 3-4: the replacement, inserted before element.
        const replacement = try self.createElement(new_name);
        try self.insertBefore(p, replacement, element);
        // Step 5: copy the attributes in order.
        const attributes = try interfaces.Element.get_attributes(element);
        const attribute_count = try interfaces.NamedNodeMap.get_length(attributes);
        var i: u32 = 0;
        while (i < attribute_count) : (i += 1) {
            const attr = (try interfaces.NamedNodeMap.call_item(attributes, i)) orelse continue;
            var name = try interfaces.Attr.get_name(attr);
            defer name.deinit(element.ctx.allocator);
            var value = try interfaces.Attr.get_value(attr);
            defer value.deinit(element.ctx.allocator);
            try setAttribute(replacement, name.asSlice(), value.asSlice());
            self.modified = true;
        }
        // Step 6: move the children, preserving ranges.
        while (try firstChild(element)) |child| {
            try self.movePreservingRanges(child, replacement, try childCount(replacement));
        }
        // Step 7: remove element.
        try self.removeNode(element);
        return replacement;
    }

    /// "remove extraneous line breaks before" `node`.
    pub fn removeExtraneousLineBreaksBefore(self: *Edit, node: *Instance) !void {
        // Steps 1-2.
        var ref = (try previousSibling(node)) orelse return;
        // Step 3.
        while (try lastChild(ref)) |last| ref = last;
        // Step 4.
        const node_parent = try parent(node);
        while ((try isInvisible(ref)) and !(try isExtraneousLineBreak(ref)) and ref != node_parent) {
            ref = (try previousInTreeOrder(ref)) orelse return;
        }
        // Step 5.
        if ((try isEditable(ref)) and try isExtraneousLineBreak(ref)) try self.removeNode(ref);
    }

    /// "remove extraneous line breaks at the end of" `node`.
    pub fn removeExtraneousLineBreaksAtTheEndOf(self: *Edit, node: *Instance) !void {
        // Steps 1-2.
        var ref = node;
        while (try lastChild(ref)) |last| ref = last;
        // Step 3.
        while ((try isInvisible(ref)) and !(try isExtraneousLineBreak(ref)) and ref != node) {
            ref = (try previousInTreeOrder(ref)) orelse return;
        }
        // Step 4.
        if ((try isEditable(ref)) and try isExtraneousLineBreak(ref)) {
            // Step 4.1: the block ending in <span><br></span> loses the span too.
            while (try parent(ref)) |p| {
                if (!((try isEditable(p)) and try isInvisible(p))) break;
                ref = p;
            }
            // Step 4.2.
            try self.removeNode(ref);
        }
    }

    /// "remove extraneous line breaks from" `node`.
    pub fn removeExtraneousLineBreaksFrom(self: *Edit, node: *Instance) !void {
        try self.removeExtraneousLineBreaksBefore(node);
        try self.removeExtraneousLineBreaksAtTheEndOf(node);
    }
};

/// Element.setAttribute(name, value), recorded into the running editing
/// command's undo step if any (SetNodeAttributeCommand; undo.zig).
pub fn setAttribute(element: *Instance, name: []const u8, value: []const u8) !void {
    var write = try undo.AttributeWrite.begin(element, name);
    errdefer write.abandon();
    try interfaces.Element.call_setAttribute(element, DOMString.initInterned(name), .{ .domstring = DOMString.initInterned(value) });
    try write.end();
}

/// Element.removeAttribute(name), recorded as setAttribute is.
pub fn removeAttribute(element: *Instance, name: []const u8) !void {
    var write = try undo.AttributeWrite.begin(element, name);
    errdefer write.abandon();
    try interfaces.Element.call_removeAttribute(element, DOMString.initInterned(name));
    try write.end();
}

/// Node.cloneNode(deep).
pub fn cloneNode(node: *Instance, deep: bool) !*Instance {
    return try interfaces.Node.call_cloneNode(node, webidl.Opt(bool).passed(deep));
}

// ============================================================================
// Tree reading
// ============================================================================

pub fn nodeType(node: *Instance) !u16 {
    return try interfaces.Node.get_nodeType(node);
}

pub fn isText(node: *Instance) bool {
    const t = nodeType(node) catch return false;
    return t == interfaces.Node.get_TEXT_NODE() or t == interfaces.Node.get_CDATA_SECTION_NODE();
}

pub fn isElement(node: *Instance) bool {
    return (nodeType(node) catch return false) == interfaces.Node.get_ELEMENT_NODE();
}

pub fn isDocument(node: *Instance) bool {
    return (nodeType(node) catch return false) == interfaces.Node.get_DOCUMENT_NODE();
}

/// Whether `node` is a Comment or a ProcessingInstruction.
fn isCommentOrProcessingInstruction(node: *Instance) bool {
    const t = nodeType(node) catch return false;
    return t == interfaces.Node.get_COMMENT_NODE() or t == interfaces.Node.get_PROCESSING_INSTRUCTION_NODE();
}

/// DOM "clone part of a CharacterData node" given `node`, `offset` and
/// `count`: a clone holding that substring of its data.
fn clonePartOfCharacterData(node: *Instance, offset: u32, count: u32) !*Instance {
    const clone = try cloneNode(node, false);
    var data = try interfaces.CharacterData.call_substringData(node, offset, count);
    defer data.deinit(node.ctx.allocator);
    try interfaces.CharacterData.set_data(clone, DOMString.initInterned(data.asSlice()));
    return clone;
}

/// DOM "get the common ancestor": the nearest inclusive ancestor of `a`
/// that is an inclusive ancestor of `b`.
fn commonAncestorOf(a: *Instance, b: *Instance) !*Instance {
    var up_a = a;
    var up_b = b;
    var depth_a = try depthOf(a);
    var depth_b = try depthOf(b);
    while (depth_a > depth_b) : (depth_a -= 1) up_a = (try parent(up_a)).?;
    while (depth_b > depth_a) : (depth_b -= 1) up_b = (try parent(up_b)).?;
    while (up_a != up_b) {
        // Two trees: `a`'s root, as before.
        up_a = (try parent(up_a)) orelse return up_a;
        up_b = (try parent(up_b)) orelse return up_a;
    }
    return up_a;
}

/// How many ancestors `node` has.
fn depthOf(node: *Instance) !usize {
    var depth: usize = 0;
    var current = try parent(node);
    while (current) |c| : (current = try parent(c)) depth += 1;
    return depth;
}

pub fn isDocumentFragment(node: *Instance) bool {
    return (nodeType(node) catch return false) == interfaces.Node.get_DOCUMENT_FRAGMENT_NODE();
}

pub fn isDocumentType(node: *Instance) bool {
    return (nodeType(node) catch return false) == interfaces.Node.get_DOCUMENT_TYPE_NODE();
}

/// Whether the node is a Text, Comment or ProcessingInstruction: its length
/// is its data's.
fn isCharacterData(node: *Instance) bool {
    const t = nodeType(node) catch return false;
    return t == interfaces.Node.get_TEXT_NODE() or t == interfaces.Node.get_CDATA_SECTION_NODE() or
        t == interfaces.Node.get_COMMENT_NODE() or t == interfaces.Node.get_PROCESSING_INSTRUCTION_NODE();
}

pub fn parent(node: *Instance) !?*Instance {
    return try interfaces.Node.get_parentNode(node);
}

pub fn firstChild(node: *Instance) !?*Instance {
    return try interfaces.Node.get_firstChild(node);
}

pub fn lastChild(node: *Instance) !?*Instance {
    return try interfaces.Node.get_lastChild(node);
}

pub fn nextSibling(node: *Instance) !?*Instance {
    return try interfaces.Node.get_nextSibling(node);
}

pub fn previousSibling(node: *Instance) !?*Instance {
    return try interfaces.Node.get_previousSibling(node);
}

pub fn hasChildren(node: *Instance) !bool {
    return (try firstChild(node)) != null;
}

pub fn childCount(node: *Instance) !u32 {
    var count: u32 = 0;
    var child = try firstChild(node);
    while (child) |c| : (child = try nextSibling(c)) count += 1;
    return count;
}

/// The child of `node` with index `index`, or null.
pub fn childAt(node: *Instance, index: u32) !?*Instance {
    var i: u32 = 0;
    var child = try firstChild(node);
    while (child) |c| : (child = try nextSibling(c)) {
        if (i == index) return c;
        i += 1;
    }
    return null;
}

/// The child of `node` with index `index - 1`, or null when index is 0.
pub fn childBefore(node: *Instance, index: u32) !?*Instance {
    if (index == 0) return null;
    return try childAt(node, index - 1);
}

/// The point just before `node` in its parent `p`: (p, index of node).
/// A helper rather than a struct literal because
/// `point = .{ .node = p, .offset = indexOf(point.node) }` writes `.node`
/// into `point` before `.offset` is computed (Zig result locations), so
/// `indexOf` would see the parent.
pub fn pointBefore(node: *Instance, p: *Instance) !Point {
    const index = try indexOf(node);
    return .{ .node = p, .offset = index };
}

/// The point just after `node` in its parent `p`: (p, 1 + index of node).
pub fn pointAfter(node: *Instance, p: *Instance) !Point {
    const index = try indexOf(node);
    return .{ .node = p, .offset = index + 1 };
}

/// The tree index of `node` among its parent's children (0 without a parent).
pub fn indexOf(node: *Instance) !u32 {
    var index: u32 = 0;
    var sibling = try previousSibling(node);
    while (sibling) |s| : (sibling = try previousSibling(s)) index += 1;
    return index;
}

/// DOM "length" of a node: its data's UTF-16 length for character data,
/// zero for a doctype, the number of children otherwise.
pub fn nodeLength(node: *Instance) !u32 {
    if (isCharacterData(node)) return try interfaces.CharacterData.get_length(node);
    if (isDocumentType(node)) return 0;
    return try childCount(node);
}

/// The data of a character data node, OWNED (deinit with its allocator).
pub fn textData(node: *Instance) !DOMString {
    return try interfaces.CharacterData.get_data(node);
}

pub fn isDescendantOf(node: *Instance, ancestor: *Instance) bool {
    var current = parent(node) catch return false;
    while (current) |c| : (current = parent(c) catch return false) {
        if (c == ancestor) return true;
    }
    return false;
}

pub fn isInclusiveDescendantOf(node: *Instance, ancestor: *Instance) bool {
    return node == ancestor or isDescendantOf(node, ancestor);
}

pub fn isAncestorOf(node: *Instance, descendant: *Instance) bool {
    return isDescendantOf(descendant, node);
}

/// The node after `node` in tree order, or null.
pub fn nextInTreeOrder(node: *Instance) !?*Instance {
    if (try firstChild(node)) |child| return child;
    var current: ?*Instance = node;
    while (current) |c| : (current = try parent(c)) {
        if (try nextSibling(c)) |sibling| return sibling;
    }
    return null;
}

/// The node after `node` in tree order within `root`'s subtree, or null:
/// under it first, or `past` everything under it. What a walk of a subtree
/// steps with, so that it needs no frame a level: a page's script makes a tree
/// as deep as it likes (GitHub #796).
pub fn nextWithin(root: *Instance, node: *Instance, way: enum { into, past }) !?*Instance {
    if (way == .into) if (try firstChild(node)) |child| return child;
    var current = node;
    while (current != root) {
        if (try nextSibling(current)) |sibling| return sibling;
        current = (try parent(current)) orelse return null;
    }
    return null;
}

/// The node after `node` in tree order, skipping `node`'s descendants.
pub fn nextSkippingChildren(node: *Instance) !?*Instance {
    var current: ?*Instance = node;
    while (current) |c| : (current = try parent(c)) {
        if (try nextSibling(c)) |sibling| return sibling;
    }
    return null;
}

/// The node before `node` in tree order, or null.
pub fn previousInTreeOrder(node: *Instance) !?*Instance {
    if (try previousSibling(node)) |sibling| {
        var last = sibling;
        while (try lastChild(last)) |child| last = child;
        return last;
    }
    return try parent(node);
}

/// (a) is before (b) in the boundary point order of DOM 5.2.
pub fn pointIsBefore(a: Point, b: Point) !bool {
    return (try comparePoints(a, b)) == .before;
}

pub fn pointIsAfter(a: Point, b: Point) !bool {
    return (try comparePoints(a, b)) == .after;
}

pub const PointOrder = enum { before, equal, after };

/// DOM 5.2 "position of a boundary point relative to another".
pub fn comparePoints(a: Point, b: Point) !PointOrder {
    // Step 2: same node.
    if (a.node == b.node) {
        if (a.offset == b.offset) return .equal;
        return if (a.offset < b.offset) .before else .after;
    }
    // Step 3: node A follows node B: the reverse of B relative to A.
    if (try follows(a.node, b.node)) {
        return switch (try comparePoints(b, a)) {
            .before => .after,
            .after => .before,
            .equal => .equal,
        };
    }
    // Step 4: node A is an ancestor of node B.
    if (isAncestorOf(a.node, b.node)) {
        var child = b.node;
        while ((try parent(child)) != a.node) child = (try parent(child)) orelse break;
        if ((try indexOf(child)) < a.offset) return .after;
    }
    // Step 5.
    return .before;
}

/// Whether `a` follows `b` in tree order (both in one tree).
fn follows(a: *Instance, b: *Instance) !bool {
    const position = try interfaces.Node.call_compareDocumentPosition(b, a);
    return position & interfaces.Node.get_DOCUMENT_POSITION_FOLLOWING() != 0;
}

// ============================================================================
// Names and namespaces
// ============================================================================

/// Whether `node` is an element in the HTML namespace.
pub fn isHtmlElement(node: *Instance) !bool {
    if (!isElement(node)) return false;
    var namespace = try interfaces.Element.get_namespaceURI(node);
    defer if (namespace) |*n| n.deinit(node.ctx.allocator);
    return namespace != null and std.mem.eql(u8, namespace.?.asSlice(), html_namespace);
}

/// Whether `node`'s local name is exactly `name`.
pub fn localNameIs(node: *Instance, name: []const u8) !bool {
    if (!isElement(node)) return false;
    var local = try interfaces.Element.get_localName(node);
    defer local.deinit(node.ctx.allocator);
    return std.mem.eql(u8, local.asSlice(), name);
}

/// Whether `node`'s local name is one of `names`.
pub fn localNameIn(node: *Instance, names: []const []const u8) !bool {
    if (!isElement(node)) return false;
    var local = try interfaces.Element.get_localName(node);
    defer local.deinit(node.ctx.allocator);
    return nameIn(local.asSlice(), names);
}

pub fn nameIn(name: []const u8, names: []const []const u8) bool {
    for (names) |candidate| if (std.mem.eql(u8, name, candidate)) return true;
    return false;
}

/// An HTML element with local name `name`.
pub fn isHtmlElementNamed(node: *Instance, name: []const u8) !bool {
    return (try isHtmlElement(node)) and try localNameIs(node, name);
}

/// An HTML element whose local name is one of `names`.
pub fn isHtmlElementIn(node: *Instance, names: []const []const u8) !bool {
    return (try isHtmlElement(node)) and try localNameIn(node, names);
}

/// `node`'s local name copied into `buffer`, or null when it is not an
/// element or does not fit.
pub fn localNameInto(node: *Instance, buffer: []u8) !?[]const u8 {
    if (!isElement(node)) return null;
    var local = try interfaces.Element.get_localName(node);
    defer local.deinit(node.ctx.allocator);
    const name = local.asSlice();
    if (name.len > buffer.len) return null;
    @memcpy(buffer[0..name.len], name);
    return buffer[0..name.len];
}

/// Element.getAttribute(name), copied into `allocator`; null when absent.
pub fn getAttribute(allocator: std.mem.Allocator, element: *Instance, name: []const u8) !?[]const u8 {
    if (!isElement(element)) return null;
    var value = (try interfaces.Element.call_getAttribute(element, DOMString.initInterned(name))) orelse return null;
    defer value.deinit(element.ctx.allocator);
    return try allocator.dupe(u8, value.asSlice());
}

pub fn hasAttribute(element: *Instance, name: []const u8) !bool {
    if (!isElement(element)) return false;
    return try interfaces.Element.call_hasAttribute(element, DOMString.initInterned(name));
}

/// The names that close a <p>: "prohibited paragraph child name".
pub const prohibited_paragraph_child_names = [_][]const u8{
    "address", "article", "aside", "blockquote", "caption",   "center",     "col",     "colgroup", "dd",    "details",
    "dir",     "div",     "dl",    "dt",         "fieldset",  "figcaption", "figure",  "footer",   "form",  "h1",
    "h2",      "h3",      "h4",    "h5",         "h6",        "header",     "hgroup",  "hr",       "li",    "listing",
    "menu",    "nav",     "ol",    "p",          "plaintext", "pre",        "section", "summary",  "table", "tbody",
    "td",      "tfoot",   "th",    "thead",      "tr",        "ul",         "xmp",
};

pub fn isProhibitedParagraphChild(node: *Instance) !bool {
    return try isHtmlElementIn(node, &prohibited_paragraph_child_names);
}

/// "name of an element with inline contents".
pub const inline_contents_names = [_][]const u8{
    "a",   "abbr", "b",     "bdi",  "bdo",     "cite", "code", "dfn", "em",  "h1",      "h2",      "h3",
    "h4",  "h5",   "h6",    "i",    "kbd",     "mark", "p",    "pre", "q",   "rp",      "rt",      "ruby",
    "s",   "samp", "small", "span", "strong",  "sub",  "sup",  "u",   "var", "acronym", "listing", "strike",
    "xmp", "big",  "blink", "font", "marquee", "nobr", "tt",
};

pub fn isElementWithInlineContents(node: *Instance) !bool {
    return try isHtmlElementIn(node, &inline_contents_names);
}

/// "indentation element": a blockquote, or a div whose style attribute
/// sets margin or a subproperty of it.
pub fn isIndentationElement(node: *Instance) !bool {
    if (try isHtmlElementNamed(node, "blockquote")) return true;
    if (!try isHtmlElementNamed(node, "div")) return false;
    var style = (try interfaces.Element.call_getAttribute(node, DOMString.initInterned("style"))) orelse return false;
    defer style.deinit(node.ctx.allocator);
    // A declaration whose property name starts with "margin".
    var declarations = std.mem.splitScalar(u8, style.asSlice(), ';');
    while (declarations.next()) |declaration| {
        const colon = std.mem.indexOfScalar(u8, declaration, ':') orelse continue;
        const property = std.mem.trim(u8, declaration[0..colon], " \t\n\r");
        if (std.ascii.startsWithIgnoreCase(property, "margin")) return true;
    }
    return false;
}

pub const non_list_single_line_container_names = [_][]const u8{ "address", "div", "h1", "h2", "h3", "h4", "h5", "h6", "listing", "p", "pre", "xmp" };

pub fn isNonListSingleLineContainer(node: *Instance) !bool {
    return try isHtmlElementIn(node, &non_list_single_line_container_names);
}

pub fn isSingleLineContainer(node: *Instance) !bool {
    return (try isNonListSingleLineContainer(node)) or try isHtmlElementIn(node, &.{ "li", "dt", "dd" });
}

// ============================================================================
// Editing hosts and editability
// ============================================================================

/// Debug builds: how many elements were asked whether they are an editor's, for a test to count.
fn countLooks(node: *Instance, looks: usize) void {
    if (@import("builtin").mode != .debug) return;
    const base = dom.instance_bridge.getNodeBase(node) orelse return;
    dom.tree_ordered_map.noteEditorLooks((base.documentBase() orelse return).registeredInstance() orelse return, looks);
}

/// HTML "editing host": an HTML element whose contenteditable is in the
/// true or plaintext-only state, or an HTML element child of a document
/// whose design mode is on.
pub fn isEditingHost(node: *Instance) !bool {
    if (!try isHtmlElement(node)) return false;
    countLooks(node, 1);
    var state = try interfaces.HTMLElement.get_contentEditable(node);
    defer state.deinit(node.ctx.allocator);
    const value = state.asSlice();
    if (std.mem.eql(u8, value, "true") or std.mem.eql(u8, value, "plaintext-only")) return true;
    const p = (try parent(node)) orelse return false;
    if (!isDocument(p)) return false;
    var mode = try interfaces.Document.get_designMode(p);
    defer mode.deinit(p.ctx.allocator);
    return std.mem.eql(u8, mode.asSlice(), "on");
}

/// Whether `node` is an editing host in the true state nested in richly
/// editable content: Chrome, Firefox and Safari all edit such an element as
/// content of the outer host where removeFormat meets it (editing/other/
/// shadow_root_iteration_in_block_style.html's `<div contenteditable>hello
/// <span contenteditable style="color:red">[world]</span></div>`: Chrome
/// leaves style="", Safari drops the attribute, Firefox unwraps the span -
/// all three change it; wpt.fyi 2358bd4835), where the spec, taking it for
/// a host, leaves it alone. Only removeFormat asks (inline.zig): the block
/// commands keep such an element as the root of what they change (all three
/// keep `<div contenteditable=true>` when insertOrderedList wraps a table in
/// it, editing/run/insert-list-items-in-table-cell.html).
pub fn isNestedRichEditingHost(node: *Instance) !bool {
    if (!try isHtmlElement(node)) return false;
    var state = try interfaces.HTMLElement.get_contentEditable(node);
    defer state.deinit(node.ctx.allocator);
    if (!std.mem.eql(u8, state.asSlice(), "true")) return false;
    return try insideRichlyEditableContent(node);
}

/// Whether `node`'s parent is richly editable content: the nearest ancestor
/// element whose contenteditable is not inherit is in the true state, or -
/// none is - the root element is a design-mode document's child. A
/// plaintext-only or false ancestor first, or no editable ancestor at all,
/// is not (see isNestedRichEditingHost).
fn insideRichlyEditableContent(node: *Instance) !bool {
    var current = (try parent(node)) orelse return false;
    if (isDocument(current)) return false;
    while (true) {
        if (try isHtmlElement(current)) {
            var state = try interfaces.HTMLElement.get_contentEditable(current);
            defer state.deinit(current.ctx.allocator);
            const value = state.asSlice();
            if (std.mem.eql(u8, value, "true")) return true;
            if (std.mem.eql(u8, value, "false") or std.mem.eql(u8, value, "plaintext-only")) return false;
        }
        const next = (try parent(current)) orelse return false;
        if (isDocument(next)) {
            if (!try isHtmlElement(current)) return false;
            var mode = try interfaces.Document.get_designMode(next);
            defer mode.deinit(next.ctx.allocator);
            return std.mem.eql(u8, mode.asSlice(), "on");
        }
        current = next;
    }
}

/// What `node`'s contenteditable attribute says (HTML 6.8.1), in no string that somebody has to free.
const Editable = enum { inherit, yes, plaintext_only, no };

const editable_attribute: dom.attribute_names.NameSet = .of(&.{"contenteditable"});

fn editableOf(node: *const NodeBase) Editable {
    if (!dom.element_data.mayHaveNamed(node, &editable_attribute)) return .inherit;
    const data = dom.element_data.ofNode(node) orelse return .inherit;
    const value = data.findValue(null, "contenteditable") orelse return .inherit;
    if (value.len == 0 or std.ascii.eqlIgnoreCase(value, "true")) return .yes;
    if (std.ascii.eqlIgnoreCase(value, "plaintext-only")) return .plaintext_only;
    return if (std.ascii.eqlIgnoreCase(value, "false")) .no else .inherit;
}

fn isHtmlNode(node: *const NodeBase) bool {
    return if (dom.element_data.ofNode(node)) |data| data.name.isHtml() else false;
}

/// `isEditingHost` of a node.
fn hosts(node: *const NodeBase) bool {
    if (!isHtmlNode(node)) return false;
    switch (editableOf(node)) {
        .yes, .plaintext_only => return true,
        .inherit, .no => {},
    }
    const above = node.parent_node orelse return false;
    if (above.node_type != NodeBase.DOCUMENT_NODE) return false;
    var mode = interfaces.Document.get_designMode(above.instance()) catch return false;
    defer mode.deinit(above.instance().ctx.allocator);
    return std.mem.eql(u8, mode.asSlice(), "on");
}

/// The editing host that `node`, which is none itself, is editable in: the nearest one around it, where nothing on the way up to it is not "editable". Null: it is not.
///
/// "editable": a node that is not an editing host, has no contenteditable
/// in the false state, whose parent is an editing host or editable, and
/// which is an HTML element, an svg or math element, or a non-element whose
/// parent is an HTML element.
///
/// Each node's own part, on the way up to the first editing host: a loop,
/// no frame for each ancestor (GitHub #796). Whether a link can have the focus
/// asks this for each link of a page, so a document that never had an editor is
/// not walked at all (dom.editors_seen), and the walk in any other reads two
/// words of an element (GitHub #2637).
fn hostAround(node: *NodeBase) ?*NodeBase {
    if (!dom.editors_seen.seen(node)) return null;
    var looks: usize = 0;
    defer if (@import("builtin").mode == .debug) countLooks(node.instance(), looks);
    var at = node;
    while (true) {
        looks += 1;
        const is_html = isHtmlNode(at);
        if (is_html and editableOf(at) == .no) return null;
        const above = at.parent_node orelse return null;
        const may_be_edited = is_html or if (dom.element_data.ofNode(at)) |data|
            data.name.is(.svg, "svg") or data.name.is(.mathml, "math")
        else
            isHtmlNode(above);
        if (!may_be_edited) return null;
        if (hosts(above)) return above;
        at = above;
    }
}

/// Whether `node` is "editable" (`hostAround`): an editing host is not.
pub fn isEditable(node: *Instance) !bool {
    const base = dom.instance_bridge.getNodeBase(node) orelse return false;
    return !hosts(base) and hostAround(base) != null;
}

/// "editing host of" `node`: null when node is neither editable nor an
/// editing host, node itself when it is an editing host, else its nearest
/// editing host ancestor.
pub fn editingHostOf(node: *Instance) !?*Instance {
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    if (!dom.editors_seen.seen(base)) return null;
    if (hosts(base)) return node;
    return if (hostAround(base)) |host| host.instance() else null;
}

/// Whether the active range begins in an editing host in the plaintext-only
/// state. In design mode the whole document is rich text: a plaintext-only
/// element inside still takes the HTML (editing/plaintext-only/
/// plaintext-only-in-designMode.html "should not suppress style of inserting
/// HTML": Chrome 156, Firefox 158 and Safari 27 pass).
pub fn hostIsPlaintextOnly(edit: *Edit) !bool {
    var mode = try interfaces.Document.get_designMode(edit.document);
    defer mode.deinit(edit.document.ctx.allocator);
    if (std.mem.eql(u8, mode.asSlice(), "on")) return false;
    const start = (try edit.rangeStart()) orelse return false;
    const host = (try editingHostOf(start.node)) orelse return false;
    if (!try isHtmlElement(host)) return false;
    var state = try interfaces.HTMLElement.get_contentEditable(host);
    defer state.deinit(host.ctx.allocator);
    return std.mem.eql(u8, state.asSlice(), "plaintext-only");
}

/// "in the same editing host".
pub fn inSameEditingHost(a: *Instance, b: *Instance) !bool {
    const host = (try editingHostOf(a)) orelse return false;
    return host == try editingHostOf(b);
}

/// Editable or an editing host.
pub fn isEditableOrEditingHost(node: *Instance) !bool {
    return (try isEditable(node)) or try isEditingHost(node);
}

// ============================================================================
// Computed style: block and inline nodes, white-space, display: none
// ============================================================================

/// The resolved "white-space" of an element, from the computed
/// white-space-collapse and text-wrap-mode longhands (CSS Text 4).
pub const WhiteSpace = enum {
    normal,
    nowrap,
    pre,
    pre_wrap,
    pre_line,
    break_spaces,

    /// "pre" or "pre-wrap" (and break-spaces, which preserves spaces the
    /// same way): spaces never collapse.
    pub fn preservesSpaces(self: WhiteSpace) bool {
        return self == .pre or self == .pre_wrap or self == .break_spaces;
    }

    /// Preserves segment breaks (a LF is a line end).
    pub fn preservesNewlines(self: WhiteSpace) bool {
        return self != .normal and self != .nowrap;
    }
};

/// The computed style of an element, HELD - release it (dom.style.
/// HeldStyle) - or null without a computed style.
fn heldStyleOf(element: *Instance) ?dom.style.HeldStyle {
    return dom.style.computedStyle(element, null) catch null;
}

/// The resolved white-space of `element`; normal without a computed style.
pub fn whiteSpaceOf(element: *Instance) WhiteSpace {
    const style_hold = heldStyleOf(element) orelse return .normal;
    defer style_hold.release();
    const style = style_hold.style;
    const collapse = style.keyword(.white_space_collapse);
    const wrap = style.keyword(.text_wrap_mode);
    const nowrap = wrap == .nowrap;
    return switch (collapse) {
        .preserve => if (nowrap) .pre else .pre_wrap,
        .preserve_breaks => .pre_line,
        .break_spaces => .break_spaces,
        else => if (nowrap) .nowrap else .normal,
    };
}

/// The resolved white-space that applies to `node`'s text: its parent
/// element's for a Text node.
pub fn whiteSpaceAround(node: *Instance) !WhiteSpace {
    if (isElement(node)) return whiteSpaceOf(node);
    const p = (try parent(node)) orelse return .normal;
    if (!isElement(p)) return .normal;
    return whiteSpaceOf(p);
}

/// What an element computes for the two inherited longhands of `white-space` (CSS Text 4, 3 "White Space Processing: the white-space property"): whether
/// its white space collapses, and whether its lines wrap.
pub const WhiteSpaceStyles = struct {
    collapse: Collapse,
    nowrap: bool,

    pub const Collapse = enum { collapse, discard, preserve, preserve_breaks, preserve_spaces, break_spaces };

    pub fn eql(a: WhiteSpaceStyles, b: WhiteSpaceStyles) bool {
        return a.collapse == b.collapse and a.nowrap == b.nowrap;
    }

    /// The shortest value of `white-space` that sets this pair. The grammar has one for each: "normal | pre | pre-wrap | pre-line |
    /// <'white-space-collapse'> || <'text-wrap-mode'> || <'white-space-trim'>", where a longhand that is left out has its initial value, "collapse" or
    /// "wrap".
    pub fn shorthandValue(self: WhiteSpaceStyles) []const u8 {
        return switch (self.collapse) {
            .collapse => if (self.nowrap) "nowrap" else "normal",
            .preserve => if (self.nowrap) "pre" else "pre-wrap",
            .preserve_breaks => if (self.nowrap) "preserve-breaks nowrap" else "pre-line",
            .preserve_spaces => if (self.nowrap) "preserve-spaces nowrap" else "preserve-spaces",
            .break_spaces => if (self.nowrap) "break-spaces nowrap" else "break-spaces",
            .discard => if (self.nowrap) "discard nowrap" else "discard",
        };
    }
};

/// The computed white-space pair of `element`; null without a computed style.
pub fn whiteSpaceStylesOf(element: *Instance) ?WhiteSpaceStyles {
    const style_hold = heldStyleOf(element) orelse return null;
    defer style_hold.release();
    const style = style_hold.style;
    const collapse: WhiteSpaceStyles.Collapse = switch (style.keyword(.white_space_collapse)) {
        .discard => .discard,
        .preserve => .preserve,
        .preserve_breaks => .preserve_breaks,
        .preserve_spaces => .preserve_spaces,
        .break_spaces => .break_spaces,
        else => .collapse,
    };
    return .{ .collapse = collapse, .nowrap = style.keyword(.text_wrap_mode) == .nowrap };
}

/// The computed white-space pair that applies to `node`: its own for an
/// element, its parent element's for a Text node, null otherwise.
pub fn whiteSpaceStylesAround(node: *Instance) !?WhiteSpaceStyles {
    if (isElement(node)) return whiteSpaceStylesOf(node);
    if (!isText(node)) return null;
    const p = (try parent(node)) orelse return null;
    if (!isElement(p)) return null;
    return whiteSpaceStylesOf(p);
}

/// Set one property in `element`'s inline declaration block (CSSOM's
/// setProperty, with no CSSOM object made: dom.style.inline_style), so the
/// other declarations stay. HTML elements only; false for any other.
pub fn setInlineStyleProperty(element: *Instance, name: []const u8, value: []const u8) !bool {
    if (!try isHtmlElement(element)) return false;
    var write = try undo.AttributeWrite.begin(element, "style");
    errdefer write.abandon();
    try dom.style.inline_style.setProperty(element, name, value, "");
    try write.end();
    return true;
}

/// Whether an element's computed display is none.
pub fn displayIsNone(element: *Instance) bool {
    const style_hold = heldStyleOf(element) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    return style.display().box == .none;
}

/// Whether nothing of `node` is shown although it may take space: an
/// element whose computed visibility is hidden or collapse and no
/// descendant element of which turns visibility back to visible.
pub fn isVisibilityHidden(node: *Instance) !bool {
    if (!isElement(node)) return false;
    const style_hold = heldStyleOf(node) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    if (style.keyword(.visibility) == .visible) return false;
    var current = try firstChild(node);
    while (current) |c| {
        if (!isDescendantOf(c, node)) break;
        if (isElement(c)) {
            if (heldStyleOf(c)) |s| {
                defer s.release();
                if (s.style.keyword(.visibility) == .visible) return false;
            }
        }
        current = try nextInTreeOrder(c);
    }
    return true;
}

/// "block node": an Element whose resolved display is not inline,
/// inline-block, inline-table or none; or a Document or DocumentFragment.
/// An element without a computed style counts as a block, as Chrome's ""
/// resolved value does in the reference implementation.
pub fn isBlockNode(node: *Instance) bool {
    if (isDocument(node) or isDocumentFragment(node)) return true;
    if (!isElement(node)) return false;
    const style_hold = heldStyleOf(node) orelse return true;
    defer style_hold.release();
    const style = style_hold.style;
    const display = style.display();
    return switch (display.box) {
        .none => false,
        .contents, .internal => true,
        .normal => !(display.outer == .inline_ and (display.inner == .flow or display.inner == .flow_root or display.inner == .table)),
    };
}

pub fn isInlineNode(node: *Instance) bool {
    return !isBlockNode(node);
}

/// Whether `node` is an element laid out as a flex or grid item: a rendered
/// child of an element whose computed display is (inline-)flex or
/// (inline-)grid (CSS Flexbox 4, CSS Grid 6). The browsers' editing treats
/// such an item as a paragraph's block of its own (Blink's
/// EnclosingBlock: the item is blockified, a LayoutBlockFlow).
pub fn isFlexOrGridItem(node: *Instance) !bool {
    if (!isElement(node)) return false;
    const own_hold = heldStyleOf(node) orelse return false;
    defer own_hold.release();
    const own = own_hold.style;
    if (own.display().box != .normal) return false;
    const p = (try parent(node)) orelse return false;
    if (!isElement(p)) return false;
    const style_hold = heldStyleOf(p) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    const display = style.display();
    if (display.box != .normal) return false;
    return display.inner == .flex or display.inner == .grid;
}

/// Whether `node` or an ancestor element has display: none.
pub fn hasDisplayNoneInclusiveAncestor(node: *Instance) !bool {
    var current: ?*Instance = node;
    while (current) |c| : (current = try parent(c)) {
        if (isElement(c) and displayIsNone(c)) return true;
    }
    return false;
}

/// "block node of" `node`: its nearest inclusive ancestor block node.
pub fn blockNodeOf(node: *Instance) !?*Instance {
    var current: ?*Instance = node;
    while (current) |c| : (current = try parent(c)) {
        if (isBlockNode(c)) return c;
    }
    return null;
}

// ============================================================================
// Visibility
// ============================================================================

fn isWhitespaceData(data: []const u8, allow_lf: bool) bool {
    if (data.len == 0) return true;
    for (data) |byte| switch (byte) {
        ' ', '\t', '\r' => {},
        '\n' => if (!allow_lf) return false,
        else => return false,
    };
    return true;
}

/// "whitespace node".
pub fn isWhitespaceNode(node: *Instance) !bool {
    if (!isText(node)) return false;
    var data = try textData(node);
    defer data.deinit(node.ctx.allocator);
    if (data.asSlice().len == 0) return true;
    const p = (try parent(node)) orelse return false;
    if (!isElement(p)) return false;
    return switch (whiteSpaceOf(p)) {
        .normal, .nowrap => isWhitespaceData(data.asSlice(), true),
        .pre_line => isWhitespaceData(data.asSlice(), false),
        else => false,
    };
}

/// "collapsed whitespace node".
pub fn isCollapsedWhitespaceNode(node: *Instance) !bool {
    // Step 1.
    if (!try isWhitespaceNode(node)) return false;
    // Step 2.
    if ((try nodeLength(node)) == 0) return true;
    // Steps 3-4.
    var ancestor = (try parent(node)) orelse return true;
    // Step 5.
    if (try hasDisplayNoneInclusiveAncestor(ancestor)) return true;
    // Step 6.
    while (!isBlockNode(ancestor)) {
        ancestor = (try parent(ancestor)) orelse break;
    }
    // Steps 7-8: backwards to a block boundary.
    var reference = node;
    while (isDescendantOf(reference, ancestor)) {
        reference = (try previousInTreeOrder(reference)) orelse break;
        if (isBlockNode(reference) or try isHtmlElementNamed(reference, "br")) return true;
        if ((isText(reference) and !try isWhitespaceNode(reference)) or try isHtmlElementNamed(reference, "img")) break;
    }
    // Steps 9-10: forwards to a block boundary.
    reference = node;
    while (isDescendantOf(reference, ancestor)) {
        reference = (try nextInTreeOrder(reference)) orelse return true;
        if (isBlockNode(reference) or try isHtmlElementNamed(reference, "br")) return true;
        if ((isText(reference) and !try isWhitespaceNode(reference)) or try isHtmlElementNamed(reference, "img")) break;
    }
    // Step 11.
    return false;
}

/// Whether a br is followed by a block boundary: nothing that would start a
/// new line after it before its block ends - no text that is not collapsed
/// whitespace, no img, no other br, no block node. Gecko's
/// HTMLEditUtils::IsBRElementFollowedByBlockBoundary.
fn brFollowedByBlockBoundary(br: *Instance) !bool {
    const block = (try blockNodeOf(br)) orelse return true;
    var current = try nextInTreeOrder(br);
    while (current) |c| {
        if (!isDescendantOf(c, block)) return true;
        if (isBlockNode(c)) return true;
        if (isElement(c) and displayIsNone(c)) {
            current = try nextSkippingChildren(c);
            continue;
        }
        if (try isHtmlElementNamed(c, "br")) return false;
        if (try isHtmlElementNamed(c, "img")) return false;
        if (isText(c) and !try isCollapsedWhitespaceNode(c)) return false;
        current = try nextInTreeOrder(c);
    }
    return true;
}

/// Whether a br follows a line boundary: nothing visible before it on its
/// line - its block's start, a block node or another br comes first.
/// Gecko's HTMLEditUtils::IsBRElementFollowingLineBoundary.
fn brFollowsLineBoundary(br: *Instance) !bool {
    const block = (try blockNodeOf(br)) orelse return true;
    var current = try previousInTreeOrder(br);
    while (current) |c| {
        if (c == block or !isDescendantOf(c, block)) return true;
        if (isBlockNode(c)) return true;
        if (try hasDisplayNoneInclusiveAncestor(c)) {
            current = try previousInTreeOrder(c);
            continue;
        }
        if (try isHtmlElementNamed(c, "br")) return true;
        if (try isHtmlElementNamed(c, "img")) return false;
        if (isText(c) and !try isCollapsedWhitespaceNode(c)) return false;
        current = try previousInTreeOrder(c);
    }
    return true;
}

/// "collapsed line break": a br that begins a line box with nothing else in
/// it. Without layout: a br followed by a block boundary (adding text after
/// it would add a line).
pub fn isCollapsedLineBreak(node: *Instance) !bool {
    if (!try isHtmlElementNamed(node, "br")) return false;
    return try brFollowedByBlockBoundary(node);
}

/// "extraneous line break": a br with no visual effect - removing it would
/// not change layout - except a br that is the sole child of an li. Without
/// layout: a br followed by a block boundary that does not itself follow a
/// line boundary (Gecko's unnecessary br), or one display: none hides.
pub fn isExtraneousLineBreak(node: *Instance) !bool {
    if (!try isHtmlElementNamed(node, "br")) return false;
    const p = try parent(node);
    if (p != null and (try isHtmlElementNamed(p.?, "li")) and (try childCount(p.?)) == 1) return false;
    if (try hasDisplayNoneInclusiveAncestor(node)) return true;
    if (!try brFollowedByBlockBoundary(node)) return false;
    return !try brFollowsLineBoundary(node);
}

/// "visible".
pub fn isVisible(node: *Instance) !bool {
    if (try hasDisplayNoneInclusiveAncestor(node)) return false;
    return try isVisibleIgnoringAncestors(node);
}

fn isVisibleIgnoringAncestors(node: *Instance) anyerror!bool {
    var at: ?*Instance = node;
    while (at) |c| {
        const hidden = isElement(c) and displayIsNone(c);
        if (!hidden) {
            if (isBlockNode(c)) return true;
            if (isText(c) and !try isCollapsedWhitespaceNode(c)) return true;
            if (try isHtmlElementNamed(c, "img")) return true;
            if ((try isHtmlElementNamed(c, "br")) and !try isExtraneousLineBreak(c)) return true;
        }
        at = try nextWithin(node, c, if (hidden) .past else .into);
    }
    return false;
}

pub fn isInvisible(node: *Instance) !bool {
    return !try isVisible(node);
}

/// "collapsed block prop": "either a collapsed line break that is not an
/// extraneous line break, or an Element that is an inline node and whose
/// children are all either invisible or collapsed block props and that has at
/// least one child that is a collapsed block prop."
///
/// One loop over what is under `node`, not a question asked of each child, and
/// of each of its children (GitHub #796). An inline element is visible only
/// through something under it, so what decides is what is visible of itself:
/// each such line break must be a prop, and there must be one; a block or a
/// text that is visible is none, and makes every inline element around it none.
pub fn isCollapsedBlockProp(node: *Instance) anyerror!bool {
    if ((try isCollapsedLineBreak(node)) and !try isExtraneousLineBreak(node)) return true;
    if (!isElement(node) or isBlockNode(node)) return false;
    // Nothing under it is visible, and no line break in it does anything.
    if (try hasDisplayNoneInclusiveAncestor(node)) return false;
    var found = false;
    // An img is visible of itself, and an inline Element: it needs a prop
    // under it (script can put one there).
    var needs_one: ?*Instance = null;
    var at = try nextWithin(node, node, .into);
    while (at) |c| {
        if (isElement(c) and displayIsNone(c)) {
            at = try nextWithin(node, c, .past);
        } else if ((try isHtmlElementNamed(c, "br")) and !try isExtraneousLineBreak(c)) {
            if (!try isCollapsedLineBreak(c)) return false;
            found = true;
            needs_one = null;
            at = try nextWithin(node, c, .past);
        } else {
            if (isBlockNode(c)) return false;
            if (isText(c) and !try isCollapsedWhitespaceNode(c)) return false;
            if (try isHtmlElementNamed(c, "img")) needs_one = c;
            at = try nextWithin(node, c, .into);
        }
        if (needs_one) |img| if (at == null or !isDescendantOf(at.?, img)) return false;
    }
    return found;
}

// ============================================================================
// Allowed children
// ============================================================================

const table_section_names = [_][]const u8{ "colgroup", "table", "tbody", "tfoot", "thead", "tr" };
const text_only_names = [_][]const u8{ "script", "style", "plaintext", "xmp" };
const heading_names = [_][]const u8{ "h1", "h2", "h3", "h4", "h5", "h6" };

/// A child for "allowed child": a node, or an element name.
pub const Child = union(enum) {
    node: *Instance,
    name: []const u8,
};

/// Whether `child` is an "allowed child" of `parent_node` (a node here;
/// the spec also takes a string parent).
pub fn isAllowedChild(child: Child, parent_node: *Instance) !bool {
    var parent_name_buffer: [64]u8 = undefined;
    const parent_is_html = try isHtmlElement(parent_node);
    const parent_name: ?[]const u8 = if (parent_is_html) try localNameInto(parent_node, &parent_name_buffer) else null;
    // Step 1: a table part takes no non-blank text.
    if (parent_name != null and nameIn(parent_name.?, &table_section_names)) {
        if (child == .node and isText(child.node)) {
            var data = try textData(child.node);
            defer data.deinit(child.node.ctx.allocator);
            for (data.asSlice()) |byte| switch (byte) {
                ' ', '\t', '\n', '\x0C', '\r' => {},
                else => return false,
            };
        }
    }
    // Step 2: script, style, plaintext and xmp take only text.
    if (parent_name != null and nameIn(parent_name.?, &text_only_names)) {
        if (child != .node or !isText(child.node)) return false;
    }
    // Step 3.
    if (child == .node and (isDocument(child.node) or isDocumentFragment(child.node) or isDocumentType(child.node))) return false;
    // Steps 4-5: a non-HTML-element node is allowed anywhere else.
    var child_name_buffer: [64]u8 = undefined;
    const child_name: []const u8 = switch (child) {
        .name => |n| n,
        .node => |n| if (try isHtmlElement(n)) ((try localNameInto(n, &child_name_buffer)) orelse return true) else return true,
    };
    // Step 6: the parent's ancestors matter for a, prohibited paragraph
    // children and headings.
    if (parent_is_html) {
        var current: ?*Instance = parent_node;
        while (current) |c| : (current = try parent(c)) {
            if (std.mem.eql(u8, child_name, "a") and try isHtmlElementNamed(c, "a")) return false;
            if (nameIn(child_name, &prohibited_paragraph_child_names) and try isElementWithInlineContents(c)) return false;
            if (nameIn(child_name, &heading_names) and try isHtmlElementIn(c, &heading_names)) return false;
        }
    }
    // Step 7: an Element or DocumentFragment parent that is not an HTML
    // element allows anything.
    if (!parent_is_html) return isElement(parent_node) or isDocumentFragment(parent_node);
    const pn = parent_name orelse return true;
    return allowedChildNames(pn, child_name);
}

/// Steps 9-14 of "allowed child", on names.
pub fn allowedChildNames(parent_name: []const u8, child_name: []const u8) bool {
    // Step 9.
    const Entry = struct { parents: []const []const u8, children: []const []const u8 };
    const step9 = [_]Entry{
        .{ .parents = &.{"colgroup"}, .children = &.{"col"} },
        .{ .parents = &.{"table"}, .children = &.{ "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr" } },
        .{ .parents = &.{ "tbody", "tfoot", "thead" }, .children = &.{ "td", "th", "tr" } },
        .{ .parents = &.{"tr"}, .children = &.{ "td", "th" } },
        .{ .parents = &.{"dl"}, .children = &.{ "dt", "dd" } },
        .{ .parents = &.{ "dir", "ol", "ul" }, .children = &.{ "dir", "li", "ol", "ul" } },
        .{ .parents = &.{"hgroup"}, .children = &heading_names },
    };
    for (step9) |entry| {
        if (nameIn(parent_name, entry.parents)) return nameIn(child_name, entry.children);
    }
    // Step 10.
    if (nameIn(child_name, &.{ "body", "caption", "col", "colgroup", "frame", "frameset", "head", "html", "tbody", "td", "tfoot", "th", "thead", "tr" })) return false;
    // Step 11.
    if ((std.mem.eql(u8, child_name, "dd") or std.mem.eql(u8, child_name, "dt")) and !std.mem.eql(u8, parent_name, "dl")) return false;
    // Step 12.
    if (std.mem.eql(u8, child_name, "li") and !std.mem.eql(u8, parent_name, "ol") and !std.mem.eql(u8, parent_name, "ul")) return false;
    // Step 13.
    const step13 = [_]Entry{
        .{ .parents = &.{"a"}, .children = &.{"a"} },
        .{ .parents = &.{ "dd", "dt" }, .children = &.{ "dd", "dt" } },
        .{ .parents = &heading_names, .children = &heading_names },
        .{ .parents = &.{"li"}, .children = &.{"li"} },
        .{ .parents = &.{"nobr"}, .children = &.{"nobr"} },
        .{ .parents = &inline_contents_names, .children = &prohibited_paragraph_child_names },
        .{ .parents = &.{ "td", "th" }, .children = &.{ "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr" } },
    };
    for (step13) |entry| {
        if (nameIn(parent_name, entry.parents) and nameIn(child_name, entry.children)) return false;
    }
    // Step 14.
    return true;
}

// ============================================================================
// Block boundary points, line breaks around a node, equivalent points
// ============================================================================

/// "block boundary point": (node, offset) where node is a block node and
/// offset is 0 or node's length, or the point is just before or after a
/// block node child, or just after a br ("Block-extending a range").
pub fn isBlockBoundaryPoint(point: Point) !bool {
    const node = point.node;
    const offset = point.offset;
    if (isBlockNode(node) and (offset == 0 or offset == try nodeLength(node))) return true;
    if (try childAt(node, offset)) |child| {
        if (isBlockNode(child)) return true;
    }
    if (try childBefore(node, offset)) |child| {
        if (isBlockNode(child) or try isHtmlElementNamed(child, "br")) return true;
    }
    return false;
}

/// "follows a line break".
pub fn followsLineBreak(node_in: *Instance) !bool {
    var node = node_in;
    // Step 1.
    var offset: u32 = 0;
    // Step 2.
    while (!try isBlockBoundaryPoint(.{ .node = node, .offset = offset })) {
        // Step 2.1.
        if (try childBefore(node, offset)) |child| {
            if (try isVisible(child)) return false;
        }
        // Step 2.2.
        if (offset == 0 or !try hasChildren(node)) {
            offset = try indexOf(node);
            node = (try parent(node)) orelse return true;
        } else {
            // Step 2.3.
            node = (try childBefore(node, offset)) orelse return true;
            offset = try nodeLength(node);
        }
    }
    // Step 3.
    return true;
}

/// "precedes a line break".
pub fn precedesLineBreak(node_in: *Instance) !bool {
    var node = node_in;
    // Step 1.
    var offset: u32 = try nodeLength(node);
    // Step 2.
    while (!try isBlockBoundaryPoint(.{ .node = node, .offset = offset })) {
        // Step 2.1.
        if (try childAt(node, offset)) |child| {
            if (try isVisible(child)) return false;
        }
        // Step 2.2.
        if (offset == try nodeLength(node) or !try hasChildren(node)) {
            offset = (try indexOf(node)) + 1;
            node = (try parent(node)) orelse return true;
        } else {
            // Step 2.3.
            node = (try childAt(node, offset)) orelse return true;
            offset = 0;
        }
    }
    // Step 3.
    return true;
}

/// "next equivalent point".
pub fn nextEquivalentPoint(point: Point) !?Point {
    const node = point.node;
    const offset = point.offset;
    // Step 1.
    if ((try nodeLength(node)) == 0) return null;
    // Step 3.
    if (offset == try nodeLength(node)) {
        if (try parent(node)) |p| {
            if (isInlineNode(node)) return .{ .node = p, .offset = 1 + try indexOf(node) };
        }
    }
    // Step 5.
    if (try childAt(node, offset)) |child| {
        if ((try nodeLength(child)) != 0 and isInlineNode(child)) return .{ .node = child, .offset = 0 };
    }
    // Step 7.
    return null;
}

/// "previous equivalent point".
pub fn previousEquivalentPoint(point: Point) !?Point {
    const node = point.node;
    const offset = point.offset;
    // Step 1.
    if ((try nodeLength(node)) == 0) return null;
    // Step 2.
    if (offset == 0) {
        if (try parent(node)) |p| {
            if (isInlineNode(node)) return .{ .node = p, .offset = try indexOf(node) };
        }
    }
    // Step 3.
    if (try childBefore(node, offset)) |child| {
        if ((try nodeLength(child)) != 0 and isInlineNode(child)) return .{ .node = child, .offset = try nodeLength(child) };
    }
    // Step 4.
    return null;
}

/// "first equivalent point".
pub fn firstEquivalentPoint(point_in: Point) !Point {
    var point = point_in;
    while (try previousEquivalentPoint(point)) |previous| point = previous;
    return point;
}

/// "last equivalent point".
pub fn lastEquivalentPoint(point_in: Point) !Point {
    var point = point_in;
    while (try nextEquivalentPoint(point)) |next| point = next;
    return point;
}

/// Whether `data[0..offset]` (UTF-16 units) is all collapsible white-space
/// under `white_space`: spaces, tabs and carriage returns, and line feeds
/// unless segment breaks are preserved; nothing when spaces are preserved.
fn unitsAreCollapsibleWhitespace(data: []const u8, from: u32, to: u32, white_space: WhiteSpace) bool {
    if (white_space.preservesSpaces()) return false;
    const start = byteOffsetOfUnits(data, from);
    const end = byteOffsetOfUnits(data, to);
    if (start >= end) return false;
    for (data[start..end]) |byte| switch (byte) {
        ' ', '\t', '\r' => {},
        '\n' => if (white_space.preservesNewlines()) return false,
        else => return false,
    };
    return true;
}

/// Whether the UTF-16 units `from..to` of the Text node's data are all
/// collapsible white-space under the white-space that applies to it.
pub fn textIsCollapsibleWhitespace(node: *Instance, from: u32, to: u32) !bool {
    var data = try textData(node);
    defer data.deinit(node.ctx.allocator);
    return unitsAreCollapsibleWhitespace(data.asSlice(), from, to, try whiteSpaceAround(node));
}

// ============================================================================
// UTF-16 code units over UTF-8 data
// ============================================================================

/// The UTF-16 code unit at `index` of the UTF-8 `data`, or null past its
/// end. A supplementary code point yields its high then low surrogate.
pub fn codeUnitAt(data: []const u8, index: u32) ?u16 {
    var units: u32 = 0;
    var i: usize = 0;
    while (i < data.len) {
        const len = std.unicode.utf8ByteSequenceLength(data[i]) catch 1;
        if (i + len > data.len) return null;
        const code_point = std.unicode.utf8Decode(data[i .. i + len]) catch 0xFFFD;
        if (code_point >= 0x10000) {
            if (units == index) return @intCast(0xD800 + ((code_point - 0x10000) >> 10));
            if (units + 1 == index) return @intCast(0xDC00 + ((code_point - 0x10000) & 0x3FF));
            units += 2;
        } else {
            if (units == index) return @intCast(code_point);
            units += 1;
        }
        i += len;
    }
    return null;
}

/// The code point whose UTF-16 encoding starts (or, for a low surrogate,
/// continues) at unit `index` of the UTF-8 `data`, or null past its end.
pub fn codePointAt(data: []const u8, index: u32) ?u21 {
    var units: u32 = 0;
    var i: usize = 0;
    while (i < data.len) {
        const len = std.unicode.utf8ByteSequenceLength(data[i]) catch 1;
        if (i + len > data.len) return null;
        const code_point = std.unicode.utf8Decode(data[i .. i + len]) catch 0xFFFD;
        const width: u32 = if (code_point >= 0x10000) 2 else 1;
        if (index >= units and index < units + width) return code_point;
        units += width;
        i += len;
    }
    return null;
}

/// The UTF-16 length of `data`.
pub fn utf16Length(data: []const u8) u32 {
    var units: u32 = 0;
    var i: usize = 0;
    while (i < data.len) {
        const len = std.unicode.utf8ByteSequenceLength(data[i]) catch 1;
        units += if (len == 4) 2 else 1;
        i += len;
    }
    return units;
}

/// The byte offset in `data` of UTF-16 offset `units` (clamped to its end).
pub fn byteOffsetOfUnits(data: []const u8, units: u32) usize {
    var counted: u32 = 0;
    var i: usize = 0;
    while (i < data.len and counted < units) {
        const len = std.unicode.utf8ByteSequenceLength(data[i]) catch 1;
        counted += if (len == 4) 2 else 1;
        i += len;
    }
    return i;
}

/// Whether a UTF-16 code unit is a space (0x0020) or non-breaking space.
pub fn isSpaceOrNbsp(unit: u16) bool {
    return unit == 0x20 or unit == 0xA0;
}

test "allowed child names" {
    try std.testing.expect(allowedChildNames("p", "span"));
    try std.testing.expect(!allowedChildNames("p", "div"));
    try std.testing.expect(!allowedChildNames("span", "p"));
    try std.testing.expect(allowedChildNames("div", "p"));
    try std.testing.expect(allowedChildNames("ul", "li"));
    try std.testing.expect(!allowedChildNames("div", "li"));
    try std.testing.expect(!allowedChildNames("table", "span"));
    try std.testing.expect(allowedChildNames("td", "span"));
    try std.testing.expect(!allowedChildNames("td", "tr"));
    try std.testing.expect(!allowedChildNames("h1", "h2"));
    try std.testing.expect(!allowedChildNames("a", "a"));
    try std.testing.expect(!allowedChildNames("dl", "p"));
    try std.testing.expect(!allowedChildNames("div", "body"));
}

test "UTF-16 code units over UTF-8" {
    try std.testing.expectEqual(@as(?u16, 'f'), codeUnitAt("foo", 0));
    try std.testing.expectEqual(@as(?u16, 0xA0), codeUnitAt("a\u{A0}b", 1));
    try std.testing.expectEqual(@as(?u16, 0xD83D), codeUnitAt("\u{1F600}x", 0));
    try std.testing.expectEqual(@as(?u16, 0xDE00), codeUnitAt("\u{1F600}x", 1));
    try std.testing.expectEqual(@as(?u16, 'x'), codeUnitAt("\u{1F600}x", 2));
    try std.testing.expectEqual(@as(?u16, null), codeUnitAt("ab", 2));
    try std.testing.expectEqual(@as(u32, 3), utf16Length("\u{1F600}x"));
    try std.testing.expectEqual(@as(usize, 4), byteOffsetOfUnits("\u{1F600}x", 2));
    try std.testing.expectEqual(@as(usize, 1), byteOffsetOfUnits("a\u{A0}b", 1));
    try std.testing.expectEqual(@as(usize, 3), byteOffsetOfUnits("a\u{A0}b", 2));
}

test "each pair has a value of its own, and it is the one that the shorthand's table and grammar give it" {
    const Said = struct { []const u8, WhiteSpaceStyles.Collapse, bool };
    for ([_]Said{
        .{ "normal", .collapse, false },                 .{ "nowrap", .collapse, true },
        .{ "pre-wrap", .preserve, false },               .{ "pre", .preserve, true },
        .{ "pre-line", .preserve_breaks, false },        .{ "preserve-breaks nowrap", .preserve_breaks, true },
        .{ "preserve-spaces", .preserve_spaces, false }, .{ "break-spaces nowrap", .break_spaces, true },
    }) |said| {
        const pair: WhiteSpaceStyles = .{ .collapse = said[1], .nowrap = said[2] };
        try std.testing.expectEqualStrings(said[0], pair.shorthandValue());
    }
}

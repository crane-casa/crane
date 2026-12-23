//! A parent's kept child count and cursor: what makes childNodes.length and
//! childNodes[i] O(1) and near-O(1) while the children change (lane ins653,
//! GitHub #653).
//!
//! DOM gives a node's children no array: childNodes is a live list over the
//! links, and its length is a walk of them. Three ways to not walk each time:
//!
//! - Blink keeps the count and a cursor (the last child an index found, and
//!   its index) in the list object; a child inserted or removed moves the
//!   count by one and drops the cursor (core/dom/child_node_list.cc,
//!   ChildNodeList::ChildrenChanged; collection_index_cache.h, NodeInserted
//!   and NodeRemoved).
//! - WebKit keeps the same two and drops both on every change
//!   (dom/ChildNodeList.cpp, ChildNodeList::invalidateCache).
//! - Gecko keeps the count in every node (nsINode::mChildCount) and a
//!   128-slot table of recent (parent, child, index) triples
//!   (dom/base/nsINode.cpp, sIndexCache).
//!
//! Crane keeps Blink's two, on the parent, in its rare block: only a node
//! whose children were counted or indexed pays for them, no list object is
//! asked, and they outlive the list. NodeBase's `linkChildBefore` and
//! `unlinkChild`, the only writers of the links, move them (`linked`,
//! `unlinking`), so no insertion, removal, parser or teardown path can miss
//! them. And the cursor is moved, not dropped, wherever its new index is
//! known without a walk: a child that came or went at either end or beside
//! it. Taking the last child out and putting it back before childNodes[i]
//! (dom.insert-remove) keeps it, where Blink walks from the first child again.
//!
//! A parent with a few children is walked each time: that costs what the rare
//! block's read does, and keeps nothing.
//!
//! `children` is the same of the children that are elements (lane sel667, GitHub
//! #945), with a count and a cursor of its own. Blink's and WebKit's collection
//! keeps the two in its CollectionIndexCache and drops the cursor with every
//! change, and Gecko's nsContentList fills an array again. `while
//! (row.children.length) row.children[0].remove()` was, for a thousand children,
//! half a million steps along them; it is a thousand.
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const NodeBase = @import("node_base.zig").NodeBase;
const rare_data = @import("node_rare_data.zig");
const work_counts = @import("work_counts.zig");

/// The count and the cursor's index, one slot of the parent's rare block
/// (`Field.child_index`, and `Field.element_index`). The cursor's child is
/// `Field.child_cursor`, or `Field.element_cursor`.
pub const Index = packed struct(u64) {
    /// The number of children, while `counted`.
    length: u32 = 0,
    /// The index of the cursor's child, while there is one.
    cursor: u30 = 0,
    /// Whether `length` was counted: a read by index alone knows no length.
    counted: bool = false,
    /// Debug: a read compared both with the links since they last changed.
    checked: bool = false,
};

/// The walk a parent pays before its block keeps anything for it.
pub const keep_above = 8;

/// What the inline reads, which answer where the call stands, walk at most.
const few = 4;

/// Which of a parent's children an index is of.
const Of = enum {
    /// Each of them: `childNodes`.
    nodes,
    /// The elements: `children`.
    elements,
};

/// `childNodes`.
pub const nodes = ChildrenOf(.nodes);
/// `children`.
pub const elements = ChildrenOf(.elements);

pub const lengthHere = nodes.lengthHere;
pub const itemHere = nodes.itemHere;
pub const length = nodes.length;
pub const item = nodes.item;
pub const run = nodes.run;
pub const indexOf = nodes.indexOf;
pub const keptLength = nodes.keptLength;
pub const keptCursor = nodes.keptCursor;

/// `child` was just linked into `parent`'s children. NodeBase.linkChildBefore's, for a parent with a rare block.
pub fn linked(parent: *NodeBase, child: *NodeBase) void {
    nodes.linked(parent, child);
    if (child.node_type == NodeBase.ELEMENT_NODE) elements.linked(parent, child);
}

/// `child` is about to be unlinked from `parent`'s children, its links still
/// in place. NodeBase.unlinkChild's, for a parent with a rare block.
pub fn unlinking(parent: *NodeBase, child: *NodeBase) void {
    nodes.unlinking(parent, child);
    if (child.node_type == NodeBase.ELEMENT_NODE) elements.unlinking(parent, child);
}

fn ChildrenOf(comptime of: Of) type {
    return struct {
        const index_field: rare_data.Field = switch (of) {
            .nodes => .child_index,
            .elements => .element_index,
        };
        const cursor_field: rare_data.Field = switch (of) {
            .nodes => .child_cursor,
            .elements => .element_cursor,
        };

        inline fn isOne(node: *const NodeBase) bool {
            return of == .nodes or node.node_type == NodeBase.ELEMENT_NODE;
        }

        /// The first of them from `node` on.
        inline fn from(node: ?*NodeBase) ?*NodeBase {
            var at = node;
            while (at) |one| : (at = one.next_sibling) {
                work_counts.add(.children_walked);
                if (isOne(one)) return one;
            }
            return null;
        }

        /// The last of them back from `node` on.
        inline fn backFrom(node: ?*NodeBase) ?*NodeBase {
            var at = node;
            while (at) |one| : (at = one.previousSibling()) {
                work_counts.add(.children_walked);
                if (isOne(one)) return one;
            }
            return null;
        }

        /// `length` and `item` for a list's direct members (NodeList.direct_length and direct_item; lane bind621, GitHub #621), which
        /// answer where the call stands: from the count that is kept, and for a parent that keeps none and has a few children from
        /// the links, which takes no longer than the call would. Anything else is `length`'s and `item`'s.
        pub inline fn lengthHere(parent: *NodeBase) u32 {
            if (read(parent)) |kept| {
                if (!kept.counted) return @This().length(parent);
                check(parent, kept);
                return kept.length;
            }
            var count: u32 = 0;
            var steps: u32 = 0;
            var child = parent.firstChild();
            while (child) |c| : (child = c.next_sibling) {
                if (steps == few) return @This().length(parent);
                steps += 1;
                count += @intFromBool(isOne(c));
            }
            return count;
        }

        pub inline fn itemHere(parent: *NodeBase, index: u32) ?*NodeBase {
            if (index >= few) return @This().item(parent, index);
            var before = index;
            var steps: u32 = 0;
            var child = parent.firstChild();
            while (child) |c| : (child = c.next_sibling) {
                if (steps == few) return @This().item(parent, index);
                steps += 1;
                if (!isOne(c)) continue;
                if (before == 0) return c;
                before -= 1;
            }
            return null;
        }

        /// DOM 4.2.1: the number of `parent`'s children; DOM 4.2.6: its childElementCount.
        pub fn length(parent: *NodeBase) u32 {
            const known = read(parent);
            if (known) |kept| {
                check(parent, kept);
                if (kept.counted) return kept.length;
            }
            var count: u32 = 0;
            var steps: u32 = 0;
            var child = parent.firstChild();
            while (child) |c| : (child = c.next_sibling) {
                work_counts.add(.children_walked);
                steps += 1;
                count += @intFromBool(isOne(c));
            }
            if (known != null or steps > keep_above) {
                var kept = known orelse Index{};
                kept.length = count;
                kept.counted = true;
                keep(parent, kept);
            }
            return count;
        }

        /// The child at `index` in tree order, or null past the last one: walked
        /// from the nearest of the first child, the cursor and the last child.
        pub fn item(parent: *NodeBase, index: u32) ?*NodeBase {
            var kept: Index = .{};
            var at: u32 = 0;
            var start: ?*NodeBase = null;
            if (read(parent)) |known| {
                check(parent, known);
                kept = known;
                if (known.counted and index >= known.length) return null;
                var nearest: u32 = index;
                if (cursorOf(parent)) |cursor| {
                    const distance = if (known.cursor > index) known.cursor - index else index - known.cursor;
                    // (Other children may stand before the first element, as the spaces do that taking elements out leaves.)
                    if (distance < nearest or (of == .elements and distance == nearest)) {
                        nearest = distance;
                        start = cursor;
                        at = known.cursor;
                    }
                }
                if (known.counted and known.length - 1 - index < nearest) {
                    start = backFrom(parent.lastChild()).?;
                    at = known.length - 1;
                }
            }
            var node = start orelse (from(parent.firstChild()) orelse return null);
            while (at > index) : (at -= 1) node = backFrom(node.previousSibling()).?;
            while (at < index) : (at += 1) {
                node = from(node.next_sibling) orelse {
                    // Past the end: the walk has counted the children.
                    kept.length = at + 1;
                    kept.counted = true;
                    if (isLong(parent, kept.length)) keep(parent, kept);
                    return null;
                };
            }
            if (isLong(parent, index) or rare_data.get(parent.rare, index_field) != null) moveCursor(parent, kept, node, index);
            return node;
        }

        /// The children from `index` on, one after another: as many as `children` has room for, and how many there were. For who takes a
        /// whole list of them (NodeList.direct_item_run): one walk along the links, where `item` finds its place again for each. The cursor
        /// is at the last one then, and the run after this one starts beside it.
        pub fn run(parent: *NodeBase, index: u32, children: []*const NodeBase) u32 {
            if (children.len == 0) return 0;
            var child = @This().item(parent, index) orelse return 0;
            var count: u32 = 1;
            children[0] = child;
            while (count < children.len) : (count += 1) {
                child = from(child.next_sibling) orelse break;
                children[count] = child;
            }
            if (count > 1) if (read(parent)) |known| moveCursor(parent, known, child, index + count - 1);
            return count;
        }

        /// DOM 4.2.1: the index of `child` among `parent`'s children - its number of
        /// preceding siblings - for the steps that move a live range's boundary
        /// (dom.mutation); of an element among the elements, for a look-up in
        /// `children`. Looked for on both sides of `child` at once, a sibling a
        /// step, until one says it: the first child, the cursor, or in a parent that
        /// was counted the last child. The child is where the cursor is then, so the
        /// next one asked for beside it is found at once; and the index of a last
        /// child is the count, which its parent keeps from here on.
        pub fn indexOf(parent: *NodeBase, child: *NodeBase) u32 {
            if (builtin.mode == .debug) invariant.assert(child.parent_node == parent and isOne(child), @src());
            var kept: Index = .{};
            var cursor: ?*NodeBase = null;
            const known = read(parent);
            if (known) |k| {
                check(parent, k);
                kept = k;
                cursor = cursorOf(parent);
            }
            var before = child;
            var after: ?*NodeBase = child;
            var steps: u32 = 0;
            var is_last = false;
            const index: u32 = while (true) : (steps += 1) {
                if (before == cursor) break kept.cursor + steps;
                if (after) |node| {
                    if (node == cursor) break kept.cursor - steps;
                    after = from(node.next_sibling);
                    if (after == null) {
                        if (kept.counted) break kept.length - 1 - steps;
                        is_last = steps == 0;
                    }
                }
                before = backFrom(before.previousSibling()) orelse break steps;
            };
            if (is_last) {
                kept.length = index + 1;
                kept.counted = true;
            }
            if (isLong(parent, index) or known != null) moveCursor(parent, kept, child, index);
            return index;
        }

        /// Whether a walk that found `found` of them is one to keep something for: of elements, other children may stand between them.
        inline fn isLong(parent: *const NodeBase, found: u32) bool {
            if (found > keep_above) return true;
            if (of == .nodes) return false;
            var child = parent.firstChild();
            for (0..keep_above) |_| child = (child orelse return false).next_sibling;
            return child != null;
        }

        fn linked(parent: *NodeBase, child: *NodeBase) void {
            var kept = read(parent) orelse return;
            kept.length +%= 1;
            kept.checked = false;
            if (cursorOf(parent)) |cursor| switch (sideOf(child, cursor)) {
                .after => {},
                .before => kept.cursor += 1,
                .unknown => rare_data.clear(&parent.rare, cursor_field),
            };
            write(parent, kept);
        }

        fn unlinking(parent: *NodeBase, child: *NodeBase) void {
            var kept = read(parent) orelse return;
            kept.length -%= 1;
            kept.checked = false;
            if (cursorOf(parent)) |cursor| if (cursor == child) {
                // The child that takes its index, or the one before it.
                var beside = nearby(child, .next).node;
                if (beside == null) {
                    beside = nearby(child, .previous).node;
                    if (beside != null) kept.cursor -= 1;
                }
                rare_data.putReserved(&parent.rare, cursor_field, beside);
            } else switch (sideOf(child, cursor)) {
                .after => {},
                .before => kept.cursor -= 1,
                .unknown => rare_data.clear(&parent.rare, cursor_field),
            };
            write(parent, kept);
        }

        /// On which side of `cursor` its sibling `child` is, where its neighbors say it: it is the first or the last of them, or beside it.
        inline fn sideOf(child: *NodeBase, cursor: *NodeBase) enum { before, after, unknown } {
            const next = nearby(child, .next);
            if (next.known and next.node == null) return .after;
            const previous = nearby(child, .previous);
            if (previous.known and previous.node == cursor) return .after;
            if (next.known and next.node == cursor) return .before;
            return if (previous.known and previous.node == null) .before else .unknown;
        }

        const Nearby = struct { node: ?*NodeBase = null, known: bool = false };

        /// The next or the previous of them from `child` on, none when it is the last or the first; not known when it is further than the
        /// text or the comment that stands between two elements of nearly every page.
        inline fn nearby(child: *NodeBase, comptime where: enum { next, previous }) Nearby {
            var at = child;
            for (0..if (of == .nodes) 1 else 3) |_| {
                at = (switch (where) {
                    .next => at.next_sibling,
                    .previous => at.previousSibling(),
                }) orelse return .{ .known = true };
                if (isOne(at)) return .{ .node = at, .known = true };
            }
            return .{};
        }

        /// The count `parent` keeps now, or null: for the tests, which pin what a
        /// change leaves without a read that would count again.
        pub fn keptLength(parent: *const NodeBase) ?u32 {
            const kept = read(parent) orelse return null;
            return if (kept.counted) kept.length else null;
        }

        /// The index of the child the cursor is at now, or null (`keptLength`).
        pub fn keptCursor(parent: *const NodeBase) ?u32 {
            const kept = read(parent) orelse return null;
            return if (cursorOf(parent) != null) kept.cursor else null;
        }

        inline fn read(parent: *const NodeBase) ?Index {
            const word: u64 = rare_data.get(parent.rare, index_field) orelse return null;
            return @as(Index, @bitCast(word));
        }

        inline fn cursorOf(parent: *const NodeBase) ?*NodeBase {
            return rare_data.get(parent.rare, cursor_field);
        }

        /// Rewrite the slot of a parent that has it: never allocates.
        inline fn write(parent: *NodeBase, kept: Index) void {
            rare_data.putReserved(&parent.rare, index_field, @as(u64, @bitCast(kept)));
        }

        /// Keep `kept`, giving the parent's block the slot when it has none. A block
        /// that cannot grow keeps nothing, and the next read walks again.
        fn keep(parent: *NodeBase, kept: Index) void {
            rare_data.put(parent.rareContext(), &parent.rare, index_field, @as(u64, @bitCast(kept))) catch {};
        }

        fn moveCursor(parent: *NodeBase, known: Index, child: *NodeBase, index: u32) void {
            var kept = known;
            kept.cursor = std.math.cast(u30, index) orelse return;
            // This read walked here from what `check` just compared.
            kept.checked = builtin.mode == .debug;
            // The block has both slots, as it does from the second read on: two
            // stores, and nothing looked up (196 of the 312 instructions this took
            // were the block's allocators, for a block that never grows).
            if (cursorOf(parent) != null and rare_data.get(parent.rare, index_field) != null) {
                rare_data.putReserved(&parent.rare, cursor_field, child);
                return write(parent, kept);
            }
            // The child's slot first: the index alone names no child.
            rare_data.put(parent.rareContext(), &parent.rare, cursor_field, child) catch return;
            rare_data.put(parent.rareContext(), &parent.rare, index_field, @as(u64, @bitCast(kept))) catch rare_data.clear(&parent.rare, cursor_field);
        }

        /// Debug, at each read: the cursor is still a child of this parent; and once
        /// after each change, both are what a walk of the links finds.
        fn check(parent: *NodeBase, kept: Index) void {
            if (builtin.mode != .debug) return;
            const cursor = cursorOf(parent);
            if (cursor) |at| if (at.parent_node != parent or !isOne(at)) invariant.fail(@src(), "a parent's child cursor is not one of its children: it was not moved before the child was unlinked");
            if (kept.checked) return;
            var cursor_at: ?u32 = null;
            var count: u32 = 0;
            var child = parent.firstChild();
            while (child) |c| : (child = c.next_sibling) {
                if (!isOne(c)) continue;
                if (c == cursor) cursor_at = count;
                count += 1;
            }
            if (kept.counted and kept.length != count) invariant.fail(@src(), "a parent's kept child count is not the number of its children: a link changed outside NodeBase.linkChildBefore and unlinkChild");
            if (cursor != null and cursor_at != @as(?u32, kept.cursor)) invariant.fail(@src(), "a parent's child cursor is not the child at its index: a link changed outside NodeBase.linkChildBefore and unlinkChild");
            var checked = kept;
            checked.checked = true;
            write(parent, checked);
        }
    };
}

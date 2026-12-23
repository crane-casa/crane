//! ins653 D15 (GitHub #653, [ruling ins653-23]): a parent keeps the number of its children and a
//! cursor into them (dom.child_index), and NodeBase's two link writers move both, so
//! childNodes.length and childNodes[i] do not walk the list again after each change.
//!
//! - A seeded sequence of inserts and removals at every position, with reads by count and index
//!   between them, against a plain array of the same children.
//! - Where the cursor is after each kind of change: moved when its index is known, dropped when it
//!   is not, and never on a child that left.
//! - A few children keep nothing, a parent whose block cannot grow keeps nothing, and a change
//!   elsewhere in the document touches nothing.
//! - Through the DOM's own operations: append, insertBefore, remove, moveBefore between parents,
//!   replaceChildren, and the subtree's teardown.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const real_nodes = @import("real_nodes.zig");
const child_index = dom.child_index;
const NodeBase = dom.NodeBase;

/// A parent of `count` children linked by hand, and the same children as an array.
const Model = struct {
    parent: *NodeBase,
    children: std.ArrayListUnmanaged(*NodeBase),

    fn open(nodes: *real_nodes.Nodes, buffer: []*NodeBase, count: usize) !Model {
        var self: Model = .{ .parent = try nodes.bare(.element), .children = .initBuffer(buffer) };
        for (0..count) |_| self.insert(self.children.items.len, try nodes.bare(.text));
        return self;
    }

    fn insert(self: *Model, at: usize, child: *NodeBase) void {
        const before: ?*NodeBase = if (at == self.children.items.len) null else self.children.items[at];
        child.parent_node = self.parent;
        if (before == null and at % 2 == 1) self.parent.linkLast(child) else self.parent.linkChildBefore(child, before);
        self.children.insertAssumeCapacity(at, child);
    }

    fn remove(self: *Model, at: usize) *NodeBase {
        const child = self.children.orderedRemove(at);
        // Of the last ones, those at an odd place go as a dead tree's do, by an unlink of their own.
        if (at == self.children.items.len and at % 2 == 1) {
            invariantLast(self.parent.unlinkDead(child), self.children.items[at - 1]);
            child.previous_or_last = null;
        } else self.parent.unlinkChild(child);
        child.parent_node = null;
        return child;
    }

    fn invariantLast(last: ?*NodeBase, wanted: *NodeBase) void {
        if (last != wanted) @panic("unlinkDead answers the last child there is now");
    }

    fn close(self: *Model) void {
        while (self.children.items.len > 0) _ = self.remove(self.children.items.len - 1);
    }

    fn expectItem(self: *Model, index: u32) !void {
        const wanted: ?*NodeBase = if (index < self.children.items.len) self.children.items[index] else null;
        // `itemHere` first: it keeps nothing `item` would find.
        try testing.expectEqual(wanted, child_index.itemHere(self.parent, index));
        try testing.expectEqual(wanted, child_index.item(self.parent, index));
    }

    /// A run is the children from `index` on, and leaves the cursor at its last one.
    fn expectRun(self: *Model, index: u32, room: usize) !void {
        var given: [70]*const NodeBase = undefined;
        const wanted = self.children.items[@min(index, self.children.items.len)..];
        const count = child_index.run(self.parent, index, given[0..room]);
        try testing.expectEqual(@min(wanted.len, room), count);
        for (given[0..count], wanted[0..count]) |child, other| try testing.expect(child == other);
        if (count > 1) if (child_index.keptCursor(self.parent)) |at| try testing.expectEqual(index + count - 1, at);
    }

    /// The cursor, where there is one, is the child at its index.
    fn expectCursor(self: *Model, wanted: ?u32) !void {
        try testing.expectEqual(wanted, child_index.keptCursor(self.parent));
        if (wanted) |index| try testing.expectEqual(self.children.items[index], dom.node_rare_data.get(self.parent.rare, .child_cursor).?);
    }
};

test "a seeded sequence of changes and reads: the kept count and every index agree with the children" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var pool: [64]*NodeBase = undefined;
    for (&pool) |*n| n.* = try nodes.bare(.text);
    var free_buffer: [64]*NodeBase = undefined;
    var free: std.ArrayListUnmanaged(*NodeBase) = .initBuffer(&free_buffer);
    for (pool) |n| free.appendAssumeCapacity(n);
    var buffer: [64]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 0);
    defer model.close();

    var prng = std.Random.DefaultPrng.init(0x696e_7336_3533_4435);
    const random = prng.random();
    var counted = false;
    for (0..6_000) |_| {
        const len = model.children.items.len;
        switch (random.uintLessThan(u8, 9)) {
            0, 1, 2 => if (free.items.len > 0) {
                const at = switch (random.uintLessThan(u8, 3)) {
                    0 => 0,
                    1 => len,
                    else => random.uintAtMost(usize, len),
                };
                model.insert(at, free.pop().?);
            },
            3, 4 => if (len > 0) free.appendAssumeCapacity(model.remove(switch (random.uintLessThan(u8, 3)) {
                0 => 0,
                1 => len - 1,
                else => random.uintLessThan(usize, len),
            })),
            5 => {
                try testing.expectEqual(@as(u32, @intCast(len)), if (random.boolean()) child_index.lengthHere(model.parent) else child_index.length(model.parent));
                if (len > child_index.keep_above) counted = true;
            },
            6 => try model.expectRun(random.uintLessThan(u32, 70), random.uintAtMost(usize, 70)),
            else => try model.expectItem(random.uintLessThan(u32, 70)),
        }
        // Once counted, every change leaves the count right with no read between.
        if (counted) try testing.expectEqual(@as(?u32, @intCast(model.children.items.len)), child_index.keptLength(model.parent));
        if (child_index.keptCursor(model.parent)) |at| try model.expectCursor(at);
    }
    try testing.expect(counted);
}

test "the cursor moves with a change whose effect on its index is known, and goes with any other" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [40]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 30);
    defer model.close();
    const spare = try nodes.bare(.text);
    const other = try nodes.bare(.text);

    try testing.expectEqual(@as(u32, 30), child_index.length(model.parent));
    try model.expectItem(15);
    try model.expectCursor(15);
    // The last child out and in again: after the cursor (dom.insert-remove's removal).
    const last = model.remove(29);
    try model.expectCursor(15);
    model.insert(29, last);
    try model.expectCursor(15);
    // Before the cursor's child (the row's insertBefore of the child it just indexed).
    model.insert(15, spare);
    try model.expectCursor(16);
    // Just after it, and the child just before it out.
    model.insert(17, other);
    try model.expectCursor(16);
    _ = model.remove(15);
    try model.expectCursor(15);
    // The child just after it out.
    _ = model.remove(16);
    try model.expectCursor(15);
    // A new first child, and the first child out.
    model.insert(0, spare);
    try model.expectCursor(16);
    _ = model.remove(0);
    try model.expectCursor(15);
    // The cursor's own child out: the child that takes its index.
    model.insert(15, spare);
    try model.expectItem(15);
    _ = model.remove(15);
    try model.expectCursor(15);
    // The same at the end: the child before it.
    try model.expectItem(29);
    const end = model.remove(29);
    try model.expectCursor(28);
    model.insert(29, end);
    // Somewhere else: its index is not known, so there is no cursor.
    try model.expectItem(20);
    model.insert(5, spare);
    try model.expectCursor(null);
    try model.expectItem(20);
    _ = model.remove(5);
    try model.expectCursor(null);
    try testing.expectEqual(@as(?u32, 30), child_index.keptLength(model.parent));
}

test "an only child read by index and removed leaves no cursor and a count of none" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [12]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 12);
    defer model.close();
    try testing.expectEqual(@as(u32, 12), child_index.length(model.parent));
    try model.expectItem(11);
    while (model.children.items.len > 1) _ = model.remove(0);
    try model.expectCursor(0);
    _ = model.remove(0);
    try model.expectCursor(null);
    try testing.expectEqual(@as(?u32, 0), child_index.keptLength(model.parent));
    try testing.expectEqual(@as(u32, 0), child_index.length(model.parent));
    try model.expectItem(0);
}

test "a parent of a few children is walked, and its block holds nothing for it" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [16]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, child_index.keep_above);
    defer model.close();
    try testing.expectEqual(@as(u32, child_index.keep_above), child_index.length(model.parent));
    for (0..child_index.keep_above + 2) |i| try model.expectItem(@intCast(i));
    try testing.expect(model.parent.rare.block() == null);
    // One more child, and the count is kept.
    model.insert(3, try nodes.bare(.text));
    try testing.expectEqual(@as(u32, child_index.keep_above + 1), child_index.length(model.parent));
    try testing.expectEqual(@as(?u32, child_index.keep_above + 1), child_index.keptLength(model.parent));
}

test "a list's length and items are answered where the call stands, as length and item answer them" {
    // From no child to more than a block keeps nothing for, and back; before anything is kept, and after.
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [20]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 0);
    defer model.close();
    for (0..16) |count| {
        try testing.expectEqual(@as(u32, @intCast(count)), child_index.lengthHere(model.parent));
        for (0..count + 2) |i| try model.expectItem(@intCast(i));
        try testing.expectEqual(@as(u32, @intCast(count)), child_index.lengthHere(model.parent));
        model.insert(count / 2, try nodes.bare(.text));
    }
    while (model.children.items.len > 0) {
        _ = model.remove(model.children.items.len / 2);
        const count = model.children.items.len;
        try testing.expectEqual(@as(u32, @intCast(count)), child_index.lengthHere(model.parent));
        for (0..count + 2) |i| try model.expectItem(@intCast(i));
    }
}

test "a read past the end counts the children it walked" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [20]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 20);
    defer model.close();
    try model.expectItem(20);
    try testing.expectEqual(@as(?u32, 20), child_index.keptLength(model.parent));
}

test "childNodes follows append, insertBefore, remove, moveBefore, replaceChildren and its subtree's teardown" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);
    const from = try nodes.element(document, "ul");
    const to = try nodes.element(document, "ul");
    _ = try interfaces.Node.call_appendChild(html, from);
    _ = try interfaces.Node.call_appendChild(html, to);
    var items: [12]*runtime.Instance = undefined;
    for (&items) |*slot| {
        slot.* = try nodes.element(document, "li");
        _ = try interfaces.Node.call_appendChild(from, slot.*);
    }
    const list = try interfaces.Node.get_childNodes(from);
    defer runtime.gc.onObjectFreed(list);
    const base = real_nodes.baseOf;
    try testing.expectEqual(@as(u32, 12), try interfaces.NodeList.get_length(list));
    try testing.expectEqual(items[10], (try interfaces.NodeList.call_item(list, 10)).?);

    // A change elsewhere in the document leaves both as they are.
    _ = try interfaces.Node.call_appendChild(to, try nodes.element(document, "li"));
    try testing.expectEqual(@as(?u32, 12), child_index.keptLength(base(from)));
    try testing.expectEqual(@as(?u32, 10), child_index.keptCursor(base(from)));

    // The DOM's own operations, each read with no count between.
    _ = try interfaces.Node.call_appendChild(from, try nodes.element(document, "li"));
    try testing.expectEqual(@as(?u32, 13), child_index.keptLength(base(from)));
    _ = try interfaces.Node.call_insertBefore(from, try nodes.element(document, "li"), items[0]);
    try testing.expectEqual(@as(?u32, 14), child_index.keptLength(base(from)));
    try testing.expectEqual(items[10], (try interfaces.NodeList.call_item(list, 11)).?);
    // The cursor's child moves to the other parent, whose own count is asked first.
    const to_list = try interfaces.Node.get_childNodes(to);
    defer runtime.gc.onObjectFreed(to_list);
    try interfaces.ParentNode.call_moveBefore(to, items[10], null);
    try testing.expectEqual(@as(?u32, 13), child_index.keptLength(base(from)));
    try testing.expectEqual(items[11], (try interfaces.NodeList.call_item(list, 11)).?);
    try testing.expectEqual(@as(u32, 2), try interfaces.NodeList.get_length(to_list));
    _ = try interfaces.Node.call_removeChild(from, items[11]);
    try testing.expectEqual(@as(u32, 12), try interfaces.NodeList.get_length(list));

    // The subtree leaves the document and is freed with its count and cursor kept.
    _ = try interfaces.NodeList.call_item(list, 9);
    try testing.expect(child_index.keptCursor(base(from)) != null);
    try interfaces.Node.set_textContent(from, real_nodes.str(""));
    try testing.expectEqual(@as(u32, 0), try interfaces.NodeList.get_length(list));
    try testing.expectEqual(@as(?u32, null), child_index.keptCursor(base(from)));
}

test "a parent whose block cannot grow is walked, and keeps nothing" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(failing.allocator());
    defer nodes.close();
    var buffer: [20]*NodeBase = undefined;
    var model = try Model.open(&nodes, &buffer, 20);
    defer model.close();
    failing.fail_index = failing.alloc_index;
    try testing.expectEqual(@as(u32, 20), child_index.length(model.parent));
    try model.expectItem(15);
    try testing.expectEqual(@as(?u32, null), child_index.keptLength(model.parent));
    try testing.expectEqual(@as(?u32, null), child_index.keptCursor(model.parent));
    failing.fail_index = std.math.maxInt(usize);
    try testing.expectEqual(@as(u32, 20), child_index.length(model.parent));
    try testing.expectEqual(@as(?u32, 20), child_index.keptLength(model.parent));
}

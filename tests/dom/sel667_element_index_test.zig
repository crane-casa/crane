//! A parent keeps the number of its children that are elements, and a place among them (dom.child_index `elements`), beside those of all
//! its children (ins653_child_index_test.zig). The two writers of the links move both.
//!
//! A seeded sequence of elements, texts and comments that come and go at every position, with reads by count, by number, in runs and by
//! element between them, against a plain array; and where the place is after each kind of change.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");
const child_index = dom.child_index;
const elements = child_index.elements;
const NodeBase = dom.NodeBase;

const Model = struct {
    parent: *NodeBase,
    children: std.ArrayListUnmanaged(*NodeBase),

    fn insert(self: *Model, at: usize, child: *NodeBase) void {
        const before: ?*NodeBase = if (at == self.children.items.len) null else self.children.items[at];
        child.parent_node = self.parent;
        if (before == null and at % 2 == 1) self.parent.linkLast(child) else self.parent.linkChildBefore(child, before);
        self.children.insertAssumeCapacity(at, child);
    }

    fn remove(self: *Model, at: usize) *NodeBase {
        const child = self.children.orderedRemove(at);
        self.parent.unlinkChild(child);
        child.parent_node = null;
        return child;
    }

    /// The elements among them, in order.
    fn want(self: *const Model, buffer: *[64]*NodeBase) []*NodeBase {
        var count: usize = 0;
        for (self.children.items) |child| if (child.node_type == NodeBase.ELEMENT_NODE) {
            buffer[count] = child;
            count += 1;
        };
        return buffer[0..count];
    }

    fn close(self: *Model) void {
        while (self.children.items.len > 0) _ = self.remove(self.children.items.len - 1);
    }
};

test "a seeded sequence of changes and reads: the kept number of elements and every place agree with the children" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    for ([_]u64{ 1, 2, 3 }, [_]u32{ 1, 3, 12 }) |seed, others| {
        var pool: [64]*NodeBase = undefined;
        // One element among `others` of another kind, from none to nearly all.
        for (&pool, 0..) |*n, i| n.* = try nodes.bare(if (i % (others + 1) == 0 or others == 1 and i % 7 != 0) .element else if (i % 3 == 0) .comment else .text);
        var free_buffer: [64]*NodeBase = undefined;
        var free: std.ArrayListUnmanaged(*NodeBase) = .initBuffer(&free_buffer);
        for (pool) |n| free.appendAssumeCapacity(n);
        var buffer: [64]*NodeBase = undefined;
        var model: Model = .{ .parent = try nodes.bare(.element), .children = .initBuffer(&buffer) };
        defer model.close();

        var prng = std.Random.DefaultPrng.init(0x7365_6c36_3637 + seed);
        const random = prng.random();
        for (0..6_000) |_| {
            const len = model.children.items.len;
            var room: [64]*NodeBase = undefined;
            switch (random.uintLessThan(u8, 10)) {
                0, 1, 2 => if (free.items.len > 0) model.insert(switch (random.uintLessThan(u8, 3)) {
                    0 => 0,
                    1 => len,
                    else => random.uintAtMost(usize, len),
                }, free.swapRemove(random.uintLessThan(usize, free.items.len))),
                3, 4 => if (len > 0) free.appendAssumeCapacity(model.remove(switch (random.uintLessThan(u8, 3)) {
                    0 => 0,
                    1 => len - 1,
                    else => random.uintLessThan(usize, len),
                })),
                5 => try testing.expectEqual(@as(u32, @intCast(model.want(&room).len)), if (random.boolean()) elements.lengthHere(model.parent) else elements.length(model.parent)),
                6 => {
                    const wanted = model.want(&room);
                    if (wanted.len == 0) continue;
                    const at = random.uintLessThan(usize, wanted.len);
                    try testing.expectEqual(@as(u32, @intCast(at)), elements.indexOf(model.parent, wanted[at]));
                },
                7 => {
                    const from = random.uintLessThan(u32, 70);
                    var given: [70]*const NodeBase = undefined;
                    const many = random.uintAtMost(usize, 70);
                    const all = model.want(&room);
                    const wanted = all[@min(from, all.len)..];
                    const count = elements.run(model.parent, from, given[0..many]);
                    try testing.expectEqual(@min(wanted.len, many), count);
                    for (given[0..count], wanted[0..count]) |one, other| try testing.expect(one == other);
                },
                else => {
                    const wanted = model.want(&room);
                    const at = random.uintLessThan(u32, 70);
                    const one: ?*NodeBase = if (at < wanted.len) wanted[at] else null;
                    try testing.expectEqual(one, elements.itemHere(model.parent, at));
                    try testing.expectEqual(one, elements.item(model.parent, at));
                },
            }
            // What is kept is right with no read between, and so is what is kept of all the children.
            const wanted = model.want(&room);
            if (elements.keptLength(model.parent)) |count| try testing.expectEqual(@as(u32, @intCast(wanted.len)), count);
            if (elements.keptCursor(model.parent)) |at| try testing.expectEqual(wanted[at], dom.node_rare_data.get(model.parent.rare, .element_cursor).?);
            if (child_index.keptLength(model.parent)) |count| try testing.expectEqual(@as(u32, @intCast(model.children.items.len)), count);
        }
        try testing.expect(elements.keptLength(model.parent) != null);
    }
}

test "the place among the elements moves with a change beside it, over the text that stands between two" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [64]*NodeBase = undefined;
    var model: Model = .{ .parent = try nodes.bare(.element), .children = .initBuffer(&buffer) };
    defer model.close();
    // An element and a text, twenty times.
    for (0..20) |_| {
        model.insert(model.children.items.len, try nodes.bare(.element));
        model.insert(model.children.items.len, try nodes.bare(.text));
    }
    try testing.expectEqual(20, elements.length(model.parent));
    try testing.expectEqual(model.children.items[20], elements.item(model.parent, 10).?);
    // The first element goes, and the text behind it.
    const first = model.remove(0);
    try testing.expectEqual(9, elements.keptCursor(model.parent).?);
    const text = model.remove(0);
    try testing.expectEqual(9, elements.keptCursor(model.parent).?);
    // They come back.
    model.insert(0, text);
    model.insert(0, first);
    try testing.expectEqual(10, elements.keptCursor(model.parent).?);
    try testing.expectEqual(20, elements.keptLength(model.parent).?);
    // The one the place is at goes: the next one has its number.
    const at = model.remove(20);
    try testing.expectEqual(10, elements.keptCursor(model.parent).?);
    try testing.expectEqual(model.children.items[21], dom.node_rare_data.get(model.parent.rare, .element_cursor).?);
    // It comes back in front of that one's text, and behind it.
    model.insert(20, at);
    try testing.expectEqual(11, elements.keptCursor(model.parent).?);
    _ = model.remove(20);
    model.insert(22, at);
    try testing.expectEqual(10, elements.keptCursor(model.parent).?);
    // A text beside it is no element.
    model.insert(21, try nodes.bare(.text));
    try testing.expectEqual(10, elements.keptCursor(model.parent).?);
    try testing.expectEqual(20, elements.keptLength(model.parent).?);
    // An element far from it, with elements on both its sides: the place goes, and the number stays.
    const far = model.remove(4);
    try testing.expectEqual(null, elements.keptCursor(model.parent));
    try testing.expectEqual(19, elements.keptLength(model.parent).?);
    model.insert(4, far);
    try testing.expectEqual(20, elements.keptLength(model.parent).?);
}

test "a parent of a few children keeps nothing of its elements" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var buffer: [64]*NodeBase = undefined;
    var model: Model = .{ .parent = try nodes.bare(.element), .children = .initBuffer(&buffer) };
    defer model.close();
    for (0..child_index.keep_above) |i| model.insert(i, try nodes.bare(if (i % 2 == 0) .element else .text));
    try testing.expectEqual(4, elements.length(model.parent));
    for (0..6) |at| _ = elements.item(model.parent, @intCast(at));
    try testing.expectEqual(null, elements.keptLength(model.parent));
    try testing.expectEqual(null, elements.keptCursor(model.parent));
    // One element behind many texts is a walk to keep something for.
    for (0..30) |_| model.insert(0, try nodes.bare(.text));
    try testing.expectEqual(4, elements.length(model.parent));
    try testing.expectEqual(4, elements.keptLength(model.parent).?);
}

//! What goes before the walk that frees a tree (dom.read_ahead.Scout; GitHub #1995) asks for the nodes that the walk comes to, in its order,
//! eight before it, whatever shape the tree has. (That the walk frees what it should, with the scout before it, is what the tests of teardowns
//! hold: shadow trees and templates in one another, slices that end anywhere, chains.)
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const NodeBase = h.dom.NodeBase;
const Scout = h.dom.read_ahead.Scout;

const setup =
    \\let seed = 0x1995;
    \\const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
    \\const shapes = {
    \\  flat: () => 0,
    \\  deep: (homes) => homes.length - 1,
    \\  combs: (homes, i) => i % 2 ? homes.length - 1 : Math.max(0, homes.length - 2),
    \\  wide: (homes) => homes.length >> 1,
    \\  any: (homes) => next(homes.length),
    \\};
    \\globalThis.made = (count, shape) => {
    \\  const homes = [document.createElement('div')];
    \\  for (let i = 1; i < count; i++) {
    \\    const node = i % 5 === 1 ? document.createTextNode('a text long enough for a block of its own ' + i) : document.createElement(['div', 'p', 'b', 'i', 'span'][i % 5]);
    \\    homes[shapes[shape](homes, i)].append(node); if (node.nodeType === 1) homes.push(node);
    \\  }
    \\  return homes[0];
    \\};
;

/// The nodes below `root` in the order in which a walk from the end frees them: a child before its parent, the last before the one before it.
fn fromTheEnd(list: *std.ArrayList(*NodeBase), root: *NodeBase) !void {
    var at = root;
    while (at.lastChild()) |child| at = child;
    while (at != root) {
        try list.append(testing.allocator, at);
        if (at.previousSibling()) |previous| {
            at = previous;
            while (at.lastChild()) |child| at = child;
        } else at = at.parent_node.?;
    }
}

fn goesTheWalksWay() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(setup);
    for ([_]usize{ 2, 5, 9, 10, 11, 300 }) |count| for ([_][]const u8{ "flat", "deep", "combs", "wide", "any" }) |shape| {
        errdefer std.debug.print("{d} nodes, {s}\n", .{ count, shape });
        var source: [128]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source, "globalThis.root = made({d}, '{s}');", .{ count, shape }));
        var order: std.ArrayList(*NodeBase) = .empty;
        defer order.deinit(testing.allocator);
        try fromTheEnd(&order, try page.node("root"));
        try testing.expectEqual(count - 1, order.items.len);
        var scout: Scout = .{};
        for (order.items, 0..) |node, i| {
            scout.passes(node);
            const there = @min(i + 8, order.items.len - 1);
            errdefer std.debug.print("at the {d}th\n", .{i});
            try testing.expectEqual(there - i, scout.lead);
            try testing.expectEqual(order.items[there], scout.at);
        }
    };
}

test "rows1: the scout is eight nodes before the walk that frees a tree, on its way, in any shape of tree" {
    try h.onFreshThread(goesTheWalksWay);
}

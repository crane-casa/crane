//! A list gives its nodes in runs, and says where a node is (GitHub #864): the holds of a static one (node_holds.Holder) and the links of
//! a collection (live_collections). From every start and for every room they give what an index at a time gives, and nothing from a
//! node on that is gone. (A parent's children: ins653_child_index_test.zig.)

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;
const live_collections = dom.live_collections;

const count = 9;

/// `list` beside `nodes`, the ones it was made of; the one at `gone` stands no more.
fn expectRuns(list: anytype, nodes: []const *NodeBase, gone: ?usize) !void {
    var given: [count + 3]*const NodeBase = undefined;
    for (0..nodes.len + 2) |from| {
        const end = if (gone) |at| if (at >= from) at else nodes.len else nodes.len;
        const wanted = nodes[@min(from, end)..end];
        for (0..given.len + 1) |room| {
            errdefer std.debug.print("from {d}, room for {d}\n", .{ from, room });
            const written = list.run(from, given[0..room]);
            try testing.expectEqual(@min(wanted.len, room), written);
            for (given[0..written], wanted[0..written]) |node, other| try testing.expect(node == other);
        }
        for (nodes, 0..) |node, at| {
            errdefer std.debug.print("the node at {d} from {d}\n", .{ at, from });
            try testing.expectEqual(if (from > at or gone == at) null else @as(?u32, @intCast(at)), list.placeOf(node, from));
        }
    }
}

const Links = struct {
    links: []const live_collections.Link,

    fn run(self: Links, from: usize, nodes: []*const NodeBase) u32 {
        return live_collections.runOf(self.links, from, nodes);
    }

    fn placeOf(self: Links, node: *const NodeBase, from: usize) ?u32 {
        return live_collections.placeOf(self.links, node, from);
    }
};

test "a run of a static list's nodes is what an index at a time gives" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var bases: [count]*NodeBase = undefined;
    for (&bases) |*base| base.* = try nodes.bare(.text);
    var holder: dom.node_holds.Holder = .init(testing.allocator);
    defer holder.release();
    try expectRuns(&holder, &.{}, null);
    try holder.hold(*NodeBase, &bases);
    try expectRuns(&holder, &bases, null);
    try testing.expectEqual(null, holder.placeOf(try nodes.bare(.text), 0));
    for (0..count) |at| {
        // The generation a hold of a node that was freed and whose slot has another now has.
        holder.holds[at].generation +%= 1;
        defer holder.holds[at].generation -%= 1;
        try expectRuns(&holder, &bases, at);
    }
}

test "a run of a collection's links is what an index at a time gives" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    var bases: [count]*NodeBase = undefined;
    var links: [count]live_collections.Link = undefined;
    for (&bases, &links) |*base, *link| {
        base.* = try nodes.bare(.element);
        link.* = .to(base.*.instance());
    }
    try expectRuns(Links{ .links = &.{} }, &.{}, null);
    try expectRuns(Links{ .links = &links }, &bases, null);
    try testing.expectEqual(null, live_collections.placeOf(&links, try nodes.bare(.element), 0));
    for (0..count) |at| {
        links[at].generation +%= 1;
        defer links[at].generation -%= 1;
        try expectRuns(Links{ .links = &links }, &bases, at);
    }
}

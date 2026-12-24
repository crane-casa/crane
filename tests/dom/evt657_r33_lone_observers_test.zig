//! Lane evt657 round 33 (GitHub #947): a node's registered observer list is its entries, linked, and nothing beside them; alone
//! it is the word of the node's rare data (dom.node_rare_data Holder), as a listener list is (evt657_r19_lone_list_test.zig). It
//! had a block for its two ends, and the node one for where that is: two allocations of each node that a page observes, most of
//! which are observed once and have nothing else rare.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;
const RegisteredObserver = dom.node_base.RegisteredObserverType;
const ObserverRegistration = dom.node_base.ObserverRegistration;
const rare_data = dom.node_rare_data;

/// Observers that are nothing but their addresses: a registration's own are not read here.
const Observers = struct {
    slots: [8]u64 = @splat(0),

    fn registration(self: *Observers, index: usize) RegisteredObserver {
        return RegisteredObserver.initFromPtr(@ptrCast(&self.slots[index]), .{ .attributes = true });
    }

    fn indexOf(self: *const Observers, registered: *const RegisteredObserver) usize {
        return (@intFromPtr(registered.getObserverPtr()) - @intFromPtr(&self.slots[0])) / @sizeOf(u64);
    }

    fn expect(self: *const Observers, node: *const NodeBase, expected: []const usize) !void {
        var seen: [64]usize = undefined;
        var count: usize = 0;
        var entries = node.registeredObservers();
        while (entries.next()) |registered| : (count += 1) seen[count] = self.indexOf(registered);
        try testing.expectEqualSlices(usize, expected, seen[0..count]);
        try testing.expectEqual(expected.len > 0, node.hasRegisteredObservers());
    }
};

test "evt657 r33: a node that is observed and has nothing else rare has no block, and is as it was when nobody observes it" {
    var observers: Observers = .{};
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const node = try nodes.bare(.element);
    // One whose memory is the observer's, and one of the node's.
    var own: ObserverRegistration = .{ .registered = observers.registration(0) };
    try node.linkRegisteredObserver(&own);
    try testing.expect(node.rare.block() == null and !node.rare.isEmpty());
    try observers.expect(node, &.{0});
    const second = try node.appendRegisteredObserver(observers.registration(1));
    try testing.expect(node.rare.block() == null);
    try observers.expect(node, &.{ 0, 1 });
    node.unlinkRegisteredObserver(&own.registered);
    try observers.expect(node, &.{1});
    node.removeRegisteredObserver(second);
    try testing.expect(node.rare.isEmpty());
    try observers.expect(node, &.{});
}

/// A field of a node's rare data that is put beside the list, and where the list is afterwards.
const Beside = enum { nothing, name };

test "evt657 r33: a registered observer list keeps its order, whichever entry goes, alone and in a block" {
    var random_state = std.Random.DefaultPrng.init(testing.random_seed);
    const random = random_state.random();
    var observers: Observers = .{};
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    for ([_]Beside{ .nothing, .name }) |beside| for (0..20) |_| {
        const node = try nodes.bare(.element);
        var entries: [32]*RegisteredObserver = undefined;
        var order: [32]usize = undefined;
        var count: usize = 0;
        // The other field comes at any time: it takes the list into its block.
        const comes_at = random.uintLessThan(usize, 100);
        for (0..200) |step| {
            if (beside == .name and step == comes_at) try node.setStaticNodeName("EMBED");
            if (count < entries.len and (count == 0 or random.boolean())) {
                const observer = random.uintLessThan(usize, observers.slots.len);
                entries[count] = try node.appendRegisteredObserver(observers.registration(observer));
                order[count] = observer;
                count += 1;
            } else {
                const at = random.uintLessThan(usize, count);
                node.removeRegisteredObserver(entries[at]);
                std.mem.copyForwards(*RegisteredObserver, entries[at .. count - 1], entries[at + 1 .. count]);
                std.mem.copyForwards(usize, order[at .. count - 1], order[at + 1 .. count]);
                count -= 1;
            }
            try observers.expect(node, order[0..count]);
            try testing.expectEqual(beside == .name and step >= comes_at, node.rare.block() != null);
        }
        while (count > 0) : (count -= 1) node.removeRegisteredObserver(entries[count - 1]);
        try testing.expectEqual(beside == .nothing, node.rare.isEmpty());
        if (beside == .name) try testing.expectEqualStrings("EMBED", node.nodeName());
    };
}

test "evt657 r33: what a walk of the list was given last may go before it goes on" {
    var observers: Observers = .{};
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const node = try nodes.bare(.element);
    for (0..observers.slots.len) |i| _ = try node.appendRegisteredObserver(observers.registration(i));
    var entries = node.registeredObservers();
    var at: usize = 0;
    while (entries.next()) |registered| : (at += 1) {
        try testing.expectEqual(at, observers.indexOf(registered));
        if (at % 3 != 1) node.removeRegisteredObserver(registered);
    }
    try testing.expectEqual(observers.slots.len, at);
    try observers.expect(node, &.{ 1, 4, 7 });
    entries = node.registeredObservers();
    while (entries.next()) |registered| node.removeRegisteredObserver(registered);
    try testing.expect(node.rare.isEmpty());
}

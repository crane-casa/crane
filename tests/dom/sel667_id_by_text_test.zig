//! An element is found by its ID with one look-up: the place of an ID in its tree's map is chosen by the text, and the text is
//! compared with the value's there (dom.tree_ordered_map `Place`; lane sel667, GitHub #551). Before, the text was first looked
//! up in the table of attribute values for its number, and the number in the map.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");
const Instance = real_nodes.Instance;
const str = real_nodes.str;

fn found(document: *Instance, id: []const u8) !?*Instance {
    return interfaces.NonElementParentNode.call_getElementById(document, str(id));
}

/// The direct member's look-up: what script's call does, or null when it leaves the call to the generic one.
fn direct(document: *Instance, id: []const u8) !?*const dom.NodeBase {
    const Kept = dom.CallText.Kept(256);
    var kept: Kept = .of(id);
    return dom.tree_ordered_map.knownElementById(dom.instance_bridge.getNodeBase(document).?, &kept.text);
}

const Page = struct {
    nodes: real_nodes.Nodes,
    document: *Instance,
    body: *Instance,

    fn open(self: *Page) !void {
        try self.nodes.open(testing.allocator);
        self.document = try self.nodes.document();
        self.body = try self.nodes.element(self.document, "body");
        try self.nodes.append(self.document, self.body);
    }

    fn add(self: *Page, id: []const u8) !*Instance {
        const element = try self.nodes.element(self.document, "p");
        try self.nodes.setAttribute(element, "id", id);
        try self.nodes.append(self.body, element);
        return element;
    }

    fn finds(self: *Page) usize {
        return dom.attribute_values.tableOf(runtime.BrowserScope.ofInstance(self.document)).?.finds;
    }
};

test "a look-up by ID asks the table of values nothing, whether an element has the ID or not" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.open();
    defer page.nodes.close();
    const long = "an-identifier-of-more-than-sixteen-bytes";
    const one = try page.add("one");
    const of_long = try page.add(long);
    _ = try page.add("two");
    _ = try page.add("two");
    // An attribute has the value, and no element has it as its ID.
    try page.nodes.setAttribute(one, "title", "titled");
    const base = dom.instance_bridge.getNodeBase;
    const before = page.finds();
    try testing.expectEqual(base(one).?, (try direct(page.document, "one")).?);
    try testing.expectEqual(base(of_long).?, (try direct(page.document, long)).?);
    try testing.expectEqual(null, try direct(page.document, "titled"));
    try testing.expectEqual(null, try direct(page.document, "none"));
    try testing.expectEqual(null, try direct(page.document, ""));
    // The first of two in tree order is the generic look-up's to find, once.
    try testing.expectError(error.AskGeneric, direct(page.document, "two"));
    try testing.expectEqual(0, page.finds() - before);
}

test "two IDs whose hashes choose one place, and have its half in common, are two IDs" {
    // Among some two hundred thousand texts a few pairs have the same 32 bits.
    var by_half: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer by_half.deinit(testing.allocator);
    try by_half.ensureTotalCapacity(testing.allocator, 400_000);
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    const pair: [2][]const u8 = for (0..400_000) |i| {
        const text = try std.fmt.bufPrint(&second, "id-{x}", .{i});
        const known = by_half.getOrPutAssumeCapacity(@truncate(dom.attribute_values.hashOf(text)));
        if (known.found_existing) break .{ try std.fmt.bufPrint(&first, "id-{x}", .{known.value_ptr.*}), text };
        known.value_ptr.* = @intCast(i);
    } else return error.NoPairFound;
    var page: Page = undefined;
    try page.open();
    defer page.nodes.close();
    const a = try page.add(pair[0]);
    try testing.expectEqual(a, try found(page.document, pair[0]));
    try testing.expectEqual(null, try found(page.document, pair[1]));
    try testing.expectEqual(null, try direct(page.document, pair[1]));
    const b = try page.add(pair[1]);
    for (0..2) |_| {
        try testing.expectEqual(a, try found(page.document, pair[0]));
        try testing.expectEqual(b, try found(page.document, pair[1]));
    }
    // One goes, and comes back.
    _ = try interfaces.Node.call_removeChild(page.body, a);
    try testing.expectEqual(null, try found(page.document, pair[0]));
    try testing.expectEqual(b, try found(page.document, pair[1]));
    try page.nodes.append(page.body, a);
    try testing.expectEqual(a, try found(page.document, pair[0]));
    try page.nodes.setAttribute(b, "id", pair[0]);
    try testing.expectEqual(null, try found(page.document, pair[1]));
    try testing.expectEqual(b, try found(page.document, pair[0]));
}

test "after any changes of IDs, of the elements that have them and of the values beside them, each ID finds the first element that has it" {
    var page: Page = undefined;
    try page.open();
    defer page.nodes.close();
    var random: std.Random.DefaultPrng = .init(551);
    const rand = random.random();
    var elements: [40]*Instance = undefined;
    for (&elements) |*element| element.* = try page.nodes.element(page.document, "p");
    // The page's own record of who is where and has what.
    var ids: [elements.len]?u32 = @splat(null);
    var in_page: [elements.len]bool = @splat(false);
    var order: std.ArrayList(usize) = .empty;
    defer order.deinit(testing.allocator);
    var buffer: [64]u8 = undefined;
    for (0..6_000) |step| {
        const at = rand.uintLessThan(usize, elements.len);
        const element = elements[at];
        switch (rand.uintLessThan(u32, 10)) {
            0...3 => {
                const id = rand.uintLessThan(u32, 60);
                try page.nodes.setAttribute(element, "id", textOf(&buffer, id));
                ids[at] = id;
            },
            4 => {
                try interfaces.Element.call_removeAttribute(element, str("id"));
                ids[at] = null;
            },
            // A value beside the IDs: its record takes the number of one that went.
            5 => try page.nodes.setAttribute(element, "title", try std.fmt.bufPrint(&buffer, "title {d}", .{step})),
            6...8 => if (!in_page[at]) {
                try page.nodes.append(page.body, element);
                in_page[at] = true;
                try order.append(testing.allocator, at);
            },
            else => if (in_page[at]) {
                _ = try interfaces.Node.call_removeChild(page.body, element);
                in_page[at] = false;
                _ = order.orderedRemove(std.mem.indexOfScalar(usize, order.items, at).?);
            },
        }
        const asked = rand.uintLessThan(u32, 60);
        const want: ?*Instance = for (order.items) |i| {
            if (ids[i] == asked) break elements[i];
        } else null;
        const text = textOf(&buffer, asked);
        const by_direct = direct(page.document, text) catch |err| switch (err) {
            error.AskGeneric => null,
        };
        if (by_direct) |node| try testing.expectEqual(want.?, node.registeredInstance().?);
        try testing.expectEqual(want, try found(page.document, text));
        try testing.expectEqual(if (want) |one| dom.instance_bridge.getNodeBase(one).? else null, try direct(page.document, text));
    }
}

/// The 60 IDs, short and long ones.
fn textOf(buffer: []u8, id: u32) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}{d}", .{ if (id % 3 == 0) "a-long-identifier-of-a-component-" else "c-", id }) catch unreachable;
}

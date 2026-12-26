//! Lane bst598 (GitHub #1286): what the list of the elements that wait for a definition holds (dom.waiting_elements). tests/html/bst598_waiting_elements_test.zig
//! has what a page sees of it.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const List = dom.waiting_elements.List;

/// A registry whose own every element is.
const Every = struct {
    pub fn has(_: Every, _: *dom.NodeBase) bool {
        return true;
    }
};

fn take(list: *List, document: *runtime.Instance, name: []const u8, out: *std.ArrayListUnmanaged(*dom.NodeBase)) !void {
    out.clearRetainingCapacity();
    try list.take(testing.allocator, real_nodes.baseOf(document), name, Every{}, out);
}

test "a page that puts in and drops elements that wait, without end, has a list no longer than twice what waits" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    var list: List = .{};
    defer list.clear(&nodes.scope, testing.allocator);
    var out: std.ArrayListUnmanaged(*dom.NodeBase) = .empty;
    defer out.deinit(testing.allocator);

    // Nobody is noted before the first definition, which finds what is there by itself.
    const early = try nodes.element(document, "x-w");
    try nodes.append(html, early);
    list.note(testing.allocator, early);
    try testing.expectEqual(@as(usize, 0), list.length());
    try take(&list, document, "x-other", &out);
    try testing.expectEqual(@as(usize, 0), out.items.len);
    try testing.expectEqual(@as(usize, 1), list.length());

    var live: [20]*runtime.Instance = undefined;
    for (&live) |*element| {
        element.* = try nodes.element(document, "x-w");
        try nodes.append(html, element.*);
        list.note(testing.allocator, element.*);
    }
    for (0..3000) |turn| {
        const element = &live[turn % live.len];
        _ = try interfaces.Node.call_removeChild(html, element.*);
        // One in three comes back, the others are freed.
        if (turn % 3 != 0) {
            dom.node_creation.destroyUninserted(element.*);
            element.* = try nodes.element(document, "x-w");
        }
        try nodes.append(html, element.*);
        list.note(testing.allocator, element.*);
        try testing.expect(list.length() <= 2 * (live.len + 1) + 32);
    }

    // Each once, as they stand.
    try take(&list, document, "x-w", &out);
    try testing.expectEqual(live.len + 1, out.items.len);
    var at = real_nodes.baseOf(html).firstChild();
    for (out.items) |node| {
        try testing.expectEqual(at.?, node);
        at = node.next_sibling;
    }
    try testing.expectEqual(null, at);
    try testing.expectEqual(@as(usize, 0), list.length());
}

test "the names of the elements that a list has go with it" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    var list: List = .{};
    var out: std.ArrayListUnmanaged(*dom.NodeBase) = .empty;
    defer out.deinit(testing.allocator);
    try take(&list, document, "x-other", &out);
    const element = try nodes.element(document, "x-seen");
    try nodes.append(html, element);
    list.note(testing.allocator, element);
    _ = try interfaces.Node.call_removeChild(html, element);
    dom.node_creation.destroyUninserted(element);
    // The element has gone, and its name is the list's.
    try testing.expect(dom.element_name.mayNameHtml(&nodes.scope, "x-seen"));
    try take(&list, document, "x-seen", &out);
    try testing.expectEqual(@as(usize, 0), out.items.len);
    try testing.expect(!dom.element_name.mayNameHtml(&nodes.scope, "x-seen"));

    const other = try nodes.element(document, "x-left");
    try nodes.append(html, other);
    list.note(testing.allocator, other);
    _ = try interfaces.Node.call_removeChild(html, other);
    dom.node_creation.destroyUninserted(other);
    list.clear(&nodes.scope, testing.allocator);
    try testing.expect(!dom.element_name.mayNameHtml(&nodes.scope, "x-left"));
}

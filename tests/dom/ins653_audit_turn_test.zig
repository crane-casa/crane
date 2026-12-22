//! The Debug audit of dom.node_steps calls the steps a dispatch skipped, and fails when one acts. It holds each to the
//! moment its turn came: a step after it can give the document what it was skipped for the want of (GitHub #653).
//!
//! That is what a style element does with its first url(): its own children changed step gives the document its first style
//! resource, and the generic step for documents that have one comes before it, when there was nothing for it to do. The
//! audit asked it again after the whole dispatch, found that it acted, and ended the process. A page's own case:
//! tests/html/ins653_style_resources_fact_test.zig.

const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const dom = @import("dom");
const real_nodes = @import("real_nodes.zig");

const NodeBase = dom.NodeBase;

/// Steps for the documents that have a fact, which act in them, and the ones that give a document the fact, once.
const Fact = struct {
    var acted: usize = 0;
    var due = false;

    fn ofDocument(node: *NodeBase) *bool {
        return &node.getNodeDocument().?.documentBits().top_layer_seen;
    }

    fn act(node: *NodeBase) bool {
        if (!ofDocument(node).*) return false;
        acted += 1;
        return true;
    }

    fn give(node: *NodeBase) bool {
        if (!due) return false;
        due = false;
        ofDocument(node).* = true;
        return true;
    }

    fn childrenChanged(parent: *NodeBase, _: dom.mutation.ChildrenChange) bool {
        return act(parent);
    }

    fn giveAtChildrenChanged(parent: *NodeBase, _: dom.mutation.ChildrenChange) bool {
        return give(parent);
    }

    fn removing(node: *NodeBase, _: ?*NodeBase) bool {
        return act(node);
    }

    fn giveAtRemoving(node: *NodeBase, _: ?*NodeBase) bool {
        return give(node);
    }
};

test "a step skipped for a fact its document has not is audited in its turn, before a step that gives the fact" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    _ = try interfaces.Node.call_appendChild(document, html);
    const seen = real_nodes.baseOf(document).documentBits();
    defer Fact.due = false;

    // Given by a step after it in the same phase, and by one of the later phase.
    for ([_]dom.node_steps.Phase{ .before_kind, .after_kind }) |phase| {
        const registries = dom.mutation.overrideRegistriesForTest();
        defer registries.restore();
        dom.node_steps.registerChildrenChanged(.{ .run = &Fact.childrenChanged, .filter = .{ .top_layer_seen = true }, .phase = .before_kind });
        dom.node_steps.registerChildrenChanged(.{ .run = &Fact.giveAtChildrenChanged, .phase = phase });
        seen.top_layer_seen = false;
        Fact.acted = 0;
        Fact.due = true;
        const child = try nodes.element(document, "p");
        _ = try interfaces.Node.call_appendChild(html, child);
        try testing.expect(seen.top_layer_seen);
        try testing.expectEqual(@as(usize, 0), Fact.acted);
        // From the next change on the step is this document's: once a change.
        _ = try interfaces.Node.call_appendChild(html, try nodes.element(document, "p"));
        try testing.expectEqual(@as(usize, 1), Fact.acted);
    }

    // A removal's steps, the same.
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerRemoving(.{ .run = &Fact.removing, .filter = .{ .top_layer_seen = true }, .phase = .before_kind });
    dom.node_steps.registerRemoving(.{ .run = &Fact.giveAtRemoving, .phase = .after_kind });
    const last = try nodes.element(document, "p");
    _ = try interfaces.Node.call_appendChild(html, last);
    seen.top_layer_seen = false;
    Fact.acted = 0;
    Fact.due = true;
    _ = try interfaces.Node.call_removeChild(html, last);
    try testing.expect(seen.top_layer_seen);
    try testing.expectEqual(@as(usize, 0), Fact.acted);
}

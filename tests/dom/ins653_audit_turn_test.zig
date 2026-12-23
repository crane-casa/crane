//! The Debug audit of dom.node_steps calls the steps a dispatch skipped, and fails when one acts. It holds each to the
//! moment its turn came: a step after it can give the document what it was skipped for the want of (GitHub #653).
//!
//! That is what a style element does with its first url(): its own children changed step gives the document its first style
//! resource, and the generic step for documents that have one comes before it, when there was nothing for it to do. The
//! audit asked it again after the whole dispatch, found that it acted, and ended the process. A page's own case:
//! tests/html/ins653_style_resources_fact_test.zig.
//!
//! And a step that says it has nothing to do with a child's new data (`Generic.reads_data`) is skipped for that whatever its
//! filter says; the audit of the filters took it for one that the tables miss.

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

    fn act(node: *NodeBase) bool {
        if (!node.getNodeDocument().?.documentBits().use_trees_seen) return false;
        acted += 1;
        return true;
    }

    fn give(node: *NodeBase) bool {
        if (!due) return false;
        due = false;
        node.getNodeDocument().?.documentBits().use_trees_seen = true;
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
        dom.node_steps.registerChildrenChanged(.{ .run = &Fact.childrenChanged, .filter = .{ .use_trees_seen = true }, .phase = .before_kind });
        dom.node_steps.registerChildrenChanged(.{ .run = &Fact.giveAtChildrenChanged, .phase = phase });
        seen.use_trees_seen = false;
        Fact.acted = 0;
        Fact.due = true;
        const child = try nodes.element(document, "p");
        _ = try interfaces.Node.call_appendChild(html, child);
        try testing.expect(seen.use_trees_seen);
        try testing.expectEqual(@as(usize, 0), Fact.acted);
        // From the next change on the step is this document's: once a change.
        _ = try interfaces.Node.call_appendChild(html, try nodes.element(document, "p"));
        try testing.expectEqual(@as(usize, 1), Fact.acted);
    }

    // A removal's steps, the same.
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    dom.node_steps.registerRemoving(.{ .run = &Fact.removing, .filter = .{ .use_trees_seen = true }, .phase = .before_kind });
    dom.node_steps.registerRemoving(.{ .run = &Fact.giveAtRemoving, .phase = .after_kind });
    const last = try nodes.element(document, "p");
    _ = try interfaces.Node.call_appendChild(html, last);
    seen.use_trees_seen = false;
    Fact.acted = 0;
    Fact.due = true;
    _ = try interfaces.Node.call_removeChild(html, last);
    try testing.expect(seen.use_trees_seen);
    try testing.expectEqual(@as(usize, 0), Fact.acted);
}

/// A step for a child that came or went, in the documents that have a fact.
const Children = struct {
    var acted: usize = 0;
    var asked: usize = 0;

    fn changed(parent: *NodeBase, change: dom.mutation.ChildrenChange) bool {
        asked += 1;
        if (change == .replaced_data or !parent.getNodeDocument().?.documentBits().use_trees_seen) return false;
        acted += 1;
        return true;
    }
};

test "a step for a child that comes or goes is skipped for a child's new data, where its filter passes" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const html = try nodes.element(document, "html");
    try nodes.append(document, html);
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    // The generic member's dispatch.
    const generic = dom.node_steps.overrideDirectForTest(false);
    defer generic.restore();
    for ([_]dom.node_steps.Phase{ .before_kind, .after_kind }) |phase| {
        dom.node_steps.registerChildrenChanged(.{ .run = &Children.changed, .filter = .{ .connected = true, .use_trees_seen = true }, .phase = phase, .reads_data = false });
    }
    Children.acted = 0;
    for ([_]bool{ false, true }) |seen| {
        real_nodes.baseOf(document).documentBits().use_trees_seen = seen;
        const text = try nodes.text(document, "one");
        const before = Children.acted;
        // Both phases' steps run for the insertion and the removal where the document has the fact, and act for neither data.
        try nodes.append(html, text);
        try testing.expectEqual(before + @as(usize, if (seen) 2 else 0), Children.acted);
        try interfaces.CharacterData.set_data(text, real_nodes.str("two"));
        try interfaces.Node.set_nodeValue(text, real_nodes.str("three"));
        try testing.expectEqual(before + @as(usize, if (seen) 2 else 0), Children.acted);
        _ = try interfaces.Node.call_removeChild(html, text);
        try testing.expectEqual(before + @as(usize, if (seen) 4 else 0), Children.acted);
    }
    if (dom.node_steps.audits) try testing.expect(Children.asked > Children.acted);
}

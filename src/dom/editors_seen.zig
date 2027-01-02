//! Whether a document has ever had an editor: an HTML element with a contenteditable attribute, or design mode (HTML 6.8.1, 6.8.2; GitHub #2637).
//!
//! Whoever asks for the editing host of a node walks up from it, and whether a link can have the focus asks that of each link of a page: a documentation page has
//! thousands, and nobody edits it. Until its document has seen an editor the answer is known with one look.
//!
//! A sticky bit of the Document's own (NodeBase.DocumentBits), as the one for headingoffset is (dom.heading_offsets): set by the attribute change steps of
//! contenteditable, which every path that gives an element the attribute runs - script, the parser, a copy, into another document too - and by the designMode setter,
//! and carried to a new document by adoption. Never cleared: an editor that went costs a walk, and no count has to be right.

const std = @import("std");
const runtime = @import("runtime");
const instance_bridge = @import("instance_bridge.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const hot = @import("invariant").hot;

/// Installed for contenteditable (attribute_change_steps `installForAttribute`).
pub fn attributeChanged(element: *runtime.Instance, _: []const u8, _: ?[]const u8, value: ?[]const u8, _: ?[]const u8) void {
    if (value == null) return;
    const node = instance_bridge.getNodeBase(element) orelse return;
    note(node.documentBase() orelse return);
}

/// `document` (its NodeBase) has an editor now.
pub fn note(document: *NodeBase) void {
    if (document.node_type != NodeBase.DOCUMENT_NODE) return;
    document.documentBits().editors_seen = true;
}

/// Whether the node document of `node` ever had one. Of a node whose document is gone nobody knows: true.
pub fn seen(node: *NodeBase) callconv(hot) bool {
    const document = if (node.node_type == NodeBase.DOCUMENT_NODE) node else node.documentBase() orelse return true;
    return document.node_type != NodeBase.DOCUMENT_NODE or document.documentBits().editors_seen;
}

test "a document's bit stays, and a document that adopts from it takes it" {
    var documents: [2]NodeBase = undefined;
    for (&documents) |*document| {
        document.node_type = NodeBase.DOCUMENT_NODE;
        document.documentBits().* = .{};
        try std.testing.expect(!seen(document));
    }
    note(&documents[0]);
    try std.testing.expect(seen(&documents[0]) and !seen(&documents[1]));
    documents[1].documentBits().adopt(documents[0].documentBits().*);
    try std.testing.expect(seen(&documents[1]));
}

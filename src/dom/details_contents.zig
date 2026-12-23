//! What a details element shows of its children (HTML 15.5.5 "The details and summary elements"; GitHub #713). In a browser its user
//! agent shadow tree has two slots: one for "the element's first summary element child", and one for the rest, which has
//! `content-visibility: hidden` while the element has no `open` attribute. Crane keeps no such tree: who asks what is shown, asks here,
//! and the layout is told of the element (`LayoutStyle.details`).

const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");

pub inline fn isDetails(node: *const NodeBase) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.is(.html, "details");
}

pub fn isOpen(details: *const NodeBase) bool {
    return element_data.hasAttribute(element_data.ofElement(details), "open");
}

pub fn firstSummary(details: *const NodeBase) ?*NodeBase {
    var child = details.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.is(.html, "summary")) return node;
    }
    return null;
}

/// Whether `child`, a child of `parent`, is of the contents that `parent`, a closed details, skips.
pub fn skips(parent: *const NodeBase, child: *const NodeBase) bool {
    return isDetails(parent) and !isOpen(parent) and firstSummary(parent) != child;
}

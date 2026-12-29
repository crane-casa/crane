//! What a details element shows of its children (HTML 15.5.5 "The details and summary elements"; GitHub #713). In a browser its user
//! agent shadow tree has two slots: one for "the element's first summary element child", and one for the rest, which has
//! `content-visibility: hidden` while the element has no `open` attribute. Crane keeps no such tree: who asks what is shown, asks here,
//! and the layout is told of the element (`LayoutStyle.details`).
//!
//! The second slot is the pseudo-element ::details-content, which a page may give a style of its own (CSS Pseudo 4 4.4.1): its children inherit from it then, and it says whether they are shown
//! (dom.style.engine `holderOf`, `LayoutStyle.details_own`).

const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");
const element_style = @import("style/element_style.zig");

pub inline fn isDetails(node: *const NodeBase) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.is(.html, "details");
}

pub fn isOpen(details: *const NodeBase) bool {
    return element_data.hasAttribute(element_data.ofElement(details), "open");
}

/// The style of its ::details-content, where a rule of the page is for that and it was resolved.
fn contentStyle(details: *const NodeBase) ?*const @import("css").computed_style.ComputedStyle {
    const state = element_style.existingOfNode(@constCast(details)) orelse return null;
    if (!(state.cached orelse return null).generated.details_content) return null;
    return (state.pseudoCached("details-content") orelse return null).cached.style;
}

/// Whether what is in it beside its summary is shown: while it is open, but where the page says something else of `content-visibility` there (a transition of that keeps it for a while).
pub fn isShown(details: *const NodeBase) bool {
    return if (contentStyle(details)) |style| style.keyword(.content_visibility) != .hidden else isOpen(details);
}

pub fn firstSummary(details: *const NodeBase) ?*NodeBase {
    var child = details.firstChild();
    while (child) |node| : (child = node.next_sibling) {
        if (node.node_type == NodeBase.ELEMENT_NODE and element_data.ofElement(node).name.is(.html, "summary")) return node;
    }
    return null;
}

/// Whether `child`, a child of `parent`, is of the contents that `parent`, a details that does not show them, skips.
pub fn skips(parent: *const NodeBase, child: *const NodeBase) bool {
    return isDetails(parent) and !isShown(parent) and firstSummary(parent) != child;
}

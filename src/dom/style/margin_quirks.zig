//! HTML 15.3.9 "Margin collapsing quirks": in quirks mode a paragraph, a heading, a list or a
//! quotation that is the first thing in the body or in a cell has no margin of the sheet's above it,
//! and a paragraph that is the last thing in a cell none below. (GitHub #1732.)
//!
//! The rules are in html-quirks.css. What they ask of an element beside its name - whether anything
//! is before it, behind it or in it - are three pseudo-classes that the user agent sheet alone
//! knows, and these are their answers (selector_matching.zig). invalidation.zig asks which of them
//! a change of the tree or of a text moves.
//!
//! So it is in Firefox 162 too, whose sheet has `:-moz-first-node` and its like, and where the
//! computed margin is 0. Chrome 160 and Safari 27.3 have a margin that knows where it is from, and
//! leave it out where it would come through the top of a body or a cell: that of a paragraph in a
//! <div> too, or behind a <script>, which the text does not have so.

const NodeBase = @import("../node_base.zig").NodeBase;
const element_data = @import("../element_data.zig");
const character_data = @import("../character_data.zig");

/// Whether `node`, a child, is "substantial": "a text node that is not inter-element whitespace, or
/// ... an element node". (HTML 3.2.5: a Text node is that if it is empty, or has ASCII white space
/// alone.)
pub fn isSubstantial(node: *const NodeBase) bool {
    return switch (node.node_type) {
        NodeBase.ELEMENT_NODE => true,
        NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => for (character_data.Data.ofLeaf(node).getData()) |byte| switch (byte) {
            ' ', '\t', '\n', '\r', 0x0c => {},
            else => break true,
        } else false,
        else => false,
    };
}

/// "A node is blank if it is an element that contains no substantial nodes."
pub fn isBlank(element: *NodeBase) bool {
    var child = element.firstChild();
    while (child) |node| : (child = node.next_sibling) if (isSubstantial(node)) return false;
    return true;
}

/// What an element is a child of, as far as the rules ask.
pub const Holder = enum { body, cell, other };

pub fn holderOf(element: *const NodeBase) Holder {
    const parent = element.parent_node orelse return .other;
    if (parent.node_type != NodeBase.ELEMENT_NODE) return .other;
    const name = element_data.ofElement(parent).name;
    if (name.is(.html, "td") or name.is(.html, "th")) return .cell;
    return if (name.is(.html, "body")) .body else .other;
}

/// Whether `element` is a child of a body, td or th element, and "has no substantial previous
/// siblings".
pub fn isFirstInBodyOrCell(element: *NodeBase) bool {
    if (holderOf(element) == .other) return false;
    var before = element.previousSibling();
    while (before) |node| : (before = node.previousSibling()) if (isSubstantial(node)) return false;
    return true;
}

/// Whether `element` is a child of a td or th element, and "has no substantial following siblings".
pub fn isLastInCell(element: *NodeBase) bool {
    if (holderOf(element) != .cell) return false;
    var behind = element.next_sibling;
    while (behind) |node| : (behind = node.next_sibling) if (isSubstantial(node)) return false;
    return true;
}

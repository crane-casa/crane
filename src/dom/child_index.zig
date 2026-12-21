//! A parent's kept child count and cursor: what makes childNodes.length and
//! childNodes[i] O(1) and near-O(1) while the children change (lane ins653,
//! GitHub #653). Not built yet: each read walks the links, and nothing is
//! kept.
const NodeBase = @import("node_base.zig").NodeBase;

/// The walk a parent pays before its block keeps anything for it.
pub const keep_above = 8;

/// DOM 4.2.1: the number of `parent`'s children.
pub fn length(parent: *NodeBase) u32 {
    return @intCast(parent.childCount());
}

/// The child at `index` in tree order, or null past the last one.
pub fn item(parent: *NodeBase, index: u32) ?*NodeBase {
    return parent.childAt(index);
}

/// The count `parent` keeps now, or null.
pub fn keptLength(_: *const NodeBase) ?u32 {
    return null;
}

/// The index of the child the cursor is at now, or null.
pub fn keptCursor(_: *const NodeBase) ?u32 {
    return null;
}

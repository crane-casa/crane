//! The arguments of a call that takes any number of them, as a direct member has them (src/webidl/codegen/direct_members.zig;
//! lane ins653, GitHub #856): `append(...nodes)` and the others of `(Node or DOMString)...`, and `classList.add(...tokens)`.
//!
//! A node is given as it is. A text is read when the member asks for it, one at a time, and stands until the next is asked
//! for: the engine keeps a few texts at fixed places, and two of a call's may want one place. So a member makes of each what
//! it needs - a Text node, a token's number - before it asks for the next.
const NodeBase = @import("node_base.zig").NodeBase;
const CallText = @import("call_text.zig").CallText;

/// The most arguments that are given: a longer list is the generic member's.
pub const most = 8;

/// `(Node or DOMString)... nodes`.
pub const CallNodes = struct {
    /// Each argument that is a node; null for any other, a text or a value that `textAt` answers null for. The places are the
    /// member's to write: a text's takes the node that is made of it.
    nodes: *[most]?*NodeBase,
    count: u8,
    /// How many are no nodes.
    texts: u8,
    text_at: *const fn (self: *const CallNodes, index: u8) ?*CallText,

    pub inline fn given(self: *const CallNodes) []?*NodeBase {
        return self.nodes[0..self.count];
    }

    /// The text that argument `index` is. BORROWED until another is asked for. Null for a value whose conversion to a string
    /// may run script, and for a string too long to be kept.
    pub inline fn textAt(self: *const CallNodes, index: usize) ?*CallText {
        return self.text_at(self, @intCast(index));
    }
};

/// `DOMString... texts`.
pub const CallTexts = struct {
    /// The first. BORROWED until another is asked for.
    first: *CallText,
    /// One at least.
    count: u8,
    text_at: *const fn (self: *const CallTexts, index: u8) ?*CallText,

    /// As `CallNodes.textAt`, of any but the first.
    pub inline fn textAt(self: *const CallTexts, index: usize) ?*CallText {
        return self.text_at(self, @intCast(index));
    }
};

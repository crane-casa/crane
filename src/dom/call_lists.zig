//! The arguments of a call that takes any number of them, as a direct member has them (src/webidl/codegen/direct_members.zig;
//! lane ins653, GitHub #856): `append(...nodes)` and the others of `(Node or DOMString)...`, and `classList.add(...tokens)`.
//!
//! A node is given as it is. A text is read when the member asks for it, one at a time, and stands until the next is asked
//! for: the engine keeps a few texts at fixed places, and two of a call's may want one place. So a member makes of each what
//! it needs - a Text node, a token's number - before it asks for the next.
const std = @import("std");
const runtime = @import("runtime");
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

/// The objects that a call answers with, as a new Array of the function's realm (WebIDL 3.2.27): `event.composedPath()`,
/// `observer.takeRecords()`. BORROWED until the Array is made, which may collect: whoever says which objects keeps each, and
/// what it holds, until then.
pub const CallObjects = struct {
    items: []const *runtime.Instance = &.{},
    /// Where `items` may be, for a member that has no list of them.
    room: *[capacity]*runtime.Instance,
    /// Called with `owner` once the Array is the call's result, for a member whose object gives away what it answers with. Never
    /// called when none could be made: then nothing was done.
    taken: ?*const fn (owner: *runtime.Instance) void = null,
    owner: *runtime.Instance = undefined,

    /// More than most paths have: a longer one is the generic member's.
    pub const capacity = 16;

    pub fn append(self: *CallObjects, object: *runtime.Instance) error{AskGeneric}!void {
        return self.insert(self.items.len, object);
    }

    /// `object` at `index` of the ones in `room`, before those from there on.
    pub fn insert(self: *CallObjects, index: usize, object: *runtime.Instance) error{AskGeneric}!void {
        const len = self.items.len;
        if (len == capacity) return error.AskGeneric;
        std.mem.copyBackwards(*runtime.Instance, self.room[index + 1 .. len + 1], self.room[index..len]);
        self.room[index] = object;
        self.items = self.room[0 .. len + 1];
    }
};

test "the objects of an answer are in the order they were put, until there is no room" {
    var instances: [CallObjects.capacity + 1]runtime.Instance = undefined;
    var room: [CallObjects.capacity]*runtime.Instance = undefined;
    var list: CallObjects = .{ .room = &room };
    try std.testing.expectEqual(@as(usize, 0), list.items.len);
    try list.append(&instances[1]);
    try list.append(&instances[2]);
    try list.insert(0, &instances[0]);
    try std.testing.expectEqualSlices(*runtime.Instance, &.{ &instances[0], &instances[1], &instances[2] }, list.items);
    for (instances[3..CallObjects.capacity]) |*instance| try list.append(instance);
    try std.testing.expectError(error.AskGeneric, list.append(&instances[CallObjects.capacity]));
    try std.testing.expectError(error.AskGeneric, list.insert(0, &instances[CallObjects.capacity]));
    try std.testing.expectEqual(CallObjects.capacity, list.items.len);
    for (list.items, 0..) |item, i| try std.testing.expectEqual(&instances[i], item);
}

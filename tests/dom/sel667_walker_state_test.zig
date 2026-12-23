//! A TreeWalker's state and a NodeIterator's - the nodes each stands at, what holds them, its filter - are in the object's own State
//! (runtime.OwnState), as Blink's, Gecko's and WebKit's are members of the object. Each was a block of the heap of its own, made and
//! freed with every walker, and a page that reads its text by them makes one for each piece (GitHub #785). So is what an XPathResult
//! has: a script that finds elements by XPath makes one for each (GitHub #883).
const std = @import("std");
const interfaces = @import("interfaces");

/// Whether what an impl keeps of a `State` has a field `name`, in the State itself.
fn keeps(comptime State: type, comptime name: []const u8) bool {
    return State.internal_kind == .embedded and @hasField(@FieldType(State, "_embedded"), name);
}

test "a tree walker and a node iterator are one State block each" {
    inline for (.{ interfaces.TreeWalker.State, interfaces.NodeIterator.State }) |State| {
        try std.testing.expect(State.internal_kind == .embedded);
        // The allocator is the Browser's, which the object names; a node is kept once.
        try std.testing.expect(!keeps(State, "allocator") and !keeps(State, "root"));
    }
}

test "an XPath result is one State block, whatever type it has" {
    const State = interfaces.XPathResult.State;
    try std.testing.expect(State.internal_kind == .embedded);
    // One node is held in it, and a list in a block of its own.
    try std.testing.expect(keeps(State, "node"));
}

test "a walker, a range and an XPath result that let go of no node by themselves end without their destruction chain" {
    inline for (.{ interfaces.TreeWalker, interfaces.NodeIterator, interfaces.Range, interfaces.XPathResult }) |Interface| {
        errdefer std.debug.print("{s}\n", .{Interface.Meta.name});
        try std.testing.expect(Interface.vtable.ends_plainly != null);
    }
    try std.testing.expect(!keeps(interfaces.Range.State, "allocator"));
}

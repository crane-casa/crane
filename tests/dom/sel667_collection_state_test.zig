//! What an HTMLCollection keeps is in its own State (runtime.OwnState), as Blink's, Gecko's and WebKit's are members of the object: a page
//! asks for one of each row that it makes or comes to, reads it once and drops it (GitHub #945). It was a block of 480 bytes beside the
//! State, another for its elements, and one or two for the name it was asked by.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const real_nodes = @import("real_nodes.zig");

test "a collection is one State block" {
    const State = interfaces.HTMLCollection.State;
    try testing.expect(State.internal_kind == .embedded);
    try testing.expect(interfaces.HTMLCollection.vtable.ends_plainly != null);
    // Three lines of the cache, with what a Debug build adds.
    if (builtin.mode != .debug) try testing.expect(@sizeOf(State) <= 176);
}

test "a list by argument of an element or two takes no memory of the heap beside itself, whatever it is asked by" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(counting.allocator());
    defer nodes.close();
    const document = try nodes.document();
    const root = try nodes.element(document, "div");
    try nodes.append(document, root);
    for (0..2) |_| {
        const cell = try nodes.element(document, "b");
        try interfaces.Element.set_className(cell, real_nodes.str("cell"));
        try nodes.append(root, cell);
    }
    // The document's table of them, with room for some more, and the values' numbers.
    var warm: [12]*runtime.Instance = undefined;
    for (&warm, 0..) |*list, i| {
        var buffer: [8]u8 = undefined;
        const name = switch (i) {
            0 => "cell",
            1 => "none",
            2 => "exactly sixteen!",
            else => try std.fmt.bufPrint(&buffer, "w{d}", .{i}),
        };
        list.* = try interfaces.Element.call_getElementsByClassName(root, real_nodes.str(name));
        _ = try interfaces.HTMLCollection.get_length(list.*);
    }
    for (warm) |list| runtime.gc.onObjectFreed(list);
    for ([_]struct { []const u8, bool, u32 }{ .{ "cell", true, 2 }, .{ "b", false, 2 }, .{ "none", true, 0 }, .{ "none", false, 0 }, .{ "exactly sixteen!", true, 0 } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const before = counting.allocations;
        const list = if (case[1])
            try interfaces.Element.call_getElementsByClassName(root, real_nodes.str(case[0]))
        else
            try interfaces.Element.call_getElementsByTagName(root, real_nodes.str(case[0]));
        try testing.expectEqual(case[2], try interfaces.HTMLCollection.get_length(list));
        // The object and its State.
        errdefer std.debug.print("{d} allocations\n", .{counting.allocations - before});
        try testing.expect(counting.allocations - before <= 1);
        runtime.gc.onObjectFreed(list);
    }
}

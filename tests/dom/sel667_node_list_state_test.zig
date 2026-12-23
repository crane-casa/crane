//! A list of nodes is one block of the heap: what it is of, or the nodes that it holds, is in its own State (runtime.OwnState), as
//! Blink's, Gecko's and WebKit's are members of the object. It was in a second block, of 150 bytes, most of them for kinds of list that
//! a childNodes is not. A page that looks for a text reads the childNodes of every element, and of a long page each block that such a
//! read goes through is one more that is not in the cache (GitHub #864).
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");

test "a list of nodes is one State block, no longer than a line of the cache with the word before it" {
    const State = interfaces.NodeList.State;
    try std.testing.expect(State.internal_kind == .embedded);
    try std.testing.expect(@sizeOf(State) + @sizeOf(usize) <= 64);
}

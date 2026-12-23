//! What one step of a direct member's call hands the next is one word: the String argument's text, what the call reads of
//! its document, the answer (lane sel667, GitHub #689).
//!
//! A processor hands a load the bytes of a store that has not reached the cache yet only when one store holds all of them. A
//! struct of three words, an optional of a number and an error union are written in pieces, on several paths, and read back
//! whole, 16 bytes or 4 at a time: such a load waits until the stores have left the queue, about a dozen cycles each. A
//! matches() call had four of them in a row and took 183 cycles for 600 instructions where Chrome's took 160 for 650.
//! These are shapes the compiler keeps in a register.
const std = @import("std");
const dom = @import("dom");
const interfaces = @import("interfaces");
const testing = std.testing;

fn isOneWord(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .pointer => |pointer| pointer.size != .slice,
        .optional => |optional| isOneWord(optional.child) and @sizeOf(T) == @sizeOf(usize),
        .@"enum", .int, .bool => @sizeOf(T) <= @sizeOf(usize),
        .@"struct" => |layout| layout.layout == .@"packed" and @sizeOf(T) <= @sizeOf(usize),
        else => false,
    };
}

fn returnOf(comptime function: anytype) type {
    return @typeInfo(@TypeOf(function)).@"fn".return_type.?;
}

test "a direct member takes its text in one word" {
    inline for (.{
        interfaces.Element.direct_matches,
        interfaces.Element.direct_closest,
        interfaces.Element.direct_getAttribute,
        interfaces.Element.direct_hasAttribute,
        interfaces.Element.direct_querySelector,
        interfaces.Document.direct_getElementById,
        interfaces.DOMTokenList.direct_contains,
    }) |member| {
        const Text = @typeInfo(@TypeOf(member)).@"fn".param_types[1].?;
        testing.expect(isOneWord(Text)) catch |err| {
            std.debug.print("a direct member takes a {s} of {d} bytes\n", .{ @typeName(Text), @sizeOf(Text) });
            return err;
        };
    }
}

test "what a selector call reads of its document, and what it answers, is one word" {
    const matching = dom.selector_matching;
    inline for (.{
        dom.tree_ordered_map.QueryContext,
        returnOf(matching.matchesText),
        returnOf(matching.closestText),
        returnOf(matching.querySelectorText),
    }) |Handed| {
        testing.expect(isOneWord(Handed)) catch |err| {
            std.debug.print("a {s} of {d} bytes\n", .{ @typeName(Handed), @sizeOf(Handed) });
            return err;
        };
    }
}

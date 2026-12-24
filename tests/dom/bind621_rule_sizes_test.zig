//! Lane bind621 (GitHub #1042): how large the parts are that a style rule is made of.
//!
//! A page's sheets have thousands of them, and the memory that a rule takes is most of the time that its making takes: 1,000 bytes for a rule of one class
//! and five declarations, where a thousand such rules took no more instructions than Chrome's and half as many cycles again. An allocator stood in each part,
//! and an attribute selector's size in each name.
//!
//! These are bounds: a part may become smaller. One that has to grow asks first whether what is new is every rule's.
const std = @import("std");
const testing = std.testing;
const selector = @import("selector");

test "a selector's parts take what a name takes, not what the largest of them would" {
    // A class: its name, and its number in the page's table of values (ClassOperand).
    try testing.expect(@sizeOf(selector.SimpleSelector) <= 48);
    try testing.expect(@sizeOf(selector.CompoundSelector) <= 24);
    try testing.expect(@sizeOf(selector.parser.CombinatorPair) <= 32);
    // Its subject, what stands left of it, what its ancestors are asked first, and what is known of its combinators.
    try testing.expect(@sizeOf(selector.ComplexSelector) <= 72);
}

test "a pseudo-element with no argument is one for all selectors" {
    var first = try selector.parse(testing.allocator, ".a::before, .b:BEFORE, ::marker");
    defer first.deinit();
    var second = try selector.parse(testing.allocator, "p::before::marker, ::-webkit-scrollbar, ::part(a), ::cue(b)");
    defer second.deinit();
    const a = first.selectors[0].compound.simple_selectors[1].PseudoElement;
    try testing.expectEqualStrings("before", a.name);
    try testing.expect(a == first.selectors[1].compound.simple_selectors[1].PseudoElement);
    try testing.expect(a == second.selectors[0].compound.simple_selectors[1].PseudoElement);
    try testing.expect(first.selectors[2].compound.simple_selectors[0].PseudoElement == second.selectors[0].compound.simple_selectors[2].PseudoElement);
    // One with something of its own is its selector's.
    try testing.expectEqualStrings("-webkit-scrollbar", second.selectors[1].compound.simple_selectors[0].PseudoElement.name);
    try testing.expectEqualStrings("a", second.selectors[2].compound.simple_selectors[0].PseudoElement.part_names[0]);
}

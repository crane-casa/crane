//! A layout reads the style of an element, and then more than once those of its pseudo-elements. Where a transition of a pseudo-element begins with that, as it does for one that
//! depends on how large a container is, the values of every transition of the page count as new ones: those of the element too, if it has one itself, and what its
//! pseudo-element inherits is read again. The short way to that one's style (dom.style.engine `walkPseudo`) said that it was there.
//!
//! Debug builds read it in full as well, and panic where that is another one: they did here, and on one page of the web in thirty with changes made at random.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn steps() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>#c { container-type: inline-size; width: 300px } .x { font-size: 10px; transition: font-size 100s }
        \\  .x::before { content: 'a' } .x::after { content: 'b'; color: rgb(1, 1, 1) }
        \\  @container (min-width: 500px) { .x::after { color: rgb(9, 9, 9); transition: color 100s } }</style>`;
        \\document.body.innerHTML = '<div id=c><p class=x id=x>text</p></div>';
        \\const c = document.getElementById('c'), x = document.getElementById('x'); x.offsetWidth;
        \\const running = () => [x.getAnimations().length, x.getAnimations({ subtree: true }).length].join();
    );
    // Its own transition runs, and that of its pseudo-element begins while the page is laid out.
    try page.run("x.style.fontSize = '30px'; x.offsetWidth; const first = running(); c.style.width = '600px'; x.offsetWidth;");
    const answer = try page.evaluate("[first, running(), getComputedStyle(x, '::after').content].join(' ')");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("1,1 1,2 \"b\"", answer);
}

test "a pseudo-element is read again where a transition began since its element was" {
    try helpers.onFreshThread(steps);
}

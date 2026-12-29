//! The `zoom` of an element is one of what is in it in the flat tree (CSS Viewport 1 4): of what a slot in it shows too, whose styles say what they said. (Met by sites2_values_alone_test on one of its
//! random pages, GitHub #717.)
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn zoom() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>b { all: initial; display: block; font: 10px/20px monospace } #v { writing-mode: vertical-rl }</style>';
        \\document.body.innerHTML = '<div id=outer><div id=host><b id=a>x<b id=v>x</b></b><b id=c slot=other>x</b></div></div><b id=d>x</b>';
        \\// The slot of the inner host's shadow tree shows one of the outer's, which shows what is in the document.
        \\const root = host.attachShadow({ mode: 'open' }); root.innerHTML = '<div id=p><div id=inner><slot></slot></div></div><slot name=other></slot>';
        \\const inner = root.getElementById('inner').attachShadow({ mode: 'open' }); inner.innerHTML = '<div id=q><slot></slot></div>';
        \\const say = () => [a, v, c, d].map((one) => Math.round(one.getBoundingClientRect().height)).join();
        \\globalThis.said = [say()];
        \\root.getElementById('p').style.zoom = 2; said.push(say());
        \\inner.getElementById('q').style.zoom = 2; said.push(say());
        \\root.getElementById('p').style.zoom = ''; said.push(say());
        \\outer.style.zoom = 3; said.push(say());
    );
    const said = try page.evaluate("said.join(' ')");
    defer testing.allocator.free(said);
    // (`v` is as high as its letter is wide, with that of `a` and what is between them.)
    try testing.expectEqualStrings("26,6,20,20 52,12,20,20 104,24,20,20 52,12,20,20 156,36,60,20", said);
}

test "a zoom is one of what the slots in its element show" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(zoom);
}

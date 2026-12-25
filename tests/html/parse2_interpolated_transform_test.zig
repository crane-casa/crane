//! What an animation adds to, or goes on from, is the value of the animation below it. Two lists of transforms that do not go together become a
//! matrix behind the functions that do (CSS Transforms 1 9), at the beginning too: an animation that goes on from there meets a matrix, and no
//! rotate(360deg) that it would turn the box by.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn underneath() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const box = document.createElement('div'); box.style.cssText = 'width: 100px; height: 50px'; document.body.append(box);
        \\const list = (...all) => all.map(transform => ({ transform }));
        \\globalThis.over = (from, to) => {
        \\  const under = box.animate(list(from, to), 1000), above = box.animate(list('none').concat({}), 1000);
        \\  under.pause(); above.pause();
        \\  // At its beginning `none` is as many functions that do nothing as the other list has (CSS Transforms 1 9).
        \\  const said = [[0, 0], [0, 100], [0, 500], [500, 500]].map(([a, b]) => { under.currentTime = a; above.currentTime = b; return getComputedStyle(box).transform; });
        \\  under.cancel(); above.cancel();
        \\  return said.join('; ');
        \\};
    );
    const said = try page.evaluate(
        \\[ // A part of the box's width in it, which stands for itself until the box is known.
        \\  over('translateX(200px) rotate(360deg)', 'translateX(100%) scale(1)'), over('translateX(100%) rotate(360deg)', 'translateX(200px) scale(1)'),
        \\  // None in it.
        \\  over('translateX(200px) rotate(360deg)', 'translateX(100px) scale(1)'),
        \\  // Lists that go together: the rotation is one.
        \\  over('translateX(200px) rotate(360deg)', 'translateX(100%) rotate(0deg)') ].join('\n')
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\matrix(1, 0, 0, 1, 0, 0); matrix(1, 0, 0, 1, 20, 0); matrix(1, 0, 0, 1, 100, 0); matrix(1, 0, 0, 1, 75, 0)
        \\matrix(1, 0, 0, 1, 0, 0); matrix(1, 0, 0, 1, 10, 0); matrix(1, 0, 0, 1, 50, 0); matrix(1, 0, 0, 1, 75, 0)
        \\matrix(1, 0, 0, 1, 0, 0); matrix(1, 0, 0, 1, 20, 0); matrix(1, 0, 0, 1, 100, 0); matrix(1, 0, 0, 1, 75, 0)
        \\matrix(1, 0, 0, 1, 0, 0); matrix(0.809017, 0.587785, -0.587785, 0.809017, 20, 0); matrix(-1, 0, 0, -1, 100, 0); matrix(0, 1, -1, 0, 75, 0)
    , said);
}

test "a pair of lists that needs a matrix has one at its beginning too, for the animation above" {
    try helpers.onFreshThread(underneath);
}

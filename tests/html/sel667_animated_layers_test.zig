//! What is animated on an element makes a stacking context of its box, whatever its value is now (CSS Animations 1 3, Web Animations 1 5.6; GitHub #717): what is in it is all below what comes after it. No
//! style says so and no layout hears of it (GitHub #1543): `elementFromPoint()` and a picture ask. The answers are those of Chrome 160 and Safari 27.3, which differ in one row.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\globalThis.layers = () => {
    \\  const said = [];
    \\  const ask = (name, make) => {
    \\    document.body.style.margin = 0;
    \\    document.body.innerHTML = '<div id=held><div id=inside style="position: relative; z-index: 1; width: 50px; height: 50px"></div></div>'
    \\      + '<div id=after style="position: relative; z-index: 0; margin-top: -50px; width: 50px; height: 50px"></div>';
    \\    make(document.getElementById('held'));
    \\    said.push(`${name}: ${document.elementFromPoint(10, 10).id}`);
    \\  };
    \\  const fade = [{ opacity: 1 }, { opacity: 1 }];
    \\  ask('nothing', () => {});
    \\  ask('waits', (e) => e.animate(fade, { duration: 1000, delay: 1e6 }));
    \\  ask('runs', (e) => e.animate(fade, 1e6));
    \\  ask('stands', (e) => e.animate(fade, 1e6).pause());
    \\  ask('is over', (e) => e.animate(fade, 1000).finish());
    \\  ask('is over and fills', (e) => e.animate(fade, { duration: 1000, fill: 'forwards' }).finish());
    \\  ask('was cancelled', (e) => { const a = e.animate(fade, 1e6); document.elementFromPoint(10, 10); a.cancel(); });
    \\  ask('begins after a look', (e) => { document.elementFromPoint(10, 10); e.animate(fade, 1e6); });
    \\  ask('of a colour', (e) => e.animate([{ color: 'red' }, { color: 'blue' }], 1e6));
    \\  ask('of a mask', (e) => e.animate([{ maskImage: 'none' }, { maskImage: 'none' }], 1e6));
    \\  ask('of a transform', (e) => e.animate([{ transform: 'none' }, { transform: 'none' }], 1e6));
    \\  ask('a transition', (e) => { e.style.transition = 'opacity 1000s'; getComputedStyle(e).opacity; e.style.opacity = 0.9; });
    \\  document.body.innerHTML = '';
    \\  return said.join('\n');
    \\};
;

fn asked() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const answer = try page.evaluate("layers()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(
        \\nothing: inside
        \\waits: after
        \\runs: after
        \\stands: after
        \\is over: inside
        \\is over and fills: after
        \\was cancelled: inside
        \\begins after a look: after
        \\of a colour: inside
        // (Safari. In Chrome a mask is none of them.)
        \\of a mask: after
        \\of a transform: after
        \\a transition: after
    , answer);
}

test "an element is a stacking context for what is animated on it, from the time that it waits to its end" {
    try helpers.onFreshThread(asked);
}

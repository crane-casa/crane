//! A size container beside a float whose contents are by its own width: in the wide room it is so high that it reaches down to the next float, which leaves it none,
//! and in no room it is low again. It is not offered the first room once more then, so that it has one size, whatever the page was before, and what a container query
//! says in it is of that (GitHub #2074). Until then the layout went round to a limit, and kept the size that it had then with the contents of another.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn stands() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>body { margin: 0; width: 800px } .page { display: flow-root; position: relative } .left { float: left; width: 258px; height: 198px } .wide { float: left; width: 800px; height: 60px }
        \\  .above { height: 172px } .box { display: flow-root; container-type: inline-size; min-height: 26px } .in { height: 10cqw } .in::before { content: "x" } @container (min-width: 1px) { .in::before { content: "wide" } }</style>`;
        \\globalThis.make = (inside = '<div class=in></div>') => { document.body.innerHTML = `<div class=page><div class=left></div><div class=wide></div><div class=above></div><div class=box>${inside}</div></div>`; const page = document.querySelector('.page'); return { page, left: page.firstChild, box: page.lastChild, inside: page.lastChild.firstChild }; };
        \\globalThis.say = ({ page, box, inside }) => { const r = box.getBoundingClientRect(); return [r.x, r.y - page.getBoundingClientRect().y, r.width, r.height, inside.getBoundingClientRect().height].map((n) => Math.round(n * 1e4) / 1e4) + ' ' + getComputedStyle(inside, '::before').content; };
        \\const out = [];
        \\out.push('at once: ' + say(make()));
        \\for (const height of [172, 400]) { const parts = make(); parts.left.style.height = height + 'px'; parts.box.clientWidth; parts.left.style.height = ''; out.push(height + ' before: ' + say(parts)); }
        \\// Something in it is lower now: it stands in the wide room, and goes again once that is over. (With `1cqw`, which is 0 in no room as `10cqw` is, nobody hears of a change: it
        \\// stays where it is, as in Chrome 160.)
        \\const parts = make(); say(parts); parts.inside.style.height = '5px'; out.push('lower: ' + say(parts)); parts.inside.style.height = ''; out.push('high again: ' + say(parts));
        \\// Something else on the page is another, and something in it that has no part in its height.
        \\parts.page.append(document.createElement('p')); out.push('beside: ' + say(parts)); parts.inside.append('text'); out.push('a text: ' + say(parts));
        \\// There is room for all of it.
        \\document.querySelector('.wide').style.display = 'none'; out.push('no float below: ' + say(parts)); parts.left.style.height = '100px'; out.push('none beside: ' + say(parts));
        \\globalThis.places = out.join('\n');
    );
    const places = try page.evaluate("places");
    defer testing.allocator.free(places);
    // The first three are Chrome 160's. (Firefox 162 and Safari 27.3 have two answers for them, and in each the size is another one than the query says.) The fourth is what
    // Chrome and Firefox have for a page that is made so at once.
    try testing.expectEqualStrings(
        \\at once: 800,172,0,26,0 "x"
        \\172 before: 800,172,0,26,0 "x"
        \\400 before: 800,172,0,26,0 "x"
        \\lower: 258,172,542,26,5 "wide"
        \\high again: 800,172,0,26,0 "x"
        \\beside: 800,172,0,26,0 "x"
        \\a text: 800,172,0,26,0 "x"
        \\no float below: 258,172,542,54.2,54.2 "wide"
        \\none beside: 0,172,800,80,80 "wide"
    , places);
}

test "a size container that was too high for its room beside a float is not offered it again, and has one size whatever the page was before" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(stands);
}

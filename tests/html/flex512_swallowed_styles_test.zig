//! A `::before` that says a `counter()` has the elements before it gone through to count, all over the page. Where a layout asks for that text, the styles that a
//! script's change had left to be made are made then: of elements that the layout did not ask about. It heard nothing of them, or dropped what it heard, for it was
//! reading what is in a size container at that moment and took each style that it was told of for one of those. The update of the styles behind it finds them made
//! and passes by. So a box kept the size that it had, for as long as nothing else moved it. Random pages found it (GitHub #1983).
//!
//! Chrome 160, Firefox 162 and Safari 27.3 say 20 px.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn counted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.b * { width: 100px } .b div { width: 20px } section { container-type: inline-size } .c::before { content: counter(k) } @container (min-width: 200px) { .c::before { content: "x" } }</style>';
        \\const width = (e) => e.getBoundingClientRect().width;
        \\for (const contents of ['<details open><section class=c></section></details>', '<details><section class=c></section></details>', '<p><section class=c></section></p>']) {
        \\  document.body.innerHTML = '<section><a class=c></a><li><div></div></li></section>' + contents;
        \\  const div = document.querySelector('div'), all = document.querySelectorAll('body *'), was = width(div);
        \\  for (let i = 0; i < 4; i++) {
        \\    for (const e of all) width(e);
        \\    document.body.classList.toggle('b'); document.body.clientHeight;
        \\    if (width(div) !== (i % 2 ? was : 20)) throw new Error(contents + ' ' + i + ': ' + width(div));
        \\  }
        \\}
    );
}

test "the layout hears of the style of an element that is gone by to count" {
    try helpers.onFreshThread(counted);
}

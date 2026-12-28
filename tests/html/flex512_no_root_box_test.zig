//! A page whose root element gets no box any more, while the size of a container in it is still to be told: the layout goes round once more after the page has been
//! laid out as a whole, with nothing in it. It asked for the body whose overflow the viewport had in the layout before, by its place among boxes that were gone, and
//! that ended the browser (since the body's overflow is asked for in each round, GitHub #1469).
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn hidden() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.off { display: none } .a { container-type: inline-size } @container (min-width: 200px) { body > * > *::after { content: "x"; transition: color 1e6s } }</style>';
        \\document.body.innerHTML = '<section><p>word</p><p class=a>word</p><ul></ul></section>';
        \\const root = document.documentElement;
        \\for (let i = 0; i < 4; i++) {
        \\  if (!document.body.clientHeight) throw new Error(i + ': no height');
        \\  document.querySelector('ul').style.marginLeft = i + 'px';
        \\  root.classList.add('off');
        \\  if (document.body.clientHeight !== 0) throw new Error(i + ': a height');
        \\  root.classList.remove('off');
        \\}
    );
}

test "a page whose root element has no box is laid out with the size of a container still to be told" {
    try helpers.onFreshThread(hidden);
}

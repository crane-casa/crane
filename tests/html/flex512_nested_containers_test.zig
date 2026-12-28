//! Size containers in one another: another width of the outer one gives the inner one its width by an @container rule, and what is in that is by its own width. The layout
//! goes round for each: at first the inner one is as wide as the outer, and its contents are laid out so, before it is heard that they are others. Then it has its own
//! width, and they are what they were at the very first. The layout kept those of the round between: it asks whether a text is another one than its box was made of,
//! and it was not (found by random pages, GitHub #1983). Chrome 160 and Firefox 162 have the last ones.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn nested() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>html, .e { container-type: inline-size } html { width: 10px } @container (min-width: 50px) { .e { width: 80px } } b::after { content: "x" } @container (min-width: 200px) { b::after { content: "yyyy" } } i { display: inline-block } i::before { content: "x" url(data:,) } @container (min-width: 200px) { i::before { content: "yyyy" url(data:,) } }</style>';
        \\document.body.innerHTML = '<div class=e><b></b></div><div class=e><i></i></div>';
        \\const root = document.documentElement, width = () => ['b', 'i'].map((name) => document.querySelector(name).getBoundingClientRect().width).join(), narrow = width();
        \\for (const wide of ['300px', '600px', '300px', '100px']) for (const with_a_class of [false, true]) {
        \\  root.style.width = wide; if (with_a_class) document.body.classList.toggle('q'); document.body.clientHeight;
        \\  if (width() !== narrow) throw new Error(wide + ', ' + with_a_class + ': ' + width() + ', not ' + narrow);
        \\  root.style.width = ''; if (width() !== narrow) throw new Error('back from ' + wide + ': ' + width());
        \\}
    );
}

test "what a container holds is by its last width, whatever it was in between" {
    try helpers.onFreshThread(nested);
}

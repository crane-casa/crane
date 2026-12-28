//! A ::before, or an ::after, that a container query takes away goes where something comes into its element in the same turn, too: the layout reads what
//! is in the element for what has come, finds no pseudo-element there, and hears still that the element has another one than before. Until then that
//! reading was the only word of it, the box stayed until the next layout of the whole document, and a Debug build stopped (GitHub #1983: random pages).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn goes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>section { container-type: inline-size; width: 800px } em { float: left } @container (min-width: 400px) { .a::before, .b::after { content: "x"; padding-left: 20px } } @container (max-width: 399px) { .c::before { content: "x"; padding-left: 20px } }</style>';
        \\const child = (name) => document.createElement(name), out = [];
        \\const acts = { nothing: () => {}, 'a child behind': (e) => e.append(child('i')), 'one in between': (e) => e.firstChild.after(child('i')), 'one before': (e) => e.prepend(child('i')), 'a block': (e) => e.append(child('div')), 'one goes': (e) => e.lastChild.remove(), 'a colour': (e) => { e.style.color = 'red'; } };
        \\for (const name of 'abc') for (const what in acts) {
        \\  document.body.innerHTML = `<section><em class=${name}><b></b><b></b></em></section>`;
        \\  const section = document.querySelector('section'), em = section.firstChild, width = () => em.getBoundingClientRect().width > 10;
        \\  const wide = width(); section.style.width = '300px'; acts[what](em); const narrow = width(); section.style.width = '800px'; em.append(child('u')); const again = width();
        \\  if (`${wide} ${narrow} ${again}` !== (name === 'c' ? 'false true false' : 'true false true')) out.push(`${name}, ${what}: ${wide} ${narrow} ${again}`);
        \\}
        \\globalThis.wrong = out.join('; ');
    );
    const wrong = try page.evaluate("wrong");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "a ::before that a container query takes away goes where a child comes in the same turn" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(goes);
}

//! `::slotted()` stands for what is assigned to a slot "after flattening" (CSS Shadow 1 3.2.4): what a slot in it has, and not that slot itself nor what it shows when
//! it has nothing. A component that hands its own slot on to one inside it had that slot styled as if it were content, and so made a box. The rows are those of
//! Chrome 160, Firefox 162 and Safari 27.3.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\const component = (name, html) => customElements.define(name, class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = html; } });
    \\component('x-in', '<style>::slotted(*) { display: flex; color: rgb(1, 2, 3) } ::slotted(.held)::before { content: "in" }</style><slot name=l></slot>');
    \\component('x-out', '<x-in><slot name=l slot=l class=held><u>instead</u></slot><b slot=l>b</b></x-in>');
    \\document.body.innerHTML = '<x-out id=out></x-out>';
    \\const inside = out.shadowRoot;
    \\globalThis.said = (element) => { const style = getComputedStyle(element); return `${style.display} ${style.color} ${getComputedStyle(element, '::before').content}`; };
    \\globalThis.slot = inside.querySelector('slot'), globalThis.beside = inside.querySelector('b'), globalThis.instead = inside.querySelector('u');
;

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const Row = struct { []const u8, []const u8, []const u8 };
    for ([_]Row{
        .{ "the slot that is handed on", "said(slot)", "contents rgb(0, 0, 0) none" },
        .{ "what it shows while it has nothing", "said(instead)", "inline rgb(0, 0, 0) none" },
        .{ "a node beside it", "said(beside)", "flex rgb(1, 2, 3) none" },
        .{ "a node that comes into it", "out.innerHTML = '<i slot=l class=held>i</i>'; said(out.firstChild)", "flex rgb(1, 2, 3) \"in\"" },
        .{ "and the slot then", "said(slot)", "contents rgb(0, 0, 0) none" },
        .{ "the slot once it is a plain element's", "document.body.append(slot); said(slot)", "contents rgb(0, 0, 0) none" },
    }) |row| {
        const got = try page.evaluate(row[1]);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualStrings(row[2], got);
    }
}

test "::slotted() is for what a slot in a slot has, and not for that slot" {
    try helpers.onFreshThread(rows);
}

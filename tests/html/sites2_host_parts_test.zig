//! Two things that a component's own style sheet says of what is around it (CSS Shadow 1): `:host::part(x)` is a part of the component itself, named from the inside, and what
//! `.a::slotted(b)` says of what is in a slot changes with the slot, not only with what the slot is in. The rows are those of Chrome 160, Firefox 162 and Safari 27.3; Firefox alone takes `::part(x)` without
//! a host before it for a part of the component itself.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Row = struct { []const u8, []const u8, []const u8 };

const component =
    \\globalThis.component = (host, html) => { const root = host.attachShadow({ mode: 'open' }); root.innerHTML = html; return root; };
    \\globalThis.color = (element, pseudo) => getComputedStyle(element, pseudo).color;
;

fn check(script: []const u8, rows: []const Row) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(component);
    try page.run(script);
    for (rows) |row| {
        const got = try page.evaluate(row[1]);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{row[0]});
        try testing.expectEqualStrings(row[2], got);
    }
}

fn parts() !void {
    try check(
        \\document.head.innerHTML = '<style>#over::part(over) { color: rgb(9, 9, 9) }</style>';
        \\document.body.innerHTML = '<div id=over></div>';
        \\const root = component(over, `<style>
        \\  i { color: rgb(1, 1, 1) }
        \\  :host::part(plain) { color: rgb(2, 2, 2); background-color: rgb(2, 2, 2) }
        \\  i[part=plain] { background-color: rgb(3, 3, 3) }
        \\  ::part(alone), *::part(alone), div::part(alone) { color: rgb(4, 4, 4) }
        \\  :host { &::part(nested) { color: rgb(5, 5, 5) } }
        \\  :host(.big)::part(big) { color: rgb(6, 6, 6) }
        \\  :host::part(plain)::before { content: "x"; color: rgb(7, 7, 7) }
        \\  :host::part(plain)::highlight(found) { color: rgb(11, 11, 11) }
        \\  :host::part(over) { color: rgb(8, 8, 8) }
        \\  :host::part(outer) { color: rgb(10, 10, 10) }
        \\</style><i part=plain></i><i part=alone></i><i part=nested></i><i part=big></i><i part=over></i><i id=none></i><span id=in exportparts="inner: outer, kept"></span>`);
        \\const inner = component(root.getElementById('in'), '<style>i { color: rgb(1, 1, 1) }</style><i part=inner></i><i part=kept></i>');
        \\globalThis.part = (name) => root.querySelector(`[part="${name}"]`); globalThis.none = root.getElementById('none'); globalThis.handed = (name) => inner.querySelector(`[part="${name}"]`);
    , &.{
        .{ "a part of its own", "color(part('plain'))", "rgb(2, 2, 2)" },
        .{ "a later rule of as much weight", "getComputedStyle(part('plain')).backgroundColor", "rgb(3, 3, 3)" },
        .{ "its ::before", "color(part('plain'), '::before')", "rgb(7, 7, 7)" },
        .{ "a highlight of it", "color(part('plain'), '::highlight(found)')", "rgb(11, 11, 11)" },
        .{ "and another", "color(part('plain'), '::highlight(lost)')", "rgb(2, 2, 2)" },
        .{ "::part() with no host before it", "color(part('alone'))", "rgb(1, 1, 1)" },
        .{ "nested in :host", "color(part('nested'))", "rgb(5, 5, 5)" },
        .{ ":host() that does not match", "color(part('big'))", "rgb(1, 1, 1)" },
        .{ "and once it does", "over.className = 'big', color(part('big'))", "rgb(6, 6, 6)" },
        .{ "and no more", "over.className = '', color(part('big'))", "rgb(1, 1, 1)" },
        .{ "the page's own rule for the part", "color(part('over'))", "rgb(9, 9, 9)" },
        .{ "what is no part", "color(none)", "rgb(1, 1, 1)" },
        .{ "and becomes one", "none.part = 'plain', color(none)", "rgb(2, 2, 2)" },
        .{ "a part of a component in it, handed on", "color(handed('inner'))", "rgb(1, 1, 1)" },
        .{ "one that is handed on under a name without a rule", "color(handed('kept'))", "rgb(1, 1, 1)" },
    });
}

fn slots() !void {
    try check(
        \\document.body.innerHTML = '<div id=host><b></b></div>';
        \\const root = component(host, `<style>
        \\  .outer ::slotted(b) { color: rgb(1, 1, 1) }
        \\  .outer .inner::slotted(b) { color: rgb(2, 2, 2) }
        \\  slot[data-on]::slotted(b)::before { content: "x"; color: rgb(3, 3, 3) }
        \\  .wide slot::slotted(b) { letter-spacing: 3px }
        \\  slot:not(.quiet)::slotted(b) { font-style: italic }
        \\</style><p><slot></slot></p>`);
        \\globalThis.p = root.querySelector('p'); globalThis.slot = root.querySelector('slot'); globalThis.held = host.firstChild;
    , &.{
        .{ "none", "color(held)", "rgb(0, 0, 0)" },
        .{ "a class above the slot", "p.className = 'outer', color(held)", "rgb(1, 1, 1)" },
        .{ "a class above a slot that the rule names", "p.className = 'outer wide', getComputedStyle(held).letterSpacing", "3px" },
        .{ "a class of the slot", "slot.className = 'inner', color(held)", "rgb(2, 2, 2)" },
        .{ "without it", "slot.className = '', color(held)", "rgb(1, 1, 1)" },
        .{ "an attribute, for its ::before", "getComputedStyle(held, '::before').content + (slot.dataset.on = '', getComputedStyle(held, '::before').content)", "none\"x\"" },
        .{ "a class that takes a rule away", "getComputedStyle(held).fontStyle + (slot.className = 'quiet', getComputedStyle(held).fontStyle)", "italicnormal" },
    });
}

test "a component's own rules name its parts through :host" {
    try helpers.onFreshThread(parts);
}

test "what is in a slot changes with the slot itself" {
    try helpers.onFreshThread(slots);
}

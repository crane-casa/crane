//! Lane bst598 (GitHub #2148): an isolated world's wrapper of a node, made in one entry into the engine
//! (src/runtime/engines/v8/world_node_wrap.zig), is whole at whichever of its allocations a collection comes, of either kind and while V8
//! marks (every_allocation.zig): the object that is copied, the anchor on the agent's C++ heap, the reference that the record holds it by.

const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");

/// A tree whose nodes the world has not met: one is asked for, or all of them at once.
const asked = [_][]const u8{
    \\make: (n) => { const t = document.createElement('div'); t.innerHTML = '<i>' + n + '</i>'; return t; },
    \\call: (t) => t.firstChild,
    \\right: (t, got, n) => got === t.firstChild && got.parentNode === t && got.textContent === String(n) && Object.getPrototypeOf(got) === HTMLElement.prototype,
    ,
    \\make: (n) => { const t = document.createElement('div'); t.innerHTML = '<i>' + n + '</i>text<b></b>'; return t; },
    \\call: (t) => [...t.childNodes],
    \\right: (t, got, n) => got.length === 3 && got.every((e, i) => e === t.childNodes[i] && e.parentNode === t) && got[0].textContent === String(n) && got[1].data === 'text' && got[2].localName === 'b',
    ,
    \\make: (n) => { const t = document.createElement('div'); t.innerHTML = '<i class=c' + n + '></i>'; return t; },
    \\call: (t) => t.children[0].classList,
    \\right: (t, got, n) => got === t.firstChild.classList && got.value === 'c' + n,
    ,
};

test "bst598: a world's wrapper of a node is whole at whichever of its allocations a collection comes" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try every_allocation.install(world);
    // The first of each makes what the realm makes once.
    try fixture.ok(world, "for (const html of ['<i>1</i>text<b></b>', '<i class=c></i>']) { const t = document.createElement('div'); t.innerHTML = html; [...t.childNodes]; t.children[0].classList; } 'ok'");
    inline for (asked) |one| {
        errdefer @import("std").debug.print("{s}\n", .{one});
        try fixture.ok(world, "everyAllocation({ " ++ one ++ " least: 1 })");
        try fixture.ok(world, "everyPlace({ " ++ one ++ " least: 1 })");
        try fixture.ok(world, "everyPlace({ " ++ one ++ " least: 1, full: false })");
        try fixture.ok(world, "everyPlace({ " ++ one ++ " least: 1, marks: true })");
    }
}

test "bst598: a node that the page's script has wrapped, let go of or never seen has one wrapper in a world" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try every_allocation.install(world);
    try fixture.ok(world,
        \\(() => {
        \\  const wrong = [];
        \\  for (const before of [null, wrapForPage]) for (let i = 0; i < 20; i++) {
        \\    const t = document.createElement('div'); t.innerHTML = '<i></i><b></b>';
        \\    if (before) before(t.firstElementChild);
        \\    if (t.firstChild !== t.children[0] || t.firstChild !== [...t.childNodes][0] || t.querySelector('i') !== t.firstChild) wrong.push(i);
        \\    if (isWrappedForPage(t.lastChild)) wrong.push('the page has one: ' + i);
        \\  }
        \\  return wrong.length === 0 ? 'ok' : wrong.join();
        \\})()
    );
}

//! A `zoom` that comes or goes has the sizes of the containers in it counted again (GitHub #2286).
//!
//! `50cqw` and `@container (width < 500px)` count in the px of the container, of which a zoom has it fewer (CSS Conditional 5, 7; CSS Viewport 1, 4). The layout says how
//! large a container is where its box has another size on the page, and one that fills what is around it has the same: so what is in it kept the px of before.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn zoomed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>body { margin: 0 } .box { width: 600px } .con { container-type: inline-size } p { margin: 0; width: 50cqw } @container (width < 500px) { p { color: rgb(1, 2, 3) } }</style>`;
        \\document.body.innerHTML = '<div class=box><div id=z><div class=con id=con><p id=p>x</p></div></div></div>'; document.body.offsetHeight;
        \\globalThis.of = (e) => `${getComputedStyle(e).width} ${getComputedStyle(e).color === 'rgb(1, 2, 3)' ? 'narrow' : 'wide'}`;
        \\globalThis.is = (want, when, e = p) => { const got = of(e); if (got !== want) throw new Error(`${when}: ${got}, not ${want}`); };
        \\is('300px wide', 'at first');
    );
    // Around the container, and on it: read at once, and after a layout; another one, and none again.
    for ([_][]const u8{ "z", "con" }) |on| for ([_][]const u8{ "", "document.body.offsetHeight; " }) |first| {
        var buffer: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "{s}.style.zoom = 1.5; {s}is('200px narrow', 'zoom 1.5 on {s}'); {s}.style.zoom = 1.25; {s}is('240px narrow', '1.25'); {s}.style.zoom = 0.5; {s}is('600px wide', '0.5'); {s}.style.zoom = ''; {s}is('300px wide', 'none');", .{ on, first, on, on, first, on, first, on, first }));
    };
    // With the box another size on the page in the same go; with the zoom of a container in another one; and by a class above both.
    try page.run("z.style.zoom = 1.5; z.parentNode.style.width = '900px'; is('300px wide', 'a wider box'); z.style.zoom = ''; is('450px wide', 'without the zoom'); z.parentNode.style.width = ''; is('300px wide', 'as it was');");
    try page.run("con.innerHTML = '<div class=con id=inner><p id=q>x</p></div><p id=p>x</p>'; document.body.offsetHeight; is('300px wide', 'an inner one', q); inner.style.zoom = 2; is('150px narrow', 'the inner one', q); inner.style.width = '100px'; is('50px narrow', 'as wide as it says', q); is('300px wide', 'what is beside it', p); " ++
        "document.head.append(Object.assign(document.createElement('style'), { textContent: '.big { zoom: 3 }' })); z.className = 'big'; is('100px narrow', 'a class above', p); z.className = ''; is('300px wide', 'and none', p);");
    // Around a slot, what it shows.
    try page.run("document.body.innerHTML = '<div id=host class=box><div class=con><p id=shown>x</p></div></div>'; host.attachShadow({ mode: 'open' }).innerHTML = '<div id=in><slot></slot></div>'; document.body.offsetHeight; is('300px wide', 'in a slot', shown); " ++
        "host.shadowRoot.getElementById('in').style.zoom = 1.5; is('200px narrow', 'a zoom around the slot', shown); host.shadowRoot.getElementById('in').style.zoom = ''; is('300px wide', 'and none', shown);");
}

test "what is in a size container goes by its own px when a zoom around it comes, changes or goes" {
    try helpers.onFreshThread(zoomed);
}

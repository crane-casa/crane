//! An @import that names a layer puts that layer into the order where it stands, whether its sheet can be had or not (GitHub #2738).
//!
//! CSS Cascading 5, 6.4.3 and 2: the layer "is added to the layer order even if the import fails to load, but is subject to any import conditions". The imports here
//! have no sheet and ask no network: one address is none, and one has a body that is no style sheet. Each colour is what the layers' order gives.
const helpers = @import("edges_node_holders_helpers.zig");

const before =
    \\globalThis.colorWith = (css) => { const s = document.createElement('style'); s.textContent = css; document.head.append(s); const c = getComputedStyle(document.body).color; s.remove(); return c; };
    \\globalThis.red = 'rgb(255, 0, 0)'; globalThis.green = 'rgb(0, 128, 0)';
    \\globalThis.is = (css, color) => { const at = colorWith(css); if (at !== color) throw new Error(`${css}: ${at}, not ${color}`); };
;

fn orders() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(before);
    for ([_][]const u8{
        "is('@import \"http://[\" layer(a); @layer b { body { color: green } } @layer a { body { color: red } }', green);",
        "is('@import \"data:text/plain,x\" layer(a); @layer b { body { color: green } } @layer a { body { color: red } }', green);",
        // A name of two parts puts both there, and none goes before one that stands above it.
        "is('@import \"http://[\" layer(a.c); @layer b { body { color: green } } @layer a { body { color: red } }', green);",
        "is('@import \"http://[\" layer(a.c); @layer a.d { body { color: green } } @layer a.c { body { color: red } }', green);",
        "is('@layer b; @import \"http://[\" layer(a); @layer a { body { color: green } } @layer b { body { color: red } }', green);",
        // Two that fail, in their order; one without a name takes nothing from the others.
        "is('@import \"http://[\" layer(a); @import \"http://[\" layer(); @import \"http://[\" layer(b); @layer b { body { color: green } } @layer a { body { color: red } }', green);",
        // One whose condition does not hold names nothing.
        "is('@import \"http://[\" layer(a) not all; @layer b { body { color: red } } @layer a { body { color: green } }', green);",
    }) |one| try page.run(one);
}

test "an @import that has no sheet puts its layer where it stands" {
    try helpers.onFreshThread(orders);
}

/// What failed is told by an event, and a style that is read after it is the same.
fn afterTheError() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(before);
    try page.run(
        \\globalThis.heard = ''; const s = document.createElement('style'); s.onload = s.onerror = (e) => { heard += e.type + ' ' + getComputedStyle(document.body).color; };
        \\s.textContent = '@import "data:text/css,%40import%20%22http%3A%2F%2F%5B%22%20layer(a)%3B%40layer%20b%7Bbody%7Bcolor%3Agreen%7D%7D%40layer%20a%7Bbody%7Bcolor%3Ared%7D%7D" layer(all);'; document.head.append(s);
    );
    try page.settle();
    try page.run("if (!heard.endsWith(' ' + green)) throw new Error('heard: ' + heard); if (getComputedStyle(document.body).color !== green) throw new Error('after: ' + getComputedStyle(document.body).color);");
}

test "an @import without a sheet, in a sheet that was imported, puts its layer into the one of that sheet" {
    try helpers.onFreshThread(afterTheError);
}

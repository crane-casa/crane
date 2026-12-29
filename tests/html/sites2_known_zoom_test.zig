//! A `zoom` that an element gets is told to the layout of all that is in the element, also where its new style is one that an element like it had before
//! (GitHub #2288).
//!
//! The lengths of what is in it are as many times larger, and none of their styles is another one, so the layout has to hear of each. It did where a style is made
//! from its rules; where what came of the same change was known from a like element (style/restyle_memo.zig), that was taken and nothing said of the zoom: a
//! paragraph in the second of two like rows would keep the width of before.
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn likeRows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0 } section { width: 600px } .large { zoom: 1.5 } .small { zoom: 0.5 } .on .large { zoom: 2 }</style>';
        \\document.body.innerHTML = '<section>' + '<article><div><p>x</p></div></article>'.repeat(40) + '</section>'; document.body.offsetHeight;
        \\globalThis.rows = [...document.querySelectorAll('article')]; globalThis.width = (row) => getComputedStyle(row.querySelector('p')).width;
        \\globalThis.are = (want, when) => { const got = rows.map(width), at = got.findIndex((w) => w !== want); if (at >= 0) throw new Error(`${when}: the paragraph of row ${at} is ${got[at]} wide, not ${want}`); };
        \\are('600px', 'at first');
    );
    // (A Debug build makes in full what it knows, and compares, but where it is told to take it as the others do.)
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    (try engine.ensureRare()).takes_known = true;
    // One after the other, each read before the next; then all at once; by a class of their own, and by one above them.
    try page.run("for (const row of rows) { row.className = 'large'; document.body.offsetHeight; if (width(row) !== '400px') throw new Error(`row ${rows.indexOf(row)} is ${width(row)} wide, not 400px`); } are('400px', 'each by itself');");
    try page.run("for (const row of rows) { row.className = ''; document.body.offsetHeight; } are('600px', 'and back');");
    try page.run("for (const row of rows) row.className = 'small'; document.body.offsetHeight; are('1200px', 'all of them'); for (const row of rows) row.className = 'large'; document.body.offsetHeight; are('400px', 'to another');");
    try page.run("const section = rows[0].parentNode; for (let i = 0; i < 4; i++) { section.className = 'on'; document.body.offsetHeight; are('300px', 'a class above, ' + i); section.className = ''; document.body.offsetHeight; are('400px', 'without it, ' + i); }");
}

test "a zoom that is known from an element like it is told to the layout of what is in the element" {
    try helpers.onFreshThread(likeRows);
}

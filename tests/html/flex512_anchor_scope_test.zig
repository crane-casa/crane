//! `anchor-scope` in a drawing: an element between a foreignObject and its svg element, which has no box, keeps the names in it to what is in it (CSS Anchor Positioning 1 2.2, which applies to all
//! elements; GitHub #2648). Each place is that of Firefox 162. In Chrome 159 a foreignObject is no anchor of a box outside of the drawing, and so each of them but the first is the same; Safari 27.3
//! was not asked.
const helpers = @import("edges_node_holders_helpers.zig");

fn scopes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const foreign = (own) => '<foreignObject x=50 y=20 width=100 height=30 style="anchor-name: --a; ' + (own ?? '') + '"><div>x</div></foreignObject>';
        \\const box = '<div id=b style="position: absolute; left: anchor(--a right, 7px); top: anchor(--a bottom, 9px); width: 10px; height: 10px"></div>';
        \\const drawing = (inner, own) => '<svg width=300 height=150 style="display: block; ' + (own ?? '') + '">' + inner + '</svg>';
        \\const at = () => { const r = document.getElementById('b').getBoundingClientRect(); return r.x + ',' + r.y; };
        \\const is = (what, want) => { if (at() !== want) throw new Error(what + ': ' + at() + ' and not ' + want); };
        \\document.body.style.margin = 0;
        \\for (const [what, html, want] of [
        \\  ['no scope', drawing(foreign()) + box, '150,50'],
        \\  ['on a g', drawing('<g style="anchor-scope: --a">' + foreign() + '</g>') + box, '7,9'],
        \\  ['on a g around a g', drawing('<g style="anchor-scope: --a"><g>' + foreign() + '</g></g>') + box, '7,9'],
        \\  ['of another name', drawing('<g style="anchor-scope: --b">' + foreign() + '</g>') + box, '150,50'],
        \\  ['on a g that is display: contents', drawing('<g style="display: contents; anchor-scope: --a">' + foreign() + '</g>') + box, '7,9'],
        \\  ['all', drawing('<g style="anchor-scope: all">' + foreign() + '</g>') + box, '7,9'],
        \\  ['on a svg element in the drawing', drawing('<svg style="anchor-scope: --a">' + foreign() + '</svg>') + box, '7,9'],
        \\  ['on the svg element', drawing(foreign(), 'anchor-scope: --a') + box, '7,9'],
        \\  ['on the foreignObject', drawing(foreign('anchor-scope: --a')) + box, '7,9'],
        \\  ['both in one foreignObject', drawing('<g style="anchor-scope: --a"><foreignObject x=50 y=20 width=100 height=80><div style="anchor-name: --a; width: 30px; height: 20px"></div>' + box + '</foreignObject></g>'), '80,40'],
        \\  ['what is in the foreignObject', drawing('<g style="anchor-scope: --a"><foreignObject x=50 y=20 width=100 height=80><div style="anchor-name: --a; width: 30px; height: 20px"></div></foreignObject></g>') + box, '7,9'],
        \\  ['outside of a drawing', '<div style="display: table-cell"><div style="display: contents; anchor-scope: --a"><div style="anchor-name: --a; width: 100px; height: 30px"></div></div></div>' + box, '7,9'],
        \\]) {
        \\  document.body.innerHTML = html;
        \\  is(what, want);
        \\}
    );
    try page.run(
        \\{ const at = () => { const r = document.getElementById('b').getBoundingClientRect(); return r.x + ',' + r.y; };
        \\const is = (what, want) => { if (at() !== want) throw new Error(what + ': ' + at() + ' and not ' + want); };
        \\document.body.innerHTML = '<svg width=300 height=150 style="display: block"><g><foreignObject x=50 y=20 width=100 height=30 style="anchor-name: --a"><div>x</div></foreignObject></g></svg>' +
        \\  '<div id=b style="position: absolute; left: anchor(--a right, 7px); top: anchor(--a bottom, 9px); width: 10px; height: 10px"></div>';
        \\const g = document.querySelector('g'), svg = document.querySelector('svg');
        \\is('before', '150,50');
        \\g.style.anchorScope = '--a'; is('a scope came', '7,9');
        \\g.style.anchorScope = ''; is('it went', '150,50');
        \\g.style.anchorScope = 'all'; is('it came again', '7,9');
        \\svg.style.display = 'contents'; at();
        \\svg.style.display = 'table-cell'; is('the drawing has a box again', '7,9'); }
    );
}

test "a name is kept to what is in an element of a drawing that says so, which has no box" {
    try helpers.onFreshThread(scopes);
}

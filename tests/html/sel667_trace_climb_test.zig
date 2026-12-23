//! A collection finds the tree of a node it reached with no climb when the node is connected: its document says it is
//! (dom.wrapper_tracing). A climb for each wrapper is the wrapped nodes of a page times its depth: 27% of a major collection's
//! samples with 50,000 of them 200 levels deep.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

/// The steps a full collection climbs once `source` has run.
fn climbs(fixture: *Fixture, source: []const u8) !u64 {
    try fixture.expectOk(source);
    var steps: u64 = 0;
    const counting = dom.wrapper_tracing.climb_count.overrideForTest(&steps);
    defer counting.restore();
    try fixture.collect();
    return steps;
}

const page =
    \\globalThis.down = (at, levels) => { for (let i = 0; i < levels; i++) at = at.appendChild(document.createElement('div')); return at; };
    \\globalThis.kept = [];
    \\globalThis.fill = (at) => { for (let i = 0; i < 1000; i++) kept.push(at.appendChild(document.createElement('span'))); };
    \\'ok'
;

test "a collection climbs from no wrapped node of a document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    const before = try climbs(&fixture, "'ok'");
    const with = try climbs(&fixture, "fill(down(document.body, 50)); 'ok'");
    // A thousand nodes 50 levels deep, in the document and in a shadow tree of it: none but what climbed before climbs.
    const shadowed = try climbs(&fixture, "fill(down(down(document.body, 25).attachShadow({ mode: 'closed' }), 25)); 'ok'");
    errdefer std.debug.print("steps: {d}, {d} and {d}\n", .{ before, with, shadowed });
    try testing.expect(with < before + 50);
    try testing.expect(shadowed < before + 100);
}

test "a wrapped node of a document keeps every wrapper of it, and one out of it its own tree's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // One node of each tree is kept; what the page put on the others is there still, and goes with the last of its tree. (In
    // a block: a script's own constants stay for as long as its realm.)
    try fixture.expectOk(
        \\{
        \\  const mark = (node, name) => { node.mark = name; return new WeakRef(node); };
        \\  const inside = down(document.body, 20), apart = down(document.createElement('div'), 20), hosted = down(document.body, 5).attachShadow({ mode: 'open' });
        \\  globalThis.refs = [mark(inside, 'inside'), mark(inside.parentNode, 'above'), mark(down(hosted, 3), 'hosted'), mark(apart.parentNode, 'apart')];
        \\  globalThis.one = document.body.firstChild;
        \\  globalThis.other = apart;
        \\}
        \\'ok'
    );
    try fixture.collect();
    // The one out of the document is asked for by its tree: a WeakRef that answers keeps it for the job.
    try fixture.expectOk("refs.slice(0, 3).map((ref) => ref.deref()?.mark).join() + other.parentNode.mark === 'inside,above,hostedapart' ? 'ok' : 'gone'");
    try fixture.expectOk("other = null; 'ok'");
    try fixture.collect();
    try fixture.expectOk("refs.map((ref) => ref.deref()?.mark).join() === 'inside,above,hosted,' ? 'ok' : refs.map((ref) => ref.deref()?.mark).join()");
}

//! `animateMotion` (SVG Animations 2 2.15) moves its target: the matrix, the boxes and the hits of the element are those of the place that it
//! has come to (GitHub #1194). It moved nothing.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_svg_motion_cases.js");

fn motions() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    try page.settle();
    try page.run("for (const s of drawings) s.pauseAnimations();");
    for ([_][]const u8{ "0", "1", "2", "3", "4", "5" }) |time| {
        const seek = try std.fmt.allocPrint(testing.allocator, "drawings.forEach((s, i) => {{ s.setCurrentTime({s}); seen[i].push(place(s.querySelector('.moved'))); }});", .{time});
        defer testing.allocator.free(seek);
        try page.run(seek);
    }
    const wrong = try page.evaluate("cases.map((c, i) => c[1] === seen[i].join(' | ') ? '' : c[0] + ': ' + seen[i].join(' | ') + ', not ' + c[1]).filter(Boolean).join('\\n')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "parse2_svg_motion: an animateMotion puts its target where the specification and the browsers have it (GitHub #1194)" {
    try helpers.onFreshThread(motions);
}

/// The place is the element's for every reader, and at every moment: what the motion's attributes, its `mpath` and the path that this names say
/// now, with no motion that was removed.
fn readers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>body { margin: 0 } svg { display: block }</style><svg id=s width=400 height=300><path id=way d="M0,0 H200"/><rect id=r width=20 height=10><animateMotion id=m dur=4s fill=freeze path="M100,50 H200"/></rect><g id=g><rect width=5 height=5 /><animateMotion id=n dur=4s fill=freeze><mpath id=p href="#way"/></animateMotion></g></svg>';
        \\globalThis.said = [];
        \\const box = b => [b.x, b.y, b.width, b.height].map(v => Math.round(v * 100) / 100).join(' ');
        \\globalThis.tell = what => said.push(what + ': ' + [box(r.getBoundingClientRect()), box(r.getBBox()), box(s.getBBox()), document.elementFromPoint(155, 55).id, document.elementFromPoint(3, 8).id, g.getCTM().e].join(', '));
    );
    try page.settle();
    try page.run(
        \\s.pauseAnimations(), s.setCurrentTime(2);
        \\tell('at two seconds');
        \\m.setAttribute('rotate', '90'), tell('turned');
        \\m.setAttribute('path', 'M0,0 H20'), m.removeAttribute('rotate'), tell('another path');
        \\m.setAttribute('keyPoints', '1;0'), m.setAttribute('keyTimes', '0;1'), m.setAttribute('path', 'M0,0 H100'), s.setCurrentTime(1), tell('backwards');
        \\way.setAttribute('d', 'M0,0 H40'), tell('the path that an mpath names');
        \\const named = p;
        \\named.remove(), tell('no mpath');
        \\n.append(named), tell('it is back');
        \\m.remove(), tell('no motion');
    );
    const said = try page.evaluate("said.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\at two seconds: 150 50 20 10, 0 0 20 10, 0 0 200 60, r, s, 100
        \\turned: 140 50 10 20, 0 0 20 10, 0 0 200 70, s, s, 100
        \\another path: 10 0 20 10, 0 0 20 10, 0 0 200 10, s, s, 100
        \\backwards: 75 0 20 10, 0 0 20 10, 0 0 200 10, s, s, 50
        \\the path that an mpath names: 75 0 20 10, 0 0 20 10, 0 0 95 10, s, s, 10
        \\no mpath: 75 0 20 10, 0 0 20 10, 0 0 95 10, s, s, 0
        \\it is back: 75 0 20 10, 0 0 20 10, 0 0 95 10, s, s, 10
        \\no motion: 0 0 20 10, 0 0 20 10, 0 0 40 10, s, r, 10
    , said);
}

test "parse2_svg_motion: the boxes and the hits of what moves are where it is, at every change of the motion (GitHub #1194)" {
    try helpers.onFreshThread(readers);
}

/// A motion that runs, in a page that runs: it has come to the end when its `endEvent` is there.
fn running() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<svg width=200 height=100><rect id=r width=20 height=20><animateMotion id=m from="0,0" to="100,0" dur="10ms" fill="freeze"/></rect></svg>';
        \\globalThis.at = 'nothing came';
        \\m.addEventListener('endEvent', () => requestAnimationFrame(() => { at = r.getCTM().e + ' ' + r.getCTM().f; }));
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the end of the motion")) {
        const at = try page.evaluate("at");
        defer testing.allocator.free(at);
        if (!std.mem.eql(u8, at, "nothing came")) return testing.expectEqualStrings("100 0", at);
        try page.turn();
    }
    return error.TheMotionNeverEnded;
}

test "parse2_svg_motion: a motion that runs comes to its end (GitHub #1194)" {
    try helpers.onFreshThread(running);
}

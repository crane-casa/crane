//! A node that a page gave to a slot leaves it with moveBefore(), as it does with any other move (GitHub #1810).
//!
//! DOM "move" removes the node from its old parent's children and then has its slot look for its slottables. Here the node names its old parent until it has the
//! new one, and a slot of a shadow root whose assignment is "manual" asked it for that name: the node stayed among the assigned nodes, was shown in both places,
//! and no slotchange was fired. What is expected is what Chrome 160 and Firefox 162 answer (Safari 27.3 has no moveBefore()).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const made =
    \\{ const ways = {
    \\    'out of the host': [(o) => o.p.moveBefore(o.b, null), 'i and -, b in none, 1', 'i and -, b in none, 1'],
    \\    'within the host': [(o) => o.host.moveBefore(o.b, null), 'b+i and -, b in the first, 1', 'i+b and -, b in the first, 1'],
    \\    'into the host': [(o) => o.host.moveBefore(o.u, o.b), 'b+i+u and -, b in the first, 1', 'u+b+i and -, b in the first, 1'],
    \\    'out and back': [(o) => { o.p.moveBefore(o.b, null); o.host.moveBefore(o.b, null); }, 'b+i and -, b in the first, 1', 'i+b and -, b in the first, 1'],
    \\    'both out': [(o) => { o.p.moveBefore(o.b, null); o.p.moveBefore(o.i, null); }, '- and -, b in none, 1', '- and -, b in none, 1'],
    \\    'the other slot had it last': [(o) => { o.t.assign(o.b); o.p.moveBefore(o.b, null); }, 'i and -, b in none, 2', 'i and -, b in none, 2'],
    \\  };
    \\  globalThis.cases = [];
    \\  for (const way in ways) for (const mode of ['manual', 'named']) { const frame = document.createElement('div'); document.body.append(frame); frame.innerHTML = '<div id=host><b id=b>bbbb</b><i id=i>i</i></div><p id=p><u id=u>u</u></p>';
    \\    const o = { way, mode, right: ways[way][mode === 'manual' ? 1 : 2], act: ways[way][0], changes: 0 }; for (const id of ['host', 'b', 'i', 'p', 'u']) o[id] = frame.querySelector('#' + id);
    \\    const root = o.host.attachShadow({ mode: 'open', slotAssignment: mode }); root.innerHTML = '<slot></slot><slot name=n></slot>'; [o.s, o.t] = root.children; if (mode === 'manual') o.s.assign(o.b, o.i, o.u);
    \\    for (const slot of [o.s, o.t]) slot.addEventListener('slotchange', () => o.changes++); cases.push(o); } }
;

const moved =
    \\document.body.offsetWidth; for (const o of cases) { o.changes = 0; o.act(o); o.wide = o.b.getBoundingClientRect().width > 0; }
;

const asked =
    \\cases.map((o) => { const ids = (s) => s.assignedNodes().map((n) => n.id).join('+') || '-', said = `${ids(o.s)} and ${ids(o.t)}, b in ${o.b.assignedSlot === o.s ? 'the first' : o.b.assignedSlot === o.t ? 'the second' : 'none'}, ${o.changes}`; return said === o.right && o.wide ? '' : `${o.way}, ${o.mode}: ${said}, shown ${o.wide}, and not ${o.right}`; }).filter(Boolean).join('\n') || 'right'
;

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(made);
    try page.settle();
    try page.run(moved);
    try page.settle();
    const answer = try page.evaluate(asked);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "a node leaves the slot that assign() gave it to when moveBefore() takes it out of the host" {
    try helpers.onFreshThread(run);
}

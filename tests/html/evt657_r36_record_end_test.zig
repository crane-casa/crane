//! Lane evt657 round 36 (GitHub #947): a MutationRecord that script is done with ends with no destruction chain.
//!
//! An observer that is told of a change is given a record of it, which dies with the callback: the steps of its chain, its slot
//! and its block went back one at a time, some 700 of the 5,900 instructions of a write and the takeRecords() that asks for it.
//! What a record holds is a count on each node it names, one on the name of an attribute and one on its old value, and they are
//! let go of by its plain end (runtime.VTable.ends_plainly).
//!
//! The first test counts the plain ends of records of every kind. The second lets records be the last to hold what they name, and
//! the third reads records that waited while everything else went.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");

fn plainEnds() !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "plain_object_ends")) return @intCast(counter.value);
    return error.CounterMissing;
}

const round_size = 1000;

const Case = struct { what: []const u8, options: []const u8, change: []const u8 };

const cases = [_]Case{
    .{ .what = "of an attribute", .options = "{ attributes: true }", .change = "el.setAttribute('data-q', i & 1 ? 'a' : 'b');" },
    .{ .what = "of an attribute of a page's own, with its old value", .options = "{ attributes: true, attributeOldValue: true }", .change = "el.setAttribute('data-' + (i % 7), 'a value of its own: ' + i);" },
    .{ .what = "of a child that comes or goes", .options = "{ childList: true }", .change = "if (el.firstChild) el.firstChild.remove(); else el.append(document.createElement('i'));" },
    .{ .what = "of a child between others", .options = "{ childList: true }", .change = "if (row.children.length === 3) row.children[1].remove(); else row.insertBefore(document.createElement('i'), row.lastChild);" },
    .{ .what = "of a text", .options = "{ characterData: true }", .change = "text.data = 'x' + i;" },
};

fn endPlainly() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.el = document.body.appendChild(document.createElement('b')); globalThis.row = document.body.appendChild(document.createElement('p')); row.innerHTML = '<u></u><s></s>'; globalThis.text = document.body.appendChild(new Text('x')); globalThis.seen = 0;");
    var failed = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.observer = new MutationObserver(() => {{}}); for (const node of [el, row, text]) observer.observe(node, {s}); (() => {{ for (let i = 0; i < {d}; i++) {{ {s} seen += observer.takeRecords().length; }} }})(); observer.disconnect();", .{ case.options, round_size, case.change });
        defer testing.allocator.free(source);
        try page.run(source);
        try page.run("TestUtils.gc(); TestUtils.gc(); seen = 0;");
        const before = try plainEnds();
        try page.run(source);
        try page.run("TestUtils.gc(); TestUtils.gc();");
        const ended = try plainEnds() - before;
        try page.run("if (seen < 900) throw new Error('only ' + seen + ' records');");
        if (ended < round_size * 9 / 10) {
            std.debug.print("a record {s}: {d} of {d} ended plainly\n", .{ case.what, ended, round_size });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r36: a record that script is done with ends with no destruction chain" {
    try h.onFreshThread(endPlainly);
}

/// Only records name the nodes, their attributes' names and values: all of it goes with them.
fn lastToHold() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.observer = new MutationObserver(() => {});
        \\globalThis.round = () => {
        \\  const host = document.createElement('div'); observer.observe(host, { childList: true, attributes: true, attributeOldValue: true, subtree: true, characterData: true, characterDataOldValue: true });
        \\  for (let i = 0; i < 40; i++) { const p = document.createElement('p'); p.append('text ' + i, document.createElement('i')); host.append(p); if (i % 3 === 0) p.setAttribute('data-n' + i, 'value ' + i); if (i % 4 === 0) p.firstChild.data += '!'; if (i % 2) p.remove(); }
        \\  host.replaceChildren(document.createElement('u'), 'x');
        \\  return observer.takeRecords().length;
        \\};
        \\if (round() < 80) throw new Error('too few records');
    );
    const settle = struct {
        fn run(of: h.Page) !void {
            for (0..3) |_| {
                try of.run("TestUtils.gc();");
                while (!of.browser.agent_host.deferred_teardown.isEmpty()) _ = try of.browser.runEventLoopBlocking(20);
            }
        }
    }.run;
    try settle(page);
    const live = h.dom.instance_bridge.entryCount(page.browser.scope);
    const held = page.browser.scope.dom_memory.held();
    for (0..4) |_| {
        try page.run("round(); round();");
        try settle(page);
        try testing.expectEqual(live, h.dom.instance_bridge.entryCount(page.browser.scope));
        try testing.expectEqual(held, page.browser.scope.dom_memory.held());
    }
}

test "evt657 r36: what only a record names goes with it" {
    try h.onFreshThread(lastToHold);
}

/// Records that script keeps, or that wait to be delivered, name what they named, whatever else goes.
fn kept() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.kept = []; globalThis.delivered = [];
        \\globalThis.observer = new MutationObserver((records) => { delivered.push(...records.filter((r, i) => i % 5 === 0)); });
        \\globalThis.host = document.body.appendChild(document.createElement('div')); observer.observe(host, { childList: true, attributes: true, attributeOldValue: true, subtree: true });
        \\(() => { for (let i = 0; i < 300; i++) { const p = document.createElement('p'); p.id = 'p' + i; host.append(p); p.setAttribute('data-n', 'v' + i); p.setAttribute('data-n', 'w' + i); p.remove(); const taken = observer.takeRecords(); if (i % 3 === 0) kept.push(taken); if (i % 50 === 0) TestUtils.gc(); } })();
        \\TestUtils.gc(); TestUtils.gc();
        \\kept.forEach((taken, k) => {
        \\  const i = 3 * k, [added, first, second, removed] = taken;
        \\  if (taken.length !== 4 || added.addedNodes[0].id !== 'p' + i || first.oldValue !== null || second.oldValue !== 'v' + i || second.attributeName !== 'data-n' || removed.removedNodes[0] !== added.addedNodes[0] || second.target !== added.addedNodes[0] || removed.target !== host) throw new Error('record ' + i);
        \\});
        \\kept.length = 0;
        \\(() => { for (let i = 0; i < 100; i++) { const p = document.createElement('p'); p.id = 'q' + i; host.append(p); p.remove(); } })();
        \\TestUtils.gc();
    );
    _ = try page.browser.runEventLoopBlocking(20);
    try page.run(
        \\TestUtils.gc(); TestUtils.gc();
        \\if (delivered.length !== 40) throw new Error(delivered.length + ' of 40');
        \\delivered.forEach((r, k) => { const i = Math.floor(5 * k / 2), node = r.addedNodes[0] || r.removedNodes[0]; if (node.id !== 'q' + i || r.target !== host) throw new Error('delivered ' + k + ': ' + node.id); });
    );
}

test "evt657 r36: a record that script keeps names what it named, whatever else is collected" {
    try h.onFreshThread(kept);
}

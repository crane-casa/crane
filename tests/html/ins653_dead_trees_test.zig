//! Lane ins653 (GitHub #758): a tree of up to a thousand nodes that script dropped is freed where the last of its wrappers' references
//! goes, as a lone node is (dom.plain_teardown Slice.freeTree). A page that copies a template's row and takes it out again, or
//! makes a list and drops it, leaves one such tree for each; by the agent's teardown queue it cost an item, a walk to weigh it
//! and two to free it, more than its four nodes cost to free.
//!
//! What else holds a tree, or is more to it, is found: a node that script has, a listener, a tree inside a host, and more nodes
//! than go in one go. Such a tree is the queue's, with what is left of it.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const give_up = @import("give_up");
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

fn queueOf(fixture: *Fixture) *runtime.gc.DeferredTeardown {
    return engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
}

fn settle(fixture: *Fixture) !void {
    try fixture.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try fixture.browser.runEventLoopBlocking(20);
        if (queueOf(fixture).isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

/// The page's document has each attribute list that a parser made for it for ten seconds from the first of them (dom.attribute_block_cache),
/// which pass in the middle on a slow host: they are over.
fn endSharedLists(fixture: *Fixture) !void {
    const state = dom.document_state.Registry.get(fixture.browser.current_context.?.document_instance.?) orelse return error.NoDocument;
    const shared = state.interaction_state orelse return;
    if (shared.attribute_blocks) |lists| lists.end();
}

const page_start =
    \\globalThis.row = doc.createElement('li'); row.innerHTML = '<a href=#x>Item</a> text'; row.id = 'row';
    \\globalThis.kept = []; globalThis.hosts = Array.from({ length: 20 }, () => { const h = el.appendChild(doc.createElement('p')); h.attachShadow({ mode: 'open' }).innerHTML = '<b>shadow</b>'; return h; });
    \\globalThis.patterns = Array.from({ length: 20 }, () => { const t = el.appendChild(doc.createElement('template')); t.innerHTML = '<li><b>row</b></li>'; return t; });
    \\'ok'
;

/// What a round drops a hundred of, or `of`: its nodes, and how many trees go without the queue - none, and then it is one that
/// the queue has.
const Dropped = struct { make: []const u8, nodes: u64, trees: u64 = 1, of: u64 = 100 };

const dropped = [_]Dropped{
    .{ .make = "row.cloneNode(true).nodeType;", .nodes = 4 },
    .{ .make = "const n = row.cloneNode(true); el.append(n); n.remove();", .nodes = 4 },
    .{ .make = "const p = doc.createElement('p'); p.textContent = 'a text that is longer than the node has room for in its own words';", .nodes = 2 },
    .{ .make = "const p = doc.createElement('p'); p.innerHTML = '<b></b>'.repeat(64);", .nodes = 65 },
    // A wrapper for each node, whichever of them the collection finds last: a list made and dropped, and one whose rows were
    // looked at from the bottom.
    .{ .make = "const p = doc.createElement('p'); for (let k = 0; k < 5; k++) p.appendChild(doc.createElement('b')).nodeType;", .nodes = 6 },
    .{ .make = "const n = row.cloneNode(true); let at = n.firstChild.firstChild; while (at) at = at.parentNode;", .nodes = 4 },
    // Lists of its children were read, which went before it: its own, one of a node in it, and a lone element's.
    .{ .make = "row.cloneNode(true).childNodes.length;", .nodes = 4 },
    .{ .make = "const n = row.cloneNode(true); n.children.length; n.firstChild.childNodes.length;", .nodes = 4 },
    .{ .make = "doc.createElement('p').childNodes.length;", .nodes = 1 },
    // A link whose url was asked for, and one that is changed after.
    .{ .make = "const a = doc.createElement('a'); a.href = '/x/' + i; a.pathname + a.search;", .nodes = 1 },
    .{ .make = "const a = doc.createElement('a'); a.href = '/x?' + i; a.search; a.search = '?y'; a.host;", .nodes = 1 },
    // A template with what is in it: read, filled by its markup, the usual way to make a node of a text, and one in another. The
    // node that was taken out of it is a tree of its own.
    .{ .make = "doc.createElement('template').content.nodeType;", .nodes = 2 },
    .{ .make = "const t = doc.createElement('template'); t.innerHTML = '<li><b>x</b></li>'; t.content.firstChild.nodeType;", .nodes = 5 },
    .{ .make = "const t = doc.createElement('template'); t.innerHTML = '<li><b>x</b></li>'; const n = t.content.firstChild; el.append(n); n.remove();", .nodes = 5, .trees = 2 },
    .{ .make = "const p = doc.createElement('p'); p.innerHTML = '<template><i></i><template><b></b></template></template>x';", .nodes = 8 },
    // A control that script wrote to, an option it chose, a form it asked for a control, and an img that was given a size alone.
    .{ .make = "const n = doc.createElement('input'); n.type = 'checkbox'; n.checked = true; n.indeterminate = true;", .nodes = 1 },
    .{ .make = "const n = doc.createElement('input'); n.value = 'a value that is longer than the state has room for'; n.setCustomValidity('no'); n.selectionStart;", .nodes = 1 },
    .{ .make = "const n = doc.createElement('textarea'); n.value = 'text'; n.setCustomValidity('no');", .nodes = 1 },
    .{ .make = "doc.createElement('option').selected = true;", .nodes = 1 },
    .{ .make = "const n = doc.createElement('form'); n.appendChild(doc.createElement('input')).name = 'x'; n.x.value = 'y';", .nodes = 2 },
    .{ .make = "const n = doc.createElement('img'); n.width = 3; n.height = 4; n.alt = 'x';", .nodes = 1 },
    // One whose object script was given takes its chain.
    .{ .make = "const n = doc.createElement('input'); n.value = 'x'; n.validity.valid;", .nodes = 1, .trees = 0 },
    // More nodes than go in one go.
    .{ .make = "if (i < 10) { const p = doc.createElement('p'); p.innerHTML = '<b></b>'.repeat(1024); }", .nodes = 1025, .of = 10 },
    .{ .make = "if (i < 10) { const p = doc.createElement('p'); p.innerHTML = '<b></b>'.repeat(1025); }", .nodes = 1026, .trees = 0, .of = 10 },
    // A listener on a node in it, which goes with the node, and a nonce, whose node takes its whole chain.
    .{ .make = "const p = doc.createElement('p'); p.innerHTML = '<b onclick=\"1\"></b><i></i>';", .nodes = 3 },
    .{ .make = "const p = doc.createElement('p'); p.innerHTML = '<b></b><i></i>'; p.firstChild.nonce = 'n';", .nodes = 3, .trees = 0 },
};

test "a small tree that dead wrappers held is freed with the last of them, and never queued" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    const scope = fixture.browser.scope;
    for (dropped) |case| {
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ for (let i = 0; i < 100; i++) {{ {s} }} return 'ok'; }})()", .{case.make});
        defer testing.allocator.free(script);
        // The first round makes what stays: a name's record, the style engine's.
        try fixture.expectOk(script);
        try settle(&fixture);
        try endSharedLists(&fixture);
        const live = dom.instance_bridge.entryCount(scope);
        const held = scope.dom_memory.held();
        const before = queueOf(&fixture).books;
        try fixture.expectOk(script);
        try settle(&fixture);
        try endSharedLists(&fixture);
        const after = queueOf(&fixture).books;
        errdefer std.debug.print("{s}\n  freed {d}, alone {d}, queued {d}\n", .{ case.make, after.freed_nodes - before.freed_nodes, after.freed_lone - before.freed_lone, after.queued - before.queued });
        try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
        try testing.expectEqual(held, scope.dom_memory.held());
        try testing.expectEqual(case.of * case.nodes, after.freed_nodes - before.freed_nodes);
        try testing.expectEqual(case.of * case.trees, after.freed_lone - before.freed_lone);
        try testing.expectEqual(if (case.trees == 0) case.of else 0, after.queued - before.queued);
        try testing.expectEqual(case.of * @max(case.trees, 1), after.freed_trees - before.freed_trees);
    }
}

test "a tree that a host holds, or in which script has a node, stands when its root's wrapper is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    // A shadow root and a template's contents, each looked at and dropped; a row of which script has the link.
    try fixture.expectOk("(() => { for (const h of hosts) h.shadowRoot.nodeType; for (const t of patterns) t.content.nodeType; for (let i = 0; i < 20; i++) kept.push(row.cloneNode(true).firstChild); return 'ok'; })()");
    try settle(&fixture);
    // What was freed would be another node by now.
    try fixture.expectOk("(() => { for (let i = 0; i < 200; i++) kept.push(doc.createElement('u')); kept.length = 20; return 'ok'; })()");
    try fixture.expectOk(
        \\hosts.every((h) => h.shadowRoot.innerHTML === '<b>shadow</b>' && h.shadowRoot.host === h)
        \\  && patterns.every((t) => t.content.firstChild.outerHTML === '<li><b>row</b></li>')
        \\  && kept.every((a) => a.parentNode.id === 'row' && a.parentNode.lastChild.data === ' text' && a.firstChild.data === 'Item' && a.ownerDocument === doc) ? 'ok' : 'gone'
    );
}

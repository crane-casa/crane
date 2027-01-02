//! `new Text(data)`, `new Comment(data)` and `new DocumentFragment()` make the node that the document's own factory makes (GitHub #1014,
//! #650): `document.createTextNode(data)` is made for its document, in a dead node's storage, and a constructed one took every step
//! by itself, a third more than the browsers for a node that a page appends and forgets.
//!
//! What this file pins:
//! - a constructed node is written where one that the page dropped was: the heap is asked for few, as for the factory's;
//! - it is its constructor's: its window's document's, of its window's interface, whichever window's script constructs it, and a
//!   class's; before and after collections, with its data.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const helpers = @import("refcount_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn storageIsUsedAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const slab = &page.browser.scope.slab;
    // With the collections that V8 thinks of itself, by garbage of the engine's own behind the nodes: what is dead then is storage for the next ones, but the newest.
    const count = 15_000;
    const garbage = "for (let i = 0; i < 2200; i++) globalThis.last = new Array(1000).fill(i);";
    for ([_][]const u8{ "new Text('x')", "new Text('text ' + i)", "new Comment('x')", "new DocumentFragment()" }) |make| {
        errdefer std.debug.print("of {s}\n", .{make});
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s}; }} }})(); {s}", .{ count, make, garbage });
        defer testing.allocator.free(source);
        // The first round makes what the count begins with.
        try page.run(source);
        const before = slab.stats().total_allocated;
        try page.run(source);
        const asked = slab.stats().total_allocated - before;
        errdefer std.debug.print("the heap was asked {d} times for {d}\n", .{ asked, count });
        try testing.expect(asked <= count * 3 / 10);
        try page.run("TestUtils.gc();");
        while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
    }
}

test "node650: a node that a page constructs is written where one that it dropped was" {
    try helpers.onFreshThread(storageIsUsedAgain);
}

fn itsConstructors() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.is = (what, got, want) => { if (!Object.is(got, want)) throw new Error(`${what}: ${String(got)} for ${String(want)}`); };
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe')); globalThis.other = frame.contentWindow;
        \\globalThis.kept = [];
    );
    for (0..4) |_| {
        try page.run(
            \\(function () {
            \\  for (const [name, w] of [['this window', window], ['a frame', other]]) for (let i = 0; i < 50; i++) {
            \\    const text = new w.Text('t' + i), comment = new w.Comment('c' + i), fragment = new w.DocumentFragment();
            \\    for (const [node, Type, data, type] of [[text, w.Text, 't' + i, 3], [comment, w.Comment, 'c' + i, 8], [fragment, w.DocumentFragment, null, 11]]) {
            \\      const what = Type.name + ' of ' + name;
            \\      is(what + ': prototype', Object.getPrototypeOf(node), Type.prototype); is(what + ': ownerDocument', node.ownerDocument, w.document); is(what + ': nodeValue', node.nodeValue, data); is(what + ': nodeType', node.nodeType, type);
            \\      is(what + ': parentNode', node.parentNode, null); is(what + ': isConnected', node.isConnected, false); is(what + ': firstChild', node.firstChild, null); is(what + ': getRootNode', node.getRootNode(), node); is(what + ': own keys', Reflect.ownKeys(node).length, 0);
            \\      if (i % 10 === 0) { node.mark = i; kept.push([node, Type, data, i]); }
            \\    }
            \\    fragment.append(text, comment); is('a tree of them', fragment.childNodes.length, 2);
            \\  }
            \\  // A class of a page's, and one that asks for more than a String.
            \\  class Mine extends Text { get twice() { return this.data + this.data; } } is('a class', new Mine('m').twice, 'mm'); is('its document', new Mine('m').ownerDocument, document); is('its prototype', Object.getPrototypeOf(new Mine()), Mine.prototype);
            \\  is('no argument', new Text().data, ''); is('undefined', new Text(undefined).data, ''); is('a number', new Text(5).data, '5'); is('null', new Comment(null).data, 'null');
            \\  is('another NewTarget', Object.getPrototypeOf(Reflect.construct(Text, ['x'], other.Comment)), other.Comment.prototype);
            \\  for (const [node, Type, data, i] of kept) { is('kept: prototype', Object.getPrototypeOf(node), Type.prototype); is('kept: nodeValue', node.nodeValue, data); is('kept: mark', node.mark, i); }
            \\})();
        );
        try page.run("TestUtils.gc();");
        try loop_settle.settle(page.browser);
    }
    // A window whose document is another by now, and one whose frame has gone: its constructor's node is its own document's still.
    try page.run("globalThis.T = other.Text; globalThis.theirs = other.document; other.document.open(); other.document.write('<p>new</p>'); other.document.close(); is('a document that was opened', new T('x').ownerDocument, other.document);");
    try page.run("const gone = T; const its = theirs; frame.remove(); try { is('a frame that has gone', new gone('x').ownerDocument, its); } catch (e) { if (e.message && e.message.includes(' for ')) throw e; }");
}

test "node650: a node that a page constructs is of its constructor's window, with its data, for as long as the page keeps it" {
    try helpers.onFreshThread(itsConstructors);
}

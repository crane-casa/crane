//! A direct read that meets a node with no wrapper yet gives it one on its own path (GitHub #650; engines/v8
//! direct_members.zig `wrapPlainly`): the realm's prepared object, one call into V8, the call's return slot.
//!
//! A page that walks a tree, asks for a selector's first match or indexes a list meets most nodes once. The read was
//! direct already; the wrapper was the generic conversion's, with a binding call's bracket around it, the world, a handle
//! and a call for the return value.
//!
//! What this file pins:
//! - it engages for every kind of direct read that answers a node: a hundred reads of a hundred new nodes, and no binding
//!   entry;
//! - a node whose wrap is more than a copy takes the long way, and is the same object from then on;
//! - the wrapper is of the node's own realm, whichever realm's function read it.
//! That what a collection found dead is freed all the same is tests/v8/node650_direct_create_gc_test.zig's.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

const Read = struct {
    what: []const u8,
    /// Makes nodes script has not seen, and `at`, where the reads start.
    prepare: []const u8,
    /// Reads one of them and adds to `k`.
    body: []const u8,
};

const reads = [_]Read{
    .{ .what = "firstChild", .prepare = "globalThis.at = boxOf('<b>'.repeat(101));", .body = "at = at.firstChild; if (at) k++;" },
    .{ .what = "lastChild", .prepare = "globalThis.at = boxOf('<b>'.repeat(101));", .body = "at = at.lastChild; if (at) k++;" },
    .{ .what = "firstElementChild", .prepare = "globalThis.at = boxOf('<b>'.repeat(101));", .body = "at = at.firstElementChild; if (at) k++;" },
    .{ .what = "lastElementChild", .prepare = "globalThis.at = boxOf('<b>'.repeat(101));", .body = "at = at.lastElementChild; if (at) k++;" },
    .{ .what = "nextSibling", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(101)).firstChild;", .body = "at = at.nextSibling; if (at) k++;" },
    .{ .what = "previousSibling", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(101)).lastChild;", .body = "at = at.previousSibling; if (at) k++;" },
    .{ .what = "nextElementSibling", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(101)).firstChild;", .body = "at = at.nextElementSibling; if (at) k++;" },
    .{ .what = "previousElementSibling", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(101)).lastChild;", .body = "at = at.previousElementSibling; if (at) k++;" },
    .{ .what = "a text's nextSibling", .prepare = "globalThis.at = boxOf('a<!--b-->'.repeat(60)).firstChild;", .body = "at = at.nextSibling; if (at) k++;" },
    .{ .what = "parentNode", .prepare = "globalThis.at = boxOf('<b>'.repeat(100) + '<i></i>').querySelector('i');", .body = "at = at.parentNode; if (at) k++;" },
    .{ .what = "parentElement", .prepare = "globalThis.at = boxOf('<b>'.repeat(100) + '<i></i>').querySelector('i');", .body = "at = at.parentElement; if (at) k++;" },
    .{ .what = "querySelector", .prepare = "globalThis.at = Array.from({ length: 101 }, () => boxOf('<p></p>')); at.pop().querySelector('p');", .body = "if (at[i].querySelector('p')) k++;" },
    .{ .what = "item", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(100)).childNodes;", .body = "if (at.item(i)) k++;" },
    .{ .what = "an index", .prepare = "globalThis.at = boxOf('<p></p>'.repeat(100)).childNodes;", .body = "if (at[i]) k++;" },
};

const setup =
    \\globalThis.boxOf = (html) => { const box = document.createElement('div'); box.innerHTML = html; return box; };
    \\// The first wrapper of an interface in a realm is made the long way.
    \\globalThis.learned = [...boxOf('<p></p><b></b><i></i>a<!--b-->').childNodes];
    \\'ok'
;

/// Of a hundred reads: a collection or the report of the DOM's bytes may be owed at one, whose wrapper the generic
/// conversion makes, and pays it.
const nearly_all = 95;

test "a read of a node script has not seen makes its wrapper with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    inline for (reads) |read| {
        try fixture.expectOk(read.prepare ++ " 'ok'");
        const wraps = try fixture.counter("plain_node_wraps");
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk("(() => { let k = 0, at = globalThis.at; for (let i = 0; i < 100; i++) { " ++ read.body ++ " } return k === 100 ? 'ok' : 'k=' + k; })()");
        const entered = try fixture.bindingEntries() - entries;
        errdefer std.debug.print("{s}: {d} binding entries\n", .{ read.what, entered });
        try testing.expect(entered <= 100 - nearly_all);
        try testing.expectEqual(wraps + 100, try fixture.counter("plain_node_wraps"));
        try testing.expect(try fixture.counter("direct_member_calls") - direct >= nearly_all);
    }
}

test "a node whose wrap is more than a copy is wrapped by the same read, and is the same object from then on" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, first, again, type) => {
        \\  if (first !== again) bad.push(what + ': two objects');
        \\  if (!(first instanceof type)) bad.push(what + ': ' + Object.prototype.toString.call(first));
        \\};
        \\// The first of its interface in this realm, and the second.
        \\const quotes = boxOf('<blockquote></blockquote><q></q>');
        \\same('the first', quotes.firstChild, quotes.firstChild, HTMLQuoteElement);
        \\same('the second', quotes.lastChild, quotes.lastChild, HTMLQuoteElement);
        \\// A document's wrapper has more to it.
        \\const owner = boxOf('<template><p></p></template>').firstChild.content.firstChild;
        \\same('a template\'s document', owner.ownerDocument, owner.ownerDocument, Document);
        \\// A node that keeps something for script from before it had a wrapper.
        \\const box = boxOf('<p onclick="this.seen = 1"></p><p></p>');
        \\box.firstChild.click();
        \\if (box.firstChild.seen !== 1) bad.push('its handler\'s node is another');
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "the wrapper is of the node's own realm, whichever realm's function reads it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    try fixture.expectOk(
        \\const bad = [];
        \\const frame = document.body.appendChild(document.createElement('iframe'));
        \\const other = frame.contentDocument, W = frame.contentWindow;
        \\const read = (window, node, name) => {
        \\  for (let at = window.Node.prototype; at; at = Object.getPrototypeOf(at)) {
        \\    const found = Object.getOwnPropertyDescriptor(at, name);
        \\    if (found) return found.get.call(node);
        \\  }
        \\};
        \\other.body.innerHTML = '<p></p>'.repeat(6);
        \\const here = boxOf('<p></p>'.repeat(6));
        \\for (const [by, what] of [[window, 'this'], [W, 'the frame\'s']]) for (const [parent, owner] of [[other.body, W], [here, window]]) {
        \\  let at = read(by, parent, 'firstChild');
        \\  for (let i = 0; i < 6; i++, at = read(by, at, 'nextSibling')) {
        \\    if (Object.getPrototypeOf(at) !== owner.HTMLParagraphElement.prototype) bad.push(what + ' read, child ' + i + ': another realm');
        \\    if (parent.childNodes[i] !== at) bad.push(what + ' read, child ' + i + ': another object');
        \\  }
        \\}
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

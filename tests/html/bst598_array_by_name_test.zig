//! Lane bst598 (GitHub #678): a document has its `adoptedStyleSheets` by name, and a setter reads an `any` value where the call has it.
//!
//! Each read and each set of `document.adoptedStyleSheets` looked the array up again: a private property of the document's wrapper, a
//! handle of what was there, and for a set the state behind the Proxy's handler, 1,600 instructions of the 6,400 that a set of four
//! sheets took (Chrome 160: 3,340). The value of a set was given a handle of its own, and the realm that ran another.
//!
//! Held here: that neither is so, and what must stay true without them - a value that a setter keeps lives past the call, a collection
//! in the middle of the conversion moves nothing that is still read, and an array is its owner's one array for as long as either lives.

const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const Fixture = bind621_page.Fixture;

const setup =
    \\globalThis.s = [1, 2, 3, 4].map((i) => { const x = new CSSStyleSheet(); x.replaceSync('#a { order: ' + i + ' }'); return x; });
    \\globalThis.names = (root = document) => Array.from(root.adoptedStyleSheets, (x) => s.indexOf(x)).join('');
    \\globalThis.host = document.body.appendChild(document.createElement('div'));
    \\host.attachShadow({ mode: 'open' }).innerHTML = '<p>text</p>';
    \\'ok'
;

/// 100 rounds of `body` make no more handles than a few that the calls into the page need.
fn expectNoHandles(fixture: *Fixture, comptime body: []const u8) !void {
    const before = try fixture.counter("globals_created");
    try fixture.expectOk(bind621_page.loopOf(body));
    const handles = try fixture.counter("globals_created") - before;
    if (handles >= 100) std.debug.print("{d} handles in 100 rounds of: {s}\n", .{ handles, body });
    try testing.expect(handles < 100);
}

test "bst598 array by name: a read and a set of adoptedStyleSheets make no handle, and the read is answered where the document is" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    for ([_][]const u8{ "document", "host.shadowRoot" }) |root| {
        var source: [400]u8 = undefined;
        // The first of each makes what every one uses.
        try fixture.expectOk(try std.fmt.bufPrint(&source, "globalThis.root = {s}; for (const x of [s, [s[0]], s]) root.adoptedStyleSheets = x; root.adoptedStyleSheets.length === 4 ? 'ok' : 'no'", .{root}));
        try expectNoHandles(&fixture, "root.adoptedStyleSheets = s; k++;");
        try expectNoHandles(&fixture, "root.adoptedStyleSheets = i & 1 ? s : [s[0]]; k++;");
        const answered = try fixture.answeredAtOnce();
        try expectNoHandles(&fixture, "k += root.adoptedStyleSheets.length === 4;");
        try testing.expect(try fixture.answeredAtOnce() >= answered + 100);
    }
}

fn keptAndCollected() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // A setter that keeps what it is given, of elements that only it knows then.
    try page.run(
        \\customElements.define('x-a', class extends HTMLElement { constructor() { super(); this.its = this.attachInternals(); } });
        \\globalThis.custom = document.body.appendChild(document.createElement('x-a'));
        \\for (const name of ['one', 'two']) document.body.appendChild(document.createElement('i')).id = name;
        \\custom.its.ariaControlsElements = [document.getElementById('one'), document.getElementById('two')];
        \\custom.ariaDescribedByElements = [document.getElementById('two')];
        \\custom.ariaOwnsElements = { *[Symbol.iterator]() { collectNow(); yield document.getElementById('one'); collectNow(); yield document.getElementById('two'); } };
        \\collectNow();
        \\const ids = (list) => list.map((e) => e.id).join();
        \\if (ids(custom.its.ariaControlsElements) !== 'one,two' || ids(custom.ariaDescribedByElements) !== 'two' || ids(custom.ariaOwnsElements) !== 'one,two') throw new Error('kept');
        \\custom.ariaOwnsElements = null; custom.its.ariaControlsElements = null;
        \\if (custom.ariaOwnsElements !== null || custom.its.ariaControlsElements !== null) throw new Error('null');
    );
    // The page's code runs in the conversion, and collects: what it was given is still there, and what it gave.
    try page.run(
        \\{
        \\  const fresh = (i) => { const x = new CSSStyleSheet(); x.replaceSync('body { z-index: ' + i + ' }'); return x; };
        \\  document.adoptedStyleSheets = { *[Symbol.iterator]() { collectNow(); yield fresh(1); collectNow(); yield fresh(2); collectNow(); } };
        \\  collectNow();
        \\  document.adoptedStyleSheets = [...document.adoptedStyleSheets, fresh(7)];
        \\}
        \\collectNow();
        \\if (document.adoptedStyleSheets.length !== 3 || document.adoptedStyleSheets[0].cssRules[0].style.zIndex !== '1') throw new Error('list');
        \\if (getComputedStyle(document.body).zIndex !== '7') throw new Error(getComputedStyle(document.body).zIndex);
    );
    // A value that is no object, and none at all.
    try page.run(
        \\{
        \\  document.adoptedStyleSheets = [s[1]];
        \\  const set = Object.getOwnPropertyDescriptor(Document.prototype, 'adoptedStyleSheets').set;
        \\  let threw = 0;
        \\  for (const value of [undefined, null, true, 7, 'ab', Symbol.iterator, 1n]) try { document.adoptedStyleSheets = value; } catch (e) { threw += e instanceof TypeError; }
        \\  try { set.call(document); } catch (e) { threw += e instanceof TypeError; }
        \\  if (threw !== 8 || names() !== '1') throw new Error(threw + ' ' + names());
        \\}
    );
}

test "bst598 array by name: a value that a setter keeps is the value past the call, and a collection in the middle of it changes nothing" {
    try helpers.onFreshThread(keptAndCollected);
}

fn oneArray() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // What a page wrote on the array is on it, whatever became of the wrapper that it was read from.
    try page.run("host.shadowRoot.adoptedStyleSheets.mark = 'mine'; host.shadowRoot.adoptedStyleSheets = [s[2]];");
    for (0..3) |_| try page.run(
        \\collectNow();
        \\if (host.shadowRoot.adoptedStyleSheets.mark !== 'mine' || names(host.shadowRoot) !== '2') throw new Error(names(host.shadowRoot));
    );
    // An array whose owner is gone is an array still.
    try page.run("globalThis.kept = host.shadowRoot.adoptedStyleSheets; host.remove(); globalThis.host = null;");
    for (0..3) |_| {
        try page.turn();
        try page.run("collectNow();");
    }
    try page.run("kept.push(s[0]); if (kept.length !== 2 || kept[0] !== s[2] || kept.mark !== 'mine' || kept.pop() !== s[0]) throw new Error(kept.length);");
    // One whose document's page went, read and set by this page.
    try page.run(
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.other = frame.contentDocument; other.adoptedStyleSheets = [new frame.contentWindow.CSSStyleSheet()];
        \\globalThis.kept = other.adoptedStyleSheets; frame.remove();
    );
    for (0..3) |_| {
        try page.turn();
        try page.run("collectNow();");
    }
    try page.run("if (kept.length !== 1 || other.adoptedStyleSheets !== kept) throw new Error(kept.length);");
    // And owners that come and go, each with an array of its own.
    try page.run(
        \\for (let i = 0; i < 300; i++) {
        \\  const e = document.createElement('div'), root = e.attachShadow({ mode: 'closed' });
        \\  root.adoptedStyleSheets = [s[i & 3]];
        \\  if (root.adoptedStyleSheets[0] !== s[i & 3]) throw new Error(i);
        \\  if (i % 100 === 50) collectNow();
        \\}
        \\collectNow(); document.adoptedStyleSheets = s;
        \\if (names() !== '0123') throw new Error(names());
    );
}

test "bst598 array by name: an owner has one array for as long as either lives" {
    try helpers.onFreshThread(oneArray);
}

test "bst598 array by name: the array of a root takes one handle of the engine's" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The first makes what every array uses.
    try fixture.expectOk(
        \\globalThis.roots = Array.from({ length: 1001 }, () => document.createElement('div').attachShadow({ mode: 'open' }));
        \\roots[1000].adoptedStyleSheets.length === 0 ? 'ok' : 'no'
    );
    const before = try fixture.counter("global_handle_bytes");
    try fixture.expectOk("globalThis.arrays = roots.slice(0, 1000).map((root) => root.adoptedStyleSheets); new Set(arrays).size === 1000 ? 'ok' : 'no'");
    const bytes = try fixture.counter("global_handle_bytes") - before;
    // A handle is four words of V8's. (GitHub #1138: 26,000 arrays of a page had two each, and V8 gives back no room for handles.)
    errdefer std.debug.print("{d} bytes of handles for 1,000 arrays\n", .{bytes});
    try testing.expect(bytes < 1500 * 4 * @sizeOf(usize));
}

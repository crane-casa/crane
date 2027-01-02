//! A collection in the middle of a node's making, whichever place it comes at, ends nothing of the node (GitHub #1417).
//!
//! The first node after a collection, and one that finds no anchor ready, is wrapped by calls of V8's that ask for memory (young_nodes.zig
//! `makeSlowly`, `takeSlowly`), and so is what a page does next to it. A collection there moves the object that is just being made, or finds it
//! before its slot leads to it; and where V8 begins to mark for one, beside the page's script, it is V8 from there on that ties a node to its
//! wrapper. No page meets that but by chance, and no other test. So each way to a node's wrapper is gone here with a full collection, with a
//! young one and with the start of V8's marking at every place where the adapter asks V8 for memory (every_allocation.zig, `everyPlace`): in a
//! page that has wrapped nothing since the last collection, in one that has anchors ready, in one that keeps its nodes and has none, and while
//! V8 marks already.
//!
//! An object that is no node has nothing beside its wrapper at first, and gets all of it at once when anything takes hold of it, which may be in
//! the middle of any call (young_objects.zig `settle`). Nothing collects between the two halves of that: V8's C++ heap is told to wait, and V8's
//! own is asked for nothing. So no test's collection may come there either, or it finds what no page can meet; and a collection at every other
//! place of such a call leaves the object as it should be.

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const Page = fixture.Page;

/// `make` gives what the call has, `call` is what is made with a collection at each of its places, and `right` says whether its node is what it
/// should be.
const Way = struct { make: []const u8 = "({})", call: []const u8, right: []const u8 };

const ways = [_]Way{
    .{ .call = "document.createElement('div')", .right = "got instanceof HTMLDivElement && got.localName === 'div'" },
    .{ .call = "document.createElement('unknown')", .right = "got instanceof HTMLUnknownElement && got.localName === 'unknown'" },
    .{ .call = "document.createElementNS('http://www.w3.org/2000/svg', 'g')", .right = "got.namespaceURI === 'http://www.w3.org/2000/svg'" },
    .{ .call = "document.createTextNode('t')", .right = "got instanceof Text && got.data === 't'" },
    .{ .call = "document.createDocumentFragment()", .right = "got instanceof DocumentFragment && got.childNodes.length === 0" },
    .{ .call = "document.createAttribute('a')", .right = "got instanceof Attr && got.name === 'a'" },
    .{ .call = "new Text('t')", .right = "got instanceof Text && got.data === 't'" },
    .{ .call = "new Comment('c')", .right = "got instanceof Comment && got.data === 'c'" },
    .{ .call = "new DocumentFragment()", .right = "got instanceof DocumentFragment" },
    .{ .call = "document.createElement('div').attachShadow({ mode: 'open' })", .right = "got instanceof ShadowRoot && got.host.localName === 'div' && got.host.shadowRoot === got" },
    // A node that was there before anybody asked for its object.
    .{ .make = "(() => { const p = document.createElement('p'); p.innerHTML = '<b>x</b>y'; return p; })()", .call = "made.firstChild", .right = "got.localName === 'b' && got.parentNode === made && made.firstChild === got" },
    .{ .make = "(() => { const p = document.createElement('p'); p.innerHTML = '<b>x</b>y'; return p; })()", .call = "[...made.childNodes]", .right = "got.length === 2 && got[0].localName === 'b' && got[1].data === 'y' && got[1].parentNode === made" },
    .{ .make = "(() => { const p = document.createElement('p'); p.innerHTML = '<b>x</b>y'; return p; })()", .call = "made.cloneNode(true)", .right = "got !== made && got.firstChild.localName === 'b' && got.textContent === 'xy'" },
    .{ .make = "(() => { const p = document.createElement('p'); p.innerHTML = '<b class=k>x</b>y'; return p; })()", .call = "made.querySelector('.k')", .right = "got.localName === 'b' && got === made.firstChild" },
    // What gives a young wrapper its handle: something of the page's on it, a listener, the page's own keep.
    .{ .make = "((heard) => ({ heard, listen: () => { heard.count = (heard.count ?? 0) + 1; } }))({})", .call = "((e) => { e.addEventListener('click', made.listen); document.documentElement.append(e); e.click(); return e; })(document.createElement('i'))", .right = "(got.click(), got.remove(), made.heard.count === 2)" },
    .{ .call = "((e) => { e.mine = made; document.documentElement.append(e); return document.documentElement.lastChild; })(document.createElement('i'))", .right = "(got.remove(), got.mine === made)" },
};

const Before = struct { says: []const u8, script: []const u8 };

/// What comes right before each call.
const befores = [_]Before{
    .{ .says = "after a full collection", .script = "whole()" },
    .{ .says = "after nodes that were dropped", .script = "((() => { for (let i = 0; i < 40; i++) document.createElement('div'); })(), young(), document.createElement('div'))" },
    .{ .says = "in a page that keeps its nodes", .script = "keep.push(document.createElement('div'))" },
    .{ .says = "while V8 marks", .script = "whole(), marks()" },
    .{ .says = "while V8 marks, after nodes that were dropped", .script = "((() => { for (let i = 0; i < 40; i++) document.createElement('div'); })(), young(), document.createElement('div'), marks())" },
};

/// ... of an object that is no node, and what takes hold of it in the same call: the attribute that gives the same one each time, a listener,
/// what goes by another object, and a loop that asks it again and again.
const taken = [_]Way{
    .{ .call = "document.createElement('div').attributeStyleMap", .right = "got instanceof StylePropertyMap && got.size === 0" },
    .{ .call = "document.createElement('div').classList", .right = "got instanceof DOMTokenList && got.length === 0" },
    .{ .make = "((heard) => ({ heard, listen: () => { heard.count = (heard.count ?? 0) + 1; } }))({})", .call = "((t) => { t.addEventListener('x', made.listen); t.dispatchEvent(new Event('x')); return t; })(new EventTarget())", .right = "(got.dispatchEvent(new Event('x')), made.heard.count === 2)" },
    .{ .call = "new AbortController().signal", .right = "got instanceof AbortSignal && !got.aborted" },
    .{ .call = "((p) => { for (let i = 0; i < 600; i++) p.size; return p; })(new URLSearchParams('a=1'))", .right = "got.get('a') === '1'" },
};

/// What comes right before each of these.
const befores_taken = [_]Before{
    .{ .says = "after a full collection", .script = "whole()" },
    .{ .says = "after objects that were dropped", .script = "((() => { for (let i = 0; i < 40; i++) new EventTarget().addEventListener('x', whole); })(), young())" },
    .{ .says = "while V8 marks", .script = "whole(), marks()" },
};

/// A page in which each of `all` is gone through in each of `states` with a collection of each kind in `whats` at every place.
fn goThrough(all: []const Way, states: []const Before, whats: []const []const u8) !void {
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    try fixture.ok(page.realm,
        \\globalThis.keep = [];
        // (A String that was never asked for before is V8's to make; a node that finds an anchor ready asks V8 for nothing.)
        \\let texts = 0;
        \\const comes = () => { btoa('text ' + texts++); if (collectAt(0, false) !== 0) throw new Error('nothing came'); };
        \\globalThis.whole = () => { collectAt(1, true); comes(); };
        \\globalThis.young = () => { collectAt(1, false); comes(); };
        \\globalThis.marks = () => { markAt(1); comes(); };
        // It is the same object, with what the page puts on it, behind a young collection and a full one, which is the one that comes
        // before the next place, where one does (`first_whole`). Each is asked once more when the call is done with.
        \\globalThis.held = []; globalThis.first_whole = false;
        \\globalThis.stays = (got) => { const one = Array.isArray(got) ? got[0] : got; one.mark = { of: one }; held.push(one); young(); if (!first_whole) whole(); return held.at(-1).mark.of === one; };
        \\globalThis.stayed = () => { const all = held; held = []; whole(); return all.length > 0 && all.every((one) => one.mark.of === one) ? 'ok' : 'an object was lost'; };
        \\'ok'
    );
    for (all) |way| for (states) |before| for (whats) |what| {
        var buffer: [2048]u8 = undefined;
        fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\first_whole = {}; everyPlace({{ {s}, make: () => ({s}), before: () => {{ {s}; }}, call: (made) => {s}, right: (made, got) => ({s}) && stays(got), least: 0 }})
        , .{ std.mem.startsWith(u8, before.script, "whole()"), what, way.make, before.script, way.call, way.right })) catch |err| {
            std.debug.print("{s}, {s}, {s}\n", .{ way.call, before.says, what });
            return err;
        };
        fixture.ok(page.realm, "stayed()") catch |err| {
            std.debug.print("{s}, {s}, {s}\n", .{ way.call, before.says, what });
            return err;
        };
    };
}

// A test for each state: the five together take 110 billion instructions, and a machine that had much else to do gave a test of this kind 0.3
// billion a second, which is 360 s of a limit of 300 (GitHub #2515).
fn aNodeIsRight(comptime says: []const u8) !void {
    const state = comptime for (befores, 0..) |before, i| {
        if (std.mem.eql(u8, before.says, says)) break i;
    } else unreachable;
    try goThrough(&ways, befores[state..][0..1], &.{ "full: true", "full: false", "marks: true" });
}

test "node650 every place: after a full collection, a node whose wrapper is made while a collection comes is what it should be, and stays so" {
    try aNodeIsRight("after a full collection");
}

test "node650 every place: after nodes that were dropped, a node whose wrapper is made while a collection comes is what it should be, and stays so" {
    try aNodeIsRight("after nodes that were dropped");
}

test "node650 every place: in a page that keeps its nodes, a node whose wrapper is made while a collection comes is what it should be, and stays so" {
    try aNodeIsRight("in a page that keeps its nodes");
}

test "node650 every place: while V8 marks, a node whose wrapper is made while a collection comes is what it should be, and stays so" {
    try aNodeIsRight("while V8 marks");
}

test "node650 every place: while V8 marks, after nodes that were dropped, a node whose wrapper is made while a collection comes is what it should be, and stays so" {
    try aNodeIsRight("while V8 marks, after nodes that were dropped");
}

test "node650 every place: an object that is no node, and is taken hold of while a collection comes, is what it should be, and stays so" {
    try goThrough(&taken, &befores_taken, &.{ "full: false", "full: true", "marks: true" });
}

test "node650 every place: the walk of places comes to the calls that make a node's wrapper" {
    // (The calls above ask for no least number of places: a node that finds its anchor ready asks V8 for nothing at all.)
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    try fixture.ok(page.realm, "everyPlace({ make: (place) => place, before: (made) => { collectAt(1, true); btoa(String(made)); collectAt(0, false); }, call: () => document.createElement('div'), right: (made, got) => got.localName === 'div', least: 1 })");
}

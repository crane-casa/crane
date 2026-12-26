//! A collection in the middle of a node's making, whichever place it comes at, ends nothing of the node (GitHub #1417).
//!
//! The first node after a collection, and one that finds no anchor ready, is wrapped by calls of V8's that ask for memory (young_nodes.zig
//! `makeSlowly`, `takeSlowly`), and so is what a page does next to it. A collection there moves the object that is just being made, or finds it
//! before its slot leads to it; and where V8 begins to mark for one, beside the page's script, it is V8 from there on that ties a node to its
//! wrapper. No page meets that but by chance, and no other test. So each way to a node's wrapper is gone here with a full collection, with a
//! young one and with the start of V8's marking at every place where the adapter asks V8 for memory (every_allocation.zig, `everyPlace`): in a
//! page that has wrapped nothing since the last collection, in one that has anchors ready, in one that keeps its nodes and has none, and while
//! V8 marks already.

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

/// What comes right before each call.
const befores = [_]struct { says: []const u8, script: []const u8 }{
    .{ .says = "after a full collection", .script = "whole()" },
    .{ .says = "after nodes that were dropped", .script = "((() => { for (let i = 0; i < 40; i++) document.createElement('div'); })(), young(), document.createElement('div'))" },
    .{ .says = "in a page that keeps its nodes", .script = "keep.push(document.createElement('div'))" },
    .{ .says = "while V8 marks", .script = "whole(), marks()" },
    .{ .says = "while V8 marks, after nodes that were dropped", .script = "((() => { for (let i = 0; i < 40; i++) document.createElement('div'); })(), young(), document.createElement('div'), marks())" },
};

test "node650 every place: a node whose wrapper is made while a collection comes is what it should be, and stays so" {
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
        // It is the same object, with what the page puts on it, behind a young collection and a full one.
        \\globalThis.stays = (got) => { const node = Array.isArray(got) ? got[0] : got; node.mark = keep; const hold = [node]; young(); whole(); return hold[0].mark === keep; };
        \\'ok'
    );
    for (ways) |way| for (befores) |before| for ([_][]const u8{ "full: true", "full: false", "marks: true" }) |what| {
        var buffer: [2048]u8 = undefined;
        fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\everyPlace({{ {s}, make: () => ({s}), before: () => {{ {s}; }}, call: (made) => {s}, right: (made, got) => ({s}) && stays(got), least: 0 }})
        , .{ what, way.make, before.script, way.call, way.right })) catch |err| {
            std.debug.print("{s}, {s}, {s}\n", .{ way.call, before.says, what });
            return err;
        };
    };
}

test "node650 every place: the walk of places comes to the calls that make a node's wrapper" {
    // (The calls above ask for no least number of places: a node that finds its anchor ready asks V8 for nothing at all.)
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    try fixture.ok(page.realm, "everyPlace({ make: (place) => place, before: (made) => { collectAt(1, true); btoa(String(made)); collectAt(0, false); }, call: () => document.createElement('div'), right: (made, got) => got.localName === 'div', least: 1 })");
}

//! The storage of a document's dead nodes is its next copies' (GitHub #758; dom.node_copy Destination.takeDead,
//! dom.prepared_elements storageForCopies).
//!
//! A page that copies a template's row for each item, puts it somewhere and takes it out again drops as many nodes as it
//! makes. Each was the heap's again: its block freed, kept waiting among all the others, cleared, and handed out anew, and
//! read from main memory each time. An element that `createElement` makes was spared that before (GitHub #650,
//! tests/html/node650_reused_elements_test.zig). What this file pins, beside that one and
//! tests/runtime/node650_dead_storage_test.zig:
//! - it engages, for cloneNode, importNode and the nodes of a small tree that is dropped whole, a Text as an element, and for
//!   what a script makes by itself that is no element: the Texts of `textContent`, `append` and `createTextNode`, a Comment,
//!   a fragment;
//! - a copy made in it is the copy that is made without, whatever the dead node was;
//! - it is free memory, goes to a node of its own interface in its own document alone, and goes back when nobody takes it,
//!   though not because a collection found a few more; a page that goes on asks the heap for none;
//! - the inert document of templates' contents is one with the document that made it, while that lives;
//! - a document that copies nothing keeps none.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const prepared_elements = dom.prepared_elements;

/// Copies a round makes and drops.
const copies = 3000;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

/// The most of one interface's dead nodes that are never issued: the newest 128 KiB of them (runtime.DeadStorage.leastAge),
/// which are 1,024 Texts, 128 bytes each, and what is short of a run.
const newest = 1024 + 16;

/// How many nodes a script asked the heap for.
fn askedOf(scope: *runtime.BrowserScope, page: h.Page, source: []const u8) !usize {
    const before = scope.slab.stats().total_allocated;
    try page.run(source);
    return scope.slab.stats().total_allocated - before;
}

const page_start =
    \\globalThis.row = document.createElement('li');
    \\row.innerHTML = '<a href="#item" class="link">Item</a> and a text that is longer than a node has room for in its own words';
    \\globalThis.pattern = document.createElement('template'); pattern.innerHTML = '<li id="r"><a href="#x">Item</a> text</li>';
    \\globalThis.place = document.body.appendChild(document.createElement('ul'));
    \\globalThis.inert = document.implementation.createHTMLDocument('');
;

fn openPage() !h.Page {
    const page = try h.Page.open();
    errdefer page.close();
    try page.run(page_start);
    return page;
}

fn rests(scope: *runtime.BrowserScope, at_least: usize) !void {
    const resting = prepared_elements.resting(scope);
    if (resting >= at_least) return;
    std.debug.print("{d} rest, not {d}\n", .{ resting, at_least });
    return error.TooFewRest;
}

fn askedAtMost(most: usize, asked: usize) !void {
    if (asked <= most) return;
    std.debug.print("asked for {d}, not at most {d}\n", .{ asked, most });
    return error.AskedForTooMany;
}

const Round = struct {
    what: []const u8,
    /// A copy made and dropped.
    make: []const u8,
    /// How many nodes that is, and of how many interfaces.
    nodes: usize,
    interfaces: usize,
};

const rounds = [_]Round{
    .{ .what = "a Text", .make = "row.lastChild.cloneNode(false).nodeType;", .nodes = 1, .interfaces = 1 },
    .{ .what = "an element without its children", .make = "row.cloneNode(false).nodeType;", .nodes = 1, .interfaces = 1 },
    .{ .what = "a row, put nowhere", .make = "row.cloneNode(true).nodeType;", .nodes = 4, .interfaces = 3 },
    .{ .what = "a row, put in the page and taken out", .make = "const n = row.cloneNode(true); place.append(n); n.remove();", .nodes = 4, .interfaces = 3 },
    .{ .what = "a template's contents, put in the page and taken out", .make = "place.append(document.importNode(pattern.content, true)); place.lastChild.remove();", .nodes = 5, .interfaces = 4 },
    .{ .what = "a template's contents, copied where they are, put in the page and taken out", .make = "place.append(pattern.content.cloneNode(true)); place.lastChild.remove();", .nodes = 5, .interfaces = 4 },
    .{ .what = "a template's contents, copied where they are and dropped there", .make = "pattern.content.cloneNode(true).nodeType;", .nodes = 5, .interfaces = 4 },
    .{ .what = "a Text that script made", .make = "document.createTextNode('text').nodeType;", .nodes = 1, .interfaces = 1 },
    .{ .what = "the Text of an element's text", .make = "const n = document.createElement('p'); n.textContent = 'text';", .nodes = 2, .interfaces = 2 },
    .{ .what = "the Texts of strings among nodes", .make = "const n = document.createElement('p'); n.append('one', 'two'); n.prepend('three');", .nodes = 4, .interfaces = 2 },
    .{ .what = "a Comment", .make = "document.createComment('comment').nodeType;", .nodes = 1, .interfaces = 1 },
    .{ .what = "a fragment", .make = "document.createDocumentFragment().nodeType;", .nodes = 1, .interfaces = 1 },
};

fn script(allocator: std.mem.Allocator, count: usize, make: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})();", .{ count, make });
}

fn engages() !void {
    // Half as many again as may be asked of the heap (`newest`).
    const of_each = 1500;
    for (rounds) |round| {
        const page = try openPage();
        defer page.close();
        const scope = try scopeOf(page);
        const source = try script(testing.allocator, of_each, round.make);
        defer testing.allocator.free(source);
        errdefer std.debug.print("{s}\n", .{round.what});
        try testing.expect(try askedOf(scope, page, source) >= of_each * round.nodes);
        try page.run("TestUtils.gc();");
        for (0..2) |_| {
            try rests(scope, of_each * round.nodes * 9 / 10);
            // All but the newest of each interface were written into dead ones.
            try askedAtMost(round.interfaces * newest, try askedOf(scope, page, source));
            try page.run("TestUtils.gc();");
        }
    }
}

test "past the first collection a page that makes and drops copies asks the heap for few" {
    try h.onFreshThread(engages);
}

fn aWholeTree() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    // A wrapper for each node, or for none but the root: the tree goes with the last of them.
    const source = "(function () { for (let i = 0; i < 3000; i++) { const p = document.createElement('p'); for (let k = 0; k < 4; k++) p.appendChild(document.createElement('b')); } })();";
    _ = try askedOf(scope, page, source);
    try page.run("TestUtils.gc();");
    try rests(scope, 5 * copies * 9 / 10);
    try askedAtMost(2 * newest, try askedOf(scope, page, source));
}

test "the nodes of a list that is made and dropped are written into the ones of the lists before it" {
    try h.onFreshThread(aWholeTree);
}

fn isTheSameCopy() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    // What dies had been anything but a new copy: other attributes, other text, a style, a listener, a child more or less.
    const use =
        \\(function () {
        \\  for (let i = 0; i < 4000; i++) {
        \\    const n = row.cloneNode(true);
        \\    n.id = 'dead' + i; n.firstChild.className = 'dead'; n.firstChild.firstChild.data = 'dead'.repeat(i % 9);
        \\    if (i % 3 === 0) n.style.color = 'red';
        \\    if (i % 5 === 0) n.lastChild.remove();
        \\    if (i % 7 === 0) n.addEventListener('click', () => {});
        \\    if (i % 11 === 0) n.append('more', document.createElement('b'));
        \\  }
        \\})();
        \\TestUtils.gc();
    ;
    try page.run(use);
    try page.run(use);
    try rests(scope, 4 * 4000 * 3 / 4);
    const asked = scope.slab.stats().total_allocated;
    const said = try h.engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 =
        \\(function () {
        \\  const wrong = [], all = [];
        \\  const whole = row.outerHTML;
        \\  for (let i = 0; i < 2000; i++) {
        \\    const n = row.cloneNode(true), a = n.firstChild, t = a.firstChild, l = n.lastChild;
        \\    if (n.outerHTML !== whole || n.attributes.length || n.parentNode || n.isConnected || n.nextSibling || n.ownerDocument !== document) wrong.push(i + ' row');
        \\    if (n.childNodes.length !== 2 || a.parentNode !== n || a.nextSibling !== l || l.previousSibling !== a || a.previousSibling || l.nextSibling) wrong.push(i + ' links');
        \\    if (a.className !== 'link' || a.getAttribute('href') !== '#item' || a.style.cssText || t.data !== 'Item' || t.nextSibling || l.data !== row.lastChild.data) wrong.push(i + ' data');
        \\    if (!n.isEqualNode(row)) wrong.push(i + ' not equal');
        \\    all.push(n);
        \\  }
        \\  if (new Set(all).size !== 2000) wrong.push('not each its own');
        \\  place.append(...all);
        \\  if (place.querySelectorAll('li > a.link').length !== 2000 || document.links.length !== 2000) wrong.push('the tree');
        \\  all[3].firstChild.className = 'other'; all[4].lastChild.data = 'other';
        \\  if (row.firstChild.className !== 'link' || all[5].outerHTML !== whole || place.querySelectorAll('a.other').length !== 1) wrong.push('they share');
        \\  place.replaceChildren();
        \\  return wrong.length ? wrong.slice(0, 5).join() : 'ok';
        \\})()
    }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
    // It was dead ones that many were written into. A collection may come in the middle, and what then waits go.
    try askedAtMost(4 * 2000 * 3 / 4, scope.slab.stats().total_allocated - asked);
}

fn ignore(_: ?*anyopaque, _: *const h.engine.ErrorInfo) void {}

test "a copy made in a dead node's storage is the copy that is made without, whatever the dead node was" {
    try h.onFreshThread(isTheSameCopy);
}

/// A node that is born with its document is the one the steps make and give theirs to.
fn isTheSameNode() !void {
    const page = try openPage();
    defer page.close();
    // In a dead one's storage or in the heap's, in the page's document and in another; and one that was told of each.
    try page.run(
        \\(function () {
        \\  const wrong = [], one = document.createElement('p');
        \\  for (let round = 0; round < 3; round++) {
        \\    for (let i = 0; i < 1500; i++) {
        \\      for (const d of [document, inert]) {
        \\        const t = d.createTextNode('text' + i), c = d.createComment('comment' + i), f = d.createDocumentFragment();
        \\        for (const n of [t, c, f]) if (n.ownerDocument !== d || n.parentNode || n.firstChild || n.isConnected || n.nextSibling || n.previousSibling || n.getRootNode() !== n || n.baseURI !== d.baseURI) wrong.push('a new node ' + n.nodeName);
        \\        if (t.data !== 'text' + i || c.data !== 'comment' + i || t.nodeType !== 3 || c.nodeType !== 8 || f.nodeType !== 11 || !(t instanceof Text) || !(c instanceof Comment) || !(f instanceof DocumentFragment)) wrong.push('what it is');
        \\        f.append(t, c, 'more'); t.appendData(' longer than a node has room for in its own words'); c.data = '';
        \\        if (f.childNodes.length !== 3 || f.textContent !== 'text' + i + ' longer than a node has room for in its own wordsmore' || c.length !== 0) wrong.push('what it becomes');
        \\        // Adopted by the other document, and in the page.
        \\        one.replaceChildren(f);
        \\        if (t.ownerDocument !== document || one.lastChild.ownerDocument !== document || f.firstChild) wrong.push('adopted');
        \\        if (i % 100 === 0) { place.append(one); if (!t.isConnected || one.isConnected !== t.isConnected) wrong.push('connected'); one.remove(); }
        \\      }
        \\    }
        \\    TestUtils.gc();
        \\  }
        \\  if (wrong.length) throw new Error(wrong.slice(0, 5).join('; '));
        \\})();
    );
    // Its document goes with the last of them, as it did: they are counted.
    try page.run("globalThis.inert = null;");
    try page.collect();
    try dom.refcount.verifyTree(try page.node("document"));
}

test "a Text, a Comment and a fragment that script makes are those that are made without, in either document" {
    try h.onFreshThread(isTheSameNode);
}

/// A collection that finds a few dead nodes while a page makes the next of what it dropped, or right after the one that found
/// them all, leaves what waits where it is.
fn staysForAFew() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const source = "(function () { for (let i = 0; i < 3000; i++) row.cloneNode(true).nodeType; })();";
    try page.run(source);
    try page.run("TestUtils.gc();");
    try rests(scope, 4 * copies * 9 / 10);
    const resting = prepared_elements.resting(scope);
    for (0..3) |_| {
        try page.run("for (let i = 0; i < 5; i++) document.createElement('u'); TestUtils.gc();");
        try rests(scope, resting);
    }
    // Half of the next, a few dead, and the other half.
    const asked = scope.slab.stats().total_allocated;
    try page.run("globalThis.kept = Array.from({ length: 700 }, () => row.cloneNode(true));");
    try page.run("for (let i = 0; i < 5; i++) document.createElement('u'); TestUtils.gc();");
    try page.run("kept.push(...Array.from({ length: 700 }, () => row.cloneNode(true)));");
    try askedAtMost(100, scope.slab.stats().total_allocated - asked);
    try page.run("kept = null;");
}

test "a collection that finds a few dead nodes leaves the storage of the many before them" {
    try h.onFreshThread(staysForAFew);
}

/// The newest dead nodes of a kind are never issued, however often one is asked for. When a page took all the others they wait
/// for the next round, in which they are old: a page that goes on making and dropping asks the heap for none.
fn asksForNone() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const source = "(function () { for (let i = 0; i < 3000; i++) row.cloneNode(true).nodeType; })();";
    for (0..5) |round| {
        const asked = try askedOf(scope, page, source);
        if (round >= 2) try askedAtMost(100, asked);
        try page.run("TestUtils.gc();");
        // What waits is what the last round made, and the newest of the one before.
        const resting = prepared_elements.resting(scope);
        errdefer std.debug.print("{d} rest\n", .{resting});
        try testing.expect(resting <= 4 * copies + 3 * newest);
    }
}

test "a page that goes on making and dropping copies asks the heap for none" {
    try h.onFreshThread(asksForNone);
}

fn staysInItsDocument() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const here = "(function () { for (let i = 0; i < 3000; i++) row.cloneNode(true).nodeType; })();";
    const there = "(function () { for (let i = 0; i < 3000; i++) inert.importNode(row, true).nodeType; })();";
    try page.run(here);
    try page.run("TestUtils.gc();");
    try rests(scope, 4 * copies * 9 / 10);
    const resting = prepared_elements.resting(scope);
    // The other document's copies are the heap's, and leave this one's where it is.
    try testing.expect(try askedOf(scope, page, there) >= 4 * copies);
    try rests(scope, resting - 100);
    try askedAtMost(3 * newest, try askedOf(scope, page, here));
}

test "a dead node's storage goes to a copy in its own document alone" {
    try h.onFreshThread(staysInItsDocument);
}

/// HTML 4.12.3's inert document may outlive the one that it was made for: from there its copies' storage is its own.
fn itsMakerIsGone() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    // What script keeps is a copy, which no template is the host of.
    try page.run(
        \\globalThis.left = null; globalThis.maker = null;
        \\(function () {
        \\  const parsed = new DOMParser().parseFromString('<template><li><a href="#x">Item</a> text</li></template>', 'text/html');
        \\  maker = new WeakRef(parsed);
        \\  for (let i = 0; i < 3000; i++) left = parsed.querySelector('template').content.cloneNode(true);
        \\})();
    );
    for (0..3) |_| try page.collect();
    try page.run("if (maker.deref()) throw new Error('the document of the template stands');");
    const source = "(function () { for (let i = 0; i < 3000; i++) left.cloneNode(true).nodeType; })();";
    for (0..3) |round| {
        const asked = try askedOf(scope, page, source);
        if (round >= 1) try askedAtMost(4 * newest, asked);
        try page.run("TestUtils.gc();");
        try rests(scope, 5 * copies * 9 / 10);
    }
    try page.run("const li = left.firstChild; if (li.outerHTML !== '<li><a href=\"#x\">Item</a> text</li>' || li.ownerDocument === document || li.isConnected) throw new Error(li.outerHTML);");
}

test "the copies of a template's contents go on when the document of the template is gone" {
    try h.onFreshThread(itsMakerIsGone);
}

fn isFreeMemory() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    const source = "(function () { for (let i = 0; i < 3000; i++) row.cloneNode(true).nodeType; })();";
    try page.run(source);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const held = scope.dom_memory.held();
    const nodes = dom.instance_bridge.entryCount(scope);
    const live = scope.slab.stats().currently_allocated;
    for (0..2) |_| {
        try page.run(source);
        try testing.expect(dom.instance_bridge.entryCount(scope) >= nodes + 4 * copies - 100);
        try page.run("TestUtils.gc(); TestUtils.gc();");
    }
    try rests(scope, 4 * copies * 9 / 10);
    // The last one a loop made may be named by a register still.
    try testing.expect(scope.dom_memory.held() <= held + 8 * 600);
    try testing.expect(dom.instance_bridge.entryCount(scope) <= nodes + 8);
    try testing.expect(scope.slab.stats().currently_allocated <= live + 64);
    // Nobody takes it: it goes at the next safe point that frees as many of others, which keep no storage.
    try page.run("place.innerHTML = '<u></u>'.repeat(6000); for (const e of place.children) e.nodeType; place.textContent = ''; TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
}

test "what waits is free memory in every figure, and goes back to the heap when no copy takes it" {
    try h.onFreshThread(isFreeMemory);
}

fn keepsNone() !void {
    const page = try openPage();
    defer page.close();
    const scope = try scopeOf(page);
    // Made by the parser, looked at, and dropped: nobody asks for the storage of its next one.
    const source = "(function () { for (let i = 0; i < 600; i++) { place.innerHTML = '<li><b>a</b><i>b</i></li>'.repeat(5); for (const e of place.querySelectorAll('*')) e.nodeType; } place.textContent = ''; })();";
    for (0..3) |_| {
        try page.run(source);
        try page.run("TestUtils.gc(); TestUtils.gc();");
        try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
    }
}

test "a document whose dead nodes no copy and no createElement() made keeps none of their storage" {
    try h.onFreshThread(keepsNone);
}

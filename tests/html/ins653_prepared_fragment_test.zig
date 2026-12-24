//! ins653 (GitHub #963): `document.createDocumentFragment()` answers the same node each time, but for the word that names it: so a
//! document makes each as its last one was (dom.prepared_elements), and runs the construction steps for its first alone.
//!
//! - It engages: of a page's fragments the first alone is built by the steps, whatever was done to the ones before.
//! - Each is a new, empty fragment of its own document, in every figure an element of it is in, whatever became of the others.
//! - A template's contents and a shadow root are other nodes, and leave no trace in it. The contents are made so too, in the inert
//!   document that they are in.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const give_up = @import("give_up");

/// What script dropped is found dead, and what the queue has is freed.
fn settle(page: h.Page) !void {
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (h.engine.deferredTeardownOf(page.browser.getAgent().?).?.isEmpty()) return;
        try deadline.check("the queue of dead trees to empty");
    }
}

fn expectNone(page: h.Page, source: []const u8) !void {
    const said = try page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("none", said);
}

fn madeLikeTheLast() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("document.createDocumentFragment(); document.createDocumentFragment();");
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(
        \\globalThis.kept = [];
        \\for (let i = 0; i < 40; i++) {
        \\  const f = document.createDocumentFragment(); kept.push(f);
        \\  if (i % 4 === 1) f.append('text', document.createElement('b')); else if (i % 4 === 2) f.addEventListener('x', () => {}); else if (i % 4 === 3) f.textContent = String(i);
        \\}
    );
    try testing.expectEqual(@as(u64, 0), counts.built_by_steps);
    // The texts that were appended had a first of their own, and the comments have theirs now (ins653_shared_text_test.zig).
    try page.run("document.createTextNode('x'); document.createComment('x'); document.createComment('y');");
    try testing.expectEqual(@as(u64, 1), counts.built_by_steps);
    // Another document prepares its own.
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); for (let i = 0; i < 5; i++) other.createDocumentFragment();");
    try testing.expectEqual(@as(u64, 2), counts.built_by_steps);
}

test "the steps build a document's first fragment, and the others are made like it" {
    try h.onFreshThread(madeLikeTheLast);
}

fn contentsLikeTheLast() !void {
    const page = try h.Page.open();
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    // The inert document of the page's templates makes its first by the steps, whichever template asks, and none for one that is empty.
    try page.run("globalThis.kept = []; for (let i = 0; i < 40; i++) { const t = document.createElement('template'); if (i % 3) kept.push(t.content); else kept.push(t); }");
    try testing.expectEqual(@as(u64, 1), counts.built_by_steps);
    // Contents of contents are in the same document. A document of another page's kind has an inert one of its own.
    try page.run("kept[1].append(document.createElement('template')); kept[1].firstChild.content.append('x');");
    try testing.expectEqual(@as(u64, 1), counts.built_by_steps);
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); for (let i = 0; i < 5; i++) other.createElement('template').content;");
    try testing.expectEqual(@as(u64, 2), counts.built_by_steps);
    try expectNone(page,
        \\(() => {
        \\  const wrong = [], inert = kept[1].ownerDocument;
        \\  const say = (what, got, wanted) => { if (got !== wanted) wrong.push(what + ': ' + got); };
        \\  const made = []; for (let i = 0; i < 30; i++) { const t = document.createElement('template'), c = t.content; made.push(c);
        \\    say('kind', [c.nodeType, c.childNodes.length, c.parentNode, c.isConnected, c.textContent].join(), '11,0,,false,'); say('document', c.ownerDocument === inert && inert !== document && inert.defaultView === null, true); say('the same', t.content === c, true);
        \\    if (i % 2) t.innerHTML = '<p>' + i + '</p>'; say('filled', c.textContent, i % 2 ? String(i) : ''); let threw = ''; try { c.append(t); } catch (e) { threw = e.name; } say('its own template', threw, 'HierarchyRequestError');
        \\    const free = inert.createDocumentFragment(); free.append(t); say('another fragment of that document', free.firstChild === t, true); }
        \\  say('each its own', new Set(made).size, 30);
        \\  // What outlives its template is a fragment like any other.
        \\  TestUtils.gc(); say('after their templates', made.every((c, i) => c.textContent === (i % 2 ? String(i) : '') && c.ownerDocument === inert), true);
        \\  const again = document.createElement('template'); again.content.append(...made); say('put together', again.content.childNodes.length, 15);
        \\  return wrong.length ? wrong.slice(0, 5).join('; ') : 'none';
        \\})()
    );
    try dom.refcount.verifyTree(try page.node("globalThis.t = document.createElement('template'); t.content.append('x', document.createElement('b')); t"));
    // The page's documents and their figures are as they were once all of it has gone.
    try page.run("kept.length = 0; globalThis.t = null;");
    try settle(page);
    const scope = h.runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    const nodes = dom.instance_bridge.entryCount(scope);
    const held = scope.dom_memory.held();
    try page.run("for (let i = 0; i < 300; i++) { const t = document.createElement('template'); t.content; if (i % 5 === 0) t.content.append('x'); if (i % 7 === 0) globalThis.last = t.content; if (i % 11 === 0) t.innerHTML = '<template><p>x</p></template>'; } globalThis.last = null;");
    try settle(page);
    try testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
    try testing.expectEqual(held, scope.dom_memory.held());
}

test "the contents of a page's templates are made as the first of them were, each the contents of its own" {
    try h.onFreshThread(contentsLikeTheLast);
}

/// `make` runs 300 times and drops what it makes. `trees`: how many of the 300 had something in them when they went.
const dropped = [_]struct { what: []const u8, make: []const u8, trees: u64 = 0 }{
    .{ .what = "a template whose contents were asked for", .make = "document.createElement('template').content.nodeType;" },
    .{ .what = "one whose contents lost what was in them", .make = "const t = document.createElement('template'); t.content.append('x', document.createElement('b')); t.content.textContent = '';" },
    .{ .what = "one with an attribute, whose contents had a listener", .make = "const t = document.createElement('template'); t.id = 'x'; t.content.addEventListener('x', () => {});" },
    .{ .what = "one that the contents of another had", .make = "const t = kept.content.appendChild(document.createElement('template')); t.content.nodeType; t.remove();" },
    .{ .what = "a copy of one with nothing in it", .make = "kept.cloneNode(true).content.nodeType;" },
    .{ .what = "in a listener", .make = "document.body.onclick = () => { document.createElement('template').content.nodeType; document.createElement('p'); }; document.body.click();" },
    .{ .what = "one with something in it", .make = "document.createElement('template').content.append('x');", .trees = 300 },
    .{ .what = "one in whose contents is one with something in it", .make = "const t = document.createElement('template'); t.content.append(document.createElement('template')); t.content.firstChild.content.append('x');", .trees = 300 },
    .{ .what = "one with a child of its own", .make = "document.createElement('template').appendChild(document.createElement('p')).parentNode.content.nodeType;", .trees = 300 },
};

/// A template whose contents nothing is in is two nodes, which go one after the other where the last hold of the template went: no tree is
/// walked for them, and every book is as it was.
fn contentsGoWithTheirTemplate() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.kept = document.createElement('template'); kept.content.nodeType;");
    const scope = h.runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    for (dropped) |one| {
        const script = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 300; i++) {{ {s} }}", .{one.make});
        defer testing.allocator.free(script);
        errdefer std.debug.print("{s}\n", .{one.what});
        // The first round makes what its documents keep.
        try page.run(script);
        try settle(page);
        const nodes = dom.instance_bridge.entryCount(scope);
        const held = scope.dom_memory.held();
        var counts: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run(script);
        try settle(page);
        errdefer std.debug.print("{d} trees read of 300, {d} nodes more, {d} bytes more\n", .{ counts.dead_trees_read, dom.instance_bridge.entryCount(scope) - nodes, scope.dom_memory.held() - held });
        // (The last one may be in the hand of the engine's own frame until the next collection.)
        try testing.expect(if (one.trees == 0) counts.dead_trees_read == 0 else counts.dead_trees_read >= one.trees - 1);
        try testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
        try testing.expectEqual(held, scope.dom_memory.held());
        try dom.refcount.verifyTree(try page.node("document"));
        try dom.refcount.verifyTree(try page.node("kept"));
    }
}

test "a template whose contents nothing is in goes with them where its last hold went, and no tree is read for it" {
    try h.onFreshThread(contentsGoWithTheirTemplate);
}

const checks =
    \\globalThis.wrong = [];
    \\globalThis.ask = (what, f, d = document) => {
    \\  const saw = [f.nodeType, f.nodeName, f.childNodes.length, f.childElementCount, f.parentNode, f.isConnected, f.ownerDocument === d, f.textContent, f.getRootNode() === f, f.firstChild, 'host' in f,
    \\    f instanceof (d.defaultView ?? window).DocumentFragment, f.isEqualNode(d.createDocumentFragment()), Object.getOwnPropertyNames(f).length, new XMLSerializer().serializeToString(f)].join();
    \\  if (saw !== '11,#document-fragment,0,0,,false,true,,true,,false,true,true,0,') wrong.push(what + ': ' + saw);
    \\  return f;
    \\};
    \\globalThis.each = (what, d = document) => {
    \\  const made = []; for (let i = 0; i < 20; i++) made.push(ask(what + ' ' + i, d.createDocumentFragment(), d));
    \\  if (new Set(made).size !== 20) wrong.push(what + ': one was given twice');
    \\  return made;
    \\};
    \\globalThis.verdict = () => wrong.length ? wrong.slice(0, 5).join('; ') : 'none';
;

fn eachANewOne() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(checks);
    try page.run(
        \\each('at first');
        \\// What script does to one is none of the next one's.
        \\const f = document.createDocumentFragment(); f.expando = 1; f.append(document.createElement('p'), 'text', document.createComment('c')); each('after one with children');
        \\document.body.append(f); if (f.childNodes.length || document.body.lastChild.data !== 'c') wrong.push('it did not go where it was put'); each('after an insertion');
        \\const seen = []; const o = new MutationObserver(() => {}); const w = document.createDocumentFragment(); o.observe(w, { childList: true }); w.append('x'); seen.push(o.takeRecords().length); document.createDocumentFragment().append('y'); seen.push(o.takeRecords().length); if (seen.join() !== '1,0') wrong.push('observed: ' + seen); each('after an observed one');
        \\const r = document.createRange(), held = document.createDocumentFragment(); held.append('abc'); r.selectNodeContents(held); each('after one with a range'); if (r.startContainer !== held || r.endOffset !== 1) wrong.push('the range moved');
        \\// Copies, adoption, a template's contents, a shadow root.
        \\const copy = held.cloneNode(true); if (copy.textContent !== 'abc' || copy === held) wrong.push('its copy: ' + copy.textContent); ask('a copy of an empty one', document.createDocumentFragment().cloneNode(true));
        \\const inert = document.implementation.createHTMLDocument(''); each('of an inert document', inert); ask('adopted', inert.adoptNode(document.createDocumentFragment()), inert); each('after one was adopted'); each('of the document it was adopted into', inert);
        \\const t = document.createElement('template'); t.innerHTML = '<i>x</i>'; const own = document.createDocumentFragment(); own.append(t); each('after a template');
        \\let threw = 'nothing'; try { t.content.append(t); } catch (e) { threw = e.name; } if (threw !== 'HierarchyRequestError') wrong.push('a template came into its own contents: ' + threw);
        \\const free = document.createDocumentFragment(); try { free.append(t); } catch (e) { wrong.push('a new fragment is taken for the template\'s contents: ' + e.name); }
        \\const root = document.createElement('div').attachShadow({ mode: 'open' }); if (root.host === null || root.childNodes.length) wrong.push('a shadow root'); each('after a shadow root');
        \\// A frame's are of its realm.
        \\const frame = document.body.appendChild(document.createElement('iframe')); each('of a frame', frame.contentDocument); const last = frame.contentDocument.createDocumentFragment(); frame.remove(); if (last.ownerDocument.createDocumentFragment().nodeType !== 11 || last.childNodes.length) wrong.push('of a frame that is gone'); each('after the frame');
    );
    try expectNone(page, "verdict()");
    // They died and were made again where the dead were.
    try page.run("for (let round = 0; round < 6; round++) { for (let i = 0; i < 3000; i++) { const f = document.createDocumentFragment(); if (i % 7 === 0) f.append('x'); if (i % 11 === 0) f.expando = i; } TestUtils.gc(); each('round ' + round); }");
    try expectNone(page, "verdict()");
    try dom.refcount.verifyTree(try page.node("globalThis.one = document.createDocumentFragment(); one.append(document.createElement('p')); one"));
    // And every one leaves every figure again.
    const document = (try page.node("document")).instance();
    const memory = &h.runtime.BrowserScope.ofInstance(document).dom_memory;
    try page.run("globalThis.one = null;");
    try settle(page);
    const nodes = dom.instance_bridge.entryCount(h.runtime.BrowserScope.ofInstance(document));
    const held = memory.held();
    const roots = dom.refcount.documentCounts(document).?.foreign_roots;
    try page.run("for (let i = 0; i < 100; i++) document.createDocumentFragment();");
    try settle(page);
    try testing.expectEqual(nodes, dom.instance_bridge.entryCount(h.runtime.BrowserScope.ofInstance(document)));
    try testing.expectEqual(held, memory.held());
    try testing.expectEqual(roots, dom.refcount.documentCounts(document).?.foreign_roots);
}

test "each is a new and empty fragment of its document, whatever became of the ones before" {
    try h.onFreshThread(eachANewOne);
}

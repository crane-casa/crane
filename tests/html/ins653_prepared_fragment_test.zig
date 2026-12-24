//! ins653 (GitHub #963): `document.createDocumentFragment()` answers the same node each time, but for the word that names it: so a
//! document makes each as its last one was (dom.prepared_elements), and runs the construction steps for its first alone.
//!
//! - It engages: of a page's fragments the first alone is built by the steps, whatever was done to the ones before.
//! - Each is a new, empty fragment of its own document, in every figure an element of it is in, whatever became of the others.
//! - A template's contents and a shadow root are other nodes, and leave no trace in it.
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
    // A text and a comment are built by theirs.
    try page.run("document.createTextNode('x'); document.createComment('x');");
    try testing.expectEqual(@as(u64, 2), counts.built_by_steps);
    // Another document prepares its own.
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); for (let i = 0; i < 5; i++) other.createDocumentFragment();");
    try testing.expectEqual(@as(u64, 3), counts.built_by_steps);
}

test "the steps build a document's first fragment, and the others are made like it" {
    try h.onFreshThread(madeLikeTheLast);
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

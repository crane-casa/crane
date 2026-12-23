//! Lane ins653 (GitHub #653, #856): `append`, `prepend`, `before`, `after`, `replaceWith` and `replaceChildren` with several
//! nodes and strings, and with one string; and `insertAdjacentText`. The standard makes a Text of each string, puts them all
//! into a DocumentFragment ("converting nodes into a node") and then inserts that, so each node is inserted twice and removed
//! once, and a page that puts a card together from its parts pays for all of it. Where nobody is told of the change, the nodes
//! come to the parent in one direct call (dom.mutation severalDirectly).
//!
//! The first test counts that such a call is direct, for each member and each kind of argument. The second gives every case
//! that is not, with what the page sees of it. The third compares: one to four arguments of every kind at every place of a
//! small list, with a range at each two offsets of it and with one elsewhere, in two documents, one of which never takes the
//! direct path. The last clears a parent of children that nobody holds: they go to the agent's teardown queue as they do from
//! the generic member, and the queue keeps no more of them than it does from that one.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const give_up = @import("give_up");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Statements with one or more changes, and how many of them are direct.
const Case = struct { []const u8, i64 };

const page_start =
    \\globalThis.model = doc.createElement('li'); model.innerHTML = '<a href=#x>Item</a> text';
    \\globalThis.listed = doc.getElementsByClassName('listed');
    \\globalThis.parts = () => [doc.createElement('i'), doc.createTextNode('t'), doc.createComment('c')];
    \\globalThis.is = (parent, ...nodes) => parent.childNodes.length === nodes.length && nodes.every((n, at) => parent.childNodes[at] === n && n.parentNode === parent && n.isConnected === parent.isConnected && n.previousSibling === (nodes[at - 1] ?? null) && n.nextSibling === (nodes[at + 1] ?? null));
    \\globalThis.mine = [...el.childNodes]; globalThis.start = el.textContent;
    \\mine.length === 3 ? 'ok' : 'not three'
;

const direct = [_]Case{
    .{ "const [a, b, c] = parts(); if (el.append(a, b, c) === undefined && is(el, ...mine, a, b, c)) k++; a.remove(); b.remove(); c.remove();", 4 },
    .{ "const [a, b, c] = parts(); if (el.prepend(a, b, c) === undefined && is(el, a, b, c, ...mine)) k++; a.remove(); b.remove(); c.remove();", 4 },
    .{ "const [a, b] = parts(); if (mine[1].before(a, b) === undefined && is(el, mine[0], a, b, mine[1], mine[2])) k++; a.remove(); b.remove();", 3 },
    .{ "const [a, b] = parts(); mine[0].before(b, a); if (is(el, b, a, ...mine)) k++; a.remove(); b.remove();", 3 },
    .{ "const [a, b] = parts(); if (mine[1].after(a, b) === undefined && is(el, mine[0], mine[1], a, b, mine[2])) k++; a.remove(); b.remove();", 3 },
    .{ "const [a, b] = parts(); mine[2].after(a, b); if (is(el, ...mine, a, b)) k++; a.remove(); b.remove();", 3 },
    // A parent with no child, connected, in no document, a DocumentFragment.
    .{ "const p = doc.createElement('p'), [a, b, c] = parts(); p.replaceChildren(a, b, c); if (is(p, a, b, c) && !a.isConnected) k++; el.append(p); if (!c.isConnected) k--; p.remove();", 3 },
    .{ "const p = doc.createElement('p'), [a, b, c] = parts(); el.append(p); p.append(c, b, a); if (is(p, c, b, a) && a.isConnected) k++; p.remove(); if (a.isConnected) k--;", 3 },
    .{ "const f = doc.createDocumentFragment(), [a, b] = parts(); f.append(a, b); if (is(f, a, b)) k++; el.append(f); if (!is(el, ...mine, a, b)) k--; a.remove(); b.remove();", 4 },
    // Trees, with their IDs and classes.
    .{ "const m = model.cloneNode(true), n = model.cloneNode(true); m.id = 'one'; n.firstChild.className = 'listed'; el.prepend(m, n); if (is(el, m, n, ...mine) && el.textContent === 'Item textItem text' + start && doc.getElementById('one') === m && listed[0] === n.firstChild && n.firstChild.firstChild.isConnected) k++; m.remove(); n.remove(); if (doc.getElementById('one') || listed.length) k--;", 5 },
    // Eight, and as many under them as are read.
    .{ "const nodes = Array.from({ length: 8 }, () => doc.createElement('b')); el.append(...nodes); if (is(el, ...mine, ...nodes)) k++; for (const n of nodes) n.remove();", 9 },
    .{ "const m = doc.createElement('p'), n = doc.createElement('p'); m.innerHTML = n.innerHTML = '<b></b>'.repeat(31); el.append(m, n); if (n.lastChild.isConnected && m.lastChild.isConnected) k++; m.remove(); n.remove();", 3 },
    // A node with no parent has nothing to be put beside.
    .{ "const a = doc.createElement('i'), [b, c] = parts(); a.before(b, c); a.after(b, c); a.replaceWith(b, 'text'); if (!b.parentNode && !a.nextSibling) k++;", 3 },
    // A string is a new Text, alone and among nodes; the same one twice is two. A number and a boolean are their text.
    .{ "el.append('t' + i); const t = el.lastChild; if (t.nodeType === 3 && t.data === 't' + i && is(el, ...mine, t) && t.ownerDocument === doc) k++; t.remove();", 2 },
    .{ "el.prepend('first ', i, true); const n = [...el.childNodes].slice(0, 3); if (n.map((t) => t.data).join() === 'first ,' + i + ',true' && is(el, ...n, ...mine)) k++; for (const t of n) t.remove();", 4 },
    .{ "const [a] = parts(); el.append('x', a, 'y' + i, 'x'); const n = [...el.childNodes].slice(3); if (n.length === 4 && n[1] === a && n[0].data === 'x' && n[2].data === 'y' + i && n[3].data === 'x' && is(el, ...mine, ...n)) k++; for (const t of n) t.remove();", 5 },
    .{ "mine[1].before('b', ''); mine[1].after('\\u00e9 ' + i); const [b, empty, e] = [1, 2, 4].map((at) => el.childNodes[at]); if (b.data === 'b' && empty.data === '' && e.data === '\\u00e9 ' + i && is(el, mine[0], b, empty, mine[1], e, mine[2])) k++; b.remove(); empty.remove(); e.remove();", 5 },
    .{ "mine[0].replaceWith('in its place ' + i); const t = el.firstChild; if (t.data === 'in its place ' + i && is(el, t, mine[1], mine[2]) && !mine[0].parentNode) k++; t.replaceWith(mine[0]);", 2 },
    .{ "const p = doc.createElement('p'); p.replaceChildren('one ' + i); const t = p.firstChild; p.replaceChildren('two'); if (p.childNodes.length === 1 && p.textContent === 'two' && t.data === 'one ' + i && !t.parentNode) k++; p.replaceChildren(); if (p.firstChild) k--;", 3 },
    .{ "for (const [where, at] of [['beforeend', 3], ['afterbegin', 0]]) { el.insertAdjacentText(where, 't' + i); const t = el.childNodes[at]; if (t.data === 't' + i && t.nextSibling === (at ? null : mine[0])) k += 0.5; t.remove(); }", 4 },
    .{ "mine[0].insertAdjacentText('beforebegin', 'b'); mine[0].insertAdjacentText('afterend', i); const [b, e] = [mine[0].previousSibling, mine[0].nextSibling]; if (b.data === 'b' && e.data === '' + i && is(el, b, mine[0], e, mine[1], mine[2])) k++; b.remove(); e.remove();", 4 },
    .{ "const n = doc.createElement('i'); if (n.insertAdjacentText('beforebegin', 't') === undefined && n.insertAdjacentText('afterend', 't') === undefined && !n.parentNode) k++;", 2 },
    // A node that has a place goes from there first: from the same parent, from another, from the one that is replaced.
    .{ "const [a] = parts(); el.append(mine[0], a, 'x'); const x = el.lastChild; if (is(el, mine[1], mine[2], mine[0], a, x)) k++; a.remove(); x.remove(); el.prepend(mine[0]);", 4 },
    .{ "el.replaceChildren(mine[2], mine[0], mine[1]); if (is(el, mine[2], mine[0], mine[1])) k++; el.replaceChildren(...mine); if (!is(el, ...mine)) k--;", 2 },
    .{ "mine[0].before(mine[2], mine[0], mine[1]); if (is(el, mine[2], mine[0], mine[1])) k++; mine[1].after(mine[2]); if (!is(el, ...mine)) k--;", 2 },
    .{ "const [a, b] = parts(); inner.append(a); el.append(b, a); if (is(el, ...mine, b, a) && !inner.firstChild) k++; a.remove(); b.remove();", 4 },
    .{ "const p = doc.createElement('p'), [a, b, c] = parts(); p.append(a, b, c); el.append(p); p.replaceWith(...p.childNodes); if (is(el, ...mine, a, b, c) && !p.firstChild && !p.parentNode) k++; a.remove(); b.remove(); c.remove();", 6 },
    .{ "const [a, b] = parts(), n = doc.createElement('p'); el.append(n); n.replaceWith(a, n, b); if (is(el, ...mine, a, n, b)) k++; a.remove(); b.remove(); n.remove();", 5 },
    .{ "const [a, b] = parts(), n = doc.createElement('p'); el.append(n); n.replaceWith(a, b); if (is(el, ...mine, a, b) && !n.parentNode) k++; a.remove(); b.remove();", 4 },
    .{ "const [a] = parts(), n = doc.createElement('p'); el.append(n); inner.append(a); n.replaceWith(a); if (is(el, ...mine, a) && !inner.firstChild) k++; a.remove();", 4 },
    .{ "const p = doc.createElement('p'), [a, b, c] = parts(); p.append(a, b); p.replaceChildren(b, c); if (is(p, b, c) && !a.parentNode) k++; p.replaceChildren(a); if (!is(p, a) || b.parentNode) k--;", 3 },
    // Children that nothing holds, a few, with others in their place or none. One stays with what script holds under it.
    .{ "const p = doc.createElement('p'), [a, b] = parts(); p.innerHTML = '<b></b><b></b>'; p.replaceChildren(a, b); if (is(p, a, b)) k++;", 1 },
    .{ "const p = doc.createElement('p'), [a] = parts(); p.innerHTML = '<b>one</b>'; el.append(p); p.replaceChildren(a); if (is(p, a)) k++; p.remove();", 3 },
    .{ "const p = doc.createElement('p'); p.innerHTML = '<b></b>text<i><u>u</u></i>'; el.append(p); if (i % 2) p.replaceChildren(); else p.textContent = ''; if (!p.firstChild && p.textContent === '' && is(el, ...mine, p)) k++; p.remove();", 3 },
    .{ "const p = doc.createElement('p'); p.innerHTML = '<i id=within><u>u</u></i><b class=listed></b>'; el.append(p); const u = p.querySelector('u'), there = doc.getElementById('within') === u.parentNode && listed.length === 1; p.textContent = ''; if (there && !doc.getElementById('within') && !listed.length && u.parentNode.id === 'within' && !u.parentNode.parentNode && !u.isConnected && u.textContent === 'u') k++; p.remove();", 3 },
    .{ "const p = doc.createElement('p'); p.innerHTML = '<b></b>'.repeat(8); p.textContent = ''; if (!p.firstChild) k++;", 1 },
};

/// In a page with an observer, a range and a shadow tree somewhere else, and a range in the parent.
const direct_beside = [_]Case{
    .{ "const [a, b, c] = parts(); el.append(a, b, c); if (is(el, ...mine, a, b, c)) k++; a.remove(); b.remove(); c.remove();", 4 },
    .{ "const [a, b] = parts(); range.setStart(el, 1); range.setEnd(el, 3); el.prepend(a, b); const grown = range.startOffset === 3 && range.endOffset === 5; mine[1].before(b); a.remove(); b.remove(); if (grown && range.startOffset === 1 && range.endOffset === 3) k++; range.selectNodeContents(away);", 4 },
    .{ "const [a, b] = parts(); shadowed.append(a, b); if (is(shadowed, a, b) && a.getRootNode() === shadow) k++; a.remove(); b.remove();", 3 },
    .{ "const p = doc.createElement('p'); p.innerHTML = '<b></b>text'; shadowed.append(p); p.replaceChildren(); if (!p.firstChild && p.getRootNode() === shadow) k++; p.remove();", 3 },
    // A shadow host, made and filled by the direct path too (ins653_direct_attach_test.zig, ins653_direct_hosts_test.zig).
    .{ "const n = doc.createElement('p'), [a] = parts(); const inside = n.attachShadow({ mode: 'open' }).appendChild(doc.createElement('u')); el.append(a, n); if (inside.isConnected && is(el, ...mine, a, n)) k++; n.remove(); a.remove();", 5 },
    .{ "range.setStart(el, 1); range.setEnd(el, 3); el.prepend('t' + i); const grown = range.startOffset === 2 && range.endOffset === 4; el.firstChild.remove(); if (grown && range.startOffset === 1 && range.endOffset === 3) k++; range.selectNodeContents(away);", 2 },
};

const elsewhere =
    \\const beside = doc.body.appendChild(doc.createElement('section')); beside.innerHTML = '<p>range</p><p>observed</p><p>host</p>';
    \\globalThis.heard = 0; globalThis.away = beside.firstChild; globalThis.range = doc.createRange(); range.selectNodeContents(away);
    \\new MutationObserver((records) => heard += records.length).observe(beside.children[1], { childList: true, subtree: true });
    \\globalThis.shadow = beside.children[2].attachShadow({ mode: 'open' }); shadow.innerHTML = '<div></div><slot></slot>'; globalThis.shadowed = shadow.firstChild;
    \\for (let i = 0; i < 3; i++) doc.createElement('p').attachShadow({ mode: 'open' });
    \\'ok'
;

/// What the generic members make or refuse. The count is of the changes around it.
const generic = [_]Case{
    .{ "const nodes = Array.from({ length: 9 }, () => doc.createElement('b')); el.append(...nodes); if (is(el, ...mine, ...nodes)) k++; for (const n of nodes) n.remove();", 9 },
    // The same node twice comes once, last.
    .{ "const [a, b] = parts(); el.append(a, b, a); if (is(el, ...mine, b, a)) k++; a.remove(); b.remove();", 2 },
    .{ "const f = doc.createDocumentFragment(), [a, b, c] = parts(); f.append(a, b); el.append(c, f); if (is(el, ...mine, c, a, b) && !f.firstChild) k++; a.remove(); b.remove(); c.remove();", 4 },
    // An argument whose string is another's to say, after one that is a text already; and a node behind a proxy.
    .{ "const [a] = parts(); el.append(a, null); if (el.lastChild.data === 'null') k++; el.lastChild.remove(); a.remove();", 2 },
    .{ "const [a] = parts(); el.append('text', {}, a); const n = [...el.childNodes].slice(3); if (n.length === 3 && n[0].data === 'text' && n[1].data === '[object Object]' && n[2] === a) k++; for (const t of n) t.remove();", 3 },
    .{ "const [a, b] = parts(); el.append(a, new Proxy(b, {})); if (!b.parentNode && el.lastChild.data === '[object Text]') k++; el.lastChild.remove(); a.remove();", 2 },
    .{ "const [a] = parts(); try { el.append('text', Symbol(), a); } catch (e) { if (e instanceof TypeError && is(el, ...mine) && !a.parentNode) k++; }", 0 },
    // A string of more characters than are kept.
    .{ "el.append('long'.repeat(1100) + i); if (el.lastChild.data.length === 4400 + ('' + i).length) k++; el.lastChild.remove();", 1 },
    // No argument: nothing happens, or the node goes.
    .{ "el.append(); el.prepend(); mine[0].before(); mine[0].after(); if (is(el, ...mine)) k++;", 0 },
    .{ "mine[2].replaceWith(); if (is(el, mine[0], mine[1])) k++; el.append(mine[2]);", 1 },
    // More nodes under them than are read.
    .{ "const m = doc.createElement('p'), n = doc.createElement('p'); m.innerHTML = n.innerHTML = '<b></b>'.repeat(32); el.append(m, n); if (n.lastChild.isConnected && m.lastChild.isConnected) k++; m.remove(); n.remove();", 2 },
    // The parent, or what it is under, among them: some went into the fragment before the standard throws.
    .{ "const p = doc.createElement('p'), q = p.appendChild(doc.createElement('q')), [a] = parts(); try { q.append(a, p); } catch (e) { if (e.name === 'HierarchyRequestError' && a.parentNode.nodeType === 11 && a.parentNode === p.parentNode) k++; }", 1 },
    .{ "const p = doc.createElement('p'), q = p.appendChild(doc.createElement('q')), [a] = parts(); el.append(p); try { q.append(a, p); } catch (e) { if (e.name === 'HierarchyRequestError' && a.parentNode === p.parentNode && is(el, ...mine)) k++; }", 2 },
    // One that is under another.
    .{ "const p = doc.createElement('p'), q = p.appendChild(doc.createElement('q')); el.append(p); el.append(p, q); if (is(el, ...mine, p, q) && !p.firstChild) k++; p.remove(); q.remove();", 4 },
    // A template.
    .{ "const n = doc.createElement('template'), [a] = parts(); el.append(a, n); if (is(el, ...mine, a, n)) k++; n.remove(); a.remove();", 2 },
    // More children than go in one call; a parent that somebody hears of; and a child whose kind has steps.
    .{ "const p = doc.createElement('p'); p.innerHTML = '<b></b>'.repeat(9); p.textContent = ''; if (!p.firstChild) k++;", 0 },
    .{ "const p = doc.createElement('p'); p.innerHTML = '<b></b><img name=pic>'; el.append(p); const there = doc.pic === p.lastChild; p.textContent = ''; if (there && doc.pic === undefined) k++; p.remove();", 1 },
    // A range in one of them goes to the fragment, which it was in.
    .{ "const [a, b] = parts(), range = doc.createRange(); a.append('text'); range.selectNodeContents(a); el.append(a, b); if (range.startContainer.nodeType === 11 && range.collapsed && a.isConnected) k++; range.selectNodeContents(doc.body); a.remove(); b.remove();", 3 },
    // A place of another name, in another case, and beside the document's element.
    .{ "el.insertAdjacentText('BeforeEnd', 't'); try { el.insertAdjacentText('middle', 't'); } catch (e) { if (e.name === 'SyntaxError' && el.lastChild.data === 't') k++; } el.lastChild.remove();", 1 },
    .{ "try { doc.documentElement.insertAdjacentText('afterend', 't'); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }", 0 },
};

/// A custom element among them is told by the exit of the call (ins653_direct_customs_test.zig); one with a registry of its own,
/// which remembers the document, is the generic member's.
const customs = [_]Case{
    .{ "const n = doc.createElement('x-several'), [a] = parts(); told.length = 0; el.append(a, n); if (told.join() === 'in') k++; n.remove(); a.remove(); if (told.join() !== 'in,out') k--;", 3 },
    .{ "const p = doc.createElement('p'), n = doc.createElement('x-several'); p.append(doc.createElement('b'), n); el.append(p); told.length = 0; p.textContent = ''; if (told.join() === 'out' && !p.firstChild && !n.parentNode) k++; p.remove();", 4 },
    .{ "const n = doc.createElement('x-several', { customElementRegistry: own }), [a] = parts(); told.length = 0; el.append(a, n); if (told.join() === 'in') k++; n.remove(); a.remove(); if (told.join() !== 'in,out') k--;", 1 },
    .{ "const p = doc.createElement('p'), n = doc.createElement('x-several', { customElementRegistry: own }); p.append(doc.createElement('b')); p.append(n); el.append(p); told.length = 0; p.textContent = ''; if (told.join() === 'out' && !p.firstChild && !n.parentNode) k++; p.remove();", 3 },
};

fn expectDirect(fixture: *Fixture, comptime cases: []const Case) !void {
    var failed = false;
    inline for (cases) |case| expectDirectCase(fixture, comptime loopOf(case[0]), case[1] * 100) catch {
        std.debug.print("  of: {s}\n", .{case[0]});
        failed = true;
    };
    try testing.expect(!failed);
}

fn expectDirectCase(fixture: *Fixture, source: []const u8, changes: i64) !void {
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk(source);
    const made = try fixture.counter("direct_writes") - before;
    // The shape of attachShadow()'s options is learned at their second sight, and again where a collection forgot it.
    const learning: i64 = if (std.mem.indexOf(u8, source, "attachShadow(") != null) 2 else 0;
    if (made <= changes and made >= changes - learning) return;
    std.debug.print("{d} direct changes, not {d}\n", .{ made, changes });
    return error.NotDirect;
}

test "several nodes that nobody is told of come to their parent in one direct call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectDirect(&fixture, &direct);
    try fixture.expectOk(elsewhere);
    try expectDirect(&fixture, &direct_beside);
    try expectDirect(&fixture, &direct);
    try fixture.expectOk("heard === 0 && is(el, ...mine) ? 'ok' : 'told'");
}

test "a list of nodes that somebody is told of, that is long, or that is no list of new nodes is the generic member's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk("globalThis.told = []; globalThis.own = new CustomElementRegistry(); for (const at of [customElements, own]) at.define('x-several', class extends HTMLElement { connectedCallback() { told.push('in'); } disconnectedCallback() { told.push('out'); } }); 'ok'");
    try expectDirect(&fixture, &generic);
    try expectDirect(&fixture, &customs);
    try fixture.expectOk("is(el, ...mine) ? 'ok' : 'left over'");
    // An observer hears of the parent's new children once, all together; of the fragment nobody does.
    try fixture.expectOk("globalThis.watch = new MutationObserver(() => {}); watch.observe(el, { childList: true, subtree: true }); 'ok'");
    try expectDirect(&fixture, &.{
        .{ "const [a, b, c] = parts(); el.prepend(a, b, c); const records = watch.takeRecords(); if (records.length === 1 && records[0].target === el && records[0].addedNodes.length === 3 && [a, b, c].every((n, at) => records[0].addedNodes[at] === n) && records[0].nextSibling === mine[0] && !records[0].previousSibling) k++; a.remove(); b.remove(); c.remove(); watch.takeRecords();", 0 },
        .{ "el.append('t'); const records = watch.takeRecords(); if (records.length === 1 && records[0].addedNodes[0] === el.lastChild && records[0].previousSibling === mine[2]) k++; el.lastChild.remove(); watch.takeRecords();", 0 },
    });
}

test "one to four arguments at every place of a small list, with a range at every offset, end where the generic members leave them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.several = (d) => {
        \\  const out = [], box = d.body.appendChild(d.createElement('div')), aside = d.body.appendChild(d.createElement('div')), range = d.createRange();
        \\  // An element, a text, a comment, a tree; a string, a number; the first child that is there, the last; one of another parent.
        \\  const make = [() => Object.assign(d.createElement('i'), { id: 'i' }), () => d.createTextNode('t'), () => d.createComment('c'), () => { const p = d.createElement('p'); p.innerHTML = '<b class=b>b</b>x'; return p; },
        \\    () => 's', () => 7, () => box.firstChild ?? 'none', () => box.lastChild ?? 'none', () => aside.firstChild];
        \\  const lists = [[0, 1], [1, 0], [2, 3], [3, 3], [1, 1, 0], [0, 3, 2], [3, 1, 2, 0], [4], [5, 4], [4, 0, 4], [6, 0], [1, 7], [7, 6], [8, 4, 6], [8], [3, 8, 7, 5]];
        \\  const members = {
        \\    append: (at, nodes) => box.append(...nodes), prepend: (at, nodes) => box.prepend(...nodes), before: (at, nodes) => at?.before(...nodes),
        \\    after: (at, nodes) => at?.after(...nodes), replaceChildren: (at, nodes) => box.replaceChildren(...nodes), replaceWith: (at, nodes) => at?.replaceWith(...nodes),
        \\  };
        \\  for (const connected of [true, false]) for (let length = 0; length <= 2; length++) for (const [name, member] of Object.entries(members)) for (let at = 0; at < Math.max(length, 1); at++) for (const list of lists) for (let start = -1; start <= length; start++) for (let end = start; end <= (start < 0 ? -1 : length); end++) {
        \\    if (connected) d.body.append(box); else box.remove();
        \\    const old = Array.from({ length }, () => d.createElement('hr'));
        \\    box.replaceChildren(...old); aside.replaceChildren(d.createElement('u'), 'v');
        \\    if (start < 0) range.selectNodeContents(d.head); else { range.setStart(box, start); range.setEnd(box, end); }
        \\    const nodes = list.map((kind) => make[kind]());
        \\    member(box.childNodes[at], nodes);
        \\    out.push([connected, length, name, at, list.join(''), start, end].join(' ') + ': ' + box.innerHTML + ' ' + aside.innerHTML + ' ' + [...box.childNodes].map((n) => old.indexOf(n)).join('') + ' '
        \\      + [range.startOffset, range.endOffset, range.startContainer === box, [...nodes, ...old].every((n) => typeof n !== 'object' || n.isConnected === (n.parentNode === aside || (n.parentNode === box && connected))), d.querySelectorAll('.b').length, d.getElementById('i')?.parentNode === box].join(' '));
        \\  }
        \\  return out;
        \\};
        \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
        \\'ok'
    );
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("globalThis.direct = several(two[0]); 'ok'");
    if (counts) {
        const made = try fixture.counter("direct_writes") - before;
        if (made < 5000) std.debug.print("{d} direct changes\n", .{made});
        try testing.expect(made >= 5000);
    }
    {
        const stepped = dom.node_steps.overrideDirectForTest(false);
        defer stepped.restore();
        try fixture.expectOk("globalThis.stepped = several(two[1]); 'ok'");
    }
    try fixture.expectOk("direct.length === 3840 && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.length + ': ' + direct.map((d, at) => [d, stepped[at]]).filter(([d, s]) => d !== s).slice(0, 4).join(' / ')");
}

test "what a parent has to say of its styles is asked once for all the nodes of a call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk("const sheet = doc.head.appendChild(doc.createElement('style')); sheet.textContent = 'b:first-child { color: rgb(1, 2, 3) }'; doc.defaultView.getComputedStyle(el).color ? 'ok' : 'no style'");
    // Who above a parent reads the text under it is a walk to the root, and part of what is asked.
    for ([_]struct { change: []const u8, asked: u64 }{
        .{ .change = "el.append('a', ...parts(), 5); 'ok'", .asked = 1 },
        // Its three go with the five others, and come again.
        .{ .change = "el.replaceChildren(...mine); is(el, ...mine) ? 'ok' : 'left over'", .asked = 2 },
        .{ .change = "globalThis.box = doc.createElement('p'); box.innerHTML = '<b></b>text<i></i>'; el.append(box); 'ok'", .asked = 1 },
        .{ .change = "box.textContent = ''; box.firstChild ? 'left' : 'ok'", .asked = 1 },
        .{ .change = "const f = doc.createDocumentFragment(); f.append(...parts()); el.append(f); 'ok'", .asked = 1 },
        // One node is one question, as ever.
        .{ .change = "el.append('one'); 'ok'", .asked = 1 },
    }) |case| {
        var made: dom.work_counts.Counts = .{};
        const counting = dom.work_counts.overrideForTest(&made);
        defer counting.restore();
        errdefer std.debug.print("of: {s}\n", .{case.change});
        try fixture.expectOk(case.change);
        try testing.expectEqual(case.asked, made.text_readers);
    }
}

test "after any run of changes of several children the styles are what the generic members leave" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.styled = (d) => {
        \\  const out = [], w = d.defaultView;
        \\  d.head.appendChild(d.createElement('style')).textContent = '.s:empty { color: rgb(1, 0, 0) } .s > :first-child { margin-left: 1px } .s > :last-child { margin-right: 2px } .s > :nth-child(2n) { padding-left: 3px } .s > :nth-last-child(3n) { padding-right: 7px } .s > b + i { color: rgb(2, 0, 0) } .s > i ~ b { color: rgb(3, 0, 0) } .s:has(u) { top: 4px } .s:dir(rtl) { left: 5px } .s :only-child { right: 6px }';
        \\  const box = d.body.appendChild(d.createElement('div')), below = d.body.appendChild(d.createElement('div')); box.className = below.className = 's'; box.dir = 'auto';
        \\  let seed = 653; const pick = (n) => (seed = (seed * 48271) % 2147483647) % n;
        \\  const make = [() => d.createElement('b'), () => d.createElement('i'), () => 'text', () => '\u05d0', () => { const p = d.createElement('p'); p.append(d.createElement('u')); return p; }, () => d.createComment('c')];
        \\  const read = () => [box, below, ...box.querySelectorAll('*')].map((e) => { const c = w.getComputedStyle(e); return [e.localName, c.color, c.marginLeft, c.marginRight, c.paddingLeft, c.paddingRight, c.top, c.left, c.right, c.direction].join(); }).join(';');
        \\  read();
        \\  for (let turn = 0; turn < 240; turn++) {
        \\    const nodes = Array.from({ length: pick(5) }, () => make[pick(make.length)]()), at = box.childNodes[pick(box.childNodes.length || 1)], what = pick(7);
        \\    if (what === 0) box.append(...nodes);
        \\    else if (what === 1) box.prepend(...nodes);
        \\    else if (what === 2) at?.replaceWith(...nodes);
        \\    else if (what === 3) at?.after(...nodes, box.firstChild);
        \\    else if (what === 4) box.replaceChildren(...nodes);
        \\    else if (what === 5) { const f = d.createDocumentFragment(); f.append(...nodes); box.insertBefore(f, at ?? null); }
        \\    else box.textContent = '';
        \\    // A change after a change that no style was read between is one more way.
        \\    if (pick(4)) out.push(turn + ' ' + what + ' ' + box.innerHTML + ' ' + read());
        \\  }
        \\  return out;
        \\};
        \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
        \\'ok'
    );
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("globalThis.direct = styled(two[0]); 'ok'");
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 200);
    {
        const stepped = dom.node_steps.overrideDirectForTest(false);
        defer stepped.restore();
        try fixture.expectOk("globalThis.stepped = styled(two[1]); 'ok'");
    }
    try fixture.expectOk("direct.length > 150 && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.length + ': ' + direct.map((d, at) => [d, stepped[at]]).filter(([d, s]) => d !== s).slice(0, 2).join(' / ')");
}

test "children that nobody holds are queued for their teardown as they go, and one long script is not left with all of them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const scope = fixture.browser.scope;
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    try fixture.expectOk("globalThis.box = el.appendChild(doc.createElement('p')); 'ok'");
    try settle(&fixture);
    const live = dom.instance_bridge.entryCount(scope);
    const queued = queue.books.queued;
    // The parser's children, four nodes in three trees.
    try fixture.expectOk("box.innerHTML = '<b></b>text<i><u></u></i>'; box.textContent = ''; box.firstChild === null ? 'ok' : 'left'");
    try testing.expectEqual(queued + 3, queue.books.queued);
    try settle(&fixture);
    try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
    // Three Texts at a time that script never sees, more of them than the queue is to hold: a direct call's exit pays what the
    // queue owes, as any binding's does.
    try fixture.expectOk("for (let i = 0; i < 40000; i++) { box.append('a', 'b', i); box.textContent = ''; } 'ok'");
    try testing.expectEqual(queued + 3 + 120_000, queue.books.queued);
    try testing.expect(queue.pending < @TypeOf(queue.*).high_water);
    try settle(&fixture);
    try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
}

fn settle(fixture: *Fixture) !void {
    const queue = engine.deferredTeardownOf(fixture.browser.getAgent().?).?;
    try fixture.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try fixture.browser.runEventLoopBlocking(20);
        if (queue.isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

//! Lane ins653 (GitHub #653): a tree with a shadow host in it comes and goes by the direct path as any small tree does
//! (dom.mutation subtreeTelling, subtreeJoins). A page of components fills each before it shows it, and what it shows then is
//! one insertion of the host. The host's shadow tree is asked and marked with the rest, in shadow-including tree order: its
//! nodes are connected, and none of them joins the document's own maps.
//!
//! The first test counts that the direct path engaged, once a call. The second, that it did not where somebody in a shadow
//! tree is told, or remembers the document, and where the standard throws because a host would come under its own shadow root.
//! The last compares: thousands of mixed changes of two documents with hosts, one of which never takes the direct path, and
//! then what a page can read of every node of either, of the slots, the styles and the `slotchange` events.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const Case = struct { []const u8, i64 };

/// A hundred components of each kind, made before anything is counted.
const start =
    \\globalThis.markup = '<p id=inside><slot name=a></slot><b>x</b></p><slot></slot>';
    \\globalThis.make = (html = markup, options = {}) => { const h = doc.createElement('div'); h.innerHTML = '<i slot=a>1</i>text'; h.attachShadow({ mode: 'open', ...options }).innerHTML = html; return h; };
    \\globalThis.some = (f) => Array.from({ length: 100 }, f);
    \\globalThis.cards = some(() => make());
    \\globalThis.boxes = some(() => { const p = doc.createElement('p'); p.append(make(), doc.createElement('u')); return p; });
    \\globalThis.nests = some(() => { const h = make('<section></section>'); h.shadowRoot.firstChild.append(make()); return h; });
    \\globalThis.hosting = doc.body.appendChild(make());
    \\globalThis.inside = (h) => [h, h.shadowRoot, ...h.shadowRoot.querySelectorAll('*'), ...h.childNodes];
    \\globalThis.all = (h, connected) => inside(h).every((n) => n.isConnected === connected);
    \\globalThis.told = []; customElements.define('x-told', class extends HTMLElement { connectedCallback() { told.push('in'); } disconnectedCallback() { told.push('out'); } });
    \\'ok'
;

const direct = [_]Case{
    .{ "const h = cards[i]; el.appendChild(h); const there = all(h, true) && el.lastChild === h && !doc.getElementById('inside') && h.shadowRoot.getElementById('inside') === h.shadowRoot.firstChild; h.remove(); if (there && all(h, false) && h.shadowRoot.host === h && !h.parentNode) k++;", 2 },
    .{ "const h = cards[i]; el.insertBefore(h, el.firstChild); const there = all(h, true) && el.firstChild === h; el.removeChild(h); if (there && all(h, false) && el.childNodes.length === 3) k++;", 2 },
    // Under the node that comes, with others beside it.
    .{ "const n = boxes[i]; el.append(n); const there = all(n.firstChild, true) && n.lastChild.isConnected; n.remove(); if (there && all(n.firstChild, false) && !n.lastChild.isConnected) k++;", 2 },
    // One host in another's shadow tree.
    .{ "const n = nests[i], h = n.shadowRoot.firstChild.firstChild; el.append(n); const there = all(n, true) && all(h, true); n.remove(); if (there && all(n, false) && all(h, false)) k++;", 2 },
    .{ "const h = cards[i], a = el.appendChild(doc.createElement('i')); el.replaceChild(h, a); const there = all(h, true) && !a.isConnected; h.replaceWith(a); if (there && all(h, false) && el.lastChild === a) k++; a.remove();", 4 },
    // Out of a fragment, and among others.
    .{ "const h = cards[i], f = doc.createDocumentFragment(); f.append(h); el.append(f); const there = all(h, true) && !f.firstChild; h.remove(); if (there && all(h, false)) k++;", 3 },
    .{ "const h = cards[i], a = doc.createElement('i'); el.append(a, h, 'text'); const there = all(h, true) && el.lastChild.data === 'text'; h.remove(); a.remove(); el.lastChild.remove(); if (there && all(h, false) && el.childNodes.length === 3) k++;", 4 },
    // In no document.
    .{ "const h = cards[i], p = doc.createElement('p'); p.append(h); const there = p.firstChild === h && all(h, false); h.remove(); if (there && !p.firstChild) k++;", 2 },
    // A host's child, which a slot of it takes.
    .{ "const h = cards[i], s = hosting.shadowRoot.lastChild; hosting.append(h); const there = all(h, true) && h.assignedSlot === s && s.assignedNodes().at(-1) === h; h.remove(); if (there && all(h, false) && !h.assignedSlot && s.assignedNodes().length === 1) k++;", 2 },
    // Markup made it. It leaves the parent it has.
    .{ "const p = doc.createElement('p'); p.setHTMLUnsafe('<div>text<template shadowrootmode=open><b>x</b><slot></slot></template></div>'); const h = p.firstChild; el.append(h); const there = all(h, true) && !p.firstChild; h.remove(); if (there && all(h, false)) k++;", 2 },
    // The document's registry, or none, is nobody's to remember.
    .{ "const h = made[i]; el.append(h); const there = all(h, true); h.remove(); if (there && all(h, false)) k++;", 2 },
};

const generic = [_]Case{
    // A custom element in the shadow tree, or as the host, is told by the exit of the call (ins653_direct_customs_test.zig).
    .{ "const h = elements[i]; told.length = 0; el.append(h); const there = told.join() === 'in' && all(h, true); h.remove(); if (there && told.join() === 'in,out' && all(h, false)) k++;", 2 },
    .{ "const h = customs[i]; told.length = 0; el.append(h); const there = told.join() === 'in' && all(h, true); h.remove(); if (there && told.join() === 'in,out' && all(h, false)) k++;", 2 },
    // A step is for a node there, which only one of the two is told of or neither.
    .{ "const h = styled[i], b = h.shadowRoot.lastChild; el.append(h); const there = all(h, true) && getComputedStyle(b).color === 'rgb(1, 2, 3)'; h.remove(); if (there && all(h, false)) k++;", 0 },
    .{ "const h = scripted[i]; globalThis.ran = -1; el.append(h); if (ran === i && all(h, true)) k++; h.remove();", 0 },
    .{ "const h = templates[i]; el.append(h); const t = h.shadowRoot.firstChild, there = all(h, true) && !t.content.firstChild.isConnected; h.remove(); if (there && all(h, false)) k++;", 0 },
    // A registry of its own remembers the document it comes to. One that goes tells it nothing.
    .{ "const h = scoped[i]; el.append(h); const there = all(h, true); h.remove(); if (there && all(h, false)) k++;", 1 },
    // To a document that never had a shadow tree, from its place in one that has, and back.
    .{ "const h = cards[i], other = doc.implementation.createHTMLDocument(''), b = other.body; el.append(h); b.appendChild(h); const there = inside(h).every((n) => n.ownerDocument === other && n.isConnected); el.insertBefore(h, el.firstChild); if (there && inside(h).every((n) => n.ownerDocument === doc && n.isConnected) && !b.firstChild) k++; h.remove();", 2 },
    // More nodes than are read, with those of the shadow tree.
    .{ "const h = large[i]; el.append(h); const there = all(h, true); h.remove(); if (there && all(h, false)) k++;", 0 },
    // A host does not come under its own shadow root: not itself, not what it is under, by no member, in a document or in none.
    .{
        \\const h = i % 2 ? cards[i] : shown, r = h.shadowRoot, first = r.firstChild, box = h.parentNode, n = boxes[i], m = more[i], f = fragments[i];
        \\// The last: several go into a fragment before the standard finds out.
        \\const tries = [() => r.appendChild(h), () => first.append(h), () => r.insertBefore(h, first), () => first.replaceChildren(h), () => r.replaceChild(h, first), () => first.before(h),
        \\  () => n.firstChild.shadowRoot.append(n), () => f.firstChild.shadowRoot.append(f), () => f.firstChild.shadowRoot.firstChild.replaceChildren(f), () => m.firstChild.shadowRoot.firstChild.append(m, 'text')];
        \\const threw = tries.filter((t) => { try { t(); } catch (e) { return e.name === 'HierarchyRequestError'; } }).length;
        \\if (threw === tries.length && r.firstChild === first && h.parentNode === box && !n.parentNode && f.firstChild && m.parentNode.nodeType === 11) k++;
        ,
        0,
    },
};

const generic_start =
    \\globalThis.elements = some(() => make('<p><x-told></x-told></p>'));
    \\globalThis.customs = some(() => { const h = doc.createElement('x-told'); h.attachShadow({ mode: 'open' }).innerHTML = '<b></b>'; return h; });
    \\globalThis.styled = some(() => make('<style>b { color: rgb(1, 2, 3) }</style><b>x</b>'));
    \\globalThis.scripted = some((_, i) => { const h = make('<b></b>'), s = doc.createElement('script'); s.textContent = 'globalThis.ran = ' + i; h.shadowRoot.append(s); return h; });
    \\globalThis.templates = some(() => make('<template><u></u></template>'));
    \\globalThis.scoped = some(() => make('<b></b>', { customElementRegistry: new CustomElementRegistry() }));
    \\globalThis.large = some(() => make('<b></b>'.repeat(64)));
    \\globalThis.shown = doc.body.appendChild(make()); globalThis.more = some(() => { const p = doc.createElement('p'); p.append(make()); return p; });
    \\globalThis.fragments = some(() => { const f = doc.createDocumentFragment(); f.append(make()); f.firstChild.append(doc.createElement('q')); return f; });
    \\'ok'
;

fn expectWrites(fixture: *Fixture, comptime cases: []const Case) !bool {
    var right = true;
    inline for (cases) |case| right = try wrote(fixture, case) and right;
    return right;
}

fn wrote(fixture: *Fixture, comptime case: Case) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case[0])) catch |err| {
        std.debug.print("  of ({s}): {s}\n", .{ @errorName(err), case[0] });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    if (made != case[1] * 100) std.debug.print("{d} direct changes, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
    return made == case[1] * 100;
}

test "a tree with a shadow host in it comes and goes by the direct path, once a call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try fixture.expectOk("const inert = doc.implementation.createHTMLDocument(''); globalThis.made = some((_, i) => i % 2 ? make(markup, { customElementRegistry: null }) : make(markup, { customElementRegistry: customElements })); 'ok'");
    try testing.expect(try expectWrites(&fixture, &direct));
}

test "one whose shadow tree tells somebody is the generic callback's, and so is a host that would come under itself" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try fixture.expectOk(generic_start);
    try testing.expect(try expectWrites(&fixture, &generic));
}

/// Two documents of the same nodes: elements, Texts, slots and hosts, some in the shadow trees of others.
const two_documents =
    \\globalThis.bad = []; globalThis.docs = []; globalThis.all = []; globalThis.roots = []; globalThis.seeds = [20261223, 20261223]; globalThis.heard = [[], []];
    \\const css = 'p { color: rgb(1, 0, 0) } div:empty { padding-top: 4px } b:last-child { margin-left: 1px } .k i { margin-top: 5px } p:has(> i) { padding-right: 6px }';
    \\const own = ':host { color: rgb(0, 0, 7) } :host(.k) { margin-top: 3px } ::slotted(i) { padding-left: 2px } b:first-child { padding-top: 9px } p > i { margin-right: 8px }';
    \\for (let at = 0; at < 2; at++) {
    \\  const d = document.body.appendChild(document.createElement('iframe')).contentDocument, nodes = [], shadows = [];
    \\  d.head.appendChild(d.createElement('style')).textContent = css;
    \\  const sheet = new d.defaultView.CSSStyleSheet(); sheet.replaceSync(own);
    \\  for (let i = 0; i < 12; i++) {
    \\    const h = d.createElement(i % 3 ? 'div' : 'section'); h.id = 'h' + i; if (i % 4 === 0) h.className = 'k';
    \\    const r = h.attachShadow({ mode: i % 5 === 4 ? 'closed' : 'open' });
    \\    r.innerHTML = ['<p><slot name=a></slot></p><b tabindex=0>x</b><slot></slot>', '<slot name=a>none</slot><i></i>', '<b></b>', '<section><slot></slot></section>'][i % 4];
    \\    if (i % 2) r.adoptedStyleSheets = [sheet];
    \\    r.addEventListener('slotchange', (e) => heard[at].push(h.id + ':' + place(at, e.target) + '=' + e.target.assignedNodes().map((n) => place(at, n)).join('+')));
    \\    shadows.push(r); nodes.push(h, ...r.querySelectorAll('*')); d.body.append(h);
    \\  }
    \\  for (let i = 0; i < 24; i++) { const n = i % 4 === 3 ? d.createTextNode('t' + i) : d.createElement(['i', 'b', 'p', 'slot'][i % 5 % 4]); if (n.nodeType === 1 && i % 3 === 0) n.slot = 'a'; if (n.nodeType === 1 && i % 5 === 0) n.id = 'r' + (i % 7); nodes.push(n); if (i % 2) d.body.append(n); }
    \\  docs.push(d); all.push(nodes); roots.push(shadows);
    \\}
    \\globalThis.place = (at, n) => n ? all[at].indexOf(n) : -1;
    \\globalThis.change = (at, steps) => {
    \\  const pick = (n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\  const nodes = all[at], shadows = roots[at], d = docs[at];
    \\  for (let i = 0; i < steps; i++) {
    \\    const what = pick(26), n = nodes[pick(nodes.length)], label = 'h' + pick(12), h = nodes.find((m) => m.id === label), where = pick(3);
    \\    const into = where === 2 ? shadows[pick(shadows.length)] : nodes[pick(nodes.length)], holds = into.nodeType !== 3;
    \\    try {
    \\      if (what < 4) into.appendChild(what % 2 ? h : n);
    \\      else if (what < 7) into.insertBefore(what % 2 ? h : n, where ? into.firstChild : into.childNodes[1] ?? null);
    \\      else if (what < 11) (what % 2 ? h : n).remove();
    \\      else if (what < 13) { if (into.firstChild) into.removeChild(where ? into.firstChild : into.lastChild); }
    \\      else if (what < 16) d.body.appendChild(what % 2 ? h : n);
    \\      else if (what === 16) { if (holds) into.append(h, 'text'.slice(where)); if (holds && into.lastChild.data) into.lastChild.remove(); }
    \\      else if (what === 17) { if (holds && into.parentNode) into.before(h); }
    \\      else if (what === 18) { if (into.parentNode) into.replaceWith(h); }
    \\      else if (what === 19) { if (holds && into.childNodes.length < 2) into.replaceChildren(h); }
    \\      else if (what === 20) { if (into.firstChild) into.replaceChild(h, where ? into.firstChild : into.lastChild); }
    \\      else if (what === 21) { const f = d.createDocumentFragment(); f.append(h); if (where) f.append(n); if (holds) into.insertBefore(f, where === 1 ? into.firstChild : null); }
    \\      else if (what === 22) { if (n.nodeType === 1) n.slot = where ? 'a' : ''; }
    \\      else if (what === 23) { if (n.localName === 'slot') n.name = where ? 'a' : ''; }
    \\      else if (what === 24) shadows[pick(shadows.length)].querySelector('b[tabindex]')?.focus();
    \\      else if (n.nodeType === 1 && !n.id.startsWith('h')) n.id = 'r' + pick(7);
    \\    } catch (e) { if (e.name !== 'HierarchyRequestError') bad.push(at + ' ' + i + ': ' + e); }
    \\  }
    \\};
    \\globalThis.saw = [];
    \\// What the page reads of a document, before the other is changed: the focus of one ends the other's.
    \\globalThis.look = (at) => { saw[at] = read(at); for (const r of roots[at]) r.activeElement?.blur(); };
    \\globalThis.read = (at) => {
    \\  const d = docs[at], view = d.defaultView, out = [d.body.innerHTML, place(at, d.activeElement)];
    \\  for (const n of all[at]) out.push([place(at, n), place(at, n.parentNode), roots[at].indexOf(n.getRootNode()), n.isConnected, n.childNodes.length, place(at, n.nextSibling), place(at, n.assignedSlot)].join());
    \\  for (const r of roots[at]) out.push([r.isConnected, place(at, r.activeElement), r.innerHTML, ...[0, 1, 2, 3, 4, 5, 6].map((i) => place(at, r.getElementById('r' + i)))].join());
    \\  for (let i = 0; i < 7; i++) out.push(place(at, d.getElementById('r' + i)), place(at, d.querySelector('#r' + i)));
    \\  for (const s of all[at]) if (s.localName === 'slot') out.push(place(at, s) + ' has ' + s.assignedNodes().map((n) => place(at, n)).join('+') + ' | ' + s.assignedNodes({ flatten: true }).map((n) => place(at, n)).join('+'));
    \\  for (const e of all[at]) { if (e.nodeType !== 1 || !e.isConnected) continue; const s = view.getComputedStyle(e); out.push([place(at, e), s.color, s.marginLeft, s.marginTop, s.marginRight, s.paddingLeft, s.paddingRight, s.paddingTop].join()); }
    \\  return out;
    \\};
    \\globalThis.compare = (when) => {
    \\  const [a, b] = saw.splice(0);
    \\  if (a.length !== b.length) bad.push(when + ': ' + a.length + ' lines for ' + b.length);
    \\  a.forEach((x, i) => { if (x !== b[i]) bad.push(when + ' [' + i + ']: ' + x + ' for ' + b[i]); });
    \\  if (heard[0].join(', ') !== heard[1].join(', ')) bad.push(when + ', events: ' + heard[0].join(', ') + '\n  for\n' + heard[1].join(', '));
    \\  heard[0].length = heard[1].length = 0;
    \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
    \\};
    \\'ok'
;

test "what a page can read of hosts and their shadow trees after thousands of mixed changes is what the generic path leaves" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    try fixture.expectOk("look(0); look(1); compare('as made')");
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..60) |round| {
        try fixture.expectOk("change(0, 60); look(0); 'ok'");
        const made = if (counts) try fixture.counter("direct_writes") else 0;
        {
            const generic_only = dom.node_steps.overrideDirectForTest(false);
            defer generic_only.restore();
            try fixture.expectOk("change(1, 60); look(1); 'ok'");
        }
        if (counts) try testing.expectEqual(made, try fixture.counter("direct_writes"));
        try fixture.expectOk("compare('after a round')");
        if (round % 20 == 19) try fixture.collect();
    }
    if (counts) {
        const made = try fixture.counter("direct_writes") - before;
        errdefer std.debug.print("{d} direct changes\n", .{made});
        try testing.expect(made > 1000);
    }
    const context = fixture.browser.current_context orelse return error.NoPage;
    try dom.refcount.verifyTree(dom.instance_bridge.getNodeBase(context.document_instance orelse return error.NoDocument) orelse return error.NoDocument);
}

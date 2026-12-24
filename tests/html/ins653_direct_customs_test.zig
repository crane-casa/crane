//! Lane ins653 (GitHub #653): a custom element comes and goes by the direct path as any element does (dom.mutation Coming,
//! Going). Its connectedCallback and disconnectedCallback are reactions: "insert" step 7.7.1 and "remove" step 12 enqueue them,
//! and they run when the member that made the change returns to script (HTML [CEReactions]). So nothing hears of the change
//! while it is made, and the direct writer's exit runs what it owes (dom.custom_elements.oweCallback), as it does for an
//! attribute that such an element observes.
//!
//! The first test counts that the direct path engaged, once a call, and that each callback finds the tree as the call left it.
//! The second, that it did not where more than a reaction is due: a form owner, a registry that remembers the document, an
//! upgrade. The last compares: thousands of mixed changes of two documents with custom elements whose callbacks change the tree
//! again, one of which never takes the direct path.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const Case = struct { []const u8, i64 };

const start =
    \\globalThis.told = []; globalThis.some = (f) => Array.from({ length: 100 }, f);
    \\globalThis.make = (name) => doc.createElement(name);
    \\const hears = (name) => class extends HTMLElement {
    \\  connectedCallback() { told.push(name + '+' + this.isConnected + this.parentNode.childNodes.length); }
    \\  disconnectedCallback() { told.push(name + '-' + this.isConnected + (this.parentNode ? this.parentNode.childNodes.length : 'none')); }
    \\};
    \\customElements.define('x-a', hears('a')); customElements.define('x-b', hears('b'));
    \\customElements.define('x-silent', class extends HTMLElement {});
    \\customElements.define('x-comes', class extends HTMLElement { connectedCallback() { told.push('comes'); } });
    \\customElements.define('x-leaves', class extends HTMLElement { connectedCallback() { told.push('in'); this.remove(); told.push('after'); } disconnectedCallback() { told.push('out'); } });
    \\customElements.define('x-throws', class extends HTMLElement { connectedCallback() { throw new Error('of a callback'); } });
    \\customElements.define('x-fills', class extends HTMLElement { connectedCallback() { if (!this.firstChild) this.append(make('x-a'), 'text'); } });
    \\globalThis.errors = 0; addEventListener('error', (e) => { errors++; e.preventDefault(); });
    \\globalThis.a = some(() => make('x-a')); globalThis.b = some(() => make('x-b'));
    \\globalThis.boxes = some(() => { const p = make('p'); p.append(make('x-a'), make('i'), make('x-b')); p.lastChild.append(make('x-a')); return p; });
    \\globalThis.cards = some(() => { const h = make('div'); h.attachShadow({ mode: 'open' }).append(make('x-a')); h.append(make('x-b')); return h; });
    \\globalThis.is = (...words) => { const right = told.join() === words.join(); if (!right) globalThis.last = told.join(); told.length = 0; return right; };
    \\'ok'
;

const direct = [_]Case{
    // One of a name that nobody has defined goes as any element (GitHub #1104).
    .{ "const c = nobodys[i]; el.append(c); const there = is(); c.remove(); if (there && is()) k++;", 2 },
    // `el` is in the document and has three children of its own.
    .{ "const c = a[i]; const same = el.appendChild(c) === c, there = is('a+true4'); c.remove(); if (same && there && is('a-falsenone')) k++;", 2 },
    .{ "const c = a[i]; el.insertBefore(c, el.firstChild); const there = is('a+true4') && el.firstChild === c; el.removeChild(c); if (there && is('a-falsenone')) k++;", 2 },
    .{ "const c = a[i]; el.append(c); const there = is('a+true4'); el.prepend(c); if (there && is('a-true4', 'a+true4') && el.firstChild === c) k++; c.remove(); told.length = 0;", 3 },
    .{ "const c = a[i], t = el.firstChild; t.before(c); const there = is('a+true4') && el.firstChild === c; t.after(c); if (there && is('a-true4', 'a+true4') && el.childNodes[1] === c) k++; c.remove(); told.length = 0;", 3 },
    // Two of them, one for the other: the one that goes is told first.
    .{ "const c = a[i], d = b[i]; el.append(c); told.length = 0; el.replaceChild(d, c); const there = is('a-falsenone', 'b+true4'); d.replaceWith(c); if (there && is('b-falsenone', 'a+true4')) k++; c.remove(); told.length = 0;", 4 },
    // Several, with others: each is told of all its changes before the next is.
    .{ "const c = a[i], d = b[i]; el.append(c, 'text', d); const there = is('a+true6', 'b+true6'); c.remove(); d.remove(); el.lastChild.remove(); if (there && is('a-falsenone', 'b-falsenone') && el.childNodes.length === 3) k++;", 4 },
    // Under the node that comes, in tree order.
    .{ "const p = boxes[i]; el.append(p); const there = is('a+true3', 'b+true3', 'a+true1'); p.remove(); if (there && is('a-false3', 'b-false3', 'a-false1')) k++;", 2 },
    // In the shadow tree of a host that comes, and among its children: the shadow tree is first.
    .{ "const h = cards[i]; el.append(h); const there = is('a+true1', 'b+true1'); h.remove(); if (there && is('a-false1', 'b-false1')) k++;", 2 },
    // To a shadow tree, and to a slot.
    .{ "const c = a[i]; shown.append(c); const there = is('a+true2') && c.getRootNode() === shown; c.remove(); if (there && is('a-falsenone')) k++;", 1 },
    // The last children of a parent, all at once.
    .{ "const p = kept[i], c = a[i], d = b[i]; p.append(c, d); told.length = 0; p.replaceChildren(); if (is('a-falsenone', 'b-falsenone') && !p.firstChild) k++;", 2 },
    .{ "const p = kept[i], c = a[i]; p.append(c); told.length = 0; p.textContent = ''; if (is('a-falsenone') && !p.firstChild) k++;", 2 },
    // ... with a Text for it, which is the generic member's.
    .{ "const p = kept[i], c = a[i]; p.append(c); told.length = 0; p.textContent = 'text'; if (is('a-falsenone') && p.firstChild.data === 'text') k++; p.textContent = '';", 2 },
    // One that comes from elsewhere in their place leaves there when they have gone ("replace all" steps 5 and 6); of several,
    // which go into a fragment first, each leaves before they do.
    .{ "const p = kept[i], c = a[i], d = b[i]; p.append(c); el.append(d); told.length = 0; p.replaceChildren(d); if (is('a-falsenone', 'b-true1', 'b+true1') && p.firstChild === d) k++; p.replaceChildren(); told.length = 0;", 4 },
    .{ "const p = kept[i], c = a[i], d = b[i]; p.append(c); el.append(d); told.length = 0; p.replaceChildren(d, 'text'); if (is('b-true2', 'b+true2', 'a-falsenone') && p.firstChild === d) k++; p.replaceChildren(); told.length = 0;", 4 },
    // Out of a fragment.
    .{ "const f = doc.createDocumentFragment(), c = a[i]; f.append(c, make('i')); el.append(f); const there = is('a+true5'); c.remove(); el.lastChild.remove(); if (there && is('a-falsenone')) k++;", 4 },
    // One that has a style, alone and under another, whose removal has a step of its own: it is told once all the same.
    .{ "const c = a[i]; el.append(c); getComputedStyle(c).color; told.length = 0; c.remove(); if (is('a-falsenone')) k++;", 2 },
    .{ "const p = boxes[i]; el.append(p); for (const e of [p, ...p.querySelectorAll('*')]) getComputedStyle(e).color; told.length = 0; p.remove(); if (is('a-false3', 'b-false3', 'a-false1')) k++;", 2 },
    .{ "const p = kept[i], c = a[i]; p.append(c); getComputedStyle(c).color; told.length = 0; p.textContent = ''; if (is('a-falsenone')) k++;", 2 },
    // In a tree that is in no document nobody is told.
    .{ "const c = a[i], p = make('p'); p.append(c); c.remove(); if (is()) k++;", 2 },
    // One without the callback that is due, and one without any.
    .{ "const c = comes[i]; el.append(c); const there = is('comes'); c.remove(); if (there && is()) k++;", 2 },
    .{ "const c = silent[i]; el.append(c); c.remove(); if (is()) k++;", 2 },
    // What a callback does finds the change made, and is done when the call returns: here it takes the element out again.
    .{ "const c = leaves[i]; if (el.appendChild(c) === c && is('in', 'out', 'after') && !c.parentNode && el.childNodes.length === 3) k++;", 2 },
    .{ "const c = throws[i], before = errors; el.append(c); if (errors === before + 1 && c.parentNode === el) k++; c.remove();", 2 },
    .{ "const c = fills[i]; el.append(c); const there = is('a+true2') && c.lastChild.data === 'text'; c.remove(); if (there && is('a-false2')) k++; c.textContent = '';", 4 },
};

const direct_start =
    \\globalThis.comes = some(() => make('x-comes')); globalThis.silent = some(() => make('x-silent')); globalThis.leaves = some(() => make('x-leaves'));
    \\globalThis.throws = some(() => make('x-throws')); globalThis.fills = some(() => make('x-fills')); globalThis.nobodys = some(() => make('x-nobodys'));
    \\globalThis.kept = some(() => doc.body.appendChild(make('section')));
    \\globalThis.shown = doc.body.appendChild(make('div')).attachShadow({ mode: 'open' }); shown.append(make('slot'));
    \\'ok'
;

const generic = [_]Case{
    // A registry of its own remembers the document it comes to.
    .{ "const c = scoped[i]; el.append(c); const there = is('scoped in'); c.remove(); if (there && is('scoped out')) k++;", 0 },
    // One without a definition, whose name a registry of the page defines, is looked up in its own where it comes: this one has none. It goes as
    // any element.
    .{ "const c = later[i]; el.append(c); const there = is(); c.remove(); if (there && is()) k++;", 1 },
};

/// A form-associated one: its form owner is another then, and its document keeps the fact.
const controls = [_]Case{
    .{ "const c = controls[i]; form.append(c); const there = is('in', 'form'); c.remove(); if (there && is('out', 'none')) k++;", 0 },
};

const controls_start =
    \\customElements.define('x-control', class extends HTMLElement { static formAssociated = true; formAssociatedCallback(f) { told.push(f ? 'form' : 'none'); } connectedCallback() { told.push('in'); } disconnectedCallback() { told.push('out'); } });
    \\globalThis.form = doc.body.appendChild(make('form')); globalThis.controls = some(() => make('x-control'));
    \\'ok'
;

const generic_start =
    \\const own = new CustomElementRegistry(); own.define('x-scoped', class extends HTMLElement { connectedCallback() { told.push('scoped in'); } disconnectedCallback() { told.push('scoped out'); } });
    \\own.define('x-later', class extends HTMLElement {});
    \\globalThis.scoped = some(() => doc.createElement('x-scoped', { customElementRegistry: own })); globalThis.later = some(() => make('x-later'));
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
        try fixture.expectOk("console.log('told: ' + globalThis.last); 'ok'");
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    if (made != case[1] * 100) std.debug.print("{d} direct changes, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
    return made == case[1] * 100;
}

test "a custom element comes and goes by the direct path, once a call, and each callback finds the tree as the call left it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try fixture.expectOk(direct_start);
    try testing.expect(try expectWrites(&fixture, &direct));
}

test "one with a form owner, a registry of its own or a name that another registry defines is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(start);
    try fixture.expectOk(generic_start);
    try testing.expect(try expectWrites(&fixture, &generic));
    try fixture.expectOk(controls_start);
    try testing.expect(try expectWrites(&fixture, &controls));
}

/// Two documents of the same nodes, a third of them custom elements, whose callbacks write down what they see and at times
/// change the tree again. So do the shadow roots of what their slots tell, in the order the slots were signaled in.
const two_documents =
    \\globalThis.bad = []; globalThis.docs = []; globalThis.all = []; globalThis.seeds = [20261223, 20261223]; globalThis.heard = [[], []]; globalThis.depth = 0;
    \\globalThis.place = (at, n) => n ? all[at].indexOf(n) : -1;
    \\for (let at = 0; at < 2; at++) {
    \\  const d = document.body.appendChild(document.createElement('iframe')).contentDocument, view = d.defaultView, nodes = [];
    \\  const say = (what, n) => heard[at].push(what + place(at, n) + ':' + n.isConnected + ':' + place(at, n.parentNode) + ':' + place(at, n.nextSibling));
    \\  const pick = (n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\  const again = (n) => { if (depth > 2 || pick(6)) return; depth++; const m = nodes[pick(nodes.length)]; try { [() => m.remove(), () => n.append(m), () => n.remove(), () => d.body.prepend(n, m), () => n.replaceWith(m)][pick(5)](); } catch (e) { heard[at].push(e.name); } depth--; };
    \\  for (const name of ['x-one', 'x-two', 'x-three']) view.customElements.define(name, class extends view.HTMLElement {
    \\    connectedCallback() { say(name + ' in ', this); if (name === 'x-two') again(this); }
    \\    disconnectedCallback() { say(name + ' out ', this); if (name === 'x-three') again(this); }
    \\  });
    \\  for (let i = 0; i < 40; i++) {
    \\    const n = i % 8 === 7 ? d.createTextNode('t' + i) : d.createElement(['div', 'x-one', 'p', 'x-two', 'section', 'x-three', 'i'][i % 7]);
    \\    if (i % 10 === 4 && n.localName !== 'i') { const r = n.attachShadow({ mode: 'open' }); r.append(d.createElement('x-one'), d.createElement('slot')); nodes.push(r.firstChild); r.addEventListener('slotchange', () => heard[at].push('slot of ' + i)); }
    \\    nodes.push(n); if (i % 3 === 0) d.body.append(n);
    \\  }
    \\  docs.push(d); all.push(nodes);
    \\}
    \\// A Text has no append, and no node comes under itself: both say so, and the walk goes on.
    \\globalThis.change = (at, steps) => {
    \\  const pick = (n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\  const nodes = all[at], d = docs[at];
    \\  for (let i = 0; i < steps; i++) {
    \\    const what = pick(16), n = nodes[pick(nodes.length)], m = nodes[pick(nodes.length)], to = nodes[pick(nodes.length)], where = pick(3);
    \\    const into = where ? to.shadowRoot ?? to : d.body;
    \\    // An element that has a style has a step of its own where it goes.
    \\    if (pick(3) === 0 && to.nodeType === 1) heard[at].push(d.defaultView.getComputedStyle(to).color);
    \\    try {
    \\      if (what < 3) into.appendChild(n);
    \\      else if (what < 5) into.insertBefore(n, where ? into.firstChild : into.childNodes[1] ?? null);
    \\      else if (what < 7) n.remove();
    \\      else if (what === 7) { if (into.firstChild) into.removeChild(into.lastChild); }
    \\      else if (what === 8) into.append(n, 't', m);
    \\      else if (what === 9) into.replaceChildren(n);
    \\      else if (what === 10) { if (to.parentNode) to.replaceWith(n); }
    \\      else if (what === 11) { if (into.firstChild) into.replaceChild(n, into.firstChild); }
    \\      else if (what === 12) { if (to.parentNode) to.before(n); }
    \\      else if (what === 13) { if (into.childNodes.length < 4) into.textContent = where ? 'text' : ''; }
    \\      else if (what === 14) { const f = d.createDocumentFragment(); f.append(n, m); into.append(f); }
    \\      else into.prepend(n);
    \\    } catch (e) { if (!/HierarchyRequestError|TypeError/.test(e.name)) bad.push(at + ' ' + i + ': ' + e); heard[at].push(e.name); }
    \\    heard[at].push(what + '|');
    \\  }
    \\};
    \\globalThis.compare = (when) => {
    \\  const read = (at) => [docs[at].body.innerHTML, ...all[at].map((n) => [place(at, n.parentNode), place(at, n.nextSibling), n.isConnected, n.childNodes.length].join())];
    \\  const [a, b] = [read(0), read(1)];
    \\  a.forEach((x, i) => { if (x !== b[i]) bad.push(when + ' [' + i + ']: ' + x + ' for ' + b[i]); });
    \\  const first = heard[0].findIndex((x, i) => x !== heard[1][i]);
    \\  if (first >= 0 || heard[0].length !== heard[1].length) bad.push(when + ', told: ' + heard[0].slice(Math.max(0, first - 4), first + 6).join(', ') + '\n  for\n' + heard[1].slice(Math.max(0, first - 4), first + 6).join(', '));
    \\  globalThis.said = (globalThis.said ?? 0) + heard[0].filter((x) => x.startsWith('x-')).length; heard[0].length = heard[1].length = 0;
    \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
    \\};
    \\'ok'
;

test "what custom elements are told by thousands of mixed changes, and by those they make themselves, is what the generic path tells" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    try fixture.expectOk("compare('as made')");
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..60) |round| {
        try fixture.expectOk("change(0, 60); 'ok'");
        const made = if (counts) try fixture.counter("direct_writes") else 0;
        {
            const generic_only = dom.node_steps.overrideDirectForTest(false);
            defer generic_only.restore();
            try fixture.expectOk("change(1, 60); 'ok'");
        }
        if (counts) try testing.expectEqual(made, try fixture.counter("direct_writes"));
        try fixture.expectOk("compare('after a round')");
        if (round % 20 == 19) try fixture.collect();
    }
    try fixture.expectOk("said > 1000 ? 'ok' : 'only ' + said + ' callbacks'");
    if (counts) {
        const made = try fixture.counter("direct_writes") - before;
        errdefer std.debug.print("{d} direct changes\n", .{made});
        try testing.expect(made > 1500);
    }
    const context = fixture.browser.current_context orelse return error.NoPage;
    try dom.refcount.verifyTree(dom.instance_bridge.getNodeBase(context.document_instance orelse return error.NoDocument) orelse return error.NoDocument);
}

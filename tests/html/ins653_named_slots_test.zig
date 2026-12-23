//! GitHub #653 (lane ins653): which slots a change of a "named" shadow tree signals, and in what order, with no list
//! written for any of them (dom.shadow_dom_algorithms). The standard signals a slot where "assign slottables" finds a
//! list that is not the one it had; here script keeps those lists by the standard's words, and every slotchange that fires
//! is compared with them.
//!
//! And that a signaled slot is there for its event: dom.mutation_observer_algorithms keeps the signaled slots by one root
//! for the collector, and makes no event where nothing on its path listens.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;

const model =
    \\globalThis.names = ['', 'a', 'b'];
    \\globalThis.make = (seed, read) => {
    \\  const host = document.body.appendChild(document.createElement('div')), root = host.attachShadow({ mode: 'open' }), box = root.appendChild(document.createElement('section'));
    \\  const m = { host, root, box, read, seed, fired: [], expected: new Set(), bad: [], lists: new Map() };
    \\  m.slots = Array.from({ length: 6 }, (_, i) => { const s = document.createElement('slot'); s.name = names[i % 3]; s.addEventListener('slotchange', (e) => { if (e.target === s) m.fired.push(i); }); return s; });
    \\  m.kids = Array.from({ length: 10 }, (_, i) => i % 4 === 3 ? document.createTextNode('t' + i) : document.createElement('p'));
    \\  m.fallback = m.slots.map(() => document.createElement('b'));
    \\  return m;
    \\};
    \\globalThis.nameOf = (kid) => kid.nodeType === 1 ? kid.slot : '';
    \\// Each slot's assigned nodes: the children of the host with its name, if it is the first of that name in tree order.
    \\globalThis.listsOf = (m) => {
    \\  const tree = [...m.root.querySelectorAll('slot')], lists = new Map();
    \\  for (const s of m.slots) lists.set(s, tree.find((t) => t.name === s.name) === s ? [...m.host.childNodes].filter((k) => nameOf(k) === s.name) : []);
    \\  return { lists, order: [...new Set([...tree, ...m.box.querySelectorAll('slot'), ...m.slots])] };
    \\};
    \\globalThis.same = (a, b) => a.length === b.length && a.every((n, i) => n === b[i]);
    \\// One change: the slots whose list it changed are signaled in tree order, those that left the tree last; of a child's
    \\// two names the old one's slot first.
    \\globalThis.step = (m, change, first) => {
    \\  const before = listsOf(m).lists;
    \\  change();
    \\  const { lists, order } = listsOf(m);
    \\  const changed = order.filter((s) => !same(before.get(s), lists.get(s)));
    \\  if (first !== undefined) changed.sort((s, t) => (t.name === first) - (s.name === first));
    \\  for (const s of changed) m.expected.add(m.slots.indexOf(s));
    \\  if (m.read) check(m);
    \\};
    \\globalThis.check = (m) => {
    \\  const { lists } = listsOf(m);
    \\  for (const s of m.slots) if (!same(s.assignedNodes(), lists.get(s))) m.bad.push('list of ' + m.slots.indexOf(s));
    \\  for (const k of m.kids) { const s = m.slots.find((s) => lists.get(s).includes(k)) ?? null; if (k.assignedSlot !== s) m.bad.push('slot of ' + m.kids.indexOf(k)); }
    \\};
    \\globalThis.turn = (m) => {
    \\  const pick = (n) => { m.seed = (Math.imul(m.seed, 1103515245) + 12345) & 0x7fffffff; return (m.seed >> 8) % n; };
    \\  m.fired.length = 0; m.expected.clear();
    \\  for (let i = 1 + pick(5); i > 0; i--) {
    \\    const kid = m.kids[pick(m.kids.length)], s = m.slots[pick(m.slots.length)], into = pick(2) ? m.root : m.box, at = pick(3) ? null : into.firstChild;
    \\    const what = pick(9);
    \\    if (what < 2) { if (kid.parentNode) step(m, () => kid.remove()); const before = pick(2) ? m.host.firstChild : null; step(m, () => m.host.insertBefore(kid, before)); }
    \\    else if (what === 2) step(m, () => kid.remove());
    \\    else if (what === 3) { if (kid.nodeType === 1) { const old = kid.slot, name = names[pick(3)]; if (old !== name) step(m, () => { kid.slot = name; }, old); } }
    \\    else if (what === 4) { const name = names[pick(3)]; if (s.name !== name) step(m, () => { s.name = name; }); }
    \\    else if (what === 5) step(m, () => s.remove());
    \\    else if (what === 6) { if (s.parentNode) step(m, () => s.remove()); if (at !== s) step(m, () => into.insertBefore(s, at)); }
    \\    else if (what === 7) step(m, () => m.box.remove());
    \\    else if (!m.box.parentNode) step(m, () => m.root.insertBefore(m.box, at && at.parentNode === m.root ? at : null));
    \\    else {
    \\      // A slot's own child is what it shows when it has no assigned node: it is signaled then.
    \\      const b = m.fallback[m.slots.indexOf(s)], empty = m.root.contains(s) && listsOf(m).lists.get(s).length === 0;
    \\      if (b.parentNode) b.remove(); else s.append(b);
    \\      if (empty) m.expected.add(m.slots.indexOf(s));
    \\    }
    \\  }
    \\};
    \\globalThis.settle = (m) => {
    \\  check(m);
    \\  if (m.fired.join() !== [...m.expected].join()) m.bad.push('fired ' + m.fired + ' for ' + [...m.expected]);
    \\  if (m.bad.length) throw new Error((m.read ? 'read ' : 'unread ') + m.bad.slice(0, 5).join('; '));
    \\};
    \\globalThis.all = [make(20261222, true), make(20261222, false), make(653, true), make(653, false)];
;

fn everySignalIsTheStandards() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(model);
    for (0..120) |_| {
        // The script's end is a microtask checkpoint: the slotchanges fire between the two.
        try page.run("for (const m of all) turn(m);");
        try page.run("for (const m of all) settle(m);");
    }
}

test "the slots a change signals are the ones whose list the standard would write anew, in its order" {
    try h.onFreshThread(everySignalIsTheStandards);
}

fn aSignaledSlotWaitsForItsEvent() !void {
    const page = try h.Page.open();
    defer page.close();
    // Script lets go of the whole tree before the event: what it put on the slot is there when the listener reads it, and
    // a slot that a listener signals again is there for that one too.
    try page.run(
        \\globalThis.got = [];
        \\(() => {
        \\  const host = document.createElement('div'), slot = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\  slot.mark = 'mine';
        \\  slot.addEventListener('slotchange', (e) => { got.push(e.target.mark); if (got.length === 1) { host.append('again'); TestUtils.gc(); } });
        \\  host.append('text');
        \\})();
        \\TestUtils.gc();
    );
    try page.run("if (got.join() !== 'mine,mine') throw new Error('heard ' + got);");
    try page.collect();
}

test "a signaled slot keeps what script put on it until its slotchange has fired, and again when it is signaled in that event" {
    try h.onFreshThread(aSignaledSlotWaitsForItsEvent);
}

/// DOM "replace all" removes the parent's children (step 5) and inserts the node after that (step 6), which takes it from the place
/// it has. Several go into a DocumentFragment before either.
fn theOldOnesGoFirst() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.fired = [];
        \\globalThis.make = () => { globalThis.hosts = ['one', 'two'].map((name) => {
        \\  const host = document.body.appendChild(document.createElement('div')), slot = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\  host.append(document.createElement('i'), document.createElement('b')); slot.addEventListener('slotchange', () => fired.push(name)); return host;
        \\}); };
        \\globalThis.heard = (...words) => { const said = fired.splice(0).join(); if (said !== words.join()) throw new Error('heard ' + said + ', not ' + words); };
        \\make();
    );
    // The first event of each is of its own children.
    try page.run("heard('one', 'two'); hosts[0].replaceChildren(hosts[1].lastChild);");
    try page.run("heard('one', 'two'); hosts[1].replaceChildren(hosts[0].lastChild, 'text');");
    try page.run("heard('one', 'two'); if (hosts[0].firstChild || hosts[1].childNodes.length !== 2) throw new Error('not moved'); hosts[1].replaceChildren(hosts[1].lastChild);");
    // One that is under an old child, with a slot of its own around it.
    try page.run("heard('two'); make();");
    try page.run("heard('one', 'two'); hosts[0].append(hosts[1]);");
    try page.run("heard('one'); hosts[0].replaceChildren(hosts[1].firstChild);");
    try page.run("heard('one', 'two'); if (hosts[1].parentNode || hosts[1].childNodes.length !== 1 || hosts[0].childNodes.length !== 1) throw new Error('not moved');");
}

test "the children of a parent go before the one node that comes in their place leaves its own" {
    try h.onFreshThread(theOldOnesGoFirst);
}

fn slotchangePath() !void {
    const page = try h.Page.open();
    defer page.close();
    // An event nobody can hear is not made, so each place that can hear one is asked: the slot, what it is in, its shadow
    // root, the slot it is assigned to with what that is in, and the Window for a slot in the document. Nobody else is.
    try page.run(
        \\globalThis.heard = [];
        \\const outer = document.body.appendChild(document.createElement('div')), outerRoot = outer.attachShadow({ mode: 'open' });
        \\const inner = document.createElement('div'), innerRoot = inner.attachShadow({ mode: 'closed' });
        \\const deep = document.createElement('slot'), deepBox = document.createElement('p');
        \\deepBox.append(deep); innerRoot.append(deepBox);
        \\const passed = document.createElement('slot'), box = document.createElement('p');
        \\inner.append(passed); box.append(inner); outerRoot.append(box);
        \\globalThis.places = { deep, deepBox, innerRoot, inner, box, outerRoot, outer, passed };
        \\globalThis.outer = outer;
    );
    try page.run("for (const [name, place] of Object.entries(places)) place.addEventListener('slotchange', (e) => heard.push(name + ':' + (e.target === places.passed ? 'passed' : e.target === places.deep ? 'deep' : 'other') + ':' + e.eventPhase)); outer.append('text');");
    try page.run("const said = heard.splice(0).join(); if (said !== 'passed:passed:2,deep:passed:3,deepBox:passed:3,innerRoot:passed:3,inner:passed:3,box:passed:3,outerRoot:passed:3') throw new Error('heard ' + said);");
    // One listener on each of them alone hears it.
    try page.run(
        \\globalThis.alone = [];
        \\globalThis.make = () => {
        \\  const outer = document.createElement('div'), outerRoot = outer.attachShadow({ mode: 'open' }), box = document.createElement('p'), inner = document.createElement('div');
        \\  const innerRoot = inner.attachShadow({ mode: 'open' }), deep = document.createElement('slot'), passed = document.createElement('slot');
        \\  innerRoot.append(deep); inner.append(passed); box.append(inner); outerRoot.append(box);
        \\  return { outer, places: { passed, deep, innerRoot, inner, box, outerRoot } };
        \\};
        \\globalThis.trees = Array.from({ length: 7 }, make);
    );
    try page.run(
        \\['passed', 'deep', 'innerRoot', 'inner', 'box', 'outerRoot'].forEach((name, i) => trees[i].places[name].addEventListener('slotchange', () => alone.push(name)));
        \\trees[6].outer.addEventListener('slotchange', () => alone.push('the host'));
        \\for (const t of trees) t.outer.append('text');
    );
    try page.run("if (alone.join() !== 'passed,deep,innerRoot,inner,box,outerRoot') throw new Error('heard ' + alone);");
    // Signaled, and in the document when it fires.
    try page.run(
        \\globalThis.late = 0;
        \\window.addEventListener('slotchange', () => { late++; });
        \\const last = document.createElement('div'), moved = last.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\last.append('text'); document.body.append(moved);
    );
    try page.run("if (late !== 1) throw new Error('the window heard ' + late);");
}

test "a slotchange is heard wherever its path goes, and by nobody else" {
    try h.onFreshThread(slotchangePath);
}

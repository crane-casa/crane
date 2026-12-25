// What each counter() and counters() of a tree of elements says by CSS Lists 3 4.4: sets of counters that every box inherits, written from the
// text of the specification and not as the engine has it, and how wide the texts are on the page.
//
// Run in Chrome 159 with `ancestorFirst` for every name, `byTag` and without `onUse`, as it has them (a counter of an ancestor goes before
// one of a sibling, a list's counter hangs on its tag, and a use makes no counter): 300 random trees, all of whose texts were the model's but
// in 14 with style containment, where Chrome 159 reads counters that are out of scope (mended since, RemoveStaleCounters at the boundary).
const RULES = { r0: { reset: [['a', 0]] }, r2: { reset: [['a', 2], ['b', 1]] }, i1: { inc: [['a', 1]] }, i3: { inc: [['a', 3], ['b', 1], ['a', -1]] }, s5: { set: [['a', 5]] }, s0: { set: [['b', 4], ['a', 0]] }, ib: { inc: [['b', 2]] } };
const BEFORE = { br: { reset: [['a', 3]] }, bi: { inc: [['a', 1]] }, bs: { set: [['a', 7]] } };
const LISTS = { OL: { reset: [['list-item', 0]] }, UL: { reset: [['list-item', 0]] } };
const CSS = `.r0 { counter-reset: a } .r2 { counter-reset: a 2 b 1 } .i1 { counter-increment: a } .i3 { counter-increment: a 3 b a -1 } .s5 { counter-set: a 5 } .s0 { counter-set: b 4 a } .ib { counter-increment: b 2 }
.br::before { counter-reset: a 3 } .bi::before { counter-increment: a } .bs::before { counter-set: a 7 }
.n { display: none } .c { display: contents } .k { contain: style }
@counter-style ones { system: additive; additive-symbols: 1 "x", 0 ""; negative: "-------------------------------"; }
@counter-style tens { system: additive; additive-symbols: 1 "yyyyyyyyyyyyyyyyyyyy", 0 ""; negative: "-------------------------------"; }
#tree { font: 10px monospace; white-space: nowrap; width: max-content } #tree i, #tree ol, #tree ul, #tree li { display: inline-block; font-style: normal; margin: 0; padding: 0; list-style: none } #tree b { display: inline-block; width: 0 }
#tree li { display: inline list-item } #tree .c { display: contents } #tree .n { display: none }
.t::before { content: counter(a, ones) counters(a, "", tens) } .u::before { content: counter(b, ones) } .l::before { content: counter(list-item, ones) counters(list-item, "", tens) } .a::after { content: counter(a, ones); counter-increment: a }`;
const merge = (...parts) => { const out = { reset: [], inc: [], set: [] }; for (const part of parts) if (part) for (const key in part) out[key].push(...part[key]); return out; };
// The classes of the element that are rules: the last one in the sheet's order wins for each property.
function opsOf(names, rules, base) { const out = { reset: base?.reset || [], inc: base?.inc || [], set: base?.set || [] }; for (const name in rules) if (names.includes(name)) for (const key in rules[name]) out[key] = rules[name][key]; return out; }
let byTag = false, onUse = true;
const tagged = (ops, element) => byTag && LISTS[element.tagName] && !ops.reset.some(([name]) => name == 'list-item') ? { ...ops, reset: [...ops.reset, ['list-item', 0]] } : ops;
function boxesOf(root) {
  const boxes = [];
  const add = (parent, box) => { box.parent = parent; box.before = parent ? parent.last : null; box.last = null; if (parent) parent.last = box; box.at = boxes.length; boxes.push(box); return box; };
  const visit = (element, parent) => {
    const names = [...element.classList]; if (names.includes('n')) return;
    let box = parent;
    if (!names.includes('c')) box = add(parent, { element, ops: tagged(opsOf(names, RULES, LISTS[element.tagName]), element), item: element.tagName == 'LI', contained: names.includes('k') });
    const use = names.includes('t') ? 'a' : names.includes('u') ? 'b' : names.includes('l') ? 'list-item' : null;
    if (use) add(box, { element, pseudo: 'before', ops: opsOf(names, BEFORE), use, all: use != 'b' });
    for (const child of element.children) if (child.tagName != 'B') visit(child, box);
    if (names.includes('a')) add(box, { element, pseudo: 'after', ops: { reset: [], inc: [['a', 1]], set: [] }, use: 'a', all: false });
  };
  visit(root, null);
  return boxes;
}
function counted(root, ancestorFirst) {
  const boxes = boxesOf(root), out = new Map();
  const inside = (box, scope) => { for (let at = box.parent; at; at = at.parent) if (at == scope) return true; return false; };
  for (const box of boxes) {
    const last = (name) => { for (let i = box.set.length - 1; i >= 0; i--) if (box.set[i].name == name) return i; return -1; };
    // 4.4.1
    let source = box.before ? box.before.set : box.parent ? box.parent.set : [];
    if (box.before) source = source.filter((c, i) => !(ancestorFirst(c.name) && c.origin.parent == box.parent && source.some((d, j) => j < i && d.name == c.name && !(scopeOf(box) && !inside(d.origin, scopeOf(box))))));
    const values = box.at ? boxes[box.at - 1].set : [];
    box.set = values.filter((v) => source.some((c) => c.name == v.name && c.origin == v.origin)).map((v) => ({ ...v }));
    // 4.4.2
    const instantiate = (name, value) => { const at = last(name); if (at >= 0 && (box.set[at].origin == box || box.set[at].origin.parent == box.parent)) box.set.splice(at, 1); box.set.push({ name, value, origin: box }); };
    const own = (name) => { const at = last(name), scope = scopeOf(box); if (at < 0 || scope && !inside(box.set[at].origin, scope)) instantiate(name, 0); return box.set[last(name)]; };
    const resets = new Map(); for (const [name, value] of box.ops.reset) { resets.delete(name); resets.set(name, value); }
    for (const [name, value] of resets) instantiate(name, value);
    const inc = [...box.ops.inc]; if (box.item && !inc.some(([name]) => name == 'list-item')) inc.push(['list-item', 1]);
    for (const [name, value] of inc) own(name).value += value;
    for (const [name, value] of box.ops.set) own(name).value = value;
    if (box.use && onUse && last(box.use) < 0) instantiate(box.use, 0);
    if (box.use) { const all = box.set.filter((c) => c.name == box.use).map((c) => c.value), width = (v) => v < 0 ? 31 - v : v; const v = all.length ? all[all.length - 1] : 0;
      out.set(box.element.id + ' ' + box.pseudo, width(v) + (box.all ? all.reduce((sum, v) => sum + (v < 0 ? 31 - 20 * v : 20 * v), 0) : 0)); }
  }
  return out;
}
function scopeOf(box) { for (let at = box.parent; at; at = at.parent) if (at.contained) return at; return null; }
// How many characters stand before the contents of an element and after them.
function measured(root, unit) {
  const out = new Map();
  for (const element of root.querySelectorAll('[id]')) { const names = element.classList; if (element.closest('.n')) continue;
    const left = (e) => e.getBoundingClientRect().left;
    if (names.contains('t') || names.contains('u') || names.contains('l')) out.set(element.id + ' before', Math.round((left(element.firstElementChild) - left(element.previousElementSibling)) / unit));
    if (names.contains('a')) out.set(element.id + ' after', Math.round((left(element.nextElementSibling) - left(element.lastElementChild)) / unit)); }
  return out;
}
let state = 1; const random = (n) => { state = (state + 0x6D2B79F5) | 0; let t = Math.imul(state ^ state >>> 15, 1 | state); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) % n; };
let made = 0; const mark = () => document.createElement('b');
function classes(lists) { const out = []; for (const name of ['r0', 'r2', 'i1', 'i3', 's5', 's0', 'ib', 'br', 'bi', 'bs']) if (!random(name[0] == 'i' ? 4 : 11)) out.push(name); if (!random(12)) out.push('n'); else if (!random(9)) out.push('c'); else if (!random(12)) out.push('k'); out.push(['t', 't', 't', 'u', 'l'][random(lists ? 5 : 4)]); if (!random(5)) out.push('a'); return out.join(' '); }
function build(parent, depth, lists) { for (let n = random(4) + (depth ? 0 : 2); n > 0; n--) grow(parent, null, depth, lists); if (!parent.lastElementChild || parent.lastElementChild.tagName != 'B') parent.append(mark()); }
function grow(parent, before, depth, lists) { const element = document.createElement(lists ? ['ol', 'ul', 'li', 'li', 'i'][random(5)] : 'i'); element.id = 'e' + made++; element.className = classes(lists); element.append(mark()); if (depth < 5) build(element, depth + 1, lists); element.append(mark()); parent.insertBefore(mark(), before); parent.insertBefore(element, before); return element; }
// Changes the tree in one of the ways a page does.
function change(root, lists) {
  const all = [...root.querySelectorAll('[id]')], one = all[random(all.length)];
  if (!one) return void grow(root, root.lastElementChild, 1, lists);
  const parent = one.parentNode, lead = one.previousSibling;
  switch (random(7)) {
    case 0: case 1: return void grow(parent, lead, 4, lists);
    case 2: lead.remove(); return void one.remove();
    case 3: { const to = all[random(all.length)]; if (one.contains(to)) return; const last = to.lastElementChild; lead.remove(); one.remove(); last.before(lead, one); return; }
    case 4: case 5: one.className = classes(lists); return;
    case 6: one.classList.toggle(['n', 'k', 'c', 'i1', 'r0'][random(5)]); return;
  }
}
const itemsFirst = (name) => name == 'list-item';
// What is wrong on the page: the first text that is not as wide as the model's.
function wrong(root, unit, ancestorFirst) {
  const got = measured(root, unit), want = counted(root, ancestorFirst);
  for (const [key, value] of got) if (want.get(key) != value) return key + ' is ' + value + ' wide, for ' + want.get(key);
  return got.size == want.size ? '' : got.size + ' texts, for ' + want.size;
}

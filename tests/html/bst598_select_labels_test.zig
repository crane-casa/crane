//! A select is as wide as its labels say, wherever in it a text is that changes (GitHub #1620).
//!
//! The label of an option is all the text in it, and what is an option of a select is told by the select's own tree, whatever has a shadow tree or a slot in
//! there. A layout that is told of a change goes up the flat tree to the box that it is for. The child of a shadow host that no slot has is in no flat tree, and
//! so is what is in a slot that has another node: a select with such a text kept the width that it had. The judge is a new copy of the select each time.
//!
//! A list box (HTML 15.5.16) has a row for each option, which reads that option's label: the same texts, each for a box of its own. The rows of one that is as
//! wide as its longest were read again with it. Those of one that is as wide as its page says kept such a text as it was, and the layout heard of no other
//! change of it. Its judge is a copy in its place: a slot in the select shows what its host has for the first slot of the name.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const a = testing.allocator;

const prelude =
    \\{ const wrong = [], make = (name, ...within) => { const e = document.createElement(name); e.append(...within); return e; };
    \\  const kind = '@KIND@', lists = kind !== 'drop_down', measured = (s) => lists ? `${s.offsetWidth}x${s.scrollWidth}x${s.scrollHeight}` : s.offsetWidth;
    \\  const asKind = (s) => { s.multiple = lists; if (kind === 'narrow_list_box') s.style.width = '1px'; };
    \\  const fresh = (s) => { const copy = s.cloneNode(true); if (lists) s.replaceWith(copy); else s.after(copy); const width = measured(copy); if (lists) copy.replaceWith(s); else copy.remove(); measured(s); return width; };
    \\  const shadow = (e) => e.attachShadow({ mode: 'open', clonable: true });
    \\
;

const by_place = prelude ++
    \\  const inBody = (s, e) => { document.body.append(s); return [s, e]; }, host = (e, ...within) => { shadow(e).append(...within); return e; };
    \\  const places = {
    \\    'the option itself': () => { const o = make('option', 'a'); return inBody(make('select', o), o); },
    \\    'an option in a group': () => { const o = make('option', 'a'); return inBody(make('select', make('optgroup', o)), o); },
    \\    'a host\'s child in an option in a group': () => { const b = make('b', 'a'); return inBody(make('select', make('optgroup', make('option', host(make('p', b))))), b); },
    \\    'an option in the option, below a host': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', make('option', b))))), b); },
    \\    'a select in the option, below a host': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', make('select', make('option', b)))))), b); },
    \\    'a select that had a box, in the option, below a host': () => { const b = make('b', 'a'), had = make('select', make('option', b)); document.body.append(had); had.offsetWidth; return inBody(make('select', make('option', host(make('p', had)))), b); },
    \\    'an option in a shadow tree, below a host': () => { const b = make('b', 'a'); return inBody(make('select', host(make('x-a'), make('option', host(make('p', b))))), b); },
    \\    'an element in it': () => { const b = make('b', 'a'); return inBody(make('select', make('option', b)), b); },
    \\    'a host\'s child that no slot has': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', b)))), b); },
    \\    'a host\'s child in a slot': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', b), make('slot')))), b); },
    \\    'a slot that has another node': () => { const b = make('b', 'a'), s = make('select', make('option', make('slot', b))); document.body.append(host(make('div', make('i')), s)); return [s, b]; },
    \\    'an option in a host': () => { const o = make('option', 'a'); return inBody(make('select', host(make('x-a', o))), o); },
    \\  };
    \\  const acts = { 'one text more': (e) => e.append('bbbbbbbb'), 'two more': (e) => { e.append('cccccc'); e.append('dddddddd'); }, 'a longer one': (e) => { e.firstChild.data = 'eeeeeeeeeeeeeeeeeeee'; }, 'one of all': (e) => e.replaceChildren('ff'), 'an element with text': (e) => e.append(make('u', 'gggggggggg')) };
    \\  // (An option in no flat tree has no row, and one in a shadow tree is in no list of a drop-down box.)
    \\  delete places[lists ? 'an option in a host' : 'an option in a shadow tree, below a host'];
    \\  for (const place in places) { const [s, e] = places[place](); asKind(s); let was = measured(s);
    \\    for (const act in acts) { acts[act](e); const now = measured(s), right = fresh(s); if (now !== right || now === was) wrong.push(`${act} in ${place}: ${was}, then ${now}, where a new select is ${right}`); was = now; } }
    \\  // The label that an attribute gives, of an option that is in no flat tree.
    \\  if (!lists) { const o = make('option', 'a'), s = make('select', host(make('x-a', o))); document.body.append(s); const was = s.offsetWidth; o.label = 'a long label'; const now = s.offsetWidth; if (now !== fresh(s) || now === was) wrong.push(`a label: ${was}, then ${now}`); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

/// `step()` does one thing to what is in a select, at random: texts, elements, options, groups, shadow roots, slots and their names, moves.
const at_random = prelude ++
    \\  let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\  const outer = make('div', make('i', 'x'), make('i', 'y')), root = outer.attachShadow({ mode: 'open' }), select = make('select', make('option', 'a')); asKind(select); root.append(select); document.body.append(outer);
    \\  const kinds = ['option', 'option', 'optgroup', 'select', 'x-a', 'p', 'b', 'slot', 'div'], text = () => 'mmmmmmmmmmmmmmmmmmmm'.slice(next(20)), all = () => [select, ...select.querySelectorAll('*')], away = [];
    \\  const acts = [(e) => e.append(text()), (e) => e.append(text(), text()), (e) => e.append(make(one(kinds), text())), (e) => e.prepend(make(one(kinds), make(one(kinds), text()))), (e) => { if (e.firstChild?.nodeType === 3) e.firstChild.data = text(); },
    \\    (e) => { if (e !== select) e.remove(); }, (e) => { if (e !== select) { e.remove(); away.push(e); } }, (e) => { if (away.length) e.append(away.pop()); }, (e) => { if (/^(x-a|p|div)$/.test(e.localName) && !e.shadowRoot) shadow(e).innerHTML = one(['', '<slot></slot>', '<slot name=s></slot>']); },
    \\    (e) => { e.slot = one(['', 's']); }, (e) => { if (e.localName === 'slot') e.name = one(['', 's']); }, (e) => { if (/^opt/.test(e.localName)) { if (next(3)) e.label = text(); else e.removeAttribute('label'); } }, (e) => { const to = one(all()); if (e !== select && !e.contains(to)) to.append(e); }, (e) => e.normalize(),
    \\    () => { one([...outer.children]).slot = one(['', 's', 'none']); }, (e) => { if (e.shadowRoot) e.shadowRoot.append(make(one(kinds), text())); }];
    \\  for (let i = 0; i < 160 && wrong.length === 0; i++) { for (let k = 1 + next(4); k > 0; k--) one(acts)(one(all())); const now = measured(select), right = fresh(select); if (now !== right) wrong.push(`step ${i}: ${now}, where a new select is ${right}: ${select.outerHTML.slice(0, 400)}`); if (all().length > 60) select.replaceChildren(make('option', text())); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

/// An option that is out of its select for a moment, or somewhere else, keeps its box if it is back before the select is laid out again: what changed in it
/// meanwhile is told of all the same (GitHub #2198). Each case makes a select, is measured, and changes it; `last` is a change after that.
const out_and_back = prelude ++
    \\  const outer = make('div', make('i', 'x')), root = outer.attachShadow({ mode: 'open' }), long = 'mmmmmmmmmmmmmmmmmmmm'; document.body.append(outer);
    \\  const select = (...rows) => { const s = make('select', ...rows); asKind(s); root.append(s); measured(s); return s; }, other = () => make('option', 'a');
    \\  const cases = {
    \\    'out, changed and back': () => { const b = make('b', 'a'), o = make('option', b), s = select(o, other()); o.remove(); b.append(long); s.append(o); return [s]; },
    \\    'its group is': () => { const b = make('b', 'a'), g = make('optgroup', make('option', b)), s = select(g, other()); g.remove(); b.append(long); s.append(g); return [s]; },
    \\    'in another select meanwhile': () => { const b = make('b', 'a'), o = make('option', b), s = select(o, other()), to = make('select'); to.append(o); b.append(long); s.append(o); return [s]; },
    \\    'in another option of the select meanwhile': () => { const b = make('b', 'a'), o = make('option', b), to = other(), s = select(o, to); to.append(o); b.append(long); s.append(o); return [s]; },
    \\    'in a select in another option meanwhile': () => { const b = make('b', 'a'), o = make('option', b), to = make('select'), s = select(o, make('option', 'a', to)); to.append(o); b.append(long); s.append(o); return [s]; },
    \\    'all taken out and put in again': () => { const b = make('b', 'a'), o = make('option', b), s = select(o); s.replaceChildren(); b.append(long); s.replaceChildren(o, other()); return [s]; },
    \\    'a slot in it that nothing shows, which has other nodes for that': () => { const slot = make('slot', 'a'), d = make('div', slot); shadow(d); const o = make('option', 'a', d), s = select(o, other()); o.remove(); s.append(o); return [s, () => slot.append(long)]; },
    \\    'a slot in it that nothing shows, and another in the select': () => { const slot = make('slot', 'a'), d = make('div', slot); shadow(d); const o = make('option', d), s = select(o, make('slot')); o.remove(); s.append(o); return [s, () => slot.append(long)]; },
    \\    'the host is whose shadow tree it is in': () => { const b = make('b', 'a'), h = make('x-a'); shadow(h).append(make('option', b)); const s = select(h, other()); h.remove(); b.append(long); s.append(h); return [s]; },
    \\  };
    \\  // (No option in a shadow tree is in the list of a drop-down box.)
    \\  if (!lists) delete cases['the host is whose shadow tree it is in'];
    \\  for (const name in cases) { const [s, last] = cases[name](); let now = measured(s), right = fresh(s); if (last) { if (now !== right) wrong.push(`${name}, at once: ${now}, where a new select is ${right}`); last(); now = measured(s); right = fresh(s); }
    \\    if (now !== right) wrong.push(`${name}: ${now}, where a new select is ${right}`); s.remove(); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

const Kind = enum { drop_down, list_box, narrow_list_box };

fn expectRight(kind: Kind, script: []const u8) !void {
    const of_kind = try std.mem.replaceOwned(u8, a, script, "@KIND@", @tagName(kind));
    defer a.free(of_kind);
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(of_kind);
    const answer = try page.evaluate("answer");
    defer a.free(answer);
    try testing.expectEqualStrings("right", answer);
}

fn byPlace() !void {
    try expectRight(.drop_down, by_place);
}

fn byPlaceInList() !void {
    try expectRight(.list_box, by_place);
    try expectRight(.narrow_list_box, by_place);
}

test "a select is as wide as its labels after each change, wherever the text is" {
    try helpers.onFreshThread(byPlace);
}

test "a row of a list box says the label of its option after each change, wherever the text is" {
    try helpers.onFreshThread(byPlaceInList);
}

fn outAndBack() !void {
    try expectRight(.drop_down, out_and_back);
}

fn outAndBackInList() !void {
    try expectRight(.list_box, out_and_back);
    try expectRight(.narrow_list_box, out_and_back);
}

test "a select is as wide as the label of an option that changed while it was somewhere else" {
    try helpers.onFreshThread(outAndBack);
}

test "a row of a list box says the label of an option that changed while it was somewhere else" {
    try helpers.onFreshThread(outAndBackInList);
}

/// How many pages, others in each run: a day has more than three hundred.
const pages = 3;

fn atRandom() !void {
    try ofKindAtRandom(.drop_down);
}

fn listAtRandom() !void {
    try ofKindAtRandom(.list_box);
    try ofKindAtRandom(.narrow_list_box);
}

fn ofKindAtRandom(kind: Kind) !void {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1620);
    for (0..pages) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random select ({t}) of seed {d}\n", .{ kind, seed });
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, at_random, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try expectRight(kind, script);
    }
}

test "a select that changes at random is as wide as a new one" {
    try helpers.onFreshThread(atRandom);
}

test "a list box that changes at random is as wide and as high as a new one" {
    try helpers.onFreshThread(listAtRandom);
}

//! A select is as wide as its labels say, wherever in it a text is that changes (GitHub #1620).
//!
//! The label of an option is all the text in it, and what is an option of a select is told by the select's own tree, whatever has a shadow tree or a slot in
//! there. A layout that is told of a change goes up the flat tree to the box that it is for. The child of a shadow host that no slot has is in no flat tree, and
//! so is what is in a slot that has another node: a select with such a text kept the width that it had. The judge is a new copy of the select each time.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const a = testing.allocator;

const prelude =
    \\{ const wrong = [], make = (name, ...within) => { const e = document.createElement(name); e.append(...within); return e; };
    \\  const fresh = (s) => { const copy = s.cloneNode(true); s.after(copy); const width = copy.offsetWidth; copy.remove(); return width; };
    \\
;

const by_place = prelude ++
    \\  const inBody = (s, e) => { document.body.append(s); return [s, e]; }, host = (e, ...within) => { e.attachShadow({ mode: 'open' }).append(...within); return e; };
    \\  const places = {
    \\    'the option itself': () => { const o = make('option', 'a'); return inBody(make('select', o), o); },
    \\    'an element in it': () => { const b = make('b', 'a'); return inBody(make('select', make('option', b)), b); },
    \\    'a host\'s child that no slot has': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', b)))), b); },
    \\    'a host\'s child in a slot': () => { const b = make('b', 'a'); return inBody(make('select', make('option', host(make('p', b), make('slot')))), b); },
    \\    'a slot that has another node': () => { const b = make('b', 'a'), s = make('select', make('option', make('slot', b))); document.body.append(host(make('div', make('i')), s)); return [s, b]; },
    \\    'an option in a host': () => { const o = make('option', 'a'); return inBody(make('select', host(make('x-a', o))), o); },
    \\  };
    \\  const acts = { 'one text more': (e) => e.append('bbbbbbbb'), 'two more': (e) => { e.append('cccccc'); e.append('dddddddd'); }, 'a longer one': (e) => { e.firstChild.data = 'eeeeeeeeeeeeeeeeeeee'; }, 'one of all': (e) => e.replaceChildren('ff'), 'an element with text': (e) => e.append(make('u', 'gggggggggg')) };
    \\  for (const place in places) { const [s, e] = places[place](); let was = s.offsetWidth;
    \\    for (const act in acts) { acts[act](e); const now = s.offsetWidth, right = fresh(s); if (now !== right || now === was) wrong.push(`${act} in ${place}: ${was}, then ${now}, where a new select is ${right}`); was = now; } }
    \\  // The label that an attribute gives, of an option that is in no flat tree.
    \\  { const o = make('option', 'a'), s = make('select', host(make('x-a', o))); document.body.append(s); const was = s.offsetWidth; o.label = 'a long label'; const now = s.offsetWidth; if (now !== fresh(s) || now === was) wrong.push(`a label: ${was}, then ${now}`); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

/// `step()` does one thing to what is in a select, at random: texts, elements, options, groups, shadow roots, slots and their names, moves.
const at_random = prelude ++
    \\  let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\  const outer = make('div', make('i', 'x'), make('i', 'y')), root = outer.attachShadow({ mode: 'open' }), select = make('select', make('option', 'a')); root.append(select); document.body.append(outer);
    \\  const kinds = ['option', 'option', 'optgroup', 'x-a', 'p', 'b', 'slot', 'div'], text = () => 'mmmmmmmmmmmmmmmmmmmm'.slice(next(20)), all = () => [select, ...select.querySelectorAll('*')], away = [];
    \\  const acts = [(e) => e.append(text()), (e) => e.append(text(), text()), (e) => e.append(make(one(kinds), text())), (e) => e.prepend(make(one(kinds), make(one(kinds), text()))), (e) => { if (e.firstChild?.nodeType === 3) e.firstChild.data = text(); },
    \\    (e) => { if (e !== select) e.remove(); }, (e) => { if (e !== select) { e.remove(); away.push(e); } }, (e) => { if (away.length) e.append(away.pop()); }, (e) => { if (/^(x-a|p|div)$/.test(e.localName) && !e.shadowRoot) e.attachShadow({ mode: 'open' }).innerHTML = one(['', '<slot></slot>', '<slot name=s></slot>']); },
    \\    (e) => { e.slot = one(['', 's']); }, (e) => { if (e.localName === 'slot') e.name = one(['', 's']); }, (e) => { if (/^opt/.test(e.localName)) { if (next(3)) e.label = text(); else e.removeAttribute('label'); } }, (e) => { const to = one(all()); if (e !== select && !e.contains(to)) to.append(e); }, (e) => e.normalize(),
    \\    () => { one([...outer.children]).slot = one(['', 's', 'none']); }, (e) => { if (e.shadowRoot) e.shadowRoot.append(make(one(kinds), text())); }];
    \\  for (let i = 0; i < 160 && wrong.length === 0; i++) { for (let k = 1 + next(4); k > 0; k--) one(acts)(one(all())); const now = select.offsetWidth, right = fresh(select); if (now !== right) wrong.push(`step ${i}: ${now}, where a new select is ${right}: ${select.outerHTML.slice(0, 400)}`); if (all().length > 60) select.replaceChildren(make('option', text())); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

fn expectRight(script: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const answer = try page.evaluate("answer");
    defer a.free(answer);
    try testing.expectEqualStrings("right", answer);
}

fn byPlace() !void {
    try expectRight(by_place);
}

test "a select is as wide as its labels after each change, wherever the text is" {
    try helpers.onFreshThread(byPlace);
}

/// How many pages: more by hand.
const pages = 8;

fn atRandom() !void {
    var prng = std.Random.DefaultPrng.init(testing.random_seed ^ 0x1620);
    for (0..pages) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random select of seed {d}\n", .{seed});
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, at_random, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try expectRight(script);
    }
}

test "a select that changes at random is as wide as a new one" {
    try helpers.onFreshThread(atRandom);
}

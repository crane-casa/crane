//! A rule in an `@scope` is held against an element without looking for the scopes that the element is in, where the names above it or its own say that the rule is
//! not its (GitHub #2266).
//!
//! The scopes of an element are the elements above it that match the <scope-start>, so to find them asks each of these. It was done for every rule of an `@scope`
//! that a sheet's buckets gave for an element, before the rule's own selector was asked: 180 of 1,763 million cycles until a recorded page of a note-taking
//! service has loaded. What is counted is the elements that are held against a <scope-start>.
//!
//! And whose rule it is, and how near its root, is as Cascade 6 has it (3.1, 3.5): random pages, beside a script that finds the scopes as the text says.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// 10 columns of 20 boxes in one another in a `.card3`, of the class `d` and one for how deep each is, with a sheet of `rules`: the elements that are held against a
/// <scope-start> while all of them get their first style.
fn askedOf(comptime rules: []const u8, comptime check: []const u8) !u64 {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>' + " ++ rules ++ " + '</style>'; document.body.offsetHeight;" ++
        "globalThis.styleOf = (selector) => getComputedStyle(document.querySelector(selector));");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("document.body.innerHTML = ('<section class=card3 data-card>' + Array.from({ length: 20 }, (_, i) => `<div class=\"d e${i}\">`).join('') + '</div>'.repeat(20) + '</section>').repeat(10); document.body.offsetHeight;");
    }
    try page.run("if (!(" ++ check ++ ")) throw 'another style'; document.querySelector('section').className = ''; document.body.offsetHeight; document.querySelector('section').className = 'card3'; if (!(" ++ check ++ ")) throw 'another style after a change';");
    return counts.scope_starts;
}

/// The elements of `askedOf`, and those that all of them have above them, themselves included.
const elements = 10 * 21;
const above = 10 * (21 * 22 / 2 + 21 * 2);

fn namesAbove() !void {
    const asked = try askedOf("Array.from({ length: 20 }, (_, i) => `@scope (.card${i}) { .d { --s${i}: 1 } }`).join('')", "styleOf('.e7').getPropertyValue('--s3') === '1' && styleOf('.e7').getPropertyValue('--s4') === ''");
    // One scope of twenty is there. (And an update asks for the names above from its thirty-third rule on.)
    if (asked > above + 32 * 23) std.debug.print("{d} elements held against the starts of 20 scopes, one of which is there; the elements have {d} above them\n", .{ asked, above });
    try testing.expect(asked <= above + 32 * 23);
}

fn ownNames() !void {
    // (A custom property is inherited: what is above the third box has none.)
    const asked = try askedOf("Array.from({ length: 20 }, (_, i) => `@scope ([data-card]) { .e${i}.d.gone, .e3.d { --s${i}: 1 } }`).join('')", "styleOf('.e3').getPropertyValue('--s7') === '1' && styleOf('.e2').getPropertyValue('--s7') === ''");
    // The 10 elements that a rule is for, 3 deep in the card, have the page's two above them, for each of 20 scopes.
    if (asked > 20 * 10 * 7) std.debug.print("{d} elements held against the starts of 20 scopes, in which 10 elements have a rule\n", .{asked});
    try testing.expect(asked <= 20 * 10 * 7);
}

fn roots() !void {
    const asked = try askedOf("'@scope ([data-card]) { :scope { --s: 1 } & { --t: 2 } --u: 3; }'", "styleOf('section').getPropertyValue('--s') + styleOf('section').getPropertyValue('--t') + styleOf('section').getPropertyValue('--u') === '123' && styleOf('.e3').getPropertyValue('--s') === '1'");
    // Each of the three rules asks an element whether it is a root; the ten that are have the page's two above them.
    if (asked > 3 * (elements + 3) + 10 * 6) std.debug.print("{d} elements held against the start of a scope by 3 rules for its root, of {d} elements\n", .{ asked, elements });
    try testing.expect(asked <= 3 * (elements + 3) + 10 * 6);
}

/// Elements that have the same names and the same elements above them share their rules, and what tells two of them apart is a name that a selector asks for. The
/// class that a scope begins at is one, though no rule says it.
fn sharedRules() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // (The names above an element are asked for from some thirty rules on that name one.)
    try page.run("document.head.innerHTML = '<style>' + Array.from({ length: 40 }, (_, i) => `.nil${i} .x { order: ${i} }`).join(' ') + '@scope (.card) { .x { z-index: 1 } } @scope (#one) { .x::before { content: \"x\"; z-index: 2 } }</style>'; " ++
        "document.body.innerHTML = ['other', 'card', 'another', 'card', 'none'].map((c) => `<div class=${c}><p class=x>a</p><p class=x>b</p></div>`).join('') + '<section id=two><p class=x>a</p></section><section id=one><p class=x>a</p></section>'; document.body.offsetHeight; " ++
        "const said = [...document.querySelectorAll('.x')].map((e) => getComputedStyle(e).zIndex[0] + (getComputedStyle(e, '::before').content === 'none' ? '' : 'b')).join(''); if (said !== 'aa11aa11aaaab') throw new Error(said);");
}

/// Random trees and rules, changed at random. `held` finds the scopes of an element as Cascade 6 says it (3.5.4), asks querySelectorAll() from the root for the
/// selector with that root as its `:scope`, and takes the declaration by specificity, proximity and order (2.1). A selector that names no `:scope` has it with a
/// descendant combinator before it (3.5.3), and so has a <scope-start> in another scope and a <scope-end>.
const random_pages =
    \\globalThis.page = (seed) => {
    \\  let s = seed;
    \\  const r = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; };
    \\  const pick = (list) => list[r(list.length)];
    \\  // A selector, how many classes and how many types it counts for.
    \\  const names = [['.a', 1, 0], ['.b', 1, 0], ['.c', 1, 0], ['div', 0, 1], ['p', 0, 1], ['[title]', 1, 0], ['.a.b', 2, 0], [':first-child', 1, 0], [':is(.a, .c)', 1, 0]], classes = names.slice(0, 3);
    \\  const two = (x, by, y) => [x[0] + by + y[0], x[1] + y[1], x[2] + y[2]];
    \\  // As it is written, as querySelectorAll() is asked, and what it counts for.
    \\  const kinds = [
    \\    () => { const x = pick(names); return [x[0], ':scope ' + x[0], x[1], x[2]]; },
    \\    () => { const x = pick(names); return [x[0], ':scope ' + x[0], x[1], x[2]]; },
    \\    () => { const x = two(pick(names), ' ', pick(names)); return [x[0], ':scope ' + x[0], x[1], x[2]]; },
    \\    () => { const x = pick(names); return ['> ' + x[0], ':scope > ' + x[0], x[1], x[2]]; },
    \\    () => { const x = pick(names); return [':scope > ' + x[0], ':scope > ' + x[0], x[1] + 1, x[2]]; },
    \\    () => { const x = pick(names); return ['& ' + x[0], ':scope ' + x[0], x[1], x[2]]; },
    \\    () => [':scope', ':scope', 1, 0], () => ['&', ':scope', 0, 0],
    \\    () => { const x = pick(classes); return ['&' + x[0], ':scope' + x[0], x[1], x[2]]; },
    \\    () => { const x = pick(classes); return [x[0] + ':not(:scope)', x[0] + ':not(:scope)', x[1] + 1, x[2]]; },
    \\    () => { const x = pick(names); return [':scope ~ ' + x[0], ':scope ~ ' + x[0], x[1] + 1, x[2]]; },
    \\    () => { const x = pick(names); return [':is(:scope, .c) ' + x[0], ':is(:scope, .c) ' + x[0], x[1] + 1, x[2]]; },
    \\    () => { const x = pick(classes), y = pick(names); return [x[0] + ' { & ' + y[0], ':scope ' + x[0] + ' ' + y[0], x[1] + y[1], x[2] + y[2], ' }']; },
    \\    () => { const x = pick(classes), y = pick(classes); return [x[0] + ' { &' + y[0], ':scope ' + x[0] + y[0], x[1] + y[1], x[2] + y[2], ' }']; },
    \\  ];
    \\  const boundary = () => pick([() => pick(names)[0], () => pick(names)[0], () => two(pick(names), ' ', pick(names))[0], () => two(pick(names), ' > ', pick(names))[0], () => two(pick(names), ', ', pick(names))[0], () => two(pick(classes), ' + ', pick(names))[0]])();
    \\  const below = (list) => list.split(', ').map((one) => one.startsWith(':scope') ? one : ':scope ' + one).join(', ');
    \\  const rules = [];
    \\  let sheet = '';
    \\  while (rules.length < 14) {
    \\    const [text, asked, b, c, close] = pick(kinds)(), start = boundary().replace(':is(.a, .c)', '.a'), end = r(3) ? null : r(2) ? boundary().replace(':is(.a, .c)', '.c') : ':scope > ' + pick(names)[0].replace(':is(.a, .c)', '.b');
    \\    const outer = r(4) ? null : boundary(), pseudo = r(3) ? '' : '::before', order = rules.length + 1;
    \\    const rule = `@scope (${start})${end ? ` to (${end})` : ''} { ${text}${pseudo} { z-index: ${order}; content: "x" }${close ?? ''} }`;
    \\    sheet += (outer ? `@scope (${outer}) { ${rule} }` : rule) + '\n';
    \\    rules.push({ asked, start: outer ? below(start) : start, end: end && below(end), outer, pseudo, weight: [b, c], order });
    \\  }
    \\  document.head.innerHTML = '<style></style>'; document.querySelector('style').textContent = sheet;
    \\  const dress = (e) => { e.className = ['a', 'b', 'c'].filter(() => !r(3)).join(' '); if (!r(4)) e.title = 'x'; return e; };
    \\  const grow = (e, deep) => { for (let i = 1 + r(3); i > 0; i--) { const child = dress(document.createElement(pick(['div', 'p', 'span']))); e.append(child); if (deep) grow(child, deep - 1); } };
    \\  document.body.textContent = ''; grow(document.body, 3);
    \\  let asked;
    \\  // Whether `e`, in the tree under `root`, is matched by `selector` with `root` as its :scope.
    \\  const matches = (e, selector, root) => {
    \\    if (e === root) return e.matches(selector);
    \\    let of = asked.get(root); if (!of) asked.set(root, of = new Map());
    \\    let all = of.get(selector); if (!all) of.set(selector, all = new Set(root.querySelectorAll(selector)));
    \\    return all.has(e);
    \\  };
    \\  const isRoot = (e, rule) => { if (!rule.outer) return e.matches(rule.start); for (let outer = e; outer; outer = outer.parentElement) if (outer.matches(rule.outer) && matches(e, rule.start, outer)) return true; return false; };
    \\  const ends = (e, rule, root) => { if (rule.end) for (let x = e; ; x = x.parentElement) { if (matches(x, rule.end, root)) return true; if (x === root) return false; } return false; };
    \\  const held = (e, pseudo) => {
    \\    let best = null;
    \\    for (const rule of rules) if (rule.pseudo === pseudo) for (let root = e, hops = 0; root; root = root.parentElement, hops++) {
    \\      if (!isRoot(root, rule) || ends(e, rule, root) || !matches(e, rule.asked, root)) continue;
    \\      const key = [...rule.weight, -hops, rule.order], other = best ? key.findIndex((x, i) => x !== best[i]) : 0;
    \\      if (!best || key[other] > best[other]) best = key;
    \\      break;
    \\    }
    \\    return best ? String(best[3]) : 'auto';
    \\  };
    \\  globalThis.check = (when) => {
    \\    asked = new Map();
    \\    for (const e of document.querySelectorAll('html, body, body *')) for (const pseudo of ['', '::before']) {
    \\      const is = getComputedStyle(e, pseudo || null).zIndex, should = held(e, pseudo);
    \\      if (is !== should) throw new Error(`page ${seed}, ${when}: ${e.cloneNode(false).outerHTML}${pseudo} has ${is}, not ${should}\n${sheet}\n${document.body.outerHTML}`);
    \\    }
    \\  };
    \\  globalThis.change = () => { const all = document.body.querySelectorAll('*'), e = all[r(all.length)]; if (!e) grow(document.body, 3); else if (r(5)) e.classList.toggle(pick(['a', 'b', 'c'])); else if (r(2)) e.toggleAttribute('title'); else if (all.length > 20) e.remove(); else grow(e, 1); };
    \\};
;

fn random() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_pages);
    var numbers = std.Random.DefaultPrng.init(testing.random_seed);
    // (The first loses its 21 elements at once, all of them in one.)
    for (0..13) |n| {
        var buffer: [160]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "page({d}); check('at first'); for (let i = 0; i < 4; i++) {{ change(); check('change ' + i); }}", .{if (n == 0) 687250344 else numbers.random().int(u31)}));
    }
}

test "the scopes of a rule are not looked for where the names above the element rule them out" {
    try helpers.onFreshThread(namesAbove);
}

test "nor where the rule's own selector is not the element's" {
    try helpers.onFreshThread(ownNames);
}

test "nor above an element that is asked whether it is the root" {
    try helpers.onFreshThread(roots);
}

test "an element in a scope shares the rules of none that is out of it" {
    try helpers.onFreshThread(sharedRules);
}

test "random pages with rules in scopes have the declarations that the specification gives them" {
    try helpers.onFreshThread(random);
}

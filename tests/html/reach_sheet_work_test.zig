//! Reading a style sheet takes work by its length, whatever its rules name (GitHub #2665): so do the other things that a page does with one, and with its
//! elements afterwards. And each element has the rules that it had.
//!
//! - Counted: what a page does with a sheet whose rules are sixteen deep in one another is no more than a few times what it does with eight. A walk that goes
//!   wherever a selector leads it does 256 times as much. Each way in which a rule may name the one around it, with each thing that a page does. Of the
//!   fourteen walks that look at a rule each was seen that went into the one around it wherever it is named, but for one that goes four rules up at most.
//! - Guarded: on random trees each rule applies to the elements that `querySelectorAll()` finds with a selector that says it all in one, before and after a class, a
//!   place or the focus has changed, and whether the styles are made one by one or all at one time. Four faults put into what is kept of such a walk were
//!   seen in 37, 18, 13 and 38 runs of 40.
//! - Guarded: what is kept of such a walk, or of a `:has()`, is for a match that wrote down what it read alone if it was made by one (GitHub #2688): of an attribute's
//!   value the elements that are in like places know nothing. No rule here had asked for one. With that fault put back 30 runs of 40 see it.
const std = @import("std");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

/// How a rule names the one around it.
const forms = [_][]const u8{
    "&&",                  "& .x, & .y",     "& &",         "&.p, &.q",   "& + &",       "& > &",
    ":is(&, &.q)",         ":not(& &)",      ":not(&&)",    ":where(&&)", "&:has(& .x)", ":has(&&)",
    ":nth-child(1 of &&)", "&:not(:scope)&", "@scope (&&)", "&&&&&&&&",
};

const Thing = struct { says: []const u8, before: []const u8 = "", does: []const u8 };

/// `text` is the sheet's, `sheet` has it, and its rules are for `last`, and not for `other`.
const things = [_]Thing{
    .{ .says = "has a style with it", .does = "getComputedStyle(other).color; getComputedStyle(last).color" },
    .{ .says = "changes a class", .before = "getComputedStyle(last).color", .does = "last.parentNode.classList.toggle('p'); getComputedStyle(last).color; last.classList.toggle('a'); getComputedStyle(last).color" },
    .{ .says = "moves an element", .before = "getComputedStyle(last).color", .does = "last.before(document.createElement('i')); getComputedStyle(last).color" },
    .{ .says = "asks for its text", .does = "sheet.cssRules[0].cssText.length" },
    .{ .says = "gives its first rule another selector", .before = "getComputedStyle(last).color", .does = "sheet.cssRules[0].selectorText = '.a, .c'; getComputedStyle(last).color" },
    .{ .says = "puts a rule in the innermost", .before = "getComputedStyle(last).color; globalThis.inner = sheet.cssRules[0]; while (inner.cssRules.length) inner = inner.cssRules[0]", .does = "inner.insertRule('& + &, & .x { color: blue }'); getComputedStyle(last).color" },
    .{ .says = "has the same once more", .before = "getComputedStyle(last).color", .does = "globalThis.more = new CSSStyleSheet(); more.replaceSync(text); document.adoptedStyleSheets = [sheet, more]; getComputedStyle(last).color" },
    .{ .says = "has it in a scope", .does = "globalThis.more = new CSSStyleSheet(); more.replaceSync(`@scope (.a) { ${text} }`); document.adoptedStyleSheets = [more]; getComputedStyle(last).color" },
    // (What no selector of them has a name for, or may be for the host, is known when all of them were looked at.)
    .{ .says = "asks for what is below whatever element", .does = "globalThis.more = new CSSStyleSheet(); more.replaceSync(text.replace('.a', '*')); inner = more.cssRules[0]; while (inner.cssRules.length) inner = inner.cssRules[0]; inner.insertRule(':has(&&) { top: 1px }'); document.adoptedStyleSheets = [more]; getComputedStyle(last).color; last.classList.toggle('q'); getComputedStyle(last).color" },
    .{ .says = "has it for a host", .before = "globalThis.tree = other.attachShadow({ mode: 'open' }); tree.innerHTML = '<i class=x></i>'", .does = "globalThis.more = new CSSStyleSheet(); more.replaceSync(text.replace('.a', ':host')); tree.adoptedStyleSheets = [more]; getComputedStyle(other).color; getComputedStyle(tree.firstChild).color" },
};

/// What each thing takes on a page whose sheet has `depth` rules in one another: a sheet and elements of its own for each.
fn costsOf(form: []const u8, depth: usize) ![things.len]u64 {
    const page = try helpers.Page.open();
    defer page.close();
    var costs: [things.len]u64 = undefined;
    for (things, &costs) |thing, *cost| {
        const made = try std.fmt.allocPrint(a,
            \\document.body.innerHTML = '<p id=other>o</p>' + '<div class="a x y p q">'.repeat(3) + '<b class="a x y" id=last>x</b>';
            \\globalThis.text = ((form, depth) => '.a {{ color: red; ' + (form + (form[0] === '@' ? ' {{ :scope {{ color: red; ' : ' {{ color: red; ')).repeat(depth) + (form[0] === '@' ? 'top: 0 }} }}' : 'top: 0 }}').repeat(depth) + '}}')('{s}', {d});
            \\globalThis.sheet = new CSSStyleSheet(); sheet.replaceSync(text); document.adoptedStyleSheets = [sheet]; {s};
        , .{ form, depth, thing.before });
        defer a.free(made);
        try page.run(made);
        cost.* = try instruction_count.of(does, .{ page, thing.does });
    }
    return costs;
}

fn does(page: helpers.Page, source: []const u8) void {
    page.run(source) catch @panic("a script");
}

fn byItsLength() !void {
    for (forms) |form| {
        const of_eight = try costsOf(form, 8);
        const of_sixteen = try costsOf(form, 16);
        for (things, of_eight, of_sixteen, 0..) |thing, few, once, i| {
            // (Each rule twice as many selectors, for each of twice as many rules; and what a change takes however few there are.)
            const most = 6 * few + instruction_count.budget(20_000_000);
            if (once <= most) continue;
            // A collection of V8's may have fallen into that one count: the fewest of three.
            const many = @min(once, (try costsOf(form, 16))[i], (try costsOf(form, 16))[i]);
            if (many <= most) continue;
            std.debug.print("a page that {s}, whose rules are \"{s}\": {d} million instructions with 8 in one another, {d} million with 16\n", .{ thing.says, form, few / 1_000_000, many / 1_000_000 });
            return error.MoreThanByItsLength;
        }
    }
}

test "reading a style sheet takes work by its length, whatever its rules name, and so does all that a page does with it" {
    try helpers.onFreshThread(byItsLength);
}

/// A tree of thirty elements with some of eight classes each, a sheet of rules in one another, and what each rule says: a property of its own.
const random_pages =
    \\globalThis.random = (seed) => { let s = seed >>> 0; return (n) => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return (s >>> 8) % n; }; };
    \\// (X and Y are names.)
    \\globalThis.forms = ['&&', '& &', '& > &', '& + &', '& ~ &', '& .X', '&.X', '.X &', '&.X, & .Y', '& .X, & .Y', '& > .X, & + .Y', ':not(&)', ':is(&, .Y)', ':not(& &)', ':where(&, .X) &',
    \\  '&:first-child', '&:has(.Y)', ':nth-child(2n of &)', ':nth-last-child(1 of & .X)', '&:focus-within', '& :focus', '&:not(:empty)&', '*', '.X', '& *&'];
    \\// Of these a change is told by the names that are in them, and of most of the others it is the whole page's.
    \\globalThis.plain = ['&&', '& &', '& > &', '& .X', '&.X', '&.X', '.Y &', '&.X, & .Y', '& .X, &.Y', ':is(&, .Y)', ':is(&, .X) &', '.X', '& .Y &'];
    \\// Here all are one element's but the last, which is another's: what that one is told by it alone says.
    \\globalThis.same = ['&.X', '&.X', '&&', ':is(&, .Y)', '&:has(.Y)']; globalThis.another = ['& &', '& > &', '.X &', '& .X &', '& .X', '&.X &'];
    \\// And these are for trees in which two elements have like places, but for the value of an attribute, V. Few of them ask for it: what many ask for is part of a place.
    \\globalThis.values = ['&[V="1"]', '[V="1"] &', '&:not([V="1"])', '&:has([V="1"])', ':is(&, [V="2"]) .X']; globalThis.single = ['& *', '& > *', '& .X', '&.X', '& + *', ':is(&, .Y) *', ':not(&) .X', '&:not(.Y)', '&:has(.X)'];
    \\globalThis.build = (seed, valued) => {
    \\  // (Names of its own: what the sheets before it said of a name stays said of it.)
    \\  globalThis.names = [...'abcdefgh'].map((name) => name + seed); globalThis.value = 'data-v' + seed;
    \\  const r = random(seed), all = [], of = seed % 3, last = of === 2 ? another : of ? plain : forms, others = of === 2 ? same : last; document.body.textContent = '';
    \\  for (let i = 0; i < (valued ? 15 : 30); i++) { const e = document.createElement(['div', 'p', 'b'][r(3)]); e.className = names.filter(() => r(3)).join(' '); if (r(3) === 0) e.tabIndex = 0; if (valued && r(3)) e.setAttribute(value, 1 + r(2));
    \\    (r(4) && all.length ? all[r(valued ? Math.min(all.length, 4) : all.length)] : document.body).append(e); all.push(e); }
    \\  if (valued) { document.body.append(...[...document.body.children].map((e) => e.cloneNode(true))); all.splice(0, all.length, ...document.body.querySelectorAll('*')); for (const e of all) if (e.hasAttribute(value)) e.setAttribute(value, 1 + r(2)); }
    \\  globalThis.rules = []; const depth = 3 + r(4);
    \\  const rule = (written, whole, d) => {
    \\    let text = `${written} { --r${rules.push(whole) - 1}: 1; `;
    \\    // One goes on, and now and then it has another beside it that does not.
    \\    for (let more = d < depth ? 1 + (r(3) === 0) : 0; more > 0; more--) {
    \\      const from = valued ? (r(5) ? single : values) : more > 1 || d + 1 >= depth ? last : others; let form; do form = from[r(from.length)].replace(/[XY]/g, () => names[r(names.length)]).replaceAll('V', value); while (whole.length * (form.split('&').length - 1) > 3000);
    \\      text += rule(form, form.includes('&') ? form.replaceAll('&', `:is(${whole})`) : form.split(',').map((one) => `:is(${whole}) ${one}`).join(), more === 1 ? d + 1 : depth);
    \\    }
    \\    return text + '} ';
    \\  };
    \\  const first = (valued ? '[V="1"]' : ['.X', ':is(.X, .Y)', 'div, .X'][r(3)]).replace('X', names[0]).replace('Y', names[1]).replace('V', value); globalThis.text = rule(first, first, 0); if (rules.length > 16) throw new Error('more rules than are read');
    \\  globalThis.all = all; globalThis.sheet = new CSSStyleSheet(); sheet.replaceSync(together + text); document.adoptedStyleSheets = [sheet];
    \\};
    \\globalThis.asked = [0, 0];
    \\globalThis.look = (when, how) => {
    \\  // (Each style on its own; or from the innermost outwards, an element's with those of all that it is in; or all of the page's at one time.)
    \\  const these = [...document.body.querySelectorAll('*')]; if (how === 1) these.reverse(); if (how === 2) document.body.innerText;
    \\  const found = rules.map((rule) => new Set(document.querySelectorAll(rule)));
    \\  for (const e of these) { const all = getComputedStyle(e).getPropertyValue('--all').split(' ');
    \\    for (let n = 0; n < rules.length; n++) { const has = all[n] === '1', is = found[n].has(e); asked[+is]++; if (has !== is) return `${when}: rule ${n} of ${text}: ${has}, and querySelectorAll() says ${is}, of ${e.outerHTML.slice(0, 200)}`; }
    \\  }
    \\  return 'ok';
    \\};
    \\// (What a rule says is no more than its element's: one that came down to what is below would have all of that looked at again with the element.)
    \\const most = 16; globalThis.together = `* { --all: ${Array.from({ length: most }, (_, n) => `var(--r${n})`).join(' ')}; } `;
    \\for (let n = 0; n < most; n++) CSS.registerProperty({ name: '--r' + n, syntax: '<integer>', inherits: false, initialValue: '0' });
    \\CSS.registerProperty({ name: '--all', syntax: '*', inherits: false });
    \\globalThis.walk = (seed, valued) => {
    \\  build(seed, valued); const r = random(seed ^ 0x5bd1e995); let said = look('at first', valued ? 2 : r(3));
    \\  for (let step = 0; step < 20 && said === 'ok'; step++) {
    \\    const e = all[r(all.length)], other = all[r(all.length)], what = seed % 3 === 2 && r(2) ? 0 : r(5);
    \\    if (valued && r(3) === 0) e.setAttribute(value, 1 + r(2)); else if (what < 2) e.classList.toggle(names[r(names.length)]); else if (what === 2) { if (!e.contains(other)) other.append(e); } else if (what === 3) { if (!e.contains(other)) other.before(e); } else if (r(2)) e.focus(); else document.activeElement.blur();
    \\    said = look(`step ${step}, ${what}`, r(3));
    \\  }
    \\  return said;
    \\};
;

fn asOneSelectorSays() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_pages);
    const first = std.testing.random_seed;
    for (0..90) |i| {
        const source = try std.fmt.allocPrint(a, "walk({d}, {})", .{ first +% @as(u32, @intCast(i)), i >= 60 });
        defer a.free(source);
        const said = try page.evaluate(source);
        defer a.free(said);
        errdefer std.debug.print("seed {d}\n", .{first +% @as(u32, @intCast(i))});
        try std.testing.expectEqualStrings("ok", said);
    }
    // (Of elements and rules: those that the rule is for, and the others.)
    const asked = try page.evaluate("asked[0] > 50000 && asked[1] > 10000 ? 'ok' : asked.join()");
    defer a.free(asked);
    try std.testing.expectEqualStrings("ok", asked);
}

test "on random trees a rule in others is for the elements that one selector finds which says all of it, whatever changes" {
    try helpers.onFreshThread(asOneSelectorSays);
}

/// Rules that ask the elements above for the value of an attribute, and those whose `:has()` asks one below these. `LIST` is three rules in one another around the last, each of which names the
/// one around it twice: so much that its answers are kept, and so few that the value is no part of what two elements have in common (style/match_sharing.zig `few`).
const asks_around = [_][]const u8{ "LIST & b", "LIST & > b", "LIST &[data-q] b", "LIST :is(&, .n) b", "LIST :not(&) > b", "LIST &:has(b) b" };
const asks_below = [_][]const u8{ ".a:has([data-q='1']) b", ".a:not(:has([data-q='1'])) b", ".a:has(:is([data-q='1'], .n)) b", "LIST .a:has(> i&&) b" };

fn valuesAround() !void {
    try areOfTheirOwn(&asks_around);
}

fn valuesBelow() !void {
    try areOfTheirOwn(&asks_below);
}

fn areOfTheirOwn(rules: []const []const u8) !void {
    for (rules) |rule| {
        errdefer std.debug.print("{s}\n", .{rule});
        try isOfItsOwn(rule);
    }
}

fn isOfItsOwn(rule: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.list = `[data-q='1'] { ${'&& { '.repeat(2)}`;
        \\globalThis.asks = (rule) => {
        \\  // The first elements of a page are asked with nothing written down for the ones after them, which the later ones in the same place are: both ask the first `.a`. The others
        \\  // have all in common with it but the value.
        \\  const of = (value, many) => `<div class=a data-q=${value}><i data-q=${value}></i>${'<b>x</b>'.repeat(many)}</div>`;
        \\  document.body.innerHTML = of(1, 200) + of(2, 3) + of(1, 3) + of(2, 3);
        \\  const text = rule.startsWith('LIST ') ? list + rule.slice(5) + ' { color: rgb(1, 2, 3) }' + ' }'.repeat(3) : rule + ' { color: rgb(1, 2, 3) }';
        \\  const sheet = new CSSStyleSheet(); sheet.replaceSync(text); document.adoptedStyleSheets = [sheet];
        \\  let all = rule.replace('LIST ', ''); if (all !== rule) all = all.replaceAll('&', "[data-q='1']");
        \\  document.body.innerText;
        \\  const wrong = [...document.querySelectorAll('b')].filter((b) => b.matches(all) !== (getComputedStyle(b).color === 'rgb(1, 2, 3)'));
        \\  return wrong.length ? `${wrong.length} elements, the first of them in the ${[...document.body.children].indexOf(wrong[0].parentNode) + 1}.` : 'ok';
        \\};
    );
    const source = try std.fmt.allocPrint(a, "asks(`{s}`)", .{rule});
    defer a.free(source);
    const said = try page.evaluate(source);
    defer a.free(said);
    try std.testing.expectEqualStrings("ok", said);
}

test "a rule that asks the elements above for the value of an attribute is not for what is below another value, whoever asked before (GitHub #2688)" {
    try helpers.onFreshThread(valuesAround);
}

test "a rule whose :has() asks for the value of an attribute is not for what is below another value, whoever asked before (GitHub #2688)" {
    try helpers.onFreshThread(valuesBelow);
}

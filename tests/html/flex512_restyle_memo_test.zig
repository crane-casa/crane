//! What came of making an element's style again is found for the next one that is as it was (dom.style.restyle_memo): the rows of a
//! list whose ancestor has a class put on and taken off have their two styles, and those of their pseudo-elements, from one
//! table. Debug builds make each of them in full as well and fail on a difference; here they take it, as the other builds do,
//! beside a page that makes them all, and the two are held against one another.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Rare = dom.style.engine.StyleEngine.Rare;

fn rareOf(page: helpers.Page) !*Rare {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.rare orelse error.NoRareState;
}

const cards =
    \\globalThis.build = (count, extra) => {
    \\  let html = '<div class=section>';
    \\  for (let i = 0; i < count; i++) html += '<div class=card><h3 class=title><a href="#' + i + '">Headline</a></h3><p class=meta>by someone</p></div>';
    \\  document.body.innerHTML = '<style>.section.zone .title { color: rgb(0, 120, 0) } .title::before { content: "> " } .card { margin: 4px; transition: opacity 0.2s }' + (extra ?? '') + '</style>' + html + '</div>';
    \\  document.querySelector('.card').clientHeight;
    \\  return document.querySelector('.section');
    \\};
;

fn toggles(taken: bool) !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cards);
    try page.run("globalThis.section = build(40); section.classList.toggle('zone'); section.clientHeight; section.classList.toggle('zone'); section.clientHeight");
    const rare = try rareOf(page);
    rare.takes_known = taken;
    const before = rare.known_restyles;
    try page.run(
        \\for (let i = 1; i <= 6; i++) {
        \\  section.classList.toggle('zone');
        \\  section.clientHeight;
        \\  const want = i % 2 ? 'rgb(0, 120, 0)' : 'rgb(0, 0, 0)';
        \\  for (const title of document.querySelectorAll('.title')) {
        \\    const all = [getComputedStyle(title).color, getComputedStyle(title, '::before').color, getComputedStyle(title.firstChild).color];
        \\    if (String(all) !== String([want, want, 'rgb(0, 0, 238)'])) throw new Error(i + ': ' + all);
        \\  }
        \\}
    );
    // Six times 40 headings, their ::before and their links, but for the first ones of the two styles.
    const known = rare.known_restyles - before;
    if (known < 6 * 40 * 3 - 12) std.debug.print("known: {d}\n", .{known});
    try testing.expect(known >= 6 * 40 * 3 - 12);
}

fn togglesMade() !void {
    return toggles(false);
}

fn togglesTaken() !void {
    return toggles(true);
}

test "what an ancestor's class makes of the rows of a list is known from the second one on, with their pseudo-elements and links" {
    try helpers.onFreshThread(togglesMade);
    try helpers.onFreshThread(togglesTaken);
}

/// Pages of random elements with random rules, changed at random, and what is to be read of them after each change.
const fuzz =
    \\globalThis.start = (seed) => {
    \\  let s = seed;
    \\  const r = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; };
    \\  const pick = (list) => list[r(list.length)];
    \\  const classes = ['a', 'b', 'c', 'd', 'e'];
    \\  const tags = ['div', 'p', 'span', 'h3', 'a', 'ul', 'li', 'section', 'b', 'details', 'summary', 'button', 'input', 'x-box', 'em'];
    \\  const simple = () => pick(['.a', '.b', '.c', '.d', '.e', 'div', 'span', 'li', 'h3', 'a', '*', '[title]', '[title="x"]', ':first-child', ':nth-child(2n)', ':not(.b)', ':empty', ':has(.c)', ':hover', ':is(.a, .d)', '[data-k]', ':root', ':focus', ':disabled', ':lang(de)', '[dir=rtl]', 'details[open]', ':checked', ':focus-within', ':only-child', ':host']);
    \\  const compound = () => simple() + (r(3) ? '' : pick(['.a', '.b', ':last-child', '[title]', ':not(:first-child)']));
    \\  const selector = () => { let out = compound(); for (let i = r(3); i > 0; i--) out += pick([' ', ' ', ' > ', ' + ', ' ~ ']) + compound(); return out + (r(4) ? '' : pick(['::before', '::after', '::marker'])); };
    \\  const colors = ['red', 'rgb(0, 120, 0)', 'blue', 'inherit', 'currentcolor'];
    \\  const declaration = () => pick([
    \\    () => 'color: ' + pick(colors), () => 'background-color: ' + pick(colors), () => 'margin-left: ' + r(9) + 'px', () => 'font-size: ' + pick(['12px', '2em', '120%', 'larger', '1rem']),
    \\    () => 'display: ' + pick(['block', 'inline', 'none', 'inline-block', 'list-item', 'flex']), () => 'content: ' + pick(['"x"', 'none', 'attr(title)', 'counter(k)']), () => '--v: ' + r(4) + 'px', () => 'padding-left: var(--v, 1px)',
    \\    () => 'width: ' + pick(['auto', '50%', '10vw', '5em', '3ch']), () => 'border: ' + r(3) + 'px solid', () => 'opacity: 0.' + r(9), () => 'transform: translateX(' + r(5) + 'px)', () => 'border-inherit: 0', () => 'border-color: inherit',
    \\    () => 'counter-increment: k', () => 'line-height: ' + pick(['1', '20px', 'normal']), () => 'direction: ' + pick(['ltr', 'rtl']), () => 'visibility: ' + pick(['visible', 'hidden']), () => 'transition: margin-left ' + pick(['0s', '9s']), () => 'width: calc(1px * sibling-index())',
    \\  ])();
    \\  let sheet = '';
    \\  for (let i = 12 + r(14); i > 0; i--) { const rule = selector() + ' { ' + declaration() + '; ' + declaration() + ' }\n'; sheet += r(9) ? rule : pick(['@media (min-width: 300px)', '@container (min-width: 50px)', '@scope (.a)', '@layer one', '@starting-style']) + ' { ' + rule + '}\n'; }
    \\  document.head.innerHTML = '<style></style>';
    \\  document.querySelector('style').textContent = sheet;
    \\  const dress = (e) => { if (r(2)) e.className = pick(classes) + (r(3) ? '' : ' ' + pick(classes)); if (!r(6)) e.title = pick(['x', 'y']); if (!r(9)) e.dataset.k = r(3); if (!r(12)) e.style.cssText = declaration(); if (e.localName === 'a' && r(3)) e.href = '#' + r(3); if (!r(14)) e.lang = pick(['de', 'en']); if (!r(14)) e.dir = pick(['rtl', 'ltr']);
    \\    if (e.localName === 'x-box' && !e.shadowRoot) e.attachShadow({ mode: 'open' }).innerHTML = '<style>:host(.a) .in { color: rgb(3, 3, 3) } .b { padding-left: 2px } .in::before { content: "s" } ::slotted(.c) { margin-left: 4px }</style><div class="in b">y<slot></slot></div>'; return e; };
    \\  const row = () => { const e = dress(document.createElement(pick(tags))); for (let i = r(4); i > 0; i--) e.append(r(3) ? dress(document.createElement(pick(tags))) : 'text'); return e; };
    \\  const copy = (e) => { const c = e.cloneNode(true); if (c.localName === 'x-box') return row(); for (const x of c.querySelectorAll('x-box')) x.replaceWith(row()); return c; };
    \\  document.body.textContent = '';
    \\  const lists = [];
    \\  for (let i = 0; i < 4; i++) { const list = dress(document.createElement(pick(['div', 'ul', 'section']))); const one = row(); for (let k = 3 + r(9); k > 0; k--) list.append(r(5) ? copy(one) : row()); (r(3) || !lists.length ? document.body : pick(lists)).append(list); lists.push(list); }
    \\  const any = () => { const all = document.body.querySelectorAll('*'); return r(2) || !all.length ? pick([document.body, document.documentElement, ...lists]) : all[r(all.length)]; };
    \\  globalThis.change = () => {
    \\    for (let i = 1 + r(2); i > 0; i--) {
    \\      const e = any();
    \\      switch (r(18)) {
    \\        default: e.classList.toggle(pick(classes)); break;
    \\        case 7: if (e.title) e.removeAttribute('title'); else e.title = pick(['x', 'y']); break;
    \\        case 8: if (e.parentNode && e.parentNode !== document && e !== document.body) e.after(row()); break;
    \\        case 9: if (e !== document.body && e !== document.documentElement && e.parentNode) e.remove(); break;
    \\        case 10: e.style.cssText = r(3) ? declaration() : ''; break;
    \\        case 12: if ('open' in e) e.open = !e.open; else e.lang = pick(['de', 'en', '']); break;
    \\        case 13: e.animate({ color: ['rgb(9, 9, 9)', 'rgb(9, 9, 9)'] }, 1e9); break;
    \\        case 14: for (const a of document.getAnimations()) a.cancel(); break;
    \\        case 15: e.focus(); break;
    \\        case 16: if ('disabled' in e) e.disabled = !e.disabled; else e.dir = pick(['rtl', 'ltr', '']); break;
    \\        case 17: { const box = document.querySelector('x-box'); if (box) box.shadowRoot.querySelector('.in').classList.toggle(pick(classes)); break; }
    \\        case 11: document.head.firstChild.sheet.insertRule(selector() + ' { ' + declaration() + ' }', 0); break;
    \\      }
    \\    }
    \\  };
    \\  globalThis.read = (all) => {
    \\    if (!all) return document.body.clientHeight;
    \\    let out = '';
    \\    for (const e of document.querySelectorAll('html, body, body *')) {
    \\      const c = getComputedStyle(e), b = e.getBoundingClientRect();
    \\      out += e.localName + '.' + e.className + ' ' + [c.color, c.backgroundColor, c.marginLeft, c.fontSize, c.display, c.width, c.paddingLeft, c.borderTopColor, c.opacity, c.transform, c.getPropertyValue('--v'), c.lineHeight, c.visibility, b.x, b.y, b.width, b.height];
    \\      for (const p of ['::before', '::after', '::marker']) { const q = getComputedStyle(e, p); out += ' ' + [q.color, q.content, q.fontSize, q.display]; }
    \\      out += '\n';
    \\    }
    \\    return out + document.getAnimations().length;
    \\  };
    \\};
;

const rounds = 8;
const steps = 60;

fn pagesAgree() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const made = try helpers.Page.open();
    defer made.close();
    const taken = try helpers.Page.open();
    defer taken.close();
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    try made.run(fuzz);
    try taken.run(fuzz);
    var known: usize = 0;
    for (0..rounds) |_| {
        const seed = random.random().int(u32);
        errdefer std.debug.print("seed {d}\n", .{seed});
        var buffer: [64]u8 = undefined;
        const begin = try std.fmt.bufPrint(&buffer, "start({d}); read(false)", .{seed});
        try made.run(begin);
        try taken.run(begin);
        (try rareOf(taken)).takes_known = true;
        for (0..steps) |step| {
            const all = step % 6 == 5;
            for ([_]helpers.Page{ made, taken }) |page| try page.run(if (all) "change(); globalThis.seen = read(true)" else "change(); read(false)");
            if (!all) continue;
            const a = try made.evaluate("seen");
            defer testing.allocator.free(a);
            const b = try taken.evaluate("seen");
            defer testing.allocator.free(b);
            try testing.expectEqualStrings(a, b);
        }
        known += (try rareOf(taken)).known_restyles + (try rareOf(made)).known_restyles;
    }
    if (known < 100) std.debug.print("known: {d}\n", .{known});
    try testing.expect(known >= 100);
}

test "random pages with random rules are the same whether what is known is taken or made" {
    try helpers.onFreshThread(pagesAgree);
}

fn themeKnown() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let sheet = ':root { --a: rgb(1, 2, 3) } :root.dark { --a: rgb(200, 100, 50) } .dark .box { padding: 1px }', html = '';
        \\for (let i = 0; i < 500; i++) { sheet += '.k' + i + ' { width: ' + (i + 1) + 'px; color: var(--a) }'; html += '<div class=box><p class=k' + i + '>word</p></div>'; }
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = html;
        \\globalThis.styles = Array.from(document.querySelectorAll('p'), (e) => getComputedStyle(e));
        \\globalThis.turn = () => { document.documentElement.classList.toggle('dark'); for (const style of styles) style.color; };
        \\for (let i = 0; i < 12; i++) turn();
    );
    const rare = try rareOf(page);
    const known = rare.known_restyles;
    try page.run("turn(); turn()");
    // Nearly each that has the color was found by what the last one of its kind came to. (The boxes around them carry the root's properties down.)
    const found = rare.known_restyles - known;
    if (found < 950) std.debug.print("known: {d}\n", .{found});
    try testing.expect(found >= 950);
}

test "a theme of a thousand kinds of elements has a place in the table for each, in both of its states" {
    try helpers.onFreshThread(themeKnown);
}

fn keptMatch() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>.x { transition: opacity 1s } .x.a { color: rgb(1, 2, 3) }</style>' + '<p class=x>word</p>'.repeat(20);
        \\globalThis.all = document.querySelectorAll('p'); globalThis.p = all[7]; document.body.clientHeight;
        \\globalThis.color = () => (document.body.clientHeight, getComputedStyle(p).color);
    );
    const rare = try rareOf(page);
    rare.takes_known = true;
    // What another class makes of them is known.
    try page.run("for (const e of all) if (e !== p) e.classList.add('a'); document.body.clientHeight; for (const e of all) e.classList.remove('a'); document.body.clientHeight");
    // One is given a style attribute over and over, which has its match kept, and loses it; it gets the class, whose style is known, and an attribute again.
    try page.run("for (let i = 1; i < 6; i++) { p.style.marginLeft = i + 'px'; color(); } p.removeAttribute('style'); color()");
    const before = rare.known_restyles;
    try page.run("p.classList.add('a'); if (color() !== 'rgb(1, 2, 3)') throw new Error(color())");
    try testing.expect(rare.known_restyles > before);
    try page.run("p.style.marginLeft = '9px'; if (color() !== 'rgb(1, 2, 3)') throw new Error('kept: ' + color())");
}

test "a style that is known leaves no match behind that was kept of the rules before it" {
    try helpers.onFreshThread(keptMatch);
}

//! An element's language is its own xml:lang or lang attribute, or its parent's language (HTML 3.2.6.2), and every :lang() that was
//! matched looked for the two on the element and on each element above it, comparing names as text: 30 % of a restyle of a page after a
//! real site's (GitHub #1088). A style update keeps the languages of the elements that it is under now, and one element's read the
//! language that it found (selector_matching.zig Languages).
//!
//! The elements whose attributes are looked through are counted in a test build. The first test holds that count for a walk of a whole
//! page and for one element's read. The second compares what random :lang() rules and matches() answer in random trees - with both
//! attributes, under any prefix, on elements of other namespaces and in shadow trees - with a walk in script, as languages come and go
//! and elements move.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn languagesRead() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 60 paragraphs with an element each, eleven elements deep, and eight languages that a rule for every element asks for. No two
    // paragraphs have the same rules: a Debug build matches an element again that takes the answers of another.
    try check(page,
        \\document.documentElement.lang = 'en';
        \\const each = (make) => Array.from({ length: 60 }, (_, i) => make(i)).join('');
        \\document.head.innerHTML = `<style>:lang(ja), :lang(zh), :lang(ko) { widows: 3 } :lang(ar), :lang(he), :lang(fa), :lang(ur) { widows: 4 } :lang(en) { orphans: 5 } .walk * { order: 1 } ${each((i) => `.p${i} { top: ${i}px }`)}</style>`;
        \\document.body.innerHTML = '<div>'.repeat(9) + each((i) => `<p title=x class=p${i}>a <i>b</i></p>`) + '</div>'.repeat(9);
        \\document.body.innerText;
    );
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try check(page, "document.documentElement.className = 'walk'; document.body.innerText; if (getComputedStyle(document.querySelector('i')).orphans !== '5') return 'no language';");
    }
    // Each of the page's elements is looked through for a language of its own, and again by each further walk of the page.
    const elements = 133;
    if (counts.languages_read > 4 * elements) std.debug.print("a restyle of {d} elements: {d} looked through for a language\n", .{ elements, counts.languages_read });
    try testing.expect(counts.languages_read <= 4 * elements);
    try testing.expect(counts.languages_read >= 1);

    // One element's style, read by itself after its class changed to one that a rule names: the walk up from it, once.
    try check(page, "const last = [...document.querySelectorAll('i')].pop(); getComputedStyle(last).orphans; last.className = 'p7';");
    counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try check(page, "const last = [...document.querySelectorAll('i')].pop(); if (getComputedStyle(last).orphans !== '5' || getComputedStyle(last).top !== '7px') return 'no language';");
    }
    const deep = 13;
    if (counts.languages_read > 2 * deep) std.debug.print("one element's read: {d} looked through for a language\n", .{counts.languages_read});
    try testing.expect(counts.languages_read <= 2 * deep);
    try testing.expect(counts.languages_read >= 1);
}

test "an update looks through an element for its language once, and not through those above it" {
    try helpers.onFreshThread(languagesRead);
}

fn pathsLanguages() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // 200 paragraphs of two languages: what a rule for a language says of the first of each, it says of the others.
    try check(page,
        \\document.head.innerHTML = '<style>p:lang(fr) b { color: rgb(200, 0, 0) } b:not(:lang(fr)) { color: rgb(0, 0, 200) }</style>';
        \\document.body.innerHTML = '<div lang=en><p>a <b>x</b></p></div><section xml:lang=de lang=fr><p>b <b>x</b></p></section>'.repeat(100);
        \\document.body.innerText;
    );
    const rare = (dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine).rare orelse return error.NoRareState;
    if (rare.shared_matches < 500 or rare.path_retests != 0) std.debug.print("of 600 elements {d} shared a match, for which {d} rules were asked again\n", .{ rare.shared_matches, rare.path_retests });
    try testing.expect(rare.shared_matches >= 500);
    try testing.expectEqual(@as(usize, 0), rare.path_retests);
    try check(page,
        \\for (const b of document.querySelectorAll('b')) { const want = b.closest('section') ? 'rgb(200, 0, 0)' : 'rgb(0, 0, 200)'; if (getComputedStyle(b).color !== want) return b.parentNode.parentNode.outerHTML; }
        \\// One that comes to another language, and one whose parent does.
        \\const [first, second] = document.querySelectorAll('div b'); first.lang = 'fr'; second.parentNode.lang = 'fr-CA'; document.body.innerText;
        \\if (getComputedStyle(first).color !== 'rgb(0, 0, 0)') return 'its own'; if (getComputedStyle(second).color !== 'rgb(200, 0, 0)') return 'that of its parent';
    );
}

test "elements of one path take what a rule for a language says of the first" {
    try helpers.onFreshThread(pathsLanguages);
}

const random_page =
    \\const XML = 'http://www.w3.org/XML/1998/namespace', SVG = 'http://www.w3.org/2000/svg', HTML = 'http://www.w3.org/1999/xhtml';
    \\const languages = ['en', 'EN-us', 'de-CH', 'de', 'fr', 'zh-Hant-TW', '', 'x-klingon', 'de-Latn-CH-1996'];
    \\const ranges = ['en', 'de', '*-ch', 'de-CH', 'fr', 'zh-TW', '', '*', 'EN', 'de-1996'];
    \\// RFC 4647 3.3.2, extended filtering.
    \\const filters = (language, range) => {
    \\  if (range === '') return language === ''; if (language === '') return false;
    \\  const r = range.toLowerCase().split('-'), t = language.toLowerCase().split('-');
    \\  if (r[0] !== '*' && r[0] !== t[0]) return false;
    \\  let j = 1;
    \\  for (let i = 1; i < r.length;) { if (r[i] === '*') { i++; continue; } if (j >= t.length) return false; if (t[j] === r[i]) { i++; j++; continue; } if (t[j].length === 1) return false; j++; }
    \\  return true;
    \\};
    \\const languageOf = (e) => {
    \\  for (let at = e; at; at = at.parentNode instanceof ShadowRoot ? at.parentNode.host : at.parentElement) {
    \\    const xml = at.getAttributeNS(XML, 'lang'); if (xml !== null) return xml;
    \\    if (at.namespaceURI === HTML || at.namespaceURI === SVG) { const own = at.getAttributeNS(null, 'lang'); if (own !== null) return own; }
    \\  }
    \\  return '';
    \\};
    \\const text = ranges.map((r, i) => `:lang("${r}") { --r${i}: on } i:not(:lang("${r}", "fr"))::before { content: "x"; --n${i}: on }`).join('\n');
    \\ranges.forEach((r, i) => { for (const n of 'rn') CSS.registerProperty({ name: '--' + n + i, syntax: '*', inherits: false }); });
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const root = document.createElement('main'), all = [root];
    \\  const give = (e) => { const value = languages[next(languages.length)]; switch (next(5)) {
    \\    case 0: e.setAttribute('lang', value); break; case 1: e.setAttributeNS(XML, 'xml:lang', value); break; case 2: e.setAttributeNS(XML, 'other:lang', value); break;
    \\    case 3: e.removeAttribute('lang'); break; case 4: e.removeAttributeNS(XML, 'lang'); break; } };
    \\  for (let i = 0; i < 40; i++) {
    \\    const e = next(5) ? document.createElement(['i', 'b', 'p'][next(3)]) : document.createElementNS([SVG, 'urn:other'][next(2)], 'g');
    \\    let under = all[next(all.length)];
    \\    if (under.namespaceURI === HTML && under.localName === 'p' && !next(3)) { const shadow = under.shadowRoot ?? under.attachShadow({ mode: 'open' }); if (!shadow.firstChild) shadow.innerHTML = `<style>${text}</style><slot></slot>`; under = shadow; }
    \\    if (!next(3)) give(e); if (!next(4)) e.setAttribute('data-x' + next(3), 'lang');
    \\    under.append(e); all.push(e);
    \\  }
    \\  document.body.replaceChildren(root);
    \\  const wrong = (when) => {
    \\    if (next(2)) document.body.innerText;
    \\    for (const e of all) {
    \\      const language = languageOf(e), style = getComputedStyle(e), before = e.localName === 'i' ? getComputedStyle(e, '::before') : null;
    \\      for (let i = 0; i < ranges.length; i++) {
    \\        const wanted = filters(language, ranges[i]);
    \\        if (e.matches(`:lang("${ranges[i]}")`) !== wanted) return `${when}: matches ${ranges[i]} is not ${wanted} in "${language}"`;
    \\        if ((style.getPropertyValue('--r' + i) === 'on') !== wanted) return `${when}: the rule for ${ranges[i]} is not ${wanted} in "${language}"`;
    \\        if (before && (before.getPropertyValue('--n' + i) === 'on') === (wanted || filters(language, 'fr'))) return `${when}: the rule for ::before and not ${ranges[i]} is wrong in "${language}"`;
    \\      }
    \\    }
    \\    return '';
    \\  };
    \\  let bad = wrong('at first');
    \\  for (let step = 0; step < 14 && !bad; step++) {
    \\    const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\    if (next(3)) give(e); else if (!e.contains(to) && !to.getRootNode().host?.contains(e) && !e.shadowRoot) { let inside = to; while (inside.getRootNode().host) inside = inside.getRootNode().host; if (!e.contains(inside)) to.append(e); }
    \\    bad = wrong('after step ' + step);
    \\  }
    \\  return bad;
    \\};
    \\document.head.append(Object.assign(document.createElement('style'), { textContent: text }));
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    var source: [192]u8 = undefined;
    const first = own_seeds.first(0x1a46);
    try check(page, try std.fmt.bufPrint(&source, "for (let seed = {d}; seed < {d}; seed++) {{ const bad = random(seed * 7919); if (bad) return 'tree ' + seed + ', ' + bad; }}", .{ first, first + 5 }));
}

test "rules and matches() with random languages answer what a walk up the tree says, as languages change and elements move" {
    try helpers.onFreshThread(randomTrees);
}

fn defaultLanguage() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 60 paragraphs that say no language of their own have the one that a meta element gives the page (HTML 4.2.5.3), which is another after
    // each of these steps, and stays when the element goes.
    try check(page,
        \\document.head.innerHTML = '<style>p:lang(fr) { color: rgb(1, 2, 3) } p:lang(de) b { order: 4 } b:not(:lang(fr), :lang(de)) { color: rgb(7, 8, 9) }</style>';
        \\const add = () => document.body.append(Object.assign(document.createElement('p'), { innerHTML: 'a <b>x</b>' })), meta = (content) => { const e = document.createElement('meta'); e.httpEquiv = 'content-language'; e.content = content; document.head.append(e); return e; };
        \\for (let i = 0; i < 60; i++) add();
        \\const look = (when, p, order, b) => { add(); if (when.length % 2) document.body.innerText; for (const each of document.querySelectorAll('p')) { const got = [getComputedStyle(each).color, getComputedStyle(each.lastChild).order, getComputedStyle(each.lastChild).color].join(); if (got !== [`rgb(${p})`, order, `rgb(${b})`].join()) throw new Error(`${when}: ${got}`); } };
        \\look('no language', '0, 0, 0', 0, '7, 8, 9');
        \\const first = meta('fr'); look('a meta element with French', '1, 2, 3', 0, '1, 2, 3');
        \\first.content = 'de'; look('its attribute says German', '0, 0, 0', 4, '0, 0, 0');
        \\first.setAttribute('content', 'it'); look('and Italian', '0, 0, 0', 0, '7, 8, 9');
        \\first.content = 'fr-CA'; look('and French', '1, 2, 3', 0, '1, 2, 3');
        \\first.remove(); look('the element goes', '1, 2, 3', 0, '1, 2, 3');
        \\meta('de-CH'); look('another one comes', '0, 0, 0', 4, '0, 0, 0');
    );
}

test "a page's language that a meta element gives is that of the styles which are there" {
    try helpers.onFreshThread(defaultLanguage);
}

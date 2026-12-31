//! GitHub #2032: a style element that is taken out and put in again has another sheet, of the
//! same text.
//!
//! What the server of a site sends of its components has a style element beside
//! each; as the script of the page starts it moves them all into the head, in the
//! order that they had. No rule says anything else after that, and every style of
//! the document was made anew. Where some change their order, an element's style can
//! be another only if it matches a rule of one that moved.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#documentorshadowroot-document-or-shadow-root-css-style-sheets
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many styles (elements and pseudo-elements) `source` resolved.
fn resolutionsDuring(page: helpers.Page, source: []const u8) !u64 {
    const realm = page.browser.current_context.?.document_instance.?.ctx;
    const before = dom.animations.effect_stack.nextStyleSerial(realm);
    if (before == 0) return error.NoStyleSerialCounter;
    try page.run(source);
    return dom.animations.effect_stack.nextStyleSerial(realm) - before - 1;
}

fn expectAtMost(page: helpers.Page, what: []const u8, source: []const u8, most: u64) !void {
    const count = try resolutionsDuring(page, source);
    if (count > most) std.debug.print("{s} resolved {d} styles (at most {d} expected)\n", .{ what, count, most });
    try std.testing.expect(count <= most);
}

/// 200 components with a style element beside each of the first twenty, and one of those that says something of the root.
fn openPage() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { color: rgb(1, 2, 3) }</style>';
        \\globalThis.$ = (id) => document.getElementById(id);
        \\globalThis.colorOf = (e) => getComputedStyle(e).color;
        \\let html = '<style class="its">:root { --space: 4px; font-family: serif } .c0 { margin: 1px }</style>';
        \\for (let i = 0; i < 200; i++) {
        \\  if (i < 20) html += '<style class="its">.c' + i + ' { color: rgb(9, 9, ' + i + ') } .c' + i + ' p { padding: var(--space) }</style>';
        \\  html += '<div class="c' + i + '"><p>one <b>two</b></p></div>';
        \\}
        \\document.body.innerHTML = html;
        \\document.body.clientHeight;
        \\if (colorOf(document.querySelector('.c7')) !== 'rgb(9, 9, 7)') throw new Error('.c7: ' + colorOf(document.querySelector('.c7')));
    );
    return page;
}

fn movedInTheirOrder() !void {
    const page = try openPage();
    defer page.close();
    try expectAtMost(page, "style elements moved into the head", "for (const style of document.querySelectorAll('style.its')) document.head.appendChild(style); document.body.clientHeight;", 60);
    try page.run(
        \\if (document.styleSheets.length !== 22) throw new Error(document.styleSheets.length + ' sheets');
        \\if (colorOf(document.querySelector('.c7')) !== 'rgb(9, 9, 7)') throw new Error('.c7: ' + colorOf(document.querySelector('.c7')));
        \\if (getComputedStyle(document.querySelector('.c7 p')).paddingLeft !== '4px') throw new Error('padding: ' + getComputedStyle(document.querySelector('.c7 p')).paddingLeft);
    );
    try expectAtMost(page, "one that is taken out and put in again", "const one = document.querySelectorAll('style.its')[4], next = one.nextSibling; one.remove(); document.head.insertBefore(one, next); document.body.clientHeight;", 0);
    try expectAtMost(page, "another element of the same text in its place", "const old = document.querySelectorAll('style.its')[5], copy = old.cloneNode(true); old.replaceWith(copy); document.body.clientHeight;", 0);
    // The one that says something of the root stays, and what is put before it moves: what its rules name, one component and the paragraphs, and not the 600 elements.
    try expectAtMost(page, "one that is put before the others", "document.head.prepend(document.querySelectorAll('style.its')[9]); document.body.clientHeight;", 210);
    // What it says now is found, wherever the element is.
    try page.run(
        \\const last = document.querySelectorAll('style.its')[20];
        \\last.remove(); last.textContent = '.c3 { color: rgb(8, 8, 8) }'; document.head.append(last);
        \\if (colorOf(document.querySelector('.c3')) !== 'rgb(8, 8, 8)') throw new Error('.c3: ' + colorOf(document.querySelector('.c3')));
        \\last.remove();
        \\if (colorOf(document.querySelector('.c3')) !== 'rgb(9, 9, 3)') throw new Error('.c3 without it: ' + colorOf(document.querySelector('.c3')));
    );
}

test "style elements that are moved in their order make no style of the page anew" {
    try helpers.onFreshThread(movedInTheirOrder);
}

fn movedInAShadowTree() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // A shadow tree's registrations are the document's too (css-properties-values-api-1 "Why Registration Is Not Scoped"): the last one of a name counts.
    try page.run(
        \\const host = document.createElement('div'); document.body.append(host); const root = host.attachShadow({ mode: 'open' });
        \\const said = (size) => `<style>@property --v { syntax: '<length>'; inherits: false; initial-value: ${size}px }</style>`;
        \\root.innerHTML = said(6) + said(7) + '<p></p>';
        \\const is = (want, when) => { const got = getComputedStyle(document.documentElement).getPropertyValue('--v'); if (got !== want) throw new Error(`${got} for ${want} ${when}`); };
        \\is('7px', 'at first'); root.moveBefore(root.firstChild, root.lastChild); is('6px', 'after a move'); root.insertBefore(root.firstChild, root.lastChild); is('7px', 'after one that takes it out');
        \\const six = new CSSStyleSheet(), seven = new CSSStyleSheet(); six.replaceSync(said(6).slice(7, -8)); seven.replaceSync(said(7).slice(7, -8)); root.innerHTML = '<p></p>';
        \\root.adoptedStyleSheets = [six, seven]; is('7px', 'of two that are adopted'); root.adoptedStyleSheets = [seven, six]; is('6px', 'of the two turned round'); root.adoptedStyleSheets = [seven, six, seven]; is('7px', 'of one that is there twice');
        \\root.adoptedStyleSheets = [six, seven, seven, six]; is('6px', 'of both twice');
    );
}

test "sheets of a shadow tree that change their order say what they say to the document in the new one" {
    try helpers.onFreshThread(movedInAShadowTree);
}

/// GitHub #2158: `@scope` with no prelude is about the parent of the style element that it is in (CSS Cascading 6, 3.5.4), so what it styles goes with the element's
/// place, though its text and its place among the sheets are the same.
fn scopedByItsPlace() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.trial = (where, tree, box) => {
        \\  tree.innerHTML = '<div id=a><p></p></div><div id=b><p></p></div>';
        \\  const [a, b] = tree.children, s = document.createElement('style'), wrong = [];
        \\  s.textContent = '@scope { :scope { background-color: rgb(0, 0, 255) } p { margin-top: 3px } }';
        \\  const blue = (e) => getComputedStyle(e).backgroundColor === 'rgb(0, 0, 255)', near = (e) => getComputedStyle(e.querySelector('p')).marginTop === '3px';
        \\  const is = (want, when) => { const got = [blue(box) && 'box', blue(a) && 'a', blue(b) && 'b', near(a) && 'pa', near(b) && 'pb'].filter((x) => x).join(' '); if (got !== want) wrong.push(`${when}: ${got || 'nothing'} for ${want || 'nothing'}`); };
        \\  is('', 'at first'); a.append(s); is('a pa', 'put into a'); b.append(s); is('b pb', 'then into b'); a.append(s); is('a pa', 'and back');
        \\  b.moveBefore(s, null); is('b pb', 'moved to b'); a.moveBefore(s, null); is('a pa', 'moved back'); a.prepend(s); is('a pa', 'to the front of a');
        \\  tree.append(s); is('box pa pb', 'beside the two'); b.append(s); is('b pb', 'into b again'); tree.moveBefore(s, null); is('box pa pb', 'moved beside the two'); a.moveBefore(s, null); is('a pa', 'moved into a');
        \\  const copy = s.cloneNode(true); s.remove(); b.append(copy); is('b pb', 'a copy of it in b'); b.append(s); a.append(copy); is('a b pa pb', 'one in each'); b.append(copy); a.append(s); is('a b pa pb', 'the two changed over');
        \\  copy.remove(); is('a pa', 'without the copy'); s.remove(); is('', 'without both');
        \\  if (wrong.length) throw new Error(where + ' - ' + wrong.join('; ')); };
        \\document.head.innerHTML = '<style>p { padding: 1px }</style>'; document.body.innerHTML = '<div id=box></div><div id=host></div>';
    );
    try page.run("trial('in the document', document.getElementById('box'), document.getElementById('box'));");
    try page.run("const host = document.getElementById('host'); trial('in a shadow tree', host.attachShadow({ mode: 'open' }), host);");
    // Where it stands among what is beside it says nothing: the one style is that of the element that was moved.
    try page.run("const box = document.getElementById('box'); box.innerHTML = '<style>@scope { p { margin-top: 3px } }</style>' + '<p></p>'.repeat(100); document.body.clientHeight;");
    try expectAtMost(page, "one that is put elsewhere in its parent", "const s = document.querySelector('#box style'); s.parentNode.append(s); document.body.clientHeight;", 1);
}

test "a style element whose rules are scoped to its parent styles where it stands, however it came there" {
    try helpers.onFreshThread(scopedByItsPlace);
}

/// In the first of two frames `step()` moves, copies, replaces, writes to, turns off or takes out style elements, in the head, in the body, in elements of the page and in a shadow tree, and
/// reads a style now and then. `holds()` has a copy of its whole document put into the second frame, and compares every style. The texts are few, so that many
/// sheets have the same.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const frame = () => { const f = document.createElement('iframe'); f.style.width = '600px'; document.body.append(f); return f.contentWindow; };
    \\const own = frame(), other = frame(), doc = own.document, classes = ['a', 'b', 'c', 'd'];
    \\const value = () => one([() => `color: rgb(${next(9)}, 0, 0)`, () => `padding: ${next(9)}px`, () => `--v: ${next(9)}px`, 'margin-left: var(--v)', () => `font-size: ${10 + next(5)}px`, () => `background-color: rgb(0, ${next(9)}, 0)`, () => `color: rgb(0, 0, ${next(9)}) !important`,
    \\  () => `animation: ${one(['k', 'l'])} 1s paused`, () => `container: ${one(['one', 'two', 'one two'])} / inline-size`, 'position-try-fallbacks: --p, --q', 'color: inherit', 'padding: revert-layer']);
    \\const say = () => { const v = value(); return typeof v === 'function' ? v() : v; };
    \\const rule = (inside) => `${one(inside ? [':host', '::slotted(.a)', '.a', '.b'] : [':root', 'body > .a', '.a', '.b', '.c', '.a .b', '.b::before', '.c + .a', '.d', '.d', '*'])} { ${say()}; ${say()}; content: 'x' }`;
    \\const text = (inside) => { const rules = Array.from({ length: 1 + next(3) }, () => rule(inside)).join('\n');
    \\  return one([rules, rules, rules, rules, rules, () => `@layer ${one(['one', 'two'])} { ${rules} }`, () => `@layer two, one; ${rules}`, () => `@media (min-width: ${one([100, 5000])}px) { ${rules} }`, () => `@keyframes ${one(['k', 'l'])} { from { opacity: 0.${1 + next(8)} } } ${rules}`,
    \\    () => `@property --v { syntax: '<length>'; inherits: ${one(['true', 'false'])}; initial-value: ${next(9)}px } ${rules}`, () => `@scope (.a) { ${rules} }`, () => `@scope { ${rules} }`, () => `@scope { :scope { ${say()} } ${rules} }`,
    \\    () => `@container ${one(['one', 'two', ''])} (min-width: ${one([50, 5000])}px) { ${rules} }`, () => `@position-try ${one(['--p', '--q'])} { left: ${next(9)}px; margin-left: ${next(9)}px } ${rules}`]); };
    \\const made = (inside) => { const t = text(inside); return typeof t === 'function' ? t() : t; };
    \\const texts = Array.from({ length: 9 }, () => made(false)), inner = Array.from({ length: 5 }, () => made(true)), textOf = (e) => next(3) ? one(e.getRootNode() === doc ? texts : inner) : made(e.getRootNode() !== doc);
    \\const tree = (d) => { const e = doc.createElement(one(['div', 'p', 'b'])); if (next(4)) e.className = one(classes); for (let k = d ? 1 + next(3) : 0; k > 0; k--) e.append(tree(d - 1)); return e; };
    \\for (let k = 0; k < 5; k++) doc.body.append(tree(2)); const host = doc.createElement('div'); host.className = 'a'; host.append(tree(1)); doc.body.append(host);
    \\const root = host.attachShadow({ mode: 'open', clonable: true }); root.append(tree(2), doc.createElement('slot'));
    \\const style = (at, inside) => { const s = doc.createElement('style'); s.textContent = one(inside ? inner : texts); at.append(s); }; for (let k = 0; k < 8; k++) style(next(4) ? doc.head : doc.body, false); for (let k = 0; k < 4; k++) style(root, true);
    \\const all = (of) => { const found = []; const walk = (e) => { if (e.localName !== 'style') found.push(e); if (e.shadowRoot) for (const c of e.shadowRoot.children) walk(c); for (const c of e.children) walk(c); }; walk(of.documentElement); return found; };
    \\const read = (view) => all(view.document).map((e) => { const s = view.getComputedStyle(e), b = view.getComputedStyle(e, '::before'); return [e.localName + '.' + e.className, ...['color', 'paddingTop', 'marginLeft', 'fontSize', 'backgroundColor', 'opacity', 'containerName', 'left'].map((p) => s[p]), s.getPropertyValue('--v'), b.color, b.marginLeft, b.content].join(); });
    \\const look = () => { const how = next(4), of = how === 0 ? one(all(doc)) : null; if (quiet) return; switch (how) { case 0: own.getComputedStyle(of).color; break; case 1: doc.body.offsetHeight; break; case 2: read(own); break; } };
    \\globalThis.quiet = false; globalThis.last = []; globalThis.step = () => { last = []; for (let k = 1 + next(4); k > 0; k--) { const inside = !next(3), tree = inside ? root : doc, styles = [...tree.querySelectorAll('style')], s = one(styles), to = one(styles), home = !next(3) ? one([...tree.querySelectorAll('div, b'), inside ? root : doc.body]) : inside ? root : next(3) ? doc.head : doc.body, what = next(10);
    \\  switch (what) { case 0: home.append(s); break; case 1: if (s !== to) to.before(s); break; case 2: to.parentNode.moveBefore(s, to); break; case 3: to.before(s.cloneNode(true)); if (styles.length > 9) to.remove(); break;
    \\    case 4: { const at = s.nextSibling, from = s.parentNode; s.remove(); from.insertBefore(s, at); break; } case 5: s.replaceWith(s.cloneNode(true)); break; case 6: s.textContent = textOf(s); break; case 7: for (const each of styles) home.append(each); break;
    \\    case 8: if (next(3)) { const at = s.nextSibling, from = s.parentNode; s.remove(); s.textContent = textOf(to); from.insertBefore(s, at); } else if (styles.length > 3) s.remove(); break;
    \\    case 9: if (s.sheet.cssRules.length && next(2)) s.sheet.deleteRule(0), s.textContent = [...s.sheet.cssRules].map((r) => r.cssText).join('\n'); else if (s.hasAttribute('media')) s.removeAttribute('media'); else s.media = 'print'; break; }
    \\  last.push(what + (inside ? ' inside' : '')); look(); } };
    \\globalThis.readAll = () => { read(own); };
    \\globalThis.holds = () => { const kept = read(own), copy = doc.documentElement.cloneNode(true), to = other.document; to.replaceChild(copy, to.documentElement); const anew = read(other);
    \\  if (kept.length !== anew.length) return `${kept.length} elements, and ${anew.length} in the copy`; const at = kept.findIndex((k, i) => k !== anew[i]); return at < 0 ? 'ok' : `${at}: ${kept[at]} FOR ${anew[at]} after ${last.join(' and ')} IN ${doc.documentElement.outerHTML.slice(0, 4000)} WITH ${root.innerHTML.slice(0, 2000)}`; };
    \\read(own); }
;

/// What is read of the page by the changes before the first one after which it is compared.
const Before = enum {
    /// A style or a size now and then, from ten changes before it on. Those before them are the same ones, and nothing is read.
    ten,
    /// Every style, after each, as where it is compared.
    all,
};

/// A page's changes up to the one `to`, and from `from` on every style compared with the copy's after each.
fn asInACopy(seed: u31, from: usize, to: usize, before: Before) !void {
    const a = std.testing.allocator;
    errdefer std.debug.print("a random page of seed {d}\n", .{seed});
    const page = try helpers.Page.open();
    defer page.close();
    var number: [16]u8 = undefined;
    const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer a.free(script);
    try page.run(script);
    for (0..to) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run(if (before == .ten and round + 10 < from) "quiet = true; step(); quiet = false;" else "step();");
        if (round < from) {
            if (before == .all) try page.run("readAll();");
            continue;
        }
        const said = try page.evaluate("holds()");
        defer a.free(said);
        try std.testing.expectEqualStrings("ok", said);
    }
}

/// Four pages a run, each another one, of sixty changes. Together they took most of the 300 s that a test has on a busy machine (GitHub #2202), so a third of the
/// comparisons of one page is a test. (A run gives each of its tests the same seed.)
fn part(comptime which: usize, comptime third: usize) fn () anyerror!void {
    return struct {
        fn run() !void {
            var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x20320);
            for (0..which) |_| _ = prng.random().int(u31);
            try asInACopy(prng.random().int(u31) | 1, third * 20, (third + 1) * 20, .ten);
        }
    }.run;
}

/// One where a `.d` in an `@scope (.a)` got the rules of a `.d` out of it, after 48 changes: nothing else in the page named the class `a` then (GitHub #2266; as a
/// small page in sites2_scoped_rules_test.zig).
fn scopeOfOne() !void {
    try asInACopy(633594299, 44, 50, .all);
}

test "on the first random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its first twenty changes" {
    try helpers.onFreshThread(part(0, 0));
}

test "on the first random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its second twenty changes" {
    try helpers.onFreshThread(part(0, 1));
}

test "on the first random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its last twenty changes" {
    try helpers.onFreshThread(part(0, 2));
}

test "on the second random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its first twenty changes" {
    try helpers.onFreshThread(part(1, 0));
}

test "on the second random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its second twenty changes" {
    try helpers.onFreshThread(part(1, 1));
}

test "on the second random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its last twenty changes" {
    try helpers.onFreshThread(part(1, 2));
}

test "on the third random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its first twenty changes" {
    try helpers.onFreshThread(part(2, 0));
}

test "on the third random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its second twenty changes" {
    try helpers.onFreshThread(part(2, 1));
}

test "on the third random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its last twenty changes" {
    try helpers.onFreshThread(part(2, 2));
}

test "on the fourth random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its first twenty changes" {
    try helpers.onFreshThread(part(3, 0));
}

test "on the fourth random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its second twenty changes" {
    try helpers.onFreshThread(part(3, 1));
}

test "on the fourth random page whose style elements are moved, copied and written to every style is the one that a copy of the page has, after each of its last twenty changes" {
    try helpers.onFreshThread(part(3, 2));
}

test "the page on which an element in a scope had the rules of one that is out of it" {
    try helpers.onFreshThread(scopeOfOne);
}

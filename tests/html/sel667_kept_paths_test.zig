//! What matches an element hangs on what the rules can tell of it and of what is above it: on its path (style/match_sharing.zig), but for
//! the rules that ask for more. The answers of a path were a walk's, and gone after it. So a menu that opened, a row put into a list or a
//! theme that was changed back had each of its elements matched in full, 25,000 instructions on a code host's page, where one like it had
//! been matched a moment before. The document keeps them now, for as long as its rules are the same ones (GitHub #1086).
//!
//! A path is found from the document down, so for one element the paths of all that is above it are looked for: that is worth it where a
//! dozen rules are matched for an element, as on public pages, and not where three are.
//!
//! The first two tests count the elements that take the answers of an earlier one in a Debug build: after small changes, in a page whose
//! rules change, and in one with few rules. The third has more paths than are kept. The last changes random trees between small reads and
//! holds what the rules set against matches(): the names of classes, attributes and elements come and go there, and a collection gives
//! their numbers to others. A Debug build also matches each such element in full.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn rareOf(page: helpers.Page) !*dom.style.engine.StyleEngine.Rare {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.rare orelse error.NoRareState;
}

fn sharedMatches(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return rare.shared_matches;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

/// `source`, in which `least` elements at the least take an earlier one's answers, and `most` at the most.
fn shares(page: helpers.Page, source: []const u8, least: usize, most: usize) !void {
    const before = try sharedMatches(page);
    try check(page, source);
    const count = try sharedMatches(page) - before;
    if (count < least or count > most) std.debug.print("{s}\n{d} elements take an earlier one's answers\n", .{ source, count });
    try testing.expect(count >= least and count <= most);
}

fn smallChanges() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\const more = Array.from({ length: 30 }, (_, i) => `.list .row, .list b, .list i, nav a { padding-left: ${i}px }`).join(' ');
        \\document.head.innerHTML = `<style id=rules>.list .row { color: rgb(1, 2, 3) } .row.on { color: rgb(4, 5, 6) } .row > b { order: 1 } .on > b { order: 2 } .dark .row { order: 3 } nav a { order: 4 } ${more}</style>`;
        \\globalThis.item = (i) => { const row = document.createElement('p'); row.className = 'row'; row.id = 'row' + i; row.innerHTML = '<b>x</b><i>y</i>'; return row; };
        \\document.body.innerHTML = '<nav>' + '<a>x</a>'.repeat(40) + '</nav><div class=list></div>'; globalThis.list = document.querySelector('.list');
        \\for (let i = 0; i < 40; i++) list.append(item(i));
        \\document.body.innerText;
        \\globalThis.read = (row, color, order) => { const got = [getComputedStyle(row).color, getComputedStyle(row.firstChild).order]; if (got[0] !== `rgb(${color})` || got[1] !== order) throw new Error(got.join()); };
    );
    // The first of a kind is matched, with what is in it; each one after it takes that.
    try shares(page, "for (let i = 0; i < 20; i++) { const row = list.children[i]; row.className = 'row on'; read(row, '4, 5, 6', '2'); }", 36, 40);
    try shares(page, "for (let i = 0; i < 20; i++) { const row = list.children[i]; row.className = 'row'; read(row, '1, 2, 3', '1'); }", 40, 40);
    // A row that comes, before the others or behind them.
    try shares(page, "for (let i = 0; i < 20; i++) { const row = item('new' + i); if (i % 2) list.append(row); else list.prepend(row); read(row, '1, 2, 3', '1'); }", 40, 40);
    // The other theme, and the first one again: a rule names each of the 60 rows below it.
    try check(page, "document.documentElement.className = 'dark'; document.body.innerText; if (getComputedStyle(list.firstChild).order !== '3') return 'dark';");
    try shares(page, "document.documentElement.className = ''; document.body.innerText; if (getComputedStyle(list.firstChild).order !== '0') return 'light';", 60, 64);
    try shares(page, "document.documentElement.className = 'dark'; document.body.innerText; if (getComputedStyle(list.firstChild).order !== '3') return 'dark';", 60, 64);
    // Another rule: what was kept is of the rules before it.
    try check(page, "document.documentElement.className = ''; rules.sheet.insertRule('.row { color: rgb(7, 8, 9) !important }', 0); for (const row of list.children) read(row, '7, 8, 9', '1');");
    try shares(page, "list.append(item('last')); read(list.lastChild, '7, 8, 9', '1');", 2, 2);
    try check(page, "rules.sheet.deleteRule(0); for (const row of list.children) read(row, '1, 2, 3', '1'); rules.sheet.cssRules[0].style.color = 'rgb(3, 2, 1)'; for (const row of list.children) read(row, '3, 2, 1', '1');");
    try check(page, "rules.sheet.disabled = true; for (const row of list.children) read(row, '0, 0, 0', '0'); rules.sheet.disabled = false; for (const row of list.children) read(row, '3, 2, 1', '1');");
}

test "an element that comes or changes takes the answers of one like it, for as long as the rules are the same" {
    try helpers.onFreshThread(smallChanges);
}

fn fewRules() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\document.head.innerHTML = '<style>.row { color: rgb(1, 2, 3) } .row.on { color: rgb(4, 5, 6) } .on > b { order: 2 }</style>';
        \\document.body.innerHTML = '<main><section><ul>' + '<li class=row><b>x</b></li>'.repeat(60) + '</ul></section></main>'; globalThis.list = document.querySelector('ul');
        \\document.body.innerText;
    );
    // One read after each change, and a restyle of two elements: but for the first ones, each takes what came of that of the row before
    // (restyle_memo.zig, GitHub #1983), and no rules' answers. (A walk of the whole page has its 60 rows share.)
    (try rareOf(page)).takes_known = true;
    try shares(page, "for (const row of list.children) { row.className = 'row on'; if (getComputedStyle(row).color !== 'rgb(4, 5, 6)') return 'on'; }", 0, 4);
    try check(page, "document.body.innerText;");
    try shares(page, "for (const row of list.children) { row.className = 'row'; document.body.innerText; if (getComputedStyle(row.firstChild).order !== '0') return 'off'; }", 0, 4);
    // A script that goes on from one to the next with nothing changed has a walk's reader (sel667_script_reads_test.zig), and shares.
    try shares(page, "document.documentElement.style.color = 'red'; list.className = 'other'; for (const row of list.children) if (getComputedStyle(row.firstChild).order !== '0') return 'each';", 0, 120);
}

test "one element in a page with few rules takes no other's answers, but what came of the one before it" {
    try helpers.onFreshThread(fewRules);
}

fn manyPaths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 100 parents that the rules tell apart, with 100 children each that they do: 10,000 paths, more than are kept.
    try check(page,
        \\let sheet = '.far .child { order: 200 }'; for (let i = 0; i < 100; i++) sheet += ` .p${i} { flex-grow: ${i} } .c${i} { order: ${i} } .p${i} > .c7 { order: ${100 + i} }`;
        \\document.head.innerHTML = '<style>' + sheet + '</style>';
        \\document.body.innerHTML = Array.from({ length: 100 }, (_, i) => `<div class=p${i}>` + Array.from({ length: 100 }, (_, j) => `<i class=c${j}></i>`).join('') + '</div>').join('');
        \\globalThis.wrong = (when) => { document.body.innerText; for (let n = 0; n < 10000; n += 97) { const parent = document.body.children[Math.floor(n / 100)], child = parent.children[n % 100], own = +child.className.slice(1), of = parent.className.slice(1);
        \\  const got = getComputedStyle(child).order + ' ' + getComputedStyle(parent).flexGrow, wanted = (own === 7 ? 100 + +of : own) + ' ' + of; if (got !== wanted) throw new Error(`${when}, ${n}: ${got}, not ${wanted}`); } };
        \\wrong('at first'); for (const [i, parent] of [...document.body.children].entries()) parent.className = 'p' + (99 - i); wrong('turned');
        \\for (const [i, parent] of [...document.body.children].entries()) parent.className = 'p' + i; wrong('turned back');
    );
}

test "a page with more paths than are kept has the styles that its rules give it" {
    try helpers.onFreshThread(manyPaths);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  // Names that the rules have, some of which are on no element for a while, and names that are the page's own.
    \\  const pool = Array.from({ length: 24 }, (_, i) => 'n' + i + '-' + seed); let fresh = 0;
    \\  const name = () => next(3) ? pool[next(24)] : 'own' + seed + '-' + fresh++;
    \\  const compound = () => ['.' + pool[next(24)], '#' + pool[next(24)], pool[next(24)] + '-x', `[data-${pool[next(24)]}]`, `[data-${pool[next(24)]}="${pool[next(24)]}"]`, '.' + pool[next(24)] + ':not(.' + pool[next(24)] + ')', `:is(.${pool[next(24)]}, .${pool[next(24)]})`][next(7)];
    \\  const selector = () => { let s = compound(); for (let i = next(3); i > 0; i--) s += [' ', ' > '][next(2)] + compound(); return s; };
    \\  const selectors = Array.from({ length: 60 }, selector), text = (s, k) => `${s} { --r${k}: on }`;
    \\  const sheet = document.createElement('style'), root = document.createElement('main'); sheet.textContent = selectors.map(text).join('\n');
    \\  const dress = (e) => { e.className = Array.from({ length: next(4) }, name).join(' '); if (next(3)) e.removeAttribute('id'); else e.id = name(); for (const a of [...e.attributes]) if (a.name.startsWith('data-')) e.removeAttribute(a.name); if (next(2)) e.setAttribute('data-' + name(), name()); };
    \\  const make = () => { const e = document.createElement(next(2) ? 'div' : name() + '-x'); dress(e); return e; };
    \\  let all = [root]; for (let i = 0; i < 40; i++) { const e = make(); all[Math.max(0, all.length - 1 - next(5))].append(e); all.push(e); }
    \\  document.body.replaceChildren(sheet, root);
    \\  const wrong = (e, when) => { const style = getComputedStyle(e); for (let k = 0; k < selectors.length; k++) { const wanted = e.matches(selectors[k]); if ((style.getPropertyValue('--r' + k) === 'on') !== wanted) return `${when}: ${selectors[k]} is not ${wanted} of ${e.outerHTML.slice(0, 80)}`; } return ''; };
    \\  for (let step = 0; step < 60; step++) {
    \\    const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\    switch (next(8)) {
    \\      case 0: case 1: dress(e); break;
    \\      case 2: { const n = make(); to.append(n); all.push(n); break; }
    \\      case 3: { const copy = e.cloneNode(true); to.append(copy); all.push(copy, ...copy.querySelectorAll('*')); break; }
    \\      case 4: if (!e.contains(to)) to.prepend(e); break;
    \\      case 5: if (all.length > 20) { e.remove(); all = [root, ...root.querySelectorAll('*')]; } break;
    \\      case 6: { const k = next(60); selectors[k] = selector(); sheet.sheet.deleteRule(k); sheet.sheet.insertRule(text(selectors[k], k), k); break; }
    \\      case 7: if (step % 3 === 0) globalThis.collectNow?.(); break;
    \\    }
    \\    if (all.length > 90) { while (all.length > 40) { const last = all[all.length - 1]; last.remove(); all = [root, ...root.querySelectorAll('*')]; } }
    \\    for (let reads = 1 + next(4); reads > 0; reads--) { const bad = wrong(all[next(all.length)], 'step ' + step); if (bad) return bad; }
    \\    if (next(10) === 0) { document.body.innerText; for (const e of all) { const bad = wrong(e, 'all ' + step); if (bad) return bad; } }
    \\  }
    \\  return '';
    \\};
    \\for (let k = 0; k < 60; k++) CSS.registerProperty({ name: '--r' + k, syntax: '*', inherits: false });
;

fn randomReads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    try check(page, "for (let seed = 1; seed <= 30; seed++) { const bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }");
}

test "elements whose names come and go have the rules that match, whatever was kept of the ones before" {
    try helpers.onFreshThread(randomReads);
}

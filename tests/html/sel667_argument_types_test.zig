//! A rule whose subject is a list of types, `.prose :is(ul, ol)` or `:where(h1, h2, h3)`, had no one key to be filed under, and was a
//! candidate of every element. The user agent's own sheet has three such rules, so every element of every page was matched with three lists
//! of types; a public manual's sheet has a hundred (GitHub #1086). An element has one type, so such a rule can stand in the bucket of each of
//! them and be met once (style/sheet.zig argumentTypes); Stylo files a rule under each argument's key whatever its kind is
//! (selector_map.rs, specific_bucket_for).
//!
//! The first test counts the candidates of elements of other types in a Debug build. The second compares random lists, in one another,
//! beside other parts of a compound and with ::before, with what matches() says.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const rules_in_one_read = @import("rules_in_one_read.zig");

fn candidates(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return rare.candidate_rules;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn otherTypes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\// (The first walk of a page's styles makes what counts.)
        \\document.body.innerText;
        \\let sheet = '';
        \\for (let i = 0; i < 25; i++) sheet += `.no${i} :is(ul, ol, dl) { order: 1 } :where(h1, h2:hover, main h3.x) { order: 2 } :is(:is(em, cite), q):not(.a) { order: 3 } :is(ins, del)::before { content: "x"; order: 4 }`;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = '<span></span>'.repeat(30) + '<ul></ul><h1></h1><cite></cite><ins></ins>';
        \\getComputedStyle(document.body).order;
    );
    const before = try candidates(page);
    try check(page, "for (const e of document.querySelectorAll('span')) if (getComputedStyle(e).order !== '0') return 'a span has a rule';");
    // Nothing on the page is for a <span>: neither the sheet's hundred rules, nor the user agent's lists of types.
    const looked = try candidates(page) - before;
    if (looked != 0) std.debug.print("30 elements that no rule is for: {d} candidates\n", .{looked});
    try testing.expectEqual(@as(usize, 0), looked);
    try check(page, "const got = ['ul', 'h1', 'cite', 'ins'].map((s) => getComputedStyle(document.querySelector(s)).order + getComputedStyle(document.querySelector(s), '::before').order).join(); if (got !== '00,20,30,04') return got;");
}

test "a rule for a list of types is no candidate of an element of another type" {
    try helpers.onFreshThread(otherTypes);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const types = ['i', 'b', 'u', 'p', 'q', 'em', 'svg|g', 'LINEARGRADIENT', '*|i'], names = ['a', 'b', 'c'];
    \\  const argument = (depth) => { const t = types[next(9)]; switch (next(depth > 2 ? 3 : 7)) { case 0: case 1: return t; case 2: return t + '.' + names[next(3)]; case 3: return list(depth + 1); case 4: return '.' + names[next(3)] + ' ' + t; case 5: return t + list(depth + 1); case 6: return next(3) ? t : '.' + names[next(3)]; } };
    \\  const list = (depth) => `:${next(2) ? 'is' : 'where'}(${Array.from({ length: 1 + next(4) }, () => argument(depth)).join(', ')})`;
    \\  const selectors = Array.from({ length: 50 }, () => { let s = list(0); if (!next(3)) s += '.' + names[next(3)]; if (!next(4)) s += ':not(:first-child)'; if (!next(4)) s += list(1); if (next(2)) s = '.' + names[next(3)] + [' ', ' > '][next(2)] + s; return s; });
    \\  const sheet = document.createElement('style');
    \\  sheet.textContent = '@namespace svg url(http://www.w3.org/2000/svg);\n' + selectors.map((s, k) => `${s} { --r${k}: ${k} } ${s}::before { content: "x"; --r${k}: ${k} }`).join('\n') + allRules(50).replace('*, *::before', '*|*, *|*::before');
    \\  const root = document.createElement('main'), all = [root], make = { g: 1, linearGradient: 1 };
    \\  for (let i = 0; i < 40; i++) { const t = ['i', 'b', 'u', 'p', 'q', 'em', 'g', 'linearGradient', 'span'][next(9)]; const e = make[t] ? document.createElementNS('http://www.w3.org/2000/svg', t) : document.createElement(t); if (next(2)) e.setAttribute('class', names[next(3)]); all[Math.max(0, all.length - 1 - next(5))].append(e); all.push(e); }
    \\  document.body.replaceChildren(sheet, root);
    \\  // matches() knows no prefix: the page's own names in their place.
    \\  const asked = selectors.map((s) => s.replaceAll('svg|g', 'g:not(i)'));
    \\  for (const e of all) { const has = rulesOf(getComputedStyle(e)), before = rulesOf(getComputedStyle(e, '::before'));
    \\    for (let k = 0; k < 50; k++) { const wanted = e.matches(asked[k]); for (const [what, s] of [['', has], ['::before', before]]) if (s.has(k) !== wanted) return `${selectors[k]}${what} on <${e.localName} class="${e.getAttribute('class')}"> is not ${wanted}`; } }
    \\  return '';
    \\};
    \\tellRules(50);
;

fn randomLists() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rules_in_one_read.script ++ "\n" ++ random_page);
    try check(page, "for (let seed = 1; seed <= 24; seed++) { const bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }");
}

test "rules for random lists of types match what matches() says" {
    try helpers.onFreshThread(randomLists);
}

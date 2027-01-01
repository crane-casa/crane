//! A script goes from element to element and asks for the style of each: the colour of everything after the page's theme has changed, or
//! what of a list is visible, as an agent does. A walk of the page has a reader that starts each element at its parent's and gives it the
//! matches of an earlier one that the rules cannot tell from it (style/match_sharing.zig); such a loop had neither, and every rule was
//! matched for each element again: a third of its instructions on a page made as public sites are (GitHub #1089). Its reads share a reader
//! now while nothing changes between them (engine.zig LoneRun).
//!
//! The first test counts the elements that take an earlier one's matches in a Debug build, in such a loop and in one that changes the page
//! before each read. The second reads random trees in the order of the tree and in any other, after changes of every kind that a style
//! hangs on - classes, IDs, attributes, places, states, the focus, rules, animations - and holds what the rules set against matches(). A
//! Debug build also holds each style on the way to an element against the inputs of now, and matches in full what was taken.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const rules_in_one_read = @import("rules_in_one_read.zig");

fn sharedMatches(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return 0;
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

fn oneAfterTheOther() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 400 elements of two paths.
    try check(page,
        \\document.head.innerHTML = '<style>.dark * { order: 1 } .wrap .card { color: rgb(1, 2, 3) } .dark .card { color: rgb(4, 5, 6) } p > span { margin-top: 1px }</style>';
        \\document.body.innerHTML = '<div class=wrap>' + '<p><span class=card>x</span></p>'.repeat(200) + '</div>';
        \\globalThis.all = [...document.body.querySelectorAll('*')]; globalThis.cards = [...document.querySelectorAll('.card')];
        \\for (const e of all) getComputedStyle(e).color;
    );
    for ([_][2][]const u8{ .{ "dark", "4, 5, 6" }, .{ "", "1, 2, 3" } }) |theme| {
        const before = try sharedMatches(page);
        var source: [512]u8 = undefined;
        try check(page, try std.fmt.bufPrint(&source,
            \\document.documentElement.className = '{s}';
            \\let wrong = 0; for (const e of all) if (getComputedStyle(e).color !== (e.className === 'card' ? 'rgb({s})' : 'rgb(0, 0, 0)')) wrong++;
            \\if (wrong) return wrong + ' of ' + all.length;
        , .{ theme[0], theme[1] }));
        const shared = try sharedMatches(page) - before;
        // All but the few that come before the loop looks for paths, and the first of each.
        if (shared < 300) std.debug.print("a loop over 400 elements: {d} take an earlier one's matches\n", .{shared});
        try testing.expect(shared >= 300);
    }
    // A change before each read, of its element or of another: each is read by itself, and is what it is.
    const before = try sharedMatches(page);
    try check(page,
        \\for (let i = 0; i < 60; i++) { cards[i].className = 'card now'; if (getComputedStyle(cards[i]).color !== 'rgb(1, 2, 3)') return 'own ' + i; }
        \\for (let i = 0; i < 60; i++) { cards[199 - i].parentNode.className = 'wrap'; if (getComputedStyle(cards[i]).color !== 'rgb(1, 2, 3)') return 'other ' + i; }
    );
    try testing.expectEqual(before, try sharedMatches(page));
}

test "a script that reads the style of one element after the other has them take each other's matches" {
    try helpers.onFreshThread(oneAfterTheOther);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['a', 'b', 'c', 'd'], tags = ['i', 'b', 'p', 'input', 'button'], states = [':checked', ':focus', ':disabled', ':empty', ':first-child', ':nth-child(2n)', '[title]', ':has(> .a)', ':not(.b)', ':focus-within', ':enabled'];
    \\  const compound = () => ['.' + names[next(4)], '.' + names[next(4)], '#' + names[next(4)], tags[next(5)], tags[next(5)] + '.' + names[next(4)], states[next(11)], '.' + names[next(4)] + states[next(11)]][next(7)];
    \\  const selector = () => { let s = compound(); for (let i = next(3); i > 0; i--) s += [' ', ' ', ' > ', ' + ', ' ~ '][next(5)] + compound(); return s; };
    \\  const selectors = Array.from({ length: 30 }, selector), text = (s, k) => `${s} { --r${k}: ${k} }`;
    \\  const sheet = document.createElement('style'), root = document.createElement('main');
    \\  sheet.textContent = selectors.map(text).join('\n') + ' .c { color: rgb(1, 1, 1) } .d > * { letter-spacing: 1px }' + allRules(30);
    \\  const all = [root]; const dress = (e) => { e.className = Array.from({ length: next(3) }, () => names[next(4)]).join(' '); if (next(4)) e.removeAttribute('id'); else e.id = names[next(4)]; if (next(3)) e.removeAttribute('title'); else e.title = 'x'; };
    \\  // Rows that are alike but for a few, as the lists of a page are.
    \\  // (What is in a field has no style.)
    \\  const holds = (e) => e.localName !== 'input';
    \\  for (let i = 0; i < 60; i++) { const e = document.createElement(tags[i % 3 ? next(5) : 2]); if (i % 2) dress(e); (i % 5 && holds(all[all.length - 1]) ? all[all.length - 1] : root).append(e); all.push(e); }
    \\  document.body.replaceChildren(sheet, root);
    \\  const wrong = (e, when) => {
    \\    const style = getComputedStyle(e), has = rulesOf(style);
    \\    for (let k = 0; k < selectors.length; k++) { const wanted = e.matches(selectors[k]); if (has.has(k) !== wanted) return `${when}: ${selectors[k]} is not ${wanted} of ${e.localName}.${e.className}`; }
    \\    if (!e.getAnimations().length && style.color !== (e.classList.contains('c') ? 'rgb(1, 1, 1)' : e === root ? 'rgb(0, 0, 0)' : style.color)) return when + ': color ' + style.color;
    \\    return '';
    \\  };
    \\  for (let step = 0; step < 40; step++) {
    \\    for (let k = next(3); k >= 0; k--) {
    \\      const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\      switch (next(12)) {
    \\        case 0: case 1: dress(e); break;
    \\        case 2: if (holds(to) && !e.contains(to)) to.insertBefore(e, to.childNodes[next(3)] || null); break;
    \\        case 3: root.classList.toggle(names[next(4)]); break;
    \\        case 4: if (e.localName === 'input') { e.type = 'checkbox'; e.checked = !e.checked; } break;
    \\        case 5: e.focus?.(); break;
    \\        case 6: if ('disabled' in e) e.disabled = !e.disabled; break;
    \\        case 7: { const k = next(selectors.length); selectors[k] = selector(); sheet.sheet.deleteRule(k); sheet.sheet.insertRule(text(selectors[k], k), k); break; }
    \\        case 8: e.animate({ color: ['rgb(9, 9, 9)', 'rgb(9, 9, 9)'] }, 1e6); break;
    \\        case 9: for (const a of document.getAnimations()) a.cancel(); break;
    \\        case 10: e.style.setProperty('--own', String(step)); break;
    \\        case 11: document.body.innerText; break;
    \\      }
    \\    }
    \\    // From one to the next, or in any order; and a few twice.
    \\    const from = next(all.length), by = next(2) ? 1 : 1 + 2 * next(20);
    \\    for (let i = 0, count = next(3) ? all.length : next(12); i < count; i++) { const e = all[(from + i * by) % all.length], bad = wrong(e, 'step ' + step) || (i % 7 ? '' : wrong(root, 'root ' + step)); if (bad) return bad; }
    \\  }
    \\  for (const a of document.getAnimations()) a.cancel();
    \\  return '';
    \\};
    \\tellRules(30);
;

fn randomReads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rules_in_one_read.script ++ "\n" ++ random_page);
    // Eight pages, others in each run: which, says the seed of the launch, and a failure names its page. (There were the same 30 in every run before, which took 21 s: GitHub #1894.)
    var source: [200]u8 = undefined;
    try check(page, try std.fmt.bufPrint(&source, "for (let k = 1; k <= 8; k++) {{ const seed = {d} + k, bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }}", .{(testing.random_seed % 100_000) * 8}));
}

test "reads of one element after the other, after changes of any kind, have the rules that match" {
    try helpers.onFreshThread(randomReads);
}

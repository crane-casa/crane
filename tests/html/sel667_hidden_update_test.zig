//! Before a box is read, an update resolves each style that a change made stale. What is below an element with `display: none`, and in a
//! closed `<details>`, has no box, and was resolved all the same: four elements of five of a saved web reference, whose side bar is closed
//! details elements, 288 M instructions for a change of the page's class where Chrome takes 46 M (GitHub #1101). No browser resolves a
//! style below `display: none` before script asks for one, and Chrome none in a closed details either.
//!
//! The first test counts the elements that an update goes to in a Debug build, of a page whose parts are hidden when it is made, and of
//! one that hides and shows them. The second holds what an element is owed when it is shown again: the style of now, with no transition
//! from the one it had before, and the end of an animation that ran when it was hidden. The third shows, hides, opens, closes, moves and
//! changes random trees, and compares each element's style after the update with what one resolved from scratch says.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

fn visits(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return rare.update_walk_visits;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

/// The elements that the updates of `source` go to: `most` at the most.
fn visited(page: helpers.Page, source: []const u8, most: usize) !void {
    const before = try visits(page);
    try check(page, source);
    const count = try visits(page) - before;
    if (count > most) std.debug.print("{s}\nan update went to {d} elements\n", .{ source, count });
    try testing.expect(count <= most);
}

fn leavesOut() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 1,200 elements in four parts that nobody sees, and 40 that are displayed.
    try check(page,
        \\document.body.innerText;
        \\document.head.innerHTML = '<style>.gone { display: none } .on * { outline-offset: 1px } .part { transition: opacity 0.2s } .part b { color: rgb(1, 2, 3) } .on .part b { color: rgb(4, 5, 6) }</style>';
        \\const items = '<p><b>x</b><i>y</i></p>'.repeat(100);
        \\document.body.innerHTML = '<div id=a class="part gone">' + items + '</div><details id=b class=part><summary>s</summary>' + items + '</details><div class=gone><details open id=c class=part><summary>s</summary>' + items +
        \\  '</details></div><div id=host class=part><div slot=none>' + items + '</div></div>' + '<p class=part><b class=seen>x</b></p>'.repeat(20);
        \\globalThis.seen = document.querySelector('.seen');
        \\host.attachShadow({ mode: 'open' }).innerHTML = '<div style="display: none"><slot name=none></slot></div>';
    );
    try visited(page, "document.body.clientHeight;", 120);
    try visited(page, "document.documentElement.className = 'on'; document.body.clientHeight; if (getComputedStyle(seen).color !== 'rgb(4, 5, 6)') return 'seen';", 120);
    // One of them is read by itself, and is what it is.
    try visited(page, "const b = a.querySelector('b'); if (getComputedStyle(b).color !== 'rgb(4, 5, 6)' || getComputedStyle(b).outlineOffset !== '1px') return getComputedStyle(b).color;", 20);
    try visited(page, "document.documentElement.className = ''; document.body.clientHeight; if (getComputedStyle(a.querySelector('b')).color !== 'rgb(1, 2, 3)') return 'back';", 120);
    // A change among them, and new ones.
    try visited(page, "a.querySelector('b').className = 'gone'; a.append(document.createElement('p')); b.append(document.createElement('p')); document.body.clientHeight;", 20);
    // Shown, each is walked once; hidden again, none.
    try visited(page, "a.className = 'part'; document.body.clientHeight; a.className = 'part gone'; document.body.clientHeight; if (getComputedStyle(a.lastChild).display !== 'block') return 'a';", 340);
    try visited(page, "b.open = true; document.body.clientHeight; b.open = false; document.body.clientHeight; document.documentElement.className = 'on'; document.body.clientHeight;", 340 + 120);
}

test "an update goes to no element below one that is not displayed, nor in a closed details" {
    try helpers.onFreshThread(leavesOut);
}

fn shownAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\document.head.innerHTML = '<style>.gone { display: none } p { color: rgb(0, 0, 0); transition: color 100s } .red { color: rgb(255, 0, 0) } @keyframes turn { to { rotate: 1turn } } .turns { transition: none; animation: turn 100s infinite } .turns::before { content: "x"; animation: turn 100s infinite }</style>';
        \\document.body.innerHTML = '<div id=box><section><p id=one>x</p><p id=two>y</p></section></div><details id=more open><summary id=first>s</summary><summary id=second>t<p id=three>u</p></summary><p id=four>z</p></details>';
        \\document.body.clientHeight;
        \\globalThis.colour = (e) => { document.body.clientHeight; return getComputedStyle(e).color + (e.getAnimations().length ? ' moves' : ''); };
        \\// A change that is seen has a transition; one that nobody sees has none.
        \\one.className = 'red'; if (!colour(one).endsWith(' moves')) return 'seen: ' + colour(one);
        \\one.getAnimations()[0].finish();
        \\box.className = 'gone'; document.body.clientHeight; two.className = 'red'; document.body.clientHeight; box.className = '';
        \\if (colour(two) !== 'rgb(255, 0, 0)') return 'hidden: ' + colour(two);
        \\if (colour(one) !== 'rgb(255, 0, 0)') return 'still: ' + colour(one);
        \\// So has one that was never displayed.
        \\const fresh = document.createElement('div'); fresh.className = 'gone'; fresh.innerHTML = '<p>new</p>'; document.body.append(fresh); document.body.clientHeight;
        \\fresh.firstChild.className = 'red'; document.body.clientHeight; fresh.className = '';
        \\if (colour(fresh.firstChild) !== 'rgb(255, 0, 0)') return 'fresh: ' + colour(fresh.firstChild);
        \\// The next summary is shown when the first one goes.
        \\more.open = false; document.body.clientHeight; document.head.append(Object.assign(document.createElement('style'), { textContent: '#three { color: rgb(0, 0, 255); transition: none }' })); document.body.clientHeight;
        \\first.remove(); if (colour(three) !== 'rgb(0, 0, 255)') return 'three: ' + colour(three);
        \\more.open = true; if (colour(four) !== 'rgb(0, 0, 0)') return 'four: ' + colour(four);
    );
    // An animation ends when nothing displays it, and begins when it is displayed again.
    try check(page,
        \\one.className = 'turns'; document.body.clientHeight;
        \\if (document.getAnimations().length !== 2) return 'begun: ' + document.getAnimations().length;
        \\const was = one.getAnimations()[0];
        \\box.className = 'gone'; document.body.clientHeight;
        \\if (document.getAnimations().length !== 0 || was.playState !== 'idle') return 'hidden: ' + document.getAnimations().length + was.playState;
        \\box.className = ''; document.body.clientHeight;
        \\if (document.getAnimations().length !== 2 || one.getAnimations()[0] === was) return 'again: ' + document.getAnimations().length;
    );
}

test "an element that is displayed again has the style of now, no transition to it, and its animation from the start" {
    try helpers.onFreshThread(shownAgain);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['a', 'b', 'c', 'gone', 'gone', 'here', 'x', 'y'], tags = ['div', 'p', 'details', 'summary', 'summary', 'span', 'section'];
    \\  const root = document.createElement('main'), all = [root];
    \\  const dress = (e) => { e.className = Array.from({ length: next(3) }, () => names[next(8)]).join(' '); };
    \\  const make = () => { const e = document.createElement(tags[next(7)]); dress(e); if (e.localName === 'details' && next(2)) e.open = true; return e; };
    \\  for (let i = 0; i < 40; i++) { const e = make(); all[Math.max(0, all.length - 1 - next(6))].append(e); all.push(e); }
    \\  document.body.replaceChildren(root);
    \\  const read = ['color', 'marginTop', 'display', 'order', 'lineHeight', 'marginLeft', 'textIndent'], one = (list) => list[next(list.length)];
    \\  const style = (e) => { const s = getComputedStyle(e); return read.map((n) => s[n]).join(); };
    \\  for (let step = 0; step < 80; step++) {
    \\    const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\    switch (next(9)) {
    \\      case 0: case 1: case 2: dress(e); break;
    \\      case 3: if (e.localName === 'details') e.open = !e.open; break;
    \\      case 4: if (!e.contains(to)) to.insertBefore(e, to.childNodes[next(3)] || null); break;
    \\      case 5: (next(2) ? root : e).classList.toggle(one(['a', 'b', 'c', 'x', 'y', 'x', 'y'])); break;
    \\      case 6: { const n = make(); to.insertBefore(n, to.childNodes[next(3)] || null); all.push(n); break; }
    \\      case 7: e.style.color = `rgb(${next(256)}, 0, 0)`; break;
    \\      case 8: if (e.firstElementChild?.localName === 'summary') e.firstElementChild.className = 'gone'; break;
    \\    }
    \\    if (next(3)) document.body.clientHeight;
    \\    if (step % 8 !== 7) continue;
    \\    // What each has, in an order that begins anywhere, and what a copy of the page has that was never updated.
    \\    const from = next(all.length), got = new Map();
    \\    for (let i = 0; i < all.length; i++) { const at = all[(from + i) % all.length]; if (at.isConnected) got.set(at, style(at)); }
    \\    const copy = root.cloneNode(true); document.body.append(copy);
    \\    const mine = [root, ...root.querySelectorAll('*')], theirs = [copy, ...copy.querySelectorAll('*')];
    \\    for (let i = 0; i < mine.length; i++) if (got.get(mine[i]) !== style(theirs[i])) return `step ${step}: ${mine[i].localName}.${mine[i].className} has ${got.get(mine[i])}, not ${style(theirs[i])}`;
    \\    copy.remove();
    \\  }
    \\  return '';
    \\};
    \\document.head.innerHTML = `<style>.gone { display: none } .here { display: block } .a { color: rgb(1, 1, 1) } .a .b { margin-top: 2px } .b > .c { color: rgb(3, 3, 3) } details[open] > .a { order: 4 }
    \\  summary ~ * { order: 5 } .c + .here { line-height: 6px } p:first-child { order: 7 } .b details .c { margin-top: 8px } main.a.b * { order: 9 }
    \\  /* A class of these changes nothing of the element that has it, so what is below hears of it by its rules alone. */
    \\  .x .b { margin-left: 3px } .x .here { text-indent: 4px } .y p, .y span { margin-left: 5px }</style>`;
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    var source: [192]u8 = undefined;
    const first = own_seeds.first(0x4165);
    try check(page, try std.fmt.bufPrint(&source, "for (let seed = {d}; seed < {d}; seed++) {{ const bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }}", .{ first, first + 6 }));
}

test "styles in random trees that are shown, hidden, opened, closed and moved are those of a copy that never was" {
    try helpers.onFreshThread(randomTrees);
}

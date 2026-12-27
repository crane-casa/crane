//! A box read after a change that reaches the whole page and no box - a class of the root that recolours it - lays nothing out, and cost a
//! seventh to a third more than the restyle all the same, on seven saved pages of public sites (GitHub #1086). The read brings the styles up
//! to date first, as the browsers do, and then the layout asked each element that it was told of again. For one with a box it looked the
//! style up once more, through the element's ancestors. For one in a closed menu it read styles that the update had left alone (GitHub
//! #1101), of up to 256 elements below each that hides something.
//!
//! The first test counts the styles that a box read asks for in a Debug build, but the ones that it finds current where they are, with the
//! check of each layout against a whole one off. The second changes random trees and reads their boxes: there that check is on, and each
//! style that the layout takes as it finds it is compared with a read in full.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn platformOf(page: helpers.Page) !*platform.BrowserPlatform {
    return html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse error.NoBrowserPlatform;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

/// `source`, which has no more than `most` styles looked up in full: the reads less those that a few compares answered
/// (TreeStyleReader.walkStyle and walkPseudo; a Debug build checks each by a read in full, which it counts too).
fn asksFor(page: helpers.Page, source: []const u8, most: usize) !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    const before = rare.style_reads - rare.reader_fast_reads;
    try check(page, source);
    const count = rare.style_reads - rare.reader_fast_reads - before;
    if (count > most) std.debug.print("{s}\nasked for {d} styles\n", .{ source, count });
    try testing.expect(count <= most);
}

fn asksOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const adapter = try platformOf(page);
    const was = platform.adapter.setLayoutVerification(adapter, false);
    defer _ = platform.adapter.setLayoutVerification(adapter, was);
    // 1,200 elements that nobody sees, in three parts, and 200 that have a box, every other one with a ::before.
    try check(page,
        \\document.head.innerHTML = '<style>.gone { display: none } .on * { outline-offset: 1px } .part { transition: opacity 0.2s } .on .wide b { padding-left: 3px } .seen b::before { content: "x" }</style>';
        \\const hidden = '<li><a><b>x</b><i>y</i></a></li>'.repeat(100);
        \\document.body.innerHTML = '<ul id=menu class="part gone">' + hidden + '</ul><details id=more class=part><summary>s</summary>' + hidden + '</details><div class=gone><ul>' + hidden + '</ul></div>' +
        \\  '<p class="part seen"><b>x</b></p>'.repeat(100) + '<p id=last>z</p>';
        \\globalThis.root = document.documentElement; globalThis.wide = () => last.getBoundingClientRect().top;
        \\wide(); root.className = 'on'; wide();
    );
    // One style for each element and each ::before that the update makes: 210, 100 and the three that hide something.
    try asksFor(page, "root.className = ''; wide();", 330);
    try asksFor(page, "root.className = 'on'; wide();", 330);
    // A change that a box reads is one, wherever else it is told of.
    try check(page, "const at = wide(), b = document.querySelector('.seen b'), left = b.getBoundingClientRect().width; root.classList.toggle('on'); document.body.classList.add('wide'); root.classList.toggle('on'); if (b.getBoundingClientRect().width !== left + 3) return 'padding'; if (wide() !== at) return 'height'; document.body.classList.remove('wide'); if (b.getBoundingClientRect().width !== left) return 'back'; wide();");
    try asksFor(page, "root.className = ''; wide();", 330);
    // What was hidden and changed there is what it is when it is shown, and what is hidden again has no box.
    try check(page,
        \\const rows = () => [...menu.children].filter((e) => e.getClientRects().length).length, high = wide();
        \\menu.children[3].className = 'gone'; root.className = 'on'; wide(); menu.className = 'part';
        \\if (rows() !== 99 || wide() <= high) return 'shown: ' + rows();
        \\menu.children[4].className = 'gone'; root.className = ''; menu.className = 'part gone';
        \\if (rows() !== 0 || wide() !== high) return 'hidden: ' + rows();
        \\menu.className = ''; menu.style.display = 'contents'; if (rows() !== 98) return 'contents: ' + rows();
        \\const all = wide(); menu.style.display = 'none'; root.className = 'on'; if (rows() !== 0 || wide() !== high) return 'none: ' + rows();
        \\menu.style.display = 'contents'; if (wide() !== all) return 'again';
        \\menu.style.display = ''; menu.className = 'part gone'; root.className = ''; if (wide() !== high) return 'end';
    );
    try asksFor(page, "root.className = 'on'; wide();", 330);
}

test "a box read after a restyle of the page asks for each style once, and for none of what is hidden" {
    try helpers.onFreshThread(asksOnce);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['a', 'b', 'c', 'gone', 'through', 'here'], tags = ['div', 'p', 'details', 'summary', 'span', 'section', 'i'];
    \\  const main = document.createElement('main'), all = [main];
    \\  const dress = (e) => { e.className = Array.from({ length: next(3) }, () => names[next(6)]).join(' '); };
    \\  const make = () => { const e = document.createElement(tags[next(7)]); dress(e); if (next(2)) e.append('text'); if (e.localName === 'details' && next(2)) e.open = true; return e; };
    \\  for (let i = 0; i < 40; i++) { const e = make(); all[Math.max(0, all.length - 1 - next(6))].append(e); all.push(e); }
    \\  document.body.replaceChildren(main);
    \\  for (let step = 0; step < 60; step++) {
    \\    for (let k = next(3); k >= 0; k--) {
    \\      const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\      switch (next(10)) {
    \\        case 0: case 1: dress(e); break;
    \\        case 2: case 3: main.classList.toggle(names[next(3)]); break;
    \\        case 4: document.documentElement.classList.toggle('on'); break;
    \\        case 5: if (e.localName === 'details') e.open = !e.open; else e.classList.toggle('gone'); break;
    \\        case 6: if (!e.contains(to)) to.insertBefore(e, to.childNodes[next(3)] || null); break;
    \\        case 7: { const n = make(); to.insertBefore(n, to.childNodes[next(3)] || null); all.push(n); break; }
    \\        case 8: e.style.width = next(2) ? next(50) + 'px' : ''; break;
    \\        case 9: getComputedStyle(e).marginTop; break;
    \\      }
    \\    }
    \\    // Of one, or of each: what a box is not asked for is laid out with the document all the same.
    \\    if (next(4)) all[next(all.length)].getBoundingClientRect(); else for (const e of all) e.getClientRects();
    \\  }
    \\  // As a copy that was laid out once.
    \\  const copy = main.cloneNode(true), rects = (r) => { const from = r.getBoundingClientRect(); return [r, ...r.querySelectorAll('*')].map((e) => { const b = e.getBoundingClientRect(); return e.getClientRects().length ? [b.x - from.x, b.y - from.y, b.width, b.height].join() : 'none'; }); };
    \\  const mine = rects(main); main.replaceWith(copy); const theirs = rects(copy);
    \\  for (let i = 0; i < mine.length; i++) if (mine[i] !== theirs[i]) return `element ${i}: ${mine[i]} and ${theirs[i]}`;
    \\  return '';
    \\};
    \\document.head.innerHTML = `<style>.gone { display: none } .through { display: contents } .here { display: block } .on * { outline-offset: 1px } .a { margin-top: 1px; transition: opacity 1s } .a .b { margin-top: 2px } .b > .c { padding-left: 3px }
    \\  .c::before { content: "x" } .a .c::before { content: "xx" } .on .b.c::after { content: "y" } details[open] > .a { height: 4px } summary ~ * { margin-left: 5px } .c + .here { line-height: 6px } p:first-child { border-top: 7px solid } main.a.b * { min-width: 9px }</style>`;
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    // Eight pages, others in each run: which, says the seed of the launch, and a failure names its page. (There were the same 24 in every run before, which took 50 s with the thread checker: GitHub #1894.)
    var source: [200]u8 = undefined;
    try check(page, try std.fmt.bufPrint(&source, "for (let k = 1; k <= 8; k++) {{ const seed = {d} + k, bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }}", .{(testing.random_seed % 100_000) * 8}));
}

test "boxes in random trees that are restyled, shown, hidden and moved are where a layout of the whole page has them" {
    try helpers.onFreshThread(randomTrees);
}

fn moved() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 160, 70, 60, 110 and 35 in Chrome 160, Firefox 162 and Safari 27.3.
    try check(page,
        \\document.head.innerHTML = `<style>.a { transform: translateY(100px) } .b { transform: translateY(10px); list-style: square } .c { transform: translateY(0); list-style: circle }
        \\  .d::before { content: ""; display: block; height: 10px; transform: translateY(100px) } .e::before { transform: translateY(25px); list-style: square }</style>`;
        \\document.body.innerHTML = '<div id=around style="width:100px;height:20px;overflow:auto"><div id=box class=a style="width:20px;height:60px"></div></div>';
        \\const said = [around.scrollHeight];
        \\for (const name of ['b', 'c']) { box.className = name; said.push(around.scrollHeight); }
        \\box.className = 'd'; box.style.height = '10px'; said.push(around.scrollHeight);
        \\box.className = 'd e'; said.push(around.scrollHeight);
        \\if (String(said) !== '160,70,60,110,35') return String(said);
        \\// Each of the values that a layout reads and that are the same to it here: of a border that is not drawn, a box that nothing is clipped or counted in, that is
        \\// no list item, and no container of the kind.
        \\const wrong = [];
        \\for (const one of ('border-top-width: 7px|overflow-clip-margin: 4px|container-type: scroll-state|-webkit-line-clamp: 2|content: "x"|quotes: "a" "b"|counter-reset: a 1|' +
        \\  'counter-increment: a 1|counter-set: a 1|list-style-type: square|list-style-image: linear-gradient(red, red)|flex-direction: column|flex-wrap: wrap|' +
        \\  'justify-content: center|align-items: center|column-gap: 3px|row-gap: 3px|-webkit-box-orient: vertical|-webkit-box-align: center|' +
        \\  '-webkit-box-pack: center|grid-template-columns: 10px|grid-template-rows: 10px|grid-template-areas: "a"|grid-auto-columns: 10px|grid-auto-rows: 10px|' +
        \\  'grid-auto-flow: column').split('|')) {
        \\  box.removeAttribute('class'); box.style.cssText = 'width: 20px; height: 60px; transform: translateY(100px)'; const first = around.scrollHeight;
        \\  box.style.cssText = 'width: 20px; height: 60px; transform: translateY(10px); ' + one;
        \\  if (box.style.length < 4 || first !== 160 || around.scrollHeight !== 70) wrong.push(one + ': ' + first + ', ' + around.scrollHeight);
        \\}
        \\if (wrong.length) return wrong.join('; ');
        \\// A transition that is on its way when another value of its element changes.
        \\box.className = 'a'; box.style.cssText = 'width: 20px; height: 60px'; around.scrollHeight; box.style.transition = 'transform 10s linear'; around.scrollHeight;
        \\box.className = 'b'; const [way] = box.getAnimations(); way.pause(); const heights = [];
        \\[2000, 5000].forEach((time, i) => { way.currentTime = time; box.style.listStyle = ['circle', 'disc'][i]; heights.push(around.scrollHeight); });
        \\if (String(heights) !== '142,115') return 'in a transition: ' + heights;
    );
}

test "a box whose transform changes together with a value that says nothing of its box is scrolled to where it is" {
    try helpers.onFreshThread(moved);
}

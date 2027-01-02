//! What a restyle tells the layout. A page's layout keeps the values that each box was made from, and is told where they may be others. It
//! was told of the children of every element whose style was made again, whatever came out: after a class of the root that no box reads
//! anything of, it asked for the list of children of each element of the page and for the style of each of them, to find out that nothing had
//! moved. On a news site's page that was a seventh of a restyle and the box that a script reads after it, and a third on a code host's
//! (GitHub #1086). An update comes to every element that is shown, so each is told of by itself, and only where a value that its box is made
//! from is another one: as in the browsers, whose recalculation of a style compares the new one with the old one and marks the box there
//! (Blink's LayoutObject::SetStyle, WebKit's RenderElement::setStyle, Gecko's RestyleManager).
//!
//! The first test counts the elements that the layout asks about again, and holds the boxes to what each change makes of them. The second is
//! about what an update does not come to by itself: the contents of a closed details, what is in a slot, and what a box takes from the state
//! of its element. The third changes random trees, with shadow trees in them; a Debug build compares each layout there with a whole one.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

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

/// `source`, after which the layout asked of no more than `most` elements whether their style is another one to it.
fn asksOf(page: helpers.Page, source: []const u8, most: u64) !void {
    const adapter = try platformOf(page);
    const before = platform.adapter.layoutStyleRechecks(adapter);
    try check(page, source);
    const after = platform.adapter.layoutStyleRechecks(adapter);
    const count = after.full + after.skipped - before.full - before.skipped;
    if (count > most) std.debug.print("{s}\nasked about {d} elements\n", .{ source, count });
    try testing.expect(count <= most);
}

fn wholePage() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\document.head.innerHTML = `<style>p { margin: 0 } p.part { transition: opacity 0.2s } .on * { outline-offset: 1px } .red { color: rgb(9, 0, 0) } .big { font-size: 20px } .row.wide b, .on .far b { padding-left: 3px }
        \\  .lead::before { content: "x" } .more .lead::before { content: "xxx" } .through { display: contents } .off .odd { display: none } .tint .part { color: rgb(1, 2, 3) } .tint .wider b { padding-left: 6px }</style>`;
        \\document.body.innerHTML = '<main>' + '<p class="part row"><b>x</b> <i>y</i></p>'.repeat(200) + '</main><section><p><b class=lead>x</b></p><p><b class=lead>y</b></p></section><div class=through><i id=in>text</i> of its own</div><p id=last>z</p>';
        \\globalThis.root = document.documentElement; globalThis.main = document.querySelector('main'); globalThis.at = (e) => e.getBoundingClientRect(); globalThis.first = main.querySelector('b');
        \\at(last); root.className = 'on'; at(last); root.className = ''; globalThis.high = at(last).top; globalThis.wide = at(first).width;
    );
    // Nothing that a box is made from: what is asked about is what the change itself was told of.
    try asksOf(page, "root.className = 'on'; if (at(last).top !== high) return 'on';", 2);
    try asksOf(page, "root.className = 'red'; if (at(last).top !== high || getComputedStyle(first).color !== 'rgb(9, 0, 0)') return 'red';", 2);
    try asksOf(page, "root.className = ''; if (at(last).top !== high) return 'off';", 2);
    // One row's, one element's that a class of the root reaches, and those of a ::before.
    try asksOf(page, "const row = main.children[7]; row.classList.add('wide'); if (at(row.firstChild).width !== wide + 3) return 'row'; row.classList.remove('wide'); if (at(row.firstChild).width !== wide) return 'back';", 8);
    try asksOf(page, "const row = main.children[9]; row.classList.add('far'); at(last); root.className = 'on'; if (at(row.firstChild).width !== wide + 3 || at(first).width !== wide) return 'far'; root.className = ''; if (at(row.firstChild).width !== wide) return 'near'; row.classList.remove('far'); at(last);", 14);
    try asksOf(page, "const b = document.querySelector('.lead'), was = at(b).width; root.className = 'more'; const now = at(b).width; root.className = ''; if (!(now > was) || at(b).width !== was) return now + ' and ' + was;", 14);
    // A class above that a rule names, of the elements that it reaches: 200 of them have another color, and no other box. Then three are wider, one of them after a
    // read of its style.
    try asksOf(page, "main.className = 'tint'; if (at(last).top !== high || getComputedStyle(main.children[50]).color !== 'rgb(1, 2, 3)') return 'tint'; main.className = ''; if (at(last).top !== high) return 'untinted';", 4);
    try asksOf(page, "for (const i of [5, 50, 150]) main.children[i].classList.add('wider'); at(last); main.className = 'tint'; getComputedStyle(main.children[50].firstChild).color; for (const i of [5, 50, 150]) if (at(main.children[i].firstChild).width !== wide + 6) return 'wider ' + i; main.className = ''; if (at(main.children[50].firstChild).width !== wide) return 'as before';", 40);
    // A read by a script, which makes a style again before the update does.
    try check(page, "const row = main.children[3], b = row.firstChild; row.className = 'part row wide'; getComputedStyle(b).color; if (at(b).width !== wide + 3) return 'read first'; root.className = 'on'; getComputedStyle(b).color; row.className = 'part row'; getComputedStyle(b).paddingLeft; if (at(b).width !== wide) return 'and back'; root.className = '';");
    // What a text in an element without a box is drawn in is its element's.
    try check(page, "const was = at(document.getElementById('in')).width; document.querySelector('.through').classList.add('big'); if (!(at(document.getElementById('in')).width > was)) return 'through'; document.querySelector('.through').classList.remove('big'); if (at(document.getElementById('in')).width !== was) return 'through, back';");
    // Everything's.
    try check(page, "root.className = 'big'; if (!(at(last).top > high) || !(at(first).width > wide)) return 'big'; root.className = ''; if (at(last).top !== high || at(first).width !== wide) return 'small';");
    // Boxes that come and go.
    try check(page, "for (let i = 0; i < 200; i += 2) main.children[i].classList.add('odd'); if (at(last).top !== high) return 'odd'; root.className = 'off'; if (!(at(last).top < high) || first.getClientRects().length) return 'hidden'; root.className = 'on'; if (at(last).top !== high || !first.getClientRects().length) return 'shown';");
}

test "a restyle of the whole page asks the layout only about the elements whose box it makes another one" {
    try helpers.onFreshThread(wholePage);
}

fn shownParts() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // 1,600 elements in a part that is not shown, four deep, beside a few that are.
    try check(page,
        \\document.head.innerHTML = '<style>.gone { display: none } p { transition: opacity 0.2s } .wide i { padding-left: 3px } .tall b { line-height: 40px }</style>';
        \\document.body.innerHTML = '<p>x</p><div id=part class=gone>' + '<ul><li><b><i>x</i></b></li></ul>'.repeat(400) + '</div><p id=last>z</p>';
        \\globalThis.at = (e) => e.getBoundingClientRect(); globalThis.high = at(last).top; globalThis.cell = part.querySelector('i');
    );
    const adapter = try platformOf(page);
    const whole = platform.adapter.layoutFullPasses(adapter);
    try check(page, "part.className = ''; if (!(at(last).top > high + 400)) return 'shown'; globalThis.wide = at(cell).width;");
    // What came is laid out with what showed it, and the rest of the page is not laid out again for it.
    try testing.expectEqual(whole, platform.adapter.layoutFullPasses(adapter));
    // Hidden and shown again with the rendering updated in between and no box read: what changed there meanwhile is what it is.
    try check(page,
        \\const animated = () => document.getAnimations().length, hide = () => { part.className = 'gone'; animated(); };
        \\hide(); part.firstChild.className = 'wide'; animated(); part.className = ''; if (at(cell).width !== wide + 3) return 'wide: ' + at(cell).width;
        \\hide(); part.firstChild.className = ''; const more = part.lastChild.cloneNode(true); part.firstChild.firstChild.append(more); part.className = ''; if (at(cell).width !== wide || !(at(more).height > 0)) return 'more';
        \\hide(); more.className = 'gone'; animated(); part.className = ''; animated(); more.className = 'tall'; if (!(at(more).height >= 40)) return 'tall';
        \\more.remove(); part.className = 'gone'; if (at(last).top !== high) return 'gone';
    );
}

test "a part that is shown for the first time, and hidden and shown again, has its boxes and leaves the others alone" {
    try helpers.onFreshThread(shownParts);
}

fn whatAnUpdatePasses() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\document.head.innerHTML = `<style>.on * { outline-offset: 1px } .on .far { padding-left: 3px } .big { font-size: 20px } :read-write { outline-color: red } .deep .far { margin-left: 7px } s { transition: opacity 1s }</style>`;
        \\document.body.innerHTML = '<details><summary>s</summary><p><b class=far>x</b></p></details><div id=host><i class=far>slotted</i></div><div id=outer contenteditable><div id=inner contenteditable></div></div>';
        \\const shadow = host.attachShadow({ mode: 'open' }); shadow.innerHTML = '<style>:host(.a) b { font-size: 30px }</style><b><slot></slot></b>';
        \\globalThis.root = document.documentElement; globalThis.at = (e) => e.getBoundingClientRect(); globalThis.wide = (s) => at(document.querySelector(s)).width;
    );
    // The contents of a closed details have boxes once one is asked for.
    try check(page, "const was = wide('details b'); if (!(was > 0)) return 'in it'; root.className = 'on'; if (wide('details b') < was + 3) return 'on'; root.className = ''; if (wide('details b') !== was) return 'off';");
    // Those that a class above reaches, of which the update of the styles, which comes to no closed details, is the one to tell.
    try check(page, "const was = wide('details b'), left = at(document.querySelector('details b')).left; root.className = 'deep'; if (at(document.querySelector('details b')).left !== left + 7) return 'deep'; root.className = ''; document.getAnimations(); if (at(document.querySelector('details b')).left !== left) return 'as before';");
    // What is in a slot inherits from it.
    try check(page, "const was = wide('#host > i'); host.className = 'a'; if (!(wide('#host > i') > was)) return 'a'; host.className = ''; if (wide('#host > i') !== was) return 'back'; root.className = 'on'; if (!(wide('#host > i') >= was + 3)) return 'on'; root.className = ''; if (wide('#host > i') !== was) return 'off';");
    // An editing host has a line where it is empty, and is none in another one.
    try check(page, "if (at(inner).height !== 0) return 'in another'; outer.removeAttribute('contenteditable'); if (!(at(inner).height > 0)) return 'by itself'; outer.setAttribute('contenteditable', ''); if (at(inner).height !== 0) return 'again';");
}

test "the contents of a closed details and of a slot, and the line of an editing host, are laid out as their styles are" {
    try helpers.onFreshThread(whatAnUpdatePasses);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['a', 'b', 'c', 'gone', 'through', 'here'], tags = ['div', 'p', 'details', 'summary', 'span', 'ul', 'li', 'i', 'x-box', 'x-box'];
    \\  const main = document.createElement('main'), all = [main], trees = [];
    \\  const dress = (e) => { e.className = Array.from({ length: next(3) }, () => names[next(6)]).join(' '); };
    \\  const make = () => { const e = document.createElement(tags[next(10)]); dress(e); if (next(2)) e.append('text'); if (e.localName === 'details' && next(2)) e.open = true;
    \\    if (e.localName === 'x-box') { const s = e.attachShadow({ mode: 'open' }); s.innerHTML = '<style>:host(.a) .in { letter-spacing: 1px } .b { padding-left: 2px } .gone { display: none } .c::after { content: "z" } :host(.b) slot { display: block }</style><div class=in>y<b><slot></slot></b></div><slot name=other>none</slot>'; trees.push(s.querySelector('.in'), s.querySelector('b')); }
    \\    if (!next(6)) e.slot = 'other'; return e; };
    \\  for (let i = 0; i < 40; i++) { const e = make(); all[Math.max(0, all.length - 1 - next(6))].append(e); all.push(e); }
    \\  document.body.replaceChildren(main);
    \\  for (let step = 0; step < 50; step++) {
    \\    for (let k = next(3); k >= 0; k--) {
    \\      const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\      switch (next(12)) {
    \\        case 0: case 1: dress(e); break;
    \\        case 2: case 3: main.classList.toggle(names[next(3)]); break;
    \\        case 4: case 5: document.documentElement.classList.toggle(['on', 'big', 'loud'][next(3)]); break;
    \\        case 6: if (e.localName === 'details') e.open = !e.open; else e.classList.toggle('gone'); break;
    \\        case 7: if (!e.contains(to)) to.insertBefore(e, to.childNodes[next(3)] || null); break;
    \\        case 8: { const n = make(); to.insertBefore(n, to.childNodes[next(3)] || null); all.push(n); break; }
    \\        case 9: e.style.width = next(2) ? next(50) + 'px' : ''; break;
    \\        case 10: getComputedStyle(e).marginTop; break;
    \\        case 11: if (trees.length) dress(trees[next(trees.length)]); break;
    \\      }
    \\    }
    \\    if (next(4)) all[next(all.length)].getBoundingClientRect(); else for (const e of all) e.getClientRects();
    \\  }
    \\  return '';
    \\};
    \\document.head.innerHTML = `<style>.gone { display: none } .through { display: contents } .here { display: block } .on * { outline-offset: 1px } .big { font-size: 20px } .a { margin-top: 1px; transition: opacity 1s } .a .b { margin-top: 2px } .b > .c { padding-left: 3px }
    \\  .c::before { content: "x" } .a .c::before { content: "xx" } .loud .b.c::after { content: "y" } .loud li { list-style: square inside } .loud .a { color: red } details[open] > .a { height: 4px } summary ~ * { margin-left: 5px } .c + .here { line-height: 6px } .on .a:nth-child(2) { word-spacing: 3px }</style>`;
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    var source: [192]u8 = undefined;
    const first = own_seeds.first(0x1a70);
    try check(page, try std.fmt.bufPrint(&source, "for (let seed = {d}; seed < {d}; seed++) {{ const bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }}", .{ first, first + 8 }));
}

test "in random trees with shadow trees in them, each layout after a change is the one of the whole page" {
    try helpers.onFreshThread(randomTrees);
}

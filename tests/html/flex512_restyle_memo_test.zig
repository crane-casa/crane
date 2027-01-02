//! What came of making an element's style again is found for the next one that is as it was (dom.style.restyle_memo): the rows of a
//! list whose ancestor has a class put on and taken off have their two styles, and those of their pseudo-elements, from one
//! table. Debug builds make each of them in full as well and fail on a difference; here they take it, as the other builds do,
//! beside a page that makes them all, and the two are held against one another.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const fuzz = @import("flex512_random_pages.zig").script;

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

/// Pages that had a style that was known: others in each run, of which a day has some hundreds. Three in four have none, as those whose every element has a
/// transition: such a page says nothing here, and is left after its first steps.
const rounds = 2;
const most_rounds = 60;
/// Of a page whose body has a class put on and taken off behind each change: what is for the rows of its lists is known from the second row on.
const steps = 24;
/// Of one that changes alone, in which an element is seldom as the one before it was.
const steps_alone = 60;

fn pagesAgree() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var had_some: usize = 0;
    for (0..most_rounds) |_| {
        if (try pageAgrees(random.random().int(u32), steps, true) != 0) had_some += 1;
        if (had_some == rounds) break;
    }
    try testing.expectEqual(rounds, had_some);
}

/// How many styles were known in the page of `seed`.
fn pageAgrees(seed: u32, comptime count: usize, comptime turns: bool) !usize {
    if (builtin.mode != .debug) return error.SkipZigTest;
    errdefer std.debug.print("seed {d}\n", .{seed});
    // (Documents of their own: one in which nothing was known for a while asks for it more and more rarely.)
    const made = try helpers.Page.open();
    defer made.close();
    const taken = try helpers.Page.open();
    defer taken.close();
    try made.run(fuzz);
    try taken.run(fuzz);
    var buffer: [64]u8 = undefined;
    const begin = try std.fmt.bufPrint(&buffer, "start({d}); read(false)", .{seed});
    try made.run(begin);
    try taken.run(begin);
    (try rareOf(taken)).takes_known = true;
    for (0..count) |step| {
        const all = step % 6 == 5;
        for ([_]helpers.Page{ made, taken }) |page| {
            try page.run("change();");
            if (turns) {
                var turn: [160]u8 = undefined;
                try page.run(try std.fmt.bufPrint(&turn, "for (let i = 0; i < 2; i++) {{ read(false); document.body.classList.toggle('{c}'); }}", .{"abcde"[step % 5]}));
            }
            try page.run(if (all) "globalThis.seen = read(true)" else "read(false)");
        }
        if (!all) continue;
        const a = try made.evaluate("seen");
        defer testing.allocator.free(a);
        const b = try taken.evaluate("seen");
        defer testing.allocator.free(b);
        try testing.expectEqualStrings(a, b);
        if (turns and (try rareOf(taken)).known_restyles == 0) break;
    }
    return (try rareOf(taken)).known_restyles;
}

fn pageOfAnimations() !void {
    _ = try pageAgrees(2954880502, steps_alone, false);
}

test "a random page that once was not the same: an animation above began a transition where a change was told of more elements than it reached (GitHub #2481)" {
    try helpers.onFreshThread(pageOfAnimations);
}

fn pageOfContainers() !void {
    _ = try pageAgrees(263281892, 6, false);
}

test "a random page that once was not the same: the color of a size container was given an animation, and the layout had no word of it, nor of its ::after (GitHub #2639)" {
    try helpers.onFreshThread(pageOfContainers);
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

fn scopedBefore() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The rule asks for a class that nothing above the paragraphs has. In a scope it is taken as one that may match until the names above are asked for, which a
    // walk does from its second such rule on: the first paragraph has what the others would not have found.
    try page.run(
        \\document.head.innerHTML = '<style>@scope (.a) { .gone .x::before { content: "x" } } .on .x { color: rgb(1, 2, 3) }</style>';
        \\document.body.innerHTML = '<section class=a>' + '<p class=x>word</p>'.repeat(40) + '</section>';
        \\const section = document.querySelector('section'), last = section.lastChild;
        \\for (let i = 0; i < 4; i++) {
        \\  section.classList.toggle('on');
        \\  section.clientHeight;
        \\  const said = getComputedStyle(last).color + ' ' + getComputedStyle(last, '::before').content;
        \\  if (said !== (i % 2 ? 'rgb(0, 0, 0) none' : 'rgb(1, 2, 3) none')) throw new Error(i + ': ' + said);
        \\}
    );
}

test "a rule of a scope for the ::before of an element that nothing above can have may be one of the first element's and not of the next" {
    try helpers.onFreshThread(scopedBefore);
}

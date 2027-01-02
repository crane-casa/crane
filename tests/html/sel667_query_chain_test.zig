//! Lane sel667 round 5 (GitHub #689, [ruling sel667-30]): a query of many
//! candidates whose selector is descendant and child combinators over type,
//! `*`, class and ID compounds walks the combinators by a chain
//! (dom.selector_matching.QueryChain), which keeps what each ancestor
//! answered for the call.
//! - Debug builds count the candidates it walked (`chained`) and those an
//!   ancestor's kept answer decided (`remembered`; dom.tree_ordered_map
//!   queryStats), which must be above zero on a page built for it (lesson
//!   testing-a-fast-reject-that-only-skips-work-needs-a-test-that-it-
//!   engaged), and compare every answer with the plain walk's.
//! - Every answer is matches()'s, which walks for one element and keeps
//!   nothing.
//! - A query that ends early, and a selector whose combinators or compounds
//!   read more than an ancestor's names, make no chain.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

fn statsOf(page: helpers.Page) dom.tree_ordered_map.QueryStats {
    return dom.tree_ordered_map.queryStats(page.browser.current_context.?.document_instance.?);
}

/// What the queries of `script` counted.
fn counted(page: helpers.Page, script: []const u8) !struct { chained: usize, remembered: usize } {
    const before = statsOf(page);
    try page.run(script);
    const after = statsOf(page);
    return .{ .chained = after.chained - before.chained, .remembered = after.remembered - before.remembered };
}

/// `same(selector)`: querySelectorAll's answer, and querySelector's, are the
/// elements matches() accepts, asked twice at one tree version (the second
/// ask reads the query index where it applies) and from an element too.
const same =
    \\globalThis.same = (selector) => {
    \\  const show = (list) => list.length + ': ' + [...list].slice(0, 6).map((e) => e.localName + '#' + e.dataset.n).join(' ');
    \\  for (const scope of [document, document, document.getElementById('scope')].filter(Boolean)) {
    \\    const want = [...scope.querySelectorAll('*')].filter((e) => e.matches(selector));
    \\    const got = [...scope.querySelectorAll(selector)];
    \\    if (got.length !== want.length || got.some((e, i) => e !== want[i])) throw new Error(selector + '\ngot ' + show(got) + '\nwant ' + show(want));
    \\    if (scope.querySelector(selector) !== (want[0] ?? null)) throw new Error('querySelector ' + selector);
    \\  }
    \\};
;

const cards =
    \\let html = '<div id="scope">';
    \\for (let i = 0; i < 40; i++) html += '<article class="card' + (i % 3 ? '' : ' featured') + '"><header><h3 class="title">c</h3></header><div class="body"><ul class="items"><li class="item"><span>a</span></li><li class="item"><span>b</span></li><li><span>c</span></li></ul></div></article>';
    \\document.body.innerHTML = html + '</div>';
    \\document.querySelectorAll('*').forEach((e, i) => { e.dataset.n = i; });
;

fn chainEngages() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n" ++ cards);
    const once = try counted(page, "if (document.querySelectorAll('article.featured .items > li.item span').length !== 28) throw new Error('featured'); 0");
    // 120 spans, the first 8 of them tested plainly; a list asks its
    // ancestors for its first item alone.
    if (once.chained < 100 or once.remembered < 70) std.debug.print("chained {d}, remembered {d}\n", .{ once.chained, once.remembered });
    try std.testing.expect(once.chained >= 100);
    try std.testing.expect(once.remembered >= 70);
    try page.run("same('article.featured .items > li.item span'); 0");
}

test "a query's candidates take what an ancestor answered an earlier candidate" {
    try helpers.onFreshThread(chainEngages);
}

fn noChain() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n" ++ cards);
    // A query that ends early, or has few candidates.
    inline for (.{
        "document.querySelector('article .items span')",
        "for (let i = 0; i < 8; i++) document.querySelector('.card .title')",
        "document.querySelector('.card').querySelectorAll('.items > li > span')",
    }) |query| {
        const seen = try counted(page, query ++ "; 0");
        if (seen.chained != 0) std.debug.print("{s}: chained {d}\n", .{ query, seen.chained });
        try std.testing.expectEqual(@as(usize, 0), seen.chained);
    }
    // Compounds and combinators whose answer is not the ancestors' alone.
    inline for (.{
        "header + .body li span",
        ".card:nth-child(2n) li span",
        "[class] li span",
        ".card:hover li span",
        ".card:has(h3) li span",
        ".card:not(.featured) li span",
        "header ~ div span",
        "li:first-child > span",
        "li span, li",
    }) |selector| {
        const seen = try counted(page, "document.querySelectorAll('" ++ selector ++ "'); document.querySelectorAll('" ++ selector ++ "'); 0");
        if (seen.chained != 0) std.debug.print("{s}: chained {d}\n", .{ selector, seen.chained });
        try std.testing.expectEqual(@as(usize, 0), seen.chained);
        try page.run("same('" ++ selector ++ "'); 0");
    }
}

test "a query that ends early or reads more than its ancestors' names makes no chain" {
    try helpers.onFreshThread(noChain);
}

/// A tree of 400 elements of few names, classes and IDs, and 120
/// selectors of descendant and child combinators over them, both from one
/// seeded sequence.
const random =
    \\{
    \\  let seed = 20261221;
    \\  const next = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return (seed >>> 8) % n; };
    \\  const pick = (list) => list[next(list.length)];
    \\  const names = ['div', 'p', 'ul', 'li', 'span', 'section'], classes = ['a', 'b', 'c', 'D', 'e'];
    \\  let made = 0;
    \\  const grow = (parent, depth) => {
    \\    for (let i = next(4) + 1; i > 0 && made < 400; i--) {
    \\      const e = document.createElement(pick(names));
    \\      const c = []; for (let k = next(4); k > 0; k--) c.push(pick(classes));
    \\      if (c.length) e.className = c.join(' ');
    \\      if (!next(12)) e.id = 'i' + next(6);
    \\      e.dataset.n = made++;
    \\      parent.append(e);
    \\      if (depth < 14 && next(5)) grow(e, depth + 1);
    \\    }
    \\  };
    \\  document.body.innerHTML = '<div id="scope"></div>';
    \\  while (made < 400) grow(made < 200 ? document.body : document.getElementById('scope'), 0);
    \\  const compound = () => {
    \\    let s = pick(['', '', '*', 'div', 'DIV', 'p', 'li', 'section']);
    \\    for (let k = next(3); k > 0; k--) s += '.' + pick(classes.concat('d', 'zz'));
    \\    if (!next(10)) s += '#i' + next(7);
    \\    return s || pick(names);
    \\  };
    \\  for (let i = 0; i < 120; i++) {
    \\    let selector = compound();
    \\    for (let k = next(4) + 1; k > 0; k--) selector += pick([' ', ' ', ' > ']) + compound();
    \\    same(selector);
    \\  }
    \\}
    \\0
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n0");
    const seen = try counted(page, random);
    if (builtin.mode == .debug) {
        if (seen.chained < 2000 or seen.remembered < 500) std.debug.print("chained {d}, remembered {d}\n", .{ seen.chained, seen.remembered });
        try std.testing.expect(seen.chained >= 2000);
        try std.testing.expect(seen.remembered >= 500);
    }
}

test "a chain answers as matches() for random selectors over a random tree" {
    try helpers.onFreshThread(randomTrees);
}

fn randomQuirks() !void {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<html><body></body></html>", .{ .base_url = "about:blank" });
    const page: helpers.Page = .{ .browser = browser };
    defer page.close();
    try page.run("if (document.compatMode !== 'BackCompat') throw new Error('not quirks'); 0");
    try page.run(same ++ "\n0");
    // Class and ID selectors compare without case.
    try page.run(random);
}

test "a chain answers as matches() in quirks mode" {
    try helpers.onFreshThread(randomQuirks);
}

fn edges() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n0");
    // A child step that fails restarts above the element the closest
    // descendant step matched, and one more ancestor up makes it hold.
    try page.run(
        \\document.body.innerHTML = '<section class="r"><div class="m">' + '<div class="m"><div class="k"><p>x</p><p>y</p></div></div>'.repeat(12) + '</div><div class="k">' + '<p>z</p>'.repeat(12) + '</div></section>';
        \\for (const s of ['.r > .m p', '.r > .m .k > p', '.r > .k p', '.m > .m > .k > p', 'section > .m > .m .k > p', '.r > .r p', 'body > .r > .m p']) same(s);
        \\0
    );
    // Deeper than the table has room for (128 answers), and more steps than a chain keeps.
    try page.run(
        \\{
        \\  document.body.textContent = '';
        \\  let at = document.body;
        \\  for (let i = 0; i < 160; i++) {
        \\    const d = document.createElement('div');
        \\    if (i % 7 === 0) d.className = 'seven x' + (i % 3);
        \\    at.append(d, document.createElement('b'));
        \\    at = d;
        \\  }
        \\  for (const s of ['.seven b', '.x0 > div b', '.x1 .x2 > div > b', '.seven .seven .seven b', '.none b', 'body > .x0 b', 'div div div div div div div div div div b', 'html > body > div > div > div > div > div > div > div > div b']) same(s);
        \\}
        \\0
    );
    // Names a class id cannot stand for: too long to keep a record of, one
    // no token can be; and names whose case counts outside HTML.
    try page.run(
        \\{
        \\  const long = 'l'.repeat(5000), row = '<i>x</i>'.repeat(4);
        \\  document.body.innerHTML = ('<div class="' + long + '">' + row + '</div><div class="a b">' + row + '</div>').repeat(4) +
        \\    '<svg>' + '<linearGradient class="a"><stop/><stop/></linearGradient>'.repeat(8) + '</svg>';
        \\  for (const s of ['.' + long + ' i', '.a.' + long + ' i', '.a\\ b i', '.a.b > i', '.b.a > i', '.a.a i', 'linearGradient stop', 'lineargradient stop', 'LINEARGRADIENT > stop', 'svg.a stop', 'DIV i', '*.a stop', '* > * > i']) same(s);
        \\}
        \\0
    );
    // An ID an ancestor has: two elements with it, so no walk from the one
    // (dom.selector_matching forEachById).
    try page.run(
        \\{
        \\  const lists = '<ul>' + '<li>x</li>'.repeat(9) + '</ul>';
        \\  document.body.innerHTML = ('<div id="twice">' + lists + '</div><div id="other">' + lists + '</div>').repeat(2);
        \\  for (const s of ['#twice li', '#twice > ul > li', 'div#twice li', '#other > ul li']) same(s);
        \\  if (document.querySelectorAll('#twice li').length !== 18) throw new Error('#twice li');
        \\}
        \\0
    );
    // A class no element has and one that one has, whose id is freed during
    // the walk - by as many other classes no element has as the values table
    // keeps, read for each candidate, which has a class to compare with them.
    // The next candidate's ancestor reads its classes for the first time and
    // can be given it. A comparison with the freed id panics in Debug
    // (dom.selector_matching hasOperand), whoever has the slot.
    try page.run(
        \\{
        \\  let nots = '', html = '';
        \\  for (let i = 0; i < 256; i++) nots += ':not(.y' + i + ')';
        \\  for (let i = 0; i < 24; i++) html += '<div class="b' + i + ' c' + i + '"><li class="z">x</li></div>';
        \\  document.body.innerHTML = html;
        \\  const found = document.querySelectorAll('.absent li' + nots).length;
        \\  if (found !== 0) throw new Error('.absent: ' + found);
        \\  if (document.querySelectorAll('.c9 li' + nots).length !== 1) throw new Error('.c9');
        \\}
        \\0
    );
    // A shadow tree and a tree out of the document.
    try page.run(
        \\{
        \\  const inner = '<div class="a"><p class="b">' + '<i>x</i>'.repeat(12) + '</p></div>';
        \\  document.body.innerHTML = '<div class="o"></div>';
        \\  const shadow = document.querySelector('.o').attachShadow({ mode: 'open' });
        \\  shadow.innerHTML = inner;
        \\  const loose = document.createElement('div');
        \\  loose.className = 'o';
        \\  loose.innerHTML = inner;
        \\  for (const root of [shadow, loose]) for (const s of ['.a i', '.a > .b > i', '.o i', '.o .a i', 'div.a i', 'body i', '.b .a i']) {
        \\    const want = [...root.querySelectorAll('*')].filter((e) => e.matches(s)).length;
        \\    const got = root.querySelectorAll(s).length;
        \\    if (got !== want) throw new Error(s + ' got ' + got + ' want ' + want);
        \\  }
        \\}
        \\0
    );
}

test "a chain restarts, runs out of room, and reads long names, foreign names and other trees as matches() does" {
    try helpers.onFreshThread(edges);
}

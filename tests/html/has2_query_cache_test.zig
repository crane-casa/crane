//! GitHub #636 (lane has2): what a DOM query's :has() results cost when
//! they are never read again. #622 gave querySelector, querySelectorAll
//! and closest a cache of :has() results for the call when their selector
//! asks a :has() of other elements than the candidates; made, grown and
//! freed per query, it cost about 290 instructions an anchor when every
//! anchor is new (each title asking its own card) and 1,600 a call for a
//! closest() that asks one.
//!
//! The query's results now go in a table its document keeps and every
//! query restarts by an epoch ([ruling has2-2]): nothing is allocated or
//! filled after the document's first such query, and no result crosses
//! from one query to the next. These tests pin #622's reuse (one walk an
//! anchor a query), the restart (every answer against Element.matches(),
//! which keeps nothing, across DOM changes and the epoch's wrap), the
//! table's bound, and that the table goes with its document.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

const Counts = struct { evaluations: usize, hits: usize, recent_hits: usize, allocations: usize };

fn counts(page: helpers.Page) !Counts {
    const engine = dom.style.engine.engineOf(documentOf(page)) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    const c = &rare.has_cache;
    return .{ .evaluations = c.evaluations, .hits = c.hits, .recent_hits = c.recent_hits, .allocations = c.allocations };
}

fn countsDuring(page: helpers.Page, source: []const u8) !Counts {
    const before = try counts(page);
    try page.run(source);
    const after = try counts(page);
    return .{
        .evaluations = after.evaluations - before.evaluations,
        .hits = after.hits - before.hits,
        .recent_hits = after.recent_hits - before.recent_hits,
        .allocations = after.allocations - before.allocations,
    };
}

/// The issue's page: `cards` cards of 13 elements (style-recalc.html's
/// card) under one `.section` in the `#host` div; a .badge in cards 2 and
/// 40 when there are that many, a .flag in card 7's byline. `cards`,
/// `titles` and `buttons` on the global, and `same(got, selector)`, which
/// throws unless `got` is every element matches() accepts, in tree order.
fn openCards(comptime cards: usize) !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(std.fmt.comptimePrint(
        \\function card(i) {{
        \\  return '<div class="card" id="card' + i + '">' +
        \\    '<h3 class="title"><a href="#a' + i + '">Headline ' + i + '</a></h3>' +
        \\    '<p class="meta"><span>by someone</span> <time>today</time></p>' +
        \\    '<ul class="list"><li><a class="btn">a</a></li><li><a class="btn">b</a></li><li><a class="btn">c</a></li></ul>' +
        \\    '</div>';
        \\}}
        \\let html = '<div id="host"><div class="section" id="section">';
        \\for (let i = 0; i < {d}; i++) html += card(i);
        \\document.body.innerHTML = html + '</div></div>';
        \\globalThis.cards = Array.from(document.querySelectorAll('.card'));
        \\globalThis.titles = Array.from(document.querySelectorAll('.title'));
        \\globalThis.buttons = Array.from(document.querySelectorAll('.btn'));
        \\if (cards.length > 2) cards[2].querySelector('time').classList.add('badge');
        \\if (cards.length > 40) cards[40].querySelector('li').classList.add('badge');
        \\if (cards.length > 7) cards[7].querySelector('.meta span').classList.add('flag');
        \\document.body.innerText.length;
        \\globalThis.same = (got, selector) => {{
        \\  const want = Array.from(document.querySelectorAll('*')).filter(e => e.matches(selector));
        \\  got = Array.from(got);
        \\  if (got.length !== want.length || got.some((e, i) => e !== want[i])) throw new Error(selector + ': ' + got.length + ' found, ' + want.length + ' match');
        \\}};
    , .{cards}));
    return page;
}

fn expectCounts(what: []const u8, got: Counts, evaluations: usize, hits: usize) !void {
    if (got.evaluations != evaluations or got.hits != hits)
        std.debug.print("{s}: {d} walks (want {d}), {d} kept answers (want {d}), {d} recent, {d} allocations\n", .{ what, got.evaluations, evaluations, got.hits, hits, got.recent_hits, got.allocations });
    try testing.expectEqual(evaluations, got.evaluations);
    try testing.expectEqual(hits, got.hits);
}

fn secondAllNewQueryAllocatesNothing() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(250);
    defer page.close();
    const query = "globalThis.found = document.querySelectorAll('.card:nth-child(2 of :has(.nope)) .title');";
    // The document's first such query may make its table.
    _ = try countsDuring(page, query);
    const second = try countsDuring(page, query);
    // Every card asked once by its own title, none twice: 250 walks, no
    // kept answer read - and nothing allocated for them.
    try expectCounts("all-new, second query", second, 250, 0);
    if (second.allocations != 0) std.debug.print("all-new, second query: {d} allocations\n", .{second.allocations});
    try testing.expectEqual(@as(usize, 0), second.allocations);
    // The table that held them is kept for the next query (250 entries at
    // most half full: 1,024 slots).
    try testing.expectEqual(@as(usize, 1024), dom.selector_matching.queryHasStats(documentOf(page)).retained_slots);
    try page.run("same(found, '.card:nth-child(2 of :has(.nope)) .title'); if (found.length !== 0) throw new Error(found.length + ' found');");
}

test "a second query whose :has() anchors are all new allocates nothing" {
    try helpers.onFreshThread(secondAllNewQueryAllocatesNothing);
}

fn oneSectionOneWalkAQuery() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(250);
    defer page.close();
    // #622's reuse: every title asks the same section. Twice: each query
    // walks it once - a result kept by the first is not the second's.
    for (0..2) |_| {
        const during = try countsDuring(page, "globalThis.found = document.querySelectorAll('.section:has(.flag) .title');");
        try expectCounts(".section:has(.flag) .title", during, 1, 249);
        // Every title after the first is answered by the most-recent check,
        // with no hash and no probe ([ruling has2-6]).
        try testing.expectEqual(@as(usize, 249), during.recent_hits);
        try page.run("same(found, '.section:has(.flag) .title'); if (found.length !== 250) throw new Error(found.length + ' titles');");
    }
}

test "every title asking one section: one walk a query, every other title answered from it by the most-recent check" {
    try helpers.onFreshThread(oneSectionOneWalkAQuery);
}

fn nestedAnchorsOutOfOrder() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(250);
    defer page.close();
    // Each title asks its card, then the section, then the host: the
    // section and the host are asked again only after another anchor.
    const during = try countsDuring(page, "globalThis.found = document.querySelectorAll('div:has(.nope) .title');");
    try expectCounts("div:has(.nope) .title", during, 252, 2 * 249);
    try page.run("same(found, 'div:has(.nope) .title'); if (found.length !== 0) throw new Error(found.length + ' found');");
}

test "nested anchors asked out of order are each walked once a query" {
    try helpers.onFreshThread(nestedAnchorsOutOfOrder);
}

fn nthOfRecountsFromKeptAnswers() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(250);
    defer page.close();
    // Cards 2 and 40 have a badge: card 2 recounts cards 0-1, card 40
    // recounts cards 0-39 - every one of them asked before, by its title.
    const during = try countsDuring(page, "globalThis.found = document.querySelectorAll('.card:nth-child(2 of :has(.badge)) .title');");
    try expectCounts(".card:nth-child(2 of :has(.badge)) .title", during, 250, 42);
    try page.run(
        \\same(found, '.card:nth-child(2 of :has(.badge)) .title');
        \\if (found.length !== 1 || found[0] !== titles[40]) throw new Error('the second card with a badge: ' + found.length);
    );
}

test ":nth-child(of :has()) recounts its siblings from the answers its query kept" {
    try helpers.onFreshThread(nthOfRecountsFromKeptAnswers);
}

fn noResultCrossesQueries() !void {
    // (The oracle walks the section for each of its elements, so fifty cards are a twenty-fifth of 250; the 41st has the second badge.)
    const page = try openCards(50);
    defer page.close();
    // The same selector texts - the same parsed lists, so the same keys -
    // before and after each change; every answer against matches().
    try page.run(
        \\const selectors = ['.card:has(.badge) .title', '.section:has(.flag) .title', '.card:nth-child(2 of :has(.badge)) .title',
        \\  'div:has(.badge) > ul', '.card:has(+ .card .badge) .btn'];
        \\const check = (when) => {
        \\  for (const s of selectors) {
        \\    same(document.querySelectorAll(s), s);
        \\    const first = document.querySelector(s);
        \\    const all = document.querySelectorAll(s);
        \\    if (first !== (all[0] || null)) throw new Error(when + ': querySelector(' + s + ')');
        \\  }
        \\};
        \\check('first');
        \\check('again, nothing changed');
        \\cards[5].querySelector('a').classList.add('badge');
        \\check('a badge added to card 5');
        \\cards[2].querySelector('time').classList.remove('badge');
        \\check('card 2 lost its badge');
        \\cards[7].querySelector('.flag').classList.remove('flag');
        \\check('the flag removed');
        \\cards[30].remove();
        \\cards[35].append(cards[30]);
        \\check('card 30 moved into card 35');
        \\cards[5].querySelector('.badge').remove();
        \\check('card 5 lost its badge');
    );
}

test "no :has() result crosses queries: the same selectors after each DOM change answer as matches() does" {
    try helpers.onFreshThread(noResultCrossesQueries);
}

fn largeQueryLeavesNoTableOverTheBound() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(600);
    defer page.close();
    // 600 anchors outgrow 1,024 slots (at most half full): the query's
    // table is freed at its end, not kept.
    const during = try countsDuring(page, "globalThis.found = document.querySelectorAll('.card:has(.nope) .title');");
    try expectCounts(".card:has(.nope) .title over 600 cards", during, 600, 0);
    try testing.expect(dom.selector_matching.queryHasStats(documentOf(page)).retained_slots <= 1024);
    try page.run("same(found, '.card:has(.nope) .title'); if (found.length !== 0) throw new Error(found.length + ' found');");
}

test "a query of more than 512 anchors leaves no table over the bound" {
    try helpers.onFreshThread(largeQueryLeavesNoTableOverTheBound);
}

fn epochWraps() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try openCards(250);
    defer page.close();
    const document = documentOf(page);
    // A first query makes the table; the next ones restart it across the
    // epoch's last values and its wrap.
    try page.run("document.querySelectorAll('.card:has(.badge) .title');");
    dom.selector_matching.setQueryHasEpoch(document, std.math.maxInt(u32) - 1);
    try page.run(
        \\const s = '.card:has(.badge) .title';
        \\same(document.querySelectorAll(s), s);
        \\cards[9].querySelector('span').classList.add('badge');
        \\same(document.querySelectorAll(s), s);
        \\cards[40].querySelector('.badge').classList.remove('badge');
        \\same(document.querySelectorAll(s), s);
        \\same(document.querySelectorAll('.section:has(.flag) .title'), '.section:has(.flag) .title');
    );
    const stats = dom.selector_matching.queryHasStats(document);
    try testing.expectEqual(@as(usize, 1), stats.wraps);
    try testing.expect(stats.epoch < 16);
}

test "queries across the epoch's wrap answer as matches() does" {
    try helpers.onFreshThread(epochWraps);
}

fn closestInsideMatchesLoop() !void {
    const page = try openCards(250);
    defer page.close();
    // The nearest a query comes to starting inside another: closest() and
    // querySelectorAll called between matches() calls on the same
    // elements, each answer against the ancestors matches() accepts.
    try page.run(
        \\const selectors = ['.section:has(.flag) li', 'div:has(.badge) > ul', '.card:nth-child(2 of :has(.badge)) *', 'div:has(.nope) a'];
        \\const answers = selectors.map((s) => {
        \\  same(document.querySelectorAll(s + ' a'), s + ' a');
        \\  return document.querySelector(s + ' a');
        \\});
        \\for (let i = 0; i < buttons.length; i += 7) {
        \\  const b = buttons[i];
        \\  selectors.forEach((s, j) => {
        \\    let want = null;
        \\    for (let e = b; e; e = e.parentElement) {
        \\      if (e.matches(s)) { want = e; break; }
        \\      if (document.querySelector(s + ' a') !== answers[j]) throw new Error('querySelector(' + s + ' a) between matches() calls');
        \\    }
        \\    if (b.closest(s) !== want) throw new Error('closest(' + s + ') from button ' + i);
        \\  });
        \\}
    );
}

test "closest() and querySelectorAll() called between matches() calls answer as matches() does" {
    try helpers.onFreshThread(closestInsideMatchesLoop);
}

fn tableGoesWithItsDocument() !void {
    const page = try openCards(250);
    defer page.close();
    // The page's document grows its table, and so does a document made by
    // script, which is then dropped and collected; std.testing.allocator
    // fails the test if either table outlives its document.
    try page.run(
        \\document.querySelectorAll('.card:has(.nope) .title');
        \\(() => {
        \\  const d = document.implementation.createHTMLDocument('');
        \\  let html = '<div class="section">';
        \\  for (let i = 0; i < 300; i++) html += '<div class="card"><h3 class="title">t</h3><p><span>s</span></p></div>';
        \\  d.body.innerHTML = html + '</div>';
        \\  if (d.querySelectorAll('.card:has(.nope) .title').length !== 0) throw new Error('made document');
        \\  if (d.querySelectorAll('.card:has(span) .title').length !== 300) throw new Error('made document, matches');
        \\})();
        \\collectNow();
    );
}

test "a document's :has() table goes with the document" {
    try helpers.onFreshThread(tableGoesWithItsDocument);
}

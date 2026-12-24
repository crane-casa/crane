//! Lane sel667 round 5 (GitHub #565, GitHub #689, [rulings sel667-30,
//! sel667-31] R5-3): the document's query index lists elements by TAG NAME
//! for a selector whose subject compound has nothing else it keys
//! (`li:first-child`, `em:only-child`, `li:not(.hot)`), and by the class of
//! an `:nth-child(An+B of S)` argument.
//! - Counted (dom.query_index.Stats): a list is made only once the queries
//!   for it visited, at one tree version, as many elements as making it does
//!   (GitHub #743, [ruling sel667-33]: one rule for names, classes and
//!   attributes) - one walk of the whole document, several of an ancestor's
//!   subtrees, many that ended early; an element's own query for a name
//!   makes none. A querySelectorAll that walks for a list it
//!   paid for collects it as it goes.
//! - Of a tag list and the subtrees an ancestor compound names (R4), the
//!   smaller one is read.
//! - Every answer is matches()'s, over random trees with foreign, prefixed
//!   and upper-case names, shadow trees and template contents.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

const Stats = dom.query_index.Stats;

fn stats(page: helpers.Page) Stats {
    return dom.tree_ordered_map.queryIndexStats(page.browser.current_context.?.document_instance.?);
}

/// Lets go of every list, and of what the queries so far paid: a page's
/// changes let go of none by themselves (GitHub #566, #743).
fn drop(page: helpers.Page) void {
    dom.tree_ordered_map.releaseQueryIndex(page.browser.current_context.?.document_instance.?);
}

fn expectStats(page: helpers.Page, wanted: Stats) !void {
    try std.testing.expectEqual(wanted, stats(page));
}

/// `want(selector)`: the elements matches() accepts, in tree order.
/// `same(selector)`: querySelectorAll's answer, and querySelector's, are
/// those, asked three times at one tree version - the walk, the lists made,
/// the lists read again - and from an element too.
const same =
    \\globalThis.want = (scope, selector) => [...scope.querySelectorAll('*')].filter((e) => e.matches(selector));
    \\globalThis.same = (selector) => {
    \\  const show = (list) => list.length + ': ' + list.slice(0, 8).map((e) => e.nodeName + '#' + e.id + '.' + e.getAttribute('class')).join(' ');
    \\  for (const scope of [document, document, document, document.getElementById('scope')].filter(Boolean)) {
    \\    const wanted = want(scope, selector), got = [...scope.querySelectorAll(selector)];
    \\    if (got.length !== wanted.length || got.some((e, i) => e !== wanted[i])) throw new Error(selector + '\ngot ' + show(got) + '\nwant ' + show(wanted));
    \\    if (scope.querySelector(selector) !== (wanted[0] ?? null)) throw new Error('querySelector ' + selector);
    \\  }
    \\};
    \\0
;

/// 50 items in 10 lists: every item a class of its place, one in five hot;
/// then a sidebar of 5 links beside 60 others.
const page_html =
    \\{
    \\  let html = '<div id="scope">';
    \\  for (let i = 0; i < 10; i++) {
    \\    html += '<ul>';
    \\    for (let j = 0; j < 5; j++) html += '<li class="item' + (j === i % 5 ? ' hot' : '') + '"><b>x</b></li>';
    \\    html += '</ul>';
    \\  }
    \\  html += '</div><div class="side">' + '<a>s</a>'.repeat(5) + '</div><div class="all"><p>' + '<a>t</a><i>u</i><i>v</i>'.repeat(60) + '</p></div>';
    \\  document.body.innerHTML = html;
    \\}
    \\0
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(same);
    try page.run(page_html);
    return page;
}

/// The number `script` must answer.
fn expectAnswer(page: helpers.Page, comptime script: []const u8, comptime wanted: []const u8) !void {
    try page.run("{ const got = " ++ script ++ "; if (got !== " ++ wanted ++ ") throw new Error(" ++ "`" ++ script ++ ": ${got}`" ++ "); } 0");
}

fn asked() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // The first walk to the end asks; the second query collects the list as
    // it walks, and the later ones read it.
    try expectAnswer(page, "document.querySelectorAll('li:first-child').length", "10");
    try expectStats(page, .{});
    try expectAnswer(page, "document.querySelectorAll('li:first-child').length", "10");
    try expectStats(page, .{ .lists = 1, .nodes = 50 });
    // Any selector whose subject is that name and nothing the index keys
    // reads it, querySelector and a bare type selector too.
    try expectAnswer(page, "document.querySelectorAll('li:nth-of-type(2n)').length", "20");
    try expectAnswer(page, "document.querySelectorAll('li:not(.hot)').length", "40");
    try expectAnswer(page, "document.querySelectorAll('ul > li').length", "50");
    try expectAnswer(page, "document.querySelector('li:last-child').textContent", "'x'");
    try expectAnswer(page, "document.querySelectorAll('li').length", "50");
    try expectStats(page, .{ .lists = 1, .nodes = 50, .tag_reads = 5 });
    // A name no element has: an empty list, asked for by a miss.
    try expectAnswer(page, "document.querySelector('nav:first-child')", "null");
    try expectAnswer(page, "document.querySelector('nav:first-child')", "null");
    try expectStats(page, .{ .lists = 2, .nodes = 50, .tag_reads = 6 });
    // A subject with a class: its list, no tag's.
    try expectAnswer(page, "document.querySelectorAll('b:first-child').length", "50");
    try expectAnswer(page, "document.querySelectorAll('li.hot:first-child').length", "2");
    try expectAnswer(page, "document.querySelectorAll('li.hot:first-child').length", "2");
    try expectStats(page, .{ .lists = 3, .nodes = 60, .tag_reads = 6 });
    // A new one is noted on its name's list alone, which the next query reads
    // with it (tests/dom/sel667_index_follows_test.zig).
    try page.run("document.body.append(document.createElement('li')); 0");
    try expectStats(page, .{ .lists = 3, .nodes = 60, .tag_reads = 6, .notes = 1 });
    try expectAnswer(page, "document.querySelectorAll('li:nth-of-type(1)').length", "11");
    try expectStats(page, .{ .lists = 3, .nodes = 61, .tag_reads = 7 });
}

test "a selector whose subject is a tag name alone reads the name's list, collected at the second ask" {
    try helpers.onFreshThread(asked);
}

fn notAsked() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // A query that ends early walked little: it asks for nothing.
    try page.run("for (let i = 0; i < 5; i++) document.querySelector('li:first-child'); 0");
    // An element's own query asks for nothing.
    try page.run("for (let i = 0; i < 5; i++) document.querySelector('ul').querySelectorAll('li:first-child'); 0");
    // Nor does one of a class, however often: finding a list costs what
    // walking its ten elements does.
    try page.run("for (let i = 0; i < 300; i++) if (document.querySelector('ul').querySelectorAll('.hot').length !== 1) throw new Error('.hot'); 0");
    try expectStats(page, .{});
    // With more than a few elements in it it reads a short list there is, for
    // those inside it, and walks its own subtree when the list is long.
    try page.run("for (let i = 0; i < 2; i++) { document.querySelectorAll('li:first-child'); document.querySelectorAll('i:first-child'); } 0");
    try expectStats(page, .{ .lists = 2, .nodes = 50 + 120 });
    try expectAnswer(page, "document.querySelector('ul').querySelectorAll('li:not(.hot)').length", "4");
    try expectStats(page, .{ .lists = 2, .nodes = 50 + 120 });
    try expectAnswer(page, "document.body.querySelectorAll('li:not(.hot)').length", "40");
    try expectStats(page, .{ .lists = 2, .nodes = 50 + 120, .tag_reads = 1 });
    try expectAnswer(page, "document.querySelector('.all').querySelectorAll('i:not(.hot)').length", "120");
    try expectStats(page, .{ .lists = 2, .nodes = 50 + 120, .tag_reads = 1 });
}

test "a query that ends early and an element's query make no tag list" {
    try helpers.onFreshThread(notAsked);
}

fn paidFor() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // A query that meets its element at once visits a few of the 302: asked
    // twice after every change, by a class, an attribute, an ancestor's
    // class, or from an element for its own subtree, it makes no list.
    inline for (.{ "document.querySelector('.hot')", "document.querySelector('[id]')", "document.querySelector('#scope .hot')", "document.querySelector('.item > b')", "document.querySelector('ul').querySelector('.item')" }) |query| {
        try page.run("for (let i = 0; i < 6; i++) { if (i % 2 === 0) document.body.title = 't' + i; if (!" ++ query ++ ") throw new Error(`" ++ query ++ "`); } 0");
        try expectStats(page, .{});
    }
    // .all is the 121st element: its list comes once a few such queries
    // visited as many as the document has nodes, and the last ones read it.
    try page.run("for (let i = 0; i < 2; i++) document.querySelector('.all'); 0");
    try expectStats(page, .{});
    try page.run("for (let i = 0; i < 5; i++) if (document.querySelector('.all').className !== 'all') throw new Error('all'); 0");
    try expectStats(page, .{ .lists = 1, .nodes = 1 });
    // A walk of the whole document pays at once.
    try expectAnswer(page, "document.querySelectorAll('.hot').length", "10");
    try expectStats(page, .{ .lists = 1, .nodes = 1 });
    try expectAnswer(page, "document.querySelectorAll('.hot').length", "10");
    try expectStats(page, .{ .lists = 2, .nodes = 1 + 10 });
    // One walk pays for one making: .hot.item's for both its lists made
    // together, or for the one that is asked for first. (querySelector: a
    // querySelectorAll collects its list and needs no making; and with
    // selectors no query asked yet, `endsEarly`.)
    drop(page);
    try page.run("for (let i = 0; i < 2; i++) document.querySelectorAll('.hot.item'); 0");
    try expectStats(page, .{ .lists = 2, .nodes = 10 + 50 });
    drop(page);
    try page.run("document.querySelectorAll('.hot.item'); document.querySelector('li.hot'); document.querySelector('li.item'); 0");
    try expectStats(page, .{ .lists = 1, .nodes = 10 });
    try page.run("document.querySelectorAll('.item'); 0");
    try expectStats(page, .{ .lists = 2, .nodes = 10 + 50 });
    // A shadow tree's queries pay for none of the document's lists, whose
    // elements are not theirs.
    drop(page);
    try page.run(
        \\{
        \\  const root = document.querySelector('.side').attachShadow({ mode: 'open' });
        \\  root.innerHTML = '<ul>' + '<li class="hot"><b></b></li>'.repeat(40) + '</ul>';
        \\  for (let i = 0; i < 30; i++) for (const s of ['li:first-child', '.hot', '.hot > b', '[class]']) if (!root.querySelectorAll(s).length || !root.querySelector('ul').querySelectorAll(s).length) throw new Error(s);
        \\  document.querySelectorAll('li:first-child');
        \\}
        \\0
    );
    try expectStats(page, .{});
}

test "a list is made once the queries that asked for it visited what making it does" {
    try helpers.onFreshThread(paidFor);
}

/// [ruling sel667-33] condition 4: at every query of a run, the elements its
/// walks and the lists' making visited are at most twice what its walks
/// would have visited with no list. A target late in the tree pays in few
/// queries and leaves the list little use; one that just misses the bound
/// pays once more.
fn atMostTwice() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    const elements = 302;
    // What the queries must pay.
    const nodes = dom.refcount.documentCounts(document).?.referencing_nodes;
    inline for (.{ 8, 9, 20, 60, 110, 121, 180, 260, 301 }) |place| {
        // The element at `place` in tree order, 1 the first.
        try page.run(std.fmt.comptimePrint("document.querySelectorAll('.target').forEach((e) => e.classList.remove('target')); document.querySelectorAll('*')[{d} - 1].classList.add('target'); 0", .{place}));
        drop(page);
        const before = dom.tree_ordered_map.queryStats(document);
        const asks = nodes / place + 3;
        // The first query after one that ended early (at 8) tries that
        // first, once.
        const tried: usize = if (place == 9) 8 else 0;
        for (1..asks + 1) |count| {
            try page.run("if (!document.querySelector('.target')) throw new Error('target'); 0");
            const now = dom.tree_ordered_map.queryStats(document);
            const visited = now.visited - before.visited;
            const listed = now.listed - before.listed;
            try std.testing.expect(visited + listed <= 2 * place * count);
            // Walked until paid, then read; a walk of 8 or fewer pays for
            // nothing.
            const walks = if (place <= 8) count else std.math.divCeil(usize, nodes, place) catch unreachable;
            try std.testing.expectEqual(tried + place * @min(count, walks), visited);
            try std.testing.expectEqual(@as(usize, if (count > walks) elements else 0), listed);
        }
    }
}

test "queries never visit more than twice what they would without a list" {
    try helpers.onFreshThread(atMostTwice);
}

/// A querySelector that ended at the first elements it met is asked again,
/// most often, for the same: it walks those first and looks for no list. When
/// it does not end there it goes on as any other query, and the next one of
/// its text no longer tries.
fn endsEarly() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    const Counts = struct { visited: usize, first: usize };
    const count = struct {
        fn of(doc: anytype) Counts {
            const now = dom.tree_ordered_map.queryStats(doc);
            return .{ .visited = now.visited, .first = now.walked_first };
        }
    }.of;
    // The first link is the 116th element; then one stands before the page.
    inline for (.{ "a", "a:first-child", "a[class], a", ".side a, a", ":root a" }) |selector| {
        drop(page);
        const ask = "if (document.querySelector('" ++ selector ++ "') !== document.getElementsByTagName('a')[0]) throw new Error(`" ++ selector ++ "`); 0";
        var before = count(document);
        try page.run(ask);
        // Not early: nothing is tried, now or at the next.
        try page.run(ask);
        try std.testing.expectEqual(before.first, count(document).first);
        try page.run("document.body.prepend(document.createElement('a')); 0");
        before = count(document);
        // Early: the next ones walk to it and end.
        try page.run(ask);
        try std.testing.expectEqual(before.first, count(document).first);
        const early = count(document).visited - before.visited;
        try std.testing.expectEqual(4, early);
        try page.run("document.body.title = 'e'; 0");
        for (0..3) |_| try page.run(ask);
        try std.testing.expectEqual(Counts{ .visited = before.visited + 4 * early, .first = before.first + 3 }, count(document));
        // Gone again: one try of 8 elements, then the walk, and no other
        // try.
        try page.run("document.querySelector('a').remove(); 0");
        before = count(document);
        try page.run(ask);
        const missed = count(document);
        try std.testing.expectEqual(before.first + 1, missed.first);
        try std.testing.expect(missed.visited == before.visited + 8 + 116);
        try page.run(ask);
        try std.testing.expectEqual(missed.first, count(document).first);
    }
    // A try that fails where a list answers: the queries after it read the
    // list, and try nothing.
    try page.run(
        \\{
        \\  const moved = document.createElement('i');
        \\  moved.className = 'moved';
        \\  document.body.prepend(moved);
        \\  if (document.querySelector('.moved') !== moved) throw new Error('.moved');
        \\  document.body.append(moved);
        \\  for (let i = 0; i < 3; i++) if (document.querySelectorAll('.moved').length !== 1) throw new Error('.moved');
        \\}
        \\0
    );
    const moved = count(document);
    for (0..3) |_| try page.run("if (document.querySelector('.moved') !== document.body.lastChild) throw new Error('.moved'); 0");
    try std.testing.expectEqual(Counts{ .visited = moved.visited + 8, .first = moved.first + 1 }, count(document));
    // An element's own query tries 64 of its descendants, and one with no
    // more than those is answered by the try.
    try page.run("for (let i = 0; i < 3; i++) if (document.querySelector('ul').querySelector('nav')) throw new Error('nav'); 0");
    const before = count(document);
    try page.run("if (document.querySelector('ul').querySelector('nav')) throw new Error('nav'); 0");
    // The `ul` is the fifth element, and it has ten.
    try std.testing.expectEqual(Counts{ .visited = before.visited + 5 + 10, .first = before.first + 2 }, count(document));
}

test "a querySelector whose text ended early walks a few elements before it looks for a list" {
    try helpers.onFreshThread(endsEarly);
}

/// The second querySelectorAll visits what it would without lists, and no
/// more: the walk that paid for a list collects it, by a class or a name,
/// alone or with more to test, whatever stands left of it.
fn collected() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    const document = page.browser.current_context.?.document_instance.?;
    const elements = 302;
    inline for (.{ "li", "li:first-child", "ul > li:not(.hot)", ".hot", ".hot:first-child", "ul > .item", ".side a", "ul .item" }) |selector| {
        // An ancestor's class asks for its list as well, which only a walk of
        // the index's own makes.
        const own = comptime !std.mem.eql(u8, selector, ".side a");
        drop(page);
        try page.run("document.querySelectorAll('" ++ selector ++ "'); 0");
        const before = dom.tree_ordered_map.queryStats(document);
        const first = stats(page);
        try page.run("document.querySelectorAll('" ++ selector ++ "'); 0");
        const after = dom.tree_ordered_map.queryStats(document);
        try std.testing.expectEqual(@as(usize, 0), first.lists);
        try std.testing.expectEqual(@as(usize, if (own) 1 else 2), stats(page).lists);
        try std.testing.expectEqual(@as(usize, if (own) elements else 5), after.visited - before.visited);
        try std.testing.expectEqual(@as(usize, if (own) 0 else elements), after.listed - before.listed);
        // The third reads the list.
        try page.run("document.querySelectorAll('" ++ selector ++ "'); 0");
        const third = dom.tree_ordered_map.queryStats(document);
        try std.testing.expectEqual(@as(usize, if (own) 0 else 5), third.visited - after.visited);
    }
}

test "a querySelectorAll that paid for its list collects it as it walks" {
    try helpers.onFreshThread(collected);
}

fn smaller() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // 65 links, 5 of them under .side: its subtree. The walk asks for the
    // name and for the class; the second query makes both lists.
    inline for (0..3) |_| try expectAnswer(page, "document.querySelectorAll('.side a').length", "5");
    try expectStats(page, .{ .lists = 2, .nodes = 65 + 1, .root_reads = 2 });
    // 181 elements under .all, 65 links: the links. The class's list waits
    // until those queries read as many elements as the document has nodes
    // (538: nine queries), and then .all's subtree is no shorter.
    inline for (0..9) |_| try expectAnswer(page, "document.querySelectorAll('.all a').length", "60");
    try expectStats(page, .{ .lists = 2, .nodes = 65 + 1, .root_reads = 2, .tag_reads = 9 });
    try expectAnswer(page, "document.querySelectorAll('.all a').length", "60");
    try expectStats(page, .{ .lists = 3, .nodes = 65 + 1 + 1, .root_reads = 2, .tag_reads = 10 });
    // The other way round the shorter list comes too: .side's five links,
    // once queries that read all 65 paid for it.
    drop(page);
    try page.run("for (let i = 0; i < 2; i++) document.querySelectorAll('a'); 0");
    inline for (0..9) |_| try expectAnswer(page, "document.querySelectorAll('.side a').length", "5");
    try expectStats(page, .{ .lists = 1, .nodes = 65, .tag_reads = 9 });
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('.side a').length", "5");
    try expectStats(page, .{ .lists = 2, .nodes = 65 + 1, .tag_reads = 9, .root_reads = 2 });
    // What .all holds was counted as far as the 65 links are many; against
    // the 120 <i> it is counted again.
    drop(page);
    try page.run("for (let i = 0; i < 2; i++) for (const s of ['.all', 'a', 'i']) document.querySelectorAll(s); 0");
    try expectStats(page, .{ .lists = 3, .nodes = 1 + 65 + 120 });
    try expectAnswer(page, "document.querySelectorAll('.all a').length", "60");
    try expectAnswer(page, "document.querySelectorAll('.all i').length", "120");
    try expectStats(page, .{ .lists = 3, .nodes = 1 + 65 + 120, .tag_reads = 2 });
    // And it is counted for each value of an attribute: 181 below one, 5
    // below the other.
    drop(page);
    try page.run("document.querySelector('.all').dataset.k = 'all'; document.querySelector('.side').dataset.k = 'side'; for (let i = 0; i < 2; i++) for (const s of ['[data-k]', 'a']) document.querySelectorAll(s); document.querySelector('[data-k]'); 0");
    try expectStats(page, .{ .lists = 2, .nodes = 2 + 65 });
    try expectAnswer(page, "document.querySelectorAll('[data-k=all] a').length", "60");
    try expectAnswer(page, "document.querySelectorAll('[data-k=side] a').length", "5");
    try expectStats(page, .{ .lists = 2, .nodes = 2 + 65, .values = 2, .tag_reads = 1, .root_reads = 1 });
    // No list of the name yet, but the class's: its subtrees until they
    // visited as many elements as the document has nodes (302 elements and
    // 235 texts, beside its doctype). 181 are under .all: three times.
    drop(page);
    try page.run("for (let i = 0; i < 2; i++) document.querySelectorAll('.all'); 0");
    try expectAnswer(page, "document.querySelectorAll('.all').length + document.querySelectorAll('*').length", "303");
    try expectStats(page, .{ .lists = 1, .nodes = 1 });
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('.all a').length", "60");
    try expectStats(page, .{ .lists = 1, .nodes = 1, .root_reads = 2 });
    inline for (0..3) |_| try expectAnswer(page, "document.querySelectorAll('.all a').length", "60");
    try expectStats(page, .{ .lists = 2, .nodes = 1 + 65, .root_reads = 3, .tag_reads = 2 });
    // 5 under .side: a page that reads those alone makes no list of 65.
    drop(page);
    try page.run("for (let i = 0; i < 2; i++) document.querySelectorAll('.side'); 0");
    inline for (0..20) |_| try expectAnswer(page, "document.querySelectorAll('.side a').length", "5");
    try expectStats(page, .{ .lists = 1, .nodes = 1, .root_reads = 20 });
}

test "of a tag's list and an ancestor's subtrees the smaller is read" {
    try helpers.onFreshThread(smaller);
}

/// A class selector no token can be - a space in its name - names no
/// element, one with no class among them.
fn noToken() !void {
    const page = try open();
    defer page.close();
    try page.run(
        \\{
        \\  for (const s of ['.a\\ b', '.a\\ b:first-child', 'li.a\\ b', 'ul .a\\ b', '.a\\ b li']) for (let i = 0; i < 3; i++) {
        \\    if (document.querySelector(s) || document.querySelectorAll(s).length) throw new Error(s);
        \\  }
        \\  if (document.querySelector('b').closest('.a\\ b')) throw new Error('closest');
        \\}
        \\0
    );
}

test "a class name with a space in it names no element" {
    try helpers.onFreshThread(noToken);
}

fn nthOf() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // The element an :nth-child(... of S) matches is one S matches.
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('li:nth-child(1 of .hot)').length", "10");
    try expectStats(page, .{ .lists = 1, .nodes = 10 });
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('li:nth-last-child(1 of .nope)').length", "0");
    try expectStats(page, .{ .lists = 2, .nodes = 10 });
    // Not one of two arguments, nor of an argument with a combinator: the
    // name's list.
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('li:nth-child(1 of .hot, .item)').length", "10");
    inline for (0..2) |_| try expectAnswer(page, "document.querySelectorAll('li:nth-child(1 of ul .item)').length", "10");
    try expectStats(page, .{ .lists = 3, .nodes = 10 + 50, .tag_reads = 2 });
}

test "an :nth-child() of a class reads that class's list" {
    try helpers.onFreshThread(nthOf);
}

/// Trees of few names - HTML, SVG, MathML, no namespace, a prefix, upper
/// case, custom elements - with shadow trees and template contents, and
/// selectors with a type selector or an :nth-child(of) subject. The tree
/// changes between rounds: a name's last element goes and comes back.
const random =
    \\{
    \\  let seed = 565689;
    \\  const next = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return (seed >>> 8) % n; };
    \\  const pick = (list) => list[next(list.length)];
    \\  const svg = 'http://www.w3.org/2000/svg', html = 'http://www.w3.org/1999/xhtml';
    \\  const make = [
    \\    () => document.createElement('li'), () => document.createElement('li'), () => document.createElement('a'), () => document.createElement('ul'),
    \\    () => document.createElementNS(svg, 'a'), () => document.createElementNS(svg, 'LI'), () => document.createElementNS(null, 'li'), () => document.createElementNS('urn:x', 'p:li'),
    \\    () => document.createElementNS(html, 'LI'), () => document.createElementNS(html, 'h:a'), () => document.createElement('x-long-element-name'), () => document.createElementNS(svg, 'linearGradient'),
    \\    () => { const t = document.createElement('template'); t.innerHTML = '<li class="a b"><a></a></li>'; return t; },
    \\    () => { const d = document.createElement('div'); d.attachShadow({ mode: 'open' }).innerHTML = '<li class="a"><a class="b"></a></li><slot></slot>'; return d; },
    \\  ];
    \\  const names = ['li', 'a', 'ul', 'LI', 'A', 'x-long-element-name', 'X-Long-Element-Name', 'linearGradient', 'lineargradient', 'gone', 'template', 'div', 'svg|li', '*|li', '|li'];
    \\  const classes = ['a', 'b', 'c'];
    \\  let made = 0;
    \\  const grow = (parent, depth) => {
    \\    for (let i = next(4) + 1; i > 0 && made < 300; i--) {
    \\      const e = pick(make)();
    \\      if (next(3)) e.setAttribute('class', [pick(classes), pick(classes)].slice(next(2)).join(' '));
    \\      if (!next(4)) e.setAttribute('data-k', pick(['v', 'V', 'w']));
    \\      if (!next(4)) e.setAttribute('type', pick(['text', 'TEXT']));
    \\      e.id = 'n' + made++;
    \\      parent.append(e, 't');
    \\      if (depth < 10 && next(5)) grow(e, depth + 1);
    \\    }
    \\  };
    \\  const argument = () => pick(['.a', '.b', '.c.a', '.none', 'li.a', '.a, .b', 'ul .a', '[data-k=v]', '[data-k=v i]', '[type=text]', '[*|data-k]', ':not(.a)', ':is(.a)', 'li', ':has(.a)', ':host', '.none, :host']);
    \\  const pseudo = () => pick([':first-child', ':last-child', ':only-child', ':nth-of-type(2n)', ':not(.a)', ':not(.none)', ':not(.none, li)', ':has(.a)', ':has(.none)', ':has(> li)', ':not(:has(.none))', ':is(li, a)', ':where(.a)', ':where(.none)', ':is(.none, a)', ':empty', ':host', ':host(.none)', ':is(.none, :host)', ':root']);
    \\  const compound = () => {
    \\    let s = pick(names.concat(names, ['', '*'])).replace('svg|', '*|');
    \\    if (next(2)) s += pseudo();
    \\    if (!next(3)) s += ':nth-' + pick(['', 'last-']) + 'child(' + pick(['1', 'odd', '2n', 'n']) + (next(4) ? ' of ' + argument() : '') + ')';
    \\    if (!next(6)) s += pick(['.a', '.none', '[data-k]', '[data-k=v]', '[type=text]', '[none]']);
    \\    return s || pick(names).replace('svg|', '*|');
    \\  };
    \\  const shadows = () => [...document.querySelectorAll('div')].map((d) => d.shadowRoot).filter(Boolean).slice(0, 2);
    \\  for (let round = 0; round < 4; round++) {
    \\    document.body.innerHTML = '<div id="scope"></div>';
    \\    made = 0;
    \\    while (made < 300) grow(made < 150 ? document.body : document.getElementById('scope'), 0);
    \\    for (let i = 0; i < 25; i++) {
    \\      let selector = compound();
    \\      for (let k = next(3); k > 0; k--) selector = compound() + pick([' ', ' ', ' > ', ' + ', ' ~ ']) + selector;
    \\      if (!next(8)) selector += ', ' + compound();
    \\      same(selector);
    \\      for (const root of shadows()) {
    \\        const wanted = want(root, selector), got = [...root.querySelectorAll(selector)];
    \\        if (got.length !== wanted.length || got.some((e, i) => e !== wanted[i])) throw new Error('shadow ' + selector + ': ' + got.length + ', want ' + wanted.length);
    \\      }
    \\      // A name's only element goes, then another name's comes.
    \\      if (!next(3)) { const e = document.createElement(pick(['gone', 'x-' + i, 'li'])); document.body.append(e); same(e.localName + ':last-child'); e.remove(); same(e.localName + ':last-child'); }
    \\    }
    \\  }
    \\}
    \\0
;

fn randomTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same);
    try page.run(random);
}

test "a tag list answers as matches() for random selectors over random trees" {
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
    try page.run(same);
    try page.run(random);
    // Classes compare without case: `.HOT` is no reason to read a list of
    // its own spelling.
    try page.run(page_html);
    try page.run("for (const s of ['li:nth-child(1 of .HOT)', 'li:nth-child(1 of .hot)', 'li:not(.HOT)', '.SIDE a']) { if (document.querySelectorAll(s).length === 0) throw new Error(s); same(s); } 0");
}

test "a tag list answers as matches() in quirks mode" {
    try helpers.onFreshThread(randomQuirks);
}

fn ancestorsOutside() !void {
    const page = try open();
    defer page.close();
    // An element's own query: the left compounds match above its subtree
    // ([ruling sel667-31] condition 2), or its root itself.
    try page.run(
        \\{
        \\  const all = document.querySelector('.all'), p = all.firstChild;
        \\  for (let i = 0; i < 3; i++) for (const s of ['.all a', '.all > p > a', 'body a', '.all p a', '.side a', 'p a']) {
        \\    document.querySelectorAll(s);
        \\    const wanted = want(p, s), got = p.querySelectorAll(s);
        \\    if (got.length !== wanted.length || got.length !== (s === '.side a' ? 0 : 60)) throw new Error(s + ': ' + got.length);
        \\  }
        \\}
        \\0
    );
}

test "an element's query answers when only its ancestors match the left compounds" {
    try helpers.onFreshThread(ancestorsOutside);
}

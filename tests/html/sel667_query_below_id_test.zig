//! Lane sel667 round 6 (GitHub #689): a query whose selector has an ID in the
//! compound beside its subject (`#x .a`, `section > #x.b > .a`) lets the one
//! element with that ID decide the combinators once, and tests each candidate
//! below it by the subject compound alone (dom.selector_matching.forEachBelowId).
//! - Debug builds count those candidates (`below_id`; dom.tree_ordered_map
//!   queryStats) and compare every answer with the plain matcher's.
//! - Every answer is matches()'s, from the document, from an element above the
//!   one with the ID, from that element, from one below it and from one beside
//!   it, in a shadow tree and in quirks mode.
//! - Two elements with the ID, an ID beside or above no neighbour of the
//!   subject, and a list of selectors take another path.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

fn belowId(page: helpers.Page) usize {
    return dom.tree_ordered_map.queryStats(page.browser.current_context.?.document_instance.?).below_id;
}

/// `same(selector)`: from the document and from every element of `from`,
/// querySelectorAll's answer and querySelector's are the elements matches()
/// accepts, asked twice at one tree version.
const same =
    \\globalThis.from = [];
    \\globalThis.same = (selector) => {
    \\  const show = (list) => list.length + ': ' + [...list].slice(0, 6).map((e) => e.localName + '.' + e.className).join(' ');
    \\  for (const scope of [document, document, ...from]) {
    \\    const want = [...scope.querySelectorAll('*')].filter((e) => e.matches(selector));
    \\    const got = [...scope.querySelectorAll(selector)];
    \\    if (got.length !== want.length || got.some((e, i) => e !== want[i])) throw new Error(selector + ' from ' + (scope.id || scope.nodeName) + '\ngot ' + show(got) + '\nwant ' + show(want));
    \\    if (scope.querySelector(selector) !== (want[0] ?? null)) throw new Error('querySelector ' + selector + ' from ' + (scope.id || scope.nodeName));
    \\  }
    \\};
;

/// One element with the ID x, elements that match a subject inside it, in
/// them, beside it and outside it.
const tree =
    \\document.body.innerHTML = '<section class="s" id="top"><p class="a b">out</p><div class="k" id="before"><i class="a"></i></div>' +
    \\  '<div class="k" id="x"><p class="a b" id="in"><i class="a">1</i><b class="b" data-k="v">2</b></p>text<p class="a">3</p><div class="s"><i class="a b">4</i></div></div>' +
    \\  '<p class="a" id="after"><i class="b">5</i></p></section>';
    \\from = ['top', 'x', 'in', 'before', 'after'].map((id) => document.getElementById(id));
;

/// The selectors the element with the ID decides, and how many elements a
/// document's query tests for each.
const decided = [_]struct { []const u8, usize }{
    // Below x: p i b p div i.
    .{ "#x .a", 6 },
    .{ "#x *", 6 },
    .{ "#x p.a", 6 },
    .{ "#x [data-k]", 6 },
    .{ "#x i", 6 },
    .{ "#x .b:not(p)", 6 },
    .{ "#x :first-child", 6 },
    .{ "#x ::before", 6 },
    .{ "#x #in", 0 },
    .{ ".s #x .a", 6 },
    .{ "section > div#x.k .a.b", 6 },
    .{ "p + div + #x .a", 6 },
    .{ "#top #x .a", 6 },
    // Its children: p p div.
    .{ "#x > .a", 3 },
    .{ "#x > *", 3 },
    .{ ".s > #x > p.b", 3 },
    // What is left of the subject does not match the element: no candidate.
    .{ "#x.none .a", 0 },
    .{ "p #x .a", 0 },
    .{ "#top > .s > #x > .a", 0 },
    .{ "div + #x:first-child .a", 0 },
    // No element has the ID.
    .{ "#none .a", 0 },
};

fn elementDecides() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n" ++ tree ++ "\n0");
    inline for (decided) |case| {
        const before = belowId(page);
        try page.run("document.querySelectorAll('" ++ case[0] ++ "'); 0");
        const tested = belowId(page) - before;
        if (builtin.mode == .debug) {
            if (tested != case[1]) std.debug.print("{s}: {d} tested below the ID, not {d}\n", .{ case[0], tested, case[1] });
            try std.testing.expectEqual(case[1], tested);
        }
        try page.run("same('" ++ case[0] ++ "'); 0");
    }
}

test "the one element with a selector's ID decides the combinators for every candidate below it" {
    try helpers.onFreshThread(elementDecides);
}

fn otherPaths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n" ++ tree ++ "\n0");
    const before = belowId(page);
    // Beside the subject, above no neighbour of it, or one of two selectors.
    inline for (.{ "#x + .a", "#x ~ p", "#before ~ .k .a", "#x .s .a", "#top .k > .a", "#x .a, #none", "#x" }) |selector| try page.run("same('" ++ selector ++ "'); 0");
    // Two elements with the ID, one inside the other and one apart.
    try page.run(
        \\document.getElementById('after').id = 'x';
        \\for (const s of ['#x .a', '#x > i', '#x .b', '.s > #x > i']) same(s);
        \\document.querySelector('#x p').id = 'x';
        \\for (const s of ['#x .a', '#x > i', '#x .b']) same(s);
        \\0
    );
    try std.testing.expectEqual(before, belowId(page));
    // One of them again: the element decides.
    try page.run(tree ++ "\nsame('#x .a'); 0");
    if (builtin.mode == .debug) try std.testing.expect(belowId(page) > before);
}

test "a selector whose ID decides nothing for its candidates is matched whole" {
    try helpers.onFreshThread(otherPaths);
}

fn trees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(same ++ "\n0");
    // A shadow tree's own IDs, and its host above them; a tree out of the
    // document, which keeps no IDs.
    try page.run(
        \\{
        \\  const inner = '<section class="s"><div id="x" class="k"><p class="a"><i class="a"></i></p></div><p class="a"></p></section>';
        \\  document.body.innerHTML = '<div id="host" class="h"><p class="a"></p></div>';
        \\  const shadow = document.getElementById('host').attachShadow({ mode: 'open' });
        \\  shadow.innerHTML = inner;
        \\  const loose = document.createElement('div');
        \\  loose.innerHTML = inner;
        \\  for (const root of [shadow, loose]) for (const s of ['#x .a', '#x > .a', '.s > #x .a', ':host > .s > #x .a', ':host(.h) #x > p', '#host .a', '#host #x .a', 'body #x .a']) {
        \\    const want = [...root.querySelectorAll('*')].filter((e) => e.matches(s));
        \\    const got = [...root.querySelectorAll(s)];
        \\    if (got.length !== want.length || got.some((e, i) => e !== want[i])) throw new Error(s + ': ' + got.length + ', not ' + want.length);
        \\    if (root.querySelector(s) !== (want[0] ?? null)) throw new Error('querySelector ' + s);
        \\  }
        \\  if (shadow.querySelectorAll('#x .a').length !== 2) throw new Error('the shadow tree');
        \\}
        \\0
    );
    // :scope is the query's root, whichever element has the ID.
    try page.run(tree ++
        \\
        \\{
        \\  const top = document.getElementById('top'), x = document.getElementById('x');
        \\  const count = (root, s, n) => { const got = root.querySelectorAll(s).length; if (got !== n) throw new Error(s + ': ' + got + ', not ' + n); };
        \\  count(top, ':scope > #x > .a', 2);
        \\  count(top, ':scope #x > .a', 2);
        \\  count(x, ':scope > #x > .a', 0);
        \\  count(x, '#x:scope > .a', 2);
        \\  count(document, ':scope > #x .a', 0);
        \\  count(document, ':scope #x > .a', 2);
        \\}
        \\0
    );
}

test "an ID decides within its own tree, for a shadow tree's host and for :scope" {
    try helpers.onFreshThread(trees);
}

fn quirks() !void {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<html><body></body></html>", .{ .base_url = "about:blank" });
    const page: helpers.Page = .{ .browser = browser };
    defer page.close();
    try page.run("if (document.compatMode !== 'BackCompat') throw new Error('not quirks'); 0");
    try page.run(same ++ "\n" ++ tree ++ "\n0");
    // IDs compare without case: the map's keys do not.
    try page.run("for (const s of ['#X .a', '#x .A', '#X > .a', '.S > #X .a']) { same(s); if (document.querySelectorAll(s).length === 0) throw new Error(s); } 0");
    try std.testing.expectEqual(@as(usize, 0), belowId(page));
}

test "in quirks mode, where IDs compare without case, every candidate is matched whole" {
    try helpers.onFreshThread(quirks);
}

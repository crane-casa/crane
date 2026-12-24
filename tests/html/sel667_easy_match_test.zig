//! Lane sel667 (GitHub #667, #689, [ruling sel667-9] R3-4): easy
//! combinators (descendant and child, with type, `*`, class and ID
//! compounds left of them) are walked in one loop, the general matcher's
//! answers kept - Debug builds match every easy answer with the general
//! matcher too and fail on a difference. The battery below is the answers
//! that loop must give: the restart from the closest descendant combinator
//! after a child step fails (Stylo's
//! not_matched_restart_from_closest_descendant), the global failure at the
//! root, a shadow tree's top (its host is featureless: no easy compound
//! matches it), quirks mode's case-insensitive classes and IDs, and the
//! same answers from querySelectorAll, matches(), closest() and style.
const std = @import("std");
const builtin = @import("builtin");
const browser_mod = @import("browser");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const battery =
    \\const fail = (what) => { throw new Error(what); };
    \\document.body.innerHTML =
    \\  '<div class="a" id="top"><div class="b"><div class="b"><p><span class="c" id="s1">x</span></p></div></div></div>' +
    \\  '<div class="b"><div class="a"><span class="c" id="s2">y</span></div></div>' +
    \\  '<section class="a"><div class="b"><span class="c" id="s3">z</span></div></section>';
    \\const ids = (sel) => [...document.querySelectorAll(sel)].map((e) => e.id).join(',');
    \\const expectIds = (sel, want) => { const got = ids(sel); if (got !== want) fail(sel + ': ' + got + ', want ' + want); };
    \\// The child step from the nearest .b fails (its parent is a .b): the
    \\// walk restarts at the descendant combinator and finds the outer .b.
    \\expectIds('.a > .b .c', 's1,s3');
    \\expectIds('.a > .b > .b .c', 's1');
    \\expectIds('.a > .b > .c', 's3');
    \\expectIds('.b > .a > .c', 's2');
    \\expectIds('.b .a .c', 's2');
    \\expectIds('div.a > div.b span', 's1');
    \\expectIds('#top .b > p > span', 's1');
    \\expectIds('section > div > .c', 's3');
    \\expectIds('.a .b .b p .c', 's1');
    \\expectIds('.nothere .c', '');
    \\expectIds('body .a > * > * > p .c', 's1');
    \\expectIds('html > body > .b .c', 's2');
    \\// matches() and closest() answer the same.
    \\const s1 = document.getElementById('s1'), s2 = document.getElementById('s2');
    \\if (!s1.matches('.a > .b .c')) fail('matches restart');
    \\if (s2.matches('.a > .b .c')) fail('matches s2');
    \\if (s1.closest('.a > .b > .b *') !== s1) fail('closest self');
    \\if (s1.closest('.a > .b > .b > *') !== s1.parentElement) fail('closest: ' + s1.closest('.a > .b > .b > *'));
    \\if (s2.closest('.b > .a > *') !== s2) fail('closest s2');
;

fn queriesAnswer() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(battery);
}

test "easy combinators answer as the general matcher: restarts, the root, matches() and closest()" {
    try helpers.onFreshThread(queriesAnswer);
}

fn styleAndShadow() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each answer joined, so a difference shows the value read.
    const got = try page.evaluate(
        \\document.head.innerHTML = '<style>.a > .b .c { color: rgb(1, 2, 3) } .h .in { color: rgb(9, 9, 9) }</style>';
        \\document.body.innerHTML = '<div class="a"><div class="b"><div class="b"><span class="c">x</span></div></div></div><div class="b"><span class="c">y</span></div><div class="h" id="host"></div>';
        \\const [x, y] = document.querySelectorAll('.c');
        \\const out = [getComputedStyle(x).color, getComputedStyle(y).color];
        \\// A shadow tree's rule: its host is featureless, so `.h .in` matches
        \\// nothing inside it, as in Chrome, Firefox and Safari.
        \\const root = document.getElementById('host').attachShadow({ mode: 'open' });
        \\root.innerHTML = '<style>.h .in { color: rgb(4, 5, 6) } div .in { color: rgb(7, 7, 7) }</style><div><span class="in">s</span></div><span class="in" id="top-in">t</span>';
        \\const [inner, topIn] = root.querySelectorAll('.in');
        \\out.push(getComputedStyle(inner).color, getComputedStyle(topIn).color, String(root.querySelectorAll('.h .in').length), String(document.body.innerText.length > 0));
        \\out.join(' | ')
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("rgb(1, 2, 3) | rgb(0, 0, 0) | rgb(7, 7, 7) | rgb(0, 0, 0) | 0 | true", got);
}

test "easy combinators in style, and a shadow tree's top stops the walk" {
    try helpers.onFreshThread(styleAndShadow);
}

/// A page of `html` (no doctype: a quirks-mode document).
fn openWith(html: []const u8) !helpers.Page {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(html, .{ .base_url = "about:blank" });
    return .{ .browser = browser };
}

fn quirksCase() !void {
    const page = try openWith("<html><body></body></html>");
    defer page.close();
    try page.run(
        \\const fail = (what) => { throw new Error(what); };
        \\if (document.compatMode !== 'BackCompat') fail('not quirks');
        \\document.head.innerHTML = '<style>.OUTER > #Mid .c { color: rgb(1, 2, 3) }</style>';
        \\document.body.innerHTML = '<div class="outer"><div id="mid"><b><i class="c">q</i></b></div></div>';
        \\const c = document.querySelector('.c');
        \\if (getComputedStyle(c).color !== 'rgb(1, 2, 3)') fail('quirks style: ' + getComputedStyle(c).color);
        \\if (!c.matches('.OUTER > #MID .C')) fail('quirks matches');
    );
}

test "easy combinators in quirks mode match classes and IDs whatever their case" {
    try helpers.onFreshThread(quirksCase);
}

fn easyChains(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return if (builtin.mode == .debug) rare.easy_chains else 0;
}

fn styleEngages() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let sheet = '.wrap span { margin-top: 1px } .wrap > p > span { padding-top: 1px }';
        \\let html = '<div class="wrap">';
        \\for (let i = 0; i < 100; i++) { sheet += '.r' + i + ' { top: 1px }'; html += '<p class="r' + i + '"><span>' + i + '</span></p>'; }
        \\document.head.innerHTML = '<style>' + sheet + '</style>';
        \\document.body.innerHTML = html + '</div>';
        \\document.body.innerText;
    );
    // Each span - of a path of its own, by the class of its paragraph that a
    // rule names, so none takes another's match (match_sharing) -: the two
    // rules' combinators, walked by the easy loop.
    const chains = try easyChains(page);
    if (chains < 200) std.debug.print("easy chains: {d}\n", .{chains});
    try std.testing.expect(chains >= 200);
}

test "style matching walks easy combinators in the easy loop (engaged)" {
    try helpers.onFreshThread(styleEngages);
}

test "the easy-chains counter is compiled out of every build but Debug" {
    const Counter = @FieldType(dom.style.engine.StyleEngine.Rare, "easy_chains");
    try std.testing.expect(Counter == (if (builtin.mode == .debug) usize else void));
    if (builtin.mode != .debug) try std.testing.expectEqual(@as(usize, 0), @sizeOf(Counter));
}

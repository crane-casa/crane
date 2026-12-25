//! Lane sel667 (GitHub #667, [rulings sel667-23, -27]): per-rule reuse of
//! selector matching inside one tree walk (dom.style.match_sharing). An
//! element whose path - its name, class value, attributes and those of every
//! ancestor - an earlier element had takes that element's answers for the
//! rules whose match read nothing but the path; every other rule is matched
//! again.
//! - Debug builds count the elements that took recorded answers (the
//!   engine's Rare `shared_matches`), which must be above zero on a page
//!   built for it (lesson testing-a-fast-reject-that-only-skips-work-needs-
//!   a-test-that-it-engaged), and match each of them in full as well: other
//!   rules, sources, generated pseudo-elements, state reads or invalidation
//!   marks panic.
//! - The trial: a page with no repeats stops looking for them, and one whose
//!   repeats begin late still finds them.
//! - The guards: elements one path cannot tell apart, but a match can.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");

const Rare = dom.style.engine.StyleEngine.Rare;

fn rareOf(page: helpers.Page) !*Rare {
    const document = page.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    return style_engine.rare orelse error.NoRareState;
}

fn sharedMatches(page: helpers.Page) !usize {
    return if (builtin.mode == .debug) (try rareOf(page)).shared_matches else 0;
}

/// The paths the walks made, and what they shared.
fn madePaths(page: helpers.Page) !usize {
    return if (builtin.mode == .debug) (try rareOf(page)).made_paths else 0;
}

fn walkShares() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.wrap .card { color: rgb(1, 2, 3) } p > span { margin-top: 1px }</style>';
        \\let html = '<div class="wrap">';
        \\for (let i = 0; i < 100; i++) html += '<p><span class="card">' + i + '</span></p>';
        \\document.body.innerHTML = html + '</div>';
        \\document.body.innerText;
        \\for (const e of document.querySelectorAll('.card')) if (getComputedStyle(e).color !== 'rgb(1, 2, 3)') throw new Error('color');
    );
    // 100 p and 100 span of two paths: all but the ones before the walk
    // looks for paths (the user agent's own rules that name an attribute, an
    // element for eight) and the first two of each take recorded answers.
    const shared = try sharedMatches(page);
    if (shared < 130) std.debug.print("shared matches: {d}\n", .{shared});
    try std.testing.expect(shared >= 130);
    // html, head's elements, body, the wrapper, p and span.
    const paths = try madePaths(page);
    if (paths > 10) std.debug.print("paths: {d}\n", .{paths});
    try std.testing.expect(paths <= 10);
}

test "a walk's repeated elements take the answers an earlier element's match recorded" {
    try helpers.onFreshThread(walkShares);
}

test "the match-sharing counters are compiled out of every build but Debug" {
    inline for (.{ "shared_matches", "made_paths", "path_retests" }) |name| {
        try std.testing.expect(@FieldType(Rare, name) == (if (builtin.mode == .debug) usize else void));
    }
}

fn distinctStops() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let html = '', sheet = '';
        \\for (let i = 0; i < 1500; i++) { html += '<p class=a' + i + '><b class=b' + i + '>x</b></p>'; sheet += '.a' + i + ', .b' + i + ' { top: 1px }'; }
        \\document.head.innerHTML = '<style>' + sheet + '</style>';
        \\document.body.innerHTML = html;
        \\document.body.innerText;
    );
    // 3,000 elements of 3,000 paths: trials of 128 paths, with pauses of
    // 128, 256, 512, 1,024 and 2,048 elements between them.
    const paths = try madePaths(page);
    if (paths < 128 or paths > 700) std.debug.print("paths: {d}\n", .{paths});
    try std.testing.expect(paths >= 128);
    try std.testing.expect(paths <= 700);
    try std.testing.expectEqual(@as(usize, 0), try sharedMatches(page));
}

test "a walk that finds no repeated path stops looking for one" {
    try helpers.onFreshThread(distinctStops);
}

fn lateRepeats() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\let html = '<nav>';
        \\for (let i = 0; i < 250; i++) html += '<a class=a' + i + '>x</a>';
        \\html += '</nav><table><tbody>';
        \\for (let i = 0; i < 400; i++) html += '<tr><td>x</td><td class=n>y</td></tr>';
        \\document.body.innerHTML = html + '</tbody></table>';
        \\document.body.innerText;
    );
    // The first trial ends in the 250 links, and the walk looks again in
    // the 1,200 rows and cells.
    const shared = try sharedMatches(page);
    if (shared < 1000) std.debug.print("shared matches: {d}\n", .{shared});
    try std.testing.expect(shared >= 1000);
}

test "a page whose repeats begin after a long run of distinct elements still shares them" {
    try helpers.onFreshThread(lateRepeats);
}

/// 160 rows of `row(i)` under `sheet`, resolved by innerText's walk; then
/// every `.t` element's color - the walk's cached style - is red where
/// `want(i)` holds, and plain elsewhere. (A walk looks for paths once it
/// resolved 8 elements and one for every 8 rules that name an attribute or
/// an ID, the user agent's among them: about 60.)
const Guard = struct {
    sheet: []const u8,
    row: []const u8,
    want: []const u8,
    /// Run once the rows are in the page, before the walk.
    before: []const u8 = "",
    quirks: bool = false,
    /// The element whose :visited DevTools forces during the walk.
    visited: ?[]const u8 = null,
};

fn guard(comptime case: Guard) !void {
    const page = if (case.quirks) try openQuirks() else try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.row = " ++ case.row ++ "; globalThis.want = " ++ case.want ++ ";\n" ++
        "document.head.innerHTML = `<style>.t { color: rgb(9, 9, 9) } " ++ case.sheet ++ "</style>`;\n" ++
        \\let html = '';
        \\for (let i = 0; i < 160; i++) html += row(i);
        \\document.body.innerHTML = '<div id="box">' + html + '</div>';
        \\globalThis.all = [...document.querySelectorAll('.t')];
        \\if (all.length !== 160) throw new Error('rows: ' + all.length);
        \\
    ++ case.before);
    if (case.visited) |id| {
        const force = try ForcedVisited.begin(page, id);
        defer force.end();
        try page.run("document.body.innerText");
    } else try page.run("document.body.innerText");
    if (builtin.mode == .debug) {
        const shared = try sharedMatches(page);
        if (shared < 20) std.debug.print("guard: {s}\nshared matches: {d}\n", .{ case.sheet, shared });
        try std.testing.expect(shared >= 20);
    }
    const wrong = try page.evaluate(
        \\{
        \\  const red = 'rgb(200, 0, 0)', plain = 'rgb(9, 9, 9)', wrong = [];
        \\  all.forEach((e, i) => { const got = getComputedStyle(e).color, w = want(i) ? red : plain; if (got !== w) wrong.push('row ' + i + ': ' + got); });
        \\  wrong.slice(0, 3).join('; ');
        \\}
    );
    defer std.testing.allocator.free(wrong);
    if (wrong.len != 0) std.debug.print("guard: {s}\n", .{case.sheet});
    try std.testing.expectEqualStrings("", wrong);
}

fn openQuirks() !helpers.Page {
    const browser = try browser_mod.Browser.init(std.testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<html><body></body></html>", .{ .base_url = "about:blank" });
    const opened: helpers.Page = .{ .browser = browser };
    try opened.run("if (document.compatMode !== 'BackCompat') throw new Error('not quirks'); 0");
    return opened;
}

/// A CSS agent's forced :visited (CSS.forcePseudoState) on one element,
/// while a walk runs: matching asks the Browser's sink alone.
const ForcedVisited = struct {
    sink: *dom.inspector_probes.Sink,
    before: dom.inspector_probes.Sink,

    fn begin(page: helpers.Page, comptime id: []const u8) !ForcedVisited {
        const document = page.browser.current_context.?.document_instance.?;
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        const sink = try runtime.BrowserScope.ofInstance(document).table(.inspector_probes, dom.inspector_probes.Sink);
        const self: ForcedVisited = .{ .sink = sink, .before = sink.* };
        sink.set(element, &vtable);
        dom.inspector_probes.agentEnabled();
        return self;
    }

    fn end(self: ForcedVisited) void {
        dom.inspector_probes.agentDisabled();
        self.sink.* = self.before;
    }

    fn force(context: *anyopaque, element: *runtime.Instance, which: dom.inspector_probes.ForcedPseudo) bool {
        return which == .visited and context == @as(*anyopaque, element);
    }

    /// The walk calls no other probe.
    const vtable: dom.inspector_probes.VTable = blk: {
        var v: dom.inspector_probes.VTable = undefined;
        v.force_pseudo_state = force;
        v.force_starting_style = noStartingStyle;
        v.flush_slot_distribution = noFlush;
        break :blk v;
    };

    fn noStartingStyle(_: *anyopaque, _: *runtime.Instance) bool {
        return false;
    }

    fn noFlush(_: *anyopaque, _: *runtime.Instance, _: bool) void {}
};

const odd = "(i) => i % 2 === 1";
const many_values = ".t[data-k=\"1\"] { color: rgb(200, 0, 0) } " ++ twenty(".n[data-k=\"2\"] { top: 1px } ");
const many_classes = ".t[class*=\"q7\"] { color: rgb(200, 0, 0) } " ++ twenty(".n[class*=\"q\"] { top: 1px } ");

fn twenty(comptime rule: []const u8) []const u8 {
    comptime {
        var all: []const u8 = "";
        for (0..20) |_| all = all ++ rule;
        return all;
    }
}
const divided = "() => '<div><p class=t>x</p></div>'";

fn treeGuards() !void {
    // Positions, siblings, content: the element's own.
    try guard(.{ .sheet = ".t:nth-child(3n) { color: rgb(200, 0, 0) }", .row = "() => '<p class=t>x</p>'", .want = "(i) => (i + 1) % 3 === 0" });
    try guard(.{ .sheet = ".t:last-child { color: rgb(200, 0, 0) }", .row = "() => '<p class=t>x</p>'", .want = "(i) => i === 159" });
    try guard(.{ .sheet = ".m + .t { color: rgb(200, 0, 0) }", .row = "(i) => (i % 2 ? '<b class=m>m</b>' : '<b>m</b>') + '<p class=t>x</p>'", .want = odd });
    try guard(.{ .sheet = ".m ~ .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div>' + (i % 2 ? '<b class=m>m</b>' : '<b>m</b>') + '<p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = ".t:empty { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t>' + (i % 2 ? '' : 'x') + '</p>'", .want = odd });
    try guard(.{ .sheet = ".t:has(> i) { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t>' + (i % 2 ? '<i>x</i>' : '<b>x</b>') + '</p>'", .want = odd });
    // An ancestor's position and siblings, read through a combinator.
    try guard(.{ .sheet = "div:nth-child(2n) .t { color: rgb(200, 0, 0) }", .row = divided, .want = odd });
    try guard(.{ .sheet = ".m + div > .t { color: rgb(200, 0, 0) }", .row = "(i) => (i % 2 ? '<b class=m>m</b>' : '<b>m</b>') + '<div><p class=t>x</p></div>'", .want = odd });
    // Inside a logical combination.
    try guard(.{ .sheet = ".t:not(:nth-child(2n+1)) { color: rgb(200, 0, 0) }", .row = "() => '<p class=t>x</p>'", .want = odd });
}

fn nameGuards() !void {
    // Values a selector names: an attribute's, an ID's, on the element and
    // on an ancestor, in an argument, in another case.
    try guard(.{ .sheet = ".t[data-k=\"1\"] { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t data-k=' + (i % 2) + '>x</p>'", .want = odd });
    try guard(.{ .sheet = "[data-k=\"1\"] .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div data-k=' + (i % 2) + '><p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = ".t[TITLE=\"1\"] { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t title=' + (i % 2) + '>x</p>'", .want = odd });
    try guard(.{ .sheet = "#r107 { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t id=r' + i + '>x</p>'", .want = "(i) => i === 107" });
    try guard(.{ .sheet = "#r107 .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div id=r' + i + '><p class=t>x</p></div>'", .want = "(i) => i === 107" });
    // In quirks mode an ID is compared in any case of its letters.
    try guard(.{ .sheet = "#R107 { color: rgb(200, 0, 0) }", .row = "(i) => '<b>b</b><p class=t id=r' + i + '>x</p>'", .want = "(i) => i === 107", .quirks = true });
    try guard(.{ .sheet = ".z:is(.none, :not([data-k=\"1\"])) .t.t { color: rgb(200, 0, 0) }", .row = "(i) => '<div class=z data-k=' + (i % 2) + '><p class=t>x</p></div>'", .want = "(i) => i % 2 === 0" });
    try guard(.{ .sheet = ".m .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div class=' + (i % 2 ? 'm' : 'n') + '><p class=t>x</p></div>'", .want = odd });
    // A value that a few rules ask for is no path's own: each element is asked
    // again. One that many ask for is; twenty here.
    try guard(.{ .sheet = ".t:not([data-k=\"1\"]) { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t data-k=' + (i % 2) + '>x</p>'", .want = "(i) => i % 2 === 0" });
    try guard(.{ .sheet = "[data-k] > .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div' + (i % 2 ? ' data-k=' + i : '') + '><p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = many_values, .row = "(i) => '<p class=t data-k=' + (i % 2) + '>x</p>'", .want = odd });
    // The class attribute's value as text, asked for by one rule and by twenty.
    try guard(.{ .sheet = ".t[class*=\"q7\"] { color: rgb(200, 0, 0) }", .row = "(i) => '<b>b</b><p class=\"t q' + i + '\">x</p>'", .want = "(i) => String(i)[0] === '7'" });
    try guard(.{ .sheet = many_classes, .row = "(i) => '<b>b</b><p class=\"t q' + i % 9 + '\">x</p>'", .want = "(i) => i % 9 === 7" });
    // An ID's, and an ID that a rule names in quirks mode in another case.
    try guard(.{ .sheet = ".t[id$=\"7\"] { color: rgb(200, 0, 0) }", .row = "(i) => '<p class=t id=r' + i + '>x</p>'", .want = "(i) => i % 10 === 7" });
    try guard(.{ .sheet = "#R7 .t, .M .t { color: rgb(200, 0, 0) }", .row = "(i) => '<div id=r' + i + ' class=\"z' + i + (i % 2 ? ' m' : ' n') + '\"><p class=t>x</p></div>'", .want = odd, .quirks = true });
    // A sheet that names the attribute comes after a walk that shared it.
    try guard(.{
        .sheet = "",
        .row = "(i) => '<p class=t data-k=' + (i % 2) + '>x</p>'",
        .before = "document.body.innerText; const s = document.createElement('style'); s.textContent = '.t[data-k=\"1\"] { color: rgb(200, 0, 0) }'; document.head.append(s);",
        .want = odd,
    });
    // A layout pass's reader outlives its pass: a sheet added between two
    // passes, which changes no element's path.
    try guard(.{
        .sheet = "",
        .row = "() => '<p class=t>x</p>'",
        .before = "document.body.offsetWidth; const s = document.createElement('style'); s.textContent = '.t { color: rgb(200, 0, 0) }'; document.head.append(s); document.body.offsetWidth;",
        .want = "() => true",
    });
    // Link state: the same class with and without href, and DevTools'
    // forced :visited.
    try guard(.{ .sheet = "a.t:link { color: rgb(200, 0, 0) } a.t:not(:any-link) { color: rgb(9, 9, 9) }", .row = "(i) => '<a class=t' + (i % 2 ? ' href=#a' + i : '') + '>x</a>'", .want = odd });
    try guard(.{ .sheet = "a.t:visited { color: rgb(200, 0, 0) }", .row = "(i) => '<a class=t id=r' + i + ' href=#a>x</a>'", .visited = "r120", .want = "(i) => i === 120" });
}

fn stateGuards() !void {
    // Inherited states read above the element.
    try guard(.{ .sheet = ".t:lang(fr) { color: rgb(200, 0, 0) }", .row = "(i) => '<div lang=' + (i % 2 ? 'fr' : 'de') + '><p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = ".t:dir(rtl) { color: rgb(200, 0, 0) }", .row = "(i) => '<div dir=' + (i % 2 ? 'rtl' : 'ltr') + '><p class=t>x</p></div>'", .want = odd });
    // The focused element, whose bucket no other element reads.
    try guard(.{ .sheet = ".t:focus { color: rgb(200, 0, 0) }", .row = "() => '<p class=t tabindex=0>x</p>'", .before = "all[120].focus(); document.head.append(document.createElement('style')); document.head.lastChild.textContent = '.t { top: 1px }';", .want = "(i) => i === 120" });
    // A form control's own state.
    try guard(.{ .sheet = ".t:disabled { color: rgb(200, 0, 0) }", .row = "(i) => '<fieldset' + (i % 2 ? ' disabled' : '') + '><button class=t>x</button></fieldset>'", .want = odd });
}

fn declarationGuards() !void {
    // The element's own declarations: a style attribute whose first ones
    // declare nothing, and script's inline style.
    try guard(.{ .sheet = "", .row = "(i) => '<div><p class=t style=\"' + (i > 100 ? 'color: rgb(200, 0, 0)' : '') + '\">x</p></div>'", .want = "(i) => i > 100" });
    try guard(.{ .sheet = "", .row = "() => '<p class=t>x</p>'", .before = "all.forEach((e, i) => { if (i % 2) e.style.color = 'rgb(200, 0, 0)'; });", .want = odd });
    try guard(.{ .sheet = "", .row = "() => '<p class=t>x</p>'", .before = "document.body.innerText; all.forEach((e, i) => { if (i > 100) e.style.color = 'rgb(200, 0, 0)'; });", .want = "(i) => i > 100" });
    // @container, @scope and @starting-style.
    try guard(.{ .sheet = "@container style(--k: 1) { .t { color: rgb(200, 0, 0) } }", .row = "(i) => '<div class=c style=\"--k: ' + (i % 2) + '\"><p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = ".c:nth-child(2n) { --k: 1 } @container style(--k: 1) { .t { color: rgb(200, 0, 0) } }", .row = "() => '<div class=c><p class=t>x</p></div>'", .want = odd });
    try guard(.{ .sheet = "@scope (.s) to (.e) { .t { color: rgb(200, 0, 0) } }", .row = "(i) => '<div class=s><div' + (i % 2 ? '' : ' class=e') + '><p class=t>x</p></div></div>'", .want = odd });
    try guard(.{ .sheet = "@scope (.s:nth-child(2n)) { .t { color: rgb(200, 0, 0) } }", .row = "() => '<div class=s><p class=t>x</p></div>'", .want = odd });
}

fn shadowGuards() !void {
    // A shadow host, matched from inside; a slotted element; an element of a
    // shadow tree.
    const attach = "const shadow = (h, html) => { h.attachShadow({ mode: 'open' }).innerHTML = html; };\n";
    try guard(.{ .sheet = "", .row = "() => '<div class=t>x</div>'", .before = attach ++ "all.forEach((e, i) => { if (i % 2) shadow(e, '<style>:host { color: rgb(200, 0, 0) !important }</style><slot></slot>'); });", .want = odd });
    try guard(.{ .sheet = "", .row = divided, .before = attach ++ "all.forEach((e, i) => { if (i % 2) shadow(e.parentNode, '<style>::slotted(.t) { color: rgb(200, 0, 0) !important }</style><slot></slot>'); });", .want = odd });
    try guard(.{ .sheet = "", .row = "() => '<div><div class=t></div></div>'", .before = attach ++ "all.forEach((e, i) => { shadow(e, '<style>' + (i % 2 ? '.u { color: rgb(200, 0, 0) }' : '.u { color: rgb(9, 9, 9) }') + '</style><p class=u>x</p>'); all[i] = e.shadowRoot.querySelector('.u'); });", .want = odd });
}

test "an element takes no answer its position, siblings or content decide" {
    try helpers.onFreshThread(treeGuards);
}

test "an element takes no answer of another attribute value or ID a selector names" {
    try helpers.onFreshThread(nameGuards);
}

test "an element takes no answer a state decides" {
    try helpers.onFreshThread(stateGuards);
}

test "an element takes no answer in place of its own declarations or its container's or scope's" {
    try helpers.onFreshThread(declarationGuards);
}

test "an element takes no answer across a shadow tree's edge" {
    try helpers.onFreshThread(shadowGuards);
}

fn ownHints() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Each attribute's value gives a declaration from the 41st element on
    // and none before: a font's face, a background, a cell's width, its
    // table's cellpadding, an SVG presentation attribute.
    try page.run(
        \\let html = '';
        \\for (let i = 0; i < 60; i++) {
        \\  const on = i > 40;
        \\  html += '<div><font class=f face="' + (on ? 'Hinted' : '') + '">x</font><table class=b background="' + (on ? 'https://hints.test/b.png' : '') + '"><tr><td class=w width="' + (on ? '70' : 'x') + '">x</td></tr></table>' +
        \\    '<table cellpadding="' + (on ? '7' : 'x') + '"><tr><td class=p>x</td></tr></table><svg><text class=s font-size="' + (on ? '30' : 'x') + '">x</text></svg></div>';
        \\}
        \\document.body.innerHTML = html;
        \\document.body.innerText;
    );
    const wrong = try page.evaluate(
        \\{
        \\  const wrong = [];
        \\  const check = (s, name, a) => {
        \\    const off = [...document.querySelectorAll(s)].map((e) => getComputedStyle(e)[name]).map((got, i) => got.includes(a) === i > 40 ? '' : s + ' ' + i + ' ' + name + ': ' + got).filter(Boolean);
        \\    wrong.push(...off.slice(0, 2));
        \\  };
        \\  check('.f', 'fontFamily', 'Hinted');
        \\  check('.b', 'backgroundImage', 'b.png');
        \\  check('.w', 'width', '70px');
        \\  check('.p', 'paddingTop', '7px');
        \\  check('.s', 'fontSize', '30px');
        \\  wrong.join('; ');
        \\}
    );
    defer std.testing.allocator.free(wrong);
    try std.testing.expectEqualStrings("", wrong);
}

test "a presentational hint is its own element's, or its own table's" {
    try helpers.onFreshThread(ownHints);
}

fn generatedAndMarks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.t::before { content: "a" } .t:nth-child(2n)::after { content: "b" } .t::after { content: "c" } .u:nth-child(2n)::after { content: "d" } .t:first-child { color: rgb(200, 0, 0) } .k + .t { margin-top: 3px }</style>';
        \\let html = '';
        \\for (let i = 0; i < 60; i++) html += '<div class=g><p class=t>x</p><p class=t>y</p><p class=u>z</p><p class=u>w</p></div>';
        \\document.body.innerHTML = html;
        \\document.body.innerText;
        \\const groups = [...document.querySelectorAll('.g')];
        \\const content = (e, p) => getComputedStyle(e, p).content;
        \\groups.forEach((g, i) => {
        \\  const [a, b, c, d] = g.children;
        \\  if (content(a, '::before') !== '"a"') throw new Error('before ' + i);
        \\  if (content(a, '::after') !== '"c"') throw new Error('first after ' + i + content(a, '::after'));
        \\  if (content(b, '::after') !== '"b"') throw new Error('second after ' + i);
        \\  if (content(c, '::after') !== 'none') throw new Error('third after ' + i);
        \\  if (content(d, '::after') !== '"d"') throw new Error('fourth after ' + i);
        \\});
        \\// The marks a match leaves on its parent, read by a later change: the last groups took recorded answers.
        \\const last = groups[59];
        \\const k = document.createElement('p'); k.className = 'k';
        \\last.prepend(k);
        \\if (getComputedStyle(last.children[1]).color === 'rgb(200, 0, 0)') throw new Error('still :first-child after an insertion before it');
        \\if (getComputedStyle(last.children[1]).marginTop !== '3px') throw new Error('.k + .t after an insertion: ' + getComputedStyle(last.children[1]).marginTop);
        \\k.className = '';
        \\if (getComputedStyle(last.children[1]).marginTop === '3px') throw new Error('.k + .t after the class went');
    );
}

test "a shared match leaves the generated pseudo-elements and the marks a full one leaves" {
    try helpers.onFreshThread(generatedAndMarks);
}

fn generatedOfTwoSheets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The first item has all three from the first sheet, its ::after because it is the first. The others have theirs from the second.
    try page.run(
        \\document.head.innerHTML = '<style>li::before { content: "a" } li:first-child::after { content: "b" } li::marker { color: red }</style><style>li::after { content: "c"; display: block; height: 10px }</style>';
        \\document.body.innerHTML = '<b></b>'.repeat(80) + '<ul>' + '<li></li>'.repeat(60) + '</ul>';
        \\document.body.innerText;
        \\const heights = [...document.querySelectorAll('li')].map((e) => e.offsetHeight);
        \\if (heights[0] < 10 || heights.some((height) => height !== heights[0])) throw new Error(heights.join());
    );
}

test "a pseudo-element that a later sheet makes a box is there for each element of the path" {
    try helpers.onFreshThread(generatedOfTwoSheets);
}

//! Lane bst598 (GitHub #1241): the elements of shadow trees, their hosts and what is in their slots take the matches of earlier elements.
//!
//! An element of the document's own tree that has the names, classes and attributes of an earlier one, under ancestors of whom the same is so, takes that
//! one's answers for the rules whose match read nothing else (dom.style.match_sharing; sel667_match_sharing_test.zig). An element of a shadow tree was
//! matched against every rule that its names select, each time, and so were a host and an element in a slot: of the 431 million instructions that a
//! change of theme takes on a news site's page of 3,773 shadow trees, 130 million were these matches.
//!
//! - Counted: on a page of components nearly every element shares.
//! - Guarded: whatever a rule of a shadow tree reads that two trees with the same sheets do not have in common - the host's classes, attributes and
//!   states, the language from above it, what a slot or a part gets from another tree's rules - is each element's own. Every answer that is taken is
//!   compared with a full match, in Debug builds (engine.zig `checkReplayed`), and the styles are asked for by name beside that.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn sharedMatches(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    return (style_engine.rare orelse return error.NoRareState).shared_matches;
}

fn expect(page: helpers.Page, script: []const u8, want: []const u8) !void {
    const got = try page.evaluate(script);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("{s}\n", .{script});
        return err;
    };
}

/// `make(count, tree)`: that many hosts with `tree(i)` in their shadow trees and `light(i)` beside; `every(each)` goes through all elements, those of
/// shadow trees too; `theme(value)` gives the root another colour and measures the page.
const tools =
    \\globalThis.hosts = document.createElement('div'); document.body.append(hosts);
    \\globalThis.make = (count, tree, light = () => '', attributes = () => '') => { hosts.innerHTML = Array.from({ length: count }, (_, i) => `<x-c ${attributes(i)}>${light(i)}</x-c>`).join('');
    \\  [...hosts.children].forEach((host, i) => { host.attachShadow({ mode: 'open' }).innerHTML = tree(i); }); return document.body.offsetHeight; };
    \\globalThis.every = (each, root = document) => { for (const e of root.querySelectorAll('*')) { each(e); if (e.shadowRoot) every(each, e.shadowRoot); } };
    \\globalThis.theme = (value) => { document.documentElement.style.setProperty('--ink', value); return document.body.offsetHeight; };
    \\globalThis.inTree = (i, selector) => hosts.children[i].shadowRoot.querySelector(selector);
    \\globalThis.of = (e, property) => getComputedStyle(e).getPropertyValue(property);
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(tools);
    return page;
}

fn componentsShare() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try open();
    defer page.close();
    // Two kinds of component, 60 of each: a host, a row, two paragraphs, a slot and an element in it.
    try page.run(
        \\make(120, (i) => `<style>:host { display: block; color: var(--ink) } .row > p { margin: ${i % 2}px; color: var(--ink) } p { padding: 1px }</style><div class="row"><p>one</p><p>two</p><slot></slot></div>`, () => '<b>light</b>');
    );
    const before = try sharedMatches(page);
    try expect(page, "theme('rgb(1, 2, 3)'); [of(hosts.children[7], 'color'), of(inTree(9, 'p'), 'color'), of(hosts.children[11].firstChild, 'color')].join()", "rgb(1, 2, 3),rgb(1, 2, 3),rgb(1, 2, 3)");
    const shared = try sharedMatches(page) - before;
    // (The style elements are not displayed, and have no style.)
    if (shared < 600) std.debug.print("of 720 elements in 120 components {d} share a match\n", .{shared});
    try std.testing.expect(shared >= 600);
}

test "the elements of components with the same sheets share their matches, with their hosts and what is in their slots" {
    try helpers.onFreshThread(componentsShare);
}

/// 60 hosts, `make`'s arguments and what the `i`th of them has: `read(i)` is `want(i)` once they are made and after a change of theme. The sheets of all
/// are the same, and what a rule reads is not.
const Guard = struct {
    name: []const u8,
    /// The document's own sheet.
    outer: []const u8 = "",
    make: []const u8,
    read: []const u8,
    want: []const u8,
    /// Run between the two reads.
    then: []const u8 = "",
    /// What the `i`th has after it, where that is something else.
    want_then: ?[]const u8 = null,
};

const red = "rgb(255, 0, 0)";
const green = "rgb(0, 128, 0)";

const guards = [_]Guard{
    .{ .name = "a class of the host", .make = "() => '<style>p { color: green } :host(.dark) p { color: red }</style><p>x</p>', () => '', (i) => i % 2 ? 'class=dark' : ''", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 2 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "an attribute of the host", .make = "() => '<style>p { color: green } :host([open]) .r p { color: red }</style><div class=r><p>x</p></div>', () => '', (i) => i % 3 ? '' : 'open'", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 3 ? '" ++ green ++ "' : '" ++ red ++ "'" },
    .{ .name = "the host by any name", .make = "() => '<style>p { color: green } :host p { color: red }</style><p>x</p>'", .read = "of(inTree(i, 'p'), 'color')", .want = "'" ++ red ++ "'" },
    .{ .name = "the host or an element", .make = "(i) => `<style>p { color: green } :is(:host(.a), .b) p { color: red }</style><div class=${i % 5 ? 'c' : 'b'}><p>x</p></div>`, () => '', (i) => i % 3 ? '' : 'class=a'", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 5 && i % 3 ? '" ++ green ++ "' : '" ++ red ++ "'" },
    .{ .name = "a host that is not such a one", .make = "() => '<style>p { color: green } :not(:host(.a)) > p { color: red } :host(:not(.a)) > p { color: red }</style><p>x</p>', () => '', (i) => i % 2 ? 'class=a' : ''", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 2 ? '" ++ green ++ "' : '" ++ red ++ "'" },
    .{ .name = "what the host has in its tree", .make = "(i) => `<style>p { color: green; margin: 0 } :host:has(i) p { color: red } .r:has(b) p { margin: 3px }</style>${i % 2 ? '<i></i>' : ''}<div class=r>${i % 3 ? '' : '<b></b>'}<p>x</p></div>`", .read = "of(inTree(i, 'p'), 'color') + of(inTree(i, 'p'), 'margin-top')", .want = "(i % 2 ? '" ++ red ++ "' : '" ++ green ++ "') + (i % 3 ? '0px' : '3px')" },
    .{ .name = "the language from above the host", .make = "() => '<style>p { color: green } p:lang(fr) { color: red }</style><div><p>x</p></div>', () => '', (i) => i % 2 ? 'lang=fr' : ''", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 2 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "a slotted element's class", .make = "() => '<style>::slotted(b) { color: green } ::slotted(.a) { color: red }</style><slot></slot>', (i) => i % 2 ? '<b class=a>x</b>' : '<b>x</b>'", .read = "of(hosts.children[i].firstChild, 'color')", .want = "i % 2 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "where a slotted element's slot is", .outer = "b { color: green }", .make = "(i) => i % 2 ? '<style>.r ::slotted(b) { margin: 3px } .s ::slotted(b) { margin: 4px }</style><div class=r><slot></slot></div>' : '<style>.r ::slotted(b) { margin: 3px } .s ::slotted(b) { margin: 4px }</style><div class=s><slot></slot></div>', () => '<b>x</b>'", .read = "of(hosts.children[i].firstChild, 'margin-top')", .want = "i % 2 ? '3px' : '4px'" },
    .{ .name = "an element that no slot takes, and its neighbour", .outer = "x-c > b { color: red } x-c > b + b { color: green }", .make = "() => '<slot></slot>', (i) => i % 2 ? '<b slot=none>x</b><b>y</b>' : '<b>x</b><b>y</b>'", .read = "of(hosts.children[i].lastChild, 'color')", .want = "'" ++ green ++ "'" },
    .{ .name = "a part", .outer = "x-c::part(t) { color: red } x-c.k::part(t) { color: rgb(1, 1, 1) }", .make = "(i) => `<style>p { color: green }</style><p ${i % 3 ? '' : 'part=t'}>x</p>`, () => '', (i) => i % 2 ? 'class=k' : ''", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 3 ? '" ++ green ++ "' : i % 2 ? 'rgb(1, 1, 1)' : '" ++ red ++ "'" },
    .{ .name = "generated content of a host", .outer = ".k::before { content: 'k' }", .make = "() => '<style>:host(.h)::before { content: \"h\" } p::before { content: \"p\" }</style><p>x</p>', () => '', (i) => ['', 'class=h', 'class=k'][i % 3]", .read = "getComputedStyle(hosts.children[i], '::before').content + getComputedStyle(inTree(i, 'p'), '::before').content", .want = "['none', '\"h\"', '\"k\"'][i % 3] + '\"p\"'" },
    .{ .name = "generated content of a slotted element and of one that is not", .outer = "b::after { content: 'b' }", .make = "(i) => i % 2 ? '<style>::slotted(b)::after { content: \"s\" }</style><slot></slot>' : '<style>::slotted(b)::after { content: \"s\" }</style><slot name=n></slot>', () => '<b>x</b><b slot=n>y</b>'", .read = "getComputedStyle(hosts.children[i].children[i % 2 ? 0 : 1], '::after').content", .want = "'\"b\"'" },
    .{ .name = "whose rules win on a host", .outer = "x-c { color: green; margin: 1px }", .make = "() => '<style>:host { color: red; margin: 2px !important }</style>'", .read = "of(hosts.children[i], 'color') + of(hosts.children[i], 'margin-top')", .want = "'" ++ green ++ "2px'" },
    .{ .name = "a style attribute", .make = "(i) => `<style>p { color: green; margin: 1px !important }</style><p ${i % 2 ? 'style=\"color: red; margin: 5px\"' : ''}>x</p>`", .read = "of(inTree(i, 'p'), 'color') + of(inTree(i, 'p'), 'margin-top')", .want = "(i % 2 ? '" ++ red ++ "' : '" ++ green ++ "') + '1px'" },
    .{ .name = "layers", .make = "(i) => `<style>${i % 2 ? '@layer a, b;' : '@layer b, a;'} @layer b { p { color: red } } @layer a { p { color: green } }</style><p>x</p>`", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 2 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "a scope", .make = "(i) => `<style>p { color: green } @scope (.r) { p { color: red } }</style><div class=${i % 2 ? 'r' : 's'}><p>x</p></div>`", .read = "of(inTree(i, 'p'), 'color')", .want = "i % 2 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "the place among the siblings", .make = "(i) => `<style>p { color: green; margin: 0 } i + p { color: red } p:nth-child(4) { margin: 4px }</style>${'<b></b>'.repeat(i % 3)}${i % 2 ? '<b></b>' : '<i></i>'}<p>x</p>`", .read = "of(inTree(i, 'p'), 'color') + of(inTree(i, 'p'), 'margin-top')", .want = "(i % 2 ? '" ++ green ++ "' : '" ++ red ++ "') + (i % 3 === 1 ? '4px' : '0px')" },
    .{ .name = "one tree's sheet is edited", .make = "() => '<style>p { color: green }</style><p>x</p>'", .read = "of(inTree(i, 'p'), 'color')", .want = "'" ++ green ++ "'", .then = "inTree(9, 'style').sheet.insertRule('p { color: red }', 1)", .want_then = "i === 9 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "one tree gets one sheet more", .make = "() => '<style>p { color: green }</style><p>x</p>'", .read = "of(inTree(i, 'p'), 'color')", .want = "'" ++ green ++ "'", .then = "{ const s = new CSSStyleSheet(); s.replaceSync('p { color: red }'); for (const i of [3, 4, 5]) hosts.children[i].shadowRoot.adoptedStyleSheets = [s]; }", .want_then = "i > 2 && i < 6 ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "all go, and others come", .make = "() => '<style>p { color: green }</style><p>x</p>'", .read = "of(inTree(i, 'p'), 'color')", .want = "'" ++ green ++ "'", .then = "make(60, (i) => `<style>p { color: ${i % 2 ? 'red' : 'rgb(1, 1, 1)'} }</style><p>x</p>`)", .want_then = "i % 2 ? '" ++ red ++ "' : 'rgb(1, 1, 1)'" },
    .{ .name = "the host's class changes", .make = "() => '<style>p { color: green } :host(.dark) p { color: red }</style><p>x</p>'", .read = "of(inTree(i, 'p'), 'color')", .want = "'" ++ green ++ "'", .then = "for (const i of [1, 30, 59]) hosts.children[i].className = 'dark'", .want_then = "[1, 30, 59].includes(i) ? '" ++ red ++ "' : '" ++ green ++ "'" },
    .{ .name = "a tree in a tree", .outer = "p { color: rgb(9, 9, 9) }", .make = "() => '<style>p { color: green } .deep { margin: 4px }</style><p>x</p><div class=deep></div>'", .then = "[...hosts.children].forEach((h, i) => { const d = inTree(i, '.deep'); d.attachShadow({ mode: 'open' }).innerHTML = '<style>p { color: red } :host { color: rgb(2, 2, 2) }</style><p>y</p>'; })", .read = "of(inTree(i, '.deep').shadowRoot?.querySelector('p') ?? inTree(i, 'p'), 'color') + of(inTree(i, '.deep'), 'margin-top')", .want = "'" ++ green ++ "4px'", .want_then = "'" ++ red ++ "4px'" },
};

fn guarded() !void {
    for (&guards) |*case| {
        const page = try open();
        defer page.close();
        errdefer std.debug.print("case: {s}\n", .{case.name});
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(std.testing.allocator);
        try script.print(std.testing.allocator,
            \\{{ const sheet = document.createElement('style'); sheet.textContent = `{s}`; document.head.append(sheet); }}
            \\make(60, {s});
            \\globalThis.wrong = (want) => {{ const at = []; for (let i = 0; i < 60; i++) {{ const got = {s}; if (got !== want(i)) at.push(i + ': ' + got + ' for ' + want(i)); }} return at.length ? at.slice(0, 3).join(' | ') : 'ok'; }};
        , .{ case.outer, case.make, case.read });
        try page.run(script.items);
        const want = try std.fmt.allocPrint(std.testing.allocator, "theme('red'); wrong((i) => {s})", .{case.want});
        defer std.testing.allocator.free(want);
        try expect(page, want, "ok");
        const then = try std.fmt.allocPrint(std.testing.allocator, "{s}; theme('blue'); wrong((i) => {s})", .{ case.then, case.want_then orelse case.want });
        defer std.testing.allocator.free(then);
        try expect(page, then, "ok");
    }
}

test "what a tree does not have in common with another of the same sheets is each element's own" {
    try helpers.onFreshThread(guarded);
}

/// Random pages of hosts in hosts, whose trees have one of four random sheets, and random changes of them; after each the page is measured, which asks every
/// element for its style. A Debug build matches in full each element that took an answer, and fails on another one.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const rules = [':host { color: red }', ':host(.a) { color: blue }', ':host(.a) p { margin: 1px }', ':host([x]) .b { color: green }', ':host(:not(.a)) > p { padding: 1px }', ':host p b { color: blue }', ':host > .a { top: 3px }',
    \\  '.b p { margin: 2px }', 'p.b { color: red }', 'p > b { padding: 2px }', ':not(:host(.b)) p { top: 1px }', ':is(:host(.a), .b) b { left: 1px }', ':where(:host([x])) i { left: 3px }', '::slotted(.a) { color: red }', '::slotted(p) { margin: 4px }',
    \\  '.a ::slotted(*) { top: 5px }', ':host(.b) ::slotted(b) { right: 2px }', 'p:lang(fr) { color: blue }', ':lang(en) b { margin: 1px }', 'i + p { color: red }', 'p:nth-child(2) { left: 2px }', ':host:has(.b) p { right: 1px }', '.a:has(b) { bottom: 1px }',
    \\  'x-r::part(q) { color: red }', 'x-r.a::part(q) { top: 9px }', 'x-r.b::part(q)::before { content: "q" }', 'p::before { content: "x" }', ':host(.b)::after { content: "y" }', '::slotted(.b)::after { content: "z" }', '@layer l { p { color: green } }',
    \\  '@media (min-width: 1px) { p { z-index: 1 } }', '@container (min-width: 50px) { p { z-index: 2 } }', ':host { container-type: inline-size; display: block }', 'p:hover { color: red }', 'p:empty { top: 7px }', '[x] p { left: 8px }', '[x="1"] { right: 8px }',
    \\  '@scope (.a) to (.b) { p { left: 6px } }', 'b:only-child { top: 4px }', 'p { &.a { right: 4px } }', '#k p { top: 2px }', 'x-r { top: 6px }', '* { outline-offset: var(--ink) }', 'slot { margin: 3px }'];
    \\const sheet = () => Array.from({ length: 3 + next(12) }, () => one(rules)).join(' '), sheets = [sheet(), sheet(), sheet(), sheet()], all = [];
    \\const attributes = (e) => { e.className = one(['', '', 'a', 'b', 'a b', 'c']); if (next(5) === 0) e.setAttribute('x', next(3)); if (next(8) === 0) e.lang = one(['fr', 'en', 'de']); if (next(6) === 0) e.setAttribute('part', one(['q', 'r'])); if (next(12) === 0) e.id = 'k'; return e; };
    \\const make = (into, count, depth) => { for (let i = 0; i < count; i++) { const e = attributes(document.createElement(one(depth > 0 ? ['p', 'b', 'i', 'x-r', 'x-r', 'div'] : ['p', 'b', 'i', 'div'])));
    \\  if (next(9) === 0) e.slot = 'n'; into.append(e); all.push(e); if (e.localName === 'x-r') host(e, depth - 1); if (depth > 0 && next(2)) make(e, 1 + next(3), depth - 1); else if (next(2)) e.append('text'); } };
    \\const host = (e, depth) => { const root = e.attachShadow({ mode: 'open' }), style = document.createElement('style'); style.textContent = one(sheets); root.append(style); make(root, 1 + next(4), depth); for (let i = next(3); i > 0; i--) { const slot = attributes(document.createElement('slot')); if (next(3) === 0) slot.name = 'n'; root.append(slot); } all.push(e); };
    \\const style = document.createElement('style'); style.textContent = sheet(); document.head.append(style); make(document.body, 14, 3); document.body.offsetHeight;
    \\const changes = [() => attributes(one(all)), () => attributes(one(all)), () => one(all).classList.toggle('a'), () => one(all).remove(), () => make(one(all).shadowRoot ?? one(all), 1 + next(3), 2), () => { const e = one(all), to = one(all); if (!e.contains(to)) to.append(e); },
    \\  () => { const r = one(all).shadowRoot; if (r) r.querySelector('style').textContent = one(sheets); }, () => { const s = one(all).shadowRoot?.querySelector('style').sheet; if (s) s.insertRule(one(rules), next(s.cssRules.length + 1)); },
    \\  () => { const s = one(all).shadowRoot?.querySelector('style').sheet; if (s && s.cssRules.length) s.deleteRule(next(s.cssRules.length)); }, () => { const r = one(all).shadowRoot; if (r) { const s = new CSSStyleSheet(); s.replaceSync(one(sheets)); r.adoptedStyleSheets = next(3) ? [s] : []; } },
    \\  () => { style.textContent = sheet(); }, () => { one(all).slot = one(['', 'n', 'm']); }, () => document.documentElement.classList.toggle('b'), () => { document.documentElement.lang = one(['fr', 'en', '']); }];
    \\for (let i = 0; i < @STEPS@; i++) { try { one(changes)(); } catch (e) { if (!(e instanceof DOMException)) throw e; } if (next(3) === 0) document.documentElement.style.setProperty('--ink', i + 'px'); document.body.offsetHeight; if (next(4) === 0) getComputedStyle(one(all)).color; } }
;

fn randomTrees() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1241);
    var shared: usize = 0;
    for (0..4) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const with_seed = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(with_seed);
        const script = try std.mem.replaceOwned(u8, a, with_seed, "@STEPS@", "60");
        defer a.free(script);
        try page.run(script);
        shared += try sharedMatches(page);
    }
    if (shared < 2000) std.debug.print("{d} matches were shared\n", .{shared});
    try std.testing.expect(shared >= 2000);
}

test "on random pages of hosts in hosts each match that is taken is the one that a full match finds" {
    try helpers.onFreshThread(randomTrees);
}

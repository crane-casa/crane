//! Lane bst598 (GitHub #1263): what a class, an attribute or a state of a shadow host restyles.
//!
//! A component shows its state on its host - `:host(.open)`, `:host([disabled])` - and a page names it there too: `.dark x-card`, `x-card.big::part(title)`.
//! Every element in the shadow tree got its style again for each such change, 164 times the instructions of the same change of a box that has the same
//! elements for children. A name in `:host()` reaches the host where the rule is for the host, and what the rule names in the tree otherwise; and one in front
//! of `::part()` the parts (dom.style.invalidation).
//!
//! - Counted: the styles that are made again.
//! - Guarded: every kind of rule that lets a host's change reach something in its tree, in a slot or in a tree below does (Chrome 160 and Firefox 162 have
//!   the same values but for two: neither lets a part's rule read the host's attribute, Values 5 8.7 does, and Firefox has no language from above a tree),
//!   and on random pages each style that is kept is the one that is made anew.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn styleEngine(page: helpers.Page) !*dom.style.engine.StyleEngine {
    return dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse error.NoStyleEngine;
}

fn expect(page: helpers.Page, script: []const u8, want: []const u8) !void {
    const got = try page.evaluate(script);
    defer std.testing.allocator.free(got);
    std.testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("{s}\n", .{script});
        return err;
    };
}

/// How many styles `change` has made again once the page is measured and the host's own style is read.
fn madeAgain(page: helpers.Page, change: []const u8) !usize {
    const rare = (try styleEngine(page)).rare orelse return error.NoRareState;
    const before = rare.resolutions;
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(std.testing.allocator);
    try script.print(std.testing.allocator, "{s}; document.body.offsetHeight; getComputedStyle(host).backgroundColor;", .{change});
    try page.run(script.items);
    return rare.resolutions - before;
}

fn aHostAlone() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // 200 elements in the shadow tree, 50 of them of the class `a`, 50 of them parts.
    try page.run(
        \\const sheet = document.createElement('style'); sheet.textContent = '.dark div { padding: 1px } .big { margin: 1px } .big::part(t) { left: 3px }'; document.head.append(sheet);
        \\globalThis.host = document.body.appendChild(document.createElement('div')); host.attachShadow({ mode: 'open' }).innerHTML =
        \\  '<style>:host { display: block } :host(.on) { background: rgb(1, 2, 3) } :host([open]) .a { top: 1px } :host([disabled]) .a { bottom: 1px } :host(.k):hover { top: 2px } .row { margin: 1px }</style>' + '<section class="row"><p class="a">one</p><p part="t">two</p><b>three</b></section>'.repeat(50);
        \\document.body.offsetHeight; for (const e of host.shadowRoot.querySelectorAll('*')) getComputedStyle(e).color;
    );
    const Case = struct { change: []const u8, most: usize };
    for ([_]Case{
        // The host, and nothing in it.
        .{ .change = "host.classList.toggle('on')", .most = 4 },
        .{ .change = "host.classList.toggle('on')", .most = 4 },
        .{ .change = "document.body.classList.toggle('dark')", .most = 6 },
        // What the rule names in it.
        .{ .change = "host.toggleAttribute('open')", .most = 56 },
        .{ .change = "host.toggleAttribute('disabled')", .most = 56 },
        .{ .change = "host.classList.toggle('big')", .most = 56 },
        // A class that no rule has.
        .{ .change = "host.classList.toggle('none')", .most = 0 },
    }) |case| {
        const made = try madeAgain(page, case.change);
        if (made > case.most) std.debug.print("{s}: {d} styles were made again\n", .{ case.change, made });
        try std.testing.expect(made <= case.most);
    }
    try expect(page, "[...host.shadowRoot.querySelectorAll('.a')].every((e) => getComputedStyle(e).top === '1px') + ' ' + [...host.shadowRoot.querySelectorAll('[part]')].every((e) => getComputedStyle(e).left === '3px')", "true true");
}

test "a class of a host restyles the host, or what the rule names in its tree" {
    try helpers.onFreshThread(aHostAlone);
}

/// `read` is `want` in the page of `outer` and one host of `tree` and `light`, and `then` when `change` has run.
const Reach = struct {
    name: []const u8,
    outer: []const u8 = "",
    tree: []const u8 = "<p part=t>x</p><slot></slot>",
    light: []const u8 = "<b>y</b>",
    read: []const u8,
    want: []const u8,
    change: []const u8 = "host.className = 'on'",
    then: []const u8,
};

const red = "rgb(255, 0, 0)";
const black = "rgb(0, 0, 0)";
const in_tree = "getComputedStyle(at('p')).color";

const reaches = [_]Reach{
    .{ .name = "an element of the tree", .tree = "<style>:host(.on) p { color: red }</style><p>x</p>", .read = in_tree, .want = black, .then = red },
    .{ .name = "an element of the tree that names nothing", .tree = "<style>:host(.on) > * { color: red }</style><p>x</p>", .read = in_tree, .want = black, .then = red },
    .{ .name = "all below by inheritance", .tree = "<style>:host(.on) { color: red }</style><section><p>x</p></section>", .read = in_tree, .want = black, .then = red },
    .{ .name = "all below by a custom property", .tree = "<style>:host(.on) { --c: red } p { color: var(--c, black) }</style><section><p>x</p></section>", .read = in_tree, .want = black, .then = red },
    .{ .name = "what is in its slot", .tree = "<style>:host(.on) ::slotted(b) { color: red }</style><slot></slot>", .read = "getComputedStyle(host.firstChild).color", .want = black, .then = red },
    .{ .name = "what is in a slot of a box in the tree", .tree = "<style>.r ::slotted(b) { color: red }</style><section><slot></slot></section>", .read = "getComputedStyle(host.firstChild).color", .change = "at('section').className = 'r'", .want = black, .then = red },
    .{ .name = "its part", .outer = "div.on::part(t) { color: red }", .read = in_tree, .want = black, .then = red },
    .{ .name = "its part, from above", .outer = ".dark div::part(t) { color: red }", .change = "document.body.className = 'dark'", .read = in_tree, .want = black, .then = red },
    .{ .name = "the part of the one after it", .outer = "section.on + div::part(t) { color: red }", .change = "host.previousSibling.className = 'on'", .read = in_tree, .want = black, .then = red },
    .{ .name = "its part, by its place", .outer = "div:nth-child(2)::part(t) { color: red }", .change = "host.previousSibling.remove()", .read = in_tree, .want = red, .then = black },
    .{ .name = "its part, by being the first", .outer = "div:first-child::part(t) { color: red }", .change = "host.previousSibling.remove()", .read = in_tree, .want = black, .then = red },
    .{ .name = "its part, by what it has", .outer = "div:has(.on)::part(t) { color: red }", .change = "host.firstChild.className = 'on'", .read = in_tree, .want = black, .then = red },
    .{ .name = "a part's ::before", .outer = "div.on::part(t)::before { content: 'x' }", .read = "getComputedStyle(at('p'), '::before').content", .want = "none", .then = "\"x\"" },
    .{ .name = "a part that another tree hands on", .outer = "div.on::part(u) { color: red }", .tree = "<x-in exportparts='t: u'></x-in>", .read = "getComputedStyle(at('x-in').shadowRoot.firstChild).color", .want = black, .then = red },
    .{ .name = "a part of a host in the tree", .tree = "<style>:host(.on) x-in::part(t) { color: red }</style><x-in></x-in>", .read = "getComputedStyle(at('x-in').shadowRoot.firstChild).color", .want = black, .then = red },
    .{ .name = "its attribute, which a part's rule reads", .outer = "div::part(t)::before { content: attr(title) }", .change = "host.title = 'x'", .read = "getComputedStyle(at('p'), '::before').content", .want = "\"\"", .then = "\"x\"" },
    .{ .name = "a host in the tree", .tree = "<style>:host([open]) x-in { color: red }</style><x-in></x-in>", .change = "host.toggleAttribute('open')", .read = "getComputedStyle(at('x-in').shadowRoot.firstChild).color", .want = black, .then = red },
    .{ .name = "what is not such a host's", .tree = "<style>:not(:host(.on)) > p { color: red }</style><p>x</p>", .read = in_tree, .want = red, .then = black },
    .{ .name = "a host or something else", .tree = "<style>:is(:host(.on), .no) p { color: red }</style><p>x</p>", .read = in_tree, .want = black, .then = red },
    .{ .name = "the language of all below", .tree = "<style>p:lang(fr) { color: red }</style><section><p>x</p></section>", .change = "host.lang = 'fr'", .read = in_tree, .want = black, .then = red },
    .{ .name = "its style attribute, by inheritance", .change = "host.style.color = 'red'", .read = in_tree, .want = black, .then = red },
    .{ .name = "a container's size", .tree = "<style>:host { container-type: inline-size; display: block } :host(.on) { width: 50px } @container (max-width: 60px) { p { color: red } }</style><p>x</p>", .read = in_tree, .want = black, .then = red },
};

fn eachIsReached() !void {
    for (&reaches) |*case| {
        const page = try helpers.Page.open();
        defer page.close();
        errdefer std.debug.print("case: {s}\n", .{case.name});
        var script: std.ArrayList(u8) = .empty;
        defer script.deinit(std.testing.allocator);
        try script.print(std.testing.allocator,
            \\{{ const sheet = document.createElement('style'); sheet.textContent = `{s}`; document.head.append(sheet); }}
            \\document.body.innerHTML = `<section></section><div>{s}</div>`; globalThis.host = document.body.lastChild; host.attachShadow({{ mode: 'open' }}).innerHTML = `{s}`;
            \\globalThis.at = (selector) => host.shadowRoot.querySelector(selector); if (at('x-in')) at('x-in').attachShadow({{ mode: 'open' }}).innerHTML = '<p part=t>z</p>';
            \\// Every style is read, and the page measured, so that each has one to keep.
            \\globalThis.all = (root = document.body) => {{ for (const e of root.querySelectorAll('*')) {{ getComputedStyle(e).color; getComputedStyle(e, '::before').content; if (e.shadowRoot) all(e.shadowRoot); }} }};
            \\globalThis.read = () => {s}; all(); document.body.offsetHeight;
        , .{ case.outer, case.light, case.tree, case.read });
        try page.run(script.items);
        try expect(page, "read()", case.want);
        const change = try std.fmt.allocPrint(std.testing.allocator, "{s}; document.body.offsetHeight; read()", .{case.change});
        defer std.testing.allocator.free(change);
        try expect(page, change, case.then);
    }
}

test "a change of a host reaches what a rule lets it reach" {
    try helpers.onFreshThread(eachIsReached);
}

/// Random hosts in hosts under random rules about hosts, slots and parts, and random changes of them. `step()` makes a change; `read()` says every value.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const inner = [':host(.a) { color: rgb(1, 1, 1) }', ':host([x]) { --v: 2px }', ':host(.b) p { left: 1px }', ':host([x="1"]) .a { left: 2px }', ':host(.a) * { right: 1px }', ':host(:not(.a)) > b { left: 3px }', ':host(.b) ::slotted(p) { left: 4px }',
    \\  '.a ::slotted(*) { right: 5px }', ':host(.a) x-r::part(q) { top: 1px }', 'x-r.b::part(q) { top: 2px }', 'x-r.a { bottom: 1px }', ':host(.a) x-r.b { bottom: 2px }', 'p { top: var(--v, 0px) }', ':host(.b)::before { content: "h" }', '.b + p { left: 6px }',
    \\  ':host(.a.b) { color: rgb(2, 2, 2) }', ':host { position: relative }', '* { position: relative }', ':is(:host(.b), .a) i { left: 7px }', '::slotted(.a) { right: 8px }', ':host(.a) .b::before { content: "x" }'];
    \\const outer = ['x-r.a::part(q) { left: 11px }', '.b x-r::part(q) { left: 12px }', 'x-r + x-r::part(q) { left: 13px }', 'x-r:nth-child(2)::part(q) { left: 14px }', 'x-r[x]::part(q)::before { content: attr(x) }', 'x-r.b { right: 15px }', '.a > x-r { right: 16px }',
    \\  'x-r:first-child::part(q) { right: 17px }', 'x-r:has(.a)::part(q) { right: 18px }', '* { position: relative }', '.a.b ~ x-r::part(r) { top: 19px }', 'x-r:not(.a)::part(r) { top: 20px }'];
    \\const sheet = (rules, n) => Array.from({ length: n }, () => one(rules)).join(' '), all = [];
    \\const dress = (e) => { e.className = one(['', 'a', 'b', 'a b']); if (next(4) === 0) e.setAttribute('x', next(3)); if (next(4) === 0) e.setAttribute('part', one(['q', 'r'])); if (next(5) === 0) e.setAttribute('exportparts', one(['q', 'q: r', 'r: q'])); return e; };
    \\const make = (into, count, depth) => { for (let i = 0; i < count; i++) { const e = dress(document.createElement(one(depth > 0 ? ['p', 'b', 'x-r', 'x-r'] : ['p', 'b', 'i']))); into.append(e); all.push(e);
    \\  if (e.localName === 'x-r') { const root = e.attachShadow({ mode: 'open' }), style = document.createElement('style'); style.textContent = sheet(inner, 9); root.append(style); make(root, 2 + next(3), depth - 1); root.append(dress(document.createElement('slot'))); }
    \\  if (depth > 0 && next(2)) make(e, 1 + next(2), depth - 1); } };
    \\const style = document.createElement('style'); style.textContent = sheet(outer, 9); document.head.append(style); make(document.body, 6, 3);
    \\const holds = (e, n) => { while (n && n !== e) n = n.parentNode ?? n.host; return n === e; };
    \\globalThis.step = () => { const e = one(all); const what = next(8); if (what < 4) e.classList.toggle(one(['a', 'b'])); else if (what === 4) e.setAttribute('x', next(3)); else if (what === 5) e.removeAttribute('x'); else if (what === 6) dress(e); else { const to = one(all); if (!holds(e, to)) to.after(e); }
    \\  if (next(3) === 0) document.body.offsetHeight; };
    \\globalThis.read = () => all.map((e) => { const s = getComputedStyle(e); return [s.color, s.left, s.right, s.top, s.bottom, getComputedStyle(e, '::before').content].join(); }).join(';'); }
;

fn keptAsMade() !void {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1263);
    for (0..6) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        a.free(try page.evaluate("read()"));
        for (0..40) |step| {
            errdefer std.debug.print("step {d}\n", .{step});
            const kept = try page.evaluate("step(); read()");
            defer a.free(kept);
            // Every style is stale from here on, and made anew.
            (try styleEngine(page)).generation +%= 1;
            const made = try page.evaluate("read()");
            defer a.free(made);
            try std.testing.expectEqualStrings(made, kept);
        }
    }
}

test "on random pages of hosts in hosts a style that a change leaves is the one that is made anew" {
    try helpers.onFreshThread(keptAsMade);
}

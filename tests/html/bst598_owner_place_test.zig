//! Lane bst598 (Refs #1121): the style element of a component is put beside the last one's among the document's sheets, not looked for among them all.
//!
//! The sheets of a document and its shadow trees are kept in tree order, and a new one's place was found by a binary search from the middle, each comparison
//! going up from both elements to the node that they share. Components are made one after the other: of 3,600 on a news site's page each went by twelve others, 7
//! percent of what the upgrades of its elements took. The search goes out from the last place now.
//!
//! - Counted: the comparisons, and the siblings that they pass (engine.zig `tree_order_steps`, Debug builds).
//! - Guarded: the order, by the styles that depend on it and by the engine's own check of it, on random pages.
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn orderSteps(page: helpers.Page) !usize {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return (engine.rare orelse return error.NoRareState).tree_order_steps;
}

fn oneAfterTheOther() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 600 hosts, every second one with a sheet before the others get theirs.
    try page.run(
        \\document.body.innerHTML = '<div></div>'.repeat(600); globalThis.hosts = [...document.body.children];
        \\globalThis.component = (e, i) => { e.attachShadow({ mode: 'open' }).innerHTML = `<style>p { color: rgb(${i % 200}, 0, 0) }</style><p>x</p>`; };
        \\hosts.forEach((e, i) => { if (i % 2) component(e, i); }); getComputedStyle(hosts[1].shadowRoot.lastChild).color;
    );
    const before = try orderSteps(page);
    try page.run("hosts.forEach((e, i) => { if (!(i % 2)) component(e, i); });");
    const steps = try orderSteps(page) - before;
    // Each with the last one that was put in, its neighbours and one more: 278,154 where each was looked for from the middle.
    if (steps > 300 * 50) std.debug.print("{d} steps for the places of 300 sheets\n", .{steps});
    try std.testing.expect(steps <= 300 * 50);
    try page.run("hosts.forEach((e, i) => { const got = getComputedStyle(e.shadowRoot.lastChild).color; if (got !== `rgb(${i % 200}, 0, 0)`) throw new Error(i + ': ' + got); });");
}

test "the sheets of components that are made one after the other are placed beside each other" {
    try helpers.onFreshThread(oneAfterTheOther);
}

/// Sheets come and go in the document and in shadow trees, in runs and here and there. The last rule in tree order for a class wins in each tree.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\document.body.innerHTML = '<div><section></section></div>'.repeat(12) + '<p class=x>x</p>'; const boxes = [document.body, ...document.querySelectorAll('div, section')]; let n = 0;
    \\const roots = [...document.querySelectorAll('section')].map((e) => { const r = e.attachShadow({ mode: 'open' }); r.innerHTML = '<div></div><p class=x>x</p>'; return r; });
    \\const sheet = () => { const s = document.createElement('style'); s.textContent = `.x { color: rgb(${n++ % 250}, 0, 0) }`; return s; };
    \\const spots = () => [...boxes, ...roots, ...roots.map((r) => r.querySelector('div'))];
    \\globalThis.step = () => { const at = next(8); if (at < 3) { const from = next(roots.length); for (let i = from; i < Math.min(from + 4, roots.length); i++) roots[i].prepend(sheet()); } else if (at < 6) { const into = one(spots()); into.insertBefore(sheet(), into.childNodes[next(into.childNodes.length + 1)] ?? null); } else { const all = [...document.querySelectorAll('style'), ...roots.flatMap((r) => [...r.querySelectorAll('style')])]; if (all.length) { const s = one(all); if (at === 6) s.remove(); else document.body.append(s); } } };
    \\const last = (root) => { const all = [...root.querySelectorAll('style')]; return all.length ? all[all.length - 1].textContent.match(/rgb.*\)/)[0] : 'rgb(0, 0, 0)'; };
    \\globalThis.wrong = () => [document, ...roots].flatMap((r) => { const p = r.querySelector(r === document ? 'body > p' : 'p'), got = getComputedStyle(p).color, want = last(r); return got === want ? [] : [got + ' for ' + want]; }).join(); }
;

fn inOrder() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x3600);
    for (0..4) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..60) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("for (let i = 0; i < 3; i++) step();");
            const wrong = try page.evaluate("wrong()");
            defer a.free(wrong);
            try std.testing.expectEqualStrings("", wrong);
        }
    }
}

test "wherever sheets come and go they stay in tree order" {
    try helpers.onFreshThread(inOrder);
}

//! Lane sel667 (GitHub #667, [ruling sel667-12]): an insertion resolves the
//! styles it reaches, not the page. The round-2 cost pair read
//! style.geometry-read-atomic-insert at 6.4x its base's instructions and
//! style.geometry-read-has-insert-3000 at 1.35x; this guard was written to
//! catch a restyle of the whole page per insert-and-read, and passes at main
//! and at the lane's tip alike - the rows' gap is a collection landing inside
//! the cost pair's marks (docs/lessons/testing-a-level-against-level-
//! clearance-compares-only-the-launches-that-share-a-level.md), and the
//! guard stays for the work it rules out. These tests count the lineage entries the
//! reads resolve (Debug builds: the engine's Rare `resolutions`) over ten
//! insert-read-remove steps on smaller copies of the two pages:
//! - a page of atomic CSS (every element carries 15 classes; one-class rules
//!   and descendant rules between them; a transition on the cards);
//! - a news page with :has() rules on its cards.
//! Each step may resolve the inserted element and what the :has() rules
//! reach, never the page's hundreds of unrelated elements.

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn resolutions(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return if (builtin.mode == .debug) rare.resolutions else 0;
}

/// Ten steps of `steps(i)` after two warm ones: the lineage entries they
/// resolved, at most `bound`.
fn expectFewResolutions(page: helpers.Page, bound: usize) !void {
    try page.run("window.mql = matchMedia('all'); step(0); step(1);");
    const before = try resolutions(page);
    try page.run("for (let i = 2; i < 12; i++) step(i);");
    const resolved = (try resolutions(page)) - before;
    if (resolved > bound) std.debug.print("ten insert-read steps resolved {d} lineage entries (bound {d})\n", .{ resolved, bound });
    try std.testing.expect(resolved <= bound);
}

fn atomicInsert() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const names = 300;
        \\let css = '.card { transition: opacity 0.2s; }\n';
        \\for (let i = 0; i < names; i++) css += '.a' + i + ' { margin-left: ' + (i % 9) + 'px; }\n';
        \\for (let i = 0; i < 100; i++) css += '.a' + i + ' .a' + ((i * 11 + 7) % names) + ' { color: rgb(' + (i % 250) + ', 0, 0); }\n';
        \\const st = document.createElement('style'); st.textContent = css; document.head.appendChild(st);
        \\const classes = (seed) => { let s = 'card'; for (let k = 0; k < 14; k++) s += ' a' + ((seed * 31 + k * 97) % names); return s; };
        \\const card = (i) => '<div class="' + classes(i) + '"><div class="' + classes(i + 1) + '"><div class="' + classes(i + 2) + '">' +
        \\  '<span class="' + classes(i + 3) + '">x</span></div></div></div>';
        \\const host = document.body.appendChild(document.createElement('div'));
        \\let html = ''; for (let i = 0; i < 100; i++) html += card(i);
        \\host.innerHTML = html;
        \\const cards = Array.from(host.children);
        \\cards[0].getBoundingClientRect();
        \\window.step = (i) => {
        \\  const target = cards[(i * 37) % cards.length];
        \\  const extra = document.createElement('div');
        \\  extra.className = 'a5 a12';
        \\  target.appendChild(extra);
        \\  const h = cards[(i * 7) % cards.length].getBoundingClientRect().height;
        \\  extra.remove();
        \\  return h;
        \\};
    );
    // 400 elements: a step resolves the inserted div (and nothing it does
    // not reach) - at most a few entries, not hundreds.
    try expectFewResolutions(page, 50);
}

test "inserting an element into a page of atomic CSS resolves what the insertion reaches, not the page" {
    try helpers.onFreshThread(atomicInsert);
}

fn hasInsert() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const st = document.createElement('style');
        \\st.textContent = '.card { margin: 4px; border: 1px solid rgb(200, 200, 200); transition: opacity 0.2s; } .card .title { font-weight: bold; } .card .meta { color: rgb(100, 100, 100); } .list > li:nth-child(2n) { background: rgb(240, 240, 240); } .list > li + li { border-top: 1px solid rgb(230, 230, 230); }' +
        \\  '.card:has(.badge) { border-color: rgb(200, 0, 0); } .card:has(> .meta :not(span, time)) .title { color: rgb(0, 0, 200); } ul:has(> li.sel) { background: rgb(250, 250, 250); }';
        \\document.head.appendChild(st);
        \\const card = (i) => '<div class="card"><h3 class="title"><a href="#a' + i + '">H ' + i + '</a></h3>' +
        \\  '<p class="meta"><span>by</span> <time>today</time></p><ul class="list"><li><a class="btn">a</a></li><li><a class="btn">b</a></li><li><a class="btn">c</a></li></ul></div>';
        \\const host = document.body.appendChild(document.createElement('div'));
        \\let html = '<div class="section">'; for (let i = 0; i < 50; i++) html += card(i);
        \\host.innerHTML = html + '</div>';
        \\const cards = Array.from(host.querySelectorAll('.card'));
        \\const metas = cards.map((c) => c.querySelector('.meta'));
        \\const badge = document.createElement('span'); badge.className = 'badge';
        \\cards[0].clientHeight;
        \\window.step = (i) => {
        \\  metas[(i * 3) % metas.length].append(badge);
        \\  let k = cards[(i * 7) % cards.length].clientHeight;
        \\  badge.remove();
        \\  return k + cards[(i * 11) % cards.length].clientHeight;
        \\};
    );
    // 600 elements: a step resolves the badge and the card its :has()
    // rules reach, twice (inserted, then removed) - not the page.
    try expectFewResolutions(page, 300);
}

test "inserting an element under :has() rules resolves the cards they reach, not the page" {
    try helpers.onFreshThread(hasInsert);
}

test "the resolutions counter is compiled out of every build but Debug" {
    const Counter = @FieldType(dom.style.engine.StyleEngine.Rare, "resolutions");
    try std.testing.expect(Counter == (if (builtin.mode == .debug) usize else void));
    if (builtin.mode != .debug) try std.testing.expectEqual(@as(usize, 0), @sizeOf(Counter));
}
